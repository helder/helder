package helder.engine.ui.box;

import helder.engine.css.CssTerm;
import helder.engine.ui.box.Len;

// What few boxes' styles have that layout and paint read, apart from
// BoxStyle so that a style stays small: CSS's initial values until set (by
// code, or read from the cascade's style: CssBoxStyle). Lists of terms
// where layout reads them as terms (the grid's, a transform's).
@:allow(helder.engine.ui, helder.platform)
class BoxRare {
	// width's keyword where it is one (min-content, max-content, fit-content: BoxStyle.contentSized)
	public var widthKeyword(default, null) = "";
	// height's (a page's margin box: PageMargins)
	public var heightKeyword(default, null) = "";
	// min-width's and max-width's (a flex item's: FlexFlow)
	public var minWidthKeyword(default, null) = "";
	public var maxWidthKeyword(default, null) = "";
	// clip: rect()'s top, right, bottom, left (null: auto)
	public var clip(default, null):Null<Array<Len>> = null;
	// z-index (null: auto)
	public var zIndex(default, null):Null<Int> = null;
	public var intrinsicWidth(default, null) = 0.0;
	public var intrinsicHeight(default, null) = 0.0;
	public var pointerEvents(default, null) = "auto";
	// touch-action: what a touch may pan and zoom here (auto, none, pan-x, pan-y, manipulation...)
	public var touchAction(default, null) = "auto";
	public var visibility(default, null) = "visible";
	// scrollbar-width (auto, thin, none); scrollbar-color's thumb and track (null: auto, the window's)
	public var scrollbarWidth(default, null) = "auto";
	public var scrollbarColor(default, null):Null<Int> = null;
	public var scrollbarTrackColor(default, null):Null<Int> = null;
	// generated content: content normal (a marker's own text), list-style-type
	public var contentNormal(default, null) = true;
	public var listStyleType(default, null) = "disc";
	// text-align's keyword (a block's: start)
	public var textAlign(default, null) = "start";
	public var boxDecorationBreak(default, null) = "slice";
	// fragmentation: break-before, -after, -inside, their legacy page-break-* (auto), page, orphans, widows
	public var breakBefore(default, null) = "auto";
	public var breakAfter(default, null) = "auto";
	public var breakInside(default, null) = "auto";
	public var pageBreakBefore(default, null) = "auto";
	public var pageBreakAfter(default, null) = "auto";
	public var pageBreakInside(default, null) = "auto";
	public var page(default, null) = "auto";
	public var orphans(default, null) = 2.0;
	public var widows(default, null) = 2.0;
	// tables: border-collapse, border-spacing (horizontal, vertical), table-layout, caption-side, empty-cells
	public var borderCollapse(default, null) = false;
	public var borderSpacing(default, null):Array<Float> = ZERO_SPACING;
	public var tableLayout(default, null) = "auto";
	public var captionSide(default, null) = "top";
	public var emptyCells(default, null) = "show";
	// the grid's: its templates, auto tracks, areas, auto-flow, an item's lines (start and end, rows then columns)
	public var gridTemplateRows(default, null):Array<CssTerm> = TERM_NONE;
	public var gridTemplateColumns(default, null):Array<CssTerm> = TERM_NONE;
	public var gridAutoRows(default, null):Array<CssTerm> = TERM_AUTO;
	public var gridAutoColumns(default, null):Array<CssTerm> = TERM_AUTO;
	public var gridTemplateAreas(default, null):Array<CssTerm> = TERM_NONE;
	public var gridAutoFlow(default, null):Array<CssTerm> = TERM_ROW;
	public var gridLines(default, null):Array<Array<CssTerm>> = TERM_GRID_LINES;
	// transform's functions and transform-origin
	public var transform(default, null):Array<CssTerm> = TERM_NONE;
	public var transformOrigin(default, null):Array<CssTerm> = TERM_ORIGIN;
	public var fontPalette(default, null):Array<CssTerm> = TERM_NORMAL;

	static final ZERO_SPACING:Array<Float> = [0, 0];
	static final TERM_NONE:Array<CssTerm> = [Keyword("none")];
	static final TERM_AUTO:Array<CssTerm> = [Keyword("auto")];
	static final TERM_ROW:Array<CssTerm> = [Keyword("row")];
	static final TERM_GRID_LINES:Array<Array<CssTerm>> = [TERM_AUTO, TERM_AUTO, TERM_AUTO, TERM_AUTO];
	static final TERM_ORIGIN:Array<CssTerm> = [Percentage(50), Percentage(50)];
	static final TERM_NORMAL:Array<CssTerm> = [Keyword("normal")];
	// text-decoration-thickness: from-font
	public var fromFont(default, null) = false;
	// anchor positioning: anchor-name, position-anchor, and raw inset/size terms containing anchor()/anchor-size()
	public var anchorNames(default, null):Null<Array<String>> = null;
	public var positionAnchor(default, null):Null<String> = null;
	public var anchorInsets(default, null):Null<Array<Null<Array<CssTerm>>>> = null;
	public var anchorSizes(default, null):Null<Array<Null<Array<CssTerm>>>> = null;
	// multi-column layout: column-count (0: auto), column-width (NaN: auto), column-span, column-rule-*
	public var columnCount(default, null) = 0;
	public var columnWidth(default, null) = Math.NaN;
	public var columnSpanAll(default, null) = false;
	public var columnRuleStyle(default, null) = "none";
	public var columnRuleWidth(default, null) = 0.0;
	public var columnRuleColor(default, null) = 0;
	// compositing & backdrop-filter
	public var mixBlendMode(default, null) = "normal";
	public var isolation(default, null) = "auto";
	public var backdropFilter(default, null):Null<Array<CssTerm>> = null;
	// (filter: a blur alone)
	public var blur(default, null) = 0.0;

	public function new() {}

	// Shallow copy replacing only `transform` (used by CssBoxStyle.fastPatch to avoid re-reading 50+ rare properties).
	@:allow(helder.engine.ui.box)
	function copyWithTransform(t:Array<CssTerm>):BoxRare {
		var r = new BoxRare();
		r.widthKeyword = widthKeyword;
		r.heightKeyword = heightKeyword;
		r.minWidthKeyword = minWidthKeyword;
		r.maxWidthKeyword = maxWidthKeyword;
		r.clip = clip;
		r.zIndex = zIndex;
		r.intrinsicWidth = intrinsicWidth;
		r.intrinsicHeight = intrinsicHeight;
		r.pointerEvents = pointerEvents;
		r.touchAction = touchAction;
		r.visibility = visibility;
		r.scrollbarWidth = scrollbarWidth;
		r.scrollbarColor = scrollbarColor;
		r.scrollbarTrackColor = scrollbarTrackColor;
		r.contentNormal = contentNormal;
		r.listStyleType = listStyleType;
		r.textAlign = textAlign;
		r.boxDecorationBreak = boxDecorationBreak;
		r.breakBefore = breakBefore;
		r.breakAfter = breakAfter;
		r.breakInside = breakInside;
		r.pageBreakBefore = pageBreakBefore;
		r.pageBreakAfter = pageBreakAfter;
		r.pageBreakInside = pageBreakInside;
		r.page = page;
		r.orphans = orphans;
		r.widows = widows;
		r.borderCollapse = borderCollapse;
		r.borderSpacing = borderSpacing;
		r.tableLayout = tableLayout;
		r.captionSide = captionSide;
		r.emptyCells = emptyCells;
		r.gridTemplateRows = gridTemplateRows;
		r.gridTemplateColumns = gridTemplateColumns;
		r.gridAutoRows = gridAutoRows;
		r.gridAutoColumns = gridAutoColumns;
		r.gridTemplateAreas = gridTemplateAreas;
		r.gridAutoFlow = gridAutoFlow;
		r.gridLines = gridLines;
		r.transform = t;
		r.transformOrigin = transformOrigin;
		r.fontPalette = fontPalette;
		r.fromFont = fromFont;
		r.anchorNames = anchorNames;
		r.positionAnchor = positionAnchor;
		r.anchorInsets = anchorInsets;
		r.anchorSizes = anchorSizes;
		r.columnCount = columnCount;
		r.columnWidth = columnWidth;
		r.columnSpanAll = columnSpanAll;
		r.columnRuleStyle = columnRuleStyle;
		r.columnRuleWidth = columnRuleWidth;
		r.columnRuleColor = columnRuleColor;
		r.mixBlendMode = mixBlendMode;
		r.isolation = isolation;
		r.backdropFilter = backdropFilter;
		r.blur = blur;
		return r;
	}

	// A length's terms as a Len: a dimension or number its px, a percentage, a calc(), the first length among
	// keywords (text-indent's with hanging or each-line); else Auto.
	public static function toLen(t:Array<CssTerm>):Len
		return switch t {
			case [Dimension(v, _)]: Px(v);
			case [Percentage(v)]: Percent(v);
			case [Calc(n, _, _)]: Calc(n);
			case [Number(v, _)]: Px(v);
			case [Part(_, inner)]: toLen(inner);
			case _ if (t.length > 1): {
					for (x in t) switch x {
						case Dimension(_, _) | Percentage(_) | Calc(_, _, _): return toLen([x]);
						case _:
					}
					Auto;
				}
			case _: Auto;
		}
}
