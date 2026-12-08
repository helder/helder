package helder.engine.ui.layers;

import helder.core.input.Event as OsEvent;
import helder.engine.ui.draw.Layer;

// The compositor's copy of the page's scrollers (the viewport's and its
// scroll containers', as its last frame drew them: adopt), moved by the
// wheel and trackpad scrolls the main thread hands it as it reads them
// (route) by the page's own physics (a trackpad's gesture Trackpad's, a
// wheel's notches glided: Glide, on its own steps, ticked by step), so
// that scrolling keeps the display's pace while the program is busy. The
// offsets go back to the program at its next turn (drain); one the program
// set itself since its last frame wins (CompositeFrame.owns), and a frame
// drawn before a drain, from older offsets, moves nothing: the mirror's
// kept, back within the range. A scroll is the program's where a
// wheel listener may cancel it (EventTarget.wheels). Not thread safe by
// itself: the compositor calls it under its lock.
class ScrollMirror implements helder.engine.ui.scroll.ScrollHost {
	// the page's (UiWindow's): a trackpad's gestures as macOS's views take them, as GTK's kinetic scrolling does
	public var elastic = false;
	public var kinetic = false;
	final trackpad:helder.engine.ui.scroll.Trackpad;
	var now = 0.0;
	// the window's points to its pixels, as the last frame had them
	public var scale(default, null) = 1.0;
	// whether a glide moves: steps go on
	public var moving(get, never):Bool;

	final frames:Array<MirrorFrame> = [];
	final byLayer = new haxe.ds.ObjectMap<Layer, MirrorFrame>();
	final steps:Array<Float->Bool> = [];

	public function new()
		trackpad = new helder.engine.ui.scroll.Trackpad(this);

	// (ScrollHost's: its frames under a point, innermost first)
	@:noCompletion public function scrollersAt(x:Float, y:Float):Array<helder.engine.ui.scroll.Scroller>
		return [for (i in 0...frames.length) if (frames[frames.length - 1 - i].under(x, y)) (frames[frames.length - 1 - i] : helder.engine.ui.scroll.Scroller)];

	@:noCompletion public function clock():Float
		return now;

	@:noCompletion public function requestFrame() {}

	// (ScrollHost's: a drag's move at x, y by dx, dy, the innermost frame there that can move that way, else the outermost)
	@:noCompletion public function dragScroll(x:Float, y:Float, dx:Float, dy:Float):Null<{scroller:helder.engine.ui.scroll.Scroller, overX:Float, overY:Float}> {
		var at:Null<MirrorFrame> = null, i = frames.length;
		while (i-- > 0) if (frames[i].under(x, y) && frames[i].can(dx, dy)) {
			at = frames[i];
			break;
		}
		if (at == null && frames.length > 0) at = frames[0];
		if (at == null) return null;
		var nx = clamp(at.x + dx, at.maxX), ny = clamp(at.y + dy, at.maxY);
		var ox = at.x + dx - nx, oy = at.y + dy - ny;
		at.moved(nx, ny);
		return {scroller: at, overX: ox, overY: oy};
	}

	inline function get_moving():Bool
		return steps.length > 0;

	// the program's last frame: its scrollers, their offsets (the program's
	// where it set them itself, or a scroller seen first; else the mirror's,
	// within the range unless a trackpad holds it past it)
	public function adopt(f:CompositeFrame) {
		scale = f.scale;
		frames.resize(0);
		var seen = new haxe.ds.ObjectMap<Layer, Bool>();
		for (i in 0...f.layers.length) {
			var l = f.layers[i], m = byLayer.get(l), fresh = m == null;
			if (m == null) byLayer.set(l, m = new MirrorFrame(l, this));
			m.parent = f.parents[i] < 0 ? null : byLayer.get(f.layers[f.parents[i]]);
			m.maxX = f.ranges[4 * i + 1];
			m.maxY = f.ranges[4 * i + 3];
			for (k in 0...4)
				m.clip[k] = f.clips[4 * i + k];
			var x = f.offsets[2 * i], y = f.offsets[2 * i + 1];
			if (fresh || f.owns[i]) {
				if (x != m.x || y != m.y) m.glide.stop();
				m.x = x;
				m.y = y;
				m.dirty = false;
			} else if (!trackpad.holds(m) && (m.x < 0 || m.y < 0 || m.x > m.maxX || m.y > m.maxY)) m.moved(clamp(m.x, m.maxX), clamp(m.y, m.maxY));
			frames.push(m);
			seen.set(l, true);
		}
		for (l in [for (l in byLayer.keys()) l])
			if (!seen.exists(l)) byLayer.remove(l);
	}

	// a scroll's event as it is read: whether it is the mirror's (e.routed 1)
	public function route(e:OsEvent):Bool {
		e.routed = 0;
		if (e.kind != Scroll || helder.engine.dom.EventTarget.wheels > 0 || frames.length == 0) return false;
		var dx = e.deltaX / scale, dy = e.deltaY / scale;
		// (Shift turns a vertical wheel sideways, as browsers do)
		if (e.mods & helder.core.input.Mods.SHIFT != 0 && dx == 0) {
			dx = dy;
			dy = 0;
		}
		var px = e.x / scale, py = e.y / scale;
		// (a trackpad's gesture: Trackpad's, as the page's)
		if ((elastic || kinetic) && (e.phase != 0 || e.momentum != 0) && e.mods & helder.core.input.Mods.CONTROL == 0) {
			now = haxe.Timer.stamp();
			if (!trackpad.scroll(px, py, dx, dy, e.phase, e.momentum, now)) return false;
			e.routed = 1;
			return true;
		}
		var i = frames.length;
		while (i-- > 0) {
			var m = frames[i];
			if (!m.under(px, py) || !m.can(dx, dy)) continue;
			if (e.eased) m.glide.by(m.x, m.y, dx, dy, m.maxX, m.maxY) else {
				m.glide.stop();
				m.moved(clamp(m.x + dx, m.maxX), clamp(m.y + dy, m.maxY));
			}
			e.routed = 1;
			return true;
		}
		return false;
	}

	// a vsync at t (seconds): the glides' steps run
	public function step(t:Float) {
		now = t;
		var i = 0;
		while (i < steps.length)
			if (steps[i](t)) i++ else steps.splice(i, 1);
	}

	// the offsets it moved since the last drain, each to f (its layer, x, y)
	public function drain(f:(l:Layer, x:Float, y:Float) -> Void) {
		for (m in frames)
			if (m.dirty) {
				m.dirty = false;
				f(m.layer, m.x, m.y);
			}
	}

	// the offsets of l's scroller now (null: not one of its)
	public function offsets(l:Layer):Null<MirrorFrame>
		return byLayer.get(l);

	@:noCompletion public function animate(s:Float->Bool)
		steps.push(s);

	static inline function clamp(v:Float, max:Float):Float
		return v < 0 ? 0 : v > max ? max : v;
}

// (a scroller in the mirror: its offsets, how far it scrolls, its clip in
// the coordinates of the content it is in, the scroller that content is in)
@:allow(helder.engine.ui.layers)
class MirrorFrame implements helder.engine.ui.scroll.Scroller {
	public final layer:Layer;
	public var x(default, null) = 0.0;
	public var y(default, null) = 0.0;
	public var scrollX(get, never):Float;
	public var scrollY(get, never):Float;
	var maxX = 0.0;
	var maxY = 0.0;
	final clip = [0.0, 0.0, 0.0, 0.0];
	var parent:Null<MirrorFrame> = null;
	// (moved since the last drain)
	var dirty = false;
	final glide:helder.engine.ui.Glide;

	function new(l:Layer, m:ScrollMirror) {
		layer = l;
		glide = new helder.engine.ui.Glide(moved, @:privateAccess m.animate);
	}

	inline function get_scrollX():Float
		return x;

	inline function get_scrollY():Float
		return y;

	public function maxScroll(ax:Bool):Float
		return ax ? maxX : maxY;

	public function viewSize(ax:Bool):Float
		return ax ? clip[2] - clip[0] : clip[3] - clip[1];

	public function scrollsOn(ax:Bool):Bool
		return true;

	public function moved(x:Float, y:Float) {
		if (x == this.x && y == this.y) return;
		this.x = x;
		this.y = y;
		dirty = true;
	}

	// (whether the window's point is in its clip where the scrolls around it put it)
	function under(px:Float, py:Float):Bool {
		var dx = 0.0, dy = 0.0, p = parent;
		while (p != null) {
			dx += p.x;
			dy += p.y;
			p = p.parent;
		}
		return px >= clip[0] - dx && px < clip[2] - dx && py >= clip[1] - dy && py < clip[3] - dy;
	}

	// (whether it moves by dx, dy, where a glide heads)
	function can(dx:Float, dy:Float):Bool {
		var fx = glide.gliding ? glide.toX : x, fy = glide.gliding ? glide.toY : y;
		return dx < 0 && fx > 0 || dx > 0 && fx < maxX || dy < 0 && fy > 0 || dy > 0 && fy < maxY;
	}
}
