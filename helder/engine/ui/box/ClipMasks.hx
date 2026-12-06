package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.ui.box.BoxStyle.BackgroundParts;

// What paint and hit testing ask of clip-path and masks (ClipMask's, where
// a program can show one: BoxPainter.clipMask).
interface ClipMasks {
	// clip-path's shape over a border box (x, y, width, height); null: none
	function shape(s:BoxStyle, rect:Array<Float>):Null<ClipShape>;
	// whether it has a mask that is drawn
	function masked(s:BoxStyle):Bool;
	// the steps of a layer's context drawn apart, clipped and masked, then on p as an image
	function draw(painter:BoxPainter, p:Painter, state:Int, from:Int, to:Int):Void;
}

// (circular: its corners' radii alike across and down; bounds: x0, y0, x1, y1)
typedef ClipShape = {path:Path, evenOdd:Bool, circular:Bool, bounds:Array<Float>}

// mask's lists, as a background's, and its own two
class MaskParts {
	public final parts:BackgroundParts;
	public final operators:Array<Array<helder.engine.css.CssTerm>>;
	public final modes:Array<Array<helder.engine.css.CssTerm>>;

	public function new(parts, operators, modes) {
		this.parts = parts;
		this.operators = operators;
		this.modes = modes;
	}
}

// A context drawn apart, and what it was drawn from
class MaskedImage {
	public var image:Null<Bitmap> = null;
	@:allow(helder.engine.ui.box.UiPainter) var age = 0;

	final numbers:Array<Float>;
	final refs:Array<Null<{}>>;

	public function new(numbers, refs) {
		this.numbers = numbers;
		this.refs = refs;
	}

	public function same(o:MaskedImage):Bool {
		if (numbers.length != o.numbers.length || refs.length != o.refs.length) return false;
		for (k in 0...numbers.length) if (numbers[k] != o.numbers[k]) return false;
		for (k in 0...refs.length) if (refs[k] != o.refs[k]) return false;
		return true;
	}
}
