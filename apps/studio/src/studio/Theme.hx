package studio;

import helder.gfx.Color;
import helder.ui.Node;
import helder.ui.Style;
import helder.ui.Token;
import helder.ui.controls.Look;

// The studio's look, every value of it here (README.md's "Look"): near
// neutral darks, a hint of cool (the canvas darkest, the panels a step up,
// fields and hovers above), text in three greys, crisp at the top; one blue
// accent for what is current or acts (the selection, its handles, guides,
// focus, Play, the switch's side; the current page, layer, file and tab a
// tint of it, their icons in it); files' icons a quiet hue by kind. The
// panels flush with the window, a hairline between them and the canvas;
// dense: 12-point type, 24-point rows, fields with their label inside;
// hierarchy by weight and grey, not boxes; radii 4 and 6; no shadow but a
// popover's. State changes at once: motion only where something moves
// (the camera, a phone's sheet, Play opening). Hanken Grotesk for the
// interface, Geist Mono for values. Dark first: the theme's light colours
// are its dark ones until a light theme is made from the same tokens.
class Theme {
	// the fonts (apps/studio/fonts, added at start: Main.fonts)
	public static inline var UI = "Hanken Grotesk";
	public static inline var CODE = "Geist Mono";

	// type: sizes (points) and weights; the phone bar's labels and shortcuts the smallest
	public static inline var BODY = 12;
	public static inline var SMALL = 11;
	public static inline var CAPS = 10;
	public static inline var MEDIUM = 500;
	// the code view's size and line
	public static inline var CODE_SIZE = 12;
	public static inline var CODE_LINE = 18;

	// radii: controls (fields, buttons, rows), what floats (the command
	// field, menus, the prompt bar), a phone's sheet
	public static inline var RADIUS = 4;
	public static inline var RADIUS_M = 6;
	public static inline var RADIUS_L = 10;
	// icons' size (Icons: Lucide's, 24 by 24, drawn at 16, 14 or 12)
	public static inline var ICON = 16;
	public static inline var ICON_S = 14;
	public static inline var ICON_XS = 12;

	// the layout: the panels' widths, the toolbar's height (the sidebar's
	// top row the same: one hairline across), a panel's inset
	public static inline var SIDEBAR = 240;
	public static inline var HEADER = 40;
	public static inline var INSPECTOR = 256;
	public static inline var PAD = 12;
	// a row of the sidebar's tree and layers, an inspector's field, a button
	public static inline var ROW = 24;
	public static inline var LAYER = 22;
	public static inline var FIELD = 24;
	public static inline var BUTTON = 26;
	// on a phone (narrower than helder.ui's md): rows and fields a finger's
	public static inline var TOUCH_ROW = 32;
	public static inline var TOUCH_FIELD = 30;
	public static inline var ASK = 520;
	// the canvas' room kept for the prompt bar (below), the frames' captions (above)
	public static inline var ASK_SPACE = 64;
	public static inline var TITLES = 30;

	// compact: a window narrower than this (a phone, a tablet upright) has
	// its panels as sheets over the canvas (Sheets): a sheet peeking this
	// tall (its handle and its first row), the bar switching them, the top
	// bar (where you are, undo, Play)
	public static inline var COMPACT = 900;
	public static inline var SHEET_PEEK = 84;
	public static inline var BAR = 56;
	public static inline var TOPBAR = 44;

	// the canvas: gaps between screens and flows; the zoom's spring, short
	// (the camera's travel the one motion followed on the desktop)
	public static inline var SCREEN_GAP = 40;
	public static inline var FLOW_GAP = 170;
	public static final ZOOM = helder.ui.motion.Curve.spring(0.3, 0);
	// the selection's handles (white squares edged in the accent)
	public static inline var HANDLE = 7;
	// the one shadow: what pops over (a menu, the command list, a phone's sheet)
	public static final POPOVER:Array<ShadowLayer> = [{x: 0, y: 12, blur: 32, color: Color.rgba(0, 0.45)}];
	public static final SHEET_SHADOW:Array<ShadowLayer> = [{x: 0, y: -8, blur: 24, color: Color.rgba(0, 0.35)}];
	// the agents' colours (Presence: one each, in order of arrival), apart
	// from the selection's blue, mid tones that read on a light screen and
	// on the canvas
	public static final AGENTS = ["#e8875b", "#4fd1a5", "#ec4899", "#8b5cf6", "#06b6d4", "#f59e0b"];

	// the watched shell (Watch, Chat): the chat column's width, the blank
	// sheet's prompt's, a card's and the input's radius, a chip's; the dot
	// grid's step
	public static inline var CHAT = 380;
	public static inline var BLANK = 640;
	public static inline var CARD = 12;
	public static inline var CHIP = 6;
	public static inline var DOTS = 24;
	// a <Group>'s frames apart, its title's size (Board)
	public static inline var GROUP_GAP = 28;
	public static inline var GROUP_TITLE = 15;
	// the chat's type: 13 points, a line of 1.55
	public static inline var CHAT_SIZE = 13;

	public static final colors:Map<String, Color> = withKinds(withCode([
		// the darks, near neutral (a hint of cool): the canvas under everything, the cards, fields, hovers, what is pressed
		"canvas" => Color.parse("#0b0b0d"),
		// the agents' work on the canvas (Feedback): a frame not drawn yet (a
		// skeleton) and its shimmer, the text on an agent's colour (its name tag)
		"skeleton" => Color.parse("#1a1a1e"),
		"shimmer" => Color.parse("#25252b"),
		"on-agent" => Color.parse("#1a0f08"),
		"bg" => Color.parse("#141416"),
		"well" => Color.parse("#1c1c1f"),
		"hover" => Color.parse("#232326"),
		"active" => Color.parse("#2c2c30"),
		// what is current (a file, a layer, a sheet's tab, the switch's side): a tint of the accent
		"on" => Color.parse("rgba(59, 130, 246, 0.16)"),
		"on-hover" => Color.parse("rgba(59, 130, 246, 0.22)"),
		// hairlines: a card's edge, between sections; a frame's outline
		"line" => Color.parse("rgba(255, 255, 255, 0.07)"),
		"edge" => Color.parse("rgba(255, 255, 255, 0.14)"),
		// text: primary, secondary, quiet (greys, near white at the top)
		"fg" => Color.parse("#f0f0f2"),
		"fg2" => Color.parse("#a3a3aa"),
		"fg3" => Color.parse("#66666d"),
		// the accent, kept for few things: the selection, its handles, focus, Play; soft, its fill behind text; on it, white
		"accent" => Color.parse("#3b82f6"),
		"accent-hover" => Color.parse("#4b8ef7"),
		"accent-soft" => Color.parse("rgba(59, 130, 246, 0.16)"),
		"accent-fg" => Color.parse("#ffffff"),
		// the accent as ink on the darks (a current icon, the switch's word): lighter, to read at 14 points
		"accent-ink" => Color.parse("#7eaaf8"),
		// focus: a ring in the accent
		"focus" => Color.parse("rgba(59, 130, 246, 0.7)"),
		// the selection: the accent; a dark hairline outside it, for a node selected on a light screen
		"sel" => Color.parse("#3b82f6"),
		"sel-soft" => Color.parse("rgba(59, 130, 246, 0.28)"),
		"sel-halo" => Color.parse("rgba(0, 0, 0, 0.45)"),
		// the code's hues, quieter: less saturated, tuned to the neutral darks
		"violet" => Color.parse("#b9aee0"),
		"blue" => Color.parse("#93b0dc"),
		"teal" => Color.parse("#8cc4c4"),
		"green" => Color.parse("#a8c9a0"),
		"orange" => Color.parse("#dfae8c"),
		"sand" => Color.parse("#dcc994"),
		"rose" => Color.parse("#dba7b6"),
		"red" => Color.parse("#ec8383"),
		// the watched shell's (the boards'): the ground and its dots, the chat
		// column, cards and the input, hairlines, text in four greys, the
		// user's bubble and a chip's fill, the header's tab
		"ground" => Color.parse("#0f0f11"),
		"dots" => Color.parse("#25252b"),
		"chat" => Color.parse("#111114"),
		"card" => Color.parse("#17171a"),
		"hair" => Color.parse("#1f1f24"),
		"hair2" => Color.parse("#26262c"),
		"ink" => Color.parse("#ececef"),
		"ink2" => Color.parse("#c4c4cc"),
		"ink3" => Color.parse("#8b8b94"),
		"dim" => Color.parse("#6b6b73"),
		"bubble" => Color.parse("#1f1f24"),
		"tab" => Color.parse("#1a1a1e"),
		// a failed build (its chip by each live frame's caption): the red, on a tint of it
		"error" => Color.parse("#ec8383"),
		"error-soft" => Color.parse("rgba(236, 131, 131, 0.16)"),
	]));

	// files' icons by kind (FileView.hue): the code's hues, a design's violet,
	// a story's orange, code blue, an image green; folders and the rest grey
	static function withKinds(m:Map<String, Color>):Map<String, Color> {
		var by = [
			"dir" => "fg3", "design" => "violet", "story" => "orange", "code" => "blue", "image" => "green", "font" => "rose", "model" => "teal",
			"audio" => "sand", "other" => "fg3",
		];
		for (k => v in by) m.set("kind-" + k, m.get(v));
		return m;
	}

	// the code view's colours (helder.ui.code's CodeTheme tokens): its chrome the
	// studio's darks, its words in the code's hues, its selection and marks the accent's
	static function withCode(m:Map<String, Color>):Map<String, Color> {
		var by = [
			"background" => "bg", "gutter" => "bg", "panel" => "bg", "tooltip" => "well", "current-line" => "well", "panel-border" => "line",
			"indent-guide" => "line", "whitespace" => "fg3", "foreground" => "fg", "keyword" => "violet", "tag" => "blue", "type" => "sand", "function" => "teal",
			"string" => "green", "number" => "orange", "attribute" => "rose", "comment" => "fg3", "punctuation" => "fg2", "line-number" => "fg3",
			"line-number-active" => "fg2", "cursor" => "accent", "selection" => "sel-soft", "find-match" => "accent-soft", "find-current" => "sel",
			"error" => "red", "warning" => "sand", "info" => "fg3",
		];
		for (k => v in by) m.set("code-" + k, m.get(v));
		return m;
	}

	// a token's colour
	public static inline function c(name:String):Color
		return colors.get(name);

	// the colours as a theme's tokens (the code view's, CodeTheme's, among
	// them) and the rows' and fields' heights; touch: a finger's, a window
	// narrower than helder.ui's md (768); light and dark alike
	public static final tokens = theme(false);
	public static final touch = theme(true);

	// the theme of a window this wide
	public static function at(width:Float):helder.ui.Theme
		return width < 768 ? touch : tokens;

	static function theme(touch:Bool):helder.ui.Theme {
		var values:Map<String, Float> = [for (k => v in colors) k => ((v : Int) : Float)], kinds = [for (k in colors.keys()) k => "colour"];
		var heights = [
			"row" => touch ? TOUCH_ROW : ROW, "layer" => touch ? TOUCH_ROW : LAYER, "menu" => touch ? TOUCH_ROW : ROW + 2,
			"field" => touch ? TOUCH_FIELD : FIELD, "input" => (touch ? TOUCH_FIELD : FIELD) - 2
		];
		for (k => v in heights) {
			values.set(k, v);
			kinds.set(k, "length");
		}
		return new helder.ui.Theme(values, new Map(), false, kinds);
	}

	static final rowHeight = new Token<Length>("row");
	static final layerHeight = new Token<Length>("layer");
	static final menuHeight = new Token<Length>("menu");
	static final fieldHeight = new Token<Length>("field");
	static final inputHeight = new Token<Length>("input");

	static final ring:Outline = {width: 1, offset: 0, color: c("focus")};

	// the studio's parts (markup's style={Theme.panel})
	// a panel flush with the window: the sidebar, the inspector, the code, the toolbar (its edge: a hairline toward the canvas)
	public static final panel = Style.of({background: c("bg"), borderColor: c("line"), overflow: Hidden});
	// a section: its header (a word, medium), its rows; a hairline above it
	public static final section = Style.of({padding: [8, PAD, PAD], rowGap: 6, borderWidth: [1, 0, 0, 0], borderColor: c("line")});
	public static final sectionHead = Style.of({flexDirection: Row, alignItems: Center, columnGap: 6, height: ROW, color: c("fg"), fontWeight: MEDIUM, cursor: Default});
	// a row of the sidebar (a file, a frame, a layer): selected (data-state), the current one
	public static final navItem = Style.of({flexDirection: Row, alignItems: Center, columnGap: 6, height: rowHeight, padding: [0, 8], borderRadius: RADIUS,
		color: c("fg2"), cursor: Pointer, hover: {background: c("hover"), color: c("fg")},
		selected: {background: c("on"), color: c("fg"), hover: {background: c("on-hover")}}, focus: {outline: {width: 1, offset: -1, color: c("focus")}}});
	// a layer's row, a little tighter than the tree's
	public static final layer = navItem.with({height: layerHeight});
	// buttons: an icon or a word, quiet until hovered
	public static final button = Style.of({flexDirection: Row, alignItems: Center, justifyContent: Center, columnGap: 4, height: BUTTON, minWidth: BUTTON,
		padding: [0, 5], borderRadius: RADIUS, color: c("fg2"), cursor: Pointer, hover: {color: c("fg"), background: c("hover")},
		selected: {color: c("accent-ink"), background: c("on")}, focus: {outline: ring}, disabled: {color: c("fg3"), background: Color.TRANSPARENT, cursor: Default}});
	// the accent's button (Play)
	public static final primary = Style.of({flexDirection: Row, alignItems: Center, columnGap: 5, height: BUTTON, padding: [0, 10, 0, 8], borderRadius: RADIUS,
		background: c("accent"), color: c("accent-fg"), fontWeight: MEDIUM, cursor: Pointer, hover: {background: c("accent-hover")},
		focus: {outline: {width: 1, offset: 1, color: c("focus")}}});
	// a segmented control (Design and Code; a story's choices): a well, the current side the accent's tint
	public static final seg = Style.of({flexDirection: Row, padding: 2, columnGap: 2, borderRadius: RADIUS_M, background: c("well")});
	public static final segItem = Style.of({flexDirection: Row, alignItems: Center, justifyContent: Center, columnGap: 5, height: inputHeight, padding: [0, 8],
		borderRadius: RADIUS, color: c("fg3"), cursor: Pointer, hover: {color: c("fg2")}, selected: {background: c("on"), color: c("accent-ink")},
		focus: {outline: ring}});
	// the toolbar's command field (secondary-K)
	public static final command = Style.of({flexDirection: Row, alignItems: Center, columnGap: 6, height: BUTTON, padding: [0, 8], borderRadius: RADIUS_M,
		background: c("well"), color: c("fg3"), cursor: Text, hover: {background: c("hover")}, focus: {outline: ring}});
	public static final kbd = Style.of({color: c("fg3"), fontSize: SMALL});
	// the inspector's field: its label inside, quiet, left (a number's scrubs it), its value after it (the code's font);
	// its input focused, edged in the accent (fieldFocus, focusWithin's)
	public static final field = Style.of({flexDirection: Row, alignItems: Center, columnGap: 6, flexGrow: 1, flexBasis: 0, minWidth: 0, height: fieldHeight,
		padding: [0, 0, 0, 8], borderRadius: RADIUS, background: c("well"), borderWidth: 1, borderColor: Color.TRANSPARENT, hover: {background: c("hover")}});
	public static final fieldFocus = field.with({borderColor: c("accent"), hover: {background: c("well")}});
	public static final fieldLabel = Style.of({flexShrink: 0, color: c("fg3"), fontFamily: UI, fontSize: SMALL, cursor: ResizeEW});
	public static final fieldInput = Style.of({flexGrow: 1, minWidth: 0, height: inputHeight, padding: [0, 8, 0, 0], color: c("fg"), fontFamily: CODE,
		fontSize: SMALL, outlineStyle: None, placeholder: {color: c("fg3")}});
	// a row of fields (the inspector's grid: two to a row, or one)
	public static final fields = Style.of({flexDirection: Row, columnGap: 6});
	// a colour's swatch, inside its field
	public static final swatch = Style.of({width: 12, height: 12, borderRadius: 2, flexShrink: 0, borderWidth: 1, borderColor: c("edge")});
	// the prompt bar's line
	public static final askInput = Style.of({flexGrow: 1, minWidth: 0, color: c("fg"), fontFamily: UI, fontSize: BODY, outlineStyle: None,
		placeholder: {color: c("fg3")}});
	// what floats over the canvas: the prompt bar, menus
	public static final floating = Style.of({background: c("bg"), borderRadius: RADIUS_M, borderWidth: 1, borderColor: c("edge")});
	public static final menuItem = Style.of({flexDirection: Row, alignItems: Center, columnGap: 8, height: menuHeight, padding: [0, 8], borderRadius: RADIUS,
		color: c("fg2"), cursor: Pointer, hover: {background: c("hover"), color: c("fg")},
		selected: {background: c("on"), color: c("fg"), hover: {background: c("on-hover")}}});
	// compact: a sheet over the canvas, its handle
	public static final sheet = Style.of({background: c("bg"), borderColor: c("edge"), borderRadius: [RADIUS_L, RADIUS_L, 0, 0]});
	public static final sheetHandle = Style.of({width: 36, height: 4, borderRadius: 2, background: c("edge")});
	// a frame on the canvas: a faint outline; hovered, the accent's, faint; current (selected), the accent's
	public static final screen = Style.of({borderRadius: 0, background: c("bg"), borderWidth: 1, borderColor: c("line"), overflow: Hidden, cursor: Default,
		hover: {outline: {width: 1, offset: 0, color: c("sel-soft")}}, selected: {outline: {width: 1, offset: 0, color: c("sel")}}});

	// (a field's look while its input has the focus: has:focus, which a style's states don't say)
	public static function focusWithin(n:Node) {
		n.onFocusIn = _ -> n.style = fieldFocus;
		n.onFocusOut = _ -> n.style = field;
	}

	// the parts helder's views take from the look in scope (Shell's): the agent's reply (helder.markdown's
	// MarkdownView), compact, 13 points, code on a quiet fill; links the studio knows (Replies.chip): a screen's
	// (the camera flies there), a group's, a file's (the code panel at its line)
	public static final look = Look.base.with({
		parts: {
			"markdown-row": _ -> {width: "100%", maxWidth: 100000, padding: [0, 0, 6, 0]},
			"markdown-p": _ -> {fontSize: CHAT_SIZE, lineHeight: 1.55, color: c("ink2")},
			"markdown-h1": _ -> {fontSize: 14, fontWeight: MEDIUM, color: c("fg"), margin: 0},
			"markdown-h2": _ -> {fontSize: 13, fontWeight: MEDIUM, color: c("fg"), margin: 0},
			"markdown-h3": _ -> {fontSize: 13, fontWeight: MEDIUM, color: c("fg"), margin: 0},
			"markdown-h4": _ -> {fontSize: 13, fontWeight: MEDIUM, color: c("fg2")},
			"markdown-list": _ -> {rowGap: 3},
			"markdown-item-body": _ -> {rowGap: 3},
			"markdown-marker": _ -> {minWidth: 16, padding: [0, 4, 0, 0], fontSize: CHAT_SIZE, lineHeight: 1.55, color: c("dim")},
			"markdown-quote": _ -> {rowGap: 4, padding: [0, 0, 0, 8], borderWidth: [0, 0, 0, 2], borderColor: c("line"), color: c("fg2")},
			"markdown-code": _ -> {padding: [6, 8, 6, 0], borderRadius: CHIP, background: c("card")},
			"markdown-code-span": _ -> {fontFamily: CODE, fontSize: 12, color: c("ink"), background: c("bubble")},
			"markdown-link": _ -> {color: c("ink"), textDecoration: 1},
			"chip-screen": _ -> {color: c("ink"), background: c("bubble"), fontSize: 12, fontWeight: MEDIUM},
			"chip-group": _ -> {color: c("ink"), background: c("bubble"), fontSize: 12, fontWeight: MEDIUM},
			"chip-file": _ -> {color: c("ink"), background: c("bubble"), fontFamily: CODE, fontSize: 11},
			"markdown-table": _ -> {borderWidth: [1, 0, 0, 1], borderColor: c("line")},
			"markdown-th": _ -> {fontSize: 12, fontWeight: MEDIUM, padding: [3, 6], borderWidth: [0, 1, 1, 0], borderColor: c("line")},
			"markdown-td": _ -> {fontSize: 12, padding: [3, 6], borderWidth: [0, 1, 1, 0], borderColor: c("line")},
			"markdown-rule": _ -> {height: 1, background: c("line")},
			"markdown-html": _ -> {fontFamily: CODE, fontSize: 12, color: c("fg2")}
		}
	});
}
