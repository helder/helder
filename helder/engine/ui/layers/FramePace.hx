package helder.engine.ui.layers;

// When the compositor draws a frame of its own (Compositor.idle), at t: not
// while the program's frame is due (it drained within 0.6 of a period), nor
// while it paints one (painting: from its last drain, at the paint's start,
// until it is adopted, three periods at most), nor while the program wakes
// for the input it was handed (asleep: its turn not begun). Drawn
// meanwhile, a frame at newer offsets than the program's would be shown,
// then the program's, scrolled back (the helder-browser's scroll jumping).
class FramePace {
	public static function draws(t:Float, drained:Float, painting:Bool, period:Float, turn:Bool, routedAt:Float):Bool
		return !(t - drained < period * 0.6 || painting && t - drained < period * 3 || !turn && drained > routedAt && t - routedAt < period * 0.6);
}
