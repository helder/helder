// helder.ui for TypeScript programs (helder.typescript): windows and their
// markup (HTML's elements: see helder/view), the events handlers are given,
// the keys. Each class is the Haxe class `__haxe` names.
//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.
import type {Cursor, PointerType} from "helder/os";

declare const __haxe: {UiWindow: "helder.ui.UiWindow", Page: "helder.ui.Page", Key: "helder.ui.Key", Clock: "helder.ui.Clock", __module: "helder.ui.TypeScript"};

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

export type TextAlign = "left" | "center" | "right" | "justify";

// How an ImageNode's image fills its content box (CSS's object-fit)
export type ImageFit = "fill" | "contain" | "cover" | "none";

// whether the pointer finds a node (CSS's pointer-events): None lets it
// through to what is under it; inherited, so a descendant can be Auto again
export type PointerEvents = "auto" | "none";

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

// The pointer's shape over a node (Style.cursor): helder.os's, whose Auto
// takes the parent's (the root's: Default); a window shows the hovered
// node's (Ui.cursor).
export type Cursor = Cursor;

export type DocumentCascade = ((document: unknown, media: { type: string; width: number; height: number; resolution?: number; color?: number; scheme?: string; prefs?: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } }, options: { url?: string; load?: (url: string) => string | null; loadBytes?: (url: string) => { bytes: Uint8Array; charset?: string } | null; image?: (url: string) => unknown | null; font?: (url: string) => Uint8Array | null; fonts?: unknown; contexts?: unknown; counters?: (arg0: unknown) => unknown; media?: { type: string; width: number; height: number; resolution?: number; color?: number; scheme?: string; prefs?: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } }; viewport?: { width: number; height: number }; background?: number; userAgent?: unknown; author?: unknown[]; theme?: unknown; scheme?: string; prefs?: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } }) => unknown);

export type DocumentViewOptions = { url?: string; load?: (url: string) => string | null; loadBytes?: (url: string) => { bytes: Uint8Array; charset?: string } | null; image?: (url: string) => unknown | null; font?: (url: string) => Uint8Array | null; fonts?: unknown; contexts?: unknown; counters?: (arg0: unknown) => unknown; media?: { type: string; width: number; height: number; resolution?: number; color?: number; scheme?: string; prefs?: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } }; viewport?: { width: number; height: number }; background?: number; userAgent?: unknown; author?: unknown[]; theme?: unknown; scheme?: string; prefs?: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } };

// a place in the document: a text node and an offset in it
export type DomPosition = { node: unknown; offset: number };

// HTML's markup (helder.view.ViewOf): content made of helder.dom's
// elements, a children prop typed so makes its content HTML (<Surface>'s)
export type HtmlView = unknown;

// what run takes besides the content: plain values
export type WindowProps = { title?: string; width?: number; height?: number; background?: Color; dark?: boolean; onClose?: () => void; onDrop?: (files: string[], x: number, y: number) => void; ref?: (arg0: UiWindow) => void; antialias?: boolean; titlebar?: "standard" | "inset" | "none" };

// A window showing a document (Page: its root, laid out at the window's
// size, scrolled as a page) drawn with the GPU: an helder.os Window, its
// gfx Device, a helder.ui.draw.Renderer. The window's events become the
// document's (PageEvents: the pointer, the wheel, keys, text as DOM
// events); a frame updates the document and draws it, when there is
// something new to draw (the page asked for one, the window was resized or
// lost its pixels). run() opens one, its content rendered into the
// document's body, and is the app loop for every UiWindow open, which
// sleeps while none has a frame to draw. Each frame's accessibility tree
// goes to the platform's adapter (the browser's mirror, NSAccessibility,
// UIAccessibility, UI Automation, AT-SPI, Android's provider) and the
// actions asked for come back.
//
//   UiWindow.run(<Todo/>, {title: "Todo", width: 480, height: 560});
export declare class UiWindow {
	// A window of content (HTML) opened (options: its title, size...), then the app loop: every window's
	// frames and events until the last closes (on the web it returns, the frames going on).
	static run(content?: HtmlView, options?: WindowProps): void;
	close(): void;
}

// A window's document, its root (no tree of helder.ui nodes around it):
// styled, laid out at the window's size and painted by the engine
// (DocumentView), scrolled as a page is (the viewport; its scroll
// containers by DocumentView), drawn onto the window's canvas each frame.
// The platform's input comes in as calls (pointerDown, wheel, keyDown...)
// and goes to the document's elements as DOM events (DomInput): hover and
// active on the element under the pointer and its ancestors, focus on what
// takes it (Tab between them, :focus-visible), a click on the nearest
// element both the press and the release were in, a link followed
// (onLink), text selected by a drag. Its accessibility tree is the
// document's (DocumentAccess). Its styles are compiled ones (CompiledStyles)
// until the program opens the world (HtmlOpen: the cascade's).
export declare class Page {
	// cascade: how the document is styled (the world's, compiled or the cascade's, unless given)
	constructor(width: number, height: number, document?: unknown, options?: DocumentViewOptions, cascade?: DocumentCascade);
	// (the cascade documents are styled by once the world is opened: HtmlOpen's, every page's from then on)
	// the clock events and frames read (a headless run's, a scenario's: their own)
	static now: (() => number);
	// bumped by each change of what assistive technology reads (the platforms' adapters send it again)
	static accessEpoch: number;
	// A page of a document styled as HTML is (its user agent sheet, its <style> and <link>s: DocumentView.html's)
	static html(width: number, height: number, document: unknown, options?: DocumentViewOptions): Page;
	// the page showing a document (null: none)
	static of(document: unknown | null): Page | null;
	// fixed and sticky boxes held as they scroll (helder.ui.box.Mover), linked where a program can have one: the
	// open world, a compiled sheet or a style with position fixed or sticky
	static useMovers(): void;
	readonly view: unknown;
	readonly document: unknown;
	readonly width: number;
	readonly height: number;
	// the window's pixels a unit
	scale: number;
	// the viewport's scroll
	readonly scrollX: number;
	readonly scrollY: number;
	readonly needsFrame: boolean;
	readonly cursor: Cursor;
	// the modifier keys held, the pointer's last place
	readonly mods: Array<import("helder/os").Mod>;
	readonly pointerX: number;
	readonly pointerY: number;
	// the focus moved by the keyboard: its ring shows
	readonly focusVisible: boolean;
	// what copies text out (the window's: UiWindow sets it)
	clipboard: unknown | null;
	// an <a href> followed: its URL resolved against the document's, the element
	onLink: ((url: string, a: unknown) => void) | null;
	// the text selected, from one DOM position to another (null: none)
	readonly selection: { from: DomPosition; to: DomPosition } | null;
	readonly stats: unknown;
	readonly focused: unknown | null;
	// dark or light: what prefers-color-scheme matches
	dark: boolean;
	// the window's device and the system's settings, what hover, pointer and the preference queries match (null: a
	// printed page's: none)
	prefs: { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean } | null;
	// the screen it is in (its clock, timers, size)
	readonly context: unknown;
	// let go: no longer opened by the world's cascade
	dispose(): void;
	requestFrame(): void;
	resize(w: number, h: number): void;
	// what changed since the last frame made good: the program's writes (helder.view's graph), the
	// document's changes restyled and laid out, the viewport's scroll kept in it
	update(): void;
	// The viewport scrolled to (x, y), within the document.
	scrollTo(x: number, y: number): void;
	// The frame drawn on canvas: the document's part in the viewport, its scrollbar, the selection.
	paint(canvas: unknown): void;
	// the platform's own scrollbars, drawn where the page places them (UiWindow: macOS's); null: helder's
	scrollbarArt: unknown | null;
	pointerMove(x: number, y: number, id?: number, pressure?: number, at?: number): void;
	// the pointer out of the window
	pointerLeave(): void;
	// true: something under it took the press
	pointerDown(x: number, y: number, button: number, id?: number, type?: PointerType, pressure?: number, at?: number, mods?: number): boolean;
	// the focused text field's caret in the window (an input method's place): null when none is
	textCaret(): { x: number; y: number; width: number; height: number } | null;
	pointerUp(x: number, y: number, button: number, id?: number, at?: number): void;
	pointerCancel(id: number): void;
	// A wheel or a trackpad's scroll at (x, y) (its phases, helder.os.ScrollPhase; time on Page.now's clock): a
	// trackpad's gesture as macOS's views take it where the window says (elastic: Trackpad, ported from main),
	// GTK's kinetic scrolling (kinetic); else a scroll container in the document under it, else the viewport,
	// a wheel's notches glided where the platform glides them (eased).
	wheel(x: number, y: number, deltaX: number, deltaY: number, eased?: boolean, mods?: number, phase?: number, momentum?: number, time?: number): void;
	// the platform's own scroll views drive the scrollers (the browser's, iOS's: helder.ui.scroll.NativeScroll): the
	// wheel and touches theirs, not the page's; their scrollbars shown, not the page's (nativeBars); a touch stops their
	// glides (nativeHalt)
	nativeScroll: boolean;
	nativeBars: boolean;
	nativeHalt: (() => boolean) | null;
	// whether a platform's drag at x, y (the window's) moving the content by dx, dy is s's (main's Scrolling.begins):
	// none where the element's touch-action keeps the pointer; the nearest scroller there that can move that way, else
	// the innermost that scrolls on the drag's axis
	nativeBegins(s: unknown, x: number, y: number, dx: number, dy: number): boolean;
	// the scrollers as a platform's scroll views drive them, in paint order: the viewport, then each scroll container
	// (its padding box in the window, its ancestors' scrolls applied; its content's size; its offsets)
	scrollViews(): unknown[];
	// a platform's scroll view moved its scroller to x, y (an event: what the graph was written lands at its end)
	nativeScrolled(s: unknown, x: number, y: number): void;
	// a trackpad's gestures as macOS's views take them (Trackpad: latched, stretched, sprung back, its momentum
	// replayed), and as GTK's kinetic scrolling does: the window's (UiWindow, by platform)
	elastic: boolean;
	kinetic: boolean;
	// the text selected, as it reads in the DOM (each text node's part in tree order)
	selectedText(): string;
	keyDown(key: number, mods: number): void;
	keyUp(key: number, mods: number): void;
	// text typed (a key's, an input method's committed): to the focused element (item 4's controls edit it)
	textInput(text: string): void;
	// an input method's composition (its caret in it): its events (compositionstart, update; an empty one's end),
	// beforeinput's insertCompositionText, shown in the focused field until typed
	composition(text: string, caret: number): void;
	// an input method's edit of the focused field's text around its caret (TSF's, Wayland's, Android's), and its selection
	replaceText(start: number, end: number, text: string): void;
	selectText(start: number, end: number): void;
	// the focused text field's text input (helder.ui.text.TextInput's): its caret in the window, its text and
	// selection, whether it has lines; null when none has the focus
	textField(): { element: unknown; caret: { x: number; y: number; width: number; height: number }; text: string; start: number; end: number; multiline: boolean } | null;
	// el brought into its nearest scroller's view (CSSOM View's scrollIntoView, main's Scrolling.reveal): block and
	// inline "start", "center", "end" or "nearest"; margin around it; bottom, where the view ends in the window (the
	// soft keyboard's top: the window's height less its height; < 0 the view's own end); duration, the glide's
	// (seconds; 0 at once, < 0 by its distance)
	scrollIntoView(el: unknown, block?: string, duration?: number, margin?: number, bottom?: number, across?: string): void;
	// An element scrolled into view: to the top of the viewport, or a third down when out of it.
	reveal(el: unknown, top?: boolean): void;
	// The window's accessibility tree: the document's (DocumentAccess), under a group the window's size.
	accessTree(): unknown;
	accessAction(id: number, action: number, value?: string): boolean;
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

export {};
