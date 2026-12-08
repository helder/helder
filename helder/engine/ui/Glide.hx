package helder.engine.ui;

// A scroll glided to rather than jumped to: a mouse wheel's notches where
// the platform glides them (macOS: the event's eased), the keys' scrolls.
// Chromium's ScrollOffsetAnimationCurve, its numbers: 12 frames (at 60 a
// second) for 120 points or less, down to 6 for 480 or more, over
// cubic-bezier(0.42, 0, 0.58, 1); a notch while gliding goes on from its
// speed to the new end (the first control point on that slope), in no more
// than 2.5 times what that speed takes. It runs on the screen's clock, from its first
// tick (the clock's now is the last tick's, long ago when it was idle).
class Glide {
	public var gliding(default, null) = false;
	// a glide's own length (seconds; 0: by its distance, Chromium's): main's ScrollGlide.fixed
	public var fixed = 0.0;
	// where it is heading
	public var toX(default, null) = 0.0;
	public var toY(default, null) = 0.0;

	final set:(x:Float, y:Float) -> Void;
	// (what runs its steps: the screen's clock, else the compositor's mirror)
	final animate:Null<(Float->Bool)->Void>;
	var fromX = 0.0;
	var fromY = 0.0;
	// (its start, its length, its curve's slope at the start; the last tick's time)
	var at = -1.0;
	var length = 0.2;
	var slope = 0.0;
	var last = -1.0;

	public function new(set:(x:Float, y:Float) -> Void, ?animate:(Float->Bool)->Void) {
		this.set = set;
		this.animate = animate;
	}

	// a glide's length for a distance (points)
	public static function duration(distance:Float):Float {
		var frames = 12 + (Math.abs(distance) - 120) * (6 - 12) / (480 - 120);
		return Math.max(6, Math.min(12, frames)) / 60;
	}

	// the curve, 0 to 1 over k (0 to 1), starting at slope s (0: from rest), ending at rest
	public static function ease(k:Float, s:Float):Float {
		var t = param(k), u = 1 - t;
		return 3 * u * u * t * X1 * s + 3 * u * t * t + t * t * t;
	}

	// (its slope at k)
	static function rate(k:Float, s:Float):Float {
		var t = param(k), u = 1 - t;
		var dx = 3 * u * u * X1 + 6 * u * t * (X2 - X1) + 3 * t * t * (1 - X2);
		var dy = 3 * u * u * X1 * s + 6 * u * t * (1 - X1 * s);
		return dy / dx;
	}

	static inline var X1 = 0.42;
	static inline var X2 = 0.58;

	// (the Bézier's parameter where its x is k: Newton's steps, its x steep everywhere)
	static function param(k:Float):Float {
		if (k <= 0) return 0;
		if (k >= 1) return 1;
		var t = k;
		for (_ in 0...6) {
			var u = 1 - t;
			t -= (3 * u * u * t * X1 + 3 * u * t * t * X2 + t * t * t - k) / (3 * u * u * X1 + 6 * u * t * (X2 - X1) + 3 * t * t * (1 - X2));
		}
		return t;
	}

	// glides on by dx, dy from x, y (or from where it heads), within 0 to max: whether it moves
	public function by(x:Float, y:Float, dx:Float, dy:Float, maxX:Float, maxY:Float):Bool {
		var tx = clamp((gliding ? toX : x) + dx, maxX), ty = clamp((gliding ? toY : y) + dy, maxY);
		if (!gliding && tx == x && ty == y) return false;
		// (its speed now, points a second, carried into the new curve)
		var vx = 0.0, vy = 0.0;
		if (gliding && at >= 0 && last >= 0) {
			var k = Math.min(1, Math.max(0, (last - at) / length)), r = rate(k, slope) / length;
			vx = (toX - fromX) * r;
			vy = (toY - fromY) * r;
		}
		var ex = tx - x, ey = ty - y, d2 = ex * ex + ey * ey;
		length = fixed > 0 ? fixed : duration(Math.max(Math.abs(ex), Math.abs(ey)));
		// (its speed along the way left, as a share of it a second)
		var along = d2 > 0 ? (vx * ex + vy * ey) / d2 : 0.0;
		if (fixed == 0 && along > 0) length = Math.min(length, 2.5 / along);
		slope = d2 > 0 ? Math.max(-1000, Math.min(1000, along * length)) : 0;
		fromX = x;
		fromY = y;
		toX = tx;
		toY = ty;
		at = gliding ? last : -1;
		if (!gliding) {
			gliding = true;
			if (animate != null) animate(step) else Clock.add(step);
		}
		return true;
	}

	// stopped where it is (a press, a scroll of another kind)
	public function stop()
		gliding = false;

	static inline function clamp(v:Float, max:Float):Float
		return v < 0 ? 0 : v > max ? max : v;

	function step(t:Float):Bool {
		if (!gliding) return false;
		if (at < 0) at = t;
		last = t;
		var k = Math.min(1, Math.max(0, (t - at) / length)), e = ease(k, slope);
		set(fromX + (toX - fromX) * e, fromY + (toY - fromY) * e);
		if (k < 1) return true;
		gliding = false;
		return false;
	}
}
