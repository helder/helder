package helder.ui;

import helder.css.CssCalc.CssCalcNode;
import helder.css.CssTerm;
import helder.ui.box.BoxStyle;
import helder.ui.box.Len;
import helder.ui.Style.Pixels;
import helder.ui.Style.Props;
import helder.ui.Style.Tint;
import helder.ui.flow.InlineBasicStyle;

// A style resolved for a node: in its states, under its parent's text
// part (what it inherits) and in its theme, as the box tree's typed style
// (BoxStyle), once for each of those it meets (a style on a thousand rows
// in one state, parent and theme: one resolve). A view is what helder.ui's
// is (ua/app.css's): a column flex container, relative, border-box sizes,
// flex 0 1 auto; a text a block of inline runs.
class Resolve {
	public static inline var VIEW = 0;
	public static inline var TEXT = 1;
	// (a text in a text: one of its runs, an inline box)
	public static inline var SPAN = 2;
	// an HTML element's, CSS's defaults (CompiledStyles): a block (inline: a
	// phrasing element given no display), its content flow, content-box
	// sizing, static, a flex container's a row
	public static inline var HTML = 3;
	public static inline var HTML_INLINE = 4;
	// (an li's: a block list item, its marker ListCounters')
	public static inline var HTML_LIST = 5;
	// (a control's: inline-block; a table's; a table part's, HTML_PART + BoxStyle's part)
	public static inline var HTML_INLINE_BLOCK = 6;
	public static inline var HTML_TABLE = 7;
	public static inline var HTML_PART = 8;

	// what a change of one resolved style to another takes (Tree's): nothing, a paint, a paint order, a layout
	// (a grid's terms into a box's rare part: Grids.fill, set by Grids.use)
	@:allow(helder.ui) static var grids:Null<(Props, () -> helder.ui.box.BoxRare) -> Void> = null;

	public static inline var NOTHING = 0;
	// (its opacity or transform alone: the compositor's)
	public static inline var COMPOSITE = 5;
	public static inline var PAINT = 1;
	public static inline var ORDER = 2;
	public static inline var LAYOUT = 3;

	// the root's text: app.css's :root, sans-serif 14px, a line 1.25 of it, black, words broken to fit
	public static final root:InlineBasicStyle = {
		var t = new InlineBasicStyle();
		t.families = ["sans-serif"];
		t.size = 14;
		t.height = 14 * 1.25;
		t.colour = 0xFF000000;
		t.overflow = BreakWord;
		t;
	}

	// (each style's resolutions: mask, parent text, theme, kind, the box style, 5 a resolution)
	static final cache = new haxe.ds.ObjectMap<Style, Array<Dynamic>>();
	static var cached = 0;

	// (an axis's overflow keyword: visible where the other clips is auto, CSS Overflow 3 §3.1)
	static function axis(o:Null<Overflow>, clips:Bool):String
		return o == Scroll ? "scroll" : o == Hidden ? "hidden" : clips ? "auto" : "visible";

	public static function of(style:Style, mask:Int, parent:InlineBasicStyle, theme:Theme, kind:Int):BoxStyle {
		// (states it has no variant for change nothing: one resolution for them all; an ancestor's pointerEvents
		// None kept, what it inherits)
		var pass = mask & (Style.PASS | Style.HIDE) << Style.GROUP;
		mask = mask & style.states | pass;
		// (one that reads no token and has no dark variant: the same in every theme)
		if (!style.themed) theme = Theme.base;
		var list = cache.get(style);
		if (list == null) {
			// (bounded as Style's interning is)
			if (cached >= Style.BOUND) {
				cache.clear();
				cached = 0;
			}
			cache.set(style, list = []);
			cached++;
		}
		var k = 0;
		while (k < list.length) {
			if (list[k] == mask && list[k + 1] == parent && list[k + 2] == theme && list[k + 3] == kind) return list[k + 4];
			k += 5;
		}
		var s = make(style.at(mask, theme.dark), parent, theme, kind, pass >> Style.GROUP);
		list.push(mask);
		list.push(parent);
		list.push(theme);
		list.push(kind);
		list.push(s);
		return s;
	}

	// (what a box's style was resolved from, in its states: null for another's)
	public static function propsOf(s:BoxStyle):Null<Props>
		return Std.isOfType(s, Resolved) ? (cast s : Resolved).props : null;

	public static function level(a:BoxStyle, b:BoxStyle):Int {
		if (a == b) return NOTHING;
		var x:Resolved = cast a, y:Resolved = cast b;
		if (x.layoutKey() != y.layoutKey()) return LAYOUT;
		if (x.props.zIndex != y.props.zIndex) return ORDER;
		return samePaint(x, y) ? COMPOSITE : PAINT;
	}

	// (what it paints the same, its opacity and transform aside: what the compositor moves)
	static function samePaint(x:Resolved, y:Resolved):Bool {
		if (x.backgroundColor != y.backgroundColor || x.background != y.background || x.visible != y.visible || x.text != y.text) return false;
		for (k in 0...4) if (x.borderColor(k) != y.borderColor(k) || x.borderStyle(k) != y.borderStyle(k)) return false;
		if (x.outlineWidth != y.outlineWidth || x.outlineColor != y.outlineColor || x.outlineOffset != y.outlineOffset || x.outlineStyle != y.outlineStyle) return false;
		var p = x.props, q = y.props;
		if (p.borderRadius != q.borderRadius || p.backgroundImage != q.backgroundImage || p.textShadow != q.textShadow) return false;
		var a = x.shadows, b = y.shadows;
		if (a == b) return true;
		if (a == null || b == null || a.length != b.length) return false;
		for (k in 0...a.length) if (a[k].color != b[k].color || a[k].inset != b[k].inset || a[k].lengths.join(",") != b[k].lengths.join(",")) return false;
		return true;
	}

	// (a compiled style eased from one to another (CompiledTransitions): the
	// properties Transition eases at their progress, null where they don't
	// move, the rest the second's)
	public static function eased(from:BoxStyle, to:BoxStyle, at:String->Null<Float>):BoxStyle {
		if (!Std.isOfType(from, Resolved) || !Std.isOfType(to, Resolved)) return to;
		var a:Resolved = cast from, b:Resolved = cast to;
		var p = Style.merge(new Props(), b.props);
		var k = at("background");
		if (k != null) p.background = (mixArgb(a.backgroundColor, b.backgroundColor, k) : Tint);
		k = at("color");
		if (k != null) p.color = (mixArgb(a.text.color(), b.text.color(), k) : Tint);
		k = at("borderColor");
		if (k != null) p.borderColor = (mixArgb(a.borderColor(0), b.borderColor(0), k) : Tint);
		k = at("opacity");
		if (k != null) p.opacity = a.opacity + (b.opacity - a.opacity) * k;
		k = at("transform");
		if (k != null) p.transform = Transform.mix(a.props.transform, b.props.transform, k);
		k = at("boxShadow");
		if (k != null) p.shadows = mixShadows(a.props.shadows, b.props.shadows, k);
		return make(p, b.parentText, b.madeTheme, b.kind, b.passed);
	}

	// (shadows layer by layer where both have as many, their lengths and plain colours; a missing list the
	// other's, transparent and still; else the one or the other, halfway)
	static function mixShadows(a:Null<Array<Style.ShadowLayer>>, b:Null<Array<Style.ShadowLayer>>, k:Float):Null<Array<Style.ShadowLayer>> {
		if (a == null && b == null) return null;
		function none(l:Array<Style.ShadowLayer>):Array<Style.ShadowLayer>
			return [for (x in l) {x: 0, y: 0, blur: 0, spread: 0, color: (0 : Tint), inset: x.inset}];
		var x = a ?? none(b), y = b ?? none(a);
		if (x.length != y.length) return k < 0.5 ? a : b;
		var out:Array<Style.ShadowLayer> = [];
		for (i in 0...x.length) {
			var p = x[i], q = y[i];
			var lengths = [p.x, p.y, p.blur ?? 0, p.spread ?? 0, q.x, q.y, q.blur ?? 0, q.spread ?? 0];
			var plain = switch [(p.color : Style.TintValue), (q.color : Style.TintValue)] {
				case [Plain(c), Plain(d)]: mixArgb(c, d, k);
				case _: null;
			}
			if ((p.inset == true) != (q.inset == true) || plain == null || Lambda.exists(lengths, v -> Pixels.isToken(v))) return k < 0.5 ? a : b;
			inline function mix(u:Float, v:Float):Float
				return u + (v - u) * k;
			out.push({x: mix(p.x, q.x), y: mix(p.y, q.y), blur: mix(p.blur ?? 0, q.blur ?? 0), spread: mix(p.spread ?? 0, q.spread ?? 0), color: (plain : Tint), inset: q.inset});
		}
		return out;
	}

	static function mixArgb(x:Int, y:Int, k:Float):Int {
		var out = 0;
		for (shift in [24, 16, 8, 0]) {
			var u = (x >>> shift) & 0xFF, v = (y >>> shift) & 0xFF;
			out |= (Math.round(u + (v - u) * k) & 0xFF) << shift;
		}
		return out;
	}

	// (what a style's transition eases, in Transition's names, and whether a and b differ in it)
	public static function differs(a:BoxStyle, b:BoxStyle, property:String):Bool {
		if (!Std.isOfType(a, Resolved) || !Std.isOfType(b, Resolved)) return false;
		var x:Resolved = cast a, y:Resolved = cast b;
		return switch property {
			case "background": x.backgroundColor != y.backgroundColor;
			case "color": x.text.color() != y.text.color();
			case "borderColor": x.borderColor(0) != y.borderColor(0);
			case "opacity": x.opacity != y.opacity;
			case "transform": Std.string(x.props.transform) != Std.string(y.props.transform);
			case "boxShadow": Std.string(x.props.shadows) != Std.string(y.props.shadows);
			case _: false;
		}
	}

	// (a compiled style's transition: what it eases)
	public static function transitionOf(s:BoxStyle):Null<Transition>
		return Std.isOfType(s, Resolved) ? (cast s : Resolved).props.transition : null;

	static function make(p:Props, parent:InlineBasicStyle, theme:Theme, kind:Int, passed:Int):BoxStyle {
		var s = new Resolved(p);
		s.parentText = parent;
		s.madeTheme = theme;
		s.kind = kind;
		s.passed = passed;
		// (a transition: the view's motion eases what it names, CompiledTransitions)
		if (p.transition != null && helder.ui.box.DocumentView.motions == null) helder.ui.box.DocumentView.motions = v -> new CompiledTransitions(v);
		var t = text(p, parent, theme);
		// (its lengths in the theme: one a token's, its layout the theme's too)
		var tokened = false;
		function px(v:Float):Float {
			if (Pixels.isToken(v)) tokened = true;
			return Pixels.resolve(v, theme);
		}
		function size(v:Null<Style.Measure>):Len
			return switch (v : Null<Len>) {
				case null: Auto;
				case Px(n): Px(px(n));
				case Calc(Word(_)): Auto;
				case l: l;
			}
		s.textPart = t;
		// (display: a view a column flex container, or a block where it says; a text a block of inline runs, whatever
		// it says but none)
		s.displayRead = true;
		var d = p.display;
		if (d == None) s.displayNone = true;
		var html = kind >= HTML;
		if (kind == HTML_LIST) s.displayList = true;
		s.displayOuter = kind == SPAN || kind == HTML_INLINE && d == null ? BoxStyle.INLINE : BoxStyle.BLOCK;
		// (grid where grid layout is linked, Grids.use: else, as before, flex)
		s.displayInner = html ? (d == Flex ? BoxStyle.FLEX : d == Grid ? BoxStyle.GRID : BoxStyle.FLOW) : kind != VIEW
			|| d == Block ? BoxStyle.FLOW : d == Grid ? BoxStyle.GRID : BoxStyle.FLEX;
		// (HTML's tables and controls where nothing gives them a display: CompiledStyles')
		if (d == null && kind >= HTML_INLINE_BLOCK) {
			s.displayOuter = kind == HTML_INLINE_BLOCK ? BoxStyle.INLINE : BoxStyle.BLOCK;
			s.displayInner = kind == HTML_INLINE_BLOCK ? BoxStyle.FLOW_ROOT : kind == HTML_TABLE ? BoxStyle.TABLE : BoxStyle.TABLE_PART;
			if (kind >= HTML_PART) s.displayPart = kind - HTML_PART;
		}
		// (the box model: border-box)
		var pad = p.padding, mar = p.margin, bw = p.borderWidth;
		for (k in 0...4) {
			// (NaN: auto)
			var m = mar == null ? 0.0 : (mar : Array<Float>)[k];
			s.margin.push(m != m ? Auto : Px(px(m)));
			s.padding.push(Px(pad == null ? 0 : px((pad : Array<Float>)[k])));
			s.border.push(bw == null ? 0 : px((bw : Array<Float>)[k]));
		}
		s.width = size(p.width);
		s.height = size(p.height);
		s.minWidth = size(p.minWidth);
		s.minHeight = size(p.minHeight);
		s.maxWidth = size(p.maxWidth);
		s.maxHeight = size(p.maxHeight);
		s.borderBox = p.boxSizing == null ? !html : p.boxSizing == BorderBox;
		if (p.aspectRatio != null && p.aspectRatio > 0) {
			s.ratio = p.aspectRatio;
			s.ratioAuto = false;
		}
		s.modelRead = true;
		// (flex and alignment)
		s.orderValue = p.order ?? 0;
		s.growValue = p.flexGrow ?? 0;
		s.shrinkValue = p.flexShrink ?? 1;
		s.basisValue = size(p.flexBasis);
		s.basisWord = p.flexBasis == null ? "auto" : sizing(p.flexBasis);
		s.directionValue = switch p.flexDirection {
			case Row: "row";
			case RowReverse: "row-reverse";
			case ColumnReverse: "column-reverse";
			case Column: "column";
			case _: html ? "row" : "column";
		}
		s.wrapValue = p.flexWrap == true ? "wrap" : "nowrap";
		s.aligns.push(justify(p.justifyContent));
		s.aligns.push(content(p.alignContent));
		// (a container's stretch, helder.ui's default: CSS's normal, which a grid's aspect-ratio items start at)
		s.aligns.push(p.alignItems == null || p.alignItems == Stretch ? "normal" : align(p.alignItems, "normal"));
		s.aligns.push(align(p.alignSelf, "auto"));
		s.aligns.push(p.justifyItems == null || p.justifyItems == Stretch ? "normal" : align(p.justifyItems, "legacy"));
		s.aligns.push(align(p.justifySelf, "auto"));
		var rg:Null<Float> = p.rowGap ?? p.gap, cg:Null<Float> = p.columnGap ?? p.gap;
		s.rowGapValue = rg == null ? Auto : Px(px(rg));
		s.columnGapValue = cg == null ? Auto : Px(px(cg));
		for (v in [p.top, p.right, p.bottom, p.left]) s.insets.push(size(v));
		s.layoutRead = true;
		// (traits: relative, or absolute; its overflow; its text's)
		s.positionWord = switch p.position {
			case Absolute: "absolute";
			case Sticky: "sticky";
			case Relative: "relative";
			case _: html ? "static" : "relative";
		}
		var ov = p.overflow, cut = p.textOverflow != null && p.textOverflow != Clip;
		// (each axis its own where given, overflow's else)
		var ox:Null<Overflow> = p.overflowX ?? ov, oy:Null<Overflow> = p.overflowY ?? ov;
		var clips = ox != null && ox != Visible || oy != null && oy != Visible, scrolls = ox == Scroll || oy == Scroll;
		var bits = (clips ? BoxStyle.CLIPS : 0) | (cut ? BoxStyle.CUTS : 0) | (scrolls ? BoxStyle.SCROLLS : 0)
			| (!scrolls && (ox == Hidden || oy == Hidden) ? BoxStyle.HIDDEN_OVERFLOW : 0) | BoxStyle.VISIBLE | BoxStyle.COLLAPSE
			| (t.wrap == Wrap ? BoxStyle.WRAPS : 0) | (t.dir == Rtl ? BoxStyle.RTL : 0);
		var opacity = p.opacity ?? 1.0;
		if (opacity < 1 || p.zIndex != null) bits |= BoxStyle.STACKS;
		var moved = p.transform != null && !p.transform.isIdentity();
		if (moved) bits |= BoxStyle.STACKS | BoxStyle.MOVED;
		s.traits = bits;
		s.overflowXWord = axis(ox, clips);
		s.overflowYWord = axis(oy, clips);
		// (vertical-align: a keyword, or a length up)
		var va = p.verticalAlign;
		if (va != null) @:privateAccess s.aligned = StringTools.endsWith(va, "px") ? {kind: "length", shift: Std.parseFloat(va)} : {kind: va, shift: 0};
		s.opacityValue = opacity;
		// (what few boxes have: a z-index, a grid's terms)
		var rare:Null<helder.ui.box.BoxRare> = null;
		function rare1():helder.ui.box.BoxRare
			return rare ??= new helder.ui.box.BoxRare();
		if (p.zIndex != null) rare1().zIndex = p.zIndex;
		if (p.listStyleType != null) rare1().listStyleType = p.listStyleType;
		if (p.touchAction != null) rare1().touchAction = p.touchAction;
		if (moved) @:privateAccess rare1().transform = p.transform.terms();
		var kw = sizing(p.width), kmin = sizing(p.minWidth), kmax = sizing(p.maxWidth);
		if (kw != "") rare1().widthKeyword = kw;
		if (kmin != "") rare1().minWidthKeyword = kmin;
		if (kmax != "") rare1().maxWidthKeyword = kmax;
		if (p.pointerEvents == None || p.pointerEvents == null && passed & Style.PASS != 0) rare1().pointerEvents = "none";
		if (p.scrollbarWidth != null && p.scrollbarWidth != Auto) rare1().scrollbarWidth = p.scrollbarWidth == Thin ? "thin" : "none";
		if (p.scrollbarColor != null) rare1().scrollbarColor = tint(p.scrollbarColor, theme, t.colour);
		if (p.scrollbarTrackColor != null) rare1().scrollbarTrackColor = tint(p.scrollbarTrackColor, theme, t.colour);
		var hidden = p.visibility == Hidden || p.visibility == null && passed & Style.HIDE != 0;
		if (hidden) {
			rare1().visibility = "hidden";
			s.traits &= ~BoxStyle.VISIBLE;
		}
		// (a grid's terms: Grids', linked where a program says grid)
		if (grids != null) grids(p, rare1);
		if (rare != null) s.rareRead = rare;
		// (paint: its background, corners, borders, shadows, outline)
		s.bgColor = p.background == null ? 0 : tint(p.background, theme, t.colour);
		var r:Null<Array<Float>> = p.borderRadius;
		if (r != null) {
			var rs = [for (v in r) px(v)];
			if (rs[0] + rs[1] + rs[2] + rs[3] > 0) s.radiusTerms = [for (k in 0...8) Dimension(rs[k >> 1], "px")];
		}
		var bc = p.borderColor == null ? 0 : tint(p.borderColor, theme, t.colour), style = word(p.borderStyle);
		for (k in 0...4) {
			s.sideStyles.push(s.border[k] > 0 ? style : "none");
			s.sideColors.push(bc);
		}
		if (p.shadows != null) s.shadowList = [for (sh in p.shadows) {
			var b = new helder.ui.box.BoxStyle.BoxShadow();
			b.color = tint(sh.color, theme, t.colour);
			b.inset = sh.inset == true;
			for (v in [sh.x, sh.y, sh.blur ?? 0, sh.spread ?? 0]) b.lengths.push(px(v));
			b;
		}];
		var o = p.outline;
		var ow = o == null ? 0 : px(o.width);
		if (o != null && ow > 0) {
			s.outlineStyleValue = word(o.style);
			s.outlineWidthValue = ow;
			s.outlineOffsetValue = px(o.offset ?? 0);
			s.outlineColorValue = tint(o.color, theme, t.colour);
		}
		s.paintRead = true;
		if (tokened) s.theme = theme.id;
		return s;
	}

	// (the text part: the parent's where the style says nothing inherited; else a copy with what it says, for
	// all that resolve it under that parent)
	static function text(p:Props, parent:InlineBasicStyle, theme:Theme):InlineBasicStyle {
		if (p.color == null && p.fontSize == null && p.fontWeight == null && p.fontFamily == null && p.fontStyle == null && p.lineHeight == null
			&& p.letterSpacing == null && p.textAlign == null && p.textWrap == null && p.textOverflow == null && p.lineClamp == null && p.textDecoration == null
			&& p.direction == null && p.fontVariantNumeric == null && p.wordSpacing == null && p.overflowWrap == null && p.wordBreak == null && p.hyphens == null
			&& p.fontFeatureSettings == null && p.textTransform == null && p.textDecorationColor == null && p.textDecorationThickness == null) return parent;
		var t = parent.copy();
		if (p.fontSize != null) {
			// (a line height a multiple of the size: the parent's multiple at the new size)
			var multiple = parent.height / parent.size;
			t.size = Pixels.resolve(p.fontSize, theme);
			if (p.lineHeight == null && multiple == multiple) t.height = multiple * t.size;
		}
		if (p.lineHeight != null) t.height = p.lineHeight * t.size;
		if (p.fontWeight != null) t.weight = p.fontWeight;
		if (p.fontFamily != null) t.families = [p.fontFamily];
		if (p.fontStyle != null) t.style = p.fontStyle == Italic ? Italic : Normal;
		if (p.letterSpacing != null) t.letters = Pixels.resolve(p.letterSpacing, theme);
		if (p.textAlign != null) t.align = switch p.textAlign {
			case Center: Center;
			case Right: Right;
			case Justify: Justify;
			case _: Left;
		}
		if (p.textWrap != null) t.wrap = p.textWrap == NoWrap ? NoWrap : Wrap;
		if (p.direction != null) t.dir = p.direction == Rtl ? Rtl : Ltr;
		if (p.fontVariantNumeric != null || p.fontFeatureSettings != null) {
			// (font-variant-numeric's, then font-feature-settings', which win)
			var tags = p.fontVariantNumeric == null ? [] : [for (w in p.fontVariantNumeric.split(" ")) for (tag in helder.ui.box.TextTerms.variant(w)) tag];
			var out:Array<helder.text.FontFeature> = [for (tag in tags) {tag: tag, value: 1}];
			if (p.fontFeatureSettings != null) for (f in helder.text.FontFeature.parse(p.fontFeatureSettings)) {
				for (o in out.copy()) if (o.tag == f.tag) out.remove(o);
				out.push(f);
			}
			t.features = out.length == 0 ? null : out;
		}
		if (p.wordSpacing != null) t.words = Pixels.resolve(p.wordSpacing, theme);
		if (p.overflowWrap != null) t.overflow = switch p.overflowWrap {
			case Normal: Normal;
			case Anywhere: Anywhere;
			case _: BreakWord;
		}
		if (p.wordBreak != null) t.breakWord = switch p.wordBreak {
			case BreakAll: BreakAll;
			case KeepAll: KeepAll;
			case _: Normal;
		}
		if (p.hyphens != null) t.hyphen = switch p.hyphens {
			case None: None;
			case Auto: Auto;
			case _: Manual;
		}
		if (p.textTransform != null) t.transform = switch p.textTransform {
			case Uppercase: Uppercase;
			case Lowercase: Lowercase;
			case Capitalize: Capitalize;
			case _: None;
		}
		if (p.textDecorationThickness != null) t.decorationThickness = Pixels.resolve(p.textDecorationThickness, theme);
		// (not inherited in CSS: a text's alone, its runs' in it)
		if (p.textOverflow != null) t.textOverflowEnd = p.textOverflow == Clip ? Clip : Ellipsis;
		if (p.lineClamp != null) t.clamp = p.lineClamp;
		if (p.textDecoration != null) {
			var d = p.textDecoration;
			t.decoration = (d & (helder.ui.TextDecoration.Underline : Int) != 0 ? 1 : 0) | (d & (helder.ui.TextDecoration.Overline : Int) != 0 ? 2 : 0) | (d & (helder.ui.TextDecoration.LineThrough : Int) != 0 ? 4 : 0);
		}
		if (p.color != null) t.colour = tint(p.color, theme, parent.colour);
		t.decorationColour = p.textDecorationColor == null ? t.colour : tint(p.textDecorationColor, theme, t.colour);
		return t;
	}

	// (a size's content keyword, min-content...: Style.Measure's; else "")
	static function sizing(v:Null<Style.Measure>):String
		return switch (v : Null<Len>) {
			case Calc(Word(k)): k;
			case _: "";
		}

	static function tint(v:Tint, theme:Theme, current:Int):Int
		return switch (v : Style.TintValue) {
			case Plain(c): c;
			case Token(name): theme.color(name);
			case Current: current;
		}

	static function word(b:Null<helder.ui.BorderStyle>):String
		return switch b {
			case Dashed: "dashed";
			case Dotted: "dotted";
			case _: "solid";
		}

	static function justify(j:Null<helder.ui.Justify>):String
		return switch j {
			case null | Normal: "normal";
			case Start: "flex-start";
			case End: "flex-end";
			case Center: "center";
			case SpaceBetween: "space-between";
			case SpaceAround: "space-around";
			case SpaceEvenly: "space-evenly";
		}

	static function content(a:Null<helder.ui.AlignContent>):String
		return switch a {
			case null | Normal: "normal";
			case Start: "flex-start";
			case End: "flex-end";
			case Center: "center";
			case Stretch: "stretch";
			case SpaceBetween: "space-between";
			case SpaceAround: "space-around";
			case SpaceEvenly: "space-evenly";
		}

	static function align(a:Null<helder.ui.Align>, fallback:String):String
		return switch a {
			case null: fallback;
			case Auto: "auto";
			case Start: "flex-start";
			case End: "flex-end";
			case Center: "center";
			case Stretch: "stretch";
			case Baseline: "baseline";
		}
}

// (a style resolved: what it was resolved from, what of it a layout reads written out once)
private class Resolved extends BoxStyle {
	public final props:Props;
	// (what it was made with: a transition's eased styles made the same way)
	public var parentText:InlineBasicStyle = null;
	public var madeTheme:Theme = null;
	public var kind = 0;
	public var passed = 0;
	var key:Null<String> = null;
	// (the theme its lengths were resolved in, where one is a token's: -1 none)
	public var theme = -1;

	public function new(props:Props) {
		super();
		this.props = props;
	}

	// (all but what paints alone: colours, corners, opacity and z-index; its text's size and font in it)
	public function layoutKey():String {
		if (key != null) return key;
		var p = new Props();
		p.display = props.display;
		p.flexDirection = props.flexDirection;
		p.flexWrap = props.flexWrap;
		p.alignItems = props.alignItems;
		p.alignSelf = props.alignSelf;
		p.justifyContent = props.justifyContent;
		p.alignContent = props.alignContent;
		p.flexGrow = props.flexGrow;
		p.flexShrink = props.flexShrink;
		p.flexBasis = props.flexBasis;
		p.gap = props.gap;
		p.rowGap = props.rowGap;
		p.columnGap = props.columnGap;
		p.width = props.width;
		p.height = props.height;
		p.minWidth = props.minWidth;
		p.minHeight = props.minHeight;
		p.maxWidth = props.maxWidth;
		p.maxHeight = props.maxHeight;
		p.padding = props.padding;
		p.margin = props.margin;
		p.borderWidth = props.borderWidth;
		p.overflow = props.overflow;
		p.position = props.position;
		p.top = props.top;
		p.right = props.right;
		p.bottom = props.bottom;
		p.left = props.left;
		p.display = props.display;
		p.justifyItems = props.justifyItems;
		p.aspectRatio = props.aspectRatio;
		p.justifySelf = props.justifySelf;
		p.gridTemplateColumns = props.gridTemplateColumns;
		p.gridTemplateRows = props.gridTemplateRows;
		p.gridTemplateAreas = props.gridTemplateAreas;
		p.gridAutoColumns = props.gridAutoColumns;
		p.gridAutoRows = props.gridAutoRows;
		p.gridAutoFlow = props.gridAutoFlow;
		p.gridColumn = props.gridColumn;
		p.gridRow = props.gridRow;
		p.gridArea = props.gridArea;
		p.order = props.order;
		p.boxSizing = props.boxSizing;
		p.overflowX = props.overflowX;
		p.overflowY = props.overflowY;
		p.verticalAlign = props.verticalAlign;
		p.listStyleType = props.listStyleType;
		p.touchAction = props.touchAction;
		p.textWrap = props.textWrap;
		p.fieldSizing = props.fieldSizing;
		return key = Style.write(p) + "|" + theme + "|" + text.size + " " + text.height + " " + text.weight + " " + text.families.join(",") + " " + text.style + " " + text.letters
			+ " " + text.words + " " + text.transform + " " + text.collapse + " " + text.breakWord + " " + text.overflow + " " + text.hyphen
			+ " " + text.align + " " + text.wrap + " " + text.textOverflowEnd + " " + text.clamp + " " + text.dir + " "
			+ (text.features == null ? "" : [for (f in text.features) f.tag].join(","));
	}
}
