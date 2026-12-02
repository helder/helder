package helder.engine.media.ui;

import helder.web.media.video.VideoFrame;
import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.web.media.*;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.draw.Renderer;
import helder.engine.ui.draw.TextureCanvas;

// HTML's <video> in a window's document: its content a Player's frame
// (VideoTexture: the frame turned to RGB in a pass of its own, then drawn
// fitted in the content box, contain by default, object-fit's cover or
// fill as the fit attribute says), its natural size the picture's,
// upright, 300 x 150 until it is known. src is a path (in a browser a
// URL); autoplay, loop and muted are its attributes. Its media events
// the DOM's, at the element: loadeddata, timeupdate, ended, error. While
// it plays the animation clock ticks it, the frame due drawn. Its
// controls, until HTMLMediaElement's: Video.of(element).play() and pause().
class Video extends ReplacedContent {
	public var player(default, null):Null<Player>;
	final element:Element;
	var src:Null<String> = null;
	var texture:Null<VideoTexture> = null;
	var painted:Null<VideoFrame> = null;
	var queued = -1;
	var ticking = false;
	var timeSent = -1.0;
	final id = -(++ids) - 2000000;

	static var ids = 0;

	function new(el:Element) {
		element = el;
		resize(300, 150);
	}

	// a <video> made (HtmlRenderer's factory): its content
	public static function attach(el:Element):Element {
		ReplacedContent.set(el, new Video(el));
		return el;
	}

	// the video an element shows (null: none)
	public static function of(el:Element):Null<Video>
		return Std.downcast(ReplacedContent.of(el), Video);

	function flag(name:String):Bool
		return element.hasAttribute(name);

	// (its attributes read: another src opened, the player's flags set)
	function sync() {
		var s = element.getAttribute("src");
		if (s != src) {
			src = s;
			open(s);
		}
		var p = player;
		if (p != null) {
			p.loop = flag("loop");
			p.muted = flag("muted");
		}
	}

	function fire(type:String)
		element.dispatchEvent(new helder.engine.dom.Event(type, {}));

	function open(s:Null<String>) {
		close();
		if (s == null || s == "") return;
		var source:ByteSource = #if (hxmc.target == "wasm32-wasi") WebSource.of(s) #else new FileSource(s) #end;
		var p = player = Player.open(source);
		p.loop = flag("loop");
		p.muted = flag("muted");
		p.onLoaded = () -> {
			if (p != player) return;
			var v = p.video;
			if (v != null) {
				var turned = v.rotation == 90 || v.rotation == 270;
				resize(turned ? v.height : v.width, turned ? v.width : v.height);
			}
			fire("loadeddata");
			if (flag("autoplay")) play();
			tick();
		};
		p.onEnded = () -> fire("ended");
		p.onError = e -> fire("error");
		p.onFrame = tick;
	}

	public function play() {
		var p = player;
		if (p == null) return;
		p.play();
		fire("play");
		tick();
	}

	public function pause() {
		var p = player;
		if (p == null) return;
		p.pause();
		fire("pause");
		tick();
	}

	// to t seconds (exact: the frame due then; else its keyframe, sooner)
	public function seek(t:Float, exact = true) {
		var p = player;
		if (p == null) return;
		p.seek(t, exact);
		tick();
	}

	// (the clock's step: the frame due, the time; on while it plays, or a seek is under way)
	function tick() {
		if (ticking) return;
		ticking = true;
		helder.engine.ui.Clock.add(_ -> {
			var p = player;
			if (p == null) return ticking = false;
			var f = p.update(), t = p.time();
			if (t != timeSent) {
				timeSent = t;
				fire("timeupdate");
			}
			if (f != painted) repaint();
			var going = p.playing() || p.shown == null && p.error() == null || p.shown != null && Math.abs(p.shown.time - t) > 1e-6 && t < p.duration();
			if (!going) ticking = false;
			return going;
		});
		repaint();
	}

	public function paint(painter:Painter, x:Float, y:Float, width:Float, height:Float) {
		sync();
		var p = player;
		if (p == null || width <= 0 || height <= 0) return;
		var up = Std.downcast(painter, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var canvas = up.canvas, f = p.shown;
		var g = Std.downcast(canvas, TextureCanvas), r = Renderer.of(canvas);
		if (f == null || g == null || r == null) return;
		painted = f;
		if (texture == null) texture = new VideoTexture(r.device);
		var t = texture, rotation = p.video == null ? 0 : p.video.rotation;
		if (queued != r.passKey) {
			queued = r.passKey;
			if (!t.prepare(f, rotation)) return;
			r.beforePass(t.record);
		}
		var c = t.target;
		if (c == null) return;
		var iw = t.width, ih = t.height, fit = element.getAttribute("fit") ?? "contain";
		var k = fit == "cover" ? Math.max(width / iw, height / ih) : Math.min(width / iw, height / ih);
		var dw = fit == "fill" ? width : iw * k, dh = fit == "fill" ? height : ih * k;
		var dx = x + (width - dw) / 2, dy = y + (height - dh) / 2, cut = dw > width + 1e-6 || dh > height + 1e-6;
		if (cut) canvas.pushClip(x, y, width, height, 0);
		g.gpuTexture(c, id, dx, dy, dw, dh);
		if (cut) canvas.popClip();
	}

	function close() {
		if (player != null) player.close();
		player = null;
		painted = null;
	}

	// lets go of the player and its texture
	public function dispose() {
		close();
		if (texture != null) texture.dispose();
		texture = null;
	}
}
