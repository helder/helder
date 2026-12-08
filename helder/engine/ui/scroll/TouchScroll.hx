package helder.engine.ui.scroll;

// Ported from main's helder.engine.ui.gesture.TouchScroll (the node world's), onto
// the page's touch pointers (main's Gesture framework is owed: a helder API
// over Pointer Events).
//
// A touch's drag scrolling what is under where it started: once past the
// slop (10 points) the content follows the finger (ScrollHost.dragScroll at
// where it started: the nearest scroller that can move that way), and the
// press is cancelled (the page's pointercancel: no click); let go moving
// (its last move within 100 ms) it glides on at its speed (helder.core.input.Glide:
// 5% slower a frame; Android's Fling there), until it stops. A new touch
// stops a glide. Where the platform stretches past an end (Android 12's:
// android.Stretch) the drag and the glide go through it. Times in ms here,
// as the glides'.
class TouchScroll {
	static inline var SLOP = 10.0;

	final host:ScrollHost;
	final g:helder.core.input.Glide;
	// (Android's stretch past an end: none elsewhere)
	public final stretch:Null<Stretcher>;
	var id = -1;
	var startX = 0.0;
	var startY = 0.0;
	var lastX = 0.0;
	var lastY = 0.0;
	var active = false;
	var stepping = false;
	// (the axes it may pan: touch-action's, 1 x, 2 y)
	var axes = 3;

	public function new(host:ScrollHost, g:helder.core.input.Glide, ?stretch:Stretcher) {
		this.host = host;
		this.g = g;
		this.stretch = stretch;
	}

	public var gliding(get, never):Bool;

	inline function get_gliding():Bool
		return g.gliding;

	// a finger down at x, y (time: ms), the axes its element lets it pan
	// (touch-action's: 1 x, 2 y, 0 none, not followed): followed while it is the only one
	public function down(pointer:Int, x:Float, y:Float, time:Float, axes = 3) {
		if (id >= 0 || axes == 0) return;
		this.axes = axes;
		g.start(time);
		id = pointer;
		startX = lastX = x;
		startY = lastY = y;
		active = false;
	}

	// its move: whether the drag scrolls (the press then cancelled)
	public function move(pointer:Int, x:Float, y:Float, time:Float):Bool {
		if (pointer != id) return false;
		var px = axes & 1 != 0, py = axes & 2 != 0;
		if (!active) {
			var tx = px ? x - startX : 0, ty = py ? y - startY : 0;
			if (Math.sqrt(tx * tx + ty * ty) <= SLOP) return false;
			active = true;
		}
		// (the content follows: the scroll the other way, on the axes it may pan)
		var ddx = px ? lastX - x : 0, ddy = py ? lastY - y : 0;
		lastX = x;
		lastY = y;
		g.move(ddx, ddy, time);
		if (stretch != null) stretch.drag(startX, startY, ddx, ddy) else host.dragScroll(startX, startY, ddx, ddy);
		return true;
	}

	// let go (or cancelled): its glide, a stretch held springing back at its speed
	public function up(pointer:Int, time:Float, cancelled:Bool):Bool {
		if (pointer != id) return false;
		id = -1;
		if (!active) return false;
		active = false;
		if (stretch != null && stretch.held()) {
			stretch.release(cancelled ? 0 : stretch.speedOf(g, time));
			return true;
		}
		if (!cancelled && g.release(time)) glide();
		return true;
	}

	// a glide's steps on the host's clock
	function glide() {
		if (stepping) return;
		stepping = true;
		host.requestFrame();
		host.animate(t -> {
			if (!g.gliding) return stepping = false;
			if (g.step(host.clock() * 1000)) {
				// (where it stretches: a glide into an end stops there, its speed absorbed)
				if (stretch != null) {
					if (!stretch.glide(startX, startY, g.dx, g.dy, g)) g.stop();
				} else
					host.dragScroll(startX, startY, g.dx, g.dy);
			}
			return stepping = g.gliding;
		});
	}

	public function stop()
		g.stop();
}

// A platform's stretch past a scroller's end under a touch's drag and
// glide (android.Stretch); what the page draws it as: stretchOf
interface Stretcher {
	function drag(x:Float, y:Float, dx:Float, dy:Float):Void;
	function held():Bool;
	// the drag's speed along the stretch's axis at its release (points a second)
	function speedOf(g:helder.core.input.Glide, time:Float):Float;
	function release(v:Float):Void;
	function glide(x:Float, y:Float, dx:Float, dy:Float, g:helder.core.input.Glide):Bool;
	// how far s is stretched on an axis (a scale's part, signed: past its start negative)
	function of(s:Scroller, x:Bool):Float;
}
