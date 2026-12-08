package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.canvas.ShapedRun;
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
	// push a GPU destination-in mask group onto ui for a masked layer's state
	function pushMask(painter:BoxPainter, ui:UiPainter, state:Int):Void;
}

// (circular: its corners' radii alike across and down; bounds: x0, y0, x1, y1)
@:structInit
class ClipShape {
	public var path:Path;
	public var evenOdd:Bool;
	public var circular:Bool;
	public var bounds:Array<Float>;
}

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

// A context drawn apart, or a mask's coverage, and what it was drawn from:
// numbers, and what it read, styles and glyphs by what they hold (a box
// tree made again makes them again), the rest itself
class MaskedImage {
	public var image:Null<Bitmap> = null;
	public var coverage:Null<haxe.io.Bytes> = null;
	public var maskImage:Null<helder.web.image.Image> = null;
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
		for (k in 0...refs.length) if (refs[k] != o.refs[k] && !alike(refs[k], o.refs[k])) return false;
		return true;
	}

	static function alike(a:Null<{}>, b:Null<{}>):Bool {
		if (a == null || b == null) return false;
		var k = Std.downcast(a, MaskStyle), l = Std.downcast(b, MaskStyle);
		if (k != null) return l != null && k.alike(l);
		var s = Std.downcast(a, BoxStyle), t = Std.downcast(b, BoxStyle);
		if (s != null) return t != null && s.paintsAs(t);
		var r = Std.downcast(a, ShapedRun), q = Std.downcast(b, ShapedRun);
		if (r == null || q == null || r.face != q.face || r.size != q.size || r.scaleX != q.scaleX || r.skew != q.skew || r.bold != q.bold
			|| r.palette != q.palette || r.text != q.text || r.count != q.count) return false;
		for (i in 0...r.count) if (r.id(i) != q.id(i) || r.x(i) != q.x(i) || r.y(i) != q.y(i) || r.start(i) != q.start(i) || r.end(i) != q.end(i)) return false;
		return true;
	}
}

// (a style as its mask is drawn from it: another that masks the same, its opacity or what it paints animated, the same)
class MaskStyle {
	static final READ = ("mask-image mask-size mask-position mask-repeat mask-clip mask-origin mask-mode mask-composite color clip-path"
		+ " border-top-width border-right-width border-bottom-width border-left-width padding-top padding-right padding-bottom"
		+ " padding-left").split(" ");

	final style:BoxStyle;
	var read:Null<String> = null;

	public function new(style)
		this.style = style;

	public function alike(o:MaskStyle):Bool
		return style == o.style || style.css != null && o.style.css != null && text() == o.text();

	function text():String {
		var t = read, css = style.css;
		return t != null ? t : read = [for (p in READ) css.text(p)].join(";");
	}
}
