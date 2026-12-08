package helder.js.dom;

import helder.engine.canvas.Matrix;
import helder.engine.canvas.Path;
import helder.engine.canvas.SvgPath;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.dom.DOMException;
import helder.engine.dom.Element;
import helder.engine.dom.Namespaces;
import helder.engine.ui.svg.SvgLines;
import helder.engine.ui.svg.SvgText;
import helder.engine.ui.svg.SvgTree;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.SvgValues;

// SVG's elements as a script sees them (SVG 2): their interfaces, animated
// lengths, strings, numbers and viewBox (no animation: animVal is baseVal),
// their geometry (getBBox, getCTM, a path's length and points) and the
// shapes under a point, a text's characters (SvgText).
@:access(helder.engine.ui.svg.SvgTree)
@:access(helder.js.dom.Frames)
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Element)
class Svgs {
	public static function setup() {
		Dom.svgTags = SvgValues.tags;
		Frames.svgRect = rect;
		Frames.svgUnder = under;
		var el = proto("SVGElement");
		readAttr(el, "ownerSVGElement", t -> wrap(owner(self(t, Element))));
		readAttr(el, "viewportElement", t -> wrap(owner(self(t, Element))));
		SvgValues.setup();
		var g = proto("SVGGraphicsElement");
		op(g, "getBBox", 0, (t, _) -> {
			var b = bounds(self(t, Element), new Matrix());
			return Frames.made(new Frames.Rect(b[0], b[1], b[2], b[3], true));
		});
		op(g, "getCTM", 0, (t, _) -> matrix(to(self(t, Element), false)));
		op(g, "getScreenCTM", 0, (t, _) -> matrix(to(self(t, Element), true)));
		var tc = proto("SVGTextContentElement");
		function sum(list:Array<SvgChar>):Float {
			var n = 0.0;
			for (c in list) n += c.advance;
			return n;
		}
		// (a character by its number; one past the last: an error)
		function nth(list:Array<SvgChar>, v:Dynamic):Int {
			var n = num(v), k = Math.isFinite(n) ? Std.int(n) : 0;
			if (k < 0 || k >= list.length) throw new DOMException("The charnum provided (" + k + ") is greater than or equal to the maximum bound (" + list.length + ").", "IndexSizeError");
			return k;
		}
		function end(c:SvgChar, at:Bool):Dynamic {
			var t = c.rotate * Math.PI / 180, d = at != c.rtl ? c.advance : 0.0;
			return new SvgPoint(c.x + d * Math.cos(t), c.y + d * Math.sin(t)).object("SVGPoint");
		}
		op(tc, "getNumberOfChars", 0, (t, _) -> int(chars(self(t, Element)).length));
		op(tc, "getComputedTextLength", 0, (t, _) -> sum(chars(self(t, Element))));
		op(tc, "getSubStringLength", 2, (t, a) -> {
			var l = chars(self(t, Element)), k = nth(l, a[0]), n = num(a[1]);
			return sum(l.slice(k, n < 0 || n > l.length ? l.length : k + Std.int(n)));
		});
		for (name in ["getStartPositionOfChar", "getEndPositionOfChar"]) op(tc, name, 1, (t, a) -> {
			var l = chars(self(t, Element));
			return end(l[nth(l, a[0])], name == "getEndPositionOfChar");
		});
		op(tc, "getRotationOfChar", 1, (t, a) -> {
			var l = chars(self(t, Element));
			return l[nth(l, a[0])].rotate;
		});
		op(tc, "getExtentOfChar", 1, (t, a) -> {
			var l = chars(self(t, Element)), q = cell(l[nth(l, a[0])]), x = [for (k in 0...4) q[2 * k]], y = [for (k in 0...4) q[2 * k + 1]];
			for (v in [x, y]) v.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
			return Frames.made(new Frames.Rect(x[0], y[0], x[3] - x[0], y[3] - y[0], true));
		});
		op(tc, "getCharNumAtPosition", 0, (t, a) -> {
			var l = chars(self(t, Element)), d = dict(arg(a, 0)), x:Dynamic = member(d, "x"), y:Dynamic = member(d, "y"), px = absent(x) ? 0.0 : num(x), py = absent(y) ? 0.0 : num(y), k = l.length;
			while (--k >= 0) {
				var c = l[k], r = -c.rotate * Math.PI / 180, dx = px - c.x, dy = py - c.y, u = dx * Math.cos(r) - dy * Math.sin(r), v = dx * Math.sin(r) + dy * Math.cos(r);
				if (!c.hidden && u >= 0 && u < c.advance && v >= c.drop - c.ascent && v < c.drop + c.descent) break;
			}
			return int(k);
		});
		op(tc, "selectSubString", 2, (t, a) -> {
			nth(chars(self(t, Element)), a[0]);
			return undef();
		});
		var s = proto("SVGSVGElement");
		op(s, "createSVGMatrix", 0, (_, _) -> matrix(new Matrix()));
		op(s, "createSVGRect", 0, (_, _) -> Frames.made(new Frames.Rect(0, 0, 0, 0, true)));
		op(s, "getElementById", 1, (t, a) -> wrap(Lambda.find(self(t, Element).getElementsByTagName("*"), e -> e.getAttribute("id") == str(a[0]))));
		var geo = proto("SVGGeometryElement");
		op(geo, "getTotalLength", 0, (t, _) -> lines(self(t, Element), 0.01).length());
		op(geo, "getPointAtLength", 1, (t, a) -> {
			var p = lines(self(t, Element), 0.01).at(SvgValues.finite(a[0]));
			return new SvgPoint(p[0], p[1]).object("SVGPoint");
		});
		for (name in ["isPointInFill", "isPointInStroke"]) op(geo, name, 0, (t, a) -> {
			var d = dict(arg(a, 0)), x = member(d, "x"), y = member(d, "y");
			return touches(self(t, Element), absent(x) ? 0 : num(x), absent(y) ? 0 : num(y), name == "isPointInFill", name != "isPointInFill");
		});
	}

	static function matrix(m:Null<Matrix>):Dynamic
		return m == null ? null : construct(Builtins.globals.get("DOMMatrix"), [array([m.a, m.b, m.c, m.d, m.e, m.f])], Builtins.globals.get("DOMMatrix"));

	// ---- geometry

	public static function is(el:Null<Element>):Bool
		return el != null && el.ns == Element.SVG;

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

	// (one of a unit of el's font, the root's or the window, as CSS computes it)
	public static function px(el:Null<Element>, unit:String):Float {
		var doc = el?.ownerDocument ?? Dom.document, at = el != null && el.isConnected ? el : doc?.documentElement;
		var terms = at == null || Animations.ensureStylesHook == null ? null : Animations.computed(at, "text-indent", "1" + unit);
		return switch terms {
			case [Dimension(v, "px")]: v;
			case [Dimension(_)]:
				// (a font's own measures: its style's, or about what they are)
				if (unit.charAt(0) == "r") at = at.ownerDocument.documentElement;
				var css = computed(at), m = css?.fontMetrics(), em = em(at);
				switch unit.charAt(0) == "r" ? unit.substr(1) : unit {
					case "ex": m?.ex ?? (css == null ? em / 2 : SvgText.ex(css));
					case "ch": m?.ch ?? em / 2;
					case "cap": m?.cap ?? em * 0.7;
					case "ic": m?.ic ?? em;
					case _: m?.lineHeight ?? em * 1.2;
				}
			case _: 0;
		}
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
		return [for (k in 0...2) new SvgLength(v, k == 0 ? "width" : "height", k, "100%").value];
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
		if (el.localName == "svg" || el.localName == "use") m.translate(new SvgLength(el, "x", 0, "0").value, new SvgLength(el, "y", 1, "0").value);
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

	// (a text laid out: the last one asked for, until something changes)
	static var laid:Null<{el:Element, version:String, text:SvgText}> = null;

	static function text(el:Element):Null<SvgText> {
		while (el != null && el.localName != "text") el = el.parentElement;
		var doc = el?.ownerDocument;
		if (doc == null || !el.isConnected || Animations.ensureStylesHook == null) return null;
		var v = @:privateAccess [doc.version, doc.sheetVersion, doc.shadowVersion, SvgText.version()].join(",");
		if (laid == null || laid.el != el || laid.version != v) {
			var size = viewport(el);
			laid = {el: el, version: v, text: new SvgText(new SvgTree(el, Animations.ensureStylesHook(doc), size[0], size[1]), el)};
		}
		return laid.text;
	}

	// (the characters of el's, a tspan's or a whole text's)
	static function chars(el:Element):Array<SvgChar> {
		var t = text(el);
		return t == null ? [] : t.chars.filter(c -> el == c.el || el.contains(c.el));
	}

	// (a character's cell: its corners)
	static function cell(c:SvgChar):Array<Float> {
		var t = c.rotate * Math.PI / 180, cos = Math.cos(t), sin = Math.sin(t);
		return [for (p in [[0, c.drop - c.ascent], [c.advance, c.drop - c.ascent], [c.advance, c.drop + c.descent], [0, c.drop + c.descent]]) for (v in [c.x + p[0] * cos - p[1] * sin, c.y + p[0] * sin + p[1] * cos]) v];
	}

	static function path(el:Element):Null<Path> {
		if (el.localName == "text" || el.localName == "tspan" || el.localName == "textPath") {
			var p = new Path();
			for (c in chars(el)) if (!c.hidden) {
				var q = cell(c);
				p.moveTo(q[0], q[1]);
				for (k in 1...4) p.lineTo(q[2 * k], q[2 * k + 1]);
				p.close();
			}
			return p;
		}
		var d = switch el.localName {
			case "image" | "foreignObject": "rect";
			case n: n;
		}
		var v = viewport(el), doc = el.ownerDocument, styles = doc == null || !el.isConnected || Animations.ensureStylesHook == null ? null : Animations.ensureStylesHook(doc);
		var c = new SvgTree(el, styles, v[0], v[1]).shape(d, el);
		return c == null ? null : SvgPath.into(SvgLines.closed(c), new Path());
	}

	static function lines(el:Element, tolerance:Float, ?m:Matrix):SvgLines {
		var out = new SvgLines(), p = path(el);
		if (p != null) p.flatten(out, m ?? Matrix.IDENTITY, tolerance);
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
			var cell = el.localName == "text" || el.localName == "tspan" || el.localName == "image", fill = part("fill"), stroke = part("stroke");
			if (touches(el, inverse.mapX(x, y), inverse.mapY(x, y), fill || cell && (stroke || el.localName == "image"), stroke && !cell)) out.push(el);
		}
		visit(svg);
		return out;
	}
}
