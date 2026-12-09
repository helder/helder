package helder.engine.media;

import haxe.crypto.Base64;
import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.engine.css.CssUrl;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.Node;
import helder.web.media.ByteSource;
import helder.web.media.Decoders;
import helder.web.media.FileSource;
import helder.web.media.MemorySource;
import helder.web.media.Player;
import helder.web.media.video.VideoFrame;

using StringTools;

private typedef PlayWaiter = {
	resolve:Null<Void->Void>,
	reject:Null<(String, String) -> Void>
}

// HTMLMediaElement state machine & native Player bridge for <video> and <audio>.
// Manages source selection (src attr or <source> children with fallback), async
// media fetching, native OS decoding via helder.web.media.Player, HTML5 events,
// TimeRanges, and clean per-document disposal on navigation.
class MediaController {
	// HTMLMediaElement.networkState
	public static inline var NETWORK_EMPTY = 0;
	public static inline var NETWORK_IDLE = 1;
	public static inline var NETWORK_LOADING = 2;
	public static inline var NETWORK_NO_SOURCE = 3;

	// HTMLMediaElement.readyState
	public static inline var HAVE_NOTHING = 0;
	public static inline var HAVE_METADATA = 1;
	public static inline var HAVE_CURRENT_DATA = 2;
	public static inline var HAVE_FUTURE_DATA = 3;
	public static inline var HAVE_ENOUGH_DATA = 4;

	// MediaError.code
	public static inline var MEDIA_ERR_ABORTED = 1;
	public static inline var MEDIA_ERR_NETWORK = 2;
	public static inline var MEDIA_ERR_DECODE = 3;
	public static inline var MEDIA_ERR_SRC_NOT_SUPPORTED = 4;

	// Host-supplied async fetcher for HTTP(S)/blob URLs (set by ContentProcess / browser host).
	public static var fetchUrl:Null<(doc:Null<Document>, url:String, done:Null<Bytes>->Void) -> Void> = null;
	// Host-supplied wakeup callback when a background decode frame or load completes.
	public static var onWake:Null<Void->Void> = null;

	static final byElement = new ObjectMap<Element, MediaController>();
	static final live:Array<MediaController> = [];

	public final element:Element;
	public var player(default, null):Null<Player> = null;
	public var currentSrc(default, null):String = "";
	public var readyState(default, null):Int = HAVE_NOTHING;
	public var networkState(default, null):Int = NETWORK_EMPTY;
	public var paused(default, null):Bool = true;
	public var ended(default, null):Bool = false;
	public var seeking(default, null):Bool = false;
	public var videoWidth(default, null):Int = 0;
	public var videoHeight(default, null):Int = 0;
	public var errorCode(default, null):Int = 0;
	public var errorMessage(default, null):String = "";
	public var defaultPlaybackRate:Float = 1.0;

	public var volume(default, set):Float = 1.0;
	public var muted(default, set):Bool = false;
	public var playbackRate(default, set):Float = 1.0;

	// Visual hooks wired by Video (ReplacedContent) for <video> elements.
	public var onVisualSize:Null<(Int, Int) -> Void> = null;
	public var onVisualFrame:Null<Void->Void> = null;
	public var onDisposeVisual:Null<Void->Void> = null;
	public var painted:Null<VideoFrame> = null;

	// (whether it can be seen: a muted video out of view stands still until it is again, as browsers have it; null: always)
	public var inView:Null<Void->Bool> = null;
	var resting = false;

	var gen = 0;
	var candidates:Array<String> = [];
	var candidateIdx = 0;
	var lastErr:Null<String> = null;
	var sourceKey:Null<String> = null;
	var ticking = false;
	var timeSent = -1.0;
	var pendingTime = 0.0;
	var maxPlayed = 0.0;
	var wantPlay = false;
	var userPaused = false;
	var disposed = false;
	var initialized = false;
	final playWaiters:Array<PlayWaiter> = [];

	function new(el:Element) {
		element = el;
		muted = el.hasAttribute("muted");
		initialized = true;
		live.push(this);
	}

	public static function of(el:Element):Null<MediaController>
		return byElement.get(el);

	public static function getOrCreate(el:Element):MediaController {
		var c = byElement.get(el);
		if (c != null) return c;
		c = new MediaController(el);
		byElement.set(el, c);
		return c;
	}

	// Dispose every media controller belonging to doc (or all if doc == null).
	public static function disposeDocument(doc:Null<Document>) {
		var i = live.length - 1;
		while (i >= 0) {
			var c = live[i];
			if (doc == null || c.element.ownerDocument == doc) c.dispose();
			i--;
		}
	}

	// Whether any media controller is actively ticking / decoding.
	public static function anyActive():Bool {
		for (c in live) if (c.ticking) return true;
		return false;
	}

	// Scan a document for <video>/<audio> elements that should auto-load on mount.
	public static function scanDocument(doc:Document) {
		for (tag in ["video", "audio"]) {
			var list = doc.getElementsByTagName(tag);
			for (i in 0...list.length) {
				var el = list.item(i);
				if (el == null) continue;
				if (el.hasAttribute("autoplay") || (el.getAttribute("preload") ?? "").toLowerCase() != "none") {
					var c = getOrCreate(el);
					c.autoLoad();
				}
			}
		}
	}

	// HTMLMediaElement.canPlayType(mime)
	public static function canPlayType(raw:String):String {
		if (raw == null) return "";
		var s = raw.trim().toLowerCase();
		if (s == "") return "";
		var semi = s.indexOf(";");
		var mime = (semi >= 0 ? s.substr(0, semi) : s).trim();
		var params = semi >= 0 ? s.substr(semi + 1) : "";
		var codecs:Null<Array<String>> = null;
		if (params != "") {
			var ci = params.indexOf("codecs");
			if (ci >= 0) {
				var eq = params.indexOf("=", ci);
				if (eq >= 0) {
					var rest = params.substr(eq + 1).trim();
					var end = rest.indexOf(";");
					if (end >= 0) rest = rest.substr(0, end).trim();
					if (rest.length >= 2 && ((rest.startsWith('"') && rest.endsWith('"')) || (rest.startsWith("'") && rest.endsWith("'")))) {
						rest = rest.substr(1, rest.length - 2);
					}
					codecs = [for (p in rest.split(",")) if (p.trim() != "") p.trim()];
				}
			}
		}

		var hasDecoders = Decoders.available();
		var kind = switch mime {
			case "video/mp4" | "video/x-m4v" | "video/quicktime": 1; // mp4 video
			case "video/webm" | "video/x-matroska": 2; // webm/mkv video
			case "audio/mp4" | "audio/x-m4a" | "audio/aac": 3; // mp4/aac audio
			case "audio/mpeg" | "audio/mp3": 4; // mp3 audio
			case "audio/flac" | "audio/x-flac": 5; // flac audio
			case "audio/webm" | "audio/ogg": 6; // opus/vorbis audio
			case "audio/wav" | "audio/wave" | "audio/x-wav": 7; // wav audio
			case _: 0;
		};
		if (kind == 0) return "";
		if (!hasDecoders && kind <= 2) return "";

		if (codecs != null && codecs.length > 0) {
			for (c in codecs) {
				if (!codecSupported(c, kind)) return "";
			}
			return "probably";
		}
		return switch kind {
			case 4 | 5: "probably";
			case _: "maybe";
		};
	}

	static function codecSupported(c:String, kind:Int):Bool {
		// Video codecs
		if (c.startsWith("avc1") || c.startsWith("avc3") || c == "h264" || c == "h.264") return kind == 1 || kind == 2;
		if (c.startsWith("hvc1") || c.startsWith("hev1") || c == "hevc" || c == "h265" || c == "h.265") return kind == 1 || kind == 2;
		if (c.startsWith("av01") || c == "av1") return kind == 1 || kind == 2;
		if (c.startsWith("vp09") || c == "vp9") return kind == 1 || kind == 2;
		// Audio codecs
		if (c.startsWith("mp4a") || c == "aac") return kind == 1 || kind == 2 || kind == 3;
		if (c == "mp3" || c == "mp4a.40.34") return kind == 1 || kind == 2 || kind == 4;
		if (c == "opus") return kind == 1 || kind == 2 || kind == 3 || kind == 6;
		if (c == "flac") return kind == 1 || kind == 2 || kind == 5;
		if (c == "alac") return kind == 1 || kind == 3;
		if (c == "vorbis") return (kind == 2 || kind == 6) && Decoders.hasVorbis();
		if (c == "1" || c == "pcm") return kind == 7;
		return false;
	}

	function set_volume(v:Float):Float {
		if (Math.isNaN(v) || v < 0 || v > 1) throw new helder.engine.dom.DOMException("The volume provided (" + v + ") is outside the range [0, 1].", "IndexSizeError");
		if (v == volume) return v;
		volume = v;
		if (player != null) player.volume = v;
		fire("volumechange");
		return v;
	}

	function set_muted(m:Bool):Bool {
		if (m == muted) return m;
		muted = m;
		if (player != null) player.muted = m;
		fire("volumechange");
		return m;
	}

	function set_playbackRate(r:Float):Float {
		if (Math.isNaN(r) || !Math.isFinite(r)) return playbackRate;
		if (r == playbackRate) return r;
		playbackRate = r;
		if (player != null && r > 0) player.rate = r;
		fire("ratechange");
		return r;
	}

	public function getDuration():Float {
		if (readyState == HAVE_NOTHING || player == null) return Math.NaN;
		var d = player.duration();
		return d > 0 ? d : Math.NaN;
	}

	public function getCurrentTime():Float {
		if (player != null && readyState >= HAVE_METADATA) return player.time();
		return pendingTime;
	}

	public function setCurrentTime(t:Float) {
		if (Math.isNaN(t) || !Math.isFinite(t)) return;
		var clamped = t < 0 ? 0.0 : t;
		var d = getDuration();
		if (!Math.isNaN(d) && clamped > d) clamped = d;
		pendingTime = clamped;
		if (player == null || readyState < HAVE_METADATA) return;
		seeking = true;
		ended = false;
		fire("seeking");
		player.seek(clamped, true);
		tick();
		if (player.video == null) {
			seeking = false;
			fire("seeked");
			fire("timeupdate");
		}
	}

	public function bufferedRanges():Array<Float> {
		var d = getDuration();
		return readyState >= HAVE_METADATA && !Math.isNaN(d) && d > 0 ? [0.0, d] : [];
	}

	public function seekableRanges():Array<Float> {
		var d = getDuration();
		return readyState >= HAVE_METADATA && !Math.isNaN(d) && d > 0 ? [0.0, d] : [];
	}

	public function playedRanges():Array<Float> {
		return maxPlayed > 0 ? [0.0, maxPlayed] : [];
	}

	public function syncFlags() {
		var p = player;
		if (p != null) {
			p.loop = element.hasAttribute("loop");
			p.muted = muted;
			p.volume = volume;
		}
	}

	// Automatically start loading if element has a source and hasn't loaded it yet.
	public function autoLoad() {
		if (disposed) return;
		var preload = (element.getAttribute("preload") ?? "").trim().toLowerCase();
		if (preload == "none" && !element.hasAttribute("autoplay") && !wantPlay) return;
		var key = computeSourceKey();
		if (key == "" || key == sourceKey) return;
		load();
	}

	// Sync attributes (called from paint() or attribute changes).
	public function sync() {
		if (disposed) return;
		var key = computeSourceKey();
		if (key != sourceKey && key != "") {
			var preload = (element.getAttribute("preload") ?? "").trim().toLowerCase();
			if (preload != "none" || element.hasAttribute("autoplay") || wantPlay) load();
		}
		syncFlags();
	}

	function computeSourceKey():String {
		var s = element.getAttribute("src");
		if (s != null && s.trim() != "") return "attr:" + s.trim();
		var buf = new StringBuf();
		var child = element.firstChild;
		while (child != null) {
			if (child.nodeType == Node.ELEMENT_NODE) {
				var ce:Element = cast child;
				if (ce.localName == "source") {
					var cs = ce.getAttribute("src");
					if (cs != null && cs.trim() != "") {
						buf.add("src:");
						buf.add(cs.trim());
						buf.add("|");
						buf.add(ce.getAttribute("type") ?? "");
						buf.add(";");
					}
				}
			}
			child = child.nextSibling;
		}
		return buf.toString();
	}

	function collectCandidates():{urls:Array<String>, hasAny:Bool} {
		var urls:Array<String> = [];
		var hasAny = false;
		var base = element.ownerDocument != null ? element.ownerDocument.url : null;
		var s = element.getAttribute("src");
		if (s != null && s.trim() != "") {
			hasAny = true;
			urls.push(resolveUrl(base, s.trim()));
			return {urls: urls, hasAny: true};
		}
		var child = element.firstChild;
		while (child != null) {
			if (child.nodeType == Node.ELEMENT_NODE) {
				var ce:Element = cast child;
				if (ce.localName == "source") {
					var cs = ce.getAttribute("src");
					if (cs != null && cs.trim() != "") {
						hasAny = true;
						var t = ce.getAttribute("type");
						if (t == null || t.trim() == "" || canPlayType(t) != "") {
							urls.push(resolveUrl(base, cs.trim()));
						}
					}
				}
			}
			child = child.nextSibling;
		}
		return {urls: urls, hasAny: hasAny};
	}

	static function resolveUrl(base:Null<String>, raw:String):String {
		if (raw.startsWith("http://") || raw.startsWith("https://") || raw.startsWith("data:") || raw.startsWith("blob:") || raw.startsWith("file://")) {
			return raw;
		}
		if (base != null && base != "" && base != "about:blank") {
			return CssUrl.resolve(base, raw);
		}
		return raw;
	}

	public function load() {
		if (disposed) return;
		gen++;
		var myGen = gen;
		closePlayer();
		rejectPlayWaiters("AbortError", "The load() call aborted the play() request.");
		readyState = HAVE_NOTHING;
		videoWidth = 0;
		videoHeight = 0;
		ended = false;
		seeking = false;
		errorCode = 0;
		errorMessage = "";
		currentSrc = "";
		lastErr = null;
		timeSent = -1.0;
		maxPlayed = 0.0;
		if (!paused) {
			paused = true;
		}

		sourceKey = computeSourceKey();
		var found = collectCandidates();
		candidates = found.urls;
		candidateIdx = 0;

		if (candidates.length == 0) {
			networkState = found.hasAny ? NETWORK_NO_SOURCE : NETWORK_EMPTY;
			return;
		}
		tryCandidate(myGen);
	}

	function tryCandidate(myGen:Int) {
		if (disposed || myGen != gen) return;
		if (candidateIdx >= candidates.length) {
			networkState = NETWORK_NO_SOURCE;
			errorCode = MEDIA_ERR_SRC_NOT_SUPPORTED;
			errorMessage = lastErr ?? "No supported media source";
			fire("error");
			rejectPlayWaiters("NotSupportedError", errorMessage);
			return;
		}
		var url = candidates[candidateIdx++];
		currentSrc = url;
		networkState = NETWORK_LOADING;
		fire("loadstart");

		// (media-src, where the document has policies: blocked, the candidate fails as a network error)
		var doc = element.ownerDocument, fetching = helder.engine.dom.Policies.fetching;
		if (doc.csp != null && fetching != null && fetching(doc, element, element.localName == "audio" ? "audio" : "video", url)) {
			lastErr = "Refused by the Content Security Policy: " + url;
			tryCandidate(myGen);
			return;
		}

		if (url.startsWith("data:")) {
			var bytes = decodeDataUrl(url);
			if (bytes == null || bytes.length == 0) {
				lastErr = "Invalid data URL";
				tryCandidate(myGen);
			} else {
				openSource(new MemorySource(bytes), myGen);
			}
			return;
		}

		if (url.startsWith("http://") || url.startsWith("https://") || url.startsWith("blob:")) {
			if (fetchUrl == null) {
				lastErr = "No network media fetcher configured";
				tryCandidate(myGen);
				return;
			}
			fetchUrl(element.ownerDocument, url, bytes -> {
				if (disposed || myGen != gen) return;
				if (bytes == null || bytes.length == 0) {
					lastErr = "Failed to fetch media: " + url;
					tryCandidate(myGen);
					return;
				}
				openSource(new MemorySource(bytes), myGen);
			});
			return;
		}

		// Local file path or file:// URL
		var path = url.startsWith("file://") ? decodeFilePath(url) : url;
		#if (hxmc.target == "wasm32-wasi")
		openSource(helder.web.media.WebSource.of(url), myGen);
		#else
		if (sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path)) {
			openSource(new FileSource(path), myGen);
		} else {
			lastErr = "Media file not found: " + path;
			tryCandidate(myGen);
		}
		#end
	}

	function openSource(source:ByteSource, myGen:Int) {
		if (disposed || myGen != gen) {
			source.close();
			return;
		}
		var p = player = Player.open(source);
		p.loop = element.hasAttribute("loop");
		p.muted = muted;
		p.volume = volume;
		if (playbackRate > 0) p.rate = playbackRate;

		p.onLoaded = () -> {
			if (disposed || p != player || myGen != gen) return;
			var v = p.video;
			if (v != null) {
				var turned = v.rotation == 90 || v.rotation == 270;
				videoWidth = turned ? v.height : v.width;
				videoHeight = turned ? v.width : v.height;
				if (onVisualSize != null) onVisualSize(videoWidth, videoHeight);
			}
			networkState = NETWORK_IDLE;
			readyState = HAVE_METADATA;
			fire("loadedmetadata");
			if (pendingTime > 0) {
				p.seek(pendingTime, true);
				pendingTime = 0;
			}
			if (v == null) {
				// Audio-only: ready immediately without waiting for a video frame
				readyState = HAVE_ENOUGH_DATA;
				fire("loadeddata");
				fire("canplay");
				fire("canplaythrough");
				maybeStartPlayback();
			} else {
				// Video: decode first frame and start playback if autoplay/play requested
				if (wantPlay || (!userPaused && element.hasAttribute("autoplay"))) {
					p.play();
				}
				tick();
			}
			if (onWake != null) onWake();
		};
		p.onFrame = () -> {
			if (disposed || p != player || myGen != gen) return;
			tick();
			if (onWake != null) onWake();
		};
		p.onEnded = () -> {
			if (disposed || p != player || myGen != gen) return;
			ended = true;
			paused = true;
			wantPlay = false;
			fire("timeupdate");
			fire("ended");
		};
		p.onError = e -> {
			if (disposed || p != player || myGen != gen) return;
			closePlayer();
			lastErr = e;
			if (candidateIdx < candidates.length) {
				tryCandidate(myGen);
			} else {
				networkState = NETWORK_NO_SOURCE;
				errorCode = MEDIA_ERR_DECODE;
				errorMessage = e;
				fire("error");
				rejectPlayWaiters("NotSupportedError", e);
			}
		};
		tick();
	}

	function maybeStartPlayback() {
		var p = player;
		if (p == null || disposed) return;
		if (wantPlay || !paused || (!userPaused && element.hasAttribute("autoplay"))) {
			var wasPaused = paused;
			paused = false;
			ended = false;
			wantPlay = false;
			p.play();
			if (wasPaused) fire("play");
			fire("playing");
			resolvePlayWaiters();
			tick();
		}
	}

	public function play(?onResolve:Void->Void, ?onReject:(String, String) -> Void) {
		if (disposed) {
			if (onReject != null) onReject("AbortError", "Media element is disposed.");
			return;
		}
		userPaused = false;
		var key = computeSourceKey();
		if (networkState == NETWORK_EMPTY || (key != sourceKey && key != "")) {
			load();
		}
		wantPlay = true;
		if (networkState == NETWORK_EMPTY || (networkState == NETWORK_NO_SOURCE && candidates.length == 0)) {
			wantPlay = false;
			if (onReject != null) onReject("NotSupportedError", "The element has no supported sources.");
			return;
		}
		var wasPaused = paused;
		paused = false;
		ended = false;
		if (wasPaused) fire("play");

		if (player != null && readyState >= HAVE_CURRENT_DATA) {
			player.play();
			wantPlay = false;
			fire("playing");
			tick();
			if (onResolve != null) onResolve();
		} else {
			if (onResolve != null || onReject != null) {
				playWaiters.push({resolve: onResolve, reject: onReject});
			}
			if (player != null && readyState >= HAVE_METADATA) {
				player.play();
				tick();
			}
		}
	}

	public function pause() {
		userPaused = true;
		wantPlay = false;
		rejectPlayWaiters("AbortError", "The play() request was interrupted by a call to pause().");
		if (!paused) {
			paused = true;
			if (player != null) player.pause();
			fire("pause");
		}
	}

	public function tick() {
		if (ticking || disposed || player == null) return;
		ticking = true;
		helder.engine.ui.Clock.add(_ -> step());
	}

	function step():Bool {
		var p = player;
		if (disposed || p == null) {
			ticking = false;
			return false;
		}
		if (!paused && p.video != null && (muted || p.audio == null) && p.shown != null && inView != null && !inView()) {
			if (!resting) {
				resting = true;
				p.pause();
			}
			return true;
		}
		if (resting) {
			resting = false;
			if (!paused) p.play();
		}
		var f = p.update();
		var t = p.time();
		if (f != null && readyState < HAVE_CURRENT_DATA) {
			readyState = HAVE_ENOUGH_DATA;
			fire("loadeddata");
			fire("canplay");
			fire("canplaythrough");
			maybeStartPlayback();
		}
		if (seeking && (f != null || p.video == null)) {
			seeking = false;
			fire("seeked");
			timeSent = t;
			fire("timeupdate");
		} else if (!paused && Math.abs(t - timeSent) >= 0.25) {
			timeSent = t;
			if (t > maxPlayed) maxPlayed = t;
			fire("timeupdate");
		}
		if (f != painted && f != null) {
			if (onVisualFrame != null) onVisualFrame();
		}
		var needFirstFrame = p.video != null && p.shown == null && p.error() == null;
		var going = p.playing() || needFirstFrame || seeking || (!p.loaded() && p.error() == null);
		if (!going) ticking = false;
		return going;
	}

	function resolvePlayWaiters() {
		if (playWaiters.length == 0) return;
		var list = playWaiters.copy();
		playWaiters.resize(0);
		for (w in list) if (w.resolve != null) w.resolve();
	}

	function rejectPlayWaiters(name:String, msg:String) {
		if (playWaiters.length == 0) return;
		var list = playWaiters.copy();
		playWaiters.resize(0);
		for (w in list) if (w.reject != null) w.reject(name, msg);
	}

	function fire(type:String) {
		if (disposed || !initialized) return;
		element.dispatchEvent(new Event(type, {}));
	}

	function closePlayer() {
		if (player != null) {
			player.close();
			player = null;
		}
		painted = null;
		ticking = false;
	}

	public function dispose() {
		if (disposed) return;
		disposed = true;
		gen++;
		closePlayer();
		rejectPlayWaiters("AbortError", "Media element disposed.");
		byElement.remove(element);
		live.remove(this);
		if (onDisposeVisual != null) onDisposeVisual();
	}

	static function decodeDataUrl(url:String):Null<Bytes> {
		var comma = url.indexOf(",");
		if (comma < 0) return null;
		var meta = url.substr(5, comma - 5).toLowerCase();
		var body = url.substr(comma + 1);
		if (meta.indexOf(";base64") >= 0) {
			return try Base64.decode(body) catch (_:Dynamic) null;
		}
		return Bytes.ofString(StringTools.urlDecode(body));
	}

	static function decodeFilePath(url:String):String {
		var p = url.substr(7);
		if (p.startsWith("localhost/")) p = p.substr(9);
		return try StringTools.urlDecode(p) catch (_:Dynamic) p;
	}
}
