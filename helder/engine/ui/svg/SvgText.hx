package helder.engine.ui.svg;

import helder.engine.canvas.Path;
import helder.engine.css.CssProperty;
import helder.engine.css.CssStyle;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.text.TextLayout;
import helder.engine.text.TextRun;
import helder.engine.ui.Page;
import helder.engine.ui.box.BoxInline;
import helder.engine.ui.box.CssBoxStyle;
import helder.engine.ui.flow.InlineFonts;

using StringTools;

// A character of an SVG text (a UTF-16 unit) where it is drawn: its cell from its pen at x, y on its baseline,
// advance wide, turned by rotate degrees there; el the element it is in.
@:structInit class SvgChar {
	public var el:Element;
	public var ascent:Float;
	public var descent:Float;
	public var x = 0.0;
	public var y = 0.0;
	public var advance = 0.0;
	public var rotate = 0.0;
	public var scale = 1.0;
	public var rtl = false;
	// (off the end of its path: not drawn)
	public var hidden = false;
	// (its baseline below the text's: dominant-baseline's and baseline-shift's)
	public var drop = 0.0;
}

// An SVG text element laid out (SVG 2 §11.5, horizontal): its characters,
// its tspans' and links' with them, white space collapsed as CSS does,
// shaped and ordered as one line; x, y, dx, dy and rotate lists, text-anchor
// a chunk, textLength, dominant-baseline, alignment-baseline and
// baseline-shift, a textPath's along its path. Drawn as its glyphs'
// outlines (shapes): a colour font's emoji are not.
@:access(helder.engine.ui.box.BoxInline)
@:access(helder.engine.ui.svg.SvgTree)
class SvgText {
	public final chars:Array<SvgChar> = [];
	final tree:SvgTree;
	final text = new StringBuf();
	var layout:Null<TextLayout> = null;
	// (each character's cell in the line as shaped: its left edge)
	final left:Array<Float> = [];
	final x:Array<Float> = [];
	final y:Array<Float> = [];
	final dx:Array<Float> = [];
	final dy:Array<Float> = [];
	// (the textPaths', and the elements a textLength is on: their characters from, to)
	final spans:Array<SvgSpan> = [];
	final fonts:InlineFonts;
	final runs:Array<TextRun> = [];
	var space = true;
	// (simple single-text-node cache hit/miss state)
	var simpleKey:Null<String> = null;
	var simpleTx = 0.0;
	var simpleTy = 0.0;
	var simpleEl:Null<Element> = null;
	var cachedEntry:Null<CachedSvgText> = null;

	static var simpleGen = -1;
	static var simpleCount = 0;
	static final simpleCache = new Map<String, CachedSvgText>();
	static final fontKeys = new haxe.ds.ObjectMap<CssStyle, String>();
	static var fontKeyCount = 0;

	public function new(tree:SvgTree, el:Element) {
		this.tree = tree;
		var page = Page.of(el.ownerDocument);
		fonts = page == null ? InlineFonts.shared : page.view.fonts.inlines;
		if (trySimple(el)) return;
		collect(el, 0);
		// (a space at the end collapsed)
		if (space && chars.length > 0 && !preserved(chars[chars.length - 1].el)) chars.pop();
		if (chars.length == 0) return;
		shape(el);
		stretch();
		place(el);
	}

	static function singleLength(s:Null<String>):Null<String> {
		if (s == null) return null;
		var t = s.trim();
		if (t.length == 0) return null;
		for (i in 0...t.length) {
			var c = t.fastCodeAt(i);
			if (c == " ".code || c == ",".code || c == "\t".code || c == "\n".code || c == "\r".code) return "";
		}
		return t;
	}

	static function fontKeyOf(css:CssStyle):String {
		var k = fontKeys.get(css);
		if (k != null) return k;
		if (fontKeyCount >= 256) {
			fontKeys.clear();
			fontKeyCount = 0;
		}
		k = [for (p in FONT) css.written(p)].join("|");
		fontKeys.set(css, k);
		fontKeyCount++;
		return k;
	}

	function trySimple(el:Element):Bool {
		if (el.localName != "text") return false;
		var child = el.firstChild;
		if (child == null || child.nextSibling != null || (child.nodeType != Node.TEXT_NODE && child.nodeType != Node.CDATA_SECTION_NODE)) return false;
		if (el.hasAttribute("textLength") || el.hasAttribute("rotate")) return false;
		var xs = singleLength(el.getAttribute("x"));
		if (xs == "") return false;
		var ys = singleLength(el.getAttribute("y"));
		if (ys == "") return false;
		var dxs = singleLength(el.getAttribute("dx"));
		if (dxs == "") return false;
		var dys = singleLength(el.getAttribute("dy"));
		if (dys == "") return false;
		var css = tree.styles.computed(el);
		if (css.keyword(Display) == "none") return true;
		if (css.keyword(Direction) == "rtl" || preserved(el) || css.keyword(WhiteSpaceCollapse) != "collapse") return false;
		if (spacing(css, LetterSpacing) != 0 || spacing(css, WordSpacing) != 0) return false;
		var raw = child.nodeValue;
		var buf = new StringBuf(), sp = true;
		for (i in 0...raw.length) {
			var c = raw.fastCodeAt(i), w = c == " ".code || c == "\n".code || c == "\t".code || c == "\r".code;
			if (w && sp) continue;
			sp = w;
			buf.addChar(w ? " ".code : c);
		}
		var collapsed = buf.toString();
		if (sp && collapsed.length > 0) collapsed = collapsed.substr(0, collapsed.length - 1);
		if (collapsed.length == 0) return true;
		var tx = (xs == null ? 0.0 : unit(xs, 0)) + (dxs == null ? 0.0 : unit(dxs, 0));
		var ty = (ys == null ? 0.0 : unit(ys, 1)) + (dys == null ? 0.0 : unit(dys, 1));
		var gen = helder.engine.text.FontFile.generation;
		if (simpleGen != gen) {
			simpleCache.clear();
			simpleCount = 0;
			simpleGen = gen;
		}
		// (only share across default font-set when page has no custom @font-face)
		if (fonts != InlineFonts.shared && @:privateAccess (fonts.faces != null && fonts.faces.size > 0)) return false;
		var anchor = css.keyword(TextAnchor) ?? "start";
		var domBase = css.keyword(DominantBaseline) ?? "auto";
		var key = fontKeyOf(css) + "\x01" + anchor + "\x01" + domBase + "\x01" + collapsed;
		var hit = simpleCache.get(key);
		simpleKey = key;
		simpleTx = tx;
		simpleTy = ty;
		simpleEl = el;
		if (hit != null) {
			cachedEntry = hit;
			for (c in hit.chars) chars.push({
				el: el,
				ascent: c.ascent,
				descent: c.descent,
				x: c.x + tx,
				y: c.y + ty,
				advance: c.advance,
				rotate: c.rotate,
				scale: c.scale,
				rtl: c.rtl,
				hidden: c.hidden,
				drop: c.drop
			});
			return true;
		}
		return false;
	}

	static function shiftPath(src:Array<Float>, dx:Float, dy:Float):Array<Float> {
		var n = src.length;
		var dst = new Array<Float>();
		dst.resize(n);
		var i = 0;
		while (i < n) {
			var cmd = src[i];
			dst[i] = cmd;
			switch Std.int(cmd) {
				case 0 | 1:
					dst[i + 1] = src[i + 1] + dx;
					dst[i + 2] = src[i + 2] + dy;
					i += 3;
				case 2:
					dst[i + 1] = src[i + 1] + dx;
					dst[i + 2] = src[i + 2] + dy;
					dst[i + 3] = src[i + 3] + dx;
					dst[i + 4] = src[i + 4] + dy;
					dst[i + 5] = src[i + 5] + dx;
					dst[i + 6] = src[i + 6] + dy;
					i += 7;
				case _:
					i++;
			}
		}
		return dst;
	}

	// (dependent on the fonts there are: another number, another layout)
	public static function version():Int
		return helder.engine.text.FontFile.generation;

	// (a style's font as InlineFonts asks for it: one for each font, as it keeps every one it has seen)
	static final asked = new Map<String, BoxInline>();
	static final FONT:Array<CssProperty> = [FontFamily, FontSize, FontWeight, FontStyle, FontWidth, FontKerning, FontFeatureSettings, FontVariationSettings];

	static function font(css:CssStyle):BoxInline {
		var key = fontKeyOf(css), f = asked.get(key);
		if (f == null) asked.set(key, f = new BoxInline(null, 0, new CssBoxStyle(css)));
		return f;
	}

	// a style's font's x-height, in pixels
	public static function ex(css:CssStyle):Float
		return InlineFonts.shared.xHeight(InlineFonts.shared.idOf(font(css)));

	static function preserved(el:Element):Bool {
		var at:Null<Element> = el;
		while (at != null) {
			var v = at.getAttribute("xml:space") ?? at.getAttributeNS("http://www.w3.org/XML/1998/namespace", "space");
			if (v != null) return v == "preserve";
			at = at.parentElement;
		}
		return false;
	}

	function collect(el:Element, depth:Int) {
		var css = tree.styles.computed(el), from = chars.length;
		if (css.keyword(Display) == "none" || depth > 32) return;
		var collapse = css.keyword(WhiteSpaceCollapse), keep = preserved(el) || collapse != "collapse";
		var f = tree.fonts.get(css);
		if (f == null) tree.fonts.set(css, f = font(css));
		var id = fonts.idOf(f), exact = css.fontSize() < 8, up = fonts.ascent(id, exact), down = fonts.descent(id, exact);
		var drop = baseline(el, css, up, down, fonts.xHeight(id));
		var n = el.firstChild;
		while (n != null) {
			if (n.nodeType == Node.TEXT_NODE || n.nodeType == Node.CDATA_SECTION_NODE) {
				var s = n.nodeValue, start = chars.length;
				for (i in 0...s.length) {
					var c = s.fastCodeAt(i), white = c == " ".code || c == "\n".code || c == "\t".code || c == "\r".code;
					if (white && space && !keep) continue;
					space = white;
					text.addChar(white ? " ".code : c);
					chars.push({el: el, ascent: up, descent: down, drop: drop, rotate: Math.NaN});
					for (list in [left, x, y, dx, dy]) list.push(Math.NaN);
				}
				if (chars.length > start) runs.push(new TextRun(start, chars.length, fonts.set(id), 1, spacing(css, LetterSpacing), spacing(css, WordSpacing)));
			} else if (n.nodeType == Node.ELEMENT_NODE) {
				var c:Element = cast n;
				if (c.namespaceURI == el.namespaceURI && (c.localName == "tspan" || c.localName == "a" || c.localName == "textPath")) collect(c, depth + 1);
			}
			n = n.nextSibling;
		}
		if (chars.length == from) return;
		if (el.localName == "textPath" || el.hasAttribute("textLength")) spans.push({el: el, from: from, to: chars.length});
		if (el.localName == "textPath" || el.localName == "a") return;
		// (an inner element's over it: set already)
		for (k => list in [x, y, dx, dy]) {
			var v = lengths(el.getAttribute(["x", "y", "dx", "dy"][k]), k & 1);
			for (i in 0...v.length) if (from + i < chars.length && Math.isNaN(list[from + i])) list[from + i] = v[i];
		}
		var turns = SvgTree.numbers(el.getAttribute("rotate") ?? "");
		if (turns.length > 0) for (i in from...chars.length) if (Math.isNaN(chars[i].rotate)) chars[i].rotate = turns[Std.int(Math.min(i - from, turns.length - 1))];
	}

	static function spacing(css:CssStyle, p:CssProperty):Float {
		var v = css.length(p).resolve(0);
		return Math.isNaN(v) ? 0 : v;
	}

	function lengths(s:Null<String>, axis:Int):Array<Float> {
		final out:Array<Float> = [];
		if (s == null) return out;
		final n = s.length;
		var i = 0;
		inline function apart(k:Int):Bool {
			final c = s.fastCodeAt(k);
			return c == ",".code || StringTools.isSpace(s, k);
		}
		while (i < n) {
			while (i < n && apart(i))
				i++;
			if (i >= n) break;
			final start = i;
			while (i < n && !apart(i))
				i++;
			out.push(unit(s.substring(start, i), axis));
		}
		return out;
	}

	function unit(s:String, axis:Int):Float {
		var px = SvgTree.length(s);
		return Math.isNaN(px) ? tree.len(s, axis) * (s.endsWith("em") ? 16 : 1) : px;
	}

	// (how far below the text's baseline el's is)
	function baseline(el:Element, css:CssStyle, up:Float, down:Float, ex:Float):Float {
		var own = el.localName == "text" ? "baseline" : css.keyword(AlignmentBaseline), name = own == null || own == "baseline" || own == "auto" ? css.keyword(DominantBaseline) : own;
		var d = switch name {
			case "middle": ex / 2;
			case "central": (up - down) / 2;
			case "hanging": up * 0.8;
			case "mathematical": up / 2;
			case "text-before-edge" | "before-edge" | "text-top" | "top": up;
			case "text-after-edge" | "after-edge" | "ideographic" | "text-bottom" | "bottom": -down;
			case _: 0.0;
		}
		if (el.localName == "text") return d;
		var size = css.fontSize();
		return d + switch css.terms(BaselineShift) {
			case [Keyword("sub")]: size * 0.2;
			case [Keyword("super")]: -size * 0.4;
			case _: -(Math.isNaN(css.length(BaselineShift).resolve(size)) ? 0 : css.length(BaselineShift).resolve(size));
		}
	}

	function shape(el:Element) {
		var rtl = tree.styles.computed(el).keyword(Direction) == "rtl", s = text.toString().substr(0, chars.length);
		var last = runs[runs.length - 1];
		if (last.end > chars.length) runs[runs.length - 1] = new TextRun(last.start, chars.length, last.fonts, 1, last.letterSpacing, last.wordSpacing);
		layout = new TextLayout(s, runs[0].fonts, 1, Math.POSITIVE_INFINITY, runs.filter(r -> r.end > r.start), 0, 0, 0, rtl ? 1 : 0, Math.NaN, 0);
		for (i in 0...layout.lines[0].glyphEnd) {
			var c = layout.glyphCluster(i), n = Std.int(Math.max(1, layout.glyphLength(i))), a = layout.glyphAdvance(i), back = layout.glyphLevel(i) & 1 == 1;
			if (c >= chars.length) continue;
			// (a mark's, after its base's)
			if (!Math.isNaN(left[c])) {
				chars[c].advance += a;
				left[c] = Math.min(left[c], layout.glyphX(i));
				continue;
			}
			var pair = n == 2 && s.fastCodeAt(c) & 0xFC00 == 0xD800, share = pair ? a : a / n;
			for (k in 0...n) if (c + k < chars.length) {
				left[c + k] = layout.glyphX(i) + (pair ? 0 : (back ? n - 1 - k : k) * share);
				chars[c + k].advance = pair && k > 0 ? 0 : share;
				chars[c + k].rtl = back;
			}
		}
		for (i in 0...chars.length) if (Math.isNaN(left[i])) left[i] = i == 0 ? 0 : left[i - 1] + chars[i - 1].advance;
	}

	// textLength: its characters spread, or stretched, over it
	function stretch() for (s in spans) if (s.el.hasAttribute("textLength")) {
		var to = unit(s.el.getAttribute("textLength"), 0), now = 0.0, n = s.to - s.from;
		for (i in s.from...s.to) now += chars[i].advance;
		if (Math.isNaN(to) || to < 0 || now == 0) continue;
		var start = left[s.from], by = to - now;
		if (s.el.getAttribute("lengthAdjust") == "spacingAndGlyphs") {
			for (i in s.from...s.to) {
				left[i] = start + (left[i] - start) * to / now;
				chars[i].advance *= to / now;
				chars[i].scale *= to / now;
			}
		} else if (n > 1) for (i in s.from...s.to) left[i] += by * (i - s.from) / (n - 1);
		for (i in s.to...chars.length) left[i] += by;
	}

	function place(el:Element) {
		var rtl = tree.styles.computed(el).keyword(Direction) == "rtl", px = 0.0, py = 0.0, i = 0;
		for (c in chars) if (Math.isNaN(c.rotate)) c.rotate = 0;
		while (i < chars.length) {
			var path = Lambda.find(spans, s -> s.el.localName == "textPath" && s.from <= i && i < s.to), end = i + 1;
			while (end < chars.length && Math.isNaN(x[end]) && Math.isNaN(y[end]) && (path == null ? !Lambda.exists(spans, s -> s.el.localName == "textPath" && s.from == end) : end < path.to)) end++;
			inline function given(list:Array<Float>, k:Int, otherwise:Float):Float
				return Math.isNaN(list[k]) ? otherwise : list[k];
			var lines:Null<SvgLines> = null, all = 0.0;
			if (path != null) {
				lines = along(path.el);
				all = lines.length();
				var o = path.el.getAttribute("startOffset") ?? "0";
				px = o.trim().endsWith("%") ? Std.parseFloat(o) / 100 * all : unit(o, 0);
				py = 0;
			}
			px = given(x, i, px) + given(dx, i, 0);
			py = given(y, i, py);
			// (the chunk's characters by their dx, then all of it where text-anchor says)
			var ox = 0.0, from = Math.POSITIVE_INFINITY, to = Math.NEGATIVE_INFINITY;
			for (k in i...end) {
				if (k > i) ox += given(dx, k, 0);
				py += given(dy, k, 0);
				chars[k].x = left[k] + ox;
				chars[k].y = py;
				from = Math.min(from, chars[k].x);
				to = Math.max(to, chars[k].x + chars[k].advance);
			}
			var by = px - switch tree.styles.computed(chars[i].el).keyword(TextAnchor) {
				case "middle": (from + to) / 2;
				case "end": rtl ? from : to;
				case _: rtl ? to : from;
			}
			for (k in i...end) chars[k].x += by;
			px = rtl ? from + by : to + by;
			if (lines != null) {
				for (k in i...end) {
					var c = chars[k], mid = c.x + c.advance / 2, p = lines.at(mid), cos = Math.cos(p[2]), sin = Math.sin(p[2]), off = c.y;
					c.hidden = mid < 0 || mid > all || all == 0;
					c.x = p[0] - c.advance / 2 * cos - off * sin;
					c.y = p[1] - c.advance / 2 * sin + off * cos;
					c.rotate += p[2] * 180 / Math.PI;
				}
				var p = lines.at(Math.min(px, all));
				px = p[0];
				py = p[1];
			}
			i = end;
		}
	}

	// (a textPath's path: its path attribute's, or the shape it names)
	function along(el:Element):SvgLines {
		var d = el.getAttribute("path");
		if (d != null && d.trim() != "") return SvgLines.of(helder.engine.canvas.SvgPath.commands(d), 0.05);
		var id = SvgTree.href(el), to = id == null || !id.startsWith("#") ? null : tree.ref(id) ?? el.ownerDocument.getElementById(id.substr(1));
		if (to == null) return new SvgLines();
		return SvgLines.of(tree.shape(to.localName, to), 0.05, to.hasAttribute("transform") ? SvgTree.transform(to.getAttribute("transform")) : null);
	}

	// its glyphs' outlines, an element's characters in one path
	public function shapes():Array<{el:Element, path:Array<Float>}> {
		if (cachedEntry != null) {
			var p = cachedEntry.path;
			if (p.length == 0) return [];
			return [{el: simpleEl, path: (simpleTx == 0 && simpleTy == 0) ? p : shiftPath(p, simpleTx, simpleTy)}];
		}
		var out:Array<{el:Element, path:Array<Float>}> = [], last:Null<Element> = null, glyphs = new helder.engine.canvas.Glyphs(), s = text.toString();
		if (layout == null) return out;
		function flush() {
			if (last == null || glyphs.path.isEmpty()) return;
			var p:Array<Float> = [];
			helder.engine.canvas.SvgPath.commandsOf(glyphs.path, p, false);
			out.push({el: last, path: p});
			glyphs.path.clear();
		}
		for (i in 0...layout.lines[0].glyphEnd) {
			var k = layout.glyphCluster(i), c = chars[k];
			if (c == null || c.hidden || layout.glyphHidden(i) || s.fastCodeAt(k) == " ".code) continue;
			if (c.el != last) {
				flush();
				last = c.el;
			}
			var set = layout.glyphFontSet(i), face = layout.glyphFont(i), size = set.scale(face), turn = c.rotate * Math.PI / 180, cos = Math.cos(turn), sin = Math.sin(turn);
			// (a glyph of several in its cell: from the cell's pen)
			var gx = (layout.glyphOffsetX(i) + layout.glyphX(i) - first(k)) * c.scale, gy = layout.glyphOffsetY(i) + c.drop, sx = size * c.scale, skew = set.oblique ? 0.25 * sx : 0;
			face.outline(layout.glyphId(i), glyphs, [sx * cos, sx * sin, skew * cos + size * sin, skew * sin - size * cos, c.x + gx * cos - gy * sin, c.y + gx * sin + gy * cos]);
		}
		flush();
		if (simpleKey != null && out.length <= 1) {
			if (simpleCount >= 512) {
				simpleCache.clear();
				simpleCount = 0;
			}
			var normChars:Array<SvgChar> = [for (c in chars) {
				el: simpleEl,
				ascent: c.ascent,
				descent: c.descent,
				x: c.x - simpleTx,
				y: c.y - simpleTy,
				advance: c.advance,
				rotate: c.rotate,
				scale: c.scale,
				rtl: c.rtl,
				hidden: c.hidden,
				drop: c.drop
			}];
			var rawPath = out.length == 1 ? out[0].path : [];
			var normPath = rawPath.length == 0 || (simpleTx == 0 && simpleTy == 0) ? rawPath : shiftPath(rawPath, -simpleTx, -simpleTy);
			simpleCache.set(simpleKey, {chars: normChars, path: normPath});
			simpleCount++;
		}
		return out;
	}

	// (a cluster's leftmost glyph in the line as shaped)
	function first(k:Int):Float {
		firsts ??= [];
		if (firsts.length == 0) for (i in 0...layout.lines[0].glyphEnd) {
			var c = layout.glyphCluster(i);
			firsts[c] = firsts[c] == null ? layout.glyphX(i) : Math.min(firsts[c], layout.glyphX(i));
		}
		return firsts[k];
	}

	var firsts:Null<Array<Null<Float>>> = null;
}

@:structInit private class SvgSpan {
	public var el:Element;
	public var from:Int;
	public var to:Int;
}

@:structInit private class CachedSvgText {
	public var chars:Array<SvgChar>;
	public var path:Array<Float>;
}
