package helder.engine.ui;

import helder.core.Color;
import helder.engine.ui.Align;
import helder.engine.ui.AlignContent;
import helder.engine.ui.Direction;
import helder.engine.ui.Display;
import helder.engine.ui.FontStyle;
import helder.engine.ui.Justify;
import helder.engine.ui.Overflow;
import helder.engine.ui.Position;
import helder.engine.ui.TextAlign;
import helder.core.css.CssCalc.CssCalcNode;
import helder.engine.ui.box.Len;
import helder.engine.ui.Token.Length;
#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
#end

// What a style says, each optional: unset, the initial value (an
// inherited one's: the parent's). The inherited ones are the text's:
// color, fontSize, fontWeight, fontFamily, fontStyle, lineHeight,
// letterSpacing, textAlign, wrap. A literal given to Style.of or with()
// is checked and made typed when the program is built (Props); another
// is read when it runs.
typedef StyleProps = {
	// (Grid: laid out as flex, grid layout not linked yet)
	?display:Display,
	?flexDirection:Direction,
	?flexWrap:Bool,
	?alignItems:Align,
	?alignSelf:Align,
	?justifyContent:Justify,
	?alignContent:AlignContent,
	?flexGrow:Float,
	?flexShrink:Float,
	?flexBasis:Measure,
	?gap:Pixels,
	?rowGap:Pixels,
	?columnGap:Pixels,
	?width:Measure,
	?height:Measure,
	?minWidth:Measure,
	?minHeight:Measure,
	?maxWidth:Measure,
	?maxHeight:Measure,
	?padding:Edges,
	?margin:Edges,
	?borderWidth:Edges,
	?borderColor:Tint,
	// (Solid where a width is set)
	?borderStyle:helder.engine.ui.BorderStyle,
	?borderRadius:Radii,
	?background:Tint,
	// CSS's box-shadow: the first on top
	?shadows:Array<ShadowLayer>,
	?outline:Outline,
	?opacity:Float,
	?overflow:Overflow,
	?position:Position,
	?top:Measure,
	?right:Measure,
	?bottom:Measure,
	?left:Measure,
	?zIndex:Int,
	?color:Tint,
	?fontSize:Pixels,
	?fontWeight:Int,
	?fontFamily:String,
	?fontStyle:FontStyle,
	// a multiple of the font size
	?lineHeight:Float,
	?letterSpacing:Pixels,
	?textAlign:TextAlign,
	// false: nowrap
	?textWrap:helder.engine.ui.TextWrap,
	// what a line cut at its end shows (Ellipsis: its box clips)
	?textOverflow:helder.engine.ui.TextOverflow,
	// at most so many lines (0: no limit)
	?lineClamp:Int,
	// lines drawn through its text (TextDecoration's bits; 0: none)
	?textDecoration:Int,
	// the pointer over it (inherited)
	?cursor:helder.engine.ui.Cursor,
	// whether the pointer finds it (inherited: None lets presses and hovers through, its Auto descendants aside)
	?pointerEvents:helder.engine.ui.PointerEvents,
	// the inline direction (inherited): Rtl mirrors rows and aligns text right
	?direction:helder.engine.ui.Dir,
	// figures' forms as CSS writes them ("tabular-nums"; inherited)
	?fontVariantNumeric:String,
	// width / height where one of them is auto
	?aspectRatio:Float,
	// a scroller's bar: Auto, Thin, None (none drawn or grabbed; the wheel still scrolls)
	?scrollbarWidth:helder.engine.ui.ScrollbarWidth,
	// a grid's items in their areas, across (Stretch)
	?justifyItems:Align,
	?justifySelf:Align,
	// a grid's tracks as CSS writes them ("1fr 200px", "repeat(3, 1fr)", "[a] minmax(100px, 1fr)"); grid layout linked where a program says grid
	?gridTemplateColumns:String,
	?gridTemplateRows:String,
	// its areas: rows' names, CSS's strings ("'head head' 'side main'")
	?gridTemplateAreas:String,
	?gridAutoColumns:String,
	?gridAutoRows:String,
	?gridAutoFlow:String,
	// an item's lines as CSS writes them ("1 / 3", "span 2", an area's name)
	?gridColumn:String,
	?gridRow:String,
	?gridArea:String,
	// seen or not (inherited): Hidden keeps its place, drawing and hitting nothing
	?visibility:helder.engine.ui.Visibility,
	// whether its text can be selected by the pointer (inherited)
	?userSelect:helder.engine.ui.UserSelect,
	// its letters' case as shown (inherited)
	?textTransform:helder.engine.ui.TextTransform,
	?wordSpacing:Pixels,
	// where a word too long breaks (inherited)
	?overflowWrap:helder.engine.ui.OverflowWrap,
	?wordBreak:helder.engine.ui.WordBreak,
	?hyphens:helder.engine.ui.Hyphens,
	// its OpenType features as CSS writes them (inherited)
	?fontFeatureSettings:String,
	// its place among its siblings in layout and paint
	?order:Int,
	// what width and height size (HTML's default content-box; a view's border-box)
	?boxSizing:helder.engine.ui.BoxSizing,
	// overflow along one axis (over overflow's), vertical-align's keyword or a length in px ("4px"),
	// list-style-type's ("none": no marker)
	?overflowX:helder.engine.ui.Overflow,
	?overflowY:helder.engine.ui.Overflow,
	?verticalAlign:String,
	?listStyleType:String,
	// touch-action: what a touch may pan here (auto, none, pan-x, pan-y, manipulation)
	?touchAction:String,
	// the lines' colour (null: the text's)
	?textDecorationColor:Tint,
	?textDecorationThickness:Pixels,
	?textUnderlineOffset:Pixels,
	// a field's size where none is given: Fixed or Content
	?fieldSizing:helder.engine.ui.FieldSizing,
	// the focus ring: Auto (the window's) or None
	?outlineStyle:helder.engine.ui.OutlineStyle,
	// a scroller's thumb and track colours (inherited; null: the window's)
	?scrollbarColor:Tint,
	?scrollbarTrackColor:Tint,
	// its text's shadows (inherited), CSS's text-shadow: the first on top
	?textShadow:Array<ShadowLayer>,
	// how it and its subtree are drawn and hit, not laid out (Transform.parse)
	?transform:TransformRef,
	// the point the transform is about: x, y in its border box (null: its centre)
	?transformOrigin:Array<helder.engine.ui.Dim>,
	// what eases to a new value, and how it enters and leaves (Transition.parse)
	?transition:TransitionRef,
	// a CSS gradient over the background colour, under the border (Gradient.parse)
	?backgroundImage:GradientRef,
	// its state variants, over it where the state is on (a later one's over an earlier's)
	?hover:StyleProps,
	?pressed:StyleProps,
	?focus:StyleProps,
	?disabled:StyleProps,
	?selected:StyleProps,
	?checked:StyleProps,
	// a checkbox's while neither checked nor not (indeterminate)
	?mixed:StyleProps,
	// a field's while it shows its placeholder
	?placeholder:StyleProps,
	// in a dark theme (Theme.dark: a CSS module's prefers-color-scheme: dark)
	?dark:StyleProps,
	// the nearest ancestor marked group's states
	?group:StateProps
}

typedef StateProps = {
	?hover:StyleProps,
	?pressed:StyleProps,
	?focus:StyleProps,
	?disabled:StyleProps,
	?selected:StyleProps,
	?checked:StyleProps,
	?mixed:StyleProps
}

// (a transform's and a transition's types: Dynamic where Style's macros run, so that they load no canvas or motion)
#if macro
typedef TransformRef = Dynamic;
typedef TransitionRef = Dynamic;
typedef GradientRef = Dynamic;
#else
typedef TransformRef = helder.engine.ui.Transform;
typedef TransitionRef = helder.engine.ui.Transition;
typedef GradientRef = helder.engine.ui.Gradient;
#end

// A colour: one, a theme's token (Token<Color>: its value in the theme in
// scope), or the text's (current).
enum TintValue {
	Plain(argb:Int);
	Token(name:String);
	Current;
}

abstract Tint(TintValue) from TintValue to TintValue {
	@:from static inline function ofColor(c:Color):Tint
		return Plain(c);

	@:from static inline function ofInt(c:Int):Tint
		return Plain(c);

	@:from static inline function ofToken(t:Token<Color>):Tint
		return Token(t.name);

	public static var current(get, never):Tint;

	static inline function get_current():Tint
		return Current;
}

// A length: px, a percentage ("50%") or both ("calc(100% - 2px)"); null: auto.
abstract Measure(Len) from Len to Len {
	@:from static inline function ofFloat(v:Float):Measure
		return Px(v);

	@:from static inline function ofInt(v:Int):Measure
		return Px(v);

	@:from static inline function ofToken(t:Token<Length>):Measure
		return Px(Pixels.ofToken(t));

	@:from static function ofString(s:String):Measure {
		var t = StringTools.trim(s);
		if (t == "auto") return Auto;
		// (a content size: a word Resolve gives the box style its keyword for)
		if (t == "min-content" || t == "max-content" || t == "fit-content" || t == "content") return Calc(Word(t));
		if (StringTools.startsWith(t, "calc(")) return switch (Dim.parse(t) : DimValue) {
			case Px(v): Len.Px(v);
			case Calc(p, 0): Len.Percent(p);
			case Calc(p, px): Len.Calc(Sum([Value(p, "%"), Value(px, "px")]));
			case _: Len.Auto;
		}
		if (StringTools.endsWith(t, "%")) return Percent(Std.parseFloat(t.substr(0, t.length - 1)));
		var v = Std.parseFloat(StringTools.endsWith(t, "px") ? t.substr(0, t.length - 2) : t);
		return Math.isNaN(v) ? Auto : Px(v);
	}
}

// A length in px, or a theme's length token (Token<Length>): its value in
// the theme in scope. (A token is a float far below any length, as
// helder.engine.ui's Length.token.)
abstract Pixels(Float) from Float from Int to Float {
	@:from @:allow(helder.engine.ui, helder.platform) static function ofToken(t:Token<Length>):Pixels {
		names ??= [];
		ids ??= new Map();
		var k = ids.get(t.name);
		if (k == null) {
			ids.set(t.name, k = names.length);
			names.push(t.name);
		}
		return cast -(BASE + k);
	}

	static inline var BASE = 1e15;
	// (no initializers: a style made in another class's static initializer may come first)
	static var names:Array<String>;
	static var ids:Map<String, Int>;

	@:allow(helder.engine.ui, helder.platform) static inline function isToken(v:Float):Bool
		return v <= -BASE;

	// (v in a theme: a token's value there, else itself)
	@:allow(helder.engine.ui, helder.platform) static inline function resolve(v:Float, theme:Theme):Float
		return v <= -BASE ? theme.length(names[Std.int(-v - BASE)]) : v;
}

// Four corners' radii in px (top left, top right, bottom right, bottom
// left): one for all, or all four.
abstract Radii(Array<Float>) to Array<Float> {
	inline function new(a:Array<Float>)
		this = a;

	@:from static inline function ofFloat(v:Float):Radii
		return new Radii([v, v, v, v]);

	@:from static inline function ofInt(v:Int):Radii
		return new Radii([v, v, v, v]);

	@:from static inline function ofToken(t:Token<Length>):Radii
		return ofFloat(Pixels.ofToken(t));

	@:from static function ofArray(a:Array<Pixels>):Radii
		return new Radii(a.length == 1 ? [a[0], a[0], a[0], a[0]] : a.length == 2 ? [a[0], a[1], a[0], a[1]] : a.length == 3 ? [a[0], a[1], a[2], a[1]] : [a[0], a[1], a[2], a[3]]);
}

typedef ShadowLayer = {
	x:Pixels,
	y:Pixels,
	?blur:Pixels,
	?spread:Pixels,
	color:Tint,
	?inset:Bool
}

// drawn outside the border box (offset further out), Solid unless said
typedef Outline = {
	width:Pixels,
	color:Tint,
	?style:helder.engine.ui.BorderStyle,
	?offset:Pixels
}

// Four sides' px (top, right, bottom, left): one for all, [vertical,
// horizontal], or all four.
abstract Edges(Array<Float>) to Array<Float> {
	inline function new(a:Array<Float>)
		this = a;

	@:from static inline function ofFloat(v:Float):Edges
		return new Edges([v, v, v, v]);

	@:from static inline function ofInt(v:Int):Edges
		return new Edges([v, v, v, v]);

	@:from static inline function ofToken(t:Token<Length>):Edges
		return ofFloat(Pixels.ofToken(t));


	@:from static function ofArray(a:Array<Pixels>):Edges
		return new Edges(switch a.length {
			case 1: [a[0], a[0], a[0], a[0]];
			case 2: [a[0], a[1], a[0], a[1]];
			case 3: [a[0], a[1], a[2], a[1]];
			case _: [a[0], a[1], a[2], a[3]];
		});
}

// (what a style says as a class's fields: read fast and small where an
// anonymous object's are neither; a literal made one when the program is
// built, Style.of's)
@:allow(helder.engine.ui, helder.platform)
final class Props {
	public var display:Null<Display> = null;
	public var flexDirection:Null<Direction> = null;
	public var flexWrap:Null<Bool> = null;
	public var alignItems:Null<Align> = null;
	public var alignSelf:Null<Align> = null;
	public var justifyContent:Null<Justify> = null;
	public var alignContent:Null<AlignContent> = null;
	public var flexGrow:Null<Float> = null;
	public var flexShrink:Null<Float> = null;
	public var flexBasis:Null<Measure> = null;
	public var gap:Null<Pixels> = null;
	public var rowGap:Null<Pixels> = null;
	public var columnGap:Null<Pixels> = null;
	public var width:Null<Measure> = null;
	public var height:Null<Measure> = null;
	public var minWidth:Null<Measure> = null;
	public var minHeight:Null<Measure> = null;
	public var maxWidth:Null<Measure> = null;
	public var maxHeight:Null<Measure> = null;
	public var padding:Null<Edges> = null;
	public var margin:Null<Edges> = null;
	public var borderWidth:Null<Edges> = null;
	public var borderColor:Null<Tint> = null;
	public var borderStyle:Null<helder.engine.ui.BorderStyle> = null;
	public var borderRadius:Null<Radii> = null;
	public var background:Null<Tint> = null;
	public var shadows:Null<Array<ShadowLayer>> = null;
	public var outline:Null<Outline> = null;
	public var opacity:Null<Float> = null;
	public var overflow:Null<Overflow> = null;
	public var position:Null<Position> = null;
	public var top:Null<Measure> = null;
	public var right:Null<Measure> = null;
	public var bottom:Null<Measure> = null;
	public var left:Null<Measure> = null;
	public var zIndex:Null<Int> = null;
	public var color:Null<Tint> = null;
	public var fontSize:Null<Pixels> = null;
	public var fontWeight:Null<Int> = null;
	public var fontFamily:Null<String> = null;
	public var fontStyle:Null<FontStyle> = null;
	public var lineHeight:Null<Float> = null;
	public var letterSpacing:Null<Pixels> = null;
	public var textAlign:Null<TextAlign> = null;
	public var textWrap:Null<helder.engine.ui.TextWrap> = null;
	public var textOverflow:Null<helder.engine.ui.TextOverflow> = null;
	public var lineClamp:Null<Int> = null;
	public var textDecoration:Null<Int> = null;
	public var cursor:Null<helder.engine.ui.Cursor> = null;
	public var pointerEvents:Null<helder.engine.ui.PointerEvents> = null;
	public var direction:Null<helder.engine.ui.Dir> = null;
	public var fontVariantNumeric:Null<String> = null;
	public var aspectRatio:Null<Float> = null;
	public var scrollbarWidth:Null<helder.engine.ui.ScrollbarWidth> = null;
	public var justifyItems:Null<Align> = null;
	public var justifySelf:Null<Align> = null;
	public var gridTemplateColumns:Null<String> = null;
	public var gridTemplateRows:Null<String> = null;
	public var gridTemplateAreas:Null<String> = null;
	public var gridAutoColumns:Null<String> = null;
	public var gridAutoRows:Null<String> = null;
	public var gridAutoFlow:Null<String> = null;
	public var gridColumn:Null<String> = null;
	public var gridRow:Null<String> = null;
	public var gridArea:Null<String> = null;
	public var visibility:Null<helder.engine.ui.Visibility> = null;
	public var userSelect:Null<helder.engine.ui.UserSelect> = null;
	public var textTransform:Null<helder.engine.ui.TextTransform> = null;
	public var wordSpacing:Null<Pixels> = null;
	public var overflowWrap:Null<helder.engine.ui.OverflowWrap> = null;
	public var wordBreak:Null<helder.engine.ui.WordBreak> = null;
	public var hyphens:Null<helder.engine.ui.Hyphens> = null;
	public var fontFeatureSettings:Null<String> = null;
	public var order:Null<Int> = null;
	public var boxSizing:Null<helder.engine.ui.BoxSizing> = null;
	public var overflowX:Null<helder.engine.ui.Overflow> = null;
	public var overflowY:Null<helder.engine.ui.Overflow> = null;
	public var verticalAlign:Null<String> = null;
	public var listStyleType:Null<String> = null;
	public var touchAction:Null<String> = null;
	public var textDecorationColor:Null<Tint> = null;
	public var textDecorationThickness:Null<Pixels> = null;
	public var textUnderlineOffset:Null<Pixels> = null;
	public var fieldSizing:Null<helder.engine.ui.FieldSizing> = null;
	public var outlineStyle:Null<helder.engine.ui.OutlineStyle> = null;
	public var scrollbarColor:Null<Tint> = null;
	public var scrollbarTrackColor:Null<Tint> = null;
	public var textShadow:Null<Array<ShadowLayer>> = null;
	public var transform:Null<TransformRef> = null;
	public var transformOrigin:Null<Array<helder.engine.ui.Dim>> = null;
	public var transition:Null<TransitionRef> = null;
	public var backgroundImage:Null<GradientRef> = null;
	public var hover:Null<Props> = null;
	public var pressed:Null<Props> = null;
	public var focus:Null<Props> = null;
	public var disabled:Null<Props> = null;
	public var selected:Null<Props> = null;
	public var checked:Null<Props> = null;
	public var mixed:Null<Props> = null;
	public var placeholder:Null<Props> = null;
	public var dark:Null<Props> = null;
	public var group:Null<GroupProps> = null;

	public function new() {}

	// (an object's, read when the program runs: a style not given as a literal)
	// (each field it has, read by its name: an object's untyped (a recipe's part) as much as a literal's; a
	// structure's fields read as such would keep every same-named field of every class made, hxmc's by-name reach)
	public static function from(p:Null<StyleProps>):Null<Props> {
		if (p == null) return null;
		var o = new Props();
		for (k in Reflect.fields(p)) {
			var v:Dynamic = Reflect.field(p, k);
			switch k {
				case "display":
					#if !macro
					if (v == Grid) Grids.use();
					#end
					o.display = v;
				case "flexDirection": o.flexDirection = v;
				case "flexWrap": o.flexWrap = v;
				case "alignItems": o.alignItems = v;
				case "alignSelf": o.alignSelf = v;
				case "justifyContent": o.justifyContent = v;
				case "alignContent": o.alignContent = v;
				case "flexGrow": o.flexGrow = v;
				case "flexShrink": o.flexShrink = v;
				case "flexBasis": o.flexBasis = v;
				case "gap": o.gap = v;
				case "rowGap": o.rowGap = v;
				case "columnGap": o.columnGap = v;
				case "width": o.width = v;
				case "height": o.height = v;
				case "minWidth": o.minWidth = v;
				case "minHeight": o.minHeight = v;
				case "maxWidth": o.maxWidth = v;
				case "maxHeight": o.maxHeight = v;
				case "padding": o.padding = v;
				case "margin": o.margin = v;
				case "borderWidth": o.borderWidth = v;
				case "borderColor": o.borderColor = v;
				case "borderStyle": o.borderStyle = v;
				case "borderRadius": o.borderRadius = v;
				case "background": o.background = v;
				case "shadows": o.shadows = v;
				case "outline": o.outline = v;
				case "opacity": o.opacity = v;
				case "overflow":
					#if !macro
					if (v == Scroll) Page.useSplit();
					#end
					o.overflow = v;
				case "position":
					#if !macro
					if (v == Sticky) Page.useMovers();
					#end
					o.position = v;
				case "top": o.top = v;
				case "right": o.right = v;
				case "bottom": o.bottom = v;
				case "left": o.left = v;
				case "zIndex": o.zIndex = v;
				case "color": o.color = v;
				case "fontSize": o.fontSize = v;
				case "fontWeight": o.fontWeight = v;
				case "fontFamily": o.fontFamily = v;
				case "fontStyle": o.fontStyle = v;
				case "lineHeight": o.lineHeight = v;
				case "letterSpacing": o.letterSpacing = v;
				case "textAlign": o.textAlign = v;
				case "textWrap": o.textWrap = v;
				case "textOverflow": o.textOverflow = v;
				case "lineClamp": o.lineClamp = v;
				case "textDecoration": o.textDecoration = v;
				case "cursor": o.cursor = v;
				case "pointerEvents": o.pointerEvents = v;
				case "direction": o.direction = v;
				case "fontVariantNumeric": o.fontVariantNumeric = v;
				case "aspectRatio": o.aspectRatio = v;
				case "scrollbarWidth": o.scrollbarWidth = v;
				case "justifyItems": o.justifyItems = v;
				case "justifySelf": o.justifySelf = v;
				case "gridTemplateColumns": o.gridTemplateColumns = v;
				case "gridTemplateRows": o.gridTemplateRows = v;
				case "gridTemplateAreas": o.gridTemplateAreas = v;
				case "gridAutoColumns": o.gridAutoColumns = v;
				case "gridAutoRows": o.gridAutoRows = v;
				case "gridAutoFlow": o.gridAutoFlow = v;
				case "gridColumn": o.gridColumn = v;
				case "gridRow": o.gridRow = v;
				case "gridArea": o.gridArea = v;
				case "visibility": o.visibility = v;
				case "userSelect": o.userSelect = v;
				case "textTransform": o.textTransform = v;
				case "wordSpacing": o.wordSpacing = v;
				case "overflowWrap": o.overflowWrap = v;
				case "wordBreak": o.wordBreak = v;
				case "hyphens": o.hyphens = v;
				case "fontFeatureSettings": o.fontFeatureSettings = v;
				case "order": o.order = v;
				case "boxSizing": o.boxSizing = v;
				case "overflowX": o.overflowX = v;
				case "overflowY": o.overflowY = v;
				case "verticalAlign": o.verticalAlign = v;
				case "listStyleType": o.listStyleType = v;
				case "touchAction": o.touchAction = v;
				case "textDecorationColor": o.textDecorationColor = v;
				case "textDecorationThickness": o.textDecorationThickness = v;
				case "textUnderlineOffset": o.textUnderlineOffset = v;
				case "fieldSizing": o.fieldSizing = v;
				case "outlineStyle": o.outlineStyle = v;
				case "scrollbarColor": o.scrollbarColor = v;
				case "scrollbarTrackColor": o.scrollbarTrackColor = v;
				case "textShadow": o.textShadow = v;
				case "transform": o.transform = v;
				case "transformOrigin": o.transformOrigin = v;
				case "transition": o.transition = v;
				case "backgroundImage": o.backgroundImage = v;
				case "hover": o.hover = from(v);
				case "pressed": o.pressed = from(v);
				case "focus": o.focus = from(v);
				case "disabled": o.disabled = from(v);
				case "selected": o.selected = from(v);
				case "checked": o.checked = from(v);
				case "mixed": o.mixed = from(v);
				case "placeholder": o.placeholder = from(v);
				case "dark": o.dark = from(v);
				case "group":
					if (v == null) continue;
					var q = new GroupProps();
					for (j in Reflect.fields(v)) {
						var w:Dynamic = Reflect.field(v, j);
						switch j {
							case "hover": q.hover = from(w);
							case "pressed": q.pressed = from(w);
							case "focus": q.focus = from(w);
							case "disabled": q.disabled = from(w);
							case "selected": q.selected = from(w);
							case "checked": q.checked = from(w);
							case "mixed": q.mixed = from(w);
							case _:
						}
					}
					o.group = q;
				case _:
			}
		}
		return o;
	}
}

@:allow(helder.engine.ui, helder.platform)
final class GroupProps {
	public var hover:Null<Props> = null;
	public var pressed:Null<Props> = null;
	public var focus:Null<Props> = null;
	public var disabled:Null<Props> = null;
	public var selected:Null<Props> = null;
	public var checked:Null<Props> = null;
	public var mixed:Null<Props> = null;

	public function new() {}
}

// A node's style: an immutable value, interned (equal styles are one
// object, a style on a thousand rows resolved once for each state, parent
// text and theme it meets), with its state variants. with() makes another
// over it. A literal given to Style.of or with() is checked when the
// program is built (a misspelt name, a value of another type: an error
// there) and made as typed fields, no object read field by name at run
// time.
//
//   final row = Style.of({flexDirection: Row, padding: [4, 6], hover: {background: 0xFFF4F4F5}});
//   final picked = row.with({background: app.accent});  // app: a Theme.load
@:typescript(opaque)
final class Style {
	// what it says, its variants in it
	public final props:Props;
	// (its interning key: what it says, written out)
	final key:String;

	// (each by its key; before none, made of it)
	static final interned = new Map<String, Style>();
	static var internedCount = 0;

	// the style that says nothing
	public static final none = intern(new Props());

	// (whether it reads the theme: a token, a dark variant; one that doesn't is resolved once for every theme)
	@:allow(helder.engine.ui, helder.platform) final themed:Bool;

	function new(props:Props, key:String, themed:Bool) {
		this.props = props;
		this.key = key;
		this.themed = themed;
	}

	// The style of props: the one made of the same before, else a new one.
	public static macro function of(props:haxe.macro.Expr):haxe.macro.Expr.ExprOf<Style>
		return switch props.expr {
			case EObjectDecl(_) if (grid(props) || sticky(props)): macro {
					${grid(props) ? macro helder.engine.ui.Grids.use() : macro null};
					${sticky(props) ? macro helder.engine.ui.Page.useMovers() : macro null};
					helder.engine.ui.Style.intern(${typed(props)});
				};
			case EObjectDecl(_): macro helder.engine.ui.Style.intern(${typed(props)});
			case _: macro helder.engine.ui.Style.ofProps($props);
		}

	// (a style of props an object read when the program runs)
	public static function ofProps(props:StyleProps):Style
		return intern(Props.from(props));

	// (props made typed: the one of the same before, else a style of them)
	@:noCompletion public static function intern(p:Props):Style {
		tokens = false;
		var k = write(p);
		var s = interned.get(k);
		if (s != null) return s;
		// (parsed now: a mistake throws where it is written, not where it is resolved)
		if (p.fontFeatureSettings != null) helder.engine.text.FontFeature.parse(p.fontFeatureSettings);
		// (styles made of values that change every frame, a dragged width's: forgotten past a bound, their nodes
		// keeping theirs, only sharing lost)
		if (internedCount >= BOUND) {
			interned.clear();
			internedCount = 0;
		}
		interned.set(k, s = new Style(p, k, tokens || dark(p)));
		internedCount++;
		return s;
	}

	@:allow(helder.engine.ui, helder.platform) static inline var BOUND = 4096;

	// This style with p over it (a variant's too: merged); p a literal, an object, or a Style.
	public macro function with(self:haxe.macro.Expr, p:haxe.macro.Expr):haxe.macro.Expr.ExprOf<Style>
		return switch p.expr {
			case EObjectDecl(_) if (grid(p)): macro {
					helder.engine.ui.Grids.use();
					$self.over(${typed(p)});
				};
			case EObjectDecl(_): macro $self.over(${typed(p)});
			case _ if (isStyle(p)): macro $self.over(($p : helder.engine.ui.Style).props);
			case _: macro $self.over(helder.engine.ui.Style.Props.from($p));
		}

	// This style with typed props over it.
	@:noCompletion public function over(p:Props):Style
		return intern(merge(props, p));

	#if macro
	// (a literal as typed fields: each name one of Props', its value typed as that field is, where it is written)
	static function typed(e:Expr):Expr {
		var fields = switch e.expr {
			case EObjectDecl(f): f;
			case _: return macro helder.engine.ui.Style.Props.from($e);
		}
		// (a name no caller's value reads: `height: p.height` read this p)
		var sets = [macro var __props = new helder.engine.ui.Style.Props()];
		for (f in fields) {
			var n = f.field, v = f.expr;
			if (VARIANTS.indexOf(n) >= 0) sets.push(macro @:pos(v.pos) __props.$n = ${typed(v)}) else if (n == "group") sets.push(macro @:pos(v.pos) __props.group = ${group(v)}) else if (FIELDS.indexOf(n) >= 0)
				sets.push(macro @:pos(v.pos) __props.$n = $v) else Context.error('helder.engine.ui: a style has no field $n' + near(n), v.pos);
		}
		sets.push(macro __props);
		return macro @:pos(e.pos) $b{sets};
	}

	// (a literal with a position that may be sticky, its variants' too: movers linked where it is written)
	static function sticky(e:Expr):Bool {
		var fields = switch e.expr {
			case EObjectDecl(f): f;
			case _: return false;
		}
		for (f in fields)
			if (sticky(f.expr) || f.field == "position" && switch f.expr.expr {
				case EConst(CIdent("Relative" | "Absolute" | "null")): false;
				case EField(_, "Relative" | "Absolute"): false;
				case _: true;
			}) return true;
		return false;
	}

	// (a literal that says grid, its variants' too: grid layout linked where it is written)
	static function grid(e:Expr):Bool {
		var fields = switch e.expr {
			case EObjectDecl(f): f;
			case _: return false;
		}
		for (f in fields)
			if (StringTools.startsWith(f.field, "grid") || grid(f.expr) || f.field == "display" && gridValue(f.expr)) return true;
		return false;
	}

	// (a display that may be grid: any but a literal flex, block or none)
	static function gridValue(e:Expr):Bool
		return switch e.expr {
			case EConst(CIdent("Flex" | "Block" | "None" | "null")) | EConst(CString("flex" | "block" | "none", _)): false;
			case EField({expr: EConst(CIdent("Display"))} | {expr: EField(_, "Display")}, "Flex" | "Block" | "None"): false;
			case EParenthesis(x) | ECheckType(x, _) | EMeta(_, x): gridValue(x);
			case ETernary(_, a, b) | EIf(_, a, b) if (b != null): gridValue(a) || gridValue(b);
			case _: true;
		}

	static function group(e:Expr):Expr {
		var fields = switch e.expr {
			case EObjectDecl(f): f;
			case _: Context.error("helder.engine.ui: a style's group is a literal of its states' styles", e.pos);
		}
		var sets = [macro var __group = new helder.engine.ui.Style.GroupProps()];
		for (f in fields) {
			var n = f.field;
			if (GROUP_STATES.indexOf(n) < 0) Context.error('helder.engine.ui: a group has no state $n (${GROUP_STATES.join(", ")})', f.expr.pos);
			sets.push(macro __group.$n = ${typed(f.expr)});
		}
		sets.push(macro __group);
		return macro $b{sets};
	}

	static function isStyle(e:Expr):Bool
		return try switch Context.follow(Context.typeof(e)) {
			case TInst(_.get() => c, _): c.name == "Style" && c.pack.join(".") == "helder.ui";
			case _: false;
		} catch (_:Dynamic) false;

	// (the field meant: one a letter or two away)
	static function near(n:String):String {
		for (f in FIELDS.concat(VARIANTS)) if (StringTools.startsWith(f.toLowerCase(), n.toLowerCase().substr(0, 3))) return '; did you mean $f?';
		return "";
	}
	static final FIELDS = ["display", "flexDirection", "flexWrap", "alignItems", "alignSelf", "justifyContent", "alignContent", "flexGrow", "flexShrink", "flexBasis", "gap", "rowGap", "columnGap", "width", "height", "minWidth", "minHeight", "maxWidth", "maxHeight", "padding", "margin", "borderWidth", "borderColor", "borderStyle", "borderRadius", "background", "shadows", "outline", "opacity", "overflow", "position", "top", "right", "bottom", "left", "zIndex", "color", "fontSize", "fontWeight", "fontFamily", "fontStyle", "lineHeight", "letterSpacing", "textAlign", "textWrap", "textOverflow", "lineClamp", "textDecoration", "cursor", "pointerEvents", "direction", "fontVariantNumeric", "aspectRatio", "scrollbarWidth", "justifyItems", "justifySelf", "gridTemplateColumns", "gridTemplateRows", "gridTemplateAreas", "gridAutoColumns", "gridAutoRows", "gridAutoFlow", "gridColumn", "gridRow", "gridArea", "visibility", "userSelect", "textTransform", "wordSpacing", "overflowWrap", "wordBreak", "hyphens", "fontFeatureSettings", "order", "boxSizing", "overflowX", "overflowY", "verticalAlign", "listStyleType", "touchAction", "textDecorationColor", "textDecorationThickness", "textUnderlineOffset", "fieldSizing", "outlineStyle", "scrollbarColor", "scrollbarTrackColor", "textShadow", "transform", "transformOrigin", "transition", "backgroundImage"];
	static final VARIANTS = ["hover", "pressed", "focus", "disabled", "selected", "checked", "mixed", "placeholder", "dark"];
	static final GROUP_STATES = ["hover", "pressed", "focus", "disabled", "selected", "checked", "mixed"];
	#end

	// a state's bit (Node.state's): hover, pressed, focus, disabled, selected, checked, placeholder; a group's, it shifted by GROUP
	public static inline var HOVER = 1;
	public static inline var PRESSED = 2;
	public static inline var FOCUS = 4;
	public static inline var DISABLED = 8;
	public static inline var SELECTED = 16;
	public static inline var CHECKED = 32;
	public static inline var PLACEHOLDER = 64;
	public static inline var MIXED = 128;
	public static inline var GROUP = 8;
	// (passed down with the group's states, what it inherits besides its text: an ancestor's pointerEvents None,
	// its visibility Hidden)
	@:allow(helder.engine.ui, helder.platform) static inline var PASS = 1 << 12;
	@:allow(helder.engine.ui, helder.platform) static inline var HIDE = 1 << 13;

	// (what it says in states: its own (mask's low bits) and its group's (shifted by GROUP), the variants over it
	// in order; dark: the theme's tone)
	public function at(mask:Int, dark = false):Props {
		var p = props;
		if (mask == 0 && (!dark || p.dark == null)) return p;
		return apply(p, mask, dark);
	}

	// (p in states: its variants over it, each with its own variants (selected: {hover: ...}) applied first)
	static function apply(p:Props, mask:Int, dark:Bool):Props {
		var out = p;
		inline function over(bit:Int, v:Null<Props>)
			if (mask & bit != 0 && v != null) out = merge(out, apply(v, mask, dark));
		if (dark && p.dark != null) out = merge(out, apply(p.dark, mask, dark));
		var g = p.group;
		if (g != null) {
			over(HOVER << GROUP, g.hover);
			over(PRESSED << GROUP, g.pressed);
			over(FOCUS << GROUP, g.focus);
			over(DISABLED << GROUP, g.disabled);
			over(SELECTED << GROUP, g.selected);
			over(CHECKED << GROUP, g.checked);
			over(MIXED << GROUP, g.mixed);
		}
		over(HOVER, p.hover);
		over(PRESSED, p.pressed);
		over(FOCUS, p.focus);
		over(DISABLED, p.disabled);
		over(SELECTED, p.selected);
		over(CHECKED, p.checked);
		over(MIXED, p.mixed);
		over(PLACEHOLDER, p.placeholder);
		return out;
	}

	// (the states it has a variant for: what a change of the others leaves it as it is)
	public var states(get, never):Int;

	function get_states():Int
		return statesOf(props);

	// (the states p has a variant for, its variants' variants' too)
	static function statesOf(p:Null<Props>):Int {
		if (p == null) return 0;
		var m = 0;
		inline function has(bit:Int, v:Null<Props>)
			if (v != null) m |= bit | statesOf(v);
		has(HOVER, p.hover);
		has(PRESSED, p.pressed);
		has(FOCUS, p.focus);
		has(DISABLED, p.disabled);
		has(SELECTED, p.selected);
		has(CHECKED, p.checked);
		has(MIXED, p.mixed);
		has(PLACEHOLDER, p.placeholder);
		if (p.dark != null) m |= statesOf(p.dark);
		var g = p.group;
		if (g != null) {
			has(HOVER << GROUP, g.hover);
			has(PRESSED << GROUP, g.pressed);
			has(FOCUS << GROUP, g.focus);
			has(DISABLED << GROUP, g.disabled);
			has(SELECTED << GROUP, g.selected);
			has(CHECKED << GROUP, g.checked);
			has(MIXED << GROUP, g.mixed);
		}
		return m;
	}

	// (b over a, field by field; variants merged too)
	@:noCompletion public static function merge(a:Props, b:Props):Props {
		var o = new Props();
		o.display = or(b.display, a.display);
		o.flexDirection = or(b.flexDirection, a.flexDirection);
		o.flexWrap = or(b.flexWrap, a.flexWrap);
		o.alignItems = or(b.alignItems, a.alignItems);
		o.alignSelf = or(b.alignSelf, a.alignSelf);
		o.justifyContent = or(b.justifyContent, a.justifyContent);
		o.alignContent = or(b.alignContent, a.alignContent);
		o.flexGrow = or(b.flexGrow, a.flexGrow);
		o.flexShrink = or(b.flexShrink, a.flexShrink);
		o.flexBasis = or(b.flexBasis, a.flexBasis);
		o.gap = or(b.gap, a.gap);
		o.rowGap = or(b.rowGap, or(b.gap, a.rowGap));
		o.columnGap = or(b.columnGap, or(b.gap, a.columnGap));
		o.width = or(b.width, a.width);
		o.height = or(b.height, a.height);
		o.minWidth = or(b.minWidth, a.minWidth);
		o.minHeight = or(b.minHeight, a.minHeight);
		o.maxWidth = or(b.maxWidth, a.maxWidth);
		o.maxHeight = or(b.maxHeight, a.maxHeight);
		o.padding = or(b.padding, a.padding);
		o.margin = or(b.margin, a.margin);
		o.borderWidth = or(b.borderWidth, a.borderWidth);
		o.borderColor = or(b.borderColor, a.borderColor);
		o.borderStyle = or(b.borderStyle, a.borderStyle);
		o.borderRadius = or(b.borderRadius, a.borderRadius);
		o.background = or(b.background, a.background);
		o.shadows = or(b.shadows, a.shadows);
		o.outline = or(b.outline, a.outline);
		o.opacity = or(b.opacity, a.opacity);
		o.overflow = or(b.overflow, a.overflow);
		o.position = or(b.position, a.position);
		o.top = or(b.top, a.top);
		o.right = or(b.right, a.right);
		o.bottom = or(b.bottom, a.bottom);
		o.left = or(b.left, a.left);
		o.zIndex = or(b.zIndex, a.zIndex);
		o.color = or(b.color, a.color);
		o.fontSize = or(b.fontSize, a.fontSize);
		o.fontWeight = or(b.fontWeight, a.fontWeight);
		o.fontFamily = or(b.fontFamily, a.fontFamily);
		o.fontStyle = or(b.fontStyle, a.fontStyle);
		o.lineHeight = or(b.lineHeight, a.lineHeight);
		o.letterSpacing = or(b.letterSpacing, a.letterSpacing);
		o.textAlign = or(b.textAlign, a.textAlign);
		o.textWrap = or(b.textWrap, a.textWrap);
		o.textOverflow = or(b.textOverflow, a.textOverflow);
		o.lineClamp = or(b.lineClamp, a.lineClamp);
		o.textDecoration = or(b.textDecoration, a.textDecoration);
		o.cursor = or(b.cursor, a.cursor);
		o.pointerEvents = or(b.pointerEvents, a.pointerEvents);
		o.direction = or(b.direction, a.direction);
		o.fontVariantNumeric = or(b.fontVariantNumeric, a.fontVariantNumeric);
		o.aspectRatio = or(b.aspectRatio, a.aspectRatio);
		o.scrollbarWidth = or(b.scrollbarWidth, a.scrollbarWidth);
		o.justifyItems = or(b.justifyItems, a.justifyItems);
		o.justifySelf = or(b.justifySelf, a.justifySelf);
		o.gridTemplateColumns = or(b.gridTemplateColumns, a.gridTemplateColumns);
		o.gridTemplateRows = or(b.gridTemplateRows, a.gridTemplateRows);
		o.gridTemplateAreas = or(b.gridTemplateAreas, a.gridTemplateAreas);
		o.gridAutoColumns = or(b.gridAutoColumns, a.gridAutoColumns);
		o.gridAutoRows = or(b.gridAutoRows, a.gridAutoRows);
		o.gridAutoFlow = or(b.gridAutoFlow, a.gridAutoFlow);
		o.gridColumn = or(b.gridColumn, a.gridColumn);
		o.gridRow = or(b.gridRow, a.gridRow);
		o.gridArea = or(b.gridArea, a.gridArea);
		o.visibility = or(b.visibility, a.visibility);
		o.userSelect = or(b.userSelect, a.userSelect);
		o.textTransform = or(b.textTransform, a.textTransform);
		o.wordSpacing = or(b.wordSpacing, a.wordSpacing);
		o.overflowWrap = or(b.overflowWrap, a.overflowWrap);
		o.wordBreak = or(b.wordBreak, a.wordBreak);
		o.hyphens = or(b.hyphens, a.hyphens);
		o.fontFeatureSettings = or(b.fontFeatureSettings, a.fontFeatureSettings);
		o.order = or(b.order, a.order);
		o.boxSizing = or(b.boxSizing, a.boxSizing);
		o.overflowX = or(b.overflowX, a.overflowX);
		o.overflowY = or(b.overflowY, a.overflowY);
		o.verticalAlign = or(b.verticalAlign, a.verticalAlign);
		o.listStyleType = or(b.listStyleType, a.listStyleType);
		o.touchAction = or(b.touchAction, a.touchAction);
		o.textDecorationColor = or(b.textDecorationColor, a.textDecorationColor);
		o.textDecorationThickness = or(b.textDecorationThickness, a.textDecorationThickness);
		o.textUnderlineOffset = or(b.textUnderlineOffset, a.textUnderlineOffset);
		o.fieldSizing = or(b.fieldSizing, a.fieldSizing);
		o.outlineStyle = or(b.outlineStyle, a.outlineStyle);
		o.scrollbarColor = or(b.scrollbarColor, a.scrollbarColor);
		o.scrollbarTrackColor = or(b.scrollbarTrackColor, a.scrollbarTrackColor);
		o.textShadow = or(b.textShadow, a.textShadow);
		o.transform = or(b.transform, a.transform);
		o.transformOrigin = or(b.transformOrigin, a.transformOrigin);
		o.transition = or(b.transition, a.transition);
		o.backgroundImage = or(b.backgroundImage, a.backgroundImage);
		o.hover = both(a.hover, b.hover);
		o.pressed = both(a.pressed, b.pressed);
		o.focus = both(a.focus, b.focus);
		o.disabled = both(a.disabled, b.disabled);
		o.selected = both(a.selected, b.selected);
		o.checked = both(a.checked, b.checked);
		o.mixed = both(a.mixed, b.mixed);
		o.placeholder = both(a.placeholder, b.placeholder);
		o.dark = both(a.dark, b.dark);
		o.group = a.group == null ? b.group : b.group == null ? a.group : {
			var g = new GroupProps();
			g.hover = both(a.group.hover, b.group.hover);
			g.pressed = both(a.group.pressed, b.group.pressed);
			g.focus = both(a.group.focus, b.group.focus);
			g.disabled = both(a.group.disabled, b.group.disabled);
			g.selected = both(a.group.selected, b.group.selected);
			g.checked = both(a.group.checked, b.group.checked);
			g.mixed = both(a.group.mixed, b.group.mixed);
			g;
		}
		return o;
	}

	static function both(a:Null<Props>, b:Null<Props>):Null<Props>
		return a == null ? b : b == null ? a : merge(a, b);

	// (not `b ?? a`: Haxe types that T for some abstracts, depending on what it typed first, and a null Int or
	// Float one read as T is 0)
	static inline function or<T>(b:Null<T>, a:Null<T>):Null<T>
		return b != null ? b : a;

	// (what it says written out: its key. Floats as their bits or integers:
	// hxmc's Float to String throws in a static initializer, where styles are
	// made)
	@:allow(helder.engine.ui, helder.platform) static function write(p:Null<Props>):String {
		if (p == null) return "";
		var out = new StringBuf();
		if (p.display != null) word(out, "d", p.display);
		if (p.flexDirection != null) word(out, "fd", p.flexDirection);
		if (p.flexWrap != null) word(out, "fw", p.flexWrap);
		if (p.alignItems != null) word(out, "ai", p.alignItems);
		if (p.alignSelf != null) word(out, "as", p.alignSelf);
		if (p.justifyContent != null) word(out, "jc", p.justifyContent);
		if (p.alignContent != null) word(out, "ac", p.alignContent);
		if (p.flexGrow != null) num(out, "fg", p.flexGrow);
		if (p.flexShrink != null) num(out, "fs", p.flexShrink);
		if (p.flexBasis != null) size(out, "fb", p.flexBasis);
		if (p.gap != null) num(out, "g", p.gap);
		if (p.rowGap != null) num(out, "rg", p.rowGap);
		if (p.columnGap != null) num(out, "cg", p.columnGap);
		if (p.width != null) size(out, "w", p.width);
		if (p.height != null) size(out, "h", p.height);
		if (p.minWidth != null) size(out, "mw", p.minWidth);
		if (p.minHeight != null) size(out, "mh", p.minHeight);
		if (p.maxWidth != null) size(out, "xw", p.maxWidth);
		if (p.maxHeight != null) size(out, "xh", p.maxHeight);
		if (p.padding != null) edges(out, "p", p.padding);
		if (p.margin != null) edges(out, "m", p.margin);
		if (p.borderWidth != null) edges(out, "bw", p.borderWidth);
		if (p.borderColor != null) tint(out, "bc", p.borderColor);
		if (p.borderStyle != null) word(out, "bs", p.borderStyle);
		if (p.borderRadius != null) edges(out, "br", p.borderRadius);
		if (p.background != null) tint(out, "bg", p.background);
		// (none, [], is a value of its own: it stops a state's or a parent's)
		if (p.shadows != null) word(out, "sh", p.shadows.length);
		if (p.shadows != null) for (sh in p.shadows) {
			out.add("sh");
			edges(out, sh.inset == true ? "i" : "", [sh.x, sh.y, sh.blur ?? 0, sh.spread ?? 0]);
			tint(out, "", sh.color);
		}
		if (p.outline != null) {
			var o = p.outline;
			edges(out, "ol" + (o.style ?? Solid), [o.width, o.offset ?? 0]);
			tint(out, "", o.color);
		}
		if (p.opacity != null) num(out, "o", p.opacity);
		if (p.overflow != null) word(out, "ov", p.overflow);
		if (p.position != null) word(out, "pos", p.position);
		if (p.top != null) size(out, "t", p.top);
		if (p.right != null) size(out, "r", p.right);
		if (p.bottom != null) size(out, "b", p.bottom);
		if (p.left != null) size(out, "l", p.left);
		if (p.zIndex != null) word(out, "z", p.zIndex);
		if (p.color != null) tint(out, "c", p.color);
		if (p.fontSize != null) num(out, "fz", p.fontSize);
		if (p.fontWeight != null) word(out, "fwt", p.fontWeight);
		if (p.fontFamily != null) word(out, "ff", p.fontFamily);
		if (p.fontStyle != null) word(out, "fst", p.fontStyle);
		if (p.lineHeight != null) num(out, "lh", p.lineHeight);
		if (p.letterSpacing != null) num(out, "ls", p.letterSpacing);
		if (p.textAlign != null) word(out, "ta", p.textAlign);
		if (p.textWrap != null) word(out, "wr", p.textWrap);
		if (p.textOverflow != null) word(out, "to", p.textOverflow);
		if (p.lineClamp != null) word(out, "lc", p.lineClamp);
		if (p.textDecoration != null) word(out, "td", p.textDecoration);
		if (p.cursor != null) word(out, "cu", p.cursor);
		if (p.pointerEvents != null) word(out, "pe", p.pointerEvents);
		if (p.direction != null) word(out, "dir", p.direction);
		if (p.fontVariantNumeric != null) word(out, "fvn", p.fontVariantNumeric);
		if (p.aspectRatio != null) num(out, "ar", p.aspectRatio);
		if (p.scrollbarWidth != null) word(out, "sbw", p.scrollbarWidth);
		if (p.justifyItems != null) word(out, "ji", p.justifyItems);
		if (p.justifySelf != null) word(out, "js", p.justifySelf);
		if (p.gridTemplateColumns != null) word(out, "gtc", p.gridTemplateColumns);
		if (p.gridTemplateRows != null) word(out, "gtr", p.gridTemplateRows);
		if (p.gridTemplateAreas != null) word(out, "gta", p.gridTemplateAreas);
		if (p.gridAutoColumns != null) word(out, "gac", p.gridAutoColumns);
		if (p.gridAutoRows != null) word(out, "gar", p.gridAutoRows);
		if (p.gridAutoFlow != null) word(out, "gaf", p.gridAutoFlow);
		if (p.gridColumn != null) word(out, "gc", p.gridColumn);
		if (p.gridRow != null) word(out, "gr", p.gridRow);
		if (p.gridArea != null) word(out, "ga", p.gridArea);
		if (p.visibility != null) word(out, "vis", p.visibility);
		if (p.userSelect != null) word(out, "us", p.userSelect);
		if (p.textTransform != null) word(out, "ttf", p.textTransform);
		if (p.wordSpacing != null) num(out, "ws", p.wordSpacing);
		if (p.overflowWrap != null) word(out, "ow", p.overflowWrap);
		if (p.wordBreak != null) word(out, "wbk", p.wordBreak);
		if (p.hyphens != null) word(out, "hyp", p.hyphens);
		if (p.fontFeatureSettings != null) word(out, "ffs", p.fontFeatureSettings);
		if (p.order != null) word(out, "ord", p.order);
		if (p.boxSizing != null) word(out, "bsz", p.boxSizing);
		if (p.overflowX != null) word(out, "ovx", p.overflowX);
		if (p.overflowY != null) word(out, "ovy", p.overflowY);
		if (p.verticalAlign != null) word(out, "va", p.verticalAlign);
		if (p.listStyleType != null) word(out, "lst", p.listStyleType);
		if (p.touchAction != null) word(out, "ta", p.touchAction);
		if (p.textDecorationColor != null) tint(out, "tdc", p.textDecorationColor);
		if (p.textDecorationThickness != null) num(out, "tdt", p.textDecorationThickness);
		if (p.textUnderlineOffset != null) num(out, "tuo", p.textUnderlineOffset);
		if (p.fieldSizing != null) word(out, "fsz", p.fieldSizing);
		if (p.outlineStyle != null) word(out, "os", p.outlineStyle);
		if (p.scrollbarColor != null) tint(out, "sbc", p.scrollbarColor);
		if (p.scrollbarTrackColor != null) tint(out, "sbt", p.scrollbarTrackColor);
		if (p.textShadow != null) word(out, "tsh", p.textShadow.length);
		if (p.textShadow != null) for (sh in p.textShadow) {
			out.add("tsh");
			edges(out, "", [sh.x, sh.y, sh.blur ?? 0, sh.spread ?? 0]);
			tint(out, "", sh.color);
		}
		if (p.transform != null) word(out, "tf", @:privateAccess p.transform.key());
		if (p.transformOrigin != null) for (d in p.transformOrigin) size(out, "tfo", switch (d : helder.engine.ui.DimValue) {
			case Px(v): Px(v);
			case Percent(v): Percent(v);
			case _: Auto;
		});
		if (p.transition != null) word(out, "tr", @:privateAccess p.transition.key());
		if (p.backgroundImage != null) word(out, "bgi", @:privateAccess p.backgroundImage.key());
		inline function sub(name:String, v:Null<Props>)
			if (v != null) {
				out.add(name);
				out.add("{");
				out.add(write(v));
				out.add("}");
			}
		sub("hover", p.hover);
		sub("pressed", p.pressed);
		sub("focus", p.focus);
		sub("disabled", p.disabled);
		sub("selected", p.selected);
		sub("checked", p.checked);
		sub("mixed", p.mixed);
		sub("placeholder", p.placeholder);
		sub("dark", p.dark);
		var g = p.group;
		if (g != null) {
			out.add("group{");
			sub("hover", g.hover);
			sub("pressed", g.pressed);
			sub("focus", g.focus);
			sub("disabled", g.disabled);
			sub("selected", g.selected);
			sub("checked", g.checked);
			sub("mixed", g.mixed);
			out.add("}");
		}
		return out.toString();
	}

	// (a token seen by the last write)
	static var tokens = false;

	// (a dark variant anywhere in it)
	static function dark(p:Null<Props>):Bool {
		if (p == null) return false;
		if (p.dark != null) return true;
		for (v in [p.hover, p.pressed, p.focus, p.disabled, p.selected, p.checked, p.placeholder]) if (dark(v)) return true;
		var g = p.group;
		return g != null && (dark(g.hover) || dark(g.pressed) || dark(g.focus) || dark(g.disabled) || dark(g.selected) || dark(g.checked));
	}

	static function word(out:StringBuf, k:String, v:Any) {
		out.add(k);
		out.add("=");
		out.add(v);
		out.add(";");
	}

	static function float(out:StringBuf, v:Float) {
		if (Pixels.isToken(v)) tokens = true;
		var i = Std.int(v);
		if (i == v) out.add(i) else {
			var b = haxe.io.FPHelper.doubleToI64(v);
			out.add("~");
			out.add(b.high);
			out.add(":");
			out.add(b.low);
		}
	}

	static function num(out:StringBuf, k:String, v:Float) {
		out.add(k);
		out.add("=");
		float(out, v);
		out.add(";");
	}

	static function size(out:StringBuf, k:String, v:Len) {
		out.add(k);
		switch v {
			case Px(n):
				out.add("=");
				float(out, n);
			case Percent(n):
				out.add("%");
				float(out, n);
			case Calc(n):
				out.add("=");
				out.add(helder.core.css.CssCalc.serialize(n));
			case Auto:
				out.add("=a");
		}
		out.add(";");
	}

	static function edges(out:StringBuf, k:String, v:Array<Float>) {
		out.add(k);
		out.add("=");
		for (e in v) {
			float(out, e);
			out.add(",");
		}
		out.add(";");
	}

	static function tint(out:StringBuf, k:String, v:TintValue) {
		out.add(k);
		switch v {
			case Plain(c):
				out.add("=");
				out.add(c);
			case Token(name):
				tokens = true;
				out.add("$");
				out.add(name);
			case Current:
				out.add("=current");
		}
		out.add(";");
	}
}
