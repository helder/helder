package helder.engine.ui.box;

import helder.core.Color;

import helder.core.css.CssColors;
import helder.engine.css.CssContain;
import helder.engine.css.CssDisplay;
import helder.engine.css.CssProperties;
import helder.engine.css.CssResolver;
import helder.engine.css.CssShorthands;
import helder.engine.css.CssTerm;
import helder.engine.ui.box.BoxStyle.BackgroundParts;
import helder.engine.ui.box.BoxStyle.BoxShadow;
import helder.engine.ui.box.Len;
import helder.engine.ui.box.Len.Lens;

using StringTools;

// A box's style read from CSS's computed values (each property's terms):
// the one mapping of CSS to what layout and paint read, its parts each
// read when first asked, the properties' interplay with them (a border's
// width under a none style, overflow on a table's rows, what stacks). The
// cascade's computed style is one source (CssBoxStyle, typed reads where
// helder.engine.css keeps them), a closed world's compiled values another
// (CompiledBoxStyle). An anonymous box's style is its parent's inherited
// values and the initial ones (CSS 2.1 §9.2.1.1).
class ComputedBoxStyle extends BoxStyle {
	// (a property's computed terms, the element's own: its source's)
	function value(id:Int):Array<CssTerm>
		return [];

	// (font-size in px, line-height's in px: null for normal without fonts)
	function fontSizePx():Float
		return 16;

	function lineHeightPx():Null<Float>
		return null;

	// (display, and display before blockification)
	function displayValue():CssDisplay
		return @:privateAccess CssDisplay.of(terms("display"));

	function originalDisplayValue():CssDisplay
		return displayValue().original;

	public function terms(p:String):Array<CssTerm> {
		var id = idOf(p);
		if (id < 0) return [];
		if (anonymous && !CssProperties.inherits(cast id)) return CssShorthands.initialTerms(p) ?? [];
		return value(id);
	}

	// (names to ids, once each; -1: not a property in scope)
	static final ids = new Map<String, Int>();

	static function idOf(p:String):Int {
		var id = ids.get(p);
		if (id == null) {
			var found = CssProperties.of(p);
			ids.set(p, id = found == null ? -1 : (cast found : Int));
		}
		return id;
	}

	// (the typed reads where the value is the element's own; an anonymous box's reset ones are initial)
	inline function typed(p:String):Bool
		return !anonymous || CssProperties.inherits(cast idOf(p));

	public function keyword(p:String):String
		return switch terms(p) {
			case [Keyword(k)] | [Ident(k)]: k;
			case [Part(_, [Keyword(k)])]: k;
			case _: "";
		}

	// (a value of keywords as written: "safe center"; no printer linked)
	static function words(t:Array<CssTerm>):String
		return [for (x in t) switch x {
			case Keyword(k) | Ident(k): k;
			case Part(_, inner): words(inner);
			case _: continue;
		}].join(" ");

	public function px(p:String):Float
		return !typed(p) ? 0 : switch len(p) {
			case Px(v): v;
			case _: 0;
		}

	// (letter- or word-spacing: a percentage of the font's size, Text 4 §8.1)
	function spacing(p:String, size:Float):Float
		return switch len(p) {
			case Percent(v): v * size / 100;
			case Calc(n): nanTo(Lens.resolve(Calc(n), size, 0), 0);
			case Px(v): v;
			case _: 0;
		}

	static inline function nanTo(v:Float, d:Float):Float
		return Math.isNaN(v) ? d : v;

	// (a border's or outline's used width under a none or hidden style: 0,
	// Borders 4 §4.3; its computed one, helder.engine.css's, is as written)
	function unstyled(p:String):Bool {
		var style = switch p {
			case "border-top-width": "border-top-style";
			case "border-right-width": "border-right-style";
			case "border-bottom-width": "border-bottom-style";
			case "border-left-width": "border-left-style";
			case "outline-width": "outline-style";
			case "column-rule-width": "column-rule-style";
			case _: return false;
		}
		var k = keyword(style);
		return k == "none" || k == "hidden" && p != "outline-width";
	}

	// (a length from terms, a font-relative unit resolved)
	function termLen(t:Array<CssTerm>):Len
		return switch BoxRare.toLen(t) {
			case Px(v):
				var unit = "px";
				for (x in t) switch x {
					case Dimension(_, u): unit = u;
					case _:
				}
				unit == "px" ? Px(v) : Px(unitPx(v, unit));
			case l: l;
		}

	// (a length in a font's unit helder.engine.css leaves to layout: ex and ch as half an em, cap and ic
	// as 0.7 and 1, until the fonts' own metrics come here)
	function unitPx(value:Float, unit:String):Float {
		var em = fontSizePx();
		return value * switch unit {
			case "ex" | "ch": em / 2;
			case "cap": em * 0.7;
			case "ic" | "em": em;
			case "lh": lineHeightPx() ?? em * 1.2;
			case _: 0;
		}
	}

	public function len(p:String):Len {
		if (unstyled(p)) return Px(0);
		return termLen(terms(p));
	}

	public function number(p:String, fallback = 0.0):Float
		return switch terms(p) {
			case [Number(v, _)]: v;
			case _: fallback;
		}

	// The colour as 0xAARRGGBB; currentcolor is the color property's.
	public function color(p:String):Int {
		if (!typed(p)) return 0;
		return switch terms(p) {
			case [Color(c)]: BoxStyle.argb(c, p == "color" ? 0xFF000000 : color("color"));
			case _: 0;
		}
	}

	// (an @font-feature-values name's values for its fonts: TextTerms; none here)
	public function featureValues(type:String, name:String):Null<Array<Int>>
		return null;

	// ---- the parts, read from it

	override function get_objectFit():String
		return anonymous ? "fill" : keyword("object-fit");

	override function readDisplay() {
		if (anonymous) return;
		var d = displayValue();
		originalOuter = originalDisplayValue().outer == Inline ? BoxStyle.INLINE : BoxStyle.BLOCK;
		switch d.outer {
			case None: displayNone = true;
			case Contents: displayContents = true;
			case Inline: displayOuter = BoxStyle.INLINE;
			case _: displayOuter = BoxStyle.BLOCK;
		}
		displayList = d.listItem;
		displayInner = switch d.inner {
			case FlowRoot: BoxStyle.FLOW_ROOT;
			case Table: BoxStyle.TABLE;
			case Flex: BoxStyle.FLEX;
			case Grid | GridLanes: BoxStyle.GRID;
			case TableRowGroup | TableHeaderGroup | TableFooterGroup | TableRow | TableCell | TableColumnGroup | TableColumn | TableCaption: BoxStyle.TABLE_PART;
			case _: BoxStyle.FLOW;
		}
		displayPart = switch d.inner {
			case TableRowGroup: BoxStyle.ROW_GROUP;
			case TableHeaderGroup: BoxStyle.HEADER_GROUP;
			case TableFooterGroup: BoxStyle.FOOTER_GROUP;
			case TableRow: BoxStyle.ROW;
			case TableCell: BoxStyle.CELL;
			case TableColumnGroup: BoxStyle.COLUMN_GROUP;
			case TableColumn: BoxStyle.COLUMN;
			case TableCaption: BoxStyle.CAPTION;
			case _: 0;
		}
		if (d.outer == Internal && displayInner != BoxStyle.TABLE_PART) displayOuter = BoxStyle.BLOCK;
	}

	override function readModel() {
		// (an anonymous box's are all initial: none, zero, auto)
		if (anonymous) {
			for (_ in 0...4) {
				margin.push(Px(0));
				padding.push(Px(0));
				border.push(0);
			}
			return;
		}
		for (k in 0...SIDES.length) {
			margin.push(len(SIDE_NAMES[k]));
			padding.push(len(SIDE_NAMES[4 + k]));
			border.push(px(SIDE_NAMES[8 + k]));
		}
		width = len("width");
		height = len("height");
		minWidth = len("min-width");
		minHeight = len("min-height");
		maxWidth = len("max-width");
		maxHeight = len("max-height");
		borderBox = keyword("box-sizing") == "border-box";
		readRatio(terms("aspect-ratio"));
	}

	function readRatio(terms:Array<CssTerm>) {
		var a = Math.NaN, b = 1.0, over = false;
		for (t in terms) switch t {
			case Number(v, _):
				if (over) b = v else a = v;
			case Delim("/"):
				over = true;
			case Part(_, inner):
				readRatio(inner);
				return;
			case _:
		}
		if (Math.isNaN(a)) return;
		ratioAuto = terms[0].match(Keyword("auto")) || terms[terms.length - 1].match(Keyword("auto"));
		var r = a / b;
		if (r > 0 && Math.isFinite(r)) ratio = r;
	}

	override function readText():helder.engine.ui.flow.InlineBasicStyle {
		var t = new helder.engine.ui.flow.InlineBasicStyle();
		t.families = familiesOf(terms("font-family"));
		t.size = fontSizePx();
		t.weight = Std.int(number("font-weight", 400));
		var fs = terms("font-style");
		t.style = switch keyword("font-style") {
			case "italic": Italic;
			case "oblique": Oblique;
			case _: switch fs {
					case [Keyword("oblique"), _]: Oblique;
					case _: Normal;
				}
		}
		t.angle = switch fs {
			case [Keyword("oblique"), Dimension(v, "deg")]: v;
			case [Keyword("oblique"), Dimension(v, "turn")]: v * 360;
			case [Keyword("oblique"), Dimension(v, "rad")]: v * 180 / Math.PI;
			case [Keyword("oblique"), Dimension(v, "grad")]: v * 0.9;
			case _: 14;
		}
		t.stretch = switch terms("font-width") {
			case [Percentage(p)]: p;
			case [Keyword(k)]: helder.engine.text.FontFaces.FontFaceDescriptors.STRETCH.get(k) ?? 100;
			case _: 100;
		}
		var synthesis = 0;
		if (keyword("font-synthesis-weight") != "none") synthesis |= helder.engine.ui.flow.InlineValues.InlineSynthesis.Weight;
		if (keyword("font-synthesis-small-caps") != "none") synthesis |= helder.engine.ui.flow.InlineValues.InlineSynthesis.SmallCaps;
		switch keyword("font-synthesis-style") {
			case "none":
			case "oblique-only": synthesis |= helder.engine.ui.flow.InlineValues.InlineSynthesis.Oblique;
			case _: synthesis |= helder.engine.ui.flow.InlineValues.InlineSynthesis.Style | helder.engine.ui.flow.InlineValues.InlineSynthesis.Oblique;
		}
		t.synthesis = synthesis;
		t.opticalSizing = keyword("font-optical-sizing") != "none";
		t.sizeAdjust = TextTerms.sizeAdjust(terms("font-size-adjust"));
		t.variations = TextTerms.variations(terms("font-variation-settings"));
		t.features = TextTerms.features(this);
		t.kerning = switch keyword("font-kerning") {
			case "normal": Normal;
			case "none": None;
			case _: Auto;
		}
		t.ligatures = TextTerms.ligatures(terms("font-variant-ligatures"));
		t.emoji = switch keyword("font-variant-emoji") {
			case "text": Text;
			case "emoji": Emoji;
			case "unicode": Unicode;
			case _: Normal;
		}
		t.colour = color("color");
		t.height = switch terms("line-height") {
			case [Dimension(v, "px")]: v;
			case [Number(n, _)]: n * t.size;
			case [Percentage(p)]: p * t.size / 100;
			case _: Math.NaN;
		}
		t.letters = spacing("letter-spacing", t.size);
		t.words = spacing("word-spacing", t.size);
		t.transform = TextTerms.transform(terms("text-transform"));
		t.collapse = switch keyword("white-space-collapse") {
			case "discard": Discard;
			case "preserve": Preserve;
			case "preserve-breaks": PreserveBreaks;
			case "preserve-spaces": PreserveSpaces;
			case "break-spaces": BreakSpaces;
			case _: Collapse;
		}
		t.wrap = keyword("text-wrap-mode") == "nowrap" ? NoWrap : Wrap;
		t.tab = switch terms("tab-size") {
			case [Number(n, _)]: n;
			case [Dimension(v, _)]: -v;
			case _: 8;
		}
		t.breakWord = switch keyword("word-break") {
			case "break-all": BreakAll;
			case "keep-all": KeepAll;
			case "break-word": BreakWord;
			case _: Normal;
		}
		t.overflow = switch keyword("overflow-wrap") {
			case "break-word": BreakWord;
			case "anywhere": Anywhere;
			case _: Normal;
		}
		t.breakLine = switch keyword("line-break") {
			case "loose": Loose;
			case "normal": Normal;
			case "strict": Strict;
			case "anywhere": Anywhere;
			case _: Auto;
		}
		t.hyphen = switch keyword("hyphens") {
			case "none": None;
			case "auto": Auto;
			case _: Manual;
		}
		t.dir = rtl ? Rtl : Ltr;
		t.bidi = switch keyword("unicode-bidi") {
			case "embed": Embed;
			case "isolate": Isolate;
			case "bidi-override": BidiOverride;
			case "isolate-override": IsolateOverride;
			case "plaintext": Plaintext;
			case _: Normal;
		}
		var align = keyword("text-align-all");
		t.align = TextTerms.align(align, Start);
		t.balance = keyword("text-wrap-style") == "balance";
		t.legacy = switch align {
			case "-webkit-left": helder.engine.ui.flow.InlineBasicStyle.LEGACY_LEFT;
			case "-webkit-right": helder.engine.ui.flow.InlineBasicStyle.LEGACY_RIGHT;
			case "-webkit-center": helder.engine.ui.flow.InlineBasicStyle.LEGACY_CENTER;
			case _: 0;
		}
		t.alignLast = TextTerms.align(keyword("text-align-last"), Auto);
		t.justify = switch keyword("text-justify") {
			case "none": None;
			case "inter-word": InterWord;
			case "inter-character": InterCharacter;
			case _: Auto;
		}
		indentLen = len("text-indent");
		var ti = terms("text-indent");
		t.indentEachLine = ti.contains(Keyword("each-line"));
		t.indentHanging = ti.contains(Keyword("hanging"));
		var to = terms("text-overflow");
		t.textOverflowEnd = to.length > 0 && to[to.length - 1].match(Keyword("ellipsis")) ? Ellipsis : Clip;
		// (-webkit-line-clamp: in a vertical -webkit-box alone, a block container then)
		t.clamp = switch terms("max-lines") {
			case [Number(n, _)] if (keyword("continue") == "collapse" || keyword("continue") == "-webkit-legacy" && displayValue().inner != Flex
				&& CssResolver.legacyBox(originalDisplayValue().terms)): Std.int(n);
			case _: 0;
		}
		var va = verticalAlign();
		t.vertical = TextTerms.vertical(va.kind);
		t.shift = va.kind == "percent" ? va.shift / 100 : va.shift;
		t.decoration = TextTerms.decoration(terms("text-decoration-line"));
		t.decorationStyle = switch keyword("text-decoration-style") {
			case "double": Double;
			case "dotted": Dotted;
			case "dashed": Dashed;
			case "wavy": Wavy;
			case _: Solid;
		}
		t.decorationColour = switch terms("text-decoration-color") {
			case [Color(c)]: BoxStyle.argb(c, t.colour);
			case _: t.colour;
		}
		t.decorationThickness = switch terms("text-decoration-thickness") {
			case [Dimension(v, _)]: v;
			case [Percentage(p)]: p * t.size / 100;
			case _: Math.NaN;
		}
		return t;
	}

	override function readPaint() {
		paintRead = true;
		bgColor = color("background-color");
		var bgImg = terms("background-image");
		if (bgImg.length > 0 && !(bgImg.length == 1 && bgImg[0].match(Keyword("none")))) {
			var images = BackgroundParts.split(bgImg);
			if (!(images.length == 1 && (images[0].length == 0 || images[0][0].match(Keyword("none"))))) {
				bgParts = new BackgroundParts(images, split(terms("background-clip")), split(terms("background-origin")), split(terms("background-size")),
					split(terms("background-repeat")), split(terms("background-position-x")), split(terms("background-position-y")), split(terms("background-attachment")));
				var clips = bgParts.clips;
				bgClip = switch clips[(images.length - 1) % clips.length] {
					case [Keyword(k)]: k;
					case _: "border-box";
				}
			} else {
				var clip = keyword("background-clip");
				bgClip = clip == "" ? "border-box" : clip;
			}
		} else {
			var clip = keyword("background-clip");
			bgClip = clip == "" ? "border-box" : clip;
		}
		var c0 = terms(CORNER_PROPS[0]), c1 = terms(CORNER_PROPS[1]), c2 = terms(CORNER_PROPS[2]), c3 = terms(CORNER_PROPS[3]);
		if (nonZeroCorner(c0) || nonZeroCorner(c1) || nonZeroCorner(c2) || nonZeroCorner(c3)) {
			var r:Array<CssTerm> = [];
			pushCorner(r, c0);
			pushCorner(r, c1);
			pushCorner(r, c2);
			pushCorner(r, c3);
			radiusTerms = r;
		}
		for (k in 0...4) {
			var st = keyword(SIDE_NAMES[12 + k]);
			sideStyles.push(st);
			sideColors.push(st == "none" || st == "hidden" || st == "" ? 0 : color(SIDE_NAMES[16 + k]));
		}
		var shadow = terms("box-shadow");
		if (shadow.length > 0 && !shadow[0].match(Keyword("none"))) {
			var list = [], current = color("color");
			var one = new BoxShadow();
			list.push(one);
			for (t in shadow) switch t {
				case Delim(","):
					one = new BoxShadow();
					list.push(one);
				case Color(c): one.color = BoxStyle.argb(c, current);
				case Keyword("inset"): one.inset = true;
				case Dimension(v, _): one.lengths.push(v);
				case _:
			}
			for (o in list) {
				if (o.color == -1) o.color = current;
				while (o.lengths.length < 4) o.lengths.push(0);
			}
			shadowList = list;
		}
		outlineStyleValue = keyword("outline-style");
		if (outlineStyleValue != "none" && outlineStyleValue != "") {
			outlineWidthValue = px("outline-width");
			outlineOffsetValue = px("outline-offset");
			outlineColorValue = switch terms("outline-color") {
				case [Keyword("auto" | "invert")]: color("color");
				case _: color("outline-color");
			}
		}
	}

	static inline function nonZeroCorner(t:Array<CssTerm>):Bool {
		return switch t {
			case [a, b]: !zero(a) || !zero(b);
			case [a]: !zero(a);
			case _: false;
		}
	}

	static inline function pushCorner(r:Array<CssTerm>, t:Array<CssTerm>) {
		switch t {
			case [a, b]:
				r.push(a);
				r.push(b);
			case [a]:
				r.push(a);
				r.push(a);
			case _:
				r.push(ZERO_TERM);
				r.push(ZERO_TERM);
		}
	}

	static final ZERO_TERM = CssTerm.Number(0, true);
	static final CORNER_PROPS = ["border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius"];

	static function zero(t:CssTerm):Bool
		return switch t {
			case Dimension(v, _) | Number(v, _) | Percentage(v): v == 0;
			case _: false;
		}

	static final CORNERS = "top-left top-right bottom-right bottom-left".split(" ");

	static function split(t:Array<CssTerm>):Array<Array<CssTerm>>
		return BackgroundParts.split(t);

	override function readLayout() {
		layoutRead = true;
		orderValue = Std.int(number("order", 0));
		growValue = number("flex-grow", 0);
		shrinkValue = number("flex-shrink", 1);
		basisWord = keyword("flex-basis");
		basisValue = len("flex-basis");
		directionValue = keyword("flex-direction");
		if (CssResolver.legacyBox(terms("display"))) directionValue = keyword("-webkit-box-orient") == "vertical" || keyword("-webkit-box-orient") == "block-axis" ? "column" : "row";
		wrapValue = keyword("flex-wrap");
		for (p in ALIGNS) {
			var k = keyword(p);
			aligns.push(k == "" ? words(terms(p)) : k);
		}
		rowGapValue = keyword("row-gap") == "normal" ? Len.Auto : len("row-gap");
		columnGapValue = keyword("column-gap") == "normal" ? Len.Auto : len("column-gap");
		for (s in SIDES) insets.push(len(s));
		floatValue = keyword("float");
		clearValue = keyword("clear");
	}

	static final ALIGNS = "justify-content align-content align-items align-self justify-items justify-self".split(" ");

	static final SIDES = "top right bottom left".split(" ");
	// (the sides' properties' names, made once: each style reads them)
	// (margin, padding, border width, style and colour, each side's, in that order: four each)
	static final SIDE_NAMES = ("margin-top margin-right margin-bottom margin-left padding-top padding-right padding-bottom padding-left "
		+ "border-top-width border-right-width border-bottom-width border-left-width border-top-style border-right-style "
		+ "border-bottom-style border-left-style border-top-color border-right-color border-bottom-color border-left-color").split(" ");

	// (the root's, or the body's: its overflow is the viewport's, its own visible, Overflow 3 §3.3)
	@:allow(helder.engine.ui.box) var propagated = false;

	// (translate, rotate, then scale before transform's own, Transforms 2 §5: one list)
	function transforms():Array<CssTerm> {
		var own = terms("transform");
		if (keyword("translate") == "none" && keyword("rotate") == "none" && keyword("scale") == "none") return own;
		var out:Array<CssTerm> = [], t = terms("translate"), r = terms("rotate"), k = terms("scale");
		if (keyword("translate") != "none" && t.length > 0) out.push(Func("translate", t.slice(0, 2)));
		// (an angle, about z: its axis z or 0 0 n; another axis' needs depth)
		if (keyword("rotate") != "none" && r.length > 0) {
			var flat = switch r {
				case [_] | [_, Keyword("z")] | [Keyword("z"), _]: true;
				case [Number(0, _), Number(0, _), Number(_, _), _]: true;
				case _: false;
			}
			if (flat) for (x in r) if (x.match(Dimension(_, _) | Calc(_, _, _))) out.push(Func("rotate", [x]));
		}
		if (keyword("scale") != "none" && k.length > 0) out.push(Func("scale", [for (x in k.slice(0, 2)) switch x {
			case Percentage(p): Number(p / 100, false);
			case _: x;
		}]));
		for (x in own) if (!x.match(Keyword("none"))) out.push(x);
		return out;
	}

	override function readTraits():Int {
		positionWord = keyword("position");
		var f = keyword("float"), x = keyword("overflow-x"), y = keyword("overflow-y"), v = keyword("visibility"), c = keyword("white-space-collapse");
		// (overflow does not apply to a table's rows, row groups, columns and column groups, CSS 2.1 §11.1.1)
		switch keyword("display") {
			case "table-row" | "table-row-group" | "table-header-group" | "table-footer-group" | "table-column" | "table-column-group":
				x = y = "visible";
			case _:
		}
		if (propagated) x = y = "visible";
		overflowXWord = x;
		overflowYWord = y;
		var positioned = positionWord != "static" && positionWord != "";
		var moved = !anonymous && !(keyword("transform") == "none" && keyword("translate") == "none" && keyword("rotate") == "none" && keyword("scale") == "none");
		// (paint containment clips as overflow does, to the padding box, Contain 2 §3.4)
		var t = (f == "left" || f == "right" ? BoxStyle.FLOATING : 0)
			| ((x != "visible" && x != "") || (y != "visible" && y != "") || containment.has(Paint) ? BoxStyle.CLIPS : 0)
			| (keyword("direction") == "rtl" ? BoxStyle.RTL : 0) | (v != "hidden" && v != "collapse" ? BoxStyle.VISIBLE : 0)
			| (c == "collapse" || c == "" ? BoxStyle.COLLAPSE : 0) | (c != "collapse" ? BoxStyle.BREAKS : 0)
			| (keyword("text-wrap-mode") != "nowrap" ? BoxStyle.WRAPS : 0)
			| (x == "auto" || x == "scroll" || y == "auto" || y == "scroll" ? BoxStyle.SCROLLS : 0) | (x == "hidden" || y == "hidden" ? BoxStyle.HIDDEN_OVERFLOW : 0)
			| (moved ? BoxStyle.MOVED : 0) | (!anonymous && keyword("content-visibility") == "hidden" ? BoxStyle.CONTENT_HIDDEN : 0);
		var mbm = anonymous ? "" : keyword("mix-blend-mode");
		var blend = !anonymous && mbm != "normal" && mbm != "";
		var iso = !anonymous && keyword("isolation") == "isolate";
		var bdf = anonymous ? null : terms("backdrop-filter");
		var bd = bdf != null && bdf.length > 0 && !(bdf.length == 1 && bdf[0].match(Keyword("none")));
		var fl = !anonymous && keyword("filter") != "none";
		var mc = !anonymous && (keyword("column-count") != "auto" || keyword("column-width") != "auto");
		var an = anonymous ? null : terms("anchor-name");
		var anc = an != null && an.length > 0 && !(an.length == 1 && an[0].match(Keyword("none")));
		var spanAll = !anonymous && keyword("column-span") == "all";
		var usesAnc = !anonymous && hasAnchorFunc();
		var stacks = positioned && zIndex() != null || opacity < 1 || moved
			|| positionWord == "fixed" || containment.stacking || iso || blend || bd || fl;
		// (Masking 1 §5, §7.1: a stacking context)
		var shaped = !anonymous && (keyword("clip-path") != "none" || !imageless(terms("mask-image")));
		return t | (stacks || shaped ? BoxStyle.STACKS : 0) | (shaped ? BoxStyle.SHAPED : 0)
			| (blend ? BoxStyle.BLENDS : 0) | (bd ? BoxStyle.BACKDROP : 0)
			| (mc ? BoxStyle.MULTICOL : 0) | (iso ? BoxStyle.ISOLATED : 0)
			| (anc ? BoxStyle.ANCHORED : 0) | (spanAll ? BoxStyle.SPAN_ALL : 0)
			| (usesAnc ? BoxStyle.USES_ANCHOR : 0) | (fl ? BoxStyle.FILTERED : 0);
	}

	function hasAnchorFunc():Bool {
		for (p in ANCHOR_PROPS) if (containsAnchor(terms(p))) return true;
		return false;
	}

	static final ANCHOR_PROPS = "top right bottom left width height min-width min-height max-width max-height".split(" ");

	static function containsAnchor(ts:Array<CssTerm>):Bool {
		for (t in ts) switch t {
			case Func("anchor" | "anchor-size", _): return true;
			case Part(_, inner): if (containsAnchor(inner)) return true;
			case _:
		}
		return false;
	}

	// (a list of images, none of them one)
	static function imageless(t:Array<CssTerm>):Bool {
		for (x in t) if (!x.match(Keyword("none") | Delim(","))) return false;
		return true;
	}

	override public function clipPath():Array<CssTerm>
		return terms("clip-path");

	var maskRead = false;
	var maskParts:Null<helder.engine.ui.box.ClipMasks.MaskParts> = null;

	override public function masks():Null<helder.engine.ui.box.ClipMasks.MaskParts> {
		if (!shaped) return null;
		// (read once: asked of each masked box in view, each paint)
		if (maskRead) return maskParts;
		maskRead = true;
		maskParts = null;
		if (imageless(terms("mask-image"))) return null;
		inline function list(p:String)
			return BackgroundParts.split(terms(p));
		return maskParts = new helder.engine.ui.box.ClipMasks.MaskParts(new BackgroundParts(list("mask-image"), list("mask-clip"), list("mask-origin"), list("mask-size"),
			list("mask-repeat"), list("mask-position-x"), list("mask-position-y"), [[Keyword("scroll")]]), list("mask-composite"), list("mask-mode"));
	}

	override function readOpacity():Float
		return number("opacity", 1);

	override function readContainment():Int
		return anonymous ? 0 : @:privateAccess CssContain.of(terms("contain"), keyword("content-visibility"), displayValue(), false, terms("container-type"));

	override function readAlign():{kind:String, shift:Float} {
		switch terms("baseline-shift") {
			case [Keyword(k)] if (k != "baseline"): return {kind: k == "center" ? "middle" : k, shift: 0};
			case [Dimension(v, _)] if (v != 0): return {kind: "length", shift: v};
			case [Percentage(p)] if (p != 0): return {kind: "percent", shift: p};
			// (a percentage in it of the line height)
			case [Calc(_, _, _)]: return {kind: "length", shift: Lens.resolve(len("baseline-shift"), lineHeightPx() ?? fontSizePx() * 1.2, 0)};
			case _:
		}
		return switch keyword("alignment-baseline") {
			case "middle" | "central": {kind: "middle", shift: 0};
			case "text-top" | "text-before-edge": {kind: "text-top", shift: 0};
			case "text-bottom" | "text-after-edge": {kind: "text-bottom", shift: 0};
			case _: {kind: "baseline", shift: 0};
		}
	}

	override public function widthKeyword():String
		return rareRead != null ? rareRead.widthKeyword : keyword("width");

	override public function heightKeyword():String
		return rareRead != null ? rareRead.heightKeyword : keyword("height");

	override public function zIndex():Null<Int> {
		if (rareRead != null) return rareRead.zIndex;
		return switch terms("z-index") {
			case [Number(v, _)]: Std.int(v);
			case _: null;
		}
	}

	override public function hasClip():Bool {
		if (rareRead != null) return rareRead.clip != null;
		var ct = terms("clip");
		return ct.length == 1 && ct[0].match(Func("rect", [_, Delim(","), _, Delim(","), _, Delim(","), _]));
	}

	override public function pointerEventsNone():Bool
		return rareRead != null ? rareRead.pointerEvents == "none" : keyword("pointer-events") == "none";

	override public function fromFont():Bool {
		if (rareRead != null) return rareRead.fromFont;
		return switch terms("text-decoration-thickness") {
			case [Keyword("from-font")]: true;
			case _: false;
		}
	}

	override function readRare():BoxRare {
		var r = new BoxRare();
		r.widthKeyword = keyword("width");
		r.heightKeyword = keyword("height");
		r.clip = switch terms("clip") {
			case [Func("rect", [top, Delim(","), right, Delim(","), bottom, Delim(","), left])]: [termLen([top]), termLen([right]), termLen([bottom]), termLen([left])];
			case _: null;
		}
		r.zIndex = switch terms("z-index") {
			case [Number(v, _)]: Std.int(v);
			case _: null;
		}
		function size(p:String):Float {
			for (t in terms(p)) switch t {
				case Dimension(v, _): return v;
				case Number(v, _): return v;
				case _:
			}
			return 0;
		}
		r.intrinsicWidth = size("contain-intrinsic-width");
		r.intrinsicHeight = size("contain-intrinsic-height");
		r.pointerEvents = keyword("pointer-events");
		// (its keywords, read from the terms: serializing links the shorthands' writers)
		var ta = [for (t in terms("touch-action")) switch t {
			case Keyword(k) | Ident(k): k;
			case _: continue;
		}];
		if (ta.length > 0) r.touchAction = ta.join(" ");
		r.visibility = keyword("visibility");
		r.scrollbarWidth = keyword("scrollbar-width");
		r.contentNormal = keyword("content") == "normal";
		r.listStyleType = keyword("list-style-type");
		r.textAlign = keyword("text-align");
		r.boxDecorationBreak = keyword("box-decoration-break");
		r.breakBefore = keyword("break-before");
		r.breakAfter = keyword("break-after");
		r.breakInside = keyword("break-inside");
		r.pageBreakBefore = keyword("page-break-before");
		r.pageBreakAfter = keyword("page-break-after");
		r.pageBreakInside = keyword("page-break-inside");
		r.page = keyword("page");
		r.orphans = number("orphans", 2);
		r.widows = number("widows", 2);
		r.borderCollapse = keyword("border-collapse") == "collapse";
		r.borderSpacing = switch terms("border-spacing") {
			case [Dimension(a, _), Dimension(b, _)]: [a, b];
			case [Dimension(a, _)]: [a, a];
			case _: BoxRare.ZERO_SPACING;
		}
		r.tableLayout = keyword("table-layout");
		r.captionSide = keyword("caption-side");
		r.emptyCells = keyword("empty-cells");
		r.gridTemplateRows = terms("grid-template-rows");
		r.gridTemplateColumns = terms("grid-template-columns");
		r.gridAutoRows = terms("grid-auto-rows");
		r.gridAutoColumns = terms("grid-auto-columns");
		r.gridTemplateAreas = terms("grid-template-areas");
		r.gridAutoFlow = terms("grid-auto-flow");
		r.gridLines = [terms("grid-row-start"), terms("grid-row-end"), terms("grid-column-start"), terms("grid-column-end")];
		r.transform = transforms();
		r.transformOrigin = terms("transform-origin");
		r.fontPalette = terms("font-palette");
		r.fromFont = switch terms("text-decoration-thickness") {
			case [Keyword("from-font")]: true;
			case _: false;
		}
		// anchor positioning
		var an = terms("anchor-name");
		if (an.length > 0 && !an[0].match(Keyword("none"))) {
			var names:Array<String> = [];
			for (t in an) switch t {
				case Ident(n) | Keyword(n) if (n != "none"): names.push(n);
				case _:
			}
			if (names.length > 0) r.anchorNames = names;
		}
		r.positionAnchor = switch terms("position-anchor") {
			case [Ident(n)]: n;
			case _: null;
		}
		var ai:Null<Array<Null<Array<CssTerm>>>> = null;
		for (k in 0...4) {
			var ts = terms(SIDES[k]);
			if (containsAnchor(ts)) {
				if (ai == null) ai = [null, null, null, null];
				ai[k] = ts;
			}
		}
		r.anchorInsets = ai;
		var szProps = ["width", "height", "min-width", "min-height", "max-width", "max-height"];
		var asz:Null<Array<Null<Array<CssTerm>>>> = null;
		for (k in 0...6) {
			var ts = terms(szProps[k]);
			if (containsAnchor(ts)) {
				if (asz == null) asz = [null, null, null, null, null, null];
				asz[k] = ts;
			}
		}
		r.anchorSizes = asz;
		// multi-column
		r.columnCount = switch terms("column-count") {
			case [Number(v, _)] if (v >= 1): Std.int(v);
			case _: 0;
		}
		r.columnWidth = switch terms("column-width") {
			case [Keyword("auto")]: Math.NaN;
			case _:
				var w = px("column-width");
				w >= 0 ? w : Math.NaN;
		}
		r.columnSpanAll = keyword("column-span") == "all";
		r.columnRuleStyle = keyword("column-rule-style");
		if (r.columnRuleStyle != "none" && r.columnRuleStyle != "hidden" && r.columnRuleStyle != "") {
			r.columnRuleWidth = px("column-rule-width");
			r.columnRuleColor = color("column-rule-color");
		}
		// compositing & backdrop-filter
		var mbm = keyword("mix-blend-mode");
		r.mixBlendMode = mbm == "" ? "normal" : mbm;
		var iso = keyword("isolation");
		r.isolation = iso == "" ? "auto" : iso;
		var bdf = terms("backdrop-filter");
		if (bdf.length > 0 && !bdf[0].match(Keyword("none"))) r.backdropFilter = bdf;
		switch terms("filter") {
			case [Func("blur", [Dimension(v, _)])]: r.blur = v;
			case _:
		}
		return r;
	}

	public static function familiesOf(terms:Array<CssTerm>):Array<String> {
		var out = [], word = [];
		for (t in terms) switch t {
			case Delim(","):
				if (word.length > 0) out.push(word.join(" "));
				word = [];
			case Str(v) if (helder.engine.ui.flow.InlineFonts.generic(v)): word.push('"$v"');
			case Ident(v) | Str(v) | Keyword(v) | Raw(v): word.push(v);
			case _:
		}
		if (word.length > 0) out.push(word.join(" "));
		return out;
	}

}
