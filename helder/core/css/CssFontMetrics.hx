package helder.core.css;

// The first available font's metrics for an element (Values 4 §6.1.1), in
// px at its font size: what ex, ch, cap and ic are, and line-height:
// normal. The engine that has fonts gives them (CssStyles.metrics).
@:structInit
class CssFontMetrics {
	// x-height (ex)
	public var ex:Float;
	// the advance of "0" (ch)
	public var ch:Float;
	// the cap height (cap)
	public var cap:Float;
	// the advance of "水" (ic)
	public var ic:Float;
	// line-height: normal (ascent, descent and line gap)
	public var lineHeight:Float;
}
