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
		helder.engine.ui.box.Timelines.headlessLayout = el -> {
			var m = Frames.metricsOf(el);
			if (m == null || m.rects.length == 0) return null;
			var r = Frames.unionRects(m.rects);
			return [r[0], r[1], r[2], r[3], m.border[0], m.border[1], m.border[2], m.border[3],
				m.padding[0], m.padding[1], m.padding[2], m.padding[3], m.margin[0], m.margin[1], m.margin[2], m.margin[3]];
		};
		helder.engine.ui.box.Timelines.headlessStyle = el -> computed(el);
		var el = proto("SVGElement");
		readAttr(el, "ownerSVGElement", t -> wrap(owner(self(t, Element))));
		readAttr(el, "viewportElement", t -> wrap(owner(self(t, Element))));
		SvgValues.setup();
		var g = proto("SVGGraphicsElement");
		op(g, "getBBox", 0, (t, a) -> {
			var el = self(t, Element);
			var fill = true, stroke = false;
			if (a.length > 0 && !absent(a[0]) && a[0] != null) {
				var d = dict(a[0]);
				var fv:Dynamic = member(d, "fill"), sv:Dynamic = member(d, "stroke");
				if (!absent(fv)) fill = bool(fv);
				if (!absent(sv)) stroke = bool(sv);
			}
			var b = bounds(el, new Matrix(), fill, stroke);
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
		op(s, "createSVGRect", 0, (_, _) -> {
			var r = new Frames.Rect(0, 0, 0, 0, true);
			var o:JsObject = Frames.made(r);
			Bind.attr(o, "x", _ -> r.x, (_, v) -> r.x = SvgValues.finite(v));
			Bind.attr(o, "y", _ -> r.y, (_, v) -> r.y = SvgValues.finite(v));
			Bind.attr(o, "width", _ -> r.width, (_, v) -> r.width = SvgValues.finite(v));
			Bind.attr(o, "height", _ -> r.height, (_, v) -> r.height = SvgValues.finite(v));
			return o;
		});
		op(s, "deselectAll", 0, (t, _) -> {
			self(t, Element);
			var getSel:Dynamic = Builtins.globals.get("getSelection");
			if (isCallable(getSel)) {
				var sel:Dynamic = call0(getSel, Builtins.global);
				if (sel != null && !absent(sel)) callNamed(sel, "removeAllRanges", []);
			}
			return undef();
		});
		attr(s, "currentTranslate", t -> {
			self(t, Element);
			var w:JsDom = t;
			w.animated ??= new Map();
			var p = w.animated.get("currentTranslate");
			if (p == null) w.animated.set("currentTranslate", p = new SvgPoint(0, 0).object("SVGPoint"));
			return p;
		});
		attr(s, "currentScale", t -> {
			self(t, Element);
			var w:JsDom = t;
			var v:Dynamic = w.getOwn("__currentScale");
			return absent(v) ? 1.0 : num(v);
		}, (t, v) -> {
			self(t, Element);
			var n = SvgValues.finite(v);
			(t : JsDom).setOwn("__currentScale", n, Attr.HIDDEN);
		});
		op(s, "getElementById", 1, (t, a) -> wrap(Lambda.find(self(t, Element).getElementsByTagName("*"), e -> e.getAttribute("id") == str(a[0]))));
		var segProto = iface("SVGPathSegment", null);
		var pathProto = proto("SVGPathElement");
		inline function wrapSeg(seg:SvgPathSeg):JsObject {
			var o = new JsObject(segProto);
			o.setOwn("type", seg.type, 0);
			o.setOwn("values", array([for (v in seg.values) (SvgValues.single(v) : Dynamic)]), 0);
			return o;
		}
		op(pathProto, "getPathData", 0, (t, a) -> {
			var el = self(t, Element), d = el.getAttribute("d") ?? "";
			var norm = false;
			if (a.length > 0 && !absent(a[0]) && a[0] != null) {
				var opt = dict(a[0]);
				var nv:Dynamic = member(opt, "normalize");
				if (!absent(nv)) norm = bool(nv);
			}
			var segs = norm ? SvgPath.normalizedSegments(d) : SvgPath.segments(d);
			return array([for (sg in segs) (wrapSeg(sg) : Dynamic)]);
		});
		op(pathProto, "setPathData", 1, (t, a) -> {
			var el = self(t, Element), input:Dynamic = arg(a, 0);
			if (absent(input) || input == null || !isObject(input)) error("TypeError", "Failed to execute 'setPathData' on 'SVGPathElement': parameter 1 is not iterable.");
			var items = iterateJs(input);
			var parts:Array<String> = [];
			for (i in 0...items.length) {
				var item:Dynamic = items[i];
				if (!isObject(item)) error("TypeError", "Failed to execute 'setPathData': segment must be an object.");
				var tv:Dynamic = get(item, "type"), vv:Dynamic = get(item, "values");
				if (absent(tv) || absent(vv) || !isObject(vv)) break;
				var kind = str(tv);
				var need = segArity(kind);
				if (need < 0) break;
				if (i == 0 && kind != "M" && kind != "m") break;
				var rawVals = iterateJs(vv);
				if (rawVals.length != need) break;
				var nums:Array<Float> = [], ok = true;
				for (rv in rawVals) {
					var x = num(rv);
					if (!Math.isFinite(x)) { ok = false; break; }
					nums.push(x);
				}
				if (!ok) break;
				if (kind == "A" || kind == "a") {
					nums[3] = nums[3] != 0 ? 1 : 0;
					nums[4] = nums[4] != 0 ? 1 : 0;
				}
				parts.push(nums.length == 0 ? kind : kind + " " + [for (x in nums) SvgValues.short(x)].join(" "));
			}
			if (parts.length == 0) el.removeAttribute("d") else el.setAttribute("d", parts.join(" "));
			return undef();
		});
		op(pathProto, "getPathSegmentAtLength", 1, (t, a) -> {
			var el = self(t, Element), dist = SvgValues.finite(arg(a, 0));
			var d = el.getAttribute("d") ?? "";
			var segs = SvgPath.segments(d);
			if (segs.length == 0) return null;
			if (dist <= 0 || segs.length == 1) return wrapSeg(segs[0]);
			var chosen = segAtLength(segs, dist);
			return chosen == null ? null : wrapSeg(chosen);
		});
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

	static function iterateJs(input:Dynamic):Array<Dynamic> {
		var iterFn:Dynamic = get(input, Symbols.iterator);
		if (absent(iterFn) || !isCallable(iterFn)) error("TypeError", "Value is not iterable.");
		var iter:Dynamic = call0(iterFn, input), out:Array<Dynamic> = [];
		while (true) {
			var step:Dynamic = callNamed(iter, "next", []);
			if (bool(get(step, "done"))) break;
			out.push(get(step, "value"));
		}
		return out;
	}

	static function segArity(kind:String):Int
		return switch kind {
			case "Z" | "z": 0;
			case "H" | "h" | "V" | "v": 1;
			case "M" | "m" | "L" | "l" | "T" | "t": 2;
			case "Q" | "q" | "S" | "s": 4;
			case "C" | "c": 6;
			case "A" | "a": 7;
			case _: -1;
		}

	static function segAtLength(segs:Array<SvgPathSeg>, dist:Float):Null<SvgPathSeg> {
		var x = 0.0, y = 0.0, sx = 0.0, sy = 0.0, cx = 0.0, cy = 0.0, last = " ", total = 0.0;
		for (i in 0...segs.length) {
			var sg = segs[i], k = sg.type, v = sg.values;
			var rel = k.charCodeAt(0) >= "a".code;
			var ox = rel ? x : 0.0, oy = rel ? y : 0.0;
			var p = new Path(), segLen = 0.0;
			switch k {
				case "M" | "m":
					x = sx = ox + v[0];
					y = sy = oy + v[1];
				case "L" | "l":
					p.moveTo(x, y);
					x = ox + v[0];
					y = oy + v[1];
					p.lineTo(x, y);
				case "H" | "h":
					p.moveTo(x, y);
					x = ox + v[0];
					p.lineTo(x, y);
				case "V" | "v":
					p.moveTo(x, y);
					y = oy + v[0];
					p.lineTo(x, y);
				case "C" | "c":
					p.moveTo(x, y);
					cx = ox + v[2];
					cy = oy + v[3];
					x = ox + v[4];
					y = oy + v[5];
					p.cubicTo(ox + v[0], oy + v[1], cx, cy, x, y);
				case "S" | "s":
					p.moveTo(x, y);
					var sm = last == "C" || last == "c" || last == "S" || last == "s";
					var x1 = sm ? 2 * x - cx : x, y1 = sm ? 2 * y - cy : y;
					cx = ox + v[0];
					cy = oy + v[1];
					x = ox + v[2];
					y = oy + v[3];
					p.cubicTo(x1, y1, cx, cy, x, y);
				case "Q" | "q":
					p.moveTo(x, y);
					cx = ox + v[0];
					cy = oy + v[1];
					x = ox + v[2];
					y = oy + v[3];
					p.quadTo(cx, cy, x, y);
				case "T" | "t":
					p.moveTo(x, y);
					var sm = last == "Q" || last == "q" || last == "T" || last == "t";
					cx = sm ? 2 * x - cx : x;
					cy = sm ? 2 * y - cy : y;
					x = ox + v[0];
					y = oy + v[1];
					p.quadTo(cx, cy, x, y);
				case "A" | "a":
					p.moveTo(x, y);
					var ex = ox + v[5], ey = oy + v[6];
					SvgPath.arc(p, x, y, v[0], v[1], v[2], v[3] != 0, v[4] != 0, ex, ey);
					x = ex;
					y = ey;
				case "Z" | "z":
					p.moveTo(x, y);
					p.lineTo(sx, sy);
					x = sx;
					y = sy;
				case _:
			}
			last = k;
			if (p.verbCount > 1) {
				var l = new SvgLines();
				p.flatten(l, Matrix.IDENTITY, 0.01);
				segLen = l.length();
			}
			total += segLen;
			if (i > 0 && dist <= total) return sg;
		}
		return segs[segs.length - 1];
	}

	// what el's shapes cover in m's units: x, y, width, height
	static function bounds(el:Element, m:Matrix, fill = true, stroke = false):Array<Float> {
		var x0 = Math.POSITIVE_INFINITY, y0 = x0, x1 = Math.NEGATIVE_INFINITY, y1 = x1;
		function add(el:Element, m:Matrix, top:Bool) {
			var css = computed(el);
			if (!top && (css?.text("display") == "none" || SvgTree.skipped(el.localName))) return;
			var xy = lines(el, 0.01, m).xy;
			if (xy.length > 0 && (fill || stroke)) {
				var sx0 = Math.POSITIVE_INFINITY, sy0 = sx0, sx1 = Math.NEGATIVE_INFINITY, sy1 = sx1, i = 0;
				while (i < xy.length) {
					if (!Math.isNaN(xy[i])) {
						sx0 = Math.min(sx0, xy[i]);
						sx1 = Math.max(sx1, xy[i]);
						sy0 = Math.min(sy0, xy[i + 1]);
						sy1 = Math.max(sy1, xy[i + 1]);
					}
					i += 2;
				}
				if (sx1 >= sx0) {
					var dx = 0.0, dy = 0.0;
					if (stroke && css != null && css.text("stroke") != "none") {
						var sw = Std.parseFloat(css.text("stroke-width"));
						if (Math.isNaN(sw)) sw = 1.0;
						if (sw > 0) {
							var half = sw * 0.5, cap = css.text("stroke-linecap");
							var isLine = el.localName == "line" || el.localName == "path" || el.localName == "polyline";
							var roundCap = cap == "round" || cap == "square";
							if (isLine && !roundCap && sy0 == sy1 && sx0 < sx1) {
								dy = half;
							} else if (isLine && !roundCap && sx0 == sx1 && sy0 < sy1) {
								dx = half;
							} else if (isLine && !roundCap && sx0 == sx1 && sy0 == sy1) {
								// zero-length butt-capped line has no stroke area
							} else {
								dx = half;
								dy = half;
							}
						}
					}
					if (fill || dx > 0 || dy > 0) {
						x0 = Math.min(x0, sx0 - dx);
						x1 = Math.max(x1, sx1 + dx);
						y0 = Math.min(y0, sy0 - dy);
						y1 = Math.max(y1, sy1 + dy);
					}
				}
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
			var lx = inverse.mapX(x, y), ly = inverse.mapY(x, y);
			if (how == "bounding-box") {
				var b = bounds(el, new Matrix());
				if (b[2] > 0 && b[3] > 0 && lx >= b[0] && lx <= b[0] + b[2] && ly >= b[1] && ly <= b[1] + b[3]) out.push(el);
				return;
			}
			var painted = how == "auto" || how == "visiblepainted" || how == "painted" || how == "visiblePainted";
			inline function part(name:String):Bool
				return painted ? css.text(name) != "none" : how == "all" || how == "visible" || StringTools.endsWith(how.toLowerCase(), name);
			// (an image's, and a text's characters' cells, whichever of the two counts)
			var cell = el.localName == "text" || el.localName == "tspan" || el.localName == "image", fill = part("fill"), stroke = part("stroke");
			if (touches(el, lx, ly, fill || cell && (stroke || el.localName == "image"), stroke && !cell)) out.push(el);
		}
		visit(svg);
		return out;
	}
}
