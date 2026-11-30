// helder.ui for TypeScript programs (helder.typescript): windows and their
// markup (HTML's elements: see helder/view), the events handlers are given,
// the keys. Each class is the Haxe class `__haxe` names.
//
// Generated from helder's Haxe types (helder.typescript.api.Declarations: node
// src/helder/typescript/api/declarations.mjs); edit the Haxe, not this file.
import type {Edges, PointerType, Rect} from "helder/os";
import type {Read, RootView, Signal, View} from "helder/view";

declare const __haxe: {UiWindow: "helder.ui.UiWindow", Event: "helder.ui.Event", Key: "helder.ui.Key", VirtualScroll: "helder.ui.VirtualScroll", Selection: "helder.ui.Selection", Clock: "helder.ui.Clock", WebViewEvent: "helder.ui.platform.WebViewEvent", WebContent: "helder.ui.platform.WebContent", WebResponse: "helder.ui.platform.WebResponse", Node: "helder.ui.Node", TextNode: "helder.ui.TextNode", SafeArea: "helder.ui.SafeArea", Surface: "helder.ui.UiWindow.Surface", item: "helder.ui.menu.Menus.menuItem", separator: "helder.ui.menu.Menus.menuSeparator", submenu: "helder.ui.menu.Menus.menuSubmenu", role: "helder.ui.menu.Menus.menuRole", popup: "helder.ui.menu.Menus.popup", resolve: "helder.ui.menu.Menus.menuResolve", __module: "helder.ui.TypeScript"};

// A colour as 0xAARRGGBB (straight alpha), helder's one colour: ui's,
// canvas' and sprite's (TypeScript's Color: a number or a CSS string).
// From an Int literal written 0xRRGGBB it is opaque only through rgb():
// `Color.rgb(0x3366ff)`; `Color.rgba(0x3366ff, 0.5)`; TRANSPARENT is 0. A
// CSS string converts too, a literal's parsed when compiled (`var c:Color
// = '#3366ff'`), another's when run (parse). A shader's colour is a Vec4
// (toVec4).
export type Color = number | string;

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
export declare class Style {
	private readonly style: never;
}

// A theme: its tokens' values, light and dark, and which of the two it is.
// Loaded from a CSS file when the program is built (load): its :root's
// custom properties are its tokens, typed by their values, their dark ones
// under @media (prefers-color-scheme: dark) or light-dark(). A node's theme
// is its subtree's (Node.theme); a style's tokens resolve in the one in
// scope, and only styles that read tokens resolve again when it changes.
//
//   static final app = Theme.load("app.theme.css");  // :root { --surface: #fff; --pad: 8px }
//   final card = Style.of({background: app.surface, padding: app.pad});
//   ui.theme = app.tone(dark);
export declare class Theme {
	private readonly theme: never;
}

// A theme's token: a custom property (--surface) of a type, a colour
// (Token<Color>), a length in px (Token<Length>) or a number
// (Token<Number>), its value the one the theme in scope gives (Theme.load's
// file). A loaded theme's fields are its tokens, typed: theme.surface goes
// where a colour does, a misspelt one an error when the program is built.
// It is CSS's var(--name) as a string: markup's attributes take it so too.
export type Token<T> = string;

export type EventType = "pointer-down" | "pointer-up" | "pointer-move" | "pointer-enter" | "pointer-leave" | "click" | "wheel" | "key-down" | "key-up" | "text-input" | "composition" | "focus" | "blur" | "drag-start" | "drag-over" | "drag-leave" | "drop" | "drag-end" | "focus-in" | "focus-out" | "input" | "pointer-cancel" | "lost-pointer-capture" | "resize" | "submit";

export type TextAlign = "left" | "center" | "right" | "justify";

// How an ImageNode's image fills its content box (CSS's object-fit)
export type ImageFit = "fill" | "contain" | "cover" | "none";

// whether the pointer finds a node (CSS's pointer-events): None lets it
// through to what is under it; inherited, so a descendant can be Auto again
export type PointerEvents = "auto" | "none";

// what a menu shows an action as, from the handler that would take it
export type ActionState = "unhandled" | "disabled" | "enabled" | "checked" | "unchecked";

export type Placement = "below" | "above" | "right" | "left" | "center" | "manual" | "point" | "top-left" | "top-right" | "bottom-left" | "bottom-right";

// One menu model for the menu bar and context menus (Menus): items bound
// to actions (helder.ui.actions), each shown with the keys the keymap binds
// to it and enabled or checked as the handler that would take it says
// (Ui.actionState, from the focus, or the node a context menu is for);
// separators, submenus, and roles: the standard items each platform has
// (StandardAction's, in the platform's place where it has one: macOS's
// application menu for About and Quit, its Window menu; its text editors'
// copy: and paste:).
export declare class MenuItem {
	private readonly menuItem: never;
}

// An SVG document for icons and drawings: parsed once (Svg.parse), drawn
// into an Image at any size (the Image's drawing: this, for a writer's vectors; render: the viewBox fitted as
// preserveAspectRatio says, xMidYMid meet by default). The static subset
// icon sets use: svg, g, path (all of its data, arcs as cubic curves), rect
// (rounded), circle, ellipse, line, polyline, polygon; fill and stroke (a
// colour: hex, rgb(), rgba(), CSS's names, currentColor: render's color;
// none; linear and radial gradients: their units, transform, spread and
// stops, href'd ones), their opacities, opacity (a group's composited as
// one), fill-rule, stroke-width, stroke-linecap, stroke-linejoin,
// stroke-miterlimit, stroke-dasharray, stroke-dashoffset, transform; use
// (of an element or a symbol, its viewBox fitted, clipped to its
// viewport, as a nested svg is); clip-path (a clipPath's shapes, in user
// units); presentation attributes, style="" and the inherited ones passed
// down; lengths in percentages of the viewport. Not drawn: text, images,
// patterns (a pattern paint draws nothing), masks, filters, markers, a
// <style> element's rules; defs, title and the like are skipped. paint
// draws it into any Painter as paths (a PDF's vectors), sized as CSS
// sizes an image (naturalWidth, naturalHeight, ratio).
export declare class Svg {
	private readonly svg: never;
}

// How much room a screen has, by its width in points (UI pixels), as
// iOS's and Android's window size classes: Compact under 600 (a phone, a
// narrow browser tab), Medium to 1024 (a tablet upright, a foldable, split
// view, a narrow desktop window), Expanded from 1024 (a tablet on its side,
// a desktop). current is the current screen's (ScreenContext.sizeClass: its
// surface's, the Ui made last in it as it resizes, a window's, a story's),
// a signal: markup that reads it follows it.
//
//   <Switch>
//     <Match when={SizeClass.current() == Compact}><PhoneShell/></Match>
//     <Match when={true}><DesktopShell/></Match>
//   </Switch>
export type SizeClass = "compact" | "medium" | "expanded";

// HTML's markup (helder.view.ViewOf): content made of helder.dom's
// elements, a children prop typed so makes its content HTML (<Surface>'s)
export type HtmlView = unknown;

// An item of a native menu (PlatformViews.menu): its label, its shortcut
// as shown ("Ctrl+C", "⌘C") and as keys (a menu that takes its keys
// itself: macOS's key equivalents), whether it is disabled or checked; a
// separator; a submenu's items. id: what the menu reports when it is chosen.
// role: a standard item's (helder.ui.menu.MenuRole: "about", "quit",
// "copy", "window" for a menu bar's window menu...), which a platform puts
// in its own place or gives its own behaviour (macOS).
export type PlatformMenuItem = { id: number; label: string; shortcut?: string; keys?: unknown; disabled?: boolean; checked?: boolean; separator?: boolean; items?: PlatformMenuItem[]; role?: string };

// <Surface>'s props (UiWindow.Surface)
export type SurfaceProps = { title?: Read<string>; width?: Read<number>; height?: Read<number>; theme?: Read<Theme>; background?: Read<Color>; backdrop?: Read<"none" | "blur" | "mica" | "sidebar" | "glass">; clickThrough?: Read<boolean>; shadow?: Read<boolean>; dark?: Read<boolean>; onClose?: () => void; onDrop?: (files: string[], x: number, y: number) => void; ref?: (arg0: UiWindow) => void; antialias?: boolean; titlebar?: "standard" | "inset" | "none"; scrollbars?: string; onTop?: Read<boolean>; taskbar?: Read<boolean>; children?: HtmlView };

// run's options: a window's, as <Surface>'s props, plain values
export type WindowProps = { title?: string; width?: number; height?: number; theme?: Theme; background?: Color; backdrop?: "none" | "blur" | "mica" | "sidebar" | "glass"; dark?: boolean; onClose?: () => void; onDrop?: (files: string[], x: number, y: number) => void; ref?: (arg0: UiWindow) => void; antialias?: boolean; titlebar?: "standard" | "inset" | "none"; scrollbars?: string; onTop?: boolean; taskbar?: boolean };

// A window showing a UI tree drawn with the GPU: an helder.os Window, its
// gfx Device, a helder.ui.draw.Renderer and the Ui (root: the tree's root node, in the
// window's points). The window's events become the Ui's (pointer, wheel,
// keys, text); a frame lays the tree out and draws it, when there is
// something new to draw (needsFrame: the Ui asked for one, the window was
// resized or lost its pixels). run() is the app loop for every UiWindow
// open, which sleeps while none has a frame to draw. In the browser each
// frame's accessibility tree goes to the mirror in the canvas (helder.ui.access.web.Access:
// load src/helder/ui/imports.mjs), on macOS to NSAccessibility (helder.ui.access.apple.MacAccess), on
// iOS to UIAccessibility (helder.ui.access.apple.IosAccess), on Android to its AccessibilityNodeProvider (helder.ui.access.android.Access),
// on Windows to UI Automation (helder.ui.access.windows.Access), on Linux to AT-SPI (helder.ui.access.linux.Access),
// and the actions asked for come back.
//
// A program's window shows its HTML: run(content, options) opens one, the
// content rendered into its document's body, and runs the loop:
//
//   UiWindow.run(<Todo/>, {title: "Todo", width: 480, height: 560});
//
// <Surface> opens a window from markup (its children its HTML), several
// windows several; runAll(content) opens them (Render.open) and runs the loop.
export declare class UiWindow {
	// a window of content (HTML) opened (options: its title, size... as
	// <Surface>'s props), then the app loop
	static run(content?: HtmlView, options?: WindowProps): void;
	// the app loop: every UiWindow's frames and events until the last closes
	// (on the web it returns, the frames going on); content, when given, opened first
	static runAll(content?: RootView): void;
	// (a background as Surface takes it: a Color, or a string Color.parse
	// reads, markup's background="#333333", which taken as the Int it is not
	// was 0: transparent black)
	// <Surface>: a window (a canvas on the web), its children rendered into its document's body; closed with its owner
	static Surface(props: SurfaceProps): View;
	// (once: a <Surface>'s owner closes it too)
	close(): void;
}

// (a background as Surface takes it: a Color, or a string Color.parse
// reads, markup's background="#333333", which taken as the Int it is not
// was 0: transparent black)
// <Surface>: a window (a canvas on the web), its children rendered into its document's body; closed with its owner
export declare function Surface(props: SurfaceProps): View;

// An event as Ui dispatches it: to the target, then (unless stopped) to
// each ancestor (current), except PointerEnter, PointerLeave, Focus and
// Blur, which each node gets for itself.
export declare class Event {
	// an event of type at target, the pointer at x, y in the window's coordinates
	static of(type: EventType, target: Node, x: number, y: number): Event;
	readonly type: EventType;
	readonly target: Node;
	// the node whose handler runs
	readonly current: Node;
	// the pointer in window pixels (pointer events; else where it was last)
	readonly x: number;
	readonly y: number;
	// pointer buttons: 1 left, 2 middle, 3 right (a finger, a pen: 1)
	button: number;
	// pointer events: which pointer (0 the mouse, else helder.os's slot of a
	// finger or a pen: Pointer.id), its type, its pressure (0 to 1), and
	// whether it is the primary one (the mouse, the first finger down)
	pointerId: number;
	pointerType: PointerType;
	pressure: number;
	isPrimary: boolean;
	// KeyDown, KeyUp: the key (Key) and the modifiers (helder.os.Mods)
	key: number;
	mods: Array<import("helder/os").Mod>;
	// TextInput: the characters typed (an IME's composed text, too); Input: the field's text;
	// Composition: an input method's text not committed yet (empty: none)
	text: string;
	// Composition: the caret in text (UTF-16)
	caret: number;
	// Wheel: the scroll in pixels (down and right positive)
	// drag and drop: what is dragged (the source's dragData); DragEnd: whether it was dropped
	data: any;
	dropped: boolean;
	deltaX: number;
	deltaY: number;
	// a wheel's deltas to ease rather than jump to (a mouse's notches on macOS)
	eased: boolean;
	readonly stopped: boolean;
	// the default action (Tab moving the focus, the wheel scrolling) is not taken
	readonly defaultPrevented: boolean;
	// the pointer relative to current's border box (Node.localX: through
	// scrolling and transforms; fields, so that a handler's untyped event
	// reads them too)
	readonly localX: number;
	readonly localY: number;
	stop(): void;
	preventDefault(): void;
}

// Key codes: X11 KeySyms, as helder.os.Event.key gives them on every
// platform (Latin-1 keys are their unshifted character code: 'a' is 0x61)
export declare class Key {
	static readonly BACKSPACE: number;
	static readonly TAB: number;
	static readonly ENTER: number;
	static readonly ESCAPE: number;
	static readonly HOME: number;
	static readonly LEFT: number;
	static readonly UP: number;
	static readonly RIGHT: number;
	static readonly DOWN: number;
	static readonly PAGE_UP: number;
	static readonly PAGE_DOWN: number;
	static readonly END: number;
	static readonly INSERT: number;
	// the context menu key
	static readonly MENU: number;
	static readonly F1: number;
	static readonly F10: number;
	static readonly F12: number;
	static readonly DELETE: number;
	static readonly SHIFT: number;
	static readonly CONTROL: number;
	static readonly ALT: number;
	static readonly META: number;
	static readonly SPACE: number;
}

// A scroller over a long list's rows, only those in view made
// (UiFlow.VirtualList's; usable alone): count rows, their heights in a
// HeightIndex (estimated until measured), the rows of the window (the view
// and overscan more on each side) made by onMakeRow into a row node each and
// shown in the flow between two spacers as tall as the rows before and
// after them; rows that leave the window are hidden and kept (keep of them,
// the farthest from the window let go first, onDropRow), shown again as they
// were when they come back. After each layout (Ui.update: settle) the rows
// shown are measured and the window moved, laid out again while that
// changes it, so a frame never shows a gap or the estimates.
//
// The scroll is anchored to a row: the first in view and how far into it,
// kept through measures, a new estimate and rows put in or taken out
// before it (splice), so the content does not move; at the very top it
// stays at the top (rows put in above the first come into view). scrollToIndex (start,
// center, end or the nearest edge: auto) goes to a row made or not, held
// there while its rows are measured, within the insets (a bar over the
// top, a padding: the row shown with their room); focusIndex makes the row, scrolls to
// it and focuses it. The rows are a listbox's options to assistive
// technology (rowRole), each its place among all (posInSet, setSize). The
// keyboard on a row (its focus within the list): Up and Down, Page Up and
// Down, Home and End move the focus onto that row (made if need be, onRowActive
// told: a selection follows it); Enter and Space are onRowActivate's; the row
// focused or last moved to is the one Tab stops on (the others -1).
// Rows should not have margins: their measure is their border box.
export declare class VirtualScroll extends Node {
	// the first and last rows in view (-1: none)
	firstVisible(): number;
	lastVisible(): number;
	// scrolls to row index ("start", "center", "end"; "auto": as little as
	// shows it), made or not, held there while the rows are measured
	scrollToIndex(index: number, align?: string): void;
	// focuses row index (made, scrolled into view first), the focus ring shown
	focusIndex(index: number): void;
}

// A list's selection by key. The range of a Shift gesture is replaced
// as it grows or shrinks, over the selection made before that gesture.
export declare class Selection {
	constructor(keyOf: (arg0: number) => string, count: () => number);
	readonly anchor: string | null;
	readonly focus: string | null;
	readonly version: Signal<number>;
	has(key: string): boolean;
	size(): number;
	// The keys present in the list, in its current order.
	keys(): string[];
	focusIndex(): number;
	select(i: number): void;
	toggle(i: number): void;
	extend(i: number): void;
	selectAll(): void;
	clear(): void;
	setKeys(keys: string[], additive?: boolean): void;
	prune(): void;
}

// The animation clock: what animates adds a step, called with the time (in
// seconds) at each tick until it returns false. A window ticks it before
// each frame and keeps drawing while anything animates (active); a test
// ticks it by hand.
export declare class Clock {
	// the last tick's time
	static readonly now: number;
	// the system asks for reduced motion (a headless run's --reduced-motion):
	// what moves a node's place, size or shape jumps to its end (Style's
	// transitions of transform and shadow, Motion's transition and spring,
	// helder.ui.motion's travel, sizes, radii and matched flights), fades,
	// presence and colours still ease (motion's over 0.15 s)
	static reducedMotion: boolean;
	static add(step: (arg0: number) => boolean): void;
	static readonly active: boolean;
	// runs the steps to their ends (tests, a screenshot): ticks a tenth of a
	// second apart, from now on, until none is left
	static finish(): void;
	// runs the steps at time t (the ones done are dropped): whether any is left
	static tick(t: number): boolean;
}

// A web view's event (WebView's handlers, WebViewListener): what each kind
// has is in WebViewEventKind
export declare class WebViewEvent {
	constructor(kind: number);
	// a message from the bridge's wire form (WebBridge: s text, j JSON, b base64, c a console line)
	static message(wire: string): WebViewEvent;
	readonly kind: number;
	url: string;
	text: string;
	// a message's: the page posted JSON (text; json() parses it)
	isJson: boolean;
	// a message's binary (an ArrayBuffer or a typed array the page posted)
	bytes: Uint8Array | null;
	progress: number;
	code: number;
	// a message's value: its JSON parsed, else its text
	json(): any;
}

// What a web view's own origin serves (WebView.content): the files of the
// app's bundle (assets the program names, helder.asset's keys under a
// prefix) or of a directory, or a function's responses, each with headers
// of its own beside the MIME type its extension gives. By default every
// response is cross-origin isolated (COOP same-origin, COEP require-corp,
// CORP same-origin: the page's crossOriginIsolated, SharedArrayBuffer and
// wasm threads), never cached, and a .wasm is application/wasm (what
// WebAssembly.instantiateStreaming asks for).
//
// The origin is the platform's: on iOS and macOS http://127.0.0.1:<port>,
// a loopback server of the app's own (WebServer: WebKit isolates HTTP
// origins only), or, with local false, a custom scheme (WKURLSchemeHandler:
// `app://localhost/`, the scheme WebContent.scheme); on Android https on a host of its own (shouldInterceptRequest, as
// WebViewAssetLoader does: `https://appassets.androidplatform.net/`), so
// the page is a secure context everywhere. `url(path)` is a path's URL
// there (on the loopback under the server's secret, base(): WebServer
// answers nothing else, its origin the same); a web view's src may be a
// path, resolved against it.
//
//   var content = WebContent.bundle("web/");                  // Asset.bytes("web/index.html") etc. in the bundle
//   var content = WebContent.directory(dir);                  // a folder on disk
//   var content = WebContent.handler(path -> WebResponse.text("hi"));
export declare class WebContent {
	constructor(serve: (arg0: string) => WebResponse | null);
	// the bundle's files under prefix (helder.asset's keys: each must be
	// named by the program, Asset.bytes(prefix + path), to be bundled)
	// (none in a browser: a page has no web view of its own here, and its
	// program does not take helder.asset's fetches for it)
	static bundle(prefix?: string): WebContent;
	// the files of a directory on disk
	static directory(dir: string): WebContent;
	// a function's responses, by path (null: 404)
	static handler(f: (arg0: string) => WebResponse | null): WebContent;
	// the custom scheme on Apple's systems
	scheme: string;
	// the host (Apple: app://<host>/; Android: https://<host>/)
	host: string;
	// the headers every response gets (cross-origin isolation, no cache)
	readonly headers: unknown;
	// the path a directory's request gets (a path ending in /)
	index: string;
	// served over HTTP on the loopback address instead of a scheme
	// (WebServer: http://127.0.0.1:<port>), set before its first use: by
	// default on Apple's systems, whose WebKit isolates (crossOriginIsolated,
	// SharedArrayBuffer) an HTTP origin, never a custom scheme's; Android's
	// scheme (https, intercepted) puts the bridge in its pages first
	local: boolean;
	// the origin, without a slash at the end (the loopback's: no secret in it)
	origin(): string;
	// what every URL of the content starts with, without a slash at the end:
	// the origin, and on the loopback the server's secret after it
	// (http://127.0.0.1:<port>/<secret>: WebServer answers nothing else)
	base(): string;
	// a path's URL at the origin (on the loopback under its secret: the
	// page's relative URLs are too, never a path from the root)
	url(path: string): string;
	// whether a URL is the content's (the request this handles)
	owns(url: string): boolean;
	// the response to a URL of the content's (any thread: Android's requests
	// come on the web view's own); 404 when nothing serves it
	respond(url: string): WebResponse;
}

// A response of WebContent's: its status, MIME type, headers and body
export declare class WebResponse {
	constructor(status: number, mime: string, body: Uint8Array);
	static bytes(b: Uint8Array, mime: string): WebResponse;
	static text(s: string, mime?: string): WebResponse;
	static error(code: number, mime: string, s: string): WebResponse;
	// the reason phrase of a status
	static reason(code: number): string;
	// a path's MIME type, by its extension (text as UTF-8)
	static mimeOf(path: string): string;
	status: number;
	mime: string;
	readonly headers: unknown;
	body: Uint8Array;
}

// A node of the UI tree: a box laid out by its parent's flexbox (Layout),
// drawn by a renderer (Canvas) and receiving events (Ui). Its children are
// in drawing order (the last on top). x, y, width and height are the
// layout's result in pixels, relative to the parent's border box (rounded
// to whole pixels: absX, absY are the window's), valid after Ui.update. A
// change to the tree or to a layout property of the style marks the node
// and its ancestors for layout; a paint property asks only for a frame.
// Subclasses with content (TextNode) measure it (measureContent) and draw it
// (paintContent).
export declare class Node {
	constructor(tag?: string);
	// its style (markup's style={...}; its style attributes over it: styleAttr): one Style, immutable, shared
	style: Style;
	// its style resolved in its states, its theme and what it inherits from its parent: what layout, paint and
	// the rest of helder.ui read (the engine's typed style)
	readonly used: unknown;
	// its style resolved in its states, its theme and what it inherits from its parent: what layout, paint and
	// the rest of helder.ui read (the engine's typed style)
	readonly parent: Node | null;
	// (a leaf's: one empty array shared by all, replaced by its own when a child comes)
	readonly children: Node[];
	// a name for debugging and markup (the element's name)
	tag: string;
	// the layout's result (Layout): relative to the parent, then absolute; rounded
	readonly x: number;
	readonly y: number;
	readonly width: number;
	readonly height: number;
	readonly absX: number;
	readonly absY: number;
	// the extent of the children past the padding box's origin (scrolling;
	// right to left: from its right edge, what overflows on the left)
	readonly contentWidth: number;
	readonly contentHeight: number;
	// Overflow Scroll: the children's offset (clamped by Ui to the content;
	// right to left, scrollX from 0 down: Ui.scrollStart)
	scrollX: number;
	scrollY: number;
	// events (Ui dispatches them; Event.stop() ends bubbling to the ancestors;
	// kept in a Handlers made when the first is set: most nodes have none)
	onPointerDown: ((arg0: Event) => void) | null;
	onPointerUp: ((arg0: Event) => void) | null;
	onPointerMove: ((arg0: Event) => void) | null;
	onPointerEnter: ((arg0: Event) => void) | null;
	onPointerLeave: ((arg0: Event) => void) | null;
	// a pointer's press taken from it: the system cancelled it (a call, the
	// browser panning the page), its node left the tree, or a gesture took
	// it over (a scroller's drag): no click follows
	onPointerCancel: ((arg0: Event) => void) | null;
	// it no longer has a pointer it had captured (the pointer's release or
	// cancel, releaseCapture, another node's capture)
	onLostPointerCapture: ((arg0: Event) => void) | null;
	onClick: ((arg0: Event) => void) | null;
	// a press: a click, or Enter or Space while it has the focus (after onKeyDown, unless it
	// prevented the default), as a DOM button's click (a link's: Enter, not Space, as a DOM link's)
	onPress: ((arg0: Event) => void) | null;
	onWheel: ((arg0: Event) => void) | null;
	onKeyDown: ((arg0: Event) => void) | null;
	onKeyUp: ((arg0: Event) => void) | null;
	onTextInput: ((arg0: Event) => void) | null;
	// a text field's text changed by its user (Event.text: its text; the DOM's input)
	onInput: ((arg0: Event) => void) | null;
	// Overflow Scroll: its scrollX or scrollY changed (the wheel, a thumb, clamping)
	onScroll: (() => void) | null;
	onComposition: ((arg0: Event) => void) | null;
	onFocus: ((arg0: Event) => void) | null;
	onBlur: ((arg0: Event) => void) | null;
	// (bubbling: the focus coming into this node or one under it, or leaving)
	onFocusIn: ((arg0: Event) => void) | null;
	onFocusOut: ((arg0: Event) => void) | null;
	// its laid-out size changed, and when it was first laid out: after the
	// layout, the size its width and height (a 3D camera fitted to its box)
	onResize: ((arg0: Event) => void) | null;
	// drag and drop: dragData makes it draggable (what its drag carries);
	// the handlers of a source (start, end) and of a target (over: call
	// preventDefault to accept; leave; drop)
	dragData: any;
	onDragStart: ((arg0: Event) => void) | null;
	onDragOver: ((arg0: Event) => void) | null;
	onDragLeave: ((arg0: Event) => void) | null;
	onDrop: ((arg0: Event) => void) | null;
	onDragEnd: ((arg0: Event) => void) | null;
	// takes the keyboard focus when clicked or tabbed to
	focusable: boolean;
	// takes the focus when it comes into a window (a dialog's first button, a
	// menu's first item: as the DOM's autofocus, wherever it is inserted)
	autofocus: boolean;
	// whether its text can be selected (Ui.textSelection: a drag, a double
	// click a word, a triple a line, Shift extending; Mod+C copies it, Mod+A
	// selects all of it): a TextNode's with its spans; any other node's
	// texts all in one selection, as a document's (TextSelection: its scope,
	// the outermost such node)
	selectable: boolean;
	// what it is to assistive technology (helder.ui.access.AccessTree)
	semantics: unknown | null;
	// the pointer is over it (or a descendant), the button is down on it, it has the focus
	readonly hovered: boolean;
	readonly pressed: boolean;
	readonly focused: boolean;
	// the page's body: the node whose text the window's layers inherit, as a page's popups its body's (Ui.body)
	body: boolean;
	// its subtree's theme: its tokens' values (null: its parent's, else the window's, Ui.theme)
	theme: Theme | null;
	// its states are its descendants' group states (a style's group: {...})
	group: boolean;
	// what it is to the keymap (helder.ui.actions: "Editor mode=full"; markup's key-context)
	keyContext: unknown | null;
	// Tab's order among the focusable (as the DOM's tabindex): those above 0
	// first, in its order, then 0's in tree order; below 0: focusable by a
	// click or focus(), passed over by Tab
	tabIndex: number;
	// the language of its text, inherited (null: the parent's; as HTML's lang,
	// a BCP 47 tag: "nl", "en-GB"): its words' hyphenation (Style.hyphens)
	lang: string | null;
	// motion (helder.ui.motion.Motions): what it declares for itself and its
	// subtree (markup's motion="snappy"); the id a matched counterpart flies
	// from or to (matched="tile-3"); its subtree's changes without motion
	// (instant); kept against its parent's trailing edges while the parent's
	// size moves (ride: 1 across, 2 down, 3 both; markup's ride="trailing")
	motion: unknown | null;
	instant: boolean;
	// A style attribute (markup's: padding={8}, color="#3b82f6"), over its style; false: no such attribute.
	styleAttr(name: string, value: any): boolean;
	// what its style says now, its states' variants over it (what helder.ui reads that the engine's style has not)
	props(): unknown;
	// A state on or off: Style.HOVER, PRESSED, FOCUS, DISABLED, SELECTED, CHECKED, PLACEHOLDER.
	state(bit: number, on: boolean): void;
	has(bit: number): boolean;
	// its subtree's theme: its own (in the window's tone, dark or light: the one passed down's), else the one passed down
	scope(): Theme;
	append(child: Node): Node;
	// child at index (moved if it is already a child of this node)
	insert(child: Node, index: number): Node;
	// the index of a child (-1: not one), looked for from the end, where
	// anchors and new children usually are
	indexOf(child: Node): number;
	// puts nodes, all children of this node and as many as the children from
	// start, in that order from start (a keyed list's rows, reordered at once)
	reorder(start: number, nodes: Node[]): void;
	remove(child: Node): void;
	removeChildren(): void;
	// handles e's actions dispatched through it (Ui.dispatchAction: from the focus
	// up): handle true takes one, false lets it bubble; state what a menu
	// shows it as (default: Enabled). Returns what removes it.
	on<T>(type: any, handle: (arg0: T) => boolean, state?: (arg0: T) => ActionState): (() => void);
	// it or a descendant has the focus (CSS's :focus-within)
	focusWithin(): boolean;
	// its gesture recognisers (helder.ui.gesture: Tap, Pan, Scale), in the
	// order added; each joins the arena of a pointer pressed on it or inside it
	readonly gestures: unknown[] | null;
	addGesture<T>(g: T): T;
	removeGesture(g: unknown): void;
	// its first gesture of that class (null: none)
	gesture<T>(c: any): T | null;
	// whether a pointer pressed on it is ui's (helder.os's Pointer.owner: a
	// game's controls leave it alone): a node drawing a world under the ui
	// (a <Scene>'s box) says no
	ownsPointer(): boolean;
	// the glass inside it drawn together, nearer than this many points
	// merged (null: not a group; markup's glassSpacing, any view's; GlassGroup.of sets it)
	readonly glassSpacing: number | null;
	textColor(): Color;
	// whether it is seen: its visibility (inherited)
	visible(): boolean;
	// whether the pointer finds it: seen, and its pointerEvents (inherited) not None
	hittable(): boolean;
	// whether its text wraps (inherited)
	wraps(): boolean;
	// how its text wraps (inherited): Balance as its style says
	textWrap(): number;
	// how its text's letters are shown (inherited)
	textTransform(): number;
	textAlign(): TextAlign;
	// its text's user-select as set on it or an ancestor (Auto: none set)
	userSelect(): number;
	rtl(): boolean;
	// its direction as set on it or an ancestor (null: none set, a paragraph's its text's)
	dir(): number | null;
	// a window position in this node's coordinates (from its border box's
	// top left), its ancestors' scrolling and transforms (its own too) taken
	// into account
	localX(windowX: number, windowY: number): number;
	localY(windowX: number, windowY: number): number;
	focus(visible?: boolean): void;
	rect(): Rect;
	scrollIntoView(): void;
	// (a press's pointer: the pressed node's until released (Ui.capture), this one's now;
	// in a pointer event's handler, that pointer: a finger's, a pen's)
	capture(): void;
	// lets go of the pointers it captured: their moves go to what is under them again
	releaseCapture(): void;
	// (a text field's: EditableText's)
	select(start: number, end: number): void;
	// the scope its text is selected in: its outermost selectable ancestor
	// (itself too; user-select none: not one), else null
	selectionScope(): Node | null;
	// (kept wherever nodes are laid out: a Part's, which a component calls opaquely in a page too)
	editable(): boolean;
	contains(p: unknown): boolean;
	// the border box where it is drawn, in window pixels: its ancestors'
	// scrolling taken off, through the transforms (its own too; the bounds
	// of the box they turn)
	windowBounds(): Rect;
	// windowBounds, written into out (returned): its corners in locals, no
	// array or box made (a transformed ancestor's matrix still is: transformMatrix)
	windowBoundsInto(out: Rect): Rect;
	// the transform (Style.transform about Style.transformOrigin) in window
	// pixels, as Canvas.pushTransform takes it; null: none
	transformMatrix(): unknown | null;
	hasContent(): boolean;
	// a text input's value for assistive technology when it is not a
	// TextNode's text (a code editor's document); null: none
	accessValue(): string | null;
	// a text input's selection and caret (UTF-16 indices) and whether it is
	// read only, for assistive technology; null: it edits no text
	accessText(): { start: number; end: number; caret: number; readOnly: boolean } | null;
	// where text is typed into it (its caret, window pixels, after a paint):
	// an input method's place; null: it takes no text
	textInputArea(): Rect | null;
	// the text around its caret, for an input method (Window.textContext:
	// its text, the selection in UTF-16 indices, its kind); null: none to give
	textContext(): { text: string; start: number; end: number; multiline: boolean; secret: boolean } | null;
	// what it takes for the system's keyboard (helder.os.TextKind: its
	// keys, Enter key, capitalisation); null: it takes no text
	textKind(): unknown | null;
	// an input method's edit of that text: start...end replaced by s, the
	// caret after it (a node with no text context: s typed)
	replaceText(start: number, end: number, s: string): void;
	// whether it takes typed text while focused (a text field): keys that type are its, not shortcuts
	takesText(): boolean;
	// draws the content in its content box at (x, y), in window pixels
	paintContent(canvas: unknown, x: number, y: number, width: number, height: number): void;
	// the topmost node under (px, py) in window pixels, among this subtree
	// (clipped by Overflow, through the transforms), or null
	hitTest(px: number, py: number): Node | null;
	// what its content draws, from its content box's top left, when it may reach past the box (a text's paragraph)
	// its first baseline below its border box's top, once laid out: a text's
	// first line's, a row's items aligned on theirs, else its first item's
	// (one without any: its bottom edge, as CSS's flexbox synthesizes it);
	// NaN: none (no text, no items)
	firstBaseline(): number;
	// the first descendant (or this) with the tag, depth first
	find(tag: string): Node | null;
	toString(): string;
	// called when its states (hover, press, focus, the focus ring's
	// visibility) or attributes change: helder.ui.view.States' signals
	onStates: (() => void) | null;
	// an attribute (null: not set; "" when it is present without a value)
	attr(name: string): string | null;
	// sets an attribute (null: removes it); data-state's checked and selected, data-disabled, its states
	setAttr(name: string, value: string | null): void;
}

// A run of text: measured and wrapped by the Ui's TextEngine to the width
// its parent gives it (the content box), with the node's inherited font,
// colour and alignment. Its children, when it has some, are spans: TextNodes
// whose texts (or their own spans) make the paragraph instead of its own
// text, each in its style (inheriting this one's): bold, a colour, a size.
// They are not laid out as boxes; a pointer over one's text hits it.
export declare class TextNode extends Node {
	constructor(text?: string, tag?: string);
	text: string;
	// the whole text, as shown: its own, or its spans'
	allText(): string;
	// the span whose text is at index i (null: none, or no spans)
	spanAt(i: number): TextNode | null;
	// the character index nearest to a point in the window (its lines' alignment taken off)
	textIndexAt(px: number, py: number): number;
	// a point over a span's text: that span (its handlers, its cursor)
	hitTest(px: number, py: number): Node | null;
	// the paragraph as drawn (after Ui.update), or null
	laidOut(): unknown | null;
	// (its first line's, in its content box)
	firstBaseline(): number;
}

// The main window's safe area for markup, as CSS's env(): a literal
// attribute naming env(safe-area-inset-top) (right, bottom, left; a
// fallback after a comma for another name) is bound to it, its value the
// insets in UI pixels, again whenever they change (a rotation, the bars
// hidden): <view paddingTop="env(safe-area-inset-top)">,
// padding="calc(env(safe-area-inset-top) + 8px) 16px", margin-bottom="max(12px,
// env(safe-area-inset-bottom))". calc(), max() and min() of pixels fold to
// one length; a percentage in calc() stays for Dim's. The insets are
// UiWindow's first window's (a phone has one: Window.safe.top..., over the
// UI's scale), each frame they changed; Ui.safeArea has each window's own.
// Code reads insets() (a signal: what reads it in an effect or a reactive
// attribute follows it). env(titlebar-area-x), -y, -width and -height are an
// inset title bar's area free of the window's buttons (the Window Controls
// Overlay's: helder.os's Window.titlebarArea), bound the same
// way; without one (not inset, the browser, a phone) the fallback, else 0.
export declare class SafeArea {
	// top, right, bottom, left in UI pixels (the current screen's:
	// helder.ui.ScreenContext, a story host's screens each their own)
	static readonly insets: Read<Edges>;
	// the main window's soft keyboard over it, in UI pixels (0 while hidden;
	// helder.os.Window.keyboard): the insets' bottom is at least this while it
	// is up
	static readonly keyboard: Signal<number>;
	// an inset title bar's area (the current screen's; null: none)
	static readonly titlebar: Signal<Rect | null>;
}

// (TypeScript's builders of the model, helder/ui's item, separator,
// submenu and role: Haxe has MenuItem's constructors)
export declare function item(label: string, action: any): MenuItem;
export declare function separator(): MenuItem;
export declare function submenu(label: string, items: MenuItem[]): MenuItem;
// (a standard item: "about", "quit", "copy"..., MenuRole's; its label the platform's unless given)
export declare function role(role: string, label?: string): MenuItem;
// a context menu at x, y (window layout pixels) for from (its actions
// dispatched from there; default: the focus)
export declare function popup(ui: unknown, items: MenuItem[], x: number, y: number, from?: Node): void;
// (TypeScript's resolve: the items as the platform's menus take them, from the focus or from)
export declare function resolve(ui: unknown, items: MenuItem[], from?: Node): PlatformMenuItem[];

export {};
