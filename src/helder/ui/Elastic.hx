package helder.ui;

import helder.os.ScrollPhase;

// A scroller's offsets as the wheel and the trackpad move them: a wheel's
// notch glided (Glide), a trackpad's gesture followed, and past an edge
// the content following with resistance (Apple's rubber band: the
// overscroll o shown as d (1 - 1 / (o c / d + 1)), c 0.55, d the
// scroller's size), springing back to the edge as the gesture and its
// momentum end. set takes the offsets shown, outside 0 to max while
// stretched.
class Elastic {
	public var gliding(get, never):Bool;
	public var toX(get, never):Float;
	public var toY(get, never):Float;
	// whether it shows past an edge
	public var stretched(default, null) = false;

	final set:(x:Float, y:Float) -> Void;
	final glide:Glide;
	// (where the gesture would be with no resistance)
	var rawX = 0.0;
	var rawY = 0.0;

	public function new(set:(x:Float, y:Float) -> Void, ?animate:(Float->Bool)->Void) {
		this.set = set;
		glide = new Glide((x, y) -> {
			rawX = x;
			rawY = y;
			shown(x, y, false);
		}, animate);
	}

	inline function get_gliding()
		return glide.gliding;

	inline function get_toX()
		return glide.toX;

	inline function get_toY()
		return glide.toY;

	public function stop()
		glide.stop();

	// a notch glided on by dx, dy from x, y, within 0 to max
	public function by(x:Float, y:Float, dx:Float, dy:Float, maxX:Float, maxY:Float):Bool
		return glide.by(x, y, dx, dy, maxX, maxY);

	// a trackpad's step (its phase and its momentum's, ScrollPhase) from x, y
	// shown: on, with resistance past an edge (w, h: the scroller's size);
	// at the gesture's end, or its momentum's, back to the edge
	public function scroll(x:Float, y:Float, dx:Float, dy:Float, maxX:Float, maxY:Float, w:Float, h:Float, phase:Int, momentum:Int) {
		glide.stop();
		if (!stretched) {
			rawX = x;
			rawY = y;
		}
		rawX += dx;
		rawY += dy;
		shown(band(rawX, maxX, w), band(rawY, maxY, h), true);
		if (phase == ScrollPhase.Ended || phase == ScrollPhase.Cancelled || momentum == ScrollPhase.Ended || momentum == ScrollPhase.Cancelled)
			release(maxX, maxY);
	}

	// back to the edge it is past, sprung
	public function release(maxX:Float, maxY:Float) {
		if (!stretched) return;
		var x = lastX, y = lastY;
		rawX = x;
		rawY = y;
		if (!glide.by(x, y, 0, 0, maxX, maxY)) shown(Math.max(0, Math.min(x, maxX)), Math.max(0, Math.min(y, maxY)), false);
	}

	// (the offsets shown last)
	var lastX = 0.0;
	var lastY = 0.0;

	function shown(x:Float, y:Float, gesture:Bool) {
		lastX = x;
		lastY = y;
		stretched = gesture ? rawX != x || rawY != y : stretched && glide.gliding;
		set(x, y);
	}

	// (a raw offset as shown: past 0 or max, with resistance over a size d)
	public static function band(r:Float, max:Float, d:Float):Float
		return r < 0 ? -rubber(-r, d) : r > max ? max + rubber(r - max, d) : r;

	static inline function rubber(o:Float, d:Float):Float
		return d * (1 - 1 / (o * 0.55 / d + 1));
}
