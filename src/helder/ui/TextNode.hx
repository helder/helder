package helder.ui;

import helder.gfx.Color;

// A run of text: measured and wrapped by the Ui's TextEngine to the width
// its parent gives it (the content box), with the node's inherited font,
// colour and alignment. Its children, when it has some, are spans: TextNodes
// whose texts (or their own spans) make the paragraph instead of its own
// text, each in its style (inheriting this one's): bold, a colour, a size.
// They are not laid out as boxes; a pointer over one's text hits it.
class TextNode extends Node {
	public var text(default, set):String;

	// the last layout: its font and width, and the paragraph
	var paragraph:Null<Paragraph>;
	var laidFont:Null<Font>;
	var laidWidth = Math.NaN;
	var laidCut = Math.NaN;
	var laidText:Null<String>;
	// the max-content paragraph (no width), kept apart: the layout asks for
	// it (min-content and max-content sizes) between widths
	var maxParagraph:Null<Paragraph>;
	var maxFont:Null<Font>;
	var maxText:Null<String>;

	public function new(text:String = "", ?tag:String) {
		super(tag == null ? "text" : tag);
		this.text = text;
	}

	// (resolved as a text: a block of inline runs)
	override function kind():Int
		return Resolve.TEXT;

	function set_text(v:String):String {
		if (v == null) v = "";
		if (v == text) return v;
		text = v;
		markDirty();
		return v;
	}

	// (drawn from its style, its text or image and the selection, which tell
	// it changed; a subclass's own drawing not)
	@:allow(helder.ui) override function paintsLive():Bool
		return Type.getClass(this) != TextNode;

	@:noCompletion override public function hasContent():Bool
		return true;

	@:noCompletion override public function measureContent(engine:TextEngine, knownWidth:Float, knownHeight:Float, availWidth:Float, availHeight:Float):Size {
		var p = layoutText(engine, Math.isNaN(knownWidth) ? availWidth : knownWidth);
		return new Size(p.width, p.height);
	}

	// (from the max-content paragraph, which the layout asks for too)
	// (not wrapped: as wide as its longest line)
	@:noCompletion override public function minContentWidth(engine:TextEngine):Float {
		var p = layoutText(engine, Math.NaN);
		return wraps() ? p.minWidth : p.width;
	}

	// the text laid out and drawn (EditableText: with its composition; with spans: theirs)
	function shownText():String
		return children.length > 0 ? spanned().text : transformed(text);

	// the whole text, as shown: its own, or its spans'
	public function allText():String
		return children.length > 0 ? spanned().text : transformed(text);

	// its text as its textTransform shows it (letter for letter: the indices kept)
	function transformed(s:String):String
		return switch textTransform() {
			case Uppercase: s.toUpperCase();
			case Lowercase: s.toLowerCase();
			case Capitalize:
				var b = new StringBuf(), start = true;
				for (i in 0...s.length) {
					var c = s.charAt(i);
					b.add(start ? c.toUpperCase() : c);
					start = c == " " || c == "\n" || c == "\t";
				}
				b.toString();
			case _: s;
		}

	// (spans: the text, each span's place, font and colour, and a key of them all)
	function spanned():{text:String, spans:Array<TextSpan>, colors:Array<Color>, key:String} {
		var b = new StringBuf(), spans:Array<TextSpan> = [], colors:Array<Color> = [], key = new StringBuf(), pos = 0;
		function walk(n:Node) {
			for (c in n.children) {
				if (!Std.isOfType(c, TextNode) || c.used.none) continue;
				var t:TextNode = cast c;
				if (t.children.length > 0) {
					walk(t);
					continue;
				}
				var s = t.transformed(t.text), f = t.font();
				if (s.length == 0) continue;
				b.add(s);
				spans.push(new TextSpan(pos, pos + s.length, f));
				colors.push(t.textColor());
				key.add(pos + ":" + f.family + "/" + f.size + "/" + f.weight + "/" + f.italic + "/" + f.lineHeight + "/" + f.letterSpacing + "/" + f.wordSpacing + "/" + f.features + ";");
				pos += s.length;
			}
		}
		walk(this);
		return {text: b.toString(), spans: spans, colors: colors, key: key.toString()};
	}

	// the span whose text is at index i (null: none, or no spans)
	public function spanAt(i:Int):Null<TextNode> {
		var pos = 0, found:Null<TextNode> = null;
		function walk(n:Node) {
			for (c in n.children) {
				if (found != null || !Std.isOfType(c, TextNode) || c.used.none) continue;
				var t:TextNode = cast c;
				if (t.children.length > 0) {
					walk(t);
					continue;
				}
				if (i >= pos && i < pos + t.text.length) found = t;
				pos += t.text.length;
			}
		}
		walk(this);
		return found;
	}

	// (laid out as content: its spans are not boxes)
	@:noCompletion override public function contentOwnsChildren():Bool
		return true;

	override function set_selectable(v:Bool):Bool {
		var c = props().cursor;
		if (v && (c == null || c == Auto)) style = style.with({cursor: Text});
		return super.set_selectable(v);
	}

	// the character index nearest to a point in the window (its lines' alignment taken off)
	public function textIndexAt(px:Float, py:Float):Int
		return selectableIndex(px, py);

	// (its text, a span's none: its paragraph's)
	@:noCompletion override public function selectableText():Null<String>
		return Std.isOfType(parent, TextNode) ? null : allText();

	// (under: the character whose run covers the point, before the nearest
	// index or after it: a word's double click, a span's hit, either direction)
	@:noCompletion override public function selectableIndex(px:Float, py:Float, under = false):Int {
		var p = paragraph;
		if (p == null) return 0;
		var s = used, x = localX(px, py) - s.borderPx(3) - s.paddingPx(3), y = localY(px, py) - s.borderPx(0) - s.paddingPx(0);
		y -= topOffset(p, contentBoxHeight());
		x -= alignOffset(p, y, contentBoxWidth());
		var i = p.hit(x, y);
		if (!under) return i;
		var n = shownText().length, cy = Math.max(0, Math.min(p.height - 0.01, y));
		for (k in [i, i - 1]) {
			if (k < 0 || k >= n) continue;
			var c = p.caret(k);
			if (cy < c.y || cy >= c.y + c.height) continue;
			for (r in p.selection(k, k + 1))
				if (x >= r.x && x < r.x + r.width) return k;
		}
		return i >= n ? n - 1 : i;
	}

	@:noCompletion override public function selectableCaret(i:Int):Null<{x:Float, y:Float, height:Float}> {
		var p = paragraph;
		if (p == null) return null;
		var b = windowBounds(), s = used, c = p.caret(i);
		var x = b.x + s.borderPx(3) + s.paddingPx(3), y = b.y + s.borderPx(0) + s.paddingPx(0) + topOffset(p, contentBoxHeight());
		return {x: x + alignOffset(p, c.y, contentBoxWidth()) + c.x, y: y + c.y, height: c.height};
	}

	inline function contentBoxWidth():Float
		return Math.max(0, width - used.edgesAcross(true));

	inline function contentBoxHeight():Float
		return Math.max(0, height - used.edgesAcross(false));

	// where its text starts down a box height high: as CSS's anonymous flex
	// or grid item of a container's text, where align-items (a row's, a
	// grid's) or justify-content (a column's) places it; else at the top
	// (its display as its style says: resolved as a text, it is a block)
	function topOffset(p:Paragraph, height:Float):Float {
		var free = height - p.height;
		if (free <= 0) return 0;
		var d = props().display ?? Flex;
		if (d != Flex && d != Grid) return 0;
		var s = used, row = s.flexDirection == "row" || s.flexDirection == "row-reverse";
		var a = row || d == Grid ? s.alignItems : s.justifyContent;
		return a == "center" ? free / 2 : a == "flex-end" ? free : 0;
	}

	// where the line at y starts in a box width wide, as the text is drawn aligned
	function alignOffset(p:Paragraph, y:Float, width:Float):Float {
		var a = textAlign();
		return a == Center ? (width - p.lineWidth(y)) / 2 : a == Right ? width - p.lineWidth(y) : 0.0;
	}

	// a point over a span's text: that span (its handlers, its cursor)
	override public function hitTest(px:Float, py:Float):Null<Node> {
		var own = super.hitTest(px, py);
		if (own != this || children.length == 0 || paragraph == null) return own;
		var span = spanAt(selectableIndex(px, py, true));
		return span != null ? span : this;
	}

	// (a font replaced: laid out afresh, Ui.update)
	@:allow(helder.ui.Ui) function forgetLayout() {
		laidFont = null;
		maxFont = null;
	}

	// the paragraph for a width (NaN: unbounded), from the last one when the same
	@:noCompletion public function layoutText(engine:TextEngine, maxWidth:Float):Paragraph {
		var f = font(), text = shownText();
		var rich = children.length > 0 ? spanned() : null;
		var shown = rich != null ? rich.text : text, spans = rich != null ? rich.spans : null, clamp = used.text.clamp;
		// (spans: their fonts in the key; and the lines' limit)
		var justify = textAlign() == Justify;
		// (a direction set: its paragraphs in it)
		var d = dir(), base = d == null ? -1 : d == Rtl ? 1 : 0;
		text = paragraphKey(text, rich, justify, d);
		// (to 1/64 pixel up: a width measured from this text fits it again; not wrapped: none)
		var box = Math.isNaN(maxWidth) ? Math.NaN : Math.fceil(maxWidth * 64 - 1e-6) / 64;
		var w = wraps() ? box : Math.NaN;
		// (text-overflow: ellipsis: each line wider than the box cut there; middle resolves as ellipsis, its own style says which)
		var cutsMiddle = used.text.textOverflowEnd == Ellipsis && props().textOverflow == Middle;
		var cut = used.text.textOverflowEnd == Ellipsis && !cutsMiddle ? box : Math.NaN;
		var mp = maxParagraph != null && maxText == text && f.equals(maxFont) ? maxParagraph : null;
		// (the unbounded paragraph first: the layout asks for it anyway, and a
		// width it fits in lays it out the same)
		if (mp == null) {
			mp = engine.layout(shown, f, Math.NaN, spans, clamp, false, base, -1, maxParagraph != paragraph ? maxParagraph : null);
			maxParagraph = mp;
			maxFont = f;
			maxText = text;
		}
		if ((Math.isNaN(w) || (mp.width <= w && mp.lineCount == 1)) && (Math.isNaN(cut) || mp.width <= cut)) {
			paragraph = mp;
			laidFont = f;
			laidWidth = laidCut = Math.NaN;
			laidText = text;
			return mp;
		}
		inline function same(a:Float, b:Float):Bool
			return a == b || (Math.isNaN(a) && Math.isNaN(b));
		if (paragraph != null && laidText == text && f.equals(laidFont) && same(w, laidWidth) && same(cut, laidCut)) return paragraph;
		// (text-overflow: middle: the longest start that fits with the end kept)
		if (cutsMiddle && rich == null && !Math.isNaN(box)) {
			var m = middle(engine, shown, f, box, clamp > 0 ? clamp : 1, justify, base);
			if (m != null) {
				paragraph = m;
				laidFont = f;
				laidWidth = w;
				laidCut = cut;
				laidText = text;
				return m;
			}
		}
		// (the last paragraph laid out again in place: the engine's buffers reused)
		paragraph = engine.layout(shown, f, w, spans, clamp, justify, base, Math.isNaN(cut) ? -1 : cut, paragraph != mp ? paragraph : null);
		// (balanced: two to six lines at the narrowest width, to 1/64 pixel, that keeps their number, as Chromium's)
		var n = paragraph.lineCount;
		if (n > 1 && n <= 6 && clamp <= 0 && !Math.isNaN(w) && textWrap() == Balance) {
			var lo = Math.ffloor(Math.max(paragraph.minWidth, mp.width / n) * 64), hi = Math.fceil(w * 64);
			while (hi - lo > 1) {
				var mid = Math.ffloor((lo + hi) / 2), p = engine.layout(shown, f, mid / 64, spans, clamp, justify, base, Math.isNaN(cut) ? -1 : cut);
				if (p.lineCount <= n) {
					hi = mid;
					paragraph = p;
				} else lo = mid;
			}
		}
		laidFont = f;
		laidWidth = w;
		laidCut = cut;
		laidText = text;
		return paragraph;
	}

	// (text cut in its middle to fit lines lines of width: whole when it fits;
	// else its start, "…" and its end: a name's extension and the four
	// characters before it (else its last six), the start as long as fits;
	// null: not even the end fits)
	static function middle(engine:TextEngine, text:String, f:Font, width:Float, lines:Int, justify:Bool, base:Int):Null<Paragraph> {
		inline function fits(p:Paragraph):Bool
			return p.lineCount <= lines && p.width <= width + 1 / 64;
		var whole = engine.layout(text, f, width, null, 0, justify, base);
		if (fits(whole)) return whole;
		var n = text.length, dot = text.lastIndexOf(".");
		var keep = dot > 0 && n - dot <= 8 ? n - dot + 4 : 6;
		if (keep > n >> 1) keep = n >> 1;
		// (a surrogate pair kept whole)
		inline function whole16(i:Int):Int
			return i > 0 && i < n && StringTools.fastCodeAt(text, i) >= 0xDC00 && StringTools.fastCodeAt(text, i) <= 0xDFFF ? i - 1 : i;
		var from = whole16(n - keep), tail = "\u2026" + text.substr(from);
		var best = engine.layout(tail, f, width, null, 0, justify, base);
		if (!fits(best)) return null;
		var lo = 0, hi = from;
		while (lo < hi) {
			var mid = whole16((lo + hi + 1) >> 1);
			if (mid <= lo) mid = lo + 1;
			var p = engine.layout(text.substr(0, mid) + tail, f, width, null, 0, justify, base);
			if (fits(p)) {
				lo = mid;
				best = p;
			} else hi = mid - 1;
		}
		return best;
	}

	// the paragraph as drawn (after Ui.update), or null
	public function laidOut():Null<Paragraph>
		return paragraph;

	// (its first line's, in its content box)
	override public function firstBaseline():Float
		return paragraph == null ? Math.NaN : used.borderPx(0) + used.paddingPx(0) + paragraph.baseline;

	@:noCompletion override public function contentInk():Size
		return paragraph == null ? Size.NONE : new Size(paragraph.width, paragraph.height);

	// (what the laid out paragraph depends on besides its font and width:
	// the text, its spans' fonts, the lines' limit, justification, direction)
	function paragraphKey(text:String, rich:Null<{text:String, spans:Array<TextSpan>, colors:Array<Color>, key:String}>, justify:Bool, d:Null<Dir>):String {
		if (rich != null) text = rich.text + "\u0000" + rich.key;
		if (used.text.clamp > 0) text += "\u0001" + used.text.clamp;
		if (justify) text += "\u0002";
		if (d != null) text += "\u0003" + (d == Rtl ? 1 : 0);
		return text;
	}

	@:noCompletion override public function paintContent(canvas:Canvas, x:Float, y:Float, width:Float, height:Float) {
		var text = shownText();
		// (a node leaving, drawn out of its tree: the Ui drawing it, helder.ui.motion)
		var ui = this.ui ?? Ui.painting;
		if (ui == null || text.length == 0) return;
		var rich = children.length > 0 ? spanned() : null, align = textAlign(), length = text.length;
		text = paragraphKey(text, rich, align == Justify, dir());
		// (the layout's paragraph: its width was the unrounded one, which
		// snapping the box's edges may have made up to a device pixel narrower)
		// (unbounded: wider only when not wrapped and not cut; cut: at this width)
		var pixel = Math.max(1, 1 / ui.scale), near = pixel + 0.5;
		var fits = Math.isNaN(laidWidth) ? paragraph != null && (paragraph.width <= width + near || !wraps() && used.text.textOverflowEnd != Ellipsis) : Math.abs(laidWidth - width) < near;
		if (!Math.isNaN(laidCut)) fits = Math.abs(laidCut - width) < near;
		var p = paragraph != null && laidText == text && font().equals(laidFont) && fits ? paragraph : layoutText(ui.text, width + pixel - 0.5);
		y += topOffset(p, height);
		// decorations: its ancestors' and its own over all of it, its spans' over theirs;
		// underlines and overlines under the glyphs, line-throughs over them
		var decos = decorations(rich != null ? rich.text.length : length);
		function draw(through:Bool)
			for (d in decos)
				if ((d.kind == LineThrough) == through)
					for (r in p.decoration(d.start, d.end, d.kind, ui.scale, d.thickness, d.offset)) {
						var lx = align == Center ? (width - r.lineWidth) / 2 : align == Right ? width - r.lineWidth : 0.0;
						canvas.rect(x + lx + r.x, y + r.y, r.width, r.height, 0, d.color, 0, 0);
					}
		// (the selection under it all: each line's run, as high as its line)
		var sel = ui.textSelection, range = sel == null ? null : sel.rangeIn(this, length);
		if (range != null) {
			var rs = p.selection(range.start, range.end);
			for (k in 0...rs.length) {
				var r = rs[k], bottom = p.height;
				for (q in rs)
					if (q.y > r.y && q.y < bottom) bottom = q.y;
				canvas.rect(x + alignOffset(p, r.y, width) + r.x, y + r.y, r.width, bottom - r.y, 0, ui.selectionColor, 0, 0);
			}
		}
		// (its text shadows under it all, the last first: the glyphs' and
		// the decorations'; without a colour, the text's, or each span's)
		var shadows = textShadow(), th = scope();
		var k = shadows == null ? 0 : shadows.length;
		while (--k >= 0) {
			var sh = shadows[k], current = (sh.color : Style.TintValue).match(Current);
			var sx = Style.Pixels.resolve(sh.x, th), sy = Style.Pixels.resolve(sh.y, th), blur = sh.blur == null ? 0.0 : Style.Pixels.resolve(sh.blur, th);
			for (d in decos)
				for (r in p.decoration(d.start, d.end, d.kind, ui.scale, d.thickness, d.offset)) {
					var lx = align == Center ? (width - r.lineWidth) / 2 : align == Right ? width - r.lineWidth : 0.0;
					var c:Color = current ? d.color : @:privateAccess Resolve.tint(sh.color, th, d.color), rx = x + lx + r.x + sx, ry = y + r.y + sy;
					if (blur > 0) canvas.shadow(rx, ry, r.width, r.height, 0, c, blur) else canvas.rect(rx, ry, r.width, r.height, 0, c, 0, 0);
				}
			var tc = textColor(), c:Color = current ? tc : @:privateAccess Resolve.tint(sh.color, th, tc);
			canvas.textShadow(p, x + sx, y + sy, width, align, c, blur, current && rich != null ? rich.colors : null);
		}
		draw(false);
		canvas.text(p, x, y, width, align, textColor(), rich != null ? rich.colors : null);
		draw(true);
	}

	// the decorations to draw: each range of the text, its line, its colour,
	// its thickness and an underline's offset (pixels; NaN: auto)
	function decorations(length:Int):Array<{start:Int, end:Int, kind:TextDecoration, color:Color, thickness:Float, offset:Float}> {
		var out = [];
		function add(n:Node, start:Int, end:Int) {
			// (its own lines, each node's in its colour: its resolved text inherits its parent's, which draws them)
			var f = n.props().textDecoration;
			if (f == null || f == 0) return;
			// (the colour and thickness resolved; the offset inherited)
			var t = n.used.text, offset = Math.NaN, o:Null<Node> = n;
			while (o != null && Math.isNaN(offset)) {
				var u = o.props().textUnderlineOffset;
				if (u != null) offset = Style.Pixels.resolve(u, o.scope());
				o = o.parent;
			}
			for (k in [TextDecoration.Underline, TextDecoration.Overline, TextDecoration.LineThrough])
				if (f & (k : Int) != 0)
					out.push({start: start, end: end, kind: k, color: (t.decorationColour : Color), thickness: t.decorationThickness, offset: offset});
		}
		var n:Node = this;
		while (n != null) {
			add(n, 0, length);
			n = n.parent;
		}
		// (the spans', at their places in the text)
		var pos = 0;
		function walk(n:Node) {
			for (c in n.children) {
				if (!Std.isOfType(c, TextNode) || c.used.none) continue;
				var t:TextNode = cast c, start = pos;
				if (t.children.length > 0) walk(t) else pos += t.text.length;
				add(t, start, pos);
			}
		}
		if (children.length > 0) walk(this);
		return out;
	}
}
