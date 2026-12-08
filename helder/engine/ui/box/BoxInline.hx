package helder.engine.ui.box;

import helder.engine.text.FontFeature;
import helder.engine.ui.box.Len.Lens;
import helder.engine.ui.flow.InlineStyle;
import helder.engine.ui.flow.InlineFonts;
import helder.engine.ui.flow.InlineShaper;
import helder.engine.ui.flow.InlineValues;

using StringTools;

// A box's computed style as the inline formatting context reads it
// (helder.engine.ui.flow's InlineStyle), one per box: an item's style is its box
// (`box`), and a split inline box's parts keep their edges where the box
// starts and ends. Percentages resolve against the containing block's
// width given.
class BoxInline implements InlineStyle {
	public final box:Box;

	final s:BoxStyle;
	final cb:Float;
	// (the trees made when it was: one of an older tree not kept, BoxInline.of)
	final made = BoxTree.made;
	var markerGap = 0.0;
	// (synthesized small caps: its size's share, uppercase, the features asking for them dropped)
	var scale = 1.0;
	var upper = false;

	// (synthesized small caps: glyphs of its box's text, the line measured by its box's font, LineBuilder)
	public var synthesized(get, never):Bool;

	inline function get_synthesized():Bool
		return upper;
	var features:Null<Array<FontFeature>> = null;

	function new(box:Box, cb:Float, ?style:BoxStyle) {
		this.box = box;
		s = (style ?? box.style).model();
		this.cb = cb;
	}

	// A box's, one for its style, its split edges and a containing block's width: styles are
	// compared by identity (InlineFonts' and the shaper's caches), so boxes of one style share
	// one (its `box`: the first of them).
	public static function of(box:Box, cb:Float):BoxInline {
		var style = box.style;
		var edges = box.kind == Text ? 0 : box.flags & (Box.NO_START | Box.NO_END);
		var b = style.inlines[edges];
		// (one of an older tree made again: its box let go, or that box would keep all of its tree, its style cached
		// with its element across a tree made again, the HTML Standard's 300 MB a time)
		if (b == null || b.cb != cb || b.made != BoxTree.made) style.inlines[edges] = b = new BoxInline(box, cb);
		return b;
	}

	@:allow(helder.engine.ui.flow.BlockLines)
	static function insideMarker(box:Box, cb:Float, fonts:InlineFonts):BoxInline {
		var style = of(box, cb);
		if (box.first == null || !box.style.rare.contentNormal) return style;
		var gap = 0.0;
		if (box.first.kind == InlineReplaced) {
			gap = 7;
		} else {
			var symbol = box.markerSymbol();
			if (symbol == null || style.fontSize() == 0) return style;
			var id = fonts.idOf(style), set = fonts.set(id), shaper = fonts.shaper;
			var flags = box.style.rtl ? InlineShaper.RTL : 0;
			var glyph = shaper.width(shaper.shape(set, id, symbol, 0, symbol.length, flags, 0, 0));
			var space = shaper.width(shaper.shape(set, id, " ", 0, 1, 0, 0, 0));
			// A painted bullet reserves its shape's width plus an em, independent of the glyph's advance.
			var diameter = Std.int((Std.int(fonts.ascent(id) * 2 / 3) + 1) / 2);
			gap = diameter + 1 + style.fontSize() - glyph - space;
		}
		var adjusted = new BoxInline(box, cb);
		adjusted.markerGap = gap;
		return adjusted;
	}

	// (font-variant's small caps in a face without them, as Chromium synthesizes them: lowercase letters, all
	// letters for all-small-caps, as capitals at 70% of the size)
	// (in another style: a ::first-line's, BlockLines)
	@:allow(helder.engine.ui.flow.BlockLines)
	static function styled(box:Box, cb:Float, style:BoxStyle):BoxInline
		return new BoxInline(box, cb, style);

	@:allow(helder.engine.ui.flow.BlockLines)
	static function smallCaps(box:Box, cb:Float, ?style:BoxStyle):BoxInline {
		var s = new BoxInline(box, cb, style);
		s.scale = 0.7;
		s.upper = true;
		var f = s.t.features;
		s.features = f == null ? null : [for (x in f) if (x.tag != "smcp" && x.tag != "c2sc") x];
		return s;
	}

	function len(l:Len):Float {
		var v = Lens.resolve(l, cb, 0);
		return Math.isNaN(v) ? 0 : v;
	}

	// (the style's text part: what the box doesn't change)
	// (its text style's, but where synthesized small caps scale its size)
	public function fontSource():{}
		return upper ? this : t;

	var t(get, never):helder.engine.ui.flow.InlineBasicStyle;

	inline function get_t():helder.engine.ui.flow.InlineBasicStyle
		return s.text;

	public function fontFamilies():Array<String>
		return t.families;

	// (small caps' size whole pixels, as Chromium's on Linux)
	public function fontSize():Float
		return scale == 1 ? t.size : Math.round(t.size * scale);

	public function fontWeight():Int
		return t.weight;

	public function fontStyle():InlineFontStyle
		return t.style;

	public function fontStretch():Float
		return t.stretch;

	public function fontStyleAngle():Float
		return t.angle;

	public function fontSynthesis():InlineSynthesis
		return t.synthesis;

	public function fontOpticalSizing():Bool
		return t.opticalSizing;

	public function fontVariations():Null<Map<String, Float>>
		return t.variations;

	public function fontFeatures():Null<Array<FontFeature>>
		return upper ? features : t.features;

	public function fontKerning():InlineKerning
		return t.kerning;

	public function fontLigatures():InlineLigatures
		return t.ligatures;

	public function fontEmoji():InlineEmoji
		return t.emoji;

	public function fontSizeAdjust():Null<InlineSizeAdjust>
		return t.sizeAdjust;

	public function color():Int
		return t.colour;

	public function lineHeight():Float
		return t.height;

	// (none in a list marker: browsers leave a marker's text unspaced)
	public function letterSpacing():Float
		return box.markerPseudo() ? 0 : t.letters;

	public function wordSpacing():Float
		return box.markerPseudo() ? 0 : t.words;

	public function textTransform():InlineTransform
		return upper ? (t.transform & ~InlineTransform.CASE) | InlineTransform.Uppercase : t.transform;

	public function whiteSpaceCollapse():InlineCollapse
		return t.collapse;

	public function textWrapMode():InlineWrap
		return t.wrap;

	public function tabSize():Float
		return t.tab;

	public function wordBreak():InlineWordBreak
		return t.breakWord;

	public function overflowWrap():InlineOverflowWrap
		return t.overflow;

	public function lineBreak():InlineLineBreak
		return t.breakLine;

	public function hyphens():InlineHyphens
		return t.hyphen;

	public function lang():Null<String> {
		var b = box;
		while (b != null) {
			if (b.lang != null) return b.lang;
			b = b.parent;
		}
		return null;
	}

	public function direction():InlineDirection
		return t.dir;

	public function unicodeBidi():InlineBidi
		return t.bidi;

	// (a list marker's text is its own, at its start whatever its item's alignment)
	public function textAlign():InlineAlign
		return box.markerPseudo() ? Start : t.align;

	public function textAlignLast():InlineAlign
		return box.markerPseudo() ? Auto : t.alignLast;

	public function textJustify():InlineJustify
		return t.justify;

	// (what the line builder asks each line: read once, a width's)
	var indentValue = Math.NaN;
	var edgesValue:Null<Array<Float>> = null;

	// (none in a list marker's own line: its item's indent is its item's text's)
	public function textIndent():Float {
		if (indentValue == indentValue) return indentValue;
		return indentValue = box.markerPseudo() ? 0 : len(s.textIndent);
	}

	public function textIndentEachLine():Bool
		return t.indentEachLine;

	public function textIndentHanging():Bool
		return t.indentHanging;

	// (an ellipsis where the block clips, or cuts its lines)
	public function textOverflow():InlineTextOverflow
		return s.cuts() ? t.textOverflowEnd : Clip;

	public function balances():Bool
		return t.balance;

	public function lineClamp():Int
		return t.clamp;

	public function verticalAlign():InlineVerticalAlign
		return t.vertical;

	public function verticalShift():Float
		return t.shift;

	// (start and end: left and right in left-to-right text; a split box's parts lack the edges where it goes on)
	inline function startSide():Int
		return s.rtl ? 1 : 3;

	inline function endSide():Int
		return s.rtl ? 3 : 1;

	inline function starts():Bool
		return box.flags & Box.NO_START == 0;

	inline function ends():Bool
		return box.flags & Box.NO_END == 0;

	public function marginStart():Float
		return edges()[0];

	public function marginEnd():Float
		return edges()[1] + markerGap;

	public function borderStart():Float
		return edges()[2];

	public function borderEnd():Float
		return edges()[3];

	public function paddingStart():Float
		return edges()[4];

	public function paddingEnd():Float
		return edges()[5];

	public function marginTop():Float
		return edges()[6];

	public function marginBottom():Float
		return edges()[7];

	public function borderTop():Float
		return edges()[8];

	public function borderBottom():Float
		return edges()[9];

	public function paddingTop():Float
		return edges()[10];

	public function paddingBottom():Float
		return edges()[11];

	// (its margins, borders and paddings: start, end, then top and bottom each)
	function edges():Array<Float> {
		if (edgesValue != null) return edgesValue;
		var st = starts(), en = ends();
		return edgesValue = [
			st ? len(s.margin[startSide()]) : 0, en ? len(s.margin[endSide()]) : 0,
			st ? s.border[startSide()] : 0, en ? s.border[endSide()] : 0,
			st ? len(s.padding[startSide()]) : 0, en ? len(s.padding[endSide()]) : 0,
			len(s.margin[0]), len(s.margin[2]), s.border[0], s.border[2], len(s.padding[0]), len(s.padding[2])
		];
	}

	public function textDecoration():InlineDecoration
		return t.decoration;

	public function textDecorationStyle():InlineDecorationStyle
		return t.decorationStyle;

	public function textDecorationColor():Int
		return t.decorationColour;

	public function textDecorationThickness():Float
		return t.decorationThickness;
}
