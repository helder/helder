package helder.engine.ui.svg;

import helder.core.Color;

import helder.engine.canvas.Matrix;
import helder.engine.canvas.SvgPath;
import helder.engine.css.CssCascade;
import helder.engine.css.CssIntern;
import helder.engine.css.CssLength;
import helder.engine.css.CssProperty;
import helder.engine.css.CssRgba;
import helder.engine.css.CssSheet;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.dom.Element;
import helder.engine.dom.XmlParser;
import helder.engine.ui.svg.Svg;

using StringTools;

// An svg element's drawing as the engine styled it: its geometry from its
// attributes (x, y, cx, cy, r, rx, ry, a rect's width and height from CSS
// where set there; one set to 0 is taken as not set), its paint from the cascade's computed values (sheets, <style>
// elements, style attributes, presentation attributes: CssHints), inherited
// as SVG inherits (a use's content from the use). An SVG image's text is a
// document of its own (XmlParser), cascaded alone (no user agent's rules).
// Drawn: svg, g, a, path (all of its data, arcs as cubic curves), rect
// (rounded), circle, ellipse, line, polyline, polygon; fill and stroke (a
// colour, currentcolor, none; linear and radial gradients: their units,
// transform, spread and stops, href'd ones), their opacities, opacity (a
// group's composited as one), fill-rule, stroke-width, stroke-linecap,
// stroke-linejoin, stroke-miterlimit, stroke-dasharray, stroke-dashoffset,
// display, transform; use (of an element or a symbol, its viewBox fitted,
// clipped to its viewport, as a nested svg is); clip-path (a clipPath's
// shapes, in user units); lengths in percentages of the viewport; text
// (SvgText: where a document's cascade is linked). Not drawn: images, patterns (a pattern paint draws nothing), masks,
// filters, markers; defs, title and the like are skipped.
class SvgTree {
	static inline var NS = "http://www.w3.org/2000/svg";
	static inline var XLINK = "http://www.w3.org/1999/xlink";
	static var none:Null<CssSheet> = null;
	static final IDENTITY = new Matrix();

	// a text element's glyphs as paths (SvgText's: the open world's, HtmlOpen; null: no text drawn)
	public static var texts:Null<(SvgTree, Element) -> Array<{el:Element, path:Array<Float>}>> = null;

	// the elements by id (use, gradients, clips), the viewport's size in user units
	final ids = new Map<String, Element>();
	final styles:CssStyles;
	final viewW:Float;
	final viewH:Float;
	// (its texts' fonts by their styles: SvgText's)
	final fonts = new haxe.ds.ObjectMap<CssStyle, helder.engine.ui.box.BoxInline>();
	// (immutable SvgStyle cache by CssStyle when depth == 0 and inherited.color == rootColor)
	final styleCache = new haxe.ds.ObjectMap<CssStyle, SvgStyle>();
	var clipCache:Null<Map<String, Null<SvgClip>>> = null;
	var rootColor:Null<Color> = null;
	var rootR = 0.0;
	var rootG = 0.0;
	var rootB = 0.0;
	var rootA = 1.0;
	// how deep uses are (a use of its own ancestor would never end)
	var depth = 0;

	function new(el:Element, styles:CssStyles, viewW:Float, viewH:Float) {
		this.styles = styles;
		this.viewW = viewW;
		this.viewH = viewH;
		index(el);
	}

	// an SVG image's text: a document of its own, its outermost svg element's drawing
	public static function read(text:String):Svg {
		none ??= CssSheet.parse("", UserAgent);
		// (no sheet of its own and a viewBox, likely: parsed into one
		// document shared by such images and cascaded there, the cascade's
		// root style resolved once, not each image's (most of a small one's
		// time); one without a viewBox keeps its element to build again at
		// another size, so its own document, not pinning the shared one)
		if (text.indexOf("<style") < 0 && text.indexOf("viewBox") >= 0) {
			if (shared == null || sharedCount++ >= SHARED) {
				// (its root parsed, as each image is: no DOM's mutations linked)
				final d = XmlParser.document('<svg xmlns="$NS"/>', null);
				shared = {doc: d, styles: CssCascade.styles(d, {userAgent: none})};
				sharedCount = 0;
			}
			final errors = [];
			final el = XmlParser.under(shared.doc.documentElement, text, errors);
			check(el, errors);
			return of(el, shared.styles, true);
		}
		final errors = [];
		final doc = XmlParser.document(text, errors);
		check(doc.documentElement, errors);
		return of(doc.documentElement, CssCascade.styles(doc, {userAgent: none}), true);
	}

	static function check(el:Null<Element>, errors:Array<helder.engine.dom.ParseError>) {
		if (errors.length > 0) throw 'Svg: not well-formed (${errors[0].code})';
		if (el == null || el.namespaceURI != NS || el.localName != "svg") throw "Svg: no svg element";
	}

	// (images cascaded in one document before it is made again: what it holds bounded)
	static inline var SHARED = 256;
	static var shared:Null<{doc:helder.engine.dom.Document, styles:CssStyles}> = null;
	static var sharedCount = 0;

	// now: its drawing made at once (an image's, which holds no document), else when it is first drawn
	public static function of(el:Element, styles:CssStyles, now = false):Svg {
		var vb:Null<SvgBox> = null;
		final v = el.getAttribute("viewBox");
		if (v != null) {
			final n = numbers(v);
			if (n.length == 4 && n[2] > 0 && n[3] > 0) vb = {x: n[0], y: n[1], w: n[2], h: n[3]};
		}
		final nw = length(el.getAttribute("width")), nh = length(el.getAttribute("height"));
		var w = nw, h = nh;
		if (Math.isNaN(w)) w = vb != null ? (Math.isNaN(h) ? vb.w : h * vb.w / vb.h) : 300;
		if (Math.isNaN(h)) h = vb != null ? w * vb.h / vb.w : 150;
		var ax:Null<Float> = 0.5, ay:Null<Float> = 0.5, slice = false;
		final par = el.getAttribute("preserveAspectRatio");
		if (par != null) {
			final p = par.trim().split(" ").filter(s -> s != "");
			if (p.length > 0) {
				final a = p[0];
				inline function pos(s:String):Float
					return s == "Min" ? 0 : s == "Max" ? 1 : 0.5;
				if (a == "none") {
					ax = null;
					ay = null;
				} else if (a.length == 8) {
					ax = pos(a.substr(1, 3));
					ay = pos(a.substr(5, 3));
				}
				slice = p.length > 1 && p[1] == "slice";
			}
		}
		if (!now && styles.hasTransitions) styled(el, styles);
		final svg = @:privateAccess new Svg(w, h, vb, ax, ay, slice, now ? sized(el, styles, vb != null ? vb.w : w, vb != null ? vb.h : h) : null);
		// (kept after to build again at another size only where percentages are of the box: no viewBox)
		if (!now || vb == null) @:privateAccess svg.source = {el: el, styles: styles};
		@:privateAccess svg.naturalWidth = nw;
		@:privateAccess svg.naturalHeight = nh;
		@:privateAccess svg.ratio = !Math.isNaN(nw) && !Math.isNaN(nh) && nh > 0 ? nw / nh : vb != null ? vb.w / vb.h : Math.NaN;
		return svg;
	}

	// (what is drawn has its style now, the one a transition starts from, though it is drawn later)
	static function styled(el:Element, styles:CssStyles) {
		if (skipped(el.localName)) return;
		if (styles.mightTransition(el) || (el.hasAttributes() && el.hasAttribute("style"))) {
			if (styles.computed(el).keyword(Display) == "none") return;
		}
		var c = el.firstElementChild;
		while (c != null) {
			if (c.namespaceURI == NS) styled(c, styles);
			c = c.nextElementSibling;
		}
	}

	// the outermost svg element's group at a viewport of w by h user units
	public static function sized(el:Element, styles:CssStyles, w:Float, h:Float):SvgGroup
		return new SvgTree(el, styles, w, h).root(el);

	function index(el:Element) {
		var c = el.firstElementChild;
		while (c != null) {
			final id = c.getAttribute("id");
			if (id != null && !ids.exists(id)) ids.set(id, c);
			index(c);
			c = c.nextElementSibling;
		}
	}

	function root(el:Element):SvgGroup {
		final css = styles.computed(el), style = new SvgStyle();
		apply(style, css, null, true);
		rootColor = style.color;
		final rc = css.color(Color);
		rootR = rc.r;
		rootG = rc.g;
		rootB = rc.b;
		rootA = rc.a;
		final g = new SvgGroup(IDENTITY, unit(css.number(Opacity)));
		if (css.keyword(Display) != "none") children(el, g, style);
		return g;
	}

	function children(el:Element, into:SvgGroup, inherited:SvgStyle) {
		var c = el.firstElementChild;
		while (c != null) {
			if (c.namespaceURI == NS) element(c, into, inherited, false);
			c = c.nextElementSibling;
		}
	}

	// the elements not drawn where they are
	static function skipped(name:String):Bool
		return switch name {
			case "defs" | "title" | "desc" | "metadata" | "clipPath" | "mask" | "linearGradient" | "radialGradient" | "pattern" | "symbol" | "marker" | "filter"
				| "style" | "script": true;
			case _: false;
		}

	// an element into a group; used: drawn by a use (a symbol then drawn)
	function element(c:Element, into:SvgGroup, inherited:SvgStyle, used:Bool) {
		final name = c.localName;
		if (skipped(name) && !(used && name == "symbol")) return;
		final css = styles.computed(c);
		if (css.keyword(Display) == "none") return;
		var style:SvgStyle;
		if (depth == 0 && inherited.color == rootColor) {
			style = styleCache.get(css);
			if (style == null) {
				style = new SvgStyle();
				style.color = rootColor;
				final col = css.color(Color);
				if (col.r != rootR || col.g != rootG || col.b != rootB || col.a != rootA) style.color = argb(col);
				applyPaint(style, css, null, true);
				styleCache.set(css, style);
			}
		} else {
			style = inherited.copy();
			apply(style, css, c.parentElement == null ? null : styles.computed(c.parentElement), depth == 0);
		}
		final tr = c.getAttribute("transform");
		var m = tr == null ? IDENTITY : transform(tr);
		final opacity = unit(css.number(Opacity));
		// (clipped: drawn into a group of its transform with the clip, itself untransformed)
		final clip = clipPath(c);
		if (clip != null) {
			final g = new SvgGroup(m, 1);
			g.clip = clip;
			into.children.push(g);
			into = g;
			m = IDENTITY;
		}
		switch name {
			case "g" | "svg" | "a" | "symbol":
				var g = new SvgGroup(m, opacity);
				if (name == "svg") {
					// (a nested viewport: at x, y, clipped to its size, its viewBox fitted)
					final wa = c.getAttribute("width"), ha = c.getAttribute("height");
					final w = wa == null ? viewW : num(wa), h = ha == null ? viewH : num(ha);
					g = new SvgGroup(m.clone().translate(num(c.getAttribute("x")), num(c.getAttribute("y"))), opacity);
					g.clip = SvgGroup.box(0, 0, w, h);
					final vba = c.getAttribute("viewBox");
					final vb = vba == null ? [] : numbers(vba);
					if (vb.length == 4 && vb[2] > 0 && vb[3] > 0) {
						final inner = new SvgGroup(fit(vb, w, h), 1);
						g.children.push(inner);
						into.children.push(g);
						children(c, inner, style);
						return;
					}
				}
				children(c, g, style);
				into.children.push(g);
			case "use":
				final target = ref(href(c));
				if (target == null || depth > 16) return;
				final tx = num(c.getAttribute("x")), ty = num(c.getAttribute("y"));
				if (tx != 0 || ty != 0) {
					if (m == IDENTITY) m = new Matrix();
					m.translate(tx, ty);
				}
				final g = new SvgGroup(m, opacity);
				var inner = g;
				if (target.localName == "symbol") {
					// (a symbol: a viewport of the use's size (the outer one's by default), clipped, its viewBox fitted)
					final wa = c.getAttribute("width"), ha = c.getAttribute("height");
					final w = wa == null ? viewW : num(wa), h = ha == null ? viewH : num(ha);
					g.clip = SvgGroup.box(0, 0, w, h);
					final vba = target.getAttribute("viewBox");
					final vb = vba == null ? [] : numbers(vba);
					if (vb.length == 4 && vb[2] > 0 && vb[3] > 0) {
						inner = new SvgGroup(fit(vb, w, h), 1);
						g.children.push(inner);
					}
				}
				depth++;
				element(target, inner, style, true);
				depth--;
				into.children.push(g);
			case "text" if (texts != null):
				// (its tspans' paint their own, their opacity with the text's)
				final g = new SvgGroup(m, opacity);
				for (t in texts(this, c)) if (styles.computed(t.el).keyword(Visibility) == "visible") g.children.push(new SvgShape(t.path, IDENTITY, painted(t.el, c, style), 1));
				if (g.children.length > 0) into.children.push(g);
			case _:
				final path = shape(name, c, css);
				if (path != null && path.length > 0) into.children.push(new SvgShape(path, m, style, opacity));
		}
	}

	// (a tspan's paint in a text of style's)
	function painted(el:Element, text:Element, style:SvgStyle):SvgStyle {
		if (el == text) return style;
		final s = painted(el.parentElement, text, style).copy();
		apply(s, styles.computed(el), styles.computed(el.parentElement), depth == 0);
		return s;
	}

	// The element's painting properties into s: all of them where it is
	// drawn under its parent element (its computed values inherited from
	// there already); under a use, each inherited one only where its
	// computed value is not its parent element's (set on it, not passed
	// down: the rest the use's). color only where set, currentcolor else
	// the painter's.
	function apply(s:SvgStyle, css:CssStyle, parent:Null<CssStyle>, all:Bool) {
		// (color first: currentcolor in this element's fill is its; at the
		// root the painter's (an inline svg's its element's color, an image's
		// black, render's), unless the drawing makes it another)
		final c = css.color(Color);
		if (parent == null ? c.r + c.g + c.b != 0 || c.a != 1 : differs(css, parent, Color)) s.color = argb(c);
		applyPaint(s, css, parent, all);
	}

	function applyPaint(s:SvgStyle, css:CssStyle, parent:Null<CssStyle>, all:Bool) {
		inline function own(p:CssProperty):Bool
			return all || differs(css, parent, p);
		if (own(Fill)) s.fill = paint(css, Fill, s);
		if (own(Stroke)) s.stroke = paint(css, Stroke, s);
		if (own(FillOpacity)) s.fillOpacity = unit(css.number(FillOpacity));
		if (own(StrokeOpacity)) s.strokeOpacity = unit(css.number(StrokeOpacity));
		if (own(StrokeWidth)) {
			final w = resolve(css.length(StrokeWidth), diagonal());
			if (w >= 0) s.strokeWidth = w;
		}
		if (own(StrokeLinecap)) s.cap = switch css.keyword(StrokeLinecap) {
			case "round": 1;
			case "square": 2;
			case _: 0;
		}
		if (own(StrokeLinejoin)) s.join = switch css.keyword(StrokeLinejoin) {
			case "round": 1;
			case "bevel": 2;
			case _: 0;
		}
		if (own(StrokeMiterlimit)) {
			final l = css.number(StrokeMiterlimit);
			if (l >= 1) s.miterLimit = l;
		}
		if (own(FillRule)) s.evenOdd = css.keyword(FillRule) == "evenodd";
		if (own(StrokeDasharray)) {
			// (none, a negative length or all zero: solid; an odd count repeated)
			final d = [for (t in css.terms(StrokeDasharray)) switch t {
				case Number(v, _) | Dimension(v, "px"): v;
				case Percentage(v): v * diagonal() / 100;
				case _: continue;
			}];
			var sum = 0.0, bad = false;
			for (x in d) {
				if (x < 0) bad = true;
				sum += x;
			}
			s.dashes = d.length == 0 || bad || sum <= 0 ? null : d.length % 2 == 1 ? d.concat(d) : d;
		}
		if (own(StrokeDashoffset)) {
			final o = resolve(css.length(StrokeDashoffset), diagonal());
			if (o == o) s.dashOffset = o;
		}
	}

	// (terms, not their text: currentcolor's text is the colour it is now)
	static function differs(css:CssStyle, parent:Null<CssStyle>, p:CssProperty):Bool {
		if (parent == null) return true;
		final a = css.terms(p), b = parent.terms(p);
		return a != b && CssIntern.key(a) != CssIntern.key(b);
	}

	// a fill's or a stroke's paint: none, a colour, currentcolor (s's), a
	// gradient (else the fallback colour after it, or nothing: a pattern is not drawn)
	function paint(css:CssStyle, p:CssProperty, s:SvgStyle):SvgPaint {
		final terms = css.terms(p);
		if (terms.length == 0) return None;
		return switch terms[0] {
			case Keyword("none"): None;
			case Url(u, _):
				final g = u.startsWith("#") ? gradient(u.substr(1), s) : null;
				g ?? (terms.length > 1 ? colour(terms.slice(1), s) : None);
			case _: colour(terms, s);
		}
	}

	function colour(terms:Array<CssTerm>, s:SvgStyle):SvgPaint {
		return switch terms {
			case [Keyword("none")]: None;
			case [Color(c)] if (c.keyword == "currentcolor"): s.color != null ? Rgba(s.color) : Current;
			case _:
				final c = CssRgba.argb(terms);
				c == null ? None : Rgba(c);
		}
	}

	// a gradient by id: its attributes and stops, from the gradients it
	// href's where it has none; one stop: that colour; none: no paint
	function gradient(id:String, s:SvgStyle):Null<SvgPaint> {
		final el = ids.get(id);
		if (el == null || (el.localName != "linearGradient" && el.localName != "radialGradient")) return null;
		final chain = [el];
		while (chain.length < 16) {
			final next = ref(href(chain[chain.length - 1]));
			if (next == null || chain.contains(next)) break;
			chain.push(next);
		}
		function attr(a:String):Null<String> {
			for (e in chain) if (e.getAttribute(a) != null) return e.getAttribute(a);
			return null;
		}
		final g = new SvgGradient();
		g.linear = el.localName == "linearGradient";
		g.boundingBox = attr("gradientUnits") != "userSpaceOnUse";
		if (attr("gradientTransform") != null) g.matrix = transform(attr("gradientTransform"));
		g.spread = switch attr("spreadMethod") {
			case "reflect": 1;
			case "repeat": 2;
			case _: 0;
		}
		// (a coordinate: a fraction of the box, or of the viewport in user units)
		function coord(a:String, def:Float, size:Float):Float {
			var v = attr(a);
			if (v == null) return def;
			v = v.trim();
			final f = Std.parseFloat(v);
			if (Math.isNaN(f)) return def;
			return v.endsWith("%") ? f / 100 * (g.boundingBox ? 1 : size) : f;
		}
		if (g.linear) {
			g.x1 = coord("x1", 0, viewW);
			g.y1 = coord("y1", 0, viewH);
			g.x2 = coord("x2", g.boundingBox ? 1 : viewW, viewW);
			g.y2 = coord("y2", 0, viewH);
		} else {
			final diag = diagonal();
			g.cx = coord("cx", g.boundingBox ? 0.5 : viewW / 2, viewW);
			g.cy = coord("cy", g.boundingBox ? 0.5 : viewH / 2, viewH);
			g.r = coord("r", g.boundingBox ? 0.5 : diag / 2, diag);
			g.fx = coord("fx", g.cx, viewW);
			g.fy = coord("fy", g.cy, viewH);
		}
		final stops:Array<Element> = [];
		for (e in chain) {
			var c = e.firstElementChild;
			while (c != null) {
				if (c.namespaceURI == NS && c.localName == "stop") stops.push(c);
				c = c.nextElementSibling;
			}
			if (stops.length > 0) break;
		}
		var last = 0.0;
		for (st in stops) {
			final o = (st.getAttribute("offset") ?? "0").trim();
			var off = o.endsWith("%") ? Std.parseFloat(o) / 100 : Std.parseFloat(o);
			if (Math.isNaN(off)) off = 0;
			// (offsets clamped, never going back)
			off = Math.max(last, Math.min(1, Math.max(0, off)));
			last = off;
			final css = styles.computed(st);
			final c:Int = switch colour(css.terms(StopColor), s) {
				case Rgba(c): c;
				case _: 0xFF000000;
			}
			final a = unit(css.number(StopOpacity));
			g.offsets.push(off);
			g.colors.push((Std.int(Math.round(((c >>> 24) & 255) * a)) << 24) | (c & 0xFFFFFF));
		}
		if (g.offsets.length == 0) return None;
		if (g.offsets.length == 1) return Rgba(g.colors[0]);
		return Gradient(g);
	}

	// a clip-path's clip (an attribute, or the style attribute's: the
	// cascade has no clip-path): url(#id) of a clipPath, its shapes (null: none)
	function clipPath(el:Element):Null<SvgClip> {
		var v = el.getAttribute("clip-path");
		final style = el.getAttribute("style");
		if (style != null && style.indexOf("clip-path") >= 0) for (d in style.split(";")) {
			final i = d.indexOf(":");
			if (i > 0 && d.substr(0, i).trim() == "clip-path") v = d.substr(i + 1);
		}
		if (v == null) return null;
		v = v.trim();
		if (!v.startsWith("url(")) return null;
		final close = v.indexOf(")");
		var id = v.substring(4, close < 0 ? v.length : close).trim();
		if (id.startsWith("'") || id.startsWith('"')) id = id.substr(1, id.length - 2);
		if (clipCache != null && clipCache.exists(id)) return clipCache.get(id);
		final clip = ref(id);
		if (clip == null || clip.localName != "clipPath") {
			(clipCache ??= new Map()).set(id, null);
			return null;
		}
		final ct = clip.getAttribute("transform");
		final base = ct == null ? IDENTITY : transform(ct);
		final out:SvgClip = [];
		var c = clip.firstElementChild;
		while (c != null) {
			final cCss = c.namespaceURI == NS ? styles.computed(c) : null;
			final path = cCss != null && cCss.keyword(Display) != "none" ? shape(c.localName, c, cCss) : null;
			if (path != null && path.length > 0) {
				final tr = c.getAttribute("transform");
				final m = tr == null ? base : base.clone().multiply(transform(tr));
				out.push({path: path, matrix: m, evenOdd: (c.getAttribute("clip-rule") ?? clip.getAttribute("clip-rule")) == "evenodd"});
			}
			c = c.nextElementSibling;
		}
		// (a clipPath with nothing in it clips everything away)
		if (out.length == 0) out.push({path: [0, 0, 0, 3], matrix: base, evenOdd: false});
		(clipCache ??= new Map()).set(id, out);
		return out;
	}

	// a shape element's path (null: not one)
	function shape(name:String, el:Element, ?cssIn:CssStyle):Null<Array<Float>> {
		inline function a(n:String):Null<String>
			return el.getAttribute(n);
		if (name == "path") {
			final d = a("d");
			return d == null ? null : SvgPath.commands(d);
		}
		if (name == "line") {
			return [0.0, len(a("x1"), 0), len(a("y1"), 1), 1.0, len(a("x2"), 0), len(a("y2"), 1)];
		}
		final css = cssIn ?? (styles == null ? null : styles.computed(el));
		// (a geometry property: CSS's where it is set there, else the attribute's, else none)
		function geo(p:CssProperty, n:String, axis:Int, none = 0.0):Float {
			final v = css == null ? 0.0 : css.length(p).resolve(axis == 0 ? viewW : axis == 1 ? viewH : diagonal());
			if (v != 0 && !Math.isNaN(v)) return v;
			final av = a(n);
			return av == null ? none : len(av, axis);
		}
		switch name {
			case "rect":
				final x = geo(X, "x", 0), y = geo(Y, "y", 1), w = geo(Width, "width", 0), h = geo(Height, "height", 1);
				if (w <= 0 || h <= 0) return null;
				var rx = geo(Rx, "rx", 0, Math.NaN), ry = geo(Ry, "ry", 1, Math.NaN);
				if (Math.isNaN(rx)) rx = Math.isNaN(ry) ? 0 : ry;
				if (Math.isNaN(ry)) ry = rx;
				rx = Math.min(Math.max(rx, 0), w / 2);
				ry = Math.min(Math.max(ry, 0), h / 2);
				if (rx == 0 || ry == 0) {
					return [0.0, x, y, 1.0, x + w, y, 1.0, x + w, y + h, 1.0, x, y + h, 3.0];
				}
				final p:Array<Float> = [0.0, x + rx, y, 1.0, x + w - rx, y];
				final k = 0.5522847498307936, kx = rx * k, ky = ry * k;
				SvgPath.cubic(p, x + w - rx + kx, y, x + w, y + ry - ky, x + w, y + ry);
				p.push(1.0); p.push(x + w); p.push(y + h - ry);
				SvgPath.cubic(p, x + w, y + h - ry + ky, x + w - rx + kx, y + h, x + w - rx, y + h);
				p.push(1.0); p.push(x + rx); p.push(y + h);
				SvgPath.cubic(p, x + rx - kx, y + h, x, y + h - ry + ky, x, y + h - ry);
				p.push(1.0); p.push(x); p.push(y + ry);
				SvgPath.cubic(p, x, y + ry - ky, x + rx - kx, y, x + rx, y);
				p.push(3.0);
				return p;
			case "circle" | "ellipse":
				final cx = geo(Cx, "cx", 0), cy = geo(Cy, "cy", 1);
				var rx = name == "circle" ? geo(R, "r", 2) : geo(Rx, "rx", 0, Math.NaN), ry = name == "circle" ? rx : geo(Ry, "ry", 1, Math.NaN);
				if (Math.isNaN(rx)) rx = ry;
				if (Math.isNaN(ry)) ry = rx;
				if (!(rx > 0 && ry > 0)) return null;
				final p:Array<Float> = [];
				SvgPath.ellipse(p, cx, cy, rx, ry);
				return p;
			case "polyline" | "polygon":
				final pts = a("points");
				if (pts == null) return null;
				final n = numbers(pts);
				if (n.length < 2) return null;
				final p:Array<Float> = [];
				var i = 0;
				while (i + 1 < n.length) {
					p.push(i == 0 ? 0.0 : 1.0);
					p.push(n[i]);
					p.push(n[i + 1]);
					i += 2;
				}
				if (name == "polygon") p.push(3.0);
				return p;
			case _:
				return null;
		}
	}

	// (a use's or a gradient's href, SVG 2's or XLink's)
	static function href(el:Element):Null<String>
		return el.getAttribute("href") ?? el.getAttributeNS(XLINK, "href");

	// (an element of this drawing by #id)
	function ref(id:Null<String>):Null<Element>
		return id != null && id.startsWith("#") ? ids.get(id.substr(1)) : null;

	// a viewBox fitted to w by h (xMidYMid meet)
	static function fit(vb:Array<Float>, w:Float, h:Float):Matrix {
		final k = Math.min(w / vb[2], h / vb[3]);
		return new Matrix(k, 0, 0, k, (w - vb[2] * k) / 2 - vb[0] * k, (h - vb[3] * k) / 2 - vb[1] * k);
	}

	// (the viewport's normalized diagonal, SVG 2 §8.9)
	inline function diagonal():Float
		return Math.sqrt((viewW * viewW + viewH * viewH) / 2);

	// (a computed length in user units: px, a number, a percentage of basis; NaN otherwise)
	static function resolve(l:CssLength, basis:Float):Float
		return l.kind == Plain ? l.value : l.resolve(basis);

	static function argb(c:CssRgba):Int
		return (Math.round(c.a * 255) << 24) | (Math.round(c.r * 255) << 16) | (Math.round(c.g * 255) << 8) | Math.round(c.b * 255);

	static inline function unit(f:Float):Float
		return Math.isNaN(f) ? 1 : f < 0 ? 0 : f > 1 ? 1 : f;

	static function num(s:Null<String>):Float {
		if (s == null) return 0;
		final f = Std.parseFloat(s);
		return Math.isNaN(f) ? 0 : f;
	}

	// (a length, a percentage of the viewport's width (axis 0), height (1) or
	// normalized diagonal (2), SVG 2 §8.9)
	function len(s:Null<String>, axis:Int):Float {
		if (s == null) return 0;
		s = s.trim();
		if (!s.endsWith("%")) return num(s);
		return num(s.substr(0, s.length - 1)) * (axis == 0 ? viewW : axis == 1 ? viewH : diagonal()) / 100;
	}

	// (an absolute length in px: a number, or with px, in, cm, mm, pt, pc; NaN for a percentage, auto or none)
	static function length(s:Null<String>):Float {
		if (s == null) return Math.NaN;
		s = s.trim().toLowerCase();
		// (a number: [+-]?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?, then a unit or none; no regex, text's x and y lists read each)
		final n = s.length;
		var i = 0;
		inline function digit(k:Int):Bool
			return k < n && s.fastCodeAt(k) >= "0".code && s.fastCodeAt(k) <= "9".code;
		if (i < n && (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code)) i++;
		final whole = digit(i);
		while (digit(i))
			i++;
		if (i < n && s.fastCodeAt(i) == ".".code) {
			if (!whole && !digit(i + 1)) return Math.NaN;
			i++;
			while (digit(i))
				i++;
		} else if (!whole) return Math.NaN;
		if (i < n && s.fastCodeAt(i) == "e".code) {
			var k = i + 1;
			if (k < n && (s.fastCodeAt(k) == "+".code || s.fastCodeAt(k) == "-".code)) k++;
			if (digit(k)) {
				while (digit(k))
					k++;
				i = k;
			}
		}
		final v = Std.parseFloat(s.substr(0, i));
		return v * switch s.substr(i) {
			case "": 1;
			case "px": 1;
			case "in": 96;
			case "cm": 96 / 2.54;
			case "mm": 96 / 25.4;
			case "q": 96 / 101.6;
			case "pt": 96 / 72;
			case "pc": 16;
			case _: Math.NaN;
		};
	}

	// the numbers in a list: "1,2 3-4.5e2.5" (separators, signs and dots split them)
	public static function numbers(s:String):Array<Float> {
		final out:Array<Float> = [], n = s.length;
		var i = 0;
		while (i < n) {
			final c = s.fastCodeAt(i);
			if (c == " ".code || c == ",".code || c == "\t".code || c == "\n".code || c == "\r".code) {
				i++;
				continue;
			}
			final start = i;
			if (c == "+".code || c == "-".code) i++;
			var dot = false, digits = false;
			while (i < n) {
				final d = s.fastCodeAt(i);
				if (d >= "0".code && d <= "9".code) {
					digits = true;
					i++;
				} else if (d == ".".code && !dot) {
					dot = true;
					i++;
				} else
					break;
			}
			if (i < n && digits && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
				var j = i + 1;
				if (j < n && (s.fastCodeAt(j) == "+".code || s.fastCodeAt(j) == "-".code)) j++;
				if (j < n && s.fastCodeAt(j) >= "0".code && s.fastCodeAt(j) <= "9".code) {
					i = j;
					while (i < n && s.fastCodeAt(i) >= "0".code && s.fastCodeAt(i) <= "9".code) i++;
				}
			}
			// (not a number: the list ends)
			if (!digits) break;
			out.push(Std.parseFloat(s.substring(start, i)));
		}
		return out;
	}

	// a transform list: matrix, translate, scale, rotate, skewX, skewY
	public static function transform(s:String):Matrix {
		final m = new Matrix(), n = s.length;
		var i = 0;
		// (each name, spaces maybe, and its arguments in parentheses; anything else skipped)
		inline function letter(k:Int):Bool {
			final c = k < n ? s.fastCodeAt(k) | 32 : 0;
			return c >= "a".code && c <= "z".code;
		}
		while (i < n) {
			if (!letter(i)) {
				i++;
				continue;
			}
			final start = i;
			while (letter(i)) i++;
			final name = s.substring(start, i);
			while (i < n && s.isSpace(i)) i++;
			if (i >= n || s.fastCodeAt(i) != "(".code) continue;
			final close = s.indexOf(")", i);
			if (close < 0) break;
			final a = numbers(s.substring(i + 1, close));
			i = close + 1;
			inline function arg(i:Int, def:Float):Float
				return i < a.length ? a[i] : def;
			switch name {
				case "matrix" if (a.length == 6): m.transform(a[0], a[1], a[2], a[3], a[4], a[5]);
				case "translate": m.translate(arg(0, 0), arg(1, 0));
				case "scale": m.scale(arg(0, 1), arg(1, arg(0, 1)));
				case "rotate": m.translate(arg(1, 0), arg(2, 0)).rotate(arg(0, 0) * Math.PI / 180).translate(-arg(1, 0), -arg(2, 0));
				case "skewX": m.transform(1, 0, Math.tan(arg(0, 0) * Math.PI / 180), 1, 0, 0);
				case "skewY": m.transform(1, Math.tan(arg(0, 0) * Math.PI / 180), 0, 1, 0, 0);
				case _:
			}
		}
		return m;
	}
}
