package helder.ui.layers;

import helder.os.Event as OsEvent;
import helder.ui.draw.Layer;

// The compositor's copy of the page's scrollers (the viewport's and its
// scroll containers', as its last frame drew them: adopt), moved by the
// wheel and trackpad scrolls the main thread hands it as it reads them
// (route), a wheel's notches glided (Glide on its own steps, ticked by
// step), so that scrolling keeps the display's pace while the program is
// busy. The offsets go back to the program at its next turn (drain); one
// the program set itself, since, wins. A scroll is the program's where a
// wheel listener may cancel it (EventTarget.wheels). Not thread safe by
// itself: the compositor calls it under its lock.
class ScrollMirror {
	// the window's points to its pixels, as the last frame had them
	public var scale(default, null) = 1.0;
	// whether a glide moves: steps go on
	public var moving(get, never):Bool;

	final frames:Array<MirrorFrame> = [];
	final byLayer = new haxe.ds.ObjectMap<Layer, MirrorFrame>();
	final steps:Array<Float->Bool> = [];

	public function new() {}

	inline function get_moving():Bool
		return steps.length > 0;

	// the program's last frame: its scrollers, their offsets (the
	// mirror's kept where it moved them since its last drain)
	public function adopt(f:CompositeFrame) {
		scale = f.scale;
		frames.resize(0);
		var seen = new haxe.ds.ObjectMap<Layer, Bool>();
		for (i in 0...f.layers.length) {
			var l = f.layers[i], m = byLayer.get(l);
			if (m == null) byLayer.set(l, m = new MirrorFrame(l, this));
			m.parent = f.parents[i] < 0 ? null : byLayer.get(f.layers[f.parents[i]]);
			m.maxX = f.ranges[4 * i + 1];
			m.maxY = f.ranges[4 * i + 3];
			for (k in 0...4)
				m.clip[k] = f.clips[4 * i + k];
			if (!m.dirty && !m.elastic.stretched) {
				m.elastic.stop();
				m.x = f.offsets[2 * i];
				m.y = f.offsets[2 * i + 1];
			}
			frames.push(m);
			seen.set(l, true);
		}
		for (l in [for (l in byLayer.keys()) l])
			if (!seen.exists(l)) byLayer.remove(l);
	}

	// a scroll's event as it is read: whether it is the mirror's (e.routed 1)
	public function route(e:OsEvent):Bool {
		e.routed = 0;
		if (e.kind != Scroll || helder.dom.EventTarget.wheels > 0 || frames.length == 0) return false;
		var dx = e.deltaX / scale, dy = e.deltaY / scale;
		// (Shift turns a vertical wheel sideways, as browsers do)
		if (e.mods & helder.os.Mods.SHIFT != 0 && dx == 0) {
			dx = dy;
			dy = 0;
		}
		var px = e.x / scale, py = e.y / scale, i = frames.length, pad = e.phase != 0 || e.momentum != 0;
		// (a trackpad's: the innermost under it that moves, else stretched, the one stretched first; the viewport at last)
		var at:Null<MirrorFrame> = null;
		while (i-- > 0) {
			var m = frames[i];
			if (!m.under(px, py)) continue;
			if (m.can(dx, dy) || pad && m.elastic.stretched) {
				at = m;
				break;
			}
		}
		if (at == null && pad) at = frames[0];
		if (at == null) return false;
		var m = at;
		if (pad) m.elastic.scroll(m.x, m.y, dx, dy, m.maxX, m.maxY, m.clip[2] - m.clip[0], m.clip[3] - m.clip[1], e.phase, e.momentum) else if (e.eased)
			m.elastic.by(m.x, m.y, dx, dy, m.maxX, m.maxY) else {
			m.elastic.stop();
			m.set(clamp(m.x + dx, m.maxX), clamp(m.y + dy, m.maxY));
		}
		e.routed = 1;
		return true;
	}

	// a vsync at t (seconds): the glides' steps run
	public function step(t:Float) {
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

	@:allow(helder.ui.layers.MirrorFrame) function animate(s:Float->Bool)
		steps.push(s);

	static inline function clamp(v:Float, max:Float):Float
		return v < 0 ? 0 : v > max ? max : v;
}

// (a scroller in the mirror: its offsets, how far it scrolls, its clip in
// the coordinates of the content it is in, the scroller that content is in)
@:allow(helder.ui.layers)
class MirrorFrame {
	public final layer:Layer;
	public var x(default, null) = 0.0;
	public var y(default, null) = 0.0;
	var maxX = 0.0;
	var maxY = 0.0;
	final clip = [0.0, 0.0, 0.0, 0.0];
	var parent:Null<MirrorFrame> = null;
	// (moved since the last drain)
	var dirty = false;
	final elastic:helder.ui.Elastic;

	function new(l:Layer, m:ScrollMirror) {
		layer = l;
		elastic = new helder.ui.Elastic(set, @:privateAccess m.animate);
	}

	function set(x:Float, y:Float) {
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
		var fx = elastic.gliding ? elastic.toX : x, fy = elastic.gliding ? elastic.toY : y;
		return dx < 0 && fx > 0 || dx > 0 && fx < maxX || dy < 0 && fy > 0 || dy > 0 && fy < maxY;
	}
}
