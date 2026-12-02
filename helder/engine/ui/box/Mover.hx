package helder.engine.ui.box;

// A box the compositor moves between the page's frames (main's
// helder.engine.ui.Mover, its sticky part, on boxes): a fixed one kept where the
// viewport is as it scrolls, a sticky one kept within its scrollport by
// its insets as that scrolls (Sticky's). Taken once the paint order is made
// (DocumentView.mover), immutable, so that its move at any offset of its
// scroller (offset) is the same on the page's thread (its frames, its hit
// testing) and the compositor's. Its painting is a layer of its own (a
// PaintOrder.MOVER state), drawn moved by it.
class Mover {
	public final fixed:Bool;
	// the scroller whose offset moves it: its scroll key; null, the viewport
	public final scroller:Null<{}>;
	// (a sticky box's: Sticky's data; and its move there at a scroll of 0, its layout's)
	final stick:Null<Array<Float>>;
	final laidX:Float;
	final laidY:Float;

	function new(fixed:Bool, scroller:Null<{}>, stick:Null<Array<Float>>) {
		this.fixed = fixed;
		this.scroller = scroller;
		this.stick = stick;
		laidX = stick == null ? 0 : helder.engine.ui.flow.Sticky.stuck(stick, 0, 0);
		laidY = stick == null ? 0 : helder.engine.ui.flow.Sticky.stuck(stick, 1, 0);
	}

	// a fixed box's, kept where the viewport is
	public static function anchored():Mover
		return new Mover(true, null, null);

	// a sticky box's, from what Sticky kept of it (port: its scrollport's box, null the viewport)
	public static function sticky(data:Array<Float>, port:Null<Box>):Mover
		return new Mover(false, port == null ? null : Box.scrollKey(port), data);

	// its move from where it was laid out and painted, its scroller at sx, sy, into out
	public function offset(sx:Float, sy:Float, out:Array<Float>) {
		if (fixed) {
			out[0] = sx;
			out[1] = sy;
			return;
		}
		out[0] = helder.engine.ui.flow.Sticky.stuck(stick, 0, sx) - laidX;
		out[1] = helder.engine.ui.flow.Sticky.stuck(stick, 1, sy) - laidY;
	}
}
