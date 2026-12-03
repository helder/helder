package helder.platform.android;

import helder.engine.ui.scroll.Scroller;
import helder.engine.ui.scroll.ScrollHost;

// Ported from main's helder.engine.ui.Stretch (the node world's), onto Scroller
// and ScrollHost.
//
// A touch's drag past a scroller's end stretching it, as Android 12's
// EdgeEffect does, ported as Flutter's StretchingOverscrollIndicator ports
// it (Ui.stretch: UiWindow's on Android): the push past the end over the
// view's length (d, at most 1) stretches it by 0.016 (d + 1 - e^(-d e /
// 0.33)), drawn as a scale along its axis anchored at that end; pulled back,
// the stretch gives first; let go, or a fling into the end (its speed
// absorbed), it springs back (natural frequency 24.657, damping 0.98, its
// time 0.8 of the spring's: Android's). TouchScroll's drag and glide go
// through it.
class Stretch implements helder.engine.ui.scroll.TouchScroll.Stretcher {
	static inline var INTENSITY = 0.016;
	static final SCALAR = Math.exp(1) / 0.33;
	static inline var FLING_FRICTION = 1 / 6000;
	static inline var ABSORB_FRICTION = 1 / 3000;
	static inline var MAX_FLING = 0.5;
	static inline var MAX_ABSORB = 1.25;
	static inline var FREQUENCY = 24.657;
	static inline var DAMPING = 0.98;
	static inline var TIME = 0.8;

	final ui:ScrollHost;
	// the scroller stretched, on which axis, the push past its end (points, the scroll's way), its stretch
	var node:Null<Scroller> = null;
	var alongX = false;
	var pushed = 0.0;
	var amount = 0.0;
	// a spring back: from when, from where, at what speed
	var springAt = -1.0;
	var from = 0.0;
	var speed = 0.0;
	var springing = false;

	public function new(ui:ScrollHost)
		this.ui = ui;

	// how far n is stretched along axis x (signed: past its start negative)
	public function of(n:Scroller, x:Bool):Float
		return n == node && x == alongX ? amount : 0;

	// a drag's move by dx, dy at x, y (the scroll's way): a stretch held
	// pulled back first, then the scroll, what it could not scroll pushing
	// past the end
	public function drag(x:Float, y:Float, dx:Float, dy:Float) {
		springing = false;
		if (node != null && pushed != 0) {
			var d = alongX ? dx : dy;
			if (d * pushed < 0) {
				var left = pushed + d;
				if (left * pushed > 0) {
					set(left);
					if (alongX) dx = 0 else dy = 0;
				} else {
					set(0);
					if (alongX) dx = left else dy = left;
				}
			}
		}
		var r = ui.dragScroll(x, y, dx, dy);
		if (r == null) return;
		var over = r.scroller, sideways = Math.abs(dx) > Math.abs(dy), e = sideways ? r.overX : r.overY;
		if (e == 0) return;
		if (node != over || alongX != sideways) {
			node = over;
			alongX = sideways;
			pushed = 0;
		}
		set(pushed + e);
	}

	// (the push past the end set, the stretch from it: Flutter's pull)
	function set(p:Float) {
		pushed = p;
		var n = node;
		if (n == null) return;
		var view = n.viewSize(alongX);
		var d = Math.min(1, Math.abs(p) / Math.max(1, view));
		var s = INTENSITY * d + INTENSITY * (1 - Math.exp(-d * SCALAR));
		amount = p < 0 ? -s : p > 0 ? s : 0;
		// (its scale drawn where the scroller is: the page's frame)
		ui.requestFrame();
	}

	// whether a drag holds a stretch (let go, it springs back: no fling)
	public function held():Bool
		return node != null && pushed != 0;

	// let go at speed (points a second, the scroll's way, along the stretch's axis)
	// (the drag's speed along the stretch's axis: Android's Fling's, none from another glide)
	public function speedOf(g:helder.core.input.Glide, time:Float):Float {
		#if (!helder.os || helder.os == "android")
		if (Std.isOfType(g, helder.platform.android.Fling)) {
			var v = (cast g : helder.platform.android.Fling).velocity(time);
			return alongX ? v.x : v.y;
		}
		#end
		return 0;
	}

	public function release(v:Float) {
		if (node == null) return;
		pushed = 0;
		spring(Math.max(-MAX_FLING, Math.min(MAX_FLING, v * FLING_FRICTION)));
	}

	// a glide's move: whether it goes on (into an end, its speed absorbed: no)
	public function glide(x:Float, y:Float, dx:Float, dy:Float, g:helder.core.input.Glide):Bool {
		var r = ui.dragScroll(x, y, dx, dy), along = Math.abs(dx) > Math.abs(dy);
		var over = r == null ? null : r.scroller, e = r == null ? 0.0 : along ? r.overX : r.overY;
		if (over == null || e == 0) return true;
		var vx = 0.0, vy = 0.0;
		#if (!helder.os || helder.os == "android")
		if (Std.isOfType(g, helder.platform.android.Fling)) {
			var f:helder.platform.android.Fling = cast g;
			vx = f.speedX;
			vy = f.speedY;
		}
		#end
		node = over;
		alongX = along;
		pushed = 0;
		var v = along ? vx : vy;
		spring(Math.max(-MAX_ABSORB, Math.min(MAX_ABSORB, v * ABSORB_FRICTION)));
		return false;
	}

	// the spring back from the stretch, at speed v (stretch a second)
	function spring(v:Float) {
		if (amount == 0 && v == 0) {
			node = null;
			return;
		}
		from = amount;
		speed = v * TIME;
		springAt = ui.clock();
		if (springing) return;
		springing = true;
		ui.animate(t -> {
			if (!springing || node == null) return springing = false;
			var w0 = FREQUENCY * TIME, z = DAMPING, wd = w0 * Math.sqrt(1 - z * z), dt = ui.clock() - springAt;
			var a = Math.exp(-z * w0 * dt), s = a * (from * Math.cos(wd * dt) + (speed + z * w0 * from) / wd * Math.sin(wd * dt));
			ui.requestFrame();
			if (dt > 0.05 && Math.abs(s) < 1e-4) {
				amount = 0;
				node = null;
				return springing = false;
			}
			amount = s;
			return true;
		});
	}

	// (a scroller gone)
	public function reset() {
		springing = false;
		node = null;
		amount = pushed = 0;
	}
}
