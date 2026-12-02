package helder.engine.ui;

// A scroll glided to rather than jumped to: a mouse wheel's notches where
// the platform glides them (macOS: the event's eased), the keys' scrolls.
// As Chromium's ScrollOffsetAnimationCurve: 12 frames (at 60 a second) for
// 120 points or less, down to 6 for 480 or more; a notch while gliding goes
// on from its speed to the new end, so that a wheel turned on flows; from
// rest it eases in and out. It runs on the screen's clock, from its first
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
	public static inline function ease(k:Float, s:Float):Float
		return s * k * (1 - k) * (1 - k) + k * k * (3 - 2 * k);

	static inline function rate(k:Float, s:Float):Float
		return s * (1 - k) * (1 - 3 * k) + 6 * k * (1 - k);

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
		slope = d2 > 0 ? Math.max(0, Math.min(3, (vx * ex + vy * ey) / d2 * length)) : 0;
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
