package helder.js.dom;

import helder.core.Embed;
import helder.engine.canvas.Matrix;
import helder.engine.canvas.Path;
import helder.engine.canvas.SvgPath;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.dom.Namespaces;
import helder.engine.ui.svg.SvgTree;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// A length of an element's attribute (SVGLength), or one of its own.
private class Length {
	public static final UNITS = ["", "", "%", "em", "ex", "px", "cm", "mm", "in", "pt", "pc"];

	public final el:Null<Element>;
	public final name:String;
	// (what a percentage is of: 0 the viewport's width, 1 its height, 2 its diagonal)
	public final axis:Int;
	public final initial:String;
	public final fixed:Bool;
	var own = "0";

	public function new(el, name, axis, initial, fixed = false) {
		this.el = el;
		this.name = name;
		this.axis = axis;
		this.initial = initial;
		this.fixed = fixed;
	}

	static final FORM = ~/^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)(%|em|ex|px|cm|mm|in|pt|pc)?\s*$/i;

	function parts():{n:Float, unit:Int} {
		var s = el == null ? own : el.getAttribute(name);
		if (s == null || !FORM.match(s)) FORM.match(initial);
		var u = (FORM.matched(2) ?? "").toLowerCase();
		return {n: Std.parseFloat(FORM.matched(1)), unit: u == "" ? 1 : UNITS.indexOf(u)};
	}

	function scale(unit:Int):Float
		return switch unit {
			case 2: Svgs.basis(el, axis) / 100;
			case 3: Svgs.em(el);
			case 4: Svgs.em(el) / 2;
			case 6: 96 / 2.54;
			case 7: 96 / 25.4;
			case 8: 96;
			case 9: 96 / 72;
			case 10: 16;
			case _: 1;
		}

	public var unit(get, never):Int;

	function get_unit()
		return parts().unit;

	public var value(get, set):Float;

	function get_value() {
		var p = parts();
		return p.n * scale(p.unit);
	}

	function set_value(v:Float) {
		var u = unit, s = scale(u);
		write(s == 0 ? 0 : v / s, u);
		return v;
	}

	public var number(get, set):Float;

	function get_number()
		return parts().n;

	function set_number(v:Float) {
		write(v, unit);
		return v;
	}

	public function write(n:Float, unit:Int)
		text(Svgs.short(n) + UNITS[unit]);

	public function convert(unit:Int) {
		var v = value, s = scale(unit);
		write(s == 0 ? 0 : v / s, unit);
	}

	public function text(s:String) {
		if (fixed) throw new DOMException("The object is read-only.", "NoModificationAllowedError");
		if (!FORM.match(s)) throw new DOMException("The value provided ('" + s + "') is invalid.", "SyntaxError");
		if (el == null) own = s else el.setAttribute(name, s);
	}

	public function toString():String {
		var p = parts();
		return Svgs.short(p.n) + UNITS[p.unit];
	}
}

// (a path as lines: its points, NaN before each subpath's first)
private class Lines implements helder.engine.canvas.Path.Sink {
	public final xy:Array<Float> = [];

	public function new() {}

	public function moveTo(x:Float, y:Float) {
		xy.push(Math.NaN);
		xy.push(0);
		xy.push(x);
		xy.push(y);
	}

	public function lineTo(x:Float, y:Float) {
		xy.push(x);
		xy.push(y);
	}

	public function close() {}

	// each line of it, until f says true
	public function each(f:(Float, Float, Float, Float) -> Bool):Bool {
		var i = 0, px = Math.NaN, py = 0.0;
		while (i < xy.length) {
			if (!Math.isNaN(xy[i]) && !Math.isNaN(px) && f(px, py, xy[i], xy[i + 1])) return true;
			px = xy[i];
			py = xy[i + 1];
			i += 2;
		}
		return false;
	}
}

// SVG's elements as a script sees them (SVG 2): their interfaces, animated
// lengths, strings, numbers and viewBox (no animation: animVal is baseVal),
// their geometry (getBBox, getCTM, a path's length and points) and the
// shapes under a point. A text's is its line's box (Frames.textSize), its
// tspans' places aside.
@:access(helder.engine.ui.svg.SvgTree)
@:access(helder.js.dom.Frames)
@:access(helder.js.Builtins)
class Svgs {
	// (each interface: its parent, its elements' names, its attributes: l0, l1, l2 a length along x, y or neither,
	// = its initial value, s a string, n a number)
	static final TABLE = Embed.words([
		"GeometryElement:Graphics", "PathElement:Geometry:path", "RectElement:Geometry:rect:x/l0 y/l1 width/l0 height/l1 rx/l0 ry/l1", "CircleElement:Geometry:circle:cx/l0 cy/l1 r/l2",
		"EllipseElement:Geometry:ellipse:cx/l0 cy/l1 rx/l0 ry/l1", "LineElement:Geometry:line:x1/l0 y1/l1 x2/l0 y2/l1", "PolylineElement:Geometry:polyline", "PolygonElement:Geometry:polygon",
		"GElement:Graphics:g", "DefsElement:Graphics:defs", "SymbolElement:Graphics:symbol", "SwitchElement:Graphics:switch", "UseElement:Graphics:use:x/l0 y/l1 width/l0 height/l1 href/s",
		"ImageElement:Graphics:image:x/l0 y/l1 width/l0 height/l1 href/s", "ForeignObjectElement:Graphics:foreignObject:x/l0 y/l1 width/l0 height/l1",
		"TextContentElement:Graphics", "TextPositioningElement:TextContent", "TextElement:TextPositioning:text", "TSpanElement:TextPositioning:tspan", "TextPathElement:TextContent:textPath:startOffset/l0 href/s",
		"AElement:Graphics:a:href/s target/s", "SVGElement:Graphics:svg:x/l0 y/l1 width/l0=100% height/l1=100%",
		"TitleElement::title", "DescElement::desc", "MetadataElement::metadata", "StyleElement::style", "ScriptElement::script:href/s", "ViewElement::view", "StopElement::stop:offset/n",
		"ClipPathElement:Graphics:clipPath", "MaskElement::mask:x/l0=-10% y/l1=-10% width/l0=120% height/l1=120%", "MarkerElement::marker:refX/l0 refY/l1 markerWidth/l0=3 markerHeight/l1=3",
		"PatternElement::pattern:x/l0 y/l1 width/l0 height/l1 href/s", "GradientElement:::href/s", "LinearGradientElement:Gradient:linearGradient:x1/l0 y1/l1 x2/l0=100% y2/l1",
		"RadialGradientElement:Gradient:radialGradient:cx/l0=50% cy/l1=50% r/l2=50% fx/l0=50% fy/l1=50% fr/l2", "FilterElement::filter:x/l0=-10% y/l1=-10% width/l0=120% height/l1=120% href/s",
		"AnimationElement", "AnimateElement:Animation:animate", "AnimateMotionElement:Animation:animateMotion", "AnimateTransformElement:Animation:animateTransform", "SetElement:Animation:set"
	]);

	public static final tags = new Map<String, String>();

	public static function setup() {
		Dom.svgTags = tags;
		Frames.svgRect = rect;
		Frames.svgUnder = under;
		var el = proto("SVGElement");
		attr(el, "ownerSVGElement", t -> wrap(owner(self(t, Element))));
		attr(el, "viewportElement", t -> wrap(owner(self(t, Element))));
		string(el, "className", "class");
		var ln = iface("SVGLength", null);
		attr(ln, "value", t -> self(t, Length).value, (t, v) -> self(t, Length).value = finite(v));
		attr(ln, "valueInSpecifiedUnits", t -> self(t, Length).number, (t, v) -> self(t, Length).number = finite(v));
		attr(ln, "valueAsString", t -> self(t, Length).toString(), (t, v) -> self(t, Length).text(str(v)));
		attr(ln, "unitType", t -> int(self(t, Length).unit));
		function unit(v:Dynamic):Int {
			var u = Std.int(num(v));
			if (u < 1 || u > 10) throw new DOMException("Cannot set value with unknown or invalid units (" + u + ").", "NotSupportedError");
			return u;
		}
		op(ln, "newValueSpecifiedUnits", 2, (t, a) -> {
			self(t, Length).write(finite(a[1]), unit(a[0]));
			return undef();
		});
		op(ln, "convertToSpecifiedUnits", 1, (t, a) -> {
			self(t, Length).convert(unit(a[0]));
			return undef();
		});
		var ctor:JsObject = ln.getOwn("constructor"), types = "UNKNOWN NUMBER PERCENTAGE EMS EXS PX CM MM IN PT PC".split(" ");
		for (k in 0...types.length) for (o in [ln, ctor]) o.setOwn("SVG_LENGTHTYPE_" + types[k], int(k), Attr.READONLY);
		for (n in ["SVGAnimatedLength", "SVGAnimatedString", "SVGAnimatedNumber", "SVGAnimatedRect", "SVGAnimatedTransformList", "SVGTransform", "SVGTransformList"]) iface(n, null);

		for (row in TABLE) {
			var f = row.split(":"), name = "SVG" + f[0], parent = f.length < 2 || f[1] == "" ? "" : f[1];
			var p = Bind.protos.get(name) ?? iface(name, "SVG" + parent + "Element");
			if (f.length > 2 && f[2] != "") tags.set(f[2], name);
			if (f.length > 3) for (x in f[3].split(" ")) {
				var at = x.split("/"), a = at[0], kind = at[1].split("=");
				switch kind[0] {
					case "s": string(p, a, a);
					case "n": animated(p, a, "SVGAnimatedNumber", (el, o, _) -> live(o, () -> {
							var v = el.getAttribute(a) ?? "", n = Std.parseFloat(v);
							Math.isNaN(n) ? 0.0 : StringTools.endsWith(v, "%") ? n / 100 : n;
						}, v -> el.setAttribute(a, short(finite(v)))));
					case l: animated(p, a, "SVGAnimatedLength", (el, o, _) -> for (k in ["baseVal", "animVal"])
							o.setOwn(k, new JsDom(proto("SVGLength"), new Length(el, a, Std.parseInt(l.substr(1)), kind[1] ?? "0", k == "animVal")), Attr.READONLY));
				}
			}
		}
		var g = proto("SVGGraphicsElement");
		op(g, "getBBox", 0, (t, _) -> {
			var b = bounds(self(t, Element), new Matrix());
			return Frames.made(new Frames.Rect(b[0], b[1], b[2], b[3], true));
		});
		op(g, "getCTM", 0, (t, _) -> matrix(to(self(t, Element), false)));
		op(g, "getScreenCTM", 0, (t, _) -> matrix(to(self(t, Element), true)));
		animated(g, "transform", "SVGAnimatedTransformList", (el, o, _) -> for (k in ["baseVal", "animVal"]) o.setOwn(k, transforms(el), Attr.READONLY));
		op(proto("SVGTextContentElement"), "getComputedTextLength", 0, (t, _) -> text(self(t, Element))[0]);
		var s = proto("SVGSVGElement");
		animated(s, "viewBox", "SVGAnimatedRect", (el, o, _) -> live(o, () -> {
			var n = SvgTree.numbers(el.getAttribute("viewBox") ?? "");
			n.length < 4 ? null : Frames.made(new Frames.Rect(n[0], n[1], n[2], n[3], true));
		}));
		op(s, "createSVGPoint", 0, (_, _) -> @:privateAccess Geometry.makePoint(0, 0, 0, 1, true));
		op(s, "createSVGMatrix", 0, (_, _) -> matrix(new Matrix()));
		op(s, "createSVGRect", 0, (_, _) -> Frames.made(new Frames.Rect(0, 0, 0, 0, true)));
		op(s, "createSVGLength", 0, (_, _) -> new JsDom(proto("SVGLength"), new Length(null, "", 0, "0")));
		op(s, "createSVGTransform", 0, (_, _) -> one("matrix(1 0 0 1 0 0)"));
		op(s, "getElementById", 1, (t, a) -> wrap(Lambda.find(self(t, Element).getElementsByTagName("*"), e -> e.getAttribute("id") == str(a[0]))));
		var geo = proto("SVGGeometryElement");
		op(geo, "getTotalLength", 0, (t, _) -> length(lines(self(t, Element), 0.01)));
		op(geo, "getPointAtLength", 1, (t, a) -> {
			var p = at(lines(self(t, Element), 0.01), finite(a[0]));
			return @:privateAccess Geometry.makePoint(p[0], p[1], 0, 1, true);
		});
		for (name in ["isPointInFill", "isPointInStroke"]) op(geo, name, 0, (t, a) -> {
			var d = dict(arg(a, 0)), x = member(d, "x"), y = member(d, "y");
			return touches(self(t, Element), absent(x) ? 0 : num(x), absent(y) ? 0 : num(y), name == "isPointInFill", name != "isPointInFill");
		});
	}

	static function finite(v:Dynamic):Float {
		var n = num(v);
		if (!Math.isFinite(n)) error("TypeError", "The provided float value is non-finite.");
		return n;
	}

	// (a number as a float is written: 6 digits)
	public static function short(n:Float):String {
		if (n == 0) return "0";
		var k = Math.pow(10, Math.max(0, 5 - Math.floor(Math.log(Math.abs(n)) / Math.log(10))));
		return Std.string(Math.fround(n * k) / k);
	}

	// (an attribute's animated value: one object an element, kept on its wrapper)
	static function animated(p:JsObject, name:String, type:String, fill:(Element, JsObject, JsObject) -> Void)
		attr(p, name, t -> {
			var el = self(t, Element), w:JsDom = t;
			w.animated ??= new Map();
			var o = w.animated.get(name);
			if (o == null) {
				w.animated.set(name, o = new JsObject(proto(type)));
				fill(el, o, w);
			}
			return o;
		});

	static function live(o:JsObject, get:() -> Dynamic, ?set:Dynamic->Void) {
		attr(o, "baseVal", _ -> get(), set == null ? null : (_, v) -> set(v));
		attr(o, "animVal", _ -> get());
	}

	static function string(p:JsObject, name:String, attribute:String)
		animated(p, name, "SVGAnimatedString", (el, o, _) -> live(o, () -> el.getAttribute(attribute) ?? (name == "href" ? el.getAttributeNS("http://www.w3.org/1999/xlink", "href") : null) ?? "",
			v -> if (name == "href" && !el.hasAttribute("href") && el.hasAttributeNS("http://www.w3.org/1999/xlink", "href")) el.setAttributeNS("http://www.w3.org/1999/xlink", "xlink:href", str(v))
				else el.setAttribute(attribute, str(v))));

	static function matrix(m:Null<Matrix>):Dynamic
		return m == null ? null : construct(Builtins.globals.get("DOMMatrix"), [array([m.a, m.b, m.c, m.d, m.e, m.f])], Builtins.globals.get("DOMMatrix"));

	// (a transform list as it is now: read, and made one matrix by consolidate)
	static function transforms(el:Element):JsObject {
		var o = new JsObject(proto("SVGTransformList"));
		function list():Array<String> {
			var out = [], s = el.getAttribute("transform") ?? "", at = ~/[a-zA-Z]+\s*\([^)]*\)/;
			while (at.match(s)) {
				out.push(at.matched(0));
				s = at.matchedRight();
			}
			return out;
		}
		for (n in ["numberOfItems", "length"]) attr(o, n, _ -> int(list().length));
		function method(name:String, n:Int, f:Array<Dynamic>->Dynamic)
			o.setOwn(name, Builtins.native(name, n, (_, a, _) -> guard(() -> f(a))), 0);
		method("getItem", 1, a -> {
			var l = list(), k = Std.int(num(arg(a, 0)));
			if (k < 0 || k >= l.length) throw new DOMException("The index provided is out of range.", "IndexSizeError");
			return one(l[k]);
		});
		method("consolidate", 0, _ -> {
			var l = list();
			if (l.length == 0) return null;
			var m = SvgTree.transform(l.join(" ")), text = 'matrix(${short(m.a)} ${short(m.b)} ${short(m.c)} ${short(m.d)} ${short(m.e)} ${short(m.f)})';
			el.setAttribute("transform", text);
			return one(text);
		});
		method("clear", 0, _ -> {
			el.setAttribute("transform", "");
			return undef();
		});
		for (name in ["appendItem", "initialize"]) method(name, 1, a -> {
			var m = get(arg(a, 0), "matrix"), text = "matrix(" + [for (k in "abcdef".split("")) short(num(get(m, k)))].join(" ") + ")";
			el.setAttribute("transform", (name == "initialize" ? [] : list()).concat([text]).join(" "));
			return arg(a, 0);
		});
		return o;
	}

	static function one(text:String):JsObject {
		var o = new JsObject(proto("SVGTransform")), name = text.substr(0, text.indexOf("(")), n = SvgTree.numbers(text.substr(name.length + 1));
		var m = matrix(SvgTree.transform(text)), type = ["", "matrix", "translate", "scale", "rotate", "skewX", "skewY"].indexOf(StringTools.trim(name)), angle = type > 3 ? n[0] : 0;
		attr(o, "type", _ -> int(type));
		attr(o, "matrix", _ -> m);
		attr(o, "angle", _ -> angle);
		var sets = ["setMatrix" => 1, "setTranslate" => 2, "setScale" => 3, "setRotate" => 4, "setSkewX" => 5, "setSkewY" => 6];
		for (k => t in sets) o.setOwn(k, Builtins.native(k, 1, (_, a, _) -> guard(() -> {
			type = t;
			var v = [for (x in a) isObject(x) ? 0 : num(x)];
			angle = t > 3 ? v[0] : 0;
			m = t == 1 ? matrix(new Matrix(num(get(a[0], "a")), num(get(a[0], "b")), num(get(a[0], "c")), num(get(a[0], "d")), num(get(a[0], "e")), num(get(a[0], "f"))))
				: matrix(SvgTree.transform(["", "", "translate", "scale", "rotate", "skewX", "skewY"][t] + "(" + v.join(" ") + ")"));
			return undef();
		})), 0);
		return o;
	}

	// ---- geometry

	public static function is(el:Null<Element>):Bool
		return el != null && el.namespaceURI == Namespaces.SVG;

	static function owner(el:Element):Null<Element> {
		var p = el.parentElement;
		while (is(p) && p.localName != "foreignObject") {
			if (p.localName == "svg") return p;
			p = p.parentElement;
		}
		return null;
	}

	static function outer(el:Element):Bool
		return el.localName == "svg" && owner(el) == null;

	static function computed(el:Element):Null<CssStyle> {
		var doc = el.ownerDocument;
		return doc == null || !el.isConnected || Animations.ensureStylesHook == null ? null : Animations.ensureStylesHook(doc).computed(el);
	}

	public static function em(el:Null<Element>):Float {
		var v = el == null ? Math.NaN : Std.parseFloat(computed(el)?.text("font-size") ?? "");
		return Math.isNaN(v) ? 16 : v;
	}

	// (the viewport around el in its user units)
	static function viewport(el:Null<Element>):Array<Float> {
		var v = el == null ? null : owner(el) ?? (el.localName == "svg" ? null : el);
		if (v == null) {
			var w = Frames.context();
			return [w.width, w.height];
		}
		if (v.localName != "svg") return [0, 0];
		var box = SvgTree.numbers(v.getAttribute("viewBox") ?? "");
		return box.length == 4 ? [box[2], box[3]] : size(v);
	}

	// (an svg element's own size)
	static function size(v:Element):Array<Float> {
		if (outer(v) && v.isConnected) {
			var host = v.ownerDocument.host, l = host?.layout(v), m = host == null ? Frames.metricsOf(v) : null;
			if (l != null) return [l[8], l[9]];
			if (m != null && m.rects.length > 0) return [for (k in 0...2) m.rects[0][2 + k] - m.border[1 - k] - m.border[3 - k] - m.padding[1 - k] - m.padding[3 - k]];
		}
		return [for (k in 0...2) new Length(v, k == 0 ? "width" : "height", k, "100%").value];
	}

	public static function basis(el:Null<Element>, axis:Int):Float {
		var v = viewport(el);
		return axis < 2 ? v[axis] : Math.sqrt((v[0] * v[0] + v[1] * v[1]) / 2);
	}

	// (an svg element's viewBox in its size)
	static function fitted(v:Element):Matrix {
		var box = SvgTree.numbers(v.getAttribute("viewBox") ?? ""), m = new Matrix();
		if (box.length < 4 || box[2] <= 0 || box[3] <= 0) return m;
		var s = size(v), kx = s[0] / box[2], ky = s[1] / box[3], how = v.getAttribute("preserveAspectRatio") ?? "xMidYMid";
		if (how.indexOf("none") < 0) kx = ky = how.indexOf("slice") >= 0 ? Math.max(kx, ky) : Math.min(kx, ky);
		function free(min:String, max:String):Float
			return how.indexOf(min) >= 0 ? 0 : how.indexOf(max) >= 0 ? 1 : 0.5;
		m.set(kx, 0, 0, ky, (s[0] - box[2] * kx) * free("xMin", "xMax") - box[0] * kx, (s[1] - box[3] * ky) * free("YMin", "YMax") - box[1] * ky);
		return m;
	}

	static function own(el:Element):Matrix {
		var t = el.getAttribute("transform"), m = t == null ? new Matrix() : SvgTree.transform(t);
		if (el.localName == "svg" || el.localName == "use") m.translate(new Length(el, "x", 0, "0").value, new Length(el, "y", 1, "0").value);
		return m;
	}

	// el's user units to its viewport's, or the window's (null: not in an svg)
	static function to(el:Element, screen:Bool):Null<Matrix> {
		var m = el.localName == "svg" ? fitted(el) : new Matrix(), at:Null<Element> = el;
		while (is(at)) {
			if (outer(at)) {
				if (at != el) m.premultiply(fitted(at));
				if (!screen) return m;
				var host = at.ownerDocument.host, b = Frames.bounds(at), l = host?.layout(at);
				var e = l != null ? l.slice(4, 8) : Frames.metricsOf(at)?.border ?? [0.0, 0, 0, 0];
				// (its transforms around it by the box they give it)
				var k = l == null || l[2] == 0 || l[3] == 0 ? new Matrix() : new Matrix(b[2] / l[2], 0, 0, b[3] / l[3]);
				k.e = b[0] + e[3] * k.a;
				k.f = b[1] + e[0] * k.d;
				return m.premultiply(k);
			}
			if (at.localName == "svg" && at != el) {
				m.premultiply(fitted(at));
				if (!screen) return m;
			}
			m.premultiply(own(at));
			at = at.parentElement;
		}
		return screen ? null : m;
	}

	// (a text's advance, ascent and descent; its tspans' together)
	static function text(el:Element):Array<Float> {
		var css = computed(el), s = StringTools.trim(~/\s+/g.replace(el.textContent, " "));
		if (css == null || Frames.textSize == null || s == "") return [0.0, 0, 0];
		return Frames.textSize([for (p in ["font-style", "font-weight", "font-size", "font-family"]) css.text(p)].join(" "), s);
	}

	static function path(el:Element):Null<Path> {
		if (el.localName == "text") {
			var t = text(el), x = new Length(el, "x", 0, "0").value, y = new Length(el, "y", 1, "0").value, p = new Path();
			var at = el;
			while (is(at) && !at.hasAttribute("text-anchor")) at = at.parentElement;
			switch at?.getAttribute("text-anchor") {
				case "middle": x -= t[0] / 2;
				case "end": x -= t[0];
				case _:
			}
			if (t[0] > 0) p.rect(x, y - t[1], t[0], t[1] + t[2]);
			return p;
		}
		var d = switch el.localName {
			case "image" | "foreignObject": "rect";
			case n: n;
		}
		var v = viewport(el), tree = new SvgTree(el, null, v[0], v[1]), c = tree.shape(d, el);
		if (c == null) return null;
		// (a close as its line: what a flattened path does not tell from a fill's)
		var p:Array<Float> = [], i = 0, x = 0.0, y = 0.0;
		while (i < c.length) {
			var n = c[i] == 2 ? 7 : c[i] == 3 ? 1 : 3;
			if (c[i] == 0) {
				x = c[i + 1];
				y = c[i + 2];
			}
			for (v in (c[i] == 3 ? [1, x, y] : c.slice(i, i + n))) p.push(v);
			i += n;
		}
		return SvgPath.into(p, new Path());
	}

	static function lines(el:Element, tolerance:Float, ?m:Matrix):Lines {
		var out = new Lines(), p = path(el);
		if (p != null) p.flatten(out, m ?? Matrix.IDENTITY, tolerance);
		return out;
	}

	static function length(l:Lines):Float {
		var n = 0.0;
		l.each((x0, y0, x1, y1) -> {
			n += Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
			return false;
		});
		return n;
	}

	static function at(l:Lines, n:Float):Array<Float> {
		var out = l.xy.length < 4 ? [0.0, 0] : l.xy.slice(2, 4);
		if (n > 0) l.each((x0, y0, x1, y1) -> {
			var d = Math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)), k = d == 0 ? 1 : Math.min(1, n / d);
			out = [x0 + (x1 - x0) * k, y0 + (y1 - y0) * k];
			n -= d;
			return n <= 0;
		});
		return out;
	}

	// what el's shapes cover in m's units: x, y, width, height
	static function bounds(el:Element, m:Matrix):Array<Float> {
		var x0 = Math.POSITIVE_INFINITY, y0 = x0, x1 = Math.NEGATIVE_INFINITY, y1 = x1;
		function add(el:Element, m:Matrix, top:Bool) {
			if (!top && (computed(el)?.text("display") == "none" || SvgTree.skipped(el.localName))) return;
			var xy = lines(el, 0.01, m).xy, i = 0;
			while (i < xy.length) {
				if (!Math.isNaN(xy[i])) {
					x0 = Math.min(x0, xy[i]);
					x1 = Math.max(x1, xy[i]);
					y0 = Math.min(y0, xy[i + 1]);
					y1 = Math.max(y1, xy[i + 1]);
				}
				i += 2;
			}
			var c = el.localName == "use" ? el.ownerDocument.getElementById((SvgTree.href(el) ?? "").substr(1)) : el.firstElementChild;
			while (c != null && el.localName != "foreignObject") {
				var inner = m.clone().multiply(own(c));
				if (c.localName == "svg") inner.multiply(fitted(c));
				if (is(c)) add(c, inner, el.localName == "use");
				c = el.localName == "use" ? null : c.nextElementSibling;
			}
		}
		add(el, m, true);
		return x1 < x0 ? [0.0, 0, 0, 0] : [x0, y0, x1 - x0, y1 - y0];
	}

	// an element's of an svg in the window (null: none, the svg's own is a box)
	public static function rect(el:Element):Null<Array<Float>> {
		if (!is(el) || outer(el) || !el.isConnected) return null;
		var at = el;
		while (is(at)) {
			if (at.localName != "svg" && SvgTree.skipped(at.localName) || computed(at)?.text("display") == "none") return null;
			at = at.parentElement;
		}
		var m = to(el, true);
		return m == null ? null : bounds(el, m);
	}

	static function touches(el:Element, x:Float, y:Float, fill:Bool, stroke:Bool):Bool {
		var css = computed(el);
		if (fill && el.localName != "line" && (path(el)?.contains(x, y, css?.text("fill-rule") == "evenodd") ?? false)) return true;
		if (!stroke) return false;
		var w = css == null ? 1.0 : Std.parseFloat(css.text("stroke-width")), r = (Math.isNaN(w) ? 1 : w) / 2;
		return r > 0 && lines(el, 0.05).each((x0, y0, x1, y1) -> {
			var dx = x1 - x0, dy = y1 - y0, d = dx * dx + dy * dy, k = d == 0 ? 0 : Math.max(0, Math.min(1, ((x - x0) * dx + (y - y0) * dy) / d));
			var ex = x - x0 - dx * k, ey = y - y0 - dy * k;
			return ex * ex + ey * ey <= r * r;
		});
	}

	// the elements of an svg at a point of the window, topmost first (pointer-events: SVG 2 §15.6)
	public static function under(svg:Element, x:Float, y:Float):Array<Element> {
		var out = [], inverse = new Matrix();
		function visit(el:Element) {
			if (SvgTree.skipped(el.localName) || el.localName == "foreignObject") return;
			var css = computed(el);
			if (css == null || css.text("display") == "none") return;
			var c = el.lastElementChild;
			while (c != null) {
				if (is(c)) visit(c);
				c = c.previousElementSibling;
			}
			var how = css.text("pointer-events"), m = how == "none" || el == svg ? null : to(el, true);
			if (m == null || !m.invertInto(inverse)) return;
			var shown = css.text("visibility") == "visible";
			if (!shown && (how == "auto" || how.substr(0, 7) == "visible")) return;
			var painted = how == "auto" || how == "visiblepainted" || how == "painted" || how == "visiblePainted";
			inline function part(name:String):Bool
				return painted ? css.text(name) != "none" : how == "all" || how == "visible" || how == "bounding-box" || StringTools.endsWith(how.toLowerCase(), name);
			// (an image's, and a text's characters' cells, whichever of the two counts)
			var cell = el.localName == "text" || el.localName == "image", fill = part("fill"), stroke = part("stroke");
			if (touches(el, inverse.mapX(x, y), inverse.mapY(x, y), fill || cell && (stroke || el.localName == "image"), stroke && !cell)) out.push(el);
		}
		visit(svg);
		return out;
	}
}
