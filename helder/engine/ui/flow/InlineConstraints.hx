package helder.engine.ui.flow;

// What an InlineContent is laid out in: the available inline size, and
// where floats are, the line's offset and width at a height y for a line
// of a height (null: the whole width at every line); the containing
// block's direction (-1: the content's root's). Where floats shorten a
// line so that its first piece does not fit, the line moves down (CSS 2.1
// §9.5): to floatEdge(y), the next y below y where the floats beside the
// lines change (infinity: they do not), or without it a pixel at a time,
// until it fits or the floats end. exactMetrics: the fonts' ascent,
// descent and line gap as they are, and leading and vertical-align
// unrounded, as print wants them (WeasyPrint's); otherwise rounded as
// Chromium rounds them (whole pixels, LayoutUnit's 1/64), as the screen
// and the reftests do.
class InlineConstraints {
	public var width:Float;
	public var lineWidth:Null<(y:Float, height:Float) -> {offset:Float, width:Float}>;
	public var floatEdge:Null<(y:Float) -> Float>;
	// (where the floats on a side end: a br's clear puts the line after it there)
	public var clearance:Null<(side:String, before:Float) -> Float> = null;
	// (the piece the first line ends at, a ::first-line's content before it: -1 none)
	public var firstLineEnd = -1;
	public var direction:Int;
	public var exactMetrics = false;
	// (a quirks mode document's: a box with no text on a line, nor vertical edges, of line-height 0 there, the
	// root's strut too, the Quirks Mode Standard §3.3)
	public var quirks = false;
	// (a block inside one line-clamp cuts: the lines left to it, 0 its own style's)
	public var clamp = 0;
	// (a block's own layout: the glyphs of its plain text not placed, made from the content when asked,
	// BlockLines' LazyText; a hit test's lines have theirs)
	public var lazyText = false;

	public function new(width:Float, ?lineWidth:(y:Float, height:Float) -> {offset:Float, width:Float}, direction = -1, ?floatEdge:(y:Float) -> Float) {
		this.width = width;
		this.lineWidth = lineWidth;
		this.direction = direction;
		this.floatEdge = floatEdge;
	}
}
