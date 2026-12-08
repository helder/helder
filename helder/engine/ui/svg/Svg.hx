package helder.engine.ui.svg;

import helder.engine.canvas.Canvas;
import helder.engine.canvas.Matrix;
import helder.engine.canvas.Painter;
import helder.engine.canvas.Path;
import helder.engine.css.CssStyles;
import helder.engine.dom.Element;
import helder.core.Color;
import helder.web.image.Image;

// An SVG drawing: an svg element's shapes as the engine styled them, an
// inline one's (a document's own cascade) or an SVG image's (its text a
// document of its own, its <style> sheets, style attributes and
// presentation attributes cascaded: SvgTree), drawn into any Painter as
// paths (a PDF's vectors) or into an Image at any size (the viewBox fitted
// as preserveAspectRatio says, xMidYMid meet by default), sized as CSS
// sizes an image (naturalWidth, naturalHeight, ratio). What is drawn and
// what not: SvgTree.
@:typescript(opaque)
class Svg {
	// the intrinsic size: width and height, else the viewBox's, else 300 by 150
	public final width:Float;
	public final height:Float;
	// its natural size as CSS sizes a replaced element (Images 3 §4): width
	// and height where given as absolute lengths (NaN: none), the ratio of
	// both, else the viewBox's (NaN: none)
	public var naturalWidth(default, null) = Math.NaN;
	public var naturalHeight(default, null) = Math.NaN;
	public var ratio(default, null) = Math.NaN;

	final viewBox:Null<SvgBox>;
	// preserveAspectRatio: align (0, 0.5 or 1 on each axis; null: none) and slice
	final alignX:Null<Float>;
	final alignY:Null<Float>;
	final slice:Bool;
	// (null until drawn, an inline one's: a script that measures between its changes draws none of them)
	@:isVar var root(get, null):SvgGroup;
	// (the element and its styles, what root is made of; kept to build again at another viewport's size, its percentages resolved there)
	var source:Null<{el:Element, styles:CssStyles}> = null;
	var sized:Null<{w:Float, h:Float, root:SvgGroup}> = null;

	function new(width, height, viewBox, alignX, alignY, slice, root) {
		this.width = width;
		this.height = height;
		this.viewBox = viewBox;
		this.alignX = alignX;
		this.alignY = alignY;
		this.slice = slice;
		this.root = root;
	}

	function get_root():SvgGroup {
		if (root == null) {
			root = build(viewBox?.w ?? width, viewBox?.h ?? height);
			if (viewBox != null) source = null;
		}
		return root;
	}

	// (one that cannot be made draws nothing: its page is being painted)
	function build(w:Float, h:Float):SvgGroup
		return try SvgTree.sized(source.el, source.styles, w, h) catch (_:Dynamic) new SvgGroup(new Matrix(), 1);

	// an SVG document's text: its outermost svg element's drawing
	public static function read(text:String):Svg
		return SvgTree.read(text);

	// an svg element's drawing, its elements' paint as styles computed it
	public static function of(el:Element, styles:CssStyles):Svg
		return SvgTree.of(el, styles);

	// the drawing at width by height pixels (its intrinsic size by
	// default), currentColor painted color (black)
	public function render(?width:Int, ?height:Int, color:Color = Color.BLACK):Image {
		final w:Int = width ?? Std.int(Math.ceil(this.width)), h:Int = height ?? Std.int(Math.ceil(this.height));
		final canvas = new Canvas(w, h);
		new SvgCanvas(canvas, color).group(root, viewport(0, 0, w, h));
		final img = Image.ofBitmap(canvas.bitmap);
		@:privateAccess img.drawing = {svg: this, color: color};
		return img;
	}

	// The drawing into a painter, in the w by h box at x, y of its current
	// transform's units, clipped to it (an outermost svg's overflow is
	// hidden): as paths and paints, a PDF's vectors. currentColor painted
	// color (0xAARRGGBB).
	public function paint(p:Painter, x:Float, y:Float, w:Float, h:Float, color:Int) {
		if (w <= 0 || h <= 0) return;
		p.save();
		final box = new Path();
		box.rect(x, y, w, h);
		p.clip(box);
		// (no viewBox: user units as the box's, the viewport clipping them, SVG 2 §8.2; percentages of the box)
		if (viewBox == null) {
			final other = source != null && (w != width || h != height);
			if (other && (sized == null || sized.w != w || sized.h != h)) sized = {w: w, h: h, root: build(w, h)};
			new SvgCanvas(p, color).group(other ? sized.root : root, new Matrix(1, 0, 0, 1, x, y));
		} else
			new SvgCanvas(p, color).group(root, viewport(x, y, w, h));
		p.restore();
	}

	// (the viewport: the viewBox fitted, or the user units at the intrinsic size)
	function viewport(x:Float, y:Float, w:Float, h:Float):Matrix {
		if (viewBox == null) return new Matrix(w / width, 0, 0, h / height, x, y);
		final sx = w / viewBox.w, sy = h / viewBox.h;
		if (alignX == null) return new Matrix(sx, 0, 0, sy, x - viewBox.x * sx, y - viewBox.y * sy);
		final s = slice ? Math.max(sx, sy) : Math.min(sx, sy);
		final tx = (w - viewBox.w * s) * alignX, ty = (h - viewBox.h * s) * alignY;
		return new Matrix(s, 0, 0, s, x + tx - viewBox.x * s, y + ty - viewBox.y * s);
	}
}

enum SvgPaint {
	None;
	Rgba(c:Int);
	Current;
	Gradient(g:SvgGradient);
}

// a linear (x1, y1 to x2, y2) or radial gradient (the circle cx, cy, r, its
// focus fx, fy) in the shape's bounding box (0 to 1) or user units, then
// its transform; spread: 0 pad, 1 reflect, 2 repeat; stops at offsets 0 to 1
class SvgGradient {
	public var linear = true;
	public var x1 = 0.0;
	public var y1 = 0.0;
	public var x2 = 1.0;
	public var y2 = 0.0;
	public var cx = 0.5;
	public var cy = 0.5;
	public var r = 0.5;
	public var fx = 0.5;
	public var fy = 0.5;
	public var boundingBox = true;
	public var matrix = new Matrix();
	public var spread = 0;
	public final offsets:Array<Float> = [];
	public final colors:Array<Color> = [];

	public function new() {}

	// (one read back: SvgData; n x1 y1 x2 y2 cx cy r fx fy)
	@:noCompletion public static function of(linear:Bool, n:Array<Float>, boundingBox:Bool, matrix:Matrix, spread:Int, offsets:Array<Float>, colors:Array<Color>):SvgGradient {
		final g = new SvgGradient();
		g.linear = linear;
		g.x1 = n[0];
		g.y1 = n[1];
		g.x2 = n[2];
		g.y2 = n[3];
		g.cx = n[4];
		g.cy = n[5];
		g.r = n[6];
		g.fx = n[7];
		g.fy = n[8];
		g.boundingBox = boundingBox;
		g.matrix = matrix;
		g.spread = spread;
		for (o in offsets) g.offsets.push(o);
		for (c in colors) g.colors.push(c);
		return g;
	}
}

// the painting properties, as inherited
class SvgStyle {
	public var fill:SvgPaint = Rgba(0xFF000000);
	public var stroke:SvgPaint = None;
	public var fillOpacity = 1.0;
	public var strokeOpacity = 1.0;
	public var strokeWidth = 1.0;
	// 0 butt, 1 round, 2 square
	public var cap = 0;
	// 0 miter, 1 round, 2 bevel
	public var join = 0;
	public var miterLimit = 4.0;
	public var evenOdd = false;
	// the dashes' and gaps' lengths (null: a solid line), from offset along the path
	public var dashes:Null<Array<Float>> = null;
	public var dashOffset = 0.0;
	// what currentColor is where the color property sets it (else the painter's)
	public var color:Null<Color> = null;

	public function new() {}

	// (one read back: SvgData)
	@:noCompletion public static function of(fill:SvgPaint, stroke:SvgPaint, fillOpacity:Float, strokeOpacity:Float, strokeWidth:Float, cap:Int, join:Int,
			miterLimit:Float, evenOdd:Bool, dashes:Null<Array<Float>>, dashOffset:Float, color:Null<Color>):SvgStyle {
		final s = new SvgStyle();
		s.fill = fill;
		s.stroke = stroke;
		s.fillOpacity = fillOpacity;
		s.strokeOpacity = strokeOpacity;
		s.strokeWidth = strokeWidth;
		s.cap = cap;
		s.join = join;
		s.miterLimit = miterLimit;
		s.evenOdd = evenOdd;
		s.dashes = dashes;
		s.dashOffset = dashOffset;
		s.color = color;
		return s;
	}

	public function copy():SvgStyle
		return of(fill, stroke, fillOpacity, strokeOpacity, strokeWidth, cap, join, miterLimit, evenOdd, dashes, dashOffset, color);
}

typedef SvgClip = Array<{path:Array<Float>, matrix:Matrix, evenOdd:Bool}>;

class SvgGroup {
	public final matrix:Matrix;
	public final opacity:Float;
	public final children:Array<Any> = [];
	// what it is clipped to (in its units, after its matrix): shapes' paths
	// and transforms, filled by the first one's rule; null: not clipped
	public var clip:Null<SvgClip> = null;

	public function new(matrix, opacity) {
		this.matrix = matrix;
		this.opacity = opacity;
	}

	// a rectangle as a clip
	public static function box(x:Float, y:Float, w:Float, h:Float):SvgClip
		return [{path: [0, x, y, 1, x + w, y, 1, x + w, y + h, 1, x, y + h, 3], matrix: new Matrix(), evenOdd: false}];
}

class SvgShape {
	// the path: 0 move (x, y), 1 line (x, y), 2 cubic (c1, c2, to), 3 close
	public final path:Array<Float>;
	public final matrix:Matrix;
	public final style:SvgStyle;
	public final opacity:Float;

	public function new(path, matrix, style, opacity) {
		this.path = path;
		this.matrix = matrix;
		this.style = style;
		this.opacity = opacity;
	}
}

@:structInit class SvgBox {
	public var x:Float;
	public var y:Float;
	public var w:Float;
	public var h:Float;
}
