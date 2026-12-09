package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssColors;

import helder.engine.css.CssProperty;
import helder.engine.css.CssSheet;
import helder.engine.css.CssTerm;
import helder.engine.dom.Element;
import helder.engine.dom.Node;

using StringTools;

// HTML's presentational hints its Rendering section says in prose (the
// ones it writes as CSS are CssUserAgent.hints()): attributes mapped to
// properties, as WeasyPrint's -p does. Colours by the legacy colour value
// rules (a name, or hex with or without #), lengths by the rules for
// dimension values (px, or a percentage).
@:access(helder.engine.dom.Element)
class CssHints {
	static inline var HTML = "http://www.w3.org/1999/xhtml";

	// (HTML's list numbering, applied whether or not hints are: li's value
	// as counter-set, ol's start and reversed as counter-reset, Rendering
	// §15.3.7; a list numbers wrongly without them)
	public static function lists(el:Element):Null<Array<CssDeclared>> {
		if (el.namespaceURI != HTML) return null;
		switch el.localName {
			case "li":
				var v = integer(el.getAttribute("value"));
				return v == null ? null : counter(CounterSet, false, v);
			case "ol":
				var start = integer(el.getAttribute("start"));
				if (el.hasAttribute("reversed")) return counter(CounterReset, true, start == null ? null : start + 1);
				return start == null ? null : counter(CounterReset, false, start - 1);
			case _: return null;
		}
	}

	// (`counter-set: list-item 3`, `counter-reset: reversed(list-item) 4`, as
	// a sheet compiles them: no parser for every cascade)
	static function counter(p:CssProperty, reversed:Bool, value:Null<Int>):Array<CssDeclared> {
		var name = CssTerm.Ident("list-item");
		var terms = [reversed ? CssTerm.Func("reversed", [name]) : name];
		if (value != null) terms.push(CssTerm.Number(value, true));
		return [{property: CssProperties.name(p), id: p, value: Terms(terms), important: false}];
	}

	// (HTML's rules for parsing integers: spaces, a sign, digits, the rest ignored)
	static function integer(text:Null<String>):Null<Int> {
		if (text == null) return null;
		var k = 0, n = text.length;
		while (k < n && " \t\n\r\x0C".indexOf(text.charAt(k)) >= 0) k++;
		var negative = false;
		if (k < n && (text.charAt(k) == "-" || text.charAt(k) == "+")) negative = text.charAt(k++) == "-";
		var start = k;
		var v = 0.0;
		while (k < n && text.charCodeAt(k) >= "0".code && text.charCodeAt(k) <= "9".code) v = v * 10 + (text.charCodeAt(k++) - "0".code);
		if (k == start) return null;
		if (v > 2147483647) v = 2147483647;
		return Std.int(negative ? -v : v);
	}

	// Fast ASCII plain number parser (matches /^\s*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\s*$/); returns NaN on mismatch.
	static function parsePlainNumber(s:String):Float {
		var n = s.length, i = 0;
		while (i < n) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 32 || c == 9 || c == 10 || c == 13 || c == 12) i++ else break;
		}
		var end = n;
		while (end > i) {
			var c = StringTools.fastCodeAt(s, end - 1);
			if (c == 32 || c == 9 || c == 10 || c == 13 || c == 12) end-- else break;
		}
		if (i >= end) return Math.NaN;
		var start = i;
		var c0 = StringTools.fastCodeAt(s, i);
		if (c0 == "+".code || c0 == "-".code) i++;
		var digits = 0;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c >= "0".code && c <= "9".code) {
				digits++;
				i++;
			} else break;
		}
		if (i < end && StringTools.fastCodeAt(s, i) == ".".code) {
			i++;
			while (i < end) {
				var c = StringTools.fastCodeAt(s, i);
				if (c >= "0".code && c <= "9".code) {
					digits++;
					i++;
				} else break;
			}
		}
		if (digits == 0) return Math.NaN;
		if (i < end) {
			var ce = StringTools.fastCodeAt(s, i);
			if (ce == "e".code || ce == "E".code) {
				i++;
				if (i < end) {
					var cs = StringTools.fastCodeAt(s, i);
					if (cs == "+".code || cs == "-".code) i++;
				}
				var expDigits = 0;
				while (i < end) {
					var c = StringTools.fastCodeAt(s, i);
					if (c >= "0".code && c <= "9".code) {
						expDigits++;
						i++;
					} else break;
				}
				if (expDigits == 0) return Math.NaN;
			}
		}
		if (i != end) return Math.NaN;
		return Std.parseFloat(start == 0 && end == n ? s : s.substring(start, end));
	}

	static final attrDeclCache = new Map<String, Array<CssDeclared>>();
	static var attrDeclCount = 0;

	static function cachedAttrDecl(prop:String, val:String, isLen:Bool):Array<CssDeclared> {
		var key = prop + ":" + val;
		var d = attrDeclCache.get(key);
		if (d != null) return d;
		if (attrDeclCount++ > 2048) {
			attrDeclCache.clear();
			attrDeclCount = 0;
		}
		var text = isLen && !Math.isNaN(parsePlainNumber(val)) ? '$prop: ${val}px;' : '$prop: $val;';
		d = CssSheet.attribute(text);
		attrDeclCache.set(key, d);
		return d;
	}

	static inline function pushDecls(out:Array<CssDeclared>, ds:Array<CssDeclared>) {
		for (d in ds) out.push(d);
	}

	static inline function lenTerm(prop:String, id:CssProperty, val:String, out:Array<CssDeclared>) {
		var num = parsePlainNumber(val);
		if (!Math.isNaN(num) && (num >= 0 || id == X || id == Y || id == Cx || id == Cy)) {
			out.push({property: prop, id: id, value: Terms([Dimension(num, "px")]), important: false});
		} else {
			pushDecls(out, cachedAttrDecl(prop, val, true));
		}
	}

	static inline function numTerm(prop:String, id:CssProperty, val:String, out:Array<CssDeclared>) {
		var num = parsePlainNumber(val);
		if (!Math.isNaN(num)) {
			out.push({property: prop, id: id, value: Terms([Number(num, Math.floor(num) == num)]), important: false});
		} else {
			pushDecls(out, cachedAttrDecl(prop, val, false));
		}
	}

	// Fast parser for common single SVG transform functions like `translate(10, 20)` or `translate(10)`
	static function fastSvgTransform(s:String):Null<CssDeclared> {
		var n = s.length, i = 0;
		while (i < n && StringTools.fastCodeAt(s, i) <= 32) i++;
		var end = n;
		while (end > i && StringTools.fastCodeAt(s, end - 1) <= 32) end--;
		// Check for `translate(...)`
		if (end - i > 11
			&& StringTools.fastCodeAt(s, end - 1) == ")".code
			&& StringTools.fastCodeAt(s, i) == "t".code
			&& StringTools.fastCodeAt(s, i + 1) == "r".code
			&& StringTools.fastCodeAt(s, i + 2) == "a".code
			&& StringTools.fastCodeAt(s, i + 3) == "n".code
			&& StringTools.fastCodeAt(s, i + 4) == "s".code
			&& StringTools.fastCodeAt(s, i + 5) == "l".code
			&& StringTools.fastCodeAt(s, i + 6) == "a".code
			&& StringTools.fastCodeAt(s, i + 7) == "t".code
			&& StringTools.fastCodeAt(s, i + 8) == "e".code) {
			var p = i + 9;
			while (p < end && StringTools.fastCodeAt(s, p) <= 32) p++;
			if (p < end && StringTools.fastCodeAt(s, p) == "(".code) {
				var bodyStart = p + 1, bodyEnd = end - 1;
				// Reject if there's another ')' inside (multiple transform functions)
				var k = bodyStart;
				while (k < bodyEnd) {
					if (StringTools.fastCodeAt(s, k) == ")".code) return null;
					k++;
				}
				// Parse 1 or 2 numbers separated by comma or whitespace
				k = bodyStart;
				while (k < bodyEnd && StringTools.fastCodeAt(s, k) <= 32) k++;
				var s0 = k;
				while (k < bodyEnd) {
					var c = StringTools.fastCodeAt(s, k);
					if (c <= 32 || c == ",".code) break;
					k++;
				}
				var e0 = k;
				var x = parsePlainNumber(s.substring(s0, e0));
				if (Math.isNaN(x)) return null;
				while (k < bodyEnd && (StringTools.fastCodeAt(s, k) <= 32 || StringTools.fastCodeAt(s, k) == ",".code)) k++;
				if (k == bodyEnd) {
					return {property: "transform", id: Transform, value: Terms([Func("translate", [Dimension(x, "px")])]), important: false};
				}
				var s1 = k;
				while (k < bodyEnd) {
					var c = StringTools.fastCodeAt(s, k);
					if (c <= 32 || c == ",".code) break;
					k++;
				}
				var e1 = k;
				while (k < bodyEnd && StringTools.fastCodeAt(s, k) <= 32) k++;
				if (k != bodyEnd) return null;
				var y = parsePlainNumber(s.substring(s1, e1));
				if (Math.isNaN(y)) return null;
				return {property: "transform", id: Transform, value: Terms([Func("translate", [Dimension(x, "px"), Delim(","), Dimension(y, "px")])]), important: false};
			}
		}
		return null;
	}

	// SVG's presentation attributes (SVG 2 §6.6) of the properties helder has:
	// declarations as the hints are, an author's rule of specificity zero
	// (an SVG element's style attribute and the sheets' rules over them).
	// Whether HTML's hints are taken or not.
	public static function presentation(el:Element):Array<CssDeclared> {
		if (el.namespaceURI != SVG || !el.hasAttributes()) return NONE;
		var tag = el.localName;
		var isAnim = tag == "animate" || tag == "animateMotion" || tag == "animateTransform" || tag == "set";
		var trAttr = tag == "pattern" ? "patternTransform" : (tag == "linearGradient" || tag == "radialGradient") ? "gradientTransform" : "transform";
		var out:Null<Array<CssDeclared>> = null;
		inline function ensureOut():Array<CssDeclared> {
			if (out == null) out = [];
			return out;
		}
		var al = el.attrs;
		if (al == null) al = el.attrList();
		var i = 0, len = al.length;
		while (i < len) {
			var a = al[i++];
			if (a.namespaceURI != null) continue;
			var name = a.name, v = a.value;
			if (v.length == 0 || v.indexOf(";") >= 0) continue;
			switch name {
				case "x":
					if (tag == "rect" || tag == "svg" || tag == "image" || tag == "foreignObject") lenTerm("x", X, v, ensureOut());
				case "y":
					if (tag == "rect" || tag == "svg" || tag == "image" || tag == "foreignObject") lenTerm("y", Y, v, ensureOut());
				case "width":
					if (tag == "rect" || tag == "svg" || tag == "image" || tag == "foreignObject") lenTerm("width", Width, v, ensureOut());
				case "height":
					if (tag == "rect" || tag == "svg" || tag == "image" || tag == "foreignObject") lenTerm("height", Height, v, ensureOut());
				case "cx":
					if (tag == "circle" || tag == "ellipse") lenTerm("cx", Cx, v, ensureOut());
				case "cy":
					if (tag == "circle" || tag == "ellipse") lenTerm("cy", Cy, v, ensureOut());
				case "r":
					if (tag == "circle") lenTerm("r", R, v, ensureOut());
				case "rx":
					if (tag == "ellipse" || tag == "rect") lenTerm("rx", Rx, v, ensureOut());
				case "ry":
					if (tag == "ellipse" || tag == "rect") lenTerm("ry", Ry, v, ensureOut());
				case "stroke-width":
					lenTerm("stroke-width", StrokeWidth, v, ensureOut());
				case "font-size":
					lenTerm("font-size", FontSize, v, ensureOut());
				case "opacity":
					numTerm("opacity", Opacity, v, ensureOut());
				case "fill-opacity":
					numTerm("fill-opacity", FillOpacity, v, ensureOut());
				case "stroke-opacity":
					numTerm("stroke-opacity", StrokeOpacity, v, ensureOut());
				case "stop-opacity":
					numTerm("stop-opacity", StopOpacity, v, ensureOut());
				case "stroke-miterlimit":
					numTerm("stroke-miterlimit", StrokeMiterlimit, v, ensureOut());
				case "fill":
					if (!isAnim) {
						var tv = v.trim();
						if (tv != "") pushDecls(ensureOut(), cachedAttrDecl("fill", tv, false));
					}
				case "stroke" | "fill-rule" | "stroke-linecap" | "stroke-linejoin" | "stroke-dasharray"
					| "stop-color" | "color" | "visibility" | "display" | "pointer-events" | "cursor"
					| "font-family" | "font-size-adjust" | "font-stretch" | "font-style" | "font-variant" | "font-weight"
					| "text-anchor" | "dominant-baseline" | "alignment-baseline" | "direction" | "unicode-bidi"
					| "clip-path" | "filter" | "mask" | "overflow" | "text-decoration" | "text-overflow"
					| "transform-origin" | "white-space":
					var tv = v.trim();
					if (tv != "") pushDecls(ensureOut(), cachedAttrDecl(name, tv, false));
				case "baseline-shift" | "letter-spacing" | "word-spacing" | "stroke-dashoffset":
					var tv = v.trim();
					if (tv != "") pushDecls(ensureOut(), cachedAttrDecl(name, tv, true));
				case _ if (name == trAttr):
					var fast = fastSvgTransform(v);
					if (fast != null) {
						ensureOut().push(fast);
					} else {
						var tcss = svgTransformCss(v);
						if (tcss != null) pushDecls(ensureOut(), cachedAttrDecl("transform", tcss, false));
					}
				case _:
			}
		}
		return out == null || out.length == 0 ? NONE : out;
	}

	static function svgTransformCss(s:String):Null<String> {
		var out = [], rest = s;
		var fn = ~/^\s*,?\s*(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)/;
		while (fn.match(rest)) {
			var name = fn.matched(1), raw = fn.matched(2).trim();
			var ns = [for (p in ~/[,\s]+/g.split(raw)) if (p != "") Std.parseFloat(p)];
			if (ns.length == 0) return null;
			for (x in ns) if (Math.isNaN(x)) return null;
			switch name {
				case "matrix" if (ns.length == 6): out.push('matrix(${ns.join(", ")})');
				case "translate" if (ns.length == 1): out.push('translate(${ns[0]}px)');
				case "translate" if (ns.length == 2): out.push('translate(${ns[0]}px, ${ns[1]}px)');
				case "scale" if (ns.length == 1): out.push('scale(${ns[0]})');
				case "scale" if (ns.length == 2): out.push('scale(${ns[0]}, ${ns[1]})');
				case "rotate" if (ns.length == 1): out.push('rotate(${ns[0]}deg)');
				case "rotate" if (ns.length == 3): out.push('translate(${ns[1]}px, ${ns[2]}px) rotate(${ns[0]}deg) translate(${-ns[1]}px, ${-ns[2]}px)');
				case "skewX" if (ns.length == 1): out.push('skewX(${ns[0]}deg)');
				case "skewY" if (ns.length == 1): out.push('skewY(${ns[0]}deg)');
				case _: return null;
			}
			rest = fn.matchedRight();
		}
		return rest.trim() == "" && out.length > 0 ? out.join(" ") : null;
	}

	static inline var SVG = "http://www.w3.org/2000/svg";

	// (no hints: one array, never changed)
	public static final NONE:Array<CssDeclared> = [];

	// (hints as written parsed once: a table's cells' alike)
	static function parsed(text:String):Array<CssDeclared> {
		if (text == "") return NONE;
		var d = seen.get(text);
		if (d != null) return d;
		if (seenCount++ > 512) {
			seen.clear();
			seenCount = 0;
		}
		seen.set(text, d = CssSheet.attribute(text));
		return d;
	}

	static final seen = new Map<String, Array<CssDeclared>>();
	static var seenCount = 0;
	static final NUMBER = ~/^\s*[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?\s*$/;
	static final PRESENTATION = ("fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-linecap stroke-linejoin"
		+ " stroke-miterlimit stroke-dasharray stroke-dashoffset stop-color stop-opacity color opacity visibility display"
		+ " pointer-events cursor font-family font-size font-size-adjust font-stretch font-style font-variant font-weight"
		+ " text-anchor dominant-baseline alignment-baseline baseline-shift letter-spacing word-spacing direction unicode-bidi"
		+ " clip-path filter mask overflow text-decoration text-overflow transform-origin white-space").split(" ");
	static final LEN_ATTR = "font-size baseline-shift letter-spacing word-spacing stroke-width stroke-dashoffset".split(" ");

	// (the align attribute where the spec says so in prose, HTML §15.3.3 and §15.3.8: center, a div's and a table
	// part's centre or side, their block-level descendants aligned too (text-align's legacy keywords, Blink's); an
	// image's float or vertical-align, an hr's margins. A p's, a heading's and a table's: html-hints.css's)
	static function align(el:Element, name:String, css:StringBuf) {
		if (name == "center") {
			css.add("text-align: -webkit-center;");
			return;
		}
		var a = el.getAttribute("align");
		if (a == null) return;
		a = a.trim().toLowerCase();
		switch name {
			case "div" | "thead" | "tbody" | "tfoot" | "tr" | "td" | "th":
				var v = switch a {
					case "center" | "middle": "-webkit-center";
					case "left": "-webkit-left";
					case "right": "-webkit-right";
					case "justify": "justify";
					case _: null;
				}
				if (v != null) css.add('text-align: $v;');
			case "img" | "object" | "embed" | "iframe" | "input":
				switch a {
					case "left" | "right": css.add('float: $a;');
					case "top" | "bottom": css.add('vertical-align: $a;');
					case "texttop": css.add("vertical-align: text-top;");
					case "absmiddle" | "abscenter": css.add("vertical-align: middle;");
					case _:
				}
			case "hr":
				switch a {
					case "left": css.add("margin-left: 0; margin-right: auto;");
					case "right": css.add("margin-left: auto; margin-right: 0;");
					case "center": css.add("margin-left: auto; margin-right: auto;");
					case _:
				}
			case _:
		}
	}

	public static function declarations(el:Element):Array<CssDeclared> {
		if (el.namespaceURI != HTML) return NONE;
		var name = el.localName;
		// (hints from its own attributes alone, but for the body's margins, center's alignment and a cell's table's)
		if (!el.hasAttributes() && name != "body" && name != "center" && name != "td" && name != "th") return NONE;
		var css = new StringBuf();
		inline function add(property:String, value:Null<String>)
			if (value != null) css.add('$property: $value;');
		align(el, name, css);
		switch name {
			case "body":
				add("color", color(el.getAttribute("text")));
				add("background-color", color(el.getAttribute("bgcolor")));
				add("background-image", image(el.getAttribute("background")));
				// (HTML §15.3.2: the first of each margin's attributes that parses, else container <frame>/<iframe>'s, else 8px)
				var fmw = el.ownerDocument?.frameMarginWidth;
				var fmh = el.ownerDocument?.frameMarginHeight;
				inline function margin(property:String, a:String, b:String, fallback:Null<String>)
					add(property, length(el.getAttribute(a)) ?? length(el.getAttribute(b)) ?? length(fallback) ?? "8px");
				margin("margin-top", "marginheight", "topmargin", fmh);
				margin("margin-bottom", "marginheight", "bottommargin", fmh);
				margin("margin-left", "marginwidth", "leftmargin", fmw);
				margin("margin-right", "marginwidth", "rightmargin", fmw);
			// (the body's link; no link is known as visited)
			case "a" | "area":
				if (el.hasAttribute("href")) add("color", color(el.ownerDocument?.body?.getAttribute("link")));
			case "table":
				add("background-color", color(el.getAttribute("bgcolor")));
				add("background-image", image(el.getAttribute("background")));
				add("width", nonzero(el.getAttribute("width")));
				add("height", length(el.getAttribute("height")));
				add("border-spacing", length(el.getAttribute("cellspacing")));
				add("border-color", color(el.getAttribute("bordercolor")));
				var border = el.getAttribute("border");
				if (border != null) {
					var w = pixels(border) ?? 1;
					css.add('border-width: ${w}px; border-style: ${w > 0 ? "outset" : "none"};');
				}
			case "td" | "th":
				add("background-color", color(el.getAttribute("bgcolor")));
				add("background-image", image(el.getAttribute("background")));
				add("width", nonzero(el.getAttribute("width")));
				add("height", nonzero(el.getAttribute("height")));
				if (el.hasAttribute("nowrap") && !(el.getAttribute("width") ?? "").endsWith("px")) css.add("white-space: nowrap;");
				// (the table's cellpadding, and its border's 1px inset cells)
				var table = ancestor(el, "table");
				if (table != null) {
					var pad = length(table.getAttribute("cellpadding"));
					if (pad != null) css.add('padding: $pad;');
					var border = table.getAttribute("border");
					if (border != null && (pixels(border) ?? 1) > 0) css.add("border-width: 1px; border-style: inset;");
				}
			case "tr" | "thead" | "tbody" | "tfoot":
				add("background-color", color(el.getAttribute("bgcolor")));
				add("background-image", image(el.getAttribute("background")));
				if (name == "tr") add("height", length(el.getAttribute("height")));
			case "col" | "colgroup":
				add("width", length(el.getAttribute("width")));
			// (a canvas's width and height are its natural size alone, BoxTree's)
			case "img" | "object" | "embed" | "iframe" | "video" | "marquee" | "input"
				if (name != "input" || Css.lower(el.getAttribute("type") ?? "") == "image"):
				var w = length(el.getAttribute("width")), height = length(el.getAttribute("height"));
				add("width", w);
				add("height", height);
				// The attribute ratio is a fallback when the image supplies no natural ratio.
				if (name == "img" && w != null && height != null && w.endsWith("px") && height.endsWith("px"))
					css.add('aspect-ratio: auto ${w.substr(0, w.length - 2)} / ${height.substr(0, height.length - 2)};');
				var h = length(el.getAttribute("hspace")), v = length(el.getAttribute("vspace"));
				if (h != null) css.add('margin-left: $h; margin-right: $h;');
				if (v != null) css.add('margin-top: $v; margin-bottom: $v;');
				if (name == "marquee") add("background-color", color(el.getAttribute("bgcolor")));
				if (name == "img" || name == "object") {
					var b = pixels(el.getAttribute("border") ?? "");
					if (b != null) css.add('border-width: ${b}px; border-style: solid;');
				}
			case "hr":
				add("width", length(el.getAttribute("width")));
				var c = color(el.getAttribute("color"));
				if (c != null) css.add('color: $c; background-color: $c;');
				var size = pixels(el.getAttribute("size") ?? "");
				if (size != null) css.add(size > 1 ? 'height: ${size - 2}px;' : "border-bottom-width: 0;");
			case "font":
				add("color", color(el.getAttribute("color")));
				var face = el.getAttribute("face");
				if (face != null && face.trim() != "") css.add('font-family: ${face};');
				add("font-size", fontSize(el.getAttribute("size")));
			case _:
		}
		return parsed(css.toString());
	}

	static function ancestor(el:Element, name:String):Null<Element> {
		var n = el.parentNode;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (cast n : Element).localName == name) return cast n;
			n = n.parentNode;
		}
		return null;
	}

	// (a table's and its cells' width: 0 is none)
	static function nonzero(v:Null<String>):Null<String> {
		var l = length(v);
		return l == null || Std.parseFloat(l) == 0 ? null : l;
	}

	// (the rules for parsing dimension values: digits, maybe a fraction, then % or not)
	static function length(v:Null<String>):Null<String> {
		if (v == null) return null;
		var r = ~/^[ \t\n\r\x0C]*([0-9]+(\.[0-9]+)?)\.?(%?)/;
		if (!r.match(v)) return null;
		return r.matched(3) == "%" ? r.matched(1) + "%" : r.matched(1) + "px";
	}

	static function pixels(v:String):Null<Int> {
		var r = ~/^[ \t\n\r\x0C]*([0-9]+)/;
		return r.match(v) ? Std.parseInt(r.matched(1)) : null;
	}

	// (a legacy colour: a name, else hex digits with or without #)
	static function color(v:Null<String>):Null<String> {
		if (v == null) return null;
		var s = v.trim();
		if (s == "" || Css.lower(s) == "transparent") return null;
		if (CssColors.keyword(s) != null) return s;
		var hex = s.startsWith("#") ? s.substr(1) : s;
		return ~/^[0-9A-Fa-f]{3}$|^[0-9A-Fa-f]{6}$/.match(hex) ? '#$hex' : null;
	}

	static function image(v:Null<String>):Null<String>
		return v == null || v.trim() == "" ? null : 'url(${CssText.string(v.trim())})';

	// (font's size: 1 to 7, or relative to 3)
	static function fontSize(v:Null<String>):Null<String> {
		if (v == null) return null;
		var r = ~/^[ \t\n\r\x0C]*([+-]?)([0-9]+)/;
		if (!r.match(v)) return null;
		var n = Std.parseInt(r.matched(2));
		if (r.matched(1) == "+") n = 3 + n else if (r.matched(1) == "-") n = 3 - n;
		if (n < 1) n = 1;
		if (n > 7) n = 7;
		return ["x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"][n - 1];
	}
}
