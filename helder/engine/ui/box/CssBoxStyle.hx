package helder.engine.ui.box;

import helder.core.css.CssColors;
import helder.engine.css.CssDisplay;
import helder.engine.css.CssLength;
import helder.engine.css.CssProperties;
import helder.engine.css.CssRgba;
import helder.engine.css.CssStyle;
import helder.engine.css.CssTerm;

// A box's style read from the cascade's computed style (helder.engine.css's
// CssStyle): the one place that knows how helder.engine.css stores it, its typed
// reads by property id (lengths, colours, display, numbers) where its
// groups keep them, terms for the rest; ComputedBoxStyle's parts read
// through them. Its readers by a property's CSS name are the DOM side's
// (BoxTree, DocumentView, PagedView); each name is the property's id once.
class CssBoxStyle extends ComputedBoxStyle {
	var computed:Null<CssStyle>;
	// (cached bitmask: -1 unknown; 1=resets list-item, 2=resets other counter, 4=counter-inc/set, 8=content counter(), 16=animation-name!=none)
	@:allow(helder.engine.ui.box) var counterFlags = -1;

	public function new(css:CssStyle, anonymous = false) {
		super(anonymous);
		// (the cascade's colours: any space, system ones)
		BoxStyle.colours = BoxStyle.anyColour;
		computed = css;
	}

	@:allow(helder.engine.ui.box)
	function reset(css:CssStyle, anonymous = false) {
		resetBoxStyle(anonymous);
		propagated = false;
		maskRead = false;
		maskParts = null;
		counterFlags = -1;
		BoxStyle.colours = BoxStyle.anyColour;
		computed = css;
	}

	@:allow(helder.engine.ui.box)
	function clear() {
		resetBoxStyle(false);
		propagated = false;
		maskRead = false;
		maskParts = null;
		counterFlags = -1;
		computed = null;
	}

	override function get_css():Null<CssStyle>
		return computed;

	override public function under(el:helder.engine.dom.Element):BoxStyle
		return computed == null ? this : new CssBoxStyle(computed.under(el));

	override public function paintsAs(o:BoxStyle):Bool {
		if (this == o) return true;
		var c = o.css;
		return c != null && anonymous == o.anonymous && (c == computed || computed.impact(c) == helder.engine.css.CssProperties.CssImpact.None);
	}

	// (a style's: the cascade's, as it was made of one)
	public static inline function of(s:BoxStyle):CssBoxStyle
		return cast s;

	override public function anonymousChild():BoxStyle
		return new CssBoxStyle(computed, true);

	// The same box's style from another computed style (a live document
	// restyled): an anonymous table part's display kept.
	public function restyled(next:CssStyle):CssBoxStyle {
		var s = new CssBoxStyle(next, anonymous);
		if (anonymous && displayRead) {
			s.displayRead = true;
			s.displayNone = displayNone;
			s.displayContents = displayContents;
			s.displayList = displayList;
			s.displayOuter = displayOuter;
			s.displayInner = displayInner;
			s.displayPart = displayPart;
		}
		return s;
	}

	// Clone all already-read cached parts into a new CssBoxStyle backed by `next`,
	// updating only the properties touched by `mask` (1=transform, 2=opacity, 4=background-color).
	public function fastPatch(next:CssStyle, mask:Int):CssBoxStyle {
		var s = new CssBoxStyle(next, anonymous);
		s.propagated = propagated;
		s.reach = reach;
		if (displayRead) {
			s.displayRead = true;
			s.displayNone = displayNone;
			s.displayContents = displayContents;
			s.displayList = displayList;
			s.displayOuter = displayOuter;
			s.displayInner = displayInner;
			s.displayPart = displayPart;
			s.originalOuter = originalOuter;
		}
		s.textPart = textPart;
		s.indentLen = indentLen;
		if (paintRead) {
			s.paintRead = true;
			s.bgColor = (mask & 4) != 0 ? rgba(next.background.backgroundColor) : bgColor;
			s.bgParts = bgParts;
			s.bgClip = bgClip;
			s.radiusTerms = radiusTerms;
			for (v in sideStyles) s.sideStyles.push(v);
			for (v in sideColors) s.sideColors.push(v);
			s.shadowList = shadowList;
			s.outlineStyleValue = outlineStyleValue;
			s.outlineWidthValue = outlineWidthValue;
			s.outlineOffsetValue = outlineOffsetValue;
			s.outlineColorValue = outlineColorValue;
		}
		if (layoutRead) {
			s.layoutRead = true;
			s.orderValue = orderValue;
			s.growValue = growValue;
			s.shrinkValue = shrinkValue;
			s.basisValue = basisValue;
			s.basisWord = basisWord;
			s.directionValue = directionValue;
			s.wrapValue = wrapValue;
			for (v in aligns) s.aligns.push(v);
			s.rowGapValue = rowGapValue;
			s.columnGapValue = columnGapValue;
			for (v in insets) s.insets.push(v);
			s.floatValue = floatValue;
			s.clearValue = clearValue;
		}
		if (modelRead) {
			s.modelRead = true;
			for (v in margin) s.margin.push(v);
			for (v in padding) s.padding.push(v);
			for (v in border) s.border.push(v);
			s.bordersKept = bordersKept;
			s.paddingsKept = paddingsKept;
			s.width = width;
			s.height = height;
			s.minWidth = minWidth;
			s.minHeight = minHeight;
			s.maxWidth = maxWidth;
			s.maxHeight = maxHeight;
			s.borderBox = borderBox;
			s.ratio = ratio;
			s.ratioAuto = ratioAuto;
		}
		s.contained = contained;
		s.aligned = aligned;
		if (maskRead) {
			s.maskRead = true;
			s.maskParts = maskParts;
		}
		var newOp = (mask & 2) != 0 ? next.effects.opacity : opacityValue;
		s.opacityValue = newOp;
		if (traits >= 0) {
			var t = traits;
			if ((mask & 1) != 0) {
				var tr = next.effects.transform;
				if (tr.length > 0 && !tr[0].match(Keyword("none"))) {
					t |= BoxStyle.MOVED | BoxStyle.STACKS;
				} else {
					t = -1; // transform cleared to none: recompute exact MOVED/STACKS
				}
			}
			if (t >= 0 && (mask & 2) != 0) {
				if (newOp < 1) t |= BoxStyle.STACKS;
				else if (opacityValue == opacityValue ? opacityValue < 1 : true) t = -1;
			}
			if (t >= 0) {
				s.traits = t;
				s.positionWord = positionWord;
				s.overflowXWord = overflowXWord;
				s.overflowYWord = overflowYWord;
			}
		}
		if (rareRead != null) {
			s.rareRead = (mask & 1) != 0 ? rareRead.copyWithTransform(next.effects.transform) : rareRead;
		}
		return s;
	}

	override public function anonymousTable(inner:Int, part:Int, outer = BoxStyle.BLOCK):BoxStyle {
		var s = new CssBoxStyle(computed, true);
		s.displayRead = true;
		s.displayInner = inner;
		s.displayPart = part;
		s.displayOuter = outer;
		return s;
	}

	override function value(id:Int):Array<CssTerm>
		return computed.terms(cast id);

	override function fontSizePx():Float
		return computed.fontSize();

	override function lineHeightPx():Null<Float>
		return computed.lineHeight();

	override function displayValue():CssDisplay
		return computed.display;

	override function originalDisplayValue():CssDisplay
		return computed.originalDisplay;

	override function readContainment():Int
		return anonymous ? 0 : computed.containment();

	// (an @font-feature-values name's values for its fonts: TextTerms)
	override public function featureValues(type:String, name:String):Null<Array<Int>>
		return computed.featureValues(type, name);

	override public function keyword(p:String):String {
		// (keywords the groups keep as an index, read without terms made for them)
		if (!anonymous) {
			var k:Int = switch p {
				case "white-space-collapse": cast computed.inheritedText.whiteSpaceCollapse;
				case "text-wrap-mode": cast computed.inheritedText.textWrapMode;
				case "word-break": cast computed.inheritedText.wordBreak;
				case "line-break": cast computed.inheritedText.lineBreak;
				case "overflow-wrap": cast computed.inheritedText.overflowWrap;
				case "hyphens": cast computed.inheritedText.hyphens;
				case "direction": cast computed.inheritedText.direction;
				case "text-align-last": cast computed.inheritedText.textAlignLast;
				case "font-kerning": cast computed.font.fontKerning;
				case "list-style-position": cast computed.list.listStylePosition;
				case "visibility": cast computed.ui.visibility;
				case "pointer-events": cast computed.ui.pointerEvents;
				case "float": cast computed.box.float;
				case "clear": cast computed.box.clear;
				case "box-sizing": cast computed.box.boxSizing;
				case "overflow-x": cast computed.box.overflowX;
				case "overflow-y": cast computed.box.overflowY;
				case "unicode-bidi": cast computed.box.unicodeBidi;
				case "position": cast computed.position.position;
				case "border-top-style": cast computed.border.borderTopStyle;
				case "border-right-style": cast computed.border.borderRightStyle;
				case "border-bottom-style": cast computed.border.borderBottomStyle;
				case "border-left-style": cast computed.border.borderLeftStyle;
				case "flex-direction": cast computed.container.flexDirection;
				case "mix-blend-mode": cast computed.effects.mixBlendMode;
				case "isolation": cast computed.effects.isolation;
				case "column-span": cast computed.paged.columnSpan;
				case "outline-style": cast computed.outline.outlineStyle;
				case "text-decoration-style": cast computed.decoration.textDecorationStyle;
				case _: -2;
			}
			if (k >= 0) return CssProperties.keywords(cast ComputedBoxStyle.idOf(p))[k];
		}
		return super.keyword(p);
	}

	override public function widthKeyword():String {
		if (rareRead != null) return rareRead.widthKeyword;
		if (anonymous) return "auto";
		var l = computed.box.width;
		return l.kind == Word ? (l.keyword ?? "") : l.kind == Other ? keyword("width") : "";
	}

	override public function heightKeyword():String {
		if (rareRead != null) return rareRead.heightKeyword;
		if (anonymous) return "auto";
		var l = computed.box.height;
		return l.kind == Word ? (l.keyword ?? "") : l.kind == Other ? keyword("height") : "";
	}

	override public function zIndex():Null<Int> {
		if (rareRead != null) return rareRead.zIndex;
		if (anonymous) return null;
		var z = computed.position.zIndex;
		return z == z ? Std.int(z) : null;
	}

	override public function hasClip():Bool {
		if (rareRead != null) return rareRead.clip != null;
		if (anonymous) return false;
		var ct = computed.box.clip;
		return ct.length == 1 && ct[0].match(Func("rect", [_, Delim(","), _, Delim(","), _, Delim(","), _]));
	}

	override public function pointerEventsNone():Bool {
		if (rareRead != null) return rareRead.pointerEvents == "none";
		var pe = computed.ui.pointerEvents;
		return pe == None || (pe == Other && keyword("pointer-events") == "none");
	}

	override public function fromFont():Bool {
		if (rareRead != null) return rareRead.fromFont;
		if (anonymous) return false;
		var l = computed.decoration.textDecorationThickness;
		return l.kind == Word ? l.keyword == "from-font" : l.kind == Other && super.fromFont();
	}

	override function hasAnchorFunc():Bool {
		var pos = computed.position, bx = computed.box;
		inline function maybe(l:CssLength):Bool
			return l.kind == Other || l.kind == Mixed;
		if (!maybe(pos.top) && !maybe(pos.right) && !maybe(pos.bottom) && !maybe(pos.left) && !maybe(bx.width) && !maybe(bx.height)
			&& !maybe(bx.minWidth) && !maybe(bx.minHeight) && !maybe(bx.maxWidth) && !maybe(bx.maxHeight))
			return false;
		return super.hasAnchorFunc();
	}

	override public function px(p:String):Float {
		if (!typed(p)) return 0;
		var id = ComputedBoxStyle.idOf(p);
		if (id < 0) return 0;
		if (unstyled(p)) return 0;
		var l = lengthOf(p, id);
		return switch l.kind {
			case Px | Plain: l.value;
			case Relative: relative(l);
			// (a property its group keeps as terms: text-indent's)
			case Other: switch termLen(terms(p)) {
					case Px(v): v;
					case _: 0;
				}
			case _: 0;
		}
	}

	// (letter- or word-spacing: a percentage of the font's size, Text 4 §8.1)
	override function spacing(p:String, size:Float):Float {
		var l = lengthOf(p, ComputedBoxStyle.idOf(p));
		return l.kind == Percent || l.kind == Mixed ? ComputedBoxStyle.nanTo(l.resolve(size), 0) : px(p);
	}

	// (the groups' typed fields where layout reads often: CssStyle.length interns its terms again)
	function lengthOf(p:String, id:Int):CssLength
		return switch p {
			case "margin-top": computed.spacing.marginTop;
			case "margin-right": computed.spacing.marginRight;
			case "margin-bottom": computed.spacing.marginBottom;
			case "margin-left": computed.spacing.marginLeft;
			case "padding-top": computed.spacing.paddingTop;
			case "padding-right": computed.spacing.paddingRight;
			case "padding-bottom": computed.spacing.paddingBottom;
			case "padding-left": computed.spacing.paddingLeft;
			case "border-top-width": computed.border.borderTopWidth;
			case "border-right-width": computed.border.borderRightWidth;
			case "border-bottom-width": computed.border.borderBottomWidth;
			case "border-left-width": computed.border.borderLeftWidth;
			case "width": computed.box.width;
			case "height": computed.box.height;
			case "min-width": computed.box.minWidth;
			case "min-height": computed.box.minHeight;
			case "max-width": computed.box.maxWidth;
			case "max-height": computed.box.maxHeight;
			case "letter-spacing": computed.inheritedText.letterSpacing;
			case "word-spacing": computed.inheritedText.wordSpacing;
			case "line-height": computed.font.lineHeight;
			case "font-size": computed.font.fontSize;
			case "outline-width": computed.outline.outlineWidth;
			case "outline-offset": computed.outline.outlineOffset;
			case _: computed.length(cast id);
		}

	function relative(l:CssLength):Float
		return unitPx(l.value, l.unit);

	override public function len(p:String):Len {
		if (!typed(p)) return BoxRare.toLen(terms(p));
		var id = ComputedBoxStyle.idOf(p);
		if (id < 0) return Auto;
		if (unstyled(p)) return Px(0);
		var l = lengthOf(p, id);
		return switch l.kind {
			case Px | Plain: Px(l.value);
			case Relative: Px(relative(l));
			case Other: termLen(terms(p));
			case Percent: Percent(l.value);
			case Mixed if (l.calc != null): Calc(l.calc);
			case _: Auto;
		}
	}

	override public function number(p:String, fallback = 0.0):Float {
		if (!typed(p)) return switch terms(p) {
			case [Number(v, _)]: v;
			case _: fallback;
		}
		var id = ComputedBoxStyle.idOf(p);
		var v = id < 0 ? Math.NaN : computed.number(cast id);
		return Math.isNaN(v) ? fallback : v;
	}

	// The colour as 0xAARRGGBB; currentcolor is the color property's.
	override public function color(p:String):Int {
		if (!typed(p)) return 0;
		var id = ComputedBoxStyle.idOf(p);
		return id < 0 ? 0 : rgba(computed.color(cast id));
	}

	static function rgba(c:CssRgba):Int {
		inline function byte(x:Float):Int {
			var v = Math.round(Math.isNaN(x) ? 0 : x < 0 ? 0 : x > 1 ? 255 : x * 255);
			return v < 0 ? 0 : v > 255 ? 255 : v;
		}
		// (system colours: the light scheme's, CssColors.system)
		if (c.keyword != null && c.keyword != "currentcolor") switch c.keyword {
			case "transparent": return 0;
			case k:
				var s = CssColors.system(k);
				if (s != null) return (byte(c.a * s[3]) << 24) | (Std.int(s[0]) << 16) | (Std.int(s[1]) << 8) | Std.int(s[2]);
		}
		return (byte(c.a) << 24) | (byte(c.r) << 16) | (byte(c.g) << 8) | byte(c.b);
	}
}
