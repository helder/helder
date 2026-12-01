//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.
import type {Cursor, PointerType} from "helder/app";

declare const __haxe: {Canvas: "helder.dom.canvas.Canvas", CanvasGradient: "helder.dom.canvas.CanvasGradient", CanvasPattern: "helder.dom.canvas.CanvasPattern", CanvasRenderingContext2D: "helder.dom.canvas.CanvasRenderingContext2D", DOMMatrix: "helder.dom.canvas.DOMMatrix", FontLibrary: "helder.dom.canvas.FontLibrary", Image: "helder.dom.canvas.Image", ImageData: "helder.dom.canvas.ImageData", Path2D: "helder.dom.canvas.Path2D", TextMetrics: "helder.dom.canvas.TextMetrics", Clock: "helder.ui.Clock", Key: "helder.ui.Key", Page: "helder.ui.Page", loadImage: "helder.canvas.Script.Script_Fields_.loadImage", useGpu: "helder.canvas.Script.Script_Fields_.useGpu", useWeb: "helder.canvas.Script.Script_Fields_.useWeb", __module: "helder.lib.Engine"};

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

// An OpenType font (an sfnt; one face of a collection, .ttc): its metrics
// in font units, the character map (formats 4 and 12), horizontal
// advances, kerning (GPOS's pair adjustments for the kern feature, else
// the kern table's format 0 pairs) and glyph outlines:
// TrueType's (glyf: simple and composite glyphs, as quadratic contours) or
// CFF's ('OTTO', .otf: Cff, cubic curves). A variable TrueType font's
// axes (axes) give instances (instance: gvar's deltas applied to outlines
// and advances; Variations). CFF2 (variable) outlines are not read:
// FontFile.parse throws. A glyph's points are read into buffers kept for
// the next (outline: nothing allocated but a variable instance's deltas).
export declare class FontFile {
	private readonly fontFile: never;
}

// How an ImageNode's image fills its content box (CSS's object-fit)
export type ImageFit = "fill" | "contain" | "cover" | "none";

// whether the pointer finds a node (CSS's pointer-events): None lets it
// through to what is under it; inherited, so a descendant can be Auto again
export type PointerEvents = "auto" | "none";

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

export type TextAlign = "left" | "center" | "right" | "justify";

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

// What @media and media="" queries are evaluated against: a printed page.
// width and height: the page's (px; the viewport's for vw and vh too),
// resolution in dppx; color: bits per component (0: monochrome).
export type CssMediaContext = { type: string; width: number; height: number; resolution?: number; color?: number; scheme?: string; prefs?: CssMediaPrefs };

// What a window's device and settings say (Media Queries 4 §7, 5 §6): its
// primary pointer's and any pointer's (fine, coarse, none) and hovering
// (hover, none), and the system's accessibility settings
export type CssMediaPrefs = { pointer: string; anyPointer: string; hover: string; anyHover: string; reducedMotion: boolean; contrast: string; forcedColors: boolean; invertedColors: boolean };

export type CssSheetLoader = ((url: string) => { bytes: Uint8Array; charset?: string } | null);

// The pointer's shape over a node (Style.cursor): helder.os's, whose Auto
// takes the parent's (the root's: Default); a window shows the hovered
// node's (Ui.cursor).
export type Cursor = Cursor;

export type DocumentCascade = ((document: unknown, media: CssMediaContext, options: { url?: string; load?: (url: string) => string | null; loadBytes?: CssSheetLoader; image?: (url: string) => unknown | null; font?: (url: string) => Uint8Array | null; fonts?: unknown; contexts?: unknown; counters?: (arg0: unknown) => unknown; media?: CssMediaContext; viewport?: { width: number; height: number }; background?: number; userAgent?: unknown; author?: unknown[]; theme?: unknown; scheme?: string; prefs?: CssMediaPrefs }) => unknown);

export type DocumentViewOptions = { url?: string; load?: (url: string) => string | null; loadBytes?: CssSheetLoader; image?: (url: string) => unknown | null; font?: (url: string) => Uint8Array | null; fonts?: unknown; contexts?: unknown; counters?: (arg0: unknown) => unknown; media?: CssMediaContext; viewport?: { width: number; height: number }; background?: number; userAgent?: unknown; author?: unknown[]; theme?: unknown; scheme?: string; prefs?: CssMediaPrefs };

// a place in the document: a text node and an offset in it
export type DomPosition = { node: unknown; offset: number };

// HTML's markup (helder.view.ViewOf): content made of helder.dom's
// elements, a children prop typed so makes its content HTML (<Surface>'s)
export type HtmlView = unknown;

// A canvas as skia-canvas's and @napi-rs/canvas's (and the browser's
// OffscreenCanvas): `new Canvas(width, height)`, its 2D context
// (getContext("2d"): CanvasRenderingContext2D, drawn by helder.canvas on
// the CPU), its pixels as a file (toBuffer("png"), saveAs("out.jpg"),
// toDataURL()). Code written for the browser's Canvas 2D runs on it.
// Setting width or height clears it and resets its context, as the
// browser's.
export declare class Canvas {
	constructor(width?: number, height?: number);
	width: number;
	height: number;
	// a page after the others (a PDF's next; this canvas's pixels the new page's), its context
	newPage(width?: number, height?: number): CanvasRenderingContext2D;
	readonly pageCount: number;
	// "2d" (any other: null, as the browser's for a kind it lacks)
	getContext(kind: string, options?: any): CanvasRenderingContext2D | null;
	// the pixels as a file: "png", "jpg" or "jpeg" (also their MIME
	// types; quality 0 to 1 for JPEG, 0.92), or the drawing as vectors:
	// "pdf" (every page), "svg" (the last)
	toBuffer(format?: string, quality?: number): Uint8Array;
	// the pixels written to a file, its format by its extension unless given
	saveAs(path: string, format?: string, quality?: number): void;
	toDataURL(type?: string, quality?: number): string;
}

// The browser's CanvasGradient: linear, radial or conic (a context's
// createLinearGradient...), its stops added with CSS colours
export declare class CanvasGradient {
	private constructor();
	addColorStop(offset: number, color: string): void;
}

// The browser's CanvasPattern: an image repeated (createPattern), placed by setTransform
export declare class CanvasPattern {
	private constructor();
	setTransform(transform?: DOMMatrix): void;
}

// The browser's CanvasRenderingContext2D on helder.canvas: the standard
// API (paths, fills and strokes, transforms, clips, gradients, patterns,
// images, compositing, text, pixels), its string-valued state parsed as
// the browser parses it (an invalid value ignored). The default path is
// kept in the user units of the transform now: a change of transform moves
// it, so it stays where it was drawn, as the browser's.
export declare class CanvasRenderingContext2D {
	private constructor();
	readonly canvas: Canvas;
	save(): void;
	restore(): void;
	// everything back to its initial state, the pixels transparent
	reset(): void;
	isContextLost(): boolean;
	getContextAttributes(): any;
	translate(x: number, y: number): void;
	scale(x: number, y: number): void;
	rotate(angle: number): void;
	transform(a: number, b: number, c: number, d: number, e: number, f: number): void;
	// (a, b, c, d, e, f), a DOMMatrix or {a...f}, or nothing (the identity)
	setTransform(a?: any, b?: number, c?: number, d?: number, e?: number, f?: number): void;
	resetTransform(): void;
	getTransform(): DOMMatrix;
	fillStyle: any;
	strokeStyle: any;
	globalAlpha: number;
	globalCompositeOperation: string;
	imageSmoothingEnabled: boolean;
	imageSmoothingQuality: string;
	// shadows and filter: the draw into a layer composited through them (Filter's DropShadow, Blur, colour matrices)
	shadowBlur: number;
	shadowColor: string;
	shadowOffsetX: number;
	shadowOffsetY: number;
	filter: string;
	lineWidth: number;
	lineCap: string;
	lineJoin: string;
	miterLimit: number;
	lineDashOffset: number;
	setLineDash(segments: number[]): void;
	getLineDash(): number[];
	font: string;
	textAlign: string;
	textBaseline: string;
	direction: string;
	letterSpacing: string;
	wordSpacing: string;
	fontKerning: string;
	fontStretch: string;
	fontVariantCaps: string;
	textRendering: string;
	createLinearGradient(x0: number, y0: number, x1: number, y1: number): CanvasGradient;
	createRadialGradient(x0: number, y0: number, r0: number, x1: number, y1: number, r1: number): CanvasGradient;
	createConicGradient(startAngle: number, x: number, y: number): CanvasGradient;
	// image: an Image or a Canvas (its pixels now); repetition: "repeat" (null, ""), "repeat-x", "repeat-y", "no-repeat"
	createPattern(image: any, repetition?: string): CanvasPattern | null;
	beginPath(): void;
	closePath(): void;
	moveTo(x: number, y: number): void;
	lineTo(x: number, y: number): void;
	quadraticCurveTo(cpx: number, cpy: number, x: number, y: number): void;
	bezierCurveTo(cp1x: number, cp1y: number, cp2x: number, cp2y: number, x: number, y: number): void;
	arc(x: number, y: number, radius: number, startAngle: number, endAngle: number, anticlockwise?: boolean): void;
	arcTo(x1: number, y1: number, x2: number, y2: number, radius: number): void;
	ellipse(x: number, y: number, radiusX: number, radiusY: number, rotation: number, startAngle: number, endAngle: number, anticlockwise?: boolean): void;
	rect(x: number, y: number, w: number, h: number): void;
	roundRect(x: number, y: number, w: number, h: number, radii?: any): void;
	fill(a?: any, b?: any): void;
	stroke(a?: Path2D): void;
	clip(a?: any, b?: any): void;
	fillRect(x: number, y: number, w: number, h: number): void;
	strokeRect(x: number, y: number, w: number, h: number): void;
	clearRect(x: number, y: number, w: number, h: number): void;
	// whether (x, y), in the canvas's pixels, is inside the path: (x, y, rule?) or (path, x, y, rule?)
	isPointInPath(a: any, b: any, c?: any, d?: any): boolean;
	// whether (x, y) is inside the path's stroke with the line styles now: (x, y) or (path, x, y)
	isPointInStroke(a: any, b: any, c?: any): boolean;
	// (image, dx, dy), (image, dx, dy, dw, dh), (image, sx, sy, sw, sh, dx, dy, dw, dh)
	drawImage(image: any, a: number, b: number, c?: number, d?: number, e?: number, f?: number, g?: number, h?: number): void;
	createImageData(a: any, h?: number): ImageData;
	getImageData(sx: number, sy: number, sw: number, sh: number): ImageData;
	putImageData(data: ImageData, dx: number, dy: number, dirtyX?: number, dirtyY?: number, dirtyW?: number, dirtyH?: number): void;
	fillText(text: string, x: number, y: number, maxWidth?: number): void;
	strokeText(text: string, x: number, y: number, maxWidth?: number): void;
	measureText(text: string): TextMetrics;
	// the text's glyphs as a path, laid out as fillText would draw it at (x, y) (skia-canvas's outlineText)
	outlineText(text: string, x?: number, y?: number): Path2D;
}

// The browser's DOMMatrix, its 2D part (a to f, m11 to m42): what
// getTransform gives, setTransform and a pattern's setTransform take. The
// *Self methods change it, the others return a new one.
export declare class DOMMatrix {
	// (none: the identity; six numbers: a to f)
	constructor(init?: number[]);
	a: number;
	b: number;
	c: number;
	d: number;
	e: number;
	f: number;
	m11: number;
	m12: number;
	m21: number;
	m22: number;
	m41: number;
	m42: number;
	readonly is2D: boolean;
	readonly isIdentity: boolean;
	multiplySelf(o: DOMMatrix): DOMMatrix;
	preMultiplySelf(o: DOMMatrix): DOMMatrix;
	translateSelf(tx?: number, ty?: number): DOMMatrix;
	scaleSelf(sx?: number, sy?: number): DOMMatrix;
	// (degrees, as the browser's)
	rotateSelf(deg?: number): DOMMatrix;
	skewXSelf(deg?: number): DOMMatrix;
	skewYSelf(deg?: number): DOMMatrix;
	invertSelf(): DOMMatrix;
	multiply(o: DOMMatrix): DOMMatrix;
	translate(tx?: number, ty?: number): DOMMatrix;
	scale(sx?: number, sy?: number): DOMMatrix;
	rotate(deg?: number): DOMMatrix;
	skewX(deg?: number): DOMMatrix;
	skewY(deg?: number): DOMMatrix;
	inverse(): DOMMatrix;
	// a point's x and y through it, as [x, y]
	transformPoint(x?: number, y?: number): number[];
	toFloat64Array(): number[];
	toString(): string;
}

// The fonts a context's `font` names, as skia-canvas's FontLibrary: files
// registered under a family (their own name, or an alias), chosen by the
// weight and style the font asks for; families it does not have are the
// system's (helder.text's SystemFonts).
export declare class FontLibrary {
	// every face of the files at paths, under family (null: each file's own family name); their family names
	static use(family: string | null, paths: string[]): string[];
	static has(family: string): boolean;
	static families(): string[];
	static reset(): void;
}

// An image as skia-canvas's and @napi-rs/canvas's Image: set src to a
// file's path (or a data: URL), and it is decoded (helder.image: PNG,
// JPEG, GIF, WebP) at once; width, height and complete then say so.
// loadImage(src) gives one decoded.
export declare class Image {
	constructor();
	readonly width: number;
	readonly height: number;
	readonly complete: boolean;
	src: string;
	onload: (() => void) | null;
	onerror: ((error: string) => void) | null;
}

// The browser's ImageData: straight RGBA pixels, rows of width. `data`
// is its bytes (a TypeScript program's Uint8ClampedArray, sharing them:
// what it writes there putImageData draws); Haxe reads and writes `bytes`.
export declare class ImageData {
	// (width, height): transparent; (array, width, height?): its bytes (a
	// typed array's shared, an array's copied)
	constructor(a: any, b: number, c?: number);
	readonly width: number;
	readonly height: number;
	readonly colorSpace: string;
	readonly data: Uint8ClampedArray;
}

// The browser's Path2D: a path of its own, filled, stroked or clipped by
// a context with its transform at that time. Made empty, from another
// Path2D, or from SVG path data ("M 10 10 h 80 v 80 Z").
export declare class Path2D {
	constructor(init?: any);
	// another path's subpaths, through a transform when given
	addPath(other: Path2D, transform?: DOMMatrix): void;
	// skia-canvas's extras: boolean operations (each a new path), simplify,
	// and effects (rounded corners, trimmed by length, jittered), a move and a transform
	union(other: Path2D): Path2D;
	intersect(other: Path2D): Path2D;
	difference(other: Path2D): Path2D;
	xor(other: Path2D): Path2D;
	complement(other: Path2D): Path2D;
	simplify(rule?: string): Path2D;
	round(radius: number): Path2D;
	trim(start: number, end: number, inverted?: boolean): Path2D;
	jitter(segmentLength: number, amount: number, seed?: number): Path2D;
	dash(segments: number[], offset?: number): Path2D;
	offset(dx: number, dy: number): Path2D;
	transform(m: DOMMatrix): Path2D;
	closePath(): void;
	moveTo(x: number, y: number): void;
	lineTo(x: number, y: number): void;
	quadraticCurveTo(cpx: number, cpy: number, x: number, y: number): void;
	bezierCurveTo(cp1x: number, cp1y: number, cp2x: number, cp2y: number, x: number, y: number): void;
	arc(x: number, y: number, radius: number, startAngle: number, endAngle: number, anticlockwise?: boolean): void;
	arcTo(x1: number, y1: number, x2: number, y2: number, radius: number): void;
	ellipse(x: number, y: number, radiusX: number, radiusY: number, rotation: number, startAngle: number, endAngle: number, anticlockwise?: boolean): void;
	rect(x: number, y: number, w: number, h: number): void;
	// radii: a number, or one to four numbers or {x, y} points (upper left first, clockwise)
	roundRect(x: number, y: number, w: number, h: number, radii?: any): void;
}

// The browser's TextMetrics (measureText): the advance, the ink's box
// from the alignment point, the font's and the em box's ascent and
// descent, the baselines from textBaseline's
export declare class TextMetrics {
	private constructor();
	readonly width: number;
	readonly actualBoundingBoxLeft: number;
	readonly actualBoundingBoxRight: number;
	readonly actualBoundingBoxAscent: number;
	readonly actualBoundingBoxDescent: number;
	readonly fontBoundingBoxAscent: number;
	readonly fontBoundingBoxDescent: number;
	readonly emHeightAscent: number;
	readonly emHeightDescent: number;
	readonly hangingBaseline: number;
	readonly alphabeticBaseline: number;
	readonly ideographicBaseline: number;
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
	prefs: CssMediaPrefs | null;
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

export declare function loadImage(src: string): Image;
export declare function useGpu(): void;
export declare function useWeb(): void;

export {};
