package helder.js.dom;

import helder.engine.media.MediaController;
import helder.js.Groups;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function boot(url = "https://example.com/page/") {
	Seed.libInit();
	Groups.installEvery();
	Eval.install();
	var doc = new helder.engine.dom.DOMImplementation().createHTMLDocument();
	doc.url = url;
	Dom.adopt(doc);
	return doc;
}

function tests() {
	afterEach(() -> {
		MediaController.fetchUrl = null;
		MediaController.disposeDocument(null);
	});

	describe("HTMLMediaElement / HTMLVideoElement / HTMLAudioElement", () -> {
		test("constants, defaults, TimeRanges, and Audio constructor", () -> {
			boot();
			var res:String = Eval.run('
				var v = document.createElement("video");
				var a = document.createElement("audio");
				var a2 = new Audio();
				var out = [];
				out.push(v instanceof HTMLVideoElement);
				out.push(v instanceof HTMLMediaElement);
				out.push(a instanceof HTMLAudioElement);
				out.push(a instanceof HTMLMediaElement);
				out.push(a2 instanceof HTMLAudioElement);
				out.push(a2.preload);
				out.push(HTMLMediaElement.HAVE_NOTHING, HTMLMediaElement.HAVE_METADATA, HTMLMediaElement.HAVE_CURRENT_DATA, HTMLMediaElement.HAVE_FUTURE_DATA, HTMLMediaElement.HAVE_ENOUGH_DATA);
				out.push(HTMLMediaElement.NETWORK_EMPTY, HTMLMediaElement.NETWORK_IDLE, HTMLMediaElement.NETWORK_LOADING, HTMLMediaElement.NETWORK_NO_SOURCE);
				out.push(v.paused, v.ended, v.seeking, v.readyState, v.networkState);
				out.push(Number.isNaN(v.duration), v.currentTime, v.volume, v.muted, v.defaultMuted, v.playbackRate);
				out.push(v.videoWidth, v.videoHeight, v.currentSrc, v.error === null);
				out.push(v.buffered.length, v.played.length, v.seekable.length);
				var trErr = "";
				try { v.buffered.start(0); } catch (e) { trErr = e.name; }
				out.push(trErr);
				out.join("|");
			');
			equals(res, "true|true|true|true|true|auto|0|1|2|3|4|0|1|2|3|true|false|false|0|0|true|0|1|false|false|1|0|0||true|0|0|0|IndexSizeError");
		});

		test("reflected attributes, volume validation, and volumechange/ratechange events", () -> {
			boot();
			var res:String = Eval.run('
				var v = document.createElement("video");
				var events = [];
				v.addEventListener("volumechange", () => events.push("vol:" + v.volume + ":" + v.muted));
				v.addEventListener("ratechange", () => events.push("rate:" + v.playbackRate));
				v.poster = "thumb.jpg";
				v.playsInline = true;
				v.autoplay = true;
				v.loop = true;
				v.controls = true;
				v.volume = 0.5;
				v.muted = true;
				v.defaultMuted = true;
				v.playbackRate = 1.5;
				var volErr = "";
				try { v.volume = 1.5; } catch (e) { volErr = e.name; }
				[
					v.poster, v.getAttribute("poster"),
					v.playsInline, v.hasAttribute("playsinline"),
					v.autoplay, v.loop, v.controls, v.defaultMuted,
					volErr,
					events.join(",")
				].join("|");
			');
			equals(res, "https://example.com/page/thumb.jpg|thumb.jpg|true|true|true|true|true|true|IndexSizeError|vol:0.5:false,vol:0.5:true,rate:1.5");
		});

		// (video plays natively only: wasm has no video decoders)
		#if (hxmc.target != "wasm32-wasi")
		test("canPlayType reports supported video and audio containers/codecs", () -> {
			boot();
			var res:String = Eval.run('
				var v = document.createElement("video");
				[
					v.canPlayType("video/mp4"),
					v.canPlayType("video/mp4; codecs=\\"avc1.42E01E, mp4a.40.2\\""),
					v.canPlayType("video/mp4; codecs=\\"av01.0.04M.08\\""),
					v.canPlayType("audio/mp4"),
					v.canPlayType("audio/mpeg"),
					v.canPlayType("audio/aac"),
					v.canPlayType("audio/wav"),
					v.canPlayType("audio/flac"),
					v.canPlayType("video/webm; codecs=\\"vp9, opus\\""),
					v.canPlayType("video/ogg"),
					v.canPlayType("text/html"),
					v.canPlayType("")
				].join("|");
			');
			equals(res, "maybe|probably|probably|maybe|probably|maybe|maybe|probably|probably|||");
		});

		test("source selection picks first playable <source> and falls back on fetch failure", () -> {
			var doc = boot("https://cdn.example.com/app/index.html");
			var requested:Array<String> = [];
			MediaController.fetchUrl = (_, url, done) -> {
				requested.push(url);
				// Fail all fetches to verify fallback order and error event
				done(null);
			};
			var res:String = Eval.run('
				var v = document.createElement("video");
				var evs = [];
				v.addEventListener("loadstart", () => evs.push("loadstart:" + v.currentSrc));
				v.addEventListener("error", () => evs.push("error:" + v.networkState + ":" + (v.error ? v.error.code : 0)));
				var s0 = document.createElement("source");
				s0.src = "clip.ogv";
				s0.type = "video/ogg";
				var s1 = document.createElement("source");
				s1.src = "clip-av1.mp4";
				s1.type = "video/mp4; codecs=\\"av01.0.04M.08\\"";
				var s2 = document.createElement("source");
				s2.src = "clip-h264.mp4";
				s2.type = "video/mp4";
				v.appendChild(s0);
				v.appendChild(s1);
				v.appendChild(s2);
				v.load();
				evs.join("|");
			');
			equals(requested.join(","), "https://cdn.example.com/app/clip-av1.mp4,https://cdn.example.com/app/clip-h264.mp4");
			equals(res, "loadstart:https://cdn.example.com/app/clip-av1.mp4|loadstart:https://cdn.example.com/app/clip-h264.mp4|error:3:4");
			MediaController.disposeDocument(doc);
		});
		#end

		test("play() returns Promise, rejects with NotSupportedError when empty, and pause() aborts pending play", () -> {
			var doc = boot("https://example.com/");
			// Hold fetch pending so play() stays pending until pause() aborts it
			MediaController.fetchUrl = (_, _, _) -> {};
			var res:String = Eval.run('
				var out = [];
				var vEmpty = document.createElement("video");
				var p1 = vEmpty.play();
				out.push(p1 instanceof Promise);
				p1.catch(e => out.push("empty:" + e.name));

				var v = document.createElement("video");
				v.addEventListener("play", () => out.push("ev:play"));
				v.addEventListener("pause", () => out.push("ev:pause"));
				v.src = "hero.mp4";
				var p2 = v.play();
				p2.catch(e => out.push("abort:" + e.name));
				out.push("pausedAfterPlay:" + v.paused);
				v.pause();
				out.push("pausedAfterPause:" + v.paused);
				out.join("|");
			');
			// Drain microtasks so Promise .catch handlers run
			helder.js.Promises.drain();
			var finalOut:String = Eval.run('out.join("|")');
			assert(StringTools.startsWith(res, "true|"));
			equals(finalOut, "true|ev:play|pausedAfterPlay:false|ev:pause|pausedAfterPause:true|empty:NotSupportedError|abort:AbortError");
			MediaController.disposeDocument(doc);
			equals(MediaController.anyActive(), false);
		});
	});
}
