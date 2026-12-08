package helder.engine.ui.box;

import helder.core.Bitmap;
import helder.engine.ui.flow.FormattingContext;

// One box of the box tree (CSS 2.1 §9.2, Display 3): what a document's
// elements and their computed styles generate (BoxTree), anonymous boxes
// included, or a box made from code. Layout reads it, and keeps its cache
// here; fragments are apart (Fragments). What layout and paint need of
// the element it is for is on the box (lang, a table cell's spans, the
// body's, an inline SVG's), so neither reads a document.
class Box {
	public var kind(default, null):BoxKind;
	// (another as a live document is restyled, DocumentView.update)
	public var style(default, null):BoxStyle;
	// what it is for: a document's element or text node (DocumentView maps
	// them), a node made from code; null for an anonymous box
	public var source(default, null):Null<{}>;
	public var parent(default, null):Null<Box> = null;
	public var first(default, null):Null<Box> = null;
	public var last(default, null):Null<Box> = null;
	public var next(default, null):Null<Box> = null;
	// a text run's text, as the DOM has it (white space is the inline layout's)
	public var text = "";
	// (offset of text in its source's data: generated text has none)
	public var offset = 0;
	// (what few boxes have, and layout's state, which text and inline boxes
	// do without: apart, made when first set to other than its default, so a
	// box of a long document's hundreds of thousands holds its tree and
	// little else)
	var extra:Null<BoxExtra> = null;
	var state:Null<BoxState> = null;
	// "before", "after", "marker": generated content's
	public var pseudo(get, never):Null<String>;
	// its element's language (lang, xml:lang), where it sets one: the nearest box up that has one is the box's
	public var lang(get, set):Null<String>;
	// a table cell's colspan and rowspan, a column's or column group's span: as its element has them (-1: none)
	public var colSpan(get, set):Int;
	public var rowSpan(get, set):Int;
	public var span(get, set):Int;
	// a leader's fill (LEADER: its text that repeated)
	public var fill(get, set):String;
	// the formatting context it establishes for its contents, if any
	public var context(get, set):Null<FormattingContext>;
	public var image(get, set):Null<Bitmap>;
	// a replaced element's content a program draws (ReplacedContent)
	public var content(get, set):Null<ReplacedContent>;
	// a replaced element's SVG (an image's, or inline <svg>): drawn as vectors, sized by its natural width,
	// height and ratio where it has them (Images 3 §4)
	public var svg(get, set):Null<helder.engine.ui.svg.Svg>;
	// a table box's grid as laid out (its columns, rows, collapsed borders)
	public var table(get, set):Null<TableGrid>;
	// a frameset box's laid-out grid (FramesetFlow.FramesetGrid)
	public var frameset(get, set):Null<{}>;
	// (a cell's borders in the collapsing model as laid out, its share of each line: what its padding box is
	// inside; null: its style's)
	public var cellBorders(get, set):Null<Array<Float>>;
	// (a block container's ::first-line colour, its first line's text drawn in it; 0: none)
	public var firstLineColor(get, set):Int;
	// (a block container's ::first-line style: its first line's text in its descendants' styles under it)
	public var firstLine(get, set):Null<BoxStyle>;
	public var flags = 0;
	// (its place in its tree, depth first: PaintOrder's tree order; -1 until asked)
	public var rank = -1;

	// an inline box split around a block: no start edge here (a later part), or no end edge
	public static inline var NO_START = 1;
	public static inline var NO_END = 2;
	// a list item's marker, outside its principal box
	public static inline var OUTSIDE = 4;
	// a table's box or part in the collapsing border model: its borders are the table's to paint
	public static inline var COLLAPSED = 8;
	// a table cell with no content (empty-cells)
	public static inline var EMPTY = 16;
	// (its last layout left absolutely positioned boxes for a containing block outside it)
	public static inline var ESCAPES = 32;
	// where a running element was (GCPM 3 §2.1): nothing, its page the element's
	public static inline var RUNNING = 64;
	// a leader's fill (GCPM 3 §3): its text repeated to its line's room
	public static inline var LEADER = 128;
	// a monolithic box sliced across fragmentainers: on each, clipped to its area (its overflow on the next)
	public static inline var SLICED = 256;
	// (its last layout clear of floats: none beside it, none it placed in its formatting context; laid
	// out again the same whatever floats came before, while none reaches below its top)
	public static inline var UNFLOATED = 512;
	// (its element's style, or one in it, not worked out again yet since a resize: a lazy layout stops before it,
	// Lazy)
	public static inline var UNSTYLED = 1024;
	// (made from code, an element's in its own right: not an anonymous box though it has no node)
	public static inline var MADE = 2048;
	// (the HTML body's box: its background the canvas's where the root has none, CSS 2.1 §14.2)
	public static inline var BODY = 4096;
	// (an svg element in a document: drawn in the cascade's colour, not an image's black)
	public static inline var INLINE_SVG = 8192;
	public static inline var EMBEDDED_DOCUMENT = 16384;
	// (the rest of a block's children not made yet: a long document's tree made in part, BoxTree.unbuilt; a lazy
	// layout stops before it)
	public static inline var UNBUILT = 32768;
	// (its last layout placed floats in its formatting context that reach below it: not reused from its cache,
	// which would leave them out of the blocks after it)
	public static inline var SPILLS = 65536;
	// (a layer of its own while its opacity or transform moves (a running transition, Web Animations 1 §5.4.6
	// as will-change: a stacking context throughout): its paint order's LAYER patched in place each tick,
	// DocumentView.composite, the order not made again)
	public static inline var COMPOSITED = 131072;
	// (an HTML button's: as wide as its content in a block's flow, its content in the middle of its height, HTML §15.5.2)
	public static inline var BUTTON = 262144;
	// (an HTML frameset's container box: laid out by FramesetFlow, dividers painted by BoxPainter.framesetBorders)
	public static inline var FRAMESET = 524288;

	public inline function markerPseudo():Bool
		return pseudo == "marker" || pseudo == "before::marker" || pseudo == "after::marker";

	@:allow(helder.engine.ui.box.BoxInline, helder.engine.ui.box.BoxPainter, helder.engine.ui.flow.BlockLines)
	function markerSymbol():Null<String> {
		if (!style.rare.contentNormal || first == null || first.kind != Text || first.next != null) return null;
		var symbol = switch style.rare.listStyleType {
			case "disc": "\u2022";
			case "circle": "\u25E6";
			case "square": "\u25A0";
			case _: return null;
		}
		return StringTools.trim(first.text) == symbol ? symbol : null;
	}

	// (layout's: the constraints of the last layout and its result, LayoutNG's cache)
	public var cacheWidth(get, set):Float;
	public var cacheHeight(get, set):Float;
	// (and the fixed height it was laid out at, whether its height was ignored: a flex or grid item's passes)
	public var cacheFixedHeight(get, set):Float;
	public var cacheIgnore(get, set):Bool;
	// (the layouts before the last at other constraints, kept beside it, 5
	// numbers each: the width's key, the height, the fixed height, the
	// height ignored (1), the fragment; a flex or grid item's measuring and
	// final passes each hit their own)
	public var cacheMore(get, set):Null<Array<Float>>;

	// (what a scroll container's offsets are kept by (BoxPainter.scrolls): its element, or the box itself where it
	// has none, one made from code)
	public static inline function scrollKey(b:Box):{}
		return b.source != null ? b.source : b;

	// its layouts let go: laid out again when next asked
	public function uncache() {
		if (state == null) return;
		state.cacheFragment = -1;
		state.cacheMore = null;
		state.escapesAt = null;
	}

	public var cacheFragment(get, set):Int;
	// (the resolved content width and percentage height base of cacheFragment: reused when a
	// different containing block resolves to the same inner constraints)
	public var cacheContentW(get, set):Float;
	public var cachePctH(get, set):Float;
	public var minContent(get, set):Float;
	public var maxContent(get, set):Float;
	// (its content's intrinsic widths, its own width/min/max aside: BlockFlow.contentSizes, FlexFlow.contentSizes)
	public var contentMin(get, set):Float;
	public var contentMax(get, set):Float;
	// (ESCAPES: what its last layout left for containing blocks outside it, BlockFlow's: absolutely positioned
	// boxes and their static places, the positioned list's and the fixed one's)
	public var escapes(get, set):Null<Array<helder.engine.ui.flow.Positioned>>;
	// (SPILLS: its own floats, Exclusions.since's, where nothing floated before it: placed again when it is reused)
	public var spilled(get, set):Null<Array<Float>>;
	// (line-clamp's lines left to a block inside the box it cuts, 0: not cut; and that box's: the block it cut)
	public var clamp(get, set):Int;
	public var cut(get, set):Null<Box>;
	// (its inline content as BlockLines built it, kept while its text and styles stay: BlockLines' Built)
	public var inlineCache(get, set):Null<Any>;
	// (its lines' last layout, kept for hit testing, carets and selection)
	public var lines(get, set):Null<helder.engine.ui.flow.BlockText>;
	// (its used side margins; the margins that collapse through its top and
	// its bottom, the largest positive and the most negative; whether its
	// top and bottom margins collapse together, §8.3.1)
	public var marginLeft(get, set):Float;
	public var marginRight(get, set):Float;
	public var topPositive(get, set):Float;
	public var topNegative(get, set):Float;
	public var bottomPositive(get, set):Float;
	public var bottomNegative(get, set):Float;
	public var through(get, set):Bool;

	public function new(kind:BoxKind, style:BoxStyle, ?source:{}, ?pseudo:String) {
		this.kind = kind;
		this.style = style;
		this.source = source;
		if (pseudo != null) own().pseudo = pseudo;
	}

	// Reinitialize a recycled box from LayoutArena with zero stale state.
	@:allow(helder.engine.ui.box)
	function reset(kind:BoxKind, style:BoxStyle, ?source:{}, ?pseudo:String) {
		this.kind = kind;
		this.style = style;
		this.source = source;
		parent = null;
		first = null;
		last = null;
		next = null;
		text = "";
		offset = 0;
		flags = 0;
		rank = -1;
		if (extra != null) {
			extra.reset();
			extra = null;
		}
		if (state != null) {
			state.reset();
			state = null;
		}
		if (pseudo != null) own().pseudo = pseudo;
	}

	// Release all outbound references before returning this box to a free-list.
	@:allow(helder.engine.ui.box)
	function clear() {
		style = null;
		source = null;
		parent = null;
		first = null;
		last = null;
		next = null;
		text = "";
		offset = 0;
		flags = 0;
		rank = -1;
		if (extra != null) {
			extra.reset();
			extra = null;
		}
		if (state != null) {
			state.reset();
			state = null;
		}
	}

	inline function own():BoxExtra
		return extra ??= new BoxExtra();

	inline function laid():BoxState
		return state ??= new BoxState();

	@:allow(helder.engine.ui.box.BoxTree)
	function splitFrom(inlineBox:Box)
		(own().splitInlines ??= []).push(inlineBox);

	@:allow(helder.engine.ui.flow.BlockFlow, helder.engine.ui.box.BoxTree, helder.engine.ui.box.BoxPainter)
	inline function splitInlines():Null<Array<Box>>
		return extra?.splitInlines;

	inline function get_pseudo():Null<String>
		return extra == null ? null : extra.pseudo;

	inline function get_lang():Null<String>
		return extra == null ? null : extra.lang;

	inline function set_lang(v:Null<String>):Null<String>
		return v == null && extra == null ? v : own().lang = v;

	inline function get_colSpan():Int
		return extra == null ? -1 : extra.colSpan;

	inline function set_colSpan(v:Int):Int
		return v == -1 && extra == null ? v : own().colSpan = v;

	inline function get_span():Int
		return extra == null ? -1 : extra.span;

	inline function set_span(v:Int):Int
		return v == -1 && extra == null ? v : own().span = v;

	inline function get_rowSpan():Int
		return extra == null ? -1 : extra.rowSpan;

	inline function set_rowSpan(v:Int):Int
		return v == -1 && extra == null ? v : own().rowSpan = v;

	inline function get_fill():String
		return extra == null ? "" : extra.fill;

	inline function set_fill(v:String):String
		return extra == null && v == "" ? v : own().fill = v;

	inline function get_context():Null<FormattingContext>
		return extra == null ? null : extra.context;

	inline function set_context(v:Null<FormattingContext>):Null<FormattingContext>
		return extra == null && v == null ? v : own().context = v;

	inline function get_image():Null<Bitmap>
		return extra == null ? null : extra.image;

	inline function set_image(v:Null<Bitmap>):Null<Bitmap>
		return extra == null && v == null ? v : own().image = v;

	inline function get_content():Null<ReplacedContent>
		return extra == null ? null : extra.content;

	inline function set_content(v:Null<ReplacedContent>):Null<ReplacedContent>
		return extra == null && v == null ? v : own().content = v;

	inline function get_svg():Null<helder.engine.ui.svg.Svg>
		return extra == null ? null : extra.svg;

	inline function set_svg(v:Null<helder.engine.ui.svg.Svg>):Null<helder.engine.ui.svg.Svg>
		return extra == null && v == null ? v : own().svg = v;

	inline function get_table():Null<TableGrid>
		return extra == null ? null : extra.table;

	inline function set_table(v:Null<TableGrid>):Null<TableGrid>
		return extra == null && v == null ? v : own().table = v;

	inline function get_frameset():Null<{}>
		return extra == null ? null : extra.frameset;

	inline function set_frameset(v:Null<{}>):Null<{}>
		return extra == null && v == null ? v : own().frameset = v;

	inline function get_firstLineColor():Int
		return extra == null ? 0 : extra.firstLineColor;

	inline function set_firstLineColor(v:Int):Int
		return extra == null && v == 0 ? v : own().firstLineColor = v;

	inline function get_firstLine():Null<BoxStyle>
		return extra == null ? null : extra.firstLine;

	inline function set_firstLine(v:Null<BoxStyle>):Null<BoxStyle>
		return extra == null && v == null ? v : own().firstLine = v;

	inline function get_cellBorders():Null<Array<Float>>
		return extra == null ? null : extra.cellBorders;

	inline function set_cellBorders(v:Null<Array<Float>>):Null<Array<Float>>
		return extra == null && v == null ? v : own().cellBorders = v;

	inline function get_cacheWidth():Float
		return state == null ? Math.NaN : state.cacheWidth;

	inline function set_cacheWidth(v:Float):Float
		return state == null && v != v ? v : laid().cacheWidth = v;

	inline function get_cacheHeight():Float
		return state == null ? Math.NaN : state.cacheHeight;

	inline function set_cacheHeight(v:Float):Float
		return state == null && v != v ? v : laid().cacheHeight = v;

	inline function get_cacheFixedHeight():Float
		return state == null ? Math.NaN : state.cacheFixedHeight;

	inline function set_cacheFixedHeight(v:Float):Float
		return state == null && v != v ? v : laid().cacheFixedHeight = v;

	inline function get_cacheIgnore():Bool
		return state == null ? false : state.cacheIgnore;

	inline function set_cacheIgnore(v:Bool):Bool
		return state == null && !v ? v : laid().cacheIgnore = v;

	inline function get_cacheMore():Null<Array<Float>>
		return state == null || state.epoch != epoch ? null : state.cacheMore;

	inline function set_cacheMore(v:Null<Array<Float>>):Null<Array<Float>> {
		if (state == null && v == null) return v;
		var st = fresh();
		return st.cacheMore = v;
	}

	inline function get_cacheFragment():Int
		return state == null || state.epoch != epoch ? -1 : state.cacheFragment;

	inline function set_cacheFragment(v:Int):Int {
		if (state == null && v == -1) return v;
		var st = fresh();
		return st.cacheFragment = v;
	}

	// (its state, its fragments of an epoch before let go: those of every layout before a clear)
	function fresh():BoxState {
		var st = laid();
		if (st.epoch != epoch) {
			st.epoch = epoch;
			st.cacheFragment = -1;
			st.cacheMore = null;
		}
		return st;
	}

	// the fragments of every layout so far let go at once (a view's cleared: their numbers are others' now),
	// every box's cached fragment with them, without a walk of the boxes
	public static function forgetFragments()
		epoch++;

	static var epoch = 0;

	// (the same of each layout the cache keeps, by its fragment)
	@:allow(helder.engine.ui.flow) var escapesAt(get, never):haxe.ds.IntMap<Array<helder.engine.ui.flow.Positioned>>;

	inline function get_escapesAt():haxe.ds.IntMap<Array<helder.engine.ui.flow.Positioned>>
		return laid().escapesAt ??= new haxe.ds.IntMap();

	@:allow(helder.engine.ui.flow) inline function escaped(f:Int):Null<Array<helder.engine.ui.flow.Positioned>>
		return state == null || state.escapesAt == null ? null : state.escapesAt.get(f);

	inline function get_escapes():Null<Array<helder.engine.ui.flow.Positioned>>
		return state == null ? null : state.escapes;

	inline function set_escapes(v:Null<Array<helder.engine.ui.flow.Positioned>>):Null<Array<helder.engine.ui.flow.Positioned>>
		return state == null && v == null ? v : laid().escapes = v;

	inline function get_clamp():Int
		return state == null ? 0 : state.clamp;

	inline function set_clamp(v:Int):Int
		return laid().clamp = v;

	inline function get_cut():Null<Box>
		return state == null ? null : state.cut;

	inline function set_cut(v:Null<Box>):Null<Box>
		return laid().cut = v;

	inline function get_spilled():Null<Array<Float>>
		return state == null ? null : state.spilled;

	inline function set_spilled(v:Null<Array<Float>>):Null<Array<Float>>
		return state == null && v == null ? v : laid().spilled = v;

	inline function get_cacheContentW():Float
		return state == null ? Math.NaN : state.cacheContentW;

	inline function set_cacheContentW(v:Float):Float
		return state == null && v != v ? v : laid().cacheContentW = v;

	inline function get_cachePctH():Float
		return state == null ? Math.NaN : state.cachePctH;

	inline function set_cachePctH(v:Float):Float
		return state == null && v != v ? v : laid().cachePctH = v;

	inline function get_minContent():Float
		return state == null ? Math.NaN : state.minContent;

	inline function set_minContent(v:Float):Float
		return state == null && v != v ? v : laid().minContent = v;

	inline function get_maxContent():Float
		return state == null ? Math.NaN : state.maxContent;

	inline function set_maxContent(v:Float):Float
		return state == null && v != v ? v : laid().maxContent = v;

	inline function get_contentMin():Float
		return state == null ? Math.NaN : state.contentMin;

	inline function set_contentMin(v:Float):Float
		return state == null && v != v ? v : laid().contentMin = v;

	inline function get_contentMax():Float
		return state == null ? Math.NaN : state.contentMax;

	inline function set_contentMax(v:Float):Float
		return state == null && v != v ? v : laid().contentMax = v;

	inline function get_inlineCache():Null<Any>
		return state == null ? null : state.inlineCache;

	inline function set_inlineCache(v:Null<Any>):Null<Any>
		return state == null && v == null ? v : laid().inlineCache = v;

	inline function get_lines():Null<helder.engine.ui.flow.BlockText>
		return state == null ? null : state.lines;

	inline function set_lines(v:Null<helder.engine.ui.flow.BlockText>):Null<helder.engine.ui.flow.BlockText>
		return state == null && v == null ? v : laid().lines = v;

	inline function get_marginLeft():Float
		return state == null ? 0 : state.marginLeft;

	inline function set_marginLeft(v:Float):Float
		return state == null && v == 0 ? v : laid().marginLeft = v;

	inline function get_marginRight():Float
		return state == null ? 0 : state.marginRight;

	inline function set_marginRight(v:Float):Float
		return state == null && v == 0 ? v : laid().marginRight = v;

	inline function get_topPositive():Float
		return state == null ? 0 : state.topPositive;

	inline function set_topPositive(v:Float):Float
		return state == null && v == 0 ? v : laid().topPositive = v;

	inline function get_topNegative():Float
		return state == null ? 0 : state.topNegative;

	inline function set_topNegative(v:Float):Float
		return state == null && v == 0 ? v : laid().topNegative = v;

	inline function get_bottomPositive():Float
		return state == null ? 0 : state.bottomPositive;

	inline function set_bottomPositive(v:Float):Float
		return state == null && v == 0 ? v : laid().bottomPositive = v;

	inline function get_bottomNegative():Float
		return state == null ? 0 : state.bottomNegative;

	inline function set_bottomNegative(v:Float):Float
		return state == null && v == 0 ? v : laid().bottomNegative = v;

	inline function get_through():Bool
		return state == null ? false : state.through;

	inline function set_through(v:Bool):Bool
		return state == null && !v ? v : laid().through = v;

	@:allow(helder.engine.ui.box) function restyle(s:BoxStyle)
		style = s;

	public function append(child:Box) {
		child.parent = this;
		if (last == null) first = child else last.next = child;
		last = child;
	}

	// child before another of its children (null: last)
	public function insert(child:Box, before:Null<Box>) {
		if (before == null) {
			append(child);
			return;
		}
		child.parent = this;
		child.next = before;
		if (first == before) first = child else {
			var k = first;
			while (k.next != before) k = k.next;
			k.next = child;
		}
	}

	// child after another of its children
	public function insertAfter(child:Box, after:Box) {
		child.parent = this;
		child.next = after.next;
		after.next = child;
		if (last == after) last = child;
	}

	// it out of its parent
	public function remove() {
		var p = parent;
		if (p == null) return;
		var prev:Null<Box> = null, k = p.first;
		while (k != this) {
			prev = k;
			k = k.next;
		}
		if (prev == null) p.first = next else prev.next = next;
		if (p.last == this) p.last = prev;
		parent = null;
		next = null;
	}

	public var anonymous(get, never):Bool;

	inline function get_anonymous():Bool
		return source == null && pseudo == null && flags & MADE == 0;

	public var blockLevel(get, never):Bool;

	function get_blockLevel():Bool
		return switch kind {
			case Block | BlockReplaced: true;
			case Container: style.outer == BoxStyle.BLOCK && style.inner != BoxStyle.TABLE_PART;
			case TableWrapper: style.outer == BoxStyle.BLOCK;
			case _: false;
		}

	// out of flow (§9.3): a float, or absolutely positioned (a text run's and an inline box's style is
	// their element's, never theirs: floats and absolute positioning make blocks)
	public var floating(get, never):Bool;

	inline function get_floating():Bool
		return kind != Text && kind != Inline && kind != Break && style.floating;

	public var absolute(get, never):Bool;

	inline function get_absolute():Bool
		return kind != Text && kind != Inline && kind != Break && style.absolute;

	// a block container (CSS 2.1 §9.2.1): its contents are blocks or lines
	public var container(get, never):Bool;

	function get_container():Bool
		return kind == Block || kind == InlineBlock || kind == Container;

	// (the root's filter is all of the canvas's: no containing block, Filter Effects 1 §5)
	public inline function containsFixed():Bool
		return style.fixedContainingBlock || style.filtered && parent != null;

	public function children():Array<Box> {
		var out = [];
		var c = first;
		while (c != null) {
			out.push(c);
			c = c.next;
		}
		return out;
	}

	public function toString():String {
		var name = pseudo != null ? '::$pseudo' : "";
		if (kind == Text) name += ' "${text}"';
		return '$kind$name';
	}
}

private class BoxExtra {
	public var pseudo:Null<String> = null;
	public var lang:Null<String> = null;
	public var colSpan = -1;
	public var rowSpan = -1;
	public var span = -1;
	public var fill = "";
	public var context:Null<FormattingContext> = null;
	public var image:Null<Bitmap> = null;
	public var svg:Null<helder.engine.ui.svg.Svg> = null;
	public var content:Null<ReplacedContent> = null;
	public var table:Null<TableGrid> = null;
	public var frameset:Null<{}> = null;
	public var cellBorders:Null<Array<Float>> = null;
	public var firstLineColor = 0;
	public var firstLine:Null<BoxStyle> = null;
	public var splitInlines:Null<Array<Box>> = null;

	public function new() {}

	public function reset() {
		pseudo = null;
		lang = null;
		colSpan = -1;
		rowSpan = -1;
		span = -1;
		fill = "";
		context = null;
		image = null;
		svg = null;
		if (content != null) {
			content.shown = null;
			content.sized = null;
			content = null;
		}
		table = null;
		frameset = null;
		cellBorders = null;
		firstLineColor = 0;
		firstLine = null;
		splitInlines = null;
	}
}

private class BoxState {
	public var cacheWidth = Math.NaN;
	public var cacheHeight = Math.NaN;
	public var cacheFixedHeight = Math.NaN;
	public var cacheIgnore = false;
	public var cacheMore:Null<Array<Float>> = null;
	public var epoch = 0;
	public var cacheFragment = -1;
	public var cacheContentW = Math.NaN;
	public var cachePctH = Math.NaN;
	public var escapes:Null<Array<helder.engine.ui.flow.Positioned>> = null;
	public var escapesAt:Null<haxe.ds.IntMap<Array<helder.engine.ui.flow.Positioned>>> = null;
	public var spilled:Null<Array<Float>> = null;
	public var clamp = 0;
	public var cut:Null<Box> = null;
	public var minContent = Math.NaN;
	public var maxContent = Math.NaN;
	public var contentMin = Math.NaN;
	public var contentMax = Math.NaN;
	public var inlineCache:Null<Any> = null;
	public var lines:Null<helder.engine.ui.flow.BlockText> = null;
	public var marginLeft = 0.0;
	public var marginRight = 0.0;
	public var topPositive = 0.0;
	public var topNegative = 0.0;
	public var bottomPositive = 0.0;
	public var bottomNegative = 0.0;
	public var through = false;

	public function new() {}

	public function reset() {
		cacheWidth = Math.NaN;
		cacheHeight = Math.NaN;
		cacheFixedHeight = Math.NaN;
		cacheIgnore = false;
		cacheMore = null;
		epoch = 0;
		cacheFragment = -1;
		cacheContentW = Math.NaN;
		cachePctH = Math.NaN;
		escapes = null;
		escapesAt = null;
		spilled = null;
		clamp = 0;
		cut = null;
		minContent = Math.NaN;
		maxContent = Math.NaN;
		contentMin = Math.NaN;
		contentMax = Math.NaN;
		inlineCache = null;
		lines = null;
		marginLeft = 0.0;
		marginRight = 0.0;
		topPositive = 0.0;
		topNegative = 0.0;
		bottomPositive = 0.0;
		bottomNegative = 0.0;
		through = false;
	}
}
