package helder.engine.ui.flow;

import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxTexts.BoxPosition;

// A block container's lines kept for hit testing, carets and selection
// (InlineLayout's, in its boxes' positions through InlineContent): its content and
// what it was laid out in, laid out again on the first question (the floats beside it
// stay where they were). Its coordinates are its fragment's: the lines'
// origin at x, y in it.
class BlockText {
	public final content:InlineContent;
	public final fragment:Int;
	public final x:Float;
	public final y:Float;
	// the width the lines were laid out in: what percentages in them resolve against
	public final width:Float;

	// (beside floats, or below them after a br's clear: the constraints as they were, their callbacks the floats';
	// else none kept, a block's few fields made into them when asked)
	final constraints:Null<InlineConstraints>;
	final direction:Int;
	final exact:Bool;
	final firstLineEnd:Int;
	final quirks:Bool;
	final clamp:Int;

	public function new(content:InlineContent, constraints:InlineConstraints, keep:Bool, fragment:Int, x:Float, y:Float) {
		this.content = content;
		this.constraints = keep ? constraints : null;
		width = constraints.width;
		direction = constraints.direction;
		exact = constraints.exactMetrics;
		firstLineEnd = constraints.firstLineEnd;
		quirks = constraints.quirks;
		clamp = constraints.clamp;
		this.fragment = fragment;
		this.x = x;
		this.y = y;
	}

	// (the lines of the blocks asked last, laid out again into layouts reused: a few kept, not one a block a hover
	// went over)
	static inline var KEPT = 32;
	static final texts:Array<Null<BlockText>> = [];
	static final laid:Array<InlineLayout> = [];
	static final generations:Array<Int> = [];
	static var next = 0;
	static final scratch = new InlineConstraints(0);

	function lines():InlineLayout {
		var cons = constraints;
		if (cons == null) {
			cons = scratch;
			cons.width = width;
			cons.direction = direction;
			cons.exactMetrics = exact;
			cons.firstLineEnd = firstLineEnd;
			cons.quirks = quirks;
			cons.clamp = clamp;
		}
		var k = texts.indexOf(this), generation = content.shaper.generation;
		// (laid out for it already, its shaped words still kept: as it was, beside floats too)
		if (k >= 0 && generations[k] == generation) return laid[k];
		if (k < 0) {
			k = next;
			next = (next + 1) % KEPT;
			texts[k] = this;
			if (laid.length <= k) laid.push(new InlineLayout());
			// (another block's before: laid out again, whatever its own cache's key says)
			@:privateAccess laid[k].laidWidth = Math.NaN;
		}
		generations[k] = generation;
		return laid[k].layout(content, cons);
	}

	// The position nearest (px, py) in the fragment: a text box and the offset in its text (an atomic's 0 or 1).
	public function hit(px:Float, py:Float):Null<BoxPosition> {
		var h = lines().hitTest(px - x, py - y);
		if (h.item < 0) return null;
		var p = content.position(h.offset);
		return p.box == null ? null : {box: p.box, offset: p.offset};
	}

	// A position's unit in the content; -1: not in it.
	public inline function unitOf(box:Box, offset:Int):Int
		return content.unitOf(box, offset);

	// The caret before a unit, in the fragment.
	public function caret(unit:Int):{x:Float, y:Float, height:Float} {
		var c = lines().caret(unit);
		return {x: x + c.x, y: y + c.y, height: c.height};
	}

	// The rectangles of the units from...to, in the fragment.
	public function selection(from:Int, to:Int):Array<{x:Float, y:Float, width:Float, height:Float}>
		return [for (r in lines().selection(from, to)) {x: x + r.x, y: y + r.y, width: r.width, height: r.height}];
}
