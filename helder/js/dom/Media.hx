package helder.js.dom;

import helder.core.Bitmap;
import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.media.MediaController;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

private class MediaErrorBox {
	public final code:Int;
	public final message:String;

	public function new(code:Int, message:String) {
		this.code = code;
		this.message = message;
	}
}

// Web DOM HTMLMediaElement / HTMLVideoElement / HTMLAudioElement / TimeRanges / MediaError
// bindings backed by helder.engine.media.MediaController.
@:access(helder.js.Builtins)
class Media {
	static inline function element(t:Dynamic):Element
		return self(t, Element);

	static function controller(t:Dynamic):MediaController
		return MediaController.getOrCreate(element(t));

	// the picture a <video> shows, of its own size (null: none yet)
	static function frame(el:Element):Null<Bitmap> {
		var c = MediaController.getOrCreate(el), p = c.player, f = p?.shown;
		if (f == null || c.readyState < MediaController.HAVE_CURRENT_DATA) return null;
		var b = helder.engine.media.ui.Video.toBitmap(f, p.video == null ? 0 : p.video.rotation);
		if (b == null || b.width >= c.videoWidth) return b;
		// (decoded smaller, for the size the page shows it at)
		p.video.reduced = false;
		return Canvases.resized(b, c.videoWidth, c.videoHeight, false);
	}

	static function makeTimeRanges(pairs:Array<Float>):JsObject {
		var p = proto("TimeRanges");
		var o = new JsDom(p, pairs);
		return o;
	}

	static function makeMediaError(code:Int, message:String):JsObject {
		var p = proto("MediaError");
		var o = new JsDom(p, new MediaErrorBox(code, message));
		return o;
	}

	public static function setup() {
		// ---- TimeRanges ----
		var tr = iface("TimeRanges", null);
		attr(tr, "length", t -> {
			var pairs:Array<Float> = self(t, Array);
			return int(pairs.length >> 1);
		});
		op(tr, "start", 1, (t, a) -> {
			var pairs:Array<Float> = self(t, Array);
			var idx = ulong(a[0]);
			var len = pairs.length >> 1;
			if (idx < 0 || idx >= len) throw new DOMException("Failed to execute 'start' on 'TimeRanges': The index provided (" + idx + ") is greater than or equal to the maximum bound (" + len + ").", "IndexSizeError");
			return pairs[idx << 1];
		});
		op(tr, "end", 1, (t, a) -> {
			var pairs:Array<Float> = self(t, Array);
			var idx = ulong(a[0]);
			var len = pairs.length >> 1;
			if (idx < 0 || idx >= len) throw new DOMException("Failed to execute 'end' on 'TimeRanges': The index provided (" + idx + ") is greater than or equal to the maximum bound (" + len + ").", "IndexSizeError");
			return pairs[(idx << 1) + 1];
		});

		// ---- MediaError ----
		var me = iface("MediaError", null);
		constant(me, "MEDIA_ERR_ABORTED", MediaController.MEDIA_ERR_ABORTED);
		constant(me, "MEDIA_ERR_NETWORK", MediaController.MEDIA_ERR_NETWORK);
		constant(me, "MEDIA_ERR_DECODE", MediaController.MEDIA_ERR_DECODE);
		constant(me, "MEDIA_ERR_SRC_NOT_SUPPORTED", MediaController.MEDIA_ERR_SRC_NOT_SUPPORTED);
		attr(me, "code", t -> int(self(t, MediaErrorBox).code));
		attr(me, "message", t -> self(t, MediaErrorBox).message);

		// ---- HTMLMediaElement ----
		var mediaEl = proto("HTMLMediaElement");
		constant(mediaEl, "NETWORK_EMPTY", MediaController.NETWORK_EMPTY);
		constant(mediaEl, "NETWORK_IDLE", MediaController.NETWORK_IDLE);
		constant(mediaEl, "NETWORK_LOADING", MediaController.NETWORK_LOADING);
		constant(mediaEl, "NETWORK_NO_SOURCE", MediaController.NETWORK_NO_SOURCE);
		constant(mediaEl, "HAVE_NOTHING", MediaController.HAVE_NOTHING);
		constant(mediaEl, "HAVE_METADATA", MediaController.HAVE_METADATA);
		constant(mediaEl, "HAVE_CURRENT_DATA", MediaController.HAVE_CURRENT_DATA);
		constant(mediaEl, "HAVE_FUTURE_DATA", MediaController.HAVE_FUTURE_DATA);
		constant(mediaEl, "HAVE_ENOUGH_DATA", MediaController.HAVE_ENOUGH_DATA);

		attr(mediaEl, "src", t -> element(t).hasAttribute("src") ? Reflections.url(element(t), element(t).getAttribute("src")) : "", (t, v) -> {
			var el = element(t);
			el.setAttribute("src", str(v));
			var c = MediaController.of(el);
			if (c != null) c.load();
		});
		attr(mediaEl, "currentSrc", t -> controller(t).currentSrc);
		attr(mediaEl, "networkState", t -> int(controller(t).networkState));
		attr(mediaEl, "readyState", t -> int(controller(t).readyState));
		attr(mediaEl, "preload", t -> {
			var raw = element(t).getAttribute("preload");
			if (raw == null) return "metadata";
			return switch StringTools.trim(raw).toLowerCase() {
				case "none": "none";
				case "metadata": "metadata";
				case "auto" | "": "auto";
				case _: "metadata";
			};
		}, (t, v) -> element(t).setAttribute("preload", str(v)));
		attr(mediaEl, "buffered", t -> makeTimeRanges(controller(t).bufferedRanges()));
		attr(mediaEl, "played", t -> makeTimeRanges(controller(t).playedRanges()));
		attr(mediaEl, "seekable", t -> makeTimeRanges(controller(t).seekableRanges()));
		attr(mediaEl, "seeking", t -> controller(t).seeking);
		attr(mediaEl, "currentTime", t -> controller(t).getCurrentTime(), (t, v) -> controller(t).setCurrentTime(num(v)));
		attr(mediaEl, "duration", t -> controller(t).getDuration());
		attr(mediaEl, "paused", t -> controller(t).paused);
		attr(mediaEl, "ended", t -> controller(t).ended);
		attr(mediaEl, "defaultPlaybackRate", t -> controller(t).defaultPlaybackRate, (t, v) -> {
			var r = num(v);
			if (!Math.isNaN(r) && Math.isFinite(r)) controller(t).defaultPlaybackRate = r;
		});
		attr(mediaEl, "playbackRate", t -> controller(t).playbackRate, (t, v) -> controller(t).playbackRate = num(v));
		attr(mediaEl, "volume", t -> controller(t).volume, (t, v) -> controller(t).volume = num(v));
		attr(mediaEl, "muted", t -> controller(t).muted, (t, v) -> controller(t).muted = bool(v));
		attr(mediaEl, "loop", t -> element(t).hasAttribute("loop"), (t, v) -> {
			var el = element(t);
			el.toggleAttribute("loop", bool(v));
			var c = MediaController.of(el);
			if (c != null) c.syncFlags();
		});
		attr(mediaEl, "autoplay", t -> element(t).hasAttribute("autoplay"), (t, v) -> {
			var el = element(t);
			el.toggleAttribute("autoplay", bool(v));
			if (bool(v)) {
				var c = MediaController.of(el);
				if (c != null) c.autoLoad();
			}
		});
		attr(mediaEl, "error", t -> {
			var c = controller(t);
			return c.errorCode == 0 ? null : makeMediaError(c.errorCode, c.errorMessage);
		});

		op(mediaEl, "load", 0, (t, _) -> {
			controller(t).load();
			return undef();
		});
		op(mediaEl, "canPlayType", 1, (t, a) -> {
			element(t);
			return MediaController.canPlayType(str(a[0]));
		});
		op(mediaEl, "pause", 0, (t, _) -> {
			controller(t).pause();
			return undef();
		});
		mediaEl.setOwn("play", Builtins.native("play", 0, (t, _, _) -> {
			Builtins.installPromise();
			var promise = new helder.js.Promises.JsPromise(helder.js.Promises.PromiseProto);
			try {
				var c = controller(t);
				c.play(
					() -> helder.js.Promises.resolve(promise, undef()),
					(name, msg) -> helder.js.Promises.reject(promise, toError(new DOMException(msg, name)))
				);
			} catch (e:Dynamic) {
				helder.js.Promises.reject(promise, toError(e));
			}
			return promise;
		}), 0);

		// ---- HTMLVideoElement ----
		var videoEl = proto("HTMLVideoElement");
		Canvases.video = frame;
		attr(videoEl, "videoWidth", t -> int(controller(t).videoWidth));
		attr(videoEl, "videoHeight", t -> int(controller(t).videoHeight));

		// ---- new Audio(src?) ----
		var audioEl = proto("HTMLAudioElement");
		var origAudioCtor = audioEl.getOwn("constructor");
		Builtins.constructor("Audio", 0, audioEl, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'Audio': Please use the 'new' operator.");
			var d = Dom.here();
			if (d == null) return error("TypeError", "No active document");
			var el:Element = d.createElement("audio");
			el.setAttribute("preload", "auto");
			if (!absent(arg(a, 0))) {
				el.setAttribute("src", str(a[0]));
				MediaController.getOrCreate(el).load();
			}
			return wrap(el);
		});
		if (origAudioCtor != null) audioEl.setOwn("constructor", origAudioCtor, Attr.HIDDEN);

		Builtins.publish();
	}
}
