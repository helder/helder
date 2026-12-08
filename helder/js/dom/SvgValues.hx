package helder.js.dom;

import helder.core.Embed;
import helder.engine.canvas.Matrix;
import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.dom.canvas.DOMMatrix;
import helder.engine.ui.svg.SvgTree;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// A value an SVG attribute holds as a script sees it (SVGNumber, SVGLength,
// SVGAngle, SVGPoint, SVGTransform): its attribute's own (attr of el), one
// of a list's, or alone. Read from the attribute as it is asked for,
// written back as it changes.
class SvgValue {
	public var el:Null<Element>;
	public var list:Null<SvgList> = null;
	var attr:Null<String> = null;
	var fixed = false;
	var initial = "0";
	var script:Null<JsDom> = null;

	function new(el)
		this.el = el;

	// its value from text (false: not one)
	public function parse(s:String):Bool
		return false;

	public function toString():String
		return "";

	public function copy():SvgValue
		return null;

	public function object(type:String):JsDom
		return script ??= new JsDom(proto(type), this);

	// (its attribute's value now)
	function fresh() {
		if (list != null) list.sync();
		else if (attr != null && !parse(el.getAttribute(attr) ?? initial)) parse(initial);
	}

	function change(f:() -> Void) {
		if (list == null ? fixed : list.fixed) throw SvgValues.readonly();
		fresh();
		f();
		if (list != null) list.write() else if (attr != null) el.setAttribute(attr, toString());
	}

	// (a list's, put in another: a copy of it)
	public function loose():SvgValue
		return list == null && attr == null && !fixed ? this : copy();
}

class SvgNumber extends SvgValue {
	var n = 0.0;

	public function new()
		super(null);

	public var value(get, set):Float;

	function get_value() {
		fresh();
		return SvgValues.single(n);
	}

	function set_value(v:Float) {
		change(() -> n = v);
		return v;
	}

	override function parse(s:String) {
		n = Std.parseFloat(s);
		return true;
	}

	override function toString()
		return SvgValues.short(n);

	override function copy() {
		var c = new SvgNumber();
		c.n = value;
		return c;
	}
}

// A length: what a percentage is of by axis (0 the viewport's width, 1 its height, 2 its diagonal)
class SvgLength extends SvgValue {
	static final FORM = ~/^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)(%|[a-z]+)?\s*$/i;
	static final UNITS = ["", "", "%", "em", "ex", "px", "cm", "mm", "in", "pt", "pc"];
	static final OTHERS = "q rem ch cap ic lh rlh rex rch rcap ric vw vh vi vb vmin vmax svw svh lvw lvh dvw dvh".split(" ");

	public final axis:Int;
	var n = 0.0;
	var u = "";

	public function new(el, ?attr, axis = 0, initial = "0", fixed = false) {
		super(el);
		this.attr = attr;
		this.axis = axis;
		this.initial = initial;
		this.fixed = fixed;
	}

	override function parse(s:String) {
		if (!FORM.match(s)) return false;
		var unit = (FORM.matched(2) ?? "").toLowerCase();
		if (!UNITS.contains(unit) && !OTHERS.contains(unit)) return false;
		n = Std.parseFloat(FORM.matched(1));
		u = unit;
		return true;
	}

	static final ABSOLUTE = ["" => 1.0, "px" => 1.0, "cm" => 96 / 2.54, "mm" => 96 / 25.4, "q" => 96 / 101.6, "in" => 96.0, "pt" => 96 / 72, "pc" => 16.0];

	function scale(unit:String):Float
		return ABSOLUTE.get(unit) ?? switch unit {
			case "%": Svgs.basis(el, axis) / 100;
			case "em": Svgs.em(el);
			case _: Svgs.px(el, unit);
		}

	public var unit(get, never):Int;

	function get_unit() {
		fresh();
		return u == "" ? 1 : Std.int(Math.max(0, UNITS.indexOf(u)));
	}

	public var value(get, set):Float;

	function get_value() {
		fresh();
		return n * scale(u);
	}

	function set_value(v:Float) {
		change(() -> {
			var s = scale(u);
			n = s == 0 ? 0 : v / s;
		});
		return v;
	}

	public var number(get, set):Float;

	function get_number() {
		fresh();
		return n;
	}

	function set_number(v:Float) {
		change(() -> n = v);
		return v;
	}

	public function specify(unit:Int, v:Float)
		change(() -> {
			u = UNITS[unit];
			n = v;
		});

	public function convert(unit:Int) {
		var v = value;
		change(() -> {
			u = UNITS[unit];
			var s = scale(u);
			n = s == 0 ? 0 : v / s;
		});
	}

	public function text(s:String)
		change(() -> if (!parse(s)) throw new DOMException("The value provided ('" + s + "') is invalid.", "SyntaxError"));

	override function toString()
		return SvgValues.short(n) + u;

	override function copy() {
		fresh();
		var c = new SvgLength(null, null, axis);
		c.n = n;
		c.u = u;
		return c;
	}
}

class SvgAngle extends SvgValue {
	static final FORM = ~/^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)(deg|rad|grad|turn)?\s*$/;
	static final UNITS = ["", "", "deg", "rad", "grad", "turn"];
	static inline var MAX = 3.4028234663852886e+38;

	var n = 0.0;
	var u = 1;

	public function new(el, ?attr, fixed = false) {
		super(el);
		this.attr = attr;
		this.fixed = fixed;
	}

	override function parse(s:String) {
		if (!FORM.match(s)) return false;
		n = Std.parseFloat(FORM.matched(1));
		u = Std.int(Math.max(1, UNITS.lastIndexOf(FORM.matched(2) ?? "")));
		return true;
	}

	static function scale(u:Int):Float
		return u == 3 ? 180 / Math.PI : u == 4 ? 0.9 : u == 5 ? 360 : 1;

	public var unit(get, never):Int;

	function get_unit() {
		fresh();
		return u == 5 ? 0 : u;
	}

	public var value(get, set):Float;

	function get_value() {
		fresh();
		return SvgValues.single(Math.max(-MAX, Math.min(MAX, n * scale(u))));
	}

	function set_value(v:Float) {
		change(() -> n = clamp(v / scale(u)));
		return v;
	}

	static inline function clamp(v:Float):Float
		return Math.max(-MAX, Math.min(MAX, v));

	public var number(get, set):Float;

	function get_number() {
		fresh();
		return SvgValues.single(n);
	}

	function set_number(v:Float) {
		change(() -> n = v);
		return v;
	}

	public function specify(unit:Int, v:Float)
		change(() -> {
			u = unit;
			n = v;
		});

	public function convert(unit:Int) {
		var v = value;
		specify(unit, clamp(v / scale(unit)));
	}

	public function text(s:String)
		change(() -> if (!parse(s)) throw new DOMException("The value provided ('" + s + "') is invalid.", "SyntaxError"));

	override function toString()
		return SvgValues.short(n) + UNITS[u];
}

class SvgPoint extends SvgValue {
	var px = 0.0;
	var py = 0.0;

	public function new(x, y) {
		super(null);
		px = x;
		py = y;
	}

	public var x(get, set):Float;
	public var y(get, set):Float;

	function get_x() {
		fresh();
		return SvgValues.single(px);
	}

	function get_y() {
		fresh();
		return SvgValues.single(py);
	}

	function set_x(v:Float) {
		change(() -> px = v);
		return v;
	}

	function set_y(v:Float) {
		change(() -> py = v);
		return v;
	}

	override function parse(s:String) {
		var n = SvgTree.numbers(s);
		px = n[0];
		py = n[1];
		return true;
	}

	override function toString()
		return SvgValues.short(px) + " " + SvgValues.short(py);

	override function copy()
		return new SvgPoint(x, y);
}

class SvgTransform extends SvgValue {
	static final NAMES = ["", "matrix", "translate", "scale", "rotate", "skewX", "skewY"];

	var kind = 1;
	var args = [1.0, 0, 0, 1, 0, 0];
	var matrix:Null<DOMMatrix> = null;

	public function new()
		super(null);

	public static function of(text:String):SvgTransform {
		var t = new SvgTransform();
		t.parse(text);
		return t;
	}

	public var type(get, never):Int;

	function get_type() {
		fresh();
		return kind;
	}

	public var angle(get, never):Float;

	function get_angle() {
		fresh();
		return kind > 3 ? args[0] : 0;
	}

	override function parse(s:String) {
		var name = StringTools.trim(s.substr(0, s.indexOf("(")));
		kind = NAMES.indexOf(name);
		args = SvgTree.numbers(s.substr(s.indexOf("(") + 1));
		update();
		return kind > 0;
	}

	public function set(kind:Int, args:Array<Float>)
		change(() -> {
			this.kind = kind;
			this.args = args;
			update();
		});

	// (its matrix as its function is: the same object)
	function update() if (matrix != null) {
		var m = now();
		matrix.a = m.a;
		matrix.b = m.b;
		matrix.c = m.c;
		matrix.d = m.d;
		matrix.e = m.e;
		matrix.f = m.f;
	}

	public function now():Matrix
		return SvgTree.transform(toString());

	// its matrix: written, it is what the transform is
	public function live():Dynamic {
		fresh();
		if (matrix != null) return matrix.script;
		matrix = new DOMMatrix();
		update();
		var o:JsObject = Geometry.wrapMatrix(matrix);
		for (k in 0...6) Bind.attr(o, "abcdef".charAt(k), _ -> {
			fresh();
			var m = now();
			return [m.a, m.b, m.c, m.d, m.e, m.f][k];
		}, (_, v) -> {
			var m = now(), n = [m.a, m.b, m.c, m.d, m.e, m.f];
			n[k] = SvgValues.finite(v);
			set(1, n);
		});
		return o;
	}

	override function toString()
		return NAMES[kind] + "(" + [for (n in args) SvgValues.short(n)].join(" ") + ")";

	override function copy() {
		fresh();
		return of(toString());
	}
}

// An attribute's list (kind: N numbers, L lengths, P points, T transforms, S strings a space splits, C a comma):
// its items kept as the attribute changes, those past its end let go with the values they had (SVG 2 §4.3).
class SvgList {
	public static final ITEMS = ["N" => "SVGNumber", "L" => "SVGLength", "P" => "SVGPoint", "T" => "SVGTransform", "S" => "SVGString", "C" => "SVGString"];
	static final NUMBER = "[-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?";
	static final NUMBERS = new EReg("^\\s*(" + NUMBER + "(\\s*,\\s*|\\s+|(?=[-+.]))?)*\\s*$", "");
	static final FUNCTION = ~/^\s*,?\s*((matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\))/;

	public final kind:String;
	public final fixed:Bool;
	final el:Element;
	final attr:String;
	final axis:Int;
	var items:Array<SvgValue> = [];
	var words:Array<String> = [];
	var last:Null<String> = "";
	var script:Null<JsDom> = null;

	public function new(el, attr, kind, axis = 0, fixed = false) {
		this.el = el;
		this.attr = attr;
		this.kind = kind;
		this.axis = axis;
		this.fixed = fixed;
	}

	public function object():JsDom
		return script ??= new JsDom(proto(ITEMS[kind] + "List"), this, true);

	var strings(get, never):Bool;

	inline function get_strings()
		return kind == "S" || kind == "C";

	// (each item's text; none where it does not parse)
	function parts(s:String):Array<String> {
		switch kind {
			case "S": return ~/\s+/g.split(StringTools.trim(s)).filter(x -> x != "");
			case "C": return StringTools.trim(s) == "" ? [] : s.split(",").map(StringTools.trim);
			case "L": return ~/\s*,\s*|\s+/g.split(StringTools.trim(s)).filter(x -> x != "");
			case "T":
				var out = [];
				while (FUNCTION.match(s)) {
					out.push(FUNCTION.matched(1));
					s = FUNCTION.matchedRight();
				}
				return StringTools.trim(s) == "" ? out : [];
			case _:
				if (!NUMBERS.match(s)) return [];
				var n = SvgTree.numbers(s);
				return kind == "N" ? n.map(Std.string) : [for (i in 0...n.length >> 1) n[2 * i] + " " + n[2 * i + 1]];
		}
	}

	function make():SvgValue
		return switch kind {
			case "N": new SvgNumber();
			case "L": new SvgLength(el, null, axis);
			case "P": new SvgPoint(0, 0);
			case _: new SvgTransform();
		}

	public function sync() {
		var now = el.getAttribute(attr);
		if (now == last) return;
		last = now;
		var texts = parts(now ?? "");
		if (strings) {
			words = texts;
			return;
		}
		for (x in texts) if (!make().parse(x)) {
			texts = [];
			break;
		}
		for (x in items.splice(texts.length, items.length)) x.list = null;
		for (k in 0...texts.length) {
			if (k == items.length) {
				items.push(make());
				items[k].list = this;
			}
			items[k].parse(texts[k]);
		}
	}

	public function write() {
		last = strings ? words.join(kind == "C" ? "," : " ") : items.map(x -> x.toString()).join(" ");
		el.setAttribute(attr, last);
	}

	public var length(get, never):Int;

	function get_length() {
		sync();
		return strings ? words.length : items.length;
	}

	public function item(k:Int):Dynamic {
		if (k >= length) throw new DOMException("The index provided (" + k + ") is greater than or equal to the maximum bound (" + length + ").", "IndexSizeError");
		return strings ? words[k] : items[k].object(ITEMS[kind]);
	}

	// cut items from k taken out, v (null: none) put there
	public function splice(k:Int, cut:Int, ?v:Dynamic):Dynamic {
		if (fixed) throw SvgValues.readonly();
		var out:Dynamic = v;
		if (strings) {
			words.splice(k, cut);
			if (v != null) words.insert(k, v);
		} else {
			var x:Null<SvgValue> = v == null ? null : (cast v : SvgValue).loose();
			for (old in items.splice(k, cut)) old.list = null;
			if (x != null) {
				x.list = this;
				x.el = el;
				items.insert(k, x);
				out = x.object(ITEMS[kind]);
			}
		}
		write();
		return out;
	}

	// (an argument as an item of it)
	public function given(v:Dynamic):Dynamic {
		if (strings) return str(v);
		var x = of(v, SvgValue, ITEMS[kind]);
		if (Type.getClass(x) != Type.getClass(make())) error("TypeError", "parameter is not of type '" + ITEMS[kind] + "'.");
		return x;
	}
}

// An attribute as SVGAnimatedNumber and the others have it (no animation: animVal is baseVal's). kind: n a number,
// i an integer (index 0 or 1: a pair's), b a boolean, e one of words, o marker's orient, s a string; those whose
// values are objects: l a length, a an angle, N, L and T lists, P preserveAspectRatio, R viewBox.
@:access(helder.js.dom.Frames)
class SvgAttribute {
	static final NUMBER = ~/^\s*[-+]?(\d+(\.\d+)?|\.\d+)([eE][-+]?\d+)?\s*$/;
	static final INTEGER = ~/^\s*[-+]?\d+\s*$/;
	static final ORIENT = ["auto", "0", "auto-start-reverse"];
	public static final ALIGN = ["none"].concat([for (y in ["YMin", "YMid", "YMax"]) for (x in ["xMin", "xMid", "xMax"]) x + y]);

	public final kind:String;
	final el:Element;
	final attr:String;
	final initial:String;
	final index:Int;
	final words:Null<Array<String>>;
	final objects:Array<Dynamic> = [null, null];

	public function new(el, attr, kind, initial, index, words) {
		this.el = el;
		this.attr = attr;
		this.kind = kind;
		this.initial = initial;
		this.index = index;
		this.words = words;
	}

	function text():Null<String>
		return el.getAttribute(attr) ?? (attr == "href" ? el.getAttributeNS("http://www.w3.org/1999/xlink", "href") : null);

	// (a number's text: one of a pair's where it has an index; null: not valid)
	function number(form:EReg):Null<Float> {
		var parts = index < 0 ? [text() ?? ""] : ~/\s*,\s*|\s+/g.split(StringTools.trim(text() ?? ""));
		if (parts.length > 2) return null;
		for (p in parts) if (!form.match(p)) {
			// (a gradient stop's offset)
			return attr == "offset" && el.localName == "stop" && StringTools.endsWith(p, "%") && form.match(p.substr(0, p.length - 1)) ? Std.parseFloat(p) / 100 : null;
		}
		return Std.parseFloat(index == 1 && parts.length > 1 ? parts[1] : parts[0]);
	}

	public function get(anim:Bool):Dynamic {
		switch kind.charAt(0) {
			case "n": return SvgValues.single(number(NUMBER) ?? Std.parseFloat(initial));
			case "i": return number(INTEGER) ?? Std.parseFloat(initial);
			case "b": return text() == "true";
			case "e": return int(words.indexOf(text() ?? "") + 1 == 0 ? Std.parseInt(initial) : words.indexOf(text()) + 1);
			case "o": return int(text() == "auto" ? 1 : text() == "auto-start-reverse" ? 3 : 2);
			case "s": return text() ?? "";
			case _:
		}
		return objects[anim ? 1 : 0] ??= switch kind.charAt(0) {
			case "l": new SvgLength(el, attr, Std.parseInt(kind.substr(1)), initial, anim).object("SVGLength");
			case "a": new SvgAngle(el, attr, anim).object("SVGAngle");
			case "P": new JsDom(proto("SVGPreserveAspectRatio"), new SvgAttribute(el, attr, anim ? "!" : "P", "", 0, null));
			case "R": rect(anim);
			case k: new SvgList(el, attr, k, kind.length > 1 ? Std.parseInt(kind.substr(1)) : 0, anim).object();
		}
	}

	public function set(v:Dynamic) {
		var s = switch kind {
			case "n": SvgValues.short(SvgValues.finite(v));
			case "i": Std.string(Math.isFinite(num(v)) ? Std.int(num(v)) : 0);
			case "b": bool(v) ? "true" : "false";
			case "e" | "o":
				var n = num(v), k = Math.isFinite(n) ? Std.int(n) : 0, all = kind == "o" ? ORIENT : words;
				if (k < 1 || k > all.length) error("TypeError", "The enumeration value provided is " + k + ", which is not settable.");
				all[k - 1];
			case _: str(v);
		}
		if (index >= 0) {
			var other = new SvgAttribute(el, attr, kind, initial, 1 - index, null).get(false);
			s = index == 0 ? s + " " + SvgValues.short(other) : SvgValues.short(other) + " " + s;
		}
		if (attr == "href" && !el.hasAttribute("href") && text() != null) el.setAttributeNS("http://www.w3.org/1999/xlink", "xlink:href", s) else el.setAttribute(attr, s);
	}

	// (viewBox's: written, it is the attribute's)
	function rect(fixed:Bool):JsObject {
		var o:JsObject = Frames.made(new Frames.Rect(0, 0, 0, 0, true));
		function now():Array<Float> {
			var n = SvgTree.numbers(text() ?? "");
			return n.length == 4 ? n : [0.0, 0, 0, 0];
		}
		for (k => name in ["x", "y", "width", "height"]) Bind.attr(o, name, _ -> SvgValues.single(now()[k]), (_, v) -> {
			var n = now(), to = SvgValues.finite(v);
			if (fixed) throw SvgValues.readonly();
			n[k] = to;
			el.setAttribute(attr, n.map(SvgValues.short).join(" "));
		});
		return o;
	}

	// preserveAspectRatio's align (1 to 10) and meetOrSlice (1, 2)
	public function aspect():Array<Int> {
		var p = ~/\s+/g.split(StringTools.trim(text() ?? "")), a = ALIGN.indexOf(p[0]) + 1, slice = p[1] == "slice";
		return a == 0 || p.length > 2 || p.length == 2 && !slice && p[1] != "meet" ? [6, 1] : [a, slice ? 2 : 1];
	}

	public function fit(k:Int, v:Dynamic) {
		var now = aspect(), n = num(v);
		if (kind == "!") throw SvgValues.readonly();
		if (!(n >= 1 && n <= (k == 0 ? 10 : 2))) error("TypeError", "The enumeration value provided is not settable.");
		now[k] = Std.int(n);
		el.setAttribute(attr, ALIGN[now[0] - 1] + (now[1] == 2 ? " slice" : " meet"));
	}
}

// SVG's value interfaces, and what each element reflects (TABLE).
@:access(helder.js.dom.Frames)
@:access(helder.js.Builtins)
class SvgValues {
	// (each interface: its parent, its elements' names, its attributes: name/kind=initial@attribute, a pair's :0 or :1
	// after it; a filter primitive's own x, y, width, height and result: +)
	static final TABLE = Embed.words([
		"GeometryElement:Graphics::pathLength/n", "PathElement:Geometry:path", "RectElement:Geometry:rect:x/l0 y/l1 width/l0 height/l1 rx/l0 ry/l1", "CircleElement:Geometry:circle:cx/l0 cy/l1 r/l2",
		"EllipseElement:Geometry:ellipse:cx/l0 cy/l1 rx/l0 ry/l1", "LineElement:Geometry:line:x1/l0 y1/l1 x2/l0 y2/l1", "PolylineElement:Geometry:polyline", "PolygonElement:Geometry:polygon",
		"GElement:Graphics:g", "DefsElement:Graphics:defs", "SymbolElement:Graphics:symbol:viewBox/R preserveAspectRatio/P", "SwitchElement:Graphics:switch", "UseElement:Graphics:use:x/l0 y/l1 width/l0 height/l1 href/s",
		"ImageElement:Graphics:image:x/l0 y/l1 width/l0 height/l1 href/s preserveAspectRatio/P", "ForeignObjectElement:Graphics:foreignObject:x/l0 y/l1 width/l0 height/l1",
		"TextContentElement:Graphics::textLength/l0 lengthAdjust/eLENGTHADJUST_", "TextPositioningElement:TextContent::x/L0 y/L1 dx/L0 dy/L1 rotate/N", "TextElement:TextPositioning:text", "TSpanElement:TextPositioning:tspan",
		"TextPathElement:TextContent:textPath:startOffset/l0 href/s method/eTEXTPATH_METHODTYPE_ spacing/eTEXTPATH_SPACINGTYPE_=2 side/eTEXTPATH_SIDETYPE_",
		"AElement:Graphics:a:href/s target/s", "SVGElement:Graphics:svg:x/l0 y/l1 width/l0=100% height/l1=100% viewBox/R preserveAspectRatio/P",
		"TitleElement::title", "DescElement::desc", "MetadataElement::metadata", "StyleElement::style", "ScriptElement::script:href/s", "ViewElement::view:viewBox/R preserveAspectRatio/P", "StopElement::stop:offset/n",
		"ClipPathElement:Graphics:clipPath:clipPathUnits/eSVG_UNIT_TYPE_", "MaskElement::mask:x/l0=-10% y/l1=-10% width/l0=120% height/l1=120% maskUnits/eSVG_UNIT_TYPE_=2 maskContentUnits/eSVG_UNIT_TYPE_",
		"MarkerElement::marker:refX/l0 refY/l1 markerWidth/l0=3 markerHeight/l1=3 markerUnits/eSVG_MARKERUNITS_=2 orientType/o@orient orientAngle/a@orient viewBox/R preserveAspectRatio/P",
		"PatternElement::pattern:x/l0 y/l1 width/l0 height/l1 href/s patternUnits/eSVG_UNIT_TYPE_=2 patternContentUnits/eSVG_UNIT_TYPE_ patternTransform/T viewBox/R preserveAspectRatio/P",
		"GradientElement:::href/s gradientUnits/eSVG_UNIT_TYPE_=2 gradientTransform/T spreadMethod/eSVG_SPREADMETHOD_", "LinearGradientElement:Gradient:linearGradient:x1/l0=0% y1/l1=0% x2/l0=100% y2/l1=0%",
		"RadialGradientElement:Gradient:radialGradient:cx/l0=50% cy/l1=50% r/l2=50% fx/l0=50% fy/l1=50% fr/l2=0%",
		"FilterElement::filter:x/l0=-10% y/l1=-10% width/l0=120% height/l1=120% href/s filterUnits/eSVG_UNIT_TYPE_=2 primitiveUnits/eSVG_UNIT_TYPE_",
		"FEBlendElement::feBlend:+ in1/s@in in2/s mode/eSVG_FEBLEND_MODE_", "FEColorMatrixElement::feColorMatrix:+ in1/s@in type/eSVG_FECOLORMATRIX_TYPE_ values/N", "FEComponentTransferElement::feComponentTransfer:+ in1/s@in",
		"ComponentTransferFunctionElement:::type/eSVG_FECOMPONENTTRANSFER_TYPE_ tableValues/N slope/n=1 intercept/n amplitude/n=1 exponent/n=1 offset/n", "FEFuncRElement:ComponentTransferFunction:feFuncR",
		"FEFuncGElement:ComponentTransferFunction:feFuncG", "FEFuncBElement:ComponentTransferFunction:feFuncB", "FEFuncAElement:ComponentTransferFunction:feFuncA",
		"FECompositeElement::feComposite:+ in1/s@in in2/s operator/eSVG_FECOMPOSITE_OPERATOR_ k1/n k2/n k3/n k4/n",
		"FEConvolveMatrixElement::feConvolveMatrix:+ in1/s@in orderX/i=3@order:0 orderY/i=3@order:1 kernelMatrix/N divisor/n=1 bias/n targetX/i targetY/i edgeMode/eSVG_EDGEMODE_ kernelUnitLengthX/n@kernelUnitLength:0 kernelUnitLengthY/n@kernelUnitLength:1 preserveAlpha/b",
		"FEDiffuseLightingElement::feDiffuseLighting:+ in1/s@in surfaceScale/n=1 diffuseConstant/n=1 kernelUnitLengthX/n@kernelUnitLength:0 kernelUnitLengthY/n@kernelUnitLength:1", "FEDistantLightElement::feDistantLight:azimuth/n elevation/n",
		"FEPointLightElement::fePointLight:x/n y/n z/n", "FESpotLightElement::feSpotLight:x/n y/n z/n pointsAtX/n pointsAtY/n pointsAtZ/n specularExponent/n=1 limitingConeAngle/n",
		"FEDisplacementMapElement::feDisplacementMap:+ in1/s@in in2/s scale/n xChannelSelector/eSVG_CHANNEL_=4 yChannelSelector/eSVG_CHANNEL_=4",
		"FEDropShadowElement::feDropShadow:+ in1/s@in dx/n=2 dy/n=2 stdDeviationX/n=2@stdDeviation:0 stdDeviationY/n=2@stdDeviation:1", "FEFloodElement::feFlood:+",
		"FEGaussianBlurElement::feGaussianBlur:+ in1/s@in stdDeviationX/n@stdDeviation:0 stdDeviationY/n@stdDeviation:1 edgeMode/eSVG_EDGEMODE_=3", "FEImageElement::feImage:+ href/s preserveAspectRatio/P", "FEMergeElement::feMerge:+",
		"FEMergeNodeElement::feMergeNode:in1/s@in", "FEMorphologyElement::feMorphology:+ in1/s@in operator/eSVG_MORPHOLOGY_OPERATOR_ radiusX/n@radius:0 radiusY/n@radius:1", "FEOffsetElement::feOffset:+ in1/s@in dx/n dy/n",
		"FESpecularLightingElement::feSpecularLighting:+ in1/s@in surfaceScale/n=1 specularConstant/n=1 specularExponent/n=1 kernelUnitLengthX/n@kernelUnitLength:0 kernelUnitLengthY/n@kernelUnitLength:1", "FETileElement::feTile:+ in1/s@in",
		"FETurbulenceElement::feTurbulence:+ baseFrequencyX/n@baseFrequency:0 baseFrequencyY/n@baseFrequency:1 numOctaves/i=1 seed/n stitchTiles/eSVG_STITCHTYPE_=2 type/eSVG_TURBULENCE_TYPE_=2",
		"AnimationElement", "AnimateElement:Animation:animate", "AnimateMotionElement:Animation:animateMotion", "AnimateTransformElement:Animation:animateTransform", "SetElement:Animation:set", "MPathElement::mpath:href/s"
	]);
	// (an enumeration's keywords by its constants' prefix: 1 the first)
	static final ENUMS = Embed.map([
		"LENGTHADJUST_" => "spacing spacingAndGlyphs", "TEXTPATH_METHODTYPE_" => "align stretch", "TEXTPATH_SPACINGTYPE_" => "auto exact", "TEXTPATH_SIDETYPE_" => "left right",
		"SVG_UNIT_TYPE_" => "userSpaceOnUse objectBoundingBox", "SVG_MARKERUNITS_" => "userSpaceOnUse strokeWidth", "SVG_SPREADMETHOD_" => "pad reflect repeat",
		"SVG_FEBLEND_MODE_" => "normal multiply screen darken lighten overlay color-dodge color-burn hard-light soft-light difference exclusion hue saturation color luminosity",
		"SVG_FECOLORMATRIX_TYPE_" => "matrix saturate hueRotate luminanceToAlpha", "SVG_FECOMPONENTTRANSFER_TYPE_" => "identity table discrete linear gamma",
		"SVG_FECOMPOSITE_OPERATOR_" => "over in out atop xor arithmetic", "SVG_EDGEMODE_" => "duplicate wrap none", "SVG_CHANNEL_" => "R G B A", "SVG_MORPHOLOGY_OPERATOR_" => "erode dilate",
		"SVG_STITCHTYPE_" => "stitch noStitch", "SVG_TURBULENCE_TYPE_" => "fractalNoise turbulence"
	]);
	static final TYPES = ["n" => "Number", "i" => "Integer", "b" => "Boolean", "e" => "Enumeration", "o" => "Enumeration", "s" => "String", "l" => "Length", "a" => "Angle", "N" => "NumberList", "L" => "LengthList",
		"T" => "TransformList", "P" => "PreserveAspectRatio", "R" => "Rect"];

	public static final tags = new Map<String, String>();

	public static function setup() {
		var el = proto("SVGElement"), zero = [for (k in 0...6) 0.0];
		var number = iface("SVGNumber", null);
		attr(number, "value", t -> self(t, SvgNumber).value, (t, v) -> self(t, SvgNumber).value = finite(v));
		measured("SVGLength", "SVG_LENGTHTYPE_", "UNKNOWN NUMBER PERCENTAGE EMS EXS PX CM MM IN PT PC", t -> self(t, SvgLength));
		measured("SVGAngle", "SVG_ANGLETYPE_", "UNKNOWN UNSPECIFIED DEG RAD GRAD", t -> self(t, SvgAngle));
		var point = iface("SVGPoint", null);
		attr(point, "x", t -> self(t, SvgPoint).x, (t, v) -> self(t, SvgPoint).x = finite(v));
		attr(point, "y", t -> self(t, SvgPoint).y, (t, v) -> self(t, SvgPoint).y = finite(v));
		op(point, "matrixTransform", 0, (t, a) -> {
			var p = self(t, SvgPoint), m = given(arg(a, 0));
			return new SvgPoint(m[0] * p.x + m[2] * p.y + m[4], m[1] * p.x + m[3] * p.y + m[5]).object("SVGPoint");
		});
		var tr = iface("SVGTransform", null);
		constants(tr, "SVG_TRANSFORM_", "UNKNOWN MATRIX TRANSLATE SCALE ROTATE SKEWX SKEWY", 0);
		attr(tr, "type", t -> int(self(t, SvgTransform).type));
		attr(tr, "angle", t -> self(t, SvgTransform).angle);
		attr(tr, "matrix", t -> self(t, SvgTransform).live());
		for (k => name in ["", "setMatrix", "setTranslate", "setScale", "setRotate", "setSkewX", "setSkewY"]) if (k > 0) op(tr, name, [0, 0, 2, 2, 3, 1, 1][k], (t, a) -> {
			self(t, SvgTransform).set(k, k == 1 ? given(arg(a, 0)) : [for (x in a.slice(0, [0, 0, 2, 2, 3, 1, 1][k])) finite(x)]);
			return undef();
		});
		var ratio = iface("SVGPreserveAspectRatio", null);
		constants(ratio, "SVG_PRESERVEASPECTRATIO_", "UNKNOWN " + SvgAttribute.ALIGN.join(" "), 0);
		constants(ratio, "SVG_MEETORSLICE_", "UNKNOWN MEET SLICE", 0);
		for (k => name in ["align", "meetOrSlice"]) attr(ratio, name, t -> int(self(t, SvgAttribute).aspect()[k]), (t, v) -> self(t, SvgAttribute).fit(k, v));

		for (n in ["Number", "Length", "Point", "Transform", "String"]) lists("SVG" + n + "List");
		Dom.indexed.push(x -> Std.isOfType(x, SvgList) ? {length: (x : SvgList).length, item: i -> i < (x : SvgList).length ? (x : SvgList).item(i) : undef()} : null);

		for (kind => n in TYPES) if (kind != "o") {
			var p = iface("SVGAnimated" + n, null), simple = "nibes".indexOf(kind) >= 0;
			attr(p, "baseVal", t -> self(t, SvgAttribute).get(false), simple ? (t, v) -> self(t, SvgAttribute).set(v) : null);
			attr(p, "animVal", t -> self(t, SvgAttribute).get(true));
		}
		Builtins.globals.set("SVGRect", Builtins.globals.get("DOMRect"));
		Builtins.globals.set("SVGMatrix", Builtins.globals.get("DOMMatrix"));
		constants(iface("SVGUnitTypes", null), "SVG_UNIT_TYPE_", "UNKNOWN " + ENUMS["SVG_UNIT_TYPE_"], 0);
		reflect(el, "className/s@class");
		for (row in TABLE) {
			var f = row.split(":"), name = "SVG" + f[0], parent = f.length < 2 || f[1] == "" ? "" : f[1];
			var p = Bind.protos.get(name) ?? iface(name, "SVG" + parent + "Element");
			if (f.length > 2 && f[2] != "") tags.set(f[2], name);
			if (f.length > 3) for (x in StringTools.replace(f.slice(3).join(":"), "+", "x/l0=0% y/l1=0% width/l0=100% height/l1=100% result/s").split(" ")) reflect(p, x);
		}
		var g = proto("SVGGraphicsElement");
		reflect(g, "transform/T");
		object(g, "requiredExtensions", el -> new SvgList(el, "requiredExtensions", "S").object());
		object(g, "systemLanguage", el -> new SvgList(el, "systemLanguage", "C").object());
		for (n in ["Polyline", "Polygon"]) for (k in ["points", "animatedPoints"]) object(proto('SVG${n}Element'), k, el -> new SvgList(el, "points", "P", 0, k != "points").object());
		constants(proto("SVGMarkerElement"), "SVG_MARKER_ORIENT_", "UNKNOWN AUTO ANGLE AUTO_START_REVERSE", 0);
		op(proto("SVGMarkerElement"), "setOrientToAuto", 0, (t, _) -> {
			self(t, Element).setAttribute("orient", "auto");
			return undef();
		});
		op(proto("SVGMarkerElement"), "setOrientToAngle", 1, (t, a) -> {
			self(t, Element).setAttribute("orient", of(a[0], SvgAngle, "SVGAngle").toString());
			return undef();
		});
		attr(proto("SVGMarkerElement"), "orient", t -> self(t, Element).getAttribute("orient") ?? "", (t, v) -> self(t, Element).setAttribute("orient", str(v)));
		// (what HTML's elements have of the same attributes)
		for (row in ["A:Anchor:origin protocol username password host hostname port pathname search hash toString download ping rel relList hreflang type referrerPolicy", "Script:Script:type crossOrigin referrerPolicy",
			"Image:Image:crossOrigin referrerPolicy", "Style:Style:media type"]) {
			var r = row.split(":"), from = proto('HTML${r[1]}Element'), to = proto('SVG${r[0]}Element');
			for (n in r[2].split(" ")) {
				var v:Dynamic = from.getOwn(n);
				if (v != null) to.setOwn(n, v, 0);
			}
		}
		attr(proto("SVGStyleElement"), "title", t -> self(t, Element).getAttribute("title") ?? "", (t, v) -> self(t, Element).setAttribute("title", str(v)));
		var s = proto("SVGSVGElement");
		op(s, "createSVGNumber", 0, (_, _) -> new SvgNumber().object("SVGNumber"));
		op(s, "createSVGLength", 0, (_, _) -> new SvgLength(null).object("SVGLength"));
		op(s, "createSVGAngle", 0, (_, _) -> new SvgAngle(null).object("SVGAngle"));
		op(s, "createSVGPoint", 0, (_, _) -> new SvgPoint(0, 0).object("SVGPoint"));
		op(s, "createSVGTransform", 0, (_, _) -> new SvgTransform().object("SVGTransform"));
		for (p in [s, proto("SVGTransformList")]) op(p, "createSVGTransformFromMatrix", 0, (_, a) -> {
			var t = new SvgTransform();
			t.set(1, given(arg(a, 0)));
			return t.object("SVGTransform");
		});
		op(proto("SVGTransformList"), "consolidate", 0, (t, _) -> {
			var l = self(t, SvgList), m = new Matrix();
			if (l.fixed) throw readonly();
			if (l.length == 0) return null;
			for (k in 0...l.length) m.multiply(((l.item(k) : JsDom).target : SvgTransform).now());
			var one = new SvgTransform();
			one.set(1, [m.a, m.b, m.c, m.d, m.e, m.f]);
			return l.splice(0, l.length, one);
		});
	}

	// (an interface of values with units: SVGLength, SVGAngle)
	static function measured(name:String, prefix:String, types:String, of:Dynamic->Dynamic) {
		var p = iface(name, null), last = types.split(" ").length - 1, angle = name == "SVGAngle";
		constants(p, prefix, types, 0);
		function unit(v:Dynamic):Int {
			var u = Std.int(num(v));
			if (u < 1 || u > last) throw new DOMException("Cannot set value with unknown or invalid units (" + u + ").", "NotSupportedError");
			return u;
		}
		attr(p, "value", t -> angle ? (of(t) : SvgAngle).value : (of(t) : SvgLength).value, (t, v) -> if (angle) (of(t) : SvgAngle).value = finite(v) else (of(t) : SvgLength).value = finite(v));
		attr(p, "valueInSpecifiedUnits", t -> angle ? (of(t) : SvgAngle).number : (of(t) : SvgLength).number, (t, v) -> if (angle) (of(t) : SvgAngle).number = finite(v) else (of(t) : SvgLength).number = finite(v));
		attr(p, "valueAsString", t -> {
			// (as its attribute has it now)
			var x:SvgValue = of(t);
			@:privateAccess x.fresh();
			return x.toString();
		}, (t, v) -> if (angle) (of(t) : SvgAngle).text(str(v)) else (of(t) : SvgLength).text(str(v)));
		attr(p, "unitType", t -> int(angle ? (of(t) : SvgAngle).unit : (of(t) : SvgLength).unit));
		op(p, "newValueSpecifiedUnits", 2, (t, a) -> {
			var n = finite(a[1]), u = unit(a[0]);
			if (angle) (of(t) : SvgAngle).specify(u, n) else (of(t) : SvgLength).specify(u, n);
			return undef();
		});
		op(p, "convertToSpecifiedUnits", 1, (t, a) -> {
			if (angle) (of(t) : SvgAngle).convert(unit(a[0])) else (of(t) : SvgLength).convert(unit(a[0]));
			return undef();
		});
	}

	static function lists(name:String) {
		var p = iface(name, null);
		for (n in ["length", "numberOfItems"]) attr(p, n, t -> int(self(t, SvgList).length));
		p.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		op(p, "clear", 0, (t, _) -> {
			var l = self(t, SvgList);
			l.splice(0, l.length);
			return undef();
		});
		op(p, "initialize", 1, (t, a) -> {
			var l = self(t, SvgList), x:Dynamic = l.given(a[0]);
			return l.splice(0, l.length, x);
		});
		op(p, "getItem", 1, (t, a) -> self(t, SvgList).item(index(a[0])));
		op(p, "insertItemBefore", 2, (t, a) -> {
			var l = self(t, SvgList), x:Dynamic = l.given(a[0]);
			return l.splice(Std.int(Math.min(index(a[1]), l.length)), 0, x);
		});
		op(p, "replaceItem", 2, (t, a) -> {
			var l = self(t, SvgList), x:Dynamic = l.given(a[0]), k = index(a[1]);
			if (l.fixed) throw readonly();
			l.item(k);
			return l.splice(k, 1, x);
		});
		op(p, "removeItem", 1, (t, a) -> {
			var l = self(t, SvgList), k = index(a[0]);
			if (l.fixed) throw readonly();
			var x:Dynamic = l.item(k);
			l.splice(k, 1);
			return x;
		});
		op(p, "appendItem", 1, (t, a) -> {
			var l = self(t, SvgList), x:Dynamic = l.given(a[0]);
			return l.splice(l.length, 0, x);
		});
	}

	static function index(v:Dynamic):Int {
		var n = num(v);
		return !Math.isFinite(n) ? 0 : n < 0 || n > 0x7FFFFFFF ? 0x7FFFFFFF : Std.int(n);
	}

	static function constants(p:JsObject, prefix:String, names:String, first:Int) {
		var ctor:JsObject = p.getOwn("constructor");
		for (k => n in names.split(" ")) for (o in [p, ctor]) o.setOwn(prefix + StringTools.replace(n, "-", "_").toUpperCase(), int(k + first), Attr.READONLY);
	}

	// (an attribute of TABLE's: one object an element, kept on its wrapper)
	static function reflect(p:JsObject, row:String) {
		var at = row.split("/"), rest = at[1].split("@"), kind = rest[0].split("="), name = at[0], words:Null<Array<String>> = null;
		var initial = kind[1], content = (rest[1] ?? name).split(":"), k = kind[0];
		if (k.charAt(0) == "e") {
			words = ENUMS[k.substr(1)].split(" ");
			if (k != "eSVG_UNIT_TYPE_") constants(p, k.substr(1), "UNKNOWN " + words.join(" "), 0);
			k = "e";
		}
		object(p, name, el -> new JsDom(proto("SVGAnimated" + TYPES[k.charAt(0)]), new SvgAttribute(el, content[0], k, initial ?? (k == "e" ? "1" : "0"), content.length > 1 ? Std.parseInt(content[1]) : -1, words)));
	}

	static function object(p:JsObject, name:String, make:Element->JsObject)
		attr(p, name, t -> {
			var el = self(t, Element), w:JsDom = t;
			w.animated ??= new Map();
			var o = w.animated.get(name);
			if (o == null) w.animated.set(name, o = make(el));
			return o;
		});

	public static function readonly():DOMException
		return new DOMException("The object is read-only.", "NoModificationAllowedError");

	public static function finite(v:Dynamic):Float {
		var n = num(v);
		if (!Math.isFinite(n)) error("TypeError", "The provided float value is non-finite.");
		return n;
	}

	// (a DOMMatrix2DInit's a to f)
	static function given(v:Dynamic):Array<Float> {
		if (absent(v) || v == null) return [1, 0, 0, 1, 0, 0];
		var m = @:privateAccess Geometry.validateAndFixup2D(v);
		return [m.a, m.b, m.c, m.d, m.e, m.f];
	}

	// (a float: what a script reads of one)
	public static function single(n:Float):Float
		return haxe.io.FPHelper.i32ToFloat(haxe.io.FPHelper.floatToI32(n));

	// (a number as a float is written: 6 digits)
	public static function short(n:Float):String {
		if (n == 0) return "0";
		var k = Math.pow(10, Math.max(0, 5 - Math.floor(Math.log(Math.abs(n)) / Math.log(10))));
		return Std.string(Math.abs(n) > 1e9 ? n : Math.fround(n * k) / k);
	}
}
