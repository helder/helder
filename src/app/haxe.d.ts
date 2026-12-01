/// <reference path="./helder/asset/imports.d.ts" />
//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.
import type {Color} from "helder/core";
import type {FontFile, HtmlView} from "helder/engine";
import type {Image} from "helder/web";

declare const __haxe: {Strings: "helder.asset.Strings", App: "helder.os.App", Biometrics: "helder.os.Biometrics", DeviceInfo: "helder.os.DeviceInfo", Edges: "helder.os.Edges", Event: "helder.os.Event", Folders: "helder.os.Folders", Format: "helder.os.Format", Locale: "helder.os.Locale", Location: "helder.os.Location", Network: "helder.os.Network", Notifications: "helder.os.Notifications", Paths: "helder.os.Paths", Permissions: "helder.os.Permissions", Photos: "helder.os.Photos", Places: "helder.os.Places", Plural: "helder.os.Plural", Purchases: "helder.os.Purchases", Settings: "helder.os.Settings", Share: "helder.os.Share", StatusBar: "helder.os.StatusBar", Store: "helder.os.Store", Surface: "helder.os.Surface", Trash: "helder.os.Trash", Window: "helder.os.Window", UiWindow: "helder.ui.UiWindow", image: "helder.asset.Script.Script_Fields_.image", font: "helder.asset.Script.Script_Fields_.font", sound: "helder.asset.Script.Script_Fields_.sound", bytes: "helder.asset.Script.Script_Fields_.bytes", loaded: "helder.asset.Script.Script_Fields_.loaded", ready: "helder.asset.Script.Script_Fields_.ready", strings: "helder.asset.Script.Script_Fields_.strings", keep: "helder.dev.Script.Script_Fields_.keep", args: "helder.os.Script.Script_Fields_.args", env: "helder.os.Script.Script_Fields_.env", render: "helder.view.Render.render", insert: "helder.view.Render.insert", signal: "helder.view.Script.Script_Fields_.signal", memo: "helder.view.Script.Script_Fields_.memo", effect: "helder.view.Script.Script_Fields_.effect", renderEffect: "helder.view.Script.Script_Fields_.renderEffect", flush: "helder.view.Script.Script_Fields_.flush", untrack: "helder.view.Script.Script_Fields_.untrack", root: "helder.view.Script.Script_Fields_.root", onCleanup: "helder.view.Script.Script_Fields_.onCleanup", onSettled: "helder.view.Script.Script_Fields_.onSettled", isPending: "helder.view.Script.Script_Fields_.isPending", For: "helder.view.Script.Script_Fields_.For", Repeat: "helder.view.Script.Script_Fields_.Repeat", Show: "helder.view.Script.Script_Fields_.Show", Switch: "helder.view.Script.Script_Fields_.Switch", Match: "helder.view.Script.Script_Fields_.Match", Loading: "helder.view.Script.Script_Fields_.Loading", Errored: "helder.view.Script.Script_Fields_.Errored", __module: "helder.lib.App"};

// A file of the program, by its path (AssetPath): an image, a font,
// a sound or bytes. The path is checked when compiling (the file there, in
// that case) and the file goes with every build that still uses it after
// dead code elimination (Bundle: the executable's data on desktop, the APK's
// assets/ on Android, the app's on iOS, beside the page on the web).
//
//   @:coroutine static function start() {
//     var sky = Asset.image("sky.jpg").load();  // suspends until loaded
//   }
//
// A handle is returned at once, its load started (one per path and kind:
// the same handle each time); load() suspends the calling coroutine until
// it is ready (at once if it is) and throws if it failed. Several at once
// with tasks: task.async(_ -> a.load()), then Async.all. Without
// suspending (the frame loop): ready, peek() (null until then), state.
//
// The handle is an async memo in helder.view's graph. read() tracks it,
// as markup does with the handle itself
// (<image src={icon}/>, a Read prop): pending while it loads (a <Loading>
// boundary above shows its fallback on its first load), the AssetError
// after a failure (an <Errored>'s). A reload's new value is pending in turn
// (Graph.isPending says so), the last one kept meanwhile.
//
// Under `helder dev` the files are read from disk and watched: a change is
// sent to the running program, which loads it again and puts it behind
// the same handle, the engine's objects swapped in place (an Image's
// pixels, a FontFile's glyphs, a Model's meshes and materials: what draws
// them shows the new ones) and its readers run again.
//
// Loads advance on the main thread's loop (helder.async: App.run turns it;
// Assets.poll turns it for a program with a loop of its own).
export declare class Asset<T> {
	private readonly asset: never;
}

export type BiometricKind = "none" | "face" | "fingerprint" | "other";

// The pointer's shape over a window (Window.cursor): the system's own on
// each platform (X11's cursor font, Win32's IDC_ ones, NSCursor, CSS's names).
// helder.ui's nodes take it too (Style.cursor, ui's Cursor), with Auto.
export type Cursor = "auto" | "default" | "pointer" | "text" | "crosshair" | "move" | "not-allowed" | "ew-resize" | "ns-resize" | "grab" | "grabbing";

export type DeviceKind = "phone" | "tablet" | "desktop" | "web";

export type DeviceDetails = { model: string; manufacturer: string; os: string; osVersion: string; kind: DeviceKind };

export type EventKind = "none" | "close" | "resize" | "key-down" | "key-up" | "mouse-move" | "mouse-down" | "mouse-up" | "text-input" | "redraw" | "text-editing" | "scroll" | "scale-change" | "suspend" | "resume" | "pointer-down" | "pointer-move" | "pointer-up" | "pointer-cancel" | "drop" | "text-replace" | "text-select";

// a folder the user gave the app: its id (kept across launches; the web:
// the page's while it is open) and its name
export type FolderGrant = { id: string; name: string };

// a folder's entry: its size in bytes, modified in seconds since the epoch (0: not known)
export type FolderEntry = { name: string; folder: boolean; size: number; modified: number };

export type Style = "short" | "medium" | "long" | "full";

export type NumberOptions = { decimals?: number; percent?: boolean; currency?: string; locale?: string };

export type DateOptions = { date?: Style; time?: Style; locale?: string };

export type GeoPosition = { latitude: number; longitude: number; accuracy: number; altitude?: number; heading?: number; speed?: number; time: number };

// a modifier key held with an event (Mods.has)
export type Mod = "shift" | "control" | "alt" | "meta";

export type NetworkKind = "none" | "wifi" | "cellular" | "wired" | "other";

export type Permission = "camera" | "microphone" | "photos" | "location" | "notifications";

export type PermissionStatus = "granted" | "denied" | "prompt" | "unsupported";

export type Place = { kind: PlaceKind; name: string; path: string };

export type PlaceKind = "Home" | "Desktop" | "Documents" | "Downloads" | "Pictures" | "Movies" | "Music";

export type Volume = { name: string; path: string; total: number; free: number; removable: boolean; network: boolean; root: boolean };

export type PluralCategory = "zero" | "one" | "two" | "few" | "many" | "other";

// What a pointer is (Pointer.type): the mouse (or a trackpad's cursor), a
// finger on a touch screen, a pen or stylus. Kept apart so that gestures can
// differ (hover only for the mouse and a pen, a finger's larger slop).
export type PointerType = "mouse" | "touch" | "pen";

// (Play has no consumable kind: a one-time product is a nonConsumable, and
// consume or finish decides)
export type ProductKind = "consumable" | "nonConsumable" | "subscription" | "nonRenewing";

// price: the store's own text ("€4,99"); amount: its number; currency: its
// ISO 4217 code; period: a subscription's, ISO 8601 ("P1M")
export type Product = { id: string; kind: ProductKind; title: string; description: string; price: string; amount: number; currency: string; period?: string };

// A purchase the store has made: StoreKit's transaction, Play's purchase.
// Times in ms since 1970 (expires, revoked: StoreKit's; Play gives neither
// on the device); verified: the store's signature checked on the device
// (StoreKit's JWS; Play's against the app's license key, false without
// one); signed: what a server verifies (the JWS; Play's purchase token)
export type Purchase = { id: string; product: string; date: number; quantity: number; expires?: number; revoked?: number; verified: boolean; signed: string };

export type PurchaseState = "purchased" | "pending" | "cancelled";

// pending: waiting on someone else (Ask to Buy, a bank), onPurchase gets it later
export type PurchaseResult = {state: "purchased"; purchase: Purchase} | {state: "pending"} | {state: "cancelled"};

export type Contrast = "normal" | "more" | "less" | "custom";

export type Orientation = "portrait" | "landscape";

export type BarStyle = "light" | "dark" | "auto";

// what a point of an inset window is
export type TitleHit = "content" | "drag" | "minimize" | "maximize" | "close" | "top" | "bottom" | "left" | "right" | "top-left" | "top-right" | "bottom-left" | "bottom-right";

// A markup literal's value: what mounts its nodes. Write markup in a class
// that implements Markup (every literal in it is compiled), or through
// view(<...>):
//
//   class App implements Markup {
//     static function main()
//       Render.render(<view padding={8}>
//         <text>Hello {name}!</text>
//         {[for (i in items) <text>{i}</text>]}
//         <Button label="OK" onClick={() -> trace("ok")}/>
//       </view>, root);
//   }
//
// The literal's holes ({expr} children and attribute values) are evaluated
// where it is; mount then makes its elements (the renderer's, by tag:
// lowercase names), sets their attributes and inserts them, each time it is
// mounted, by the renderer that owns the place it is mounted in (each
// literal is compiled for the renderer that owns it, or for each the
// program reaches). Other names
// are components: Button(props) called when mounted, untracked, in an
// owner of its own, props an object of its attributes (children: the
// content, a View), checked against Button's argument.
export declare class View {
	private readonly view: never;
}

// A derived value (view's README, Signals): called to read it, computed when
// first read and again when read after what it read changed; its readers
// are marked only when the result differs.
export interface Memo<T> {
	(): T;
	// the value, not tracked
	peek(): T;
}

// A prop that reads (view's README, Signals): a constant, a signal, a memo or a
// function, each read by calling it (`props.step()`), tracked as what it
// reads is. Markup binds a prop of this type the way Solid binds props: a
// hole that may read (3.3) is given as a function of it, so the component
// reads the value when it uses it, not when it is made:
//
//   function Counter(props:{step:Read<Int>}) ...
//   <Counter step={1}/>  <Counter step={size}/>  <Counter step={a() + b()}/>
//
// A constant is a small cell, not a closure; a signal or a memo is its node.
declare const readBrand: unique symbol;
export interface Read<T> {
	readonly [readBrand]: T;
	(): T;
}

// what makes a Read: a TSX site's component props take one of these (JSX.LibraryManagedAttributes)
export type ReadFrom<T> = Read<T> | Signal<T> | Memo<T> | (() => T) | T;

// A value in the graph (view's README, Signals): called to read it (tracked inside
// a computation), called with a value to write it, with a function to
// update it from the latest value written (a write is committed at the
// next flush: reads see the committed value until then). Made by
// Graph.signal: a value, or a function for a value derived from what it
// reads that can also be written. Never a function itself.
export interface Signal<T> {
	(): T;
	// (update before write: an argument of no static type, Dynamic, is then a
	// write (Haxe picks the last overload it fits), a function literal an
	// update; chosen by the static type, never the value: a Dynamic that is
	// a function at run time is an error (Node.set), not written, not an update)
	(f: (arg0: T) => T): void;
	(value: T): void;
	// the committed value, not tracked
	peek(): T;
}

// For's props: each keyed by by (its key a string or a number), else by the item where keyed
export type ForProps<T> = { each: Read<T[]>; keyed?: boolean; by?: (item: T) => string | number; children: (arg0: Read<T>) => unknown };

// options of a signal and a memo
export type NodeOptions<T> = { equals?: (arg0: T, arg1: T) => boolean; unobserved?: () => void; ownedWrite?: boolean; shared?: boolean };

// what a Window is made with: its title; its size in points (0 and 0: the
// whole screen, on phones and the web); its title bar (TitleBar: the
// system's, the default; inset; none); whether it is transparent (its
// pixels' alpha shows what is behind it, premultiplied; where the system
// cannot, opaque: Window.transparent). What changes later is Window's
// own (title, backdrop, onTop, shadow, cursor...).
export type WindowOptions = { title: string; width: number; height: number; titlebar?: "standard" | "inset" | "none"; transparent?: boolean };

// what run takes besides the content: plain values
export type WindowProps = { title?: string; width?: number; height?: number; background?: Color; dark?: boolean; onClose?: () => void; onDrop?: (files: string[], x: number, y: number) => void; ref?: (arg0: UiWindow) => void; antialias?: boolean; titlebar?: "standard" | "inset" | "none" };

export declare class Strings {
	private constructor();
	// Read a message with named string and number arguments.
	get(key: string, params?: any): string;
}

// The app loop, callback driven (Cocoa, GTK and the browser own their
// loops): run calls onEvent for each pending event, then onFrame, until
// quit() or the last window closes. The loop is hxmc's own, polling the
// system's events without waiting (MacWindow on macOS, WinWindow on
// Windows, X11Window elsewhere); a frame's pace comes from the GPU's
// present (vsync), its time (App.frame) when it began. In the browser
// (WebAssembly) run returns at once, and main after it: each turn of the
// loop is then a frame of
// requestAnimationFrame (CanvasWindow). A frame with nothing to draw calls
// wait, so that an idle app sleeps until the system has an event for it.
// On Android the loop runs on the program's own thread (helder.platform.android:
// NativeActivity's callbacks reach it through the thread's looper), and a
// frame is drawn only while the activity has its window and is not paused
// (otherwise the loop sleeps in the looper). On iOS the program runs inside
// UIKit's loop (helder.platform.apple.IosApp): each turn runs the main run loop
// without waiting, and draws only while the app is active (not in the
// background, nor inactive: otherwise it sleeps in the run loop). On both
// the frames are the display's: a turn that may draw asks for the next
// vsync (Android's Choreographer, helder.platform.android.Vsync; iOS's
// CADisplayLink) and sleeps until it comes (or an event does), then the
// next turn draws the frame, App.frame its vsync's time. A frame that
// waits (App.wait: nothing to draw) asks for none until it has slept, so
// an idle app sleeps as elsewhere; the background, a window lost, pause
// them (App.frame.pause: the next delta a period). Each turn begins a
// frame of Pointers' (Pointers.step) before its events.
// On macOS, iOS, Windows and Linux the loop runs on a thread of its own,
// the main thread the system's (OsThread), which reads the input while the
// program runs on: each event goes to its window's compositor first
// (Window.route: scrolling while the program is busy), then to the
// program's next poll; on iOS it turns UIKit's run loop, its scroll views'
// offsets the compositor's as they move. beforeEvents run at each turn's
// start.
//
// helder.async's loop (the main thread's, once something made it: a task
// launched, a job run) runs on the app's: a turn of it in each turn of the
// app's, after the events and before the frame, and wait bounded by its next
// timer and woken by its I/O and by other threads' posts (a job's reply):
// X11's wait polls the loop's descriptors with the connection's, the others
// wait at most 10 ms while I/O or a post may come. While there are no frames
// (Android and iOS in the background) the loop still turns; in the browser
// the page turns it between frames too, and while a hidden tab has none.
export declare class App {
	// errors out of run's frames and events, and tasks' nobody hears of
	// (helder.async.Errors): handled (true), the loop goes on; otherwise, or
	// with none, the program fails as before
	static onError: ((error: unknown, source: string) => boolean) | null;
	static run(onFrame: () => void, onEvent: (arg0: Event) => void): void;
}

// The device's biometrics: what verify would use (None where there is none
// or none is enrolled), and whether the user is verified by it, the
// system's prompt showing the reason. iOS's Face ID needs helder.json's
// usage string "faceid"; Android's USE_BIOMETRIC is added to the manifest.
export declare class Biometrics {
	static kind(): BiometricKind;
	static verify(reason: string): Promise<boolean>;
}

// What the app runs on: the model ("iPhone16,1", "Pixel 4a", "Mac14,2"),
// its maker, the system ("iOS", "Android", "macOS", "Windows", "Linux"; the
// web: the browser's platform) and its version (Linux: the distribution's
// name and version), and the kind of device. "" where the system does
// not tell.
export declare class DeviceInfo {
	static get(): DeviceDetails;
}

// Four lengths from a box's edges, in the units of what gives them (a
// window's safe area in pixels, Window.safe; helder.ui's padding and
// margin in points). A margin may be AUTO (NaN; "auto" in markup): CSS's
// auto margin.
export declare class Edges {
	constructor(top: number, right: number, bottom: number, left: number);
	static readonly ZERO: Edges;
	// an auto margin: the free space along a flex line, the room left across it, in a grid
	// area or between an absolute box's offsets shared among a box's auto margins
	static readonly AUTO: number;
	// Four lengths from a box's edges, in the units of what gives them (a
	// window's safe area in pixels, Window.safe; helder.ui's padding and
	// margin in points). A margin may be AUTO (NaN; "auto" in markup): CSS's
	// auto margin.
	top: number;
	right: number;
	bottom: number;
	left: number;
	readonly horizontal: number;
	readonly vertical: number;
}

// One event, preallocated and refilled for each dispatch (App.run): copy
// what must outlive the callback.
export declare class Event {
	kind: EventKind;
	window: Window;
	// KeyDown, KeyUp: the key (an X11 KeySym for now, also on macOS and
	// Windows: Latin-1 keys are their unshifted character code, Escape 0xFF1B)
	key: number;
	// the pointer (Mouse*, Pointer*: rounded, from the top left) or the new size (Resize), in pixels
	x: number;
	// the pointer (Mouse*, Pointer*: rounded, from the top left) or the new size (Resize), in pixels
	y: number;
	// MouseDown, MouseUp: 1 left, 2 middle, 3 right
	button: number;
	// Scroll: pixels toward the right and the bottom
	deltaX: number;
	// Scroll: pixels toward the right and the bottom
	deltaY: number;
	// keys, mouse buttons and scrolls: the modifiers held (Mods: Shift, Control, Alt, Meta: the Windows or Command key)
	mods: Array<import("helder/os").Mod>;
}

// Folders the user gives the app in the system's folder picker, where an
// app has no paths of its own to browse: iOS's (UIDocumentPickerViewController
// of folders: On My iPhone, iCloud Drive, an external drive, a server, any
// Files provider; a security-scoped bookmark kept), Android's (the Storage
// Access Framework's document tree, its permission kept; never all of the
// storage), the web's (the File System Access API's showDirectoryPicker:
// helder.platform.web.WebFolders, read only, kept while the page is). The grants
// picked stay until forgotten (iOS and Android: the store
// "helder-folders"); inside one a path is relative, "" the folder itself,
// "Trips/2024" a folder inside it. Desktops have none: their programs
// read paths (Places, FileDialog), and a sandboxed Mac app's bookmarks
// are not here yet.
export declare class Folders {
	static available(): boolean;
	// the system's folder picker: the folder picked, kept; null when cancelled
	static pick(): Promise<FolderGrant | null>;
	// the folders kept, in the order picked
	static granted(): FolderGrant[];
	// the folder no longer kept (Android: its permission given back)
	static forget(id: string): void;
	// the item on disk, where it is one (iOS's, readable while the app runs);
	// null elsewhere (Android's documents, the web's)
	static file(grant: string, path: string): string | null;
	// the file or folder deleted: true when it went to a trash it can be put
	// back from (iOS: FileManager's trashItem, where the provider has one),
	// false when it is gone (Android's documents have no trash); throws when
	// it was not deleted (the web: read only)
	static delete(grant: string, path: string): boolean;
}

export declare class Format {
	static number(x: number, options?: NumberOptions): string;
	static date(d: Date, options?: DateOptions): string;
}

// The device's preferred languages.
export declare class Locale {
	static readonly current: Read<string>;
	// An ordered list of the user's preferred language tags.
	static preferred(): string[];
}

// Where the device is: one fix (current) or each new one until stopped
// (watch), while the app is in use. The permission is Permissions'
// Location, asked for by current and watch while it is Prompt; null (no
// fix) when it is denied or there is none. Precise false asks for
// coarse accuracy (Android's ACCESS_COARSE_LOCATION alone; a few
// kilometres on Apple's), which may answer sooner.
export declare class Location {
	static current(options?: { precise?: boolean }): Promise<GeoPosition | null>;
	// f with each fix, on the app's loop, until the function returned is called
	static watch(f: (arg0: GeoPosition) => void, options?: { precise?: boolean }): (() => void);
}

// whether the device is online, and through what, sampled about once a
// second while the app runs and again when it comes back to the foreground
export declare class Network {
	static readonly online: Read<boolean>;
	static readonly kind: Read<NetworkKind>;
}

// Local notifications: shown at a time (at), after some seconds (after),
// or now; a tap opens the app and gives onOpen the notification's id,
// those tapped before it was set given when it is. Asking to show them
// is Permissions.request(Notify)'s.
export declare class Notifications {
	static onOpen: ((arg0: string) => void) | null;
	// whether it was scheduled (false where the system has none for the app)
	static schedule(n: { id: string; title: string; body?: string; at?: Date; after?: number }): boolean;
	static cancel(id: string): void;
}

// The app's directories, absolute, each made when missing; null where
// there are none (the web):
// - data: persistent and the app's own;
// - cache: kept while there is room, which the system may empty;
// - temp: for a while;
// - documents: the user's, where they see the app's files: the Files app
//   on iOS (Info.plist's UIFileSharingEnabled and
//   LSSupportsOpeningDocumentsInPlace, set by use), the app's folder of
//   Android's shared storage, the desktop's Documents.
// The desktop's data and cache are under the app's name (macOS: its bundle
// id; else the executable's name). HELDER_HOME=dir puts them under dir
// instead (dir/data/<name>, dir/cache/<name>): a test's run of an app,
// which keeps out of the user's own (their settings, its Store's).
export declare class Paths {
	static data(): string | null;
	static cache(): string | null;
	static temp(): string | null;
	static documents(): string | null;
}

export declare class Permissions {
	// whether the app may use p: Prompt when asking would show the system's dialog
	static status(p: Permission): PermissionStatus;
	// the system's dialog where status is Prompt, its answer; otherwise the
	// status. What is asked for is declared by the build (Android's
	// manifest, iOS's usage strings: helder.json's ios.usage)
	static request(p: Permission): Promise<PermissionStatus>;
}

// The system's photo picker: the images the user picks, each its file's
// bytes as encoded (JPEG, PNG, HEIC...; helder.image decodes most), at
// most max (1); none when cancelled. Picking needs no permission.
export declare class Photos {
	// the camera: a photo the user takes, as a JPEG (the web: the file the
	// browser gives); null when cancelled or where there is no camera
	// (front: the front camera, where the system lets the app choose). iOS
	// asks to use the camera by itself, with helder.json's usage string
	// "camera"; Android's camera app takes the photo, no permission needed.
	static take(options?: { front?: boolean }): Promise<Uint8Array | null>;
	static pick(options?: { max?: number }): Promise<Uint8Array[]>;
}

// Existing user folders, and mounted volumes a file browser can show.
export declare class Places {
	static user(): Place[];
	// The system volume first; capacities in bytes (zero when unknown).
	static volumes(): Volume[];
}

export declare class Plural {
	static category(locale: string, n: number): PluralCategory;
}

// In-app purchases: the products the store sells the app, buying one, the
// purchases the user owns. StoreKit 2 on iOS 15 and macOS 12 and later (a
// framework of helder's, put into the app bundle when the program uses
// this class), Google Play Billing on Android (its library put into the
// APK the same way); elsewhere none is available and each call fails. Deliver
// what was bought, then finish it (consume a consumable): an unfinished
// purchase is given again, to onPurchase, at the next launch.
//
//   for (p in Purchases.owned()) unlock(p.product);
//   var r = Purchases.purchase("pro");
//   if (r.state == Purchased) { unlock("pro"); Purchases.finish(r.purchase); }
export declare class Purchases {
	// purchases made outside purchase(): renewals, Ask to Buy, other
	// devices, refunds, one left unfinished; those that came before it was
	// set given when it is. Set it as the app starts: the store is listened
	// to from the first use of this class, and Apple asks for the launch
	static onPurchase: ((arg0: Purchase) => void) | null;
	// whether this device can buy: on Android, Play's billing service is
	// there and has not answered BILLING_UNAVAILABLE (whether the account can
	// pay is known only once connected: true at first, false after)
	static available(): boolean;
	static products(ids: string[]): Promise<Product[]>;
	// account: who buys, a UUID of the app's (StoreKit's appAccountToken, Play's obfuscatedAccountId)
	static purchase(id: string, options?: { account?: string }): Promise<{state: "purchased"; purchase: Purchase} | {state: "pending"} | {state: "cancelled"}>;
	// what the user owns now: non-consumables, active subscriptions
	static owned(): Promise<Purchase[]>;
	// after delivering it (Play: acknowledged; Play refunds one left for 3 days)
	static finish(p: Purchase): Promise<void>;
	// a consumable's, after delivering it: it can be bought again (StoreKit: finished; Play: consumed)
	static consume(p: Purchase): Promise<void>;
	// the user's purchases fetched again from the store (StoreKit asks them
	// to sign in; Play's unfinished ones go to onPurchase): a Restore
	// button's; owned() after it
	static restore(): Promise<void>;
}

export declare class Settings {
	static readonly textScale: Read<number>;
	static readonly reducedMotion: Read<boolean>;
	static readonly reducedTransparency: Read<boolean>;
	static readonly contrast: Read<Contrast>;
	static readonly dark: Read<boolean>;
	static readonly orientation: Read<Orientation | null>;
	static readonly invertedColors: Read<boolean>;
	static readonly forcedColors: Read<boolean>;
}

export declare class Share {
	// the system's share sheet of text, a URL and files (paths): whether the
	// user shared, where the system tells, else whether it was shown
	static share(item: { text?: string; url?: string; files?: string[] }): Promise<boolean>;
}

// A phone's status bar: its style and whether it shows (iOS's and
// Android's; nothing elsewhere). Android's navigation bar takes the style
// too. Window.immersive hides it as well.
export declare class StatusBar {
	static style(s: BarStyle): void;
	static hidden(h: boolean): void;
}

// A small key-value store kept between runs: an app's settings, a game's
// save. Strings by key, read into memory when opened, written through at
// each change (set, remove, clear), where the platform keeps an app's data:
//
//   Linux     $XDG_DATA_HOME/<name>/store.json (~/.local/share/<name>/)
//   macOS     ~/Library/Application Support/<name>/store.json
//   Windows   RoamingAppData\<name>\store.json (%APPDATA%)
//   Android   the app's files directory (ANativeActivity's internalDataPath)/<name>.json
//   iOS       the app's Library/Application Support/<name>.json ($HOME is its container)
//   the web   localStorage, the item "helder.store/<name>" (an origin's: a
//             page of several programs names each its own)
//
//   var save = Store.open("golf");
//   var best = save.get("best") ?? "";
//   save.set("best", "3,2,4");
//
// The file is JSON (an object of strings), written to a temporary file then
// renamed over the old one, so a crash mid-write leaves the last one whole.
// A store that cannot be read (none yet, damaged) opens empty; one that
// cannot be written (a read-only disk, a private window) keeps its values
// for the run (written false); HELDER_HOME moves every store of a run
// (Paths: a test's, the user's own left alone). dir puts the file elsewhere (tests; wasm32
// without localStorage, as under node's WASI: "." by default). In a
// headless run (-D helder.headless) a store without dir starts empty and
// stays in memory: what an earlier run, or the user's own app, kept does
// not change what the run shows, and the run keeps nothing.
export declare class Store {
	// the store of that name (letters, digits, '.', '-' and '_'), in the platform's place or in dir
	static open(name: string, dir?: string): Store;
	readonly name: string;
	// the file (the web: "")
	readonly path: string;
	// whether the last change reached the disk or localStorage
	readonly written: boolean;
	get(key: string): string | null;
	exists(key: string): boolean;
	keys(): string[];
	set(key: string, value: string): void;
	remove(key: string): void;
	clear(): void;
}

export declare class Surface {
	static headless(width: number, height: number): Surface;
	// the size in pixels
	readonly width: number;
	// the size in pixels
	readonly height: number;
}

// The system's trash (desktop only).
export declare class Trash {
	static available(): boolean;
	// Answers the item's new path where the system gives it. Throws on failure.
	static move(path: string): string | null;
}

// A top-level window, its size in points (pixels on X11). Its Surface
// carries the native handles for helder.gfx, its size in pixels. Cocoa on
// macOS (helder.platform.apple.MacWindow), Win32 on Windows
// (helder.platform.windows.WinWindow), a canvas in the browser (WebAssembly:
// helder.platform.web.CanvasWindow, its size in CSS pixels), X11 elsewhere
// (helder.platform.linux.x11.X11Window); on Android the activity's window
// (helder.platform.android.AndroidWindow: full screen, one per app, the size and
// title the system's), on iOS a UIWindow (helder.platform.apple.IosWindow: the
// same); on Linux with WAYLAND_DISPLAY set, Wayland's
// (helder.platform.linux.wayland.WaylandWindow; X11 where it cannot connect, or HELDER_X11=1).
export declare class Window {
	// a window made from its options (WindowOptions: its title, its size, its
	// title bar, whether it is transparent)
	constructor(options: WindowOptions);
	readonly surface: Surface;
	// its title bar's text (the browser: the page's title)
	title: string;
	// its title bar's text (the browser: the page's title)
	readonly closed: boolean;
	// whether what is behind it shows through its clear pixels: asked for
	// when made, and the system composes it so (macOS, Windows through
	// DirectComposition, Wayland, X11 with a compositing manager, the
	// browser's canvas); false where it was not asked for or cannot be
	readonly transparent: boolean;
	// the surface's size in pixels
	readonly width: number;
	// the surface's size in pixels
	readonly height: number;
	// pixels per point (2 on a Retina display, the monitor's DPI / 96 on Windows,
	// the browser's devicePixelRatio; 1 on X11; iOS: the screen's native scale)
	readonly scale: number;
	// the soft keyboard's height over the window in points, 0 while it is
	// hidden (a signal): iOS's keyboard frame (UIKeyboardWillChangeFrame),
	// Android's IME insets, the browser's visual viewport against the
	// window; 0 on the desktop. A change comes with a Resize, the safe
	// area's bottom following it; keyboardDuration is its animation's
	// seconds where the system gives them (iOS's), else 0
	readonly keyboard: Read<number>;
	close(): void;
}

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

export declare function image(path: string, file?: string): Asset<Image>;
export declare function font(path: string, file?: string): Asset<FontFile>;
export declare function sound(path: string, file?: string): Asset<Uint8Array>;
export declare function bytes(path: string, file?: string): Asset<Uint8Array>;
export declare function loaded<T>(asset: Asset<T>): Promise<T>;
export declare function ready<T>(asset: Asset<T>): boolean;
export declare const strings: (path: string) => Strings;

export declare function keep<T>(key: string, init: () => T): T;

export declare function args(): string[];
export declare function env(name: string): string | null;

// renders content into parent (its root: dispose removes it and stops its effects)
export declare const render: (content: View, parent: object) => () => void;
// inserts content into parent before a node (null: at the end); the nodes made
export declare const insert: (content: unknown, parent: unknown, before: unknown) => unknown[];

// a signal holding value: what it reads, read back as written
export declare function signal<T>(value: T extends Function ? never : T): Signal<T>;
export declare function memo<T>(fn: (prev: T | null) => T | PromiseLike<T>, options?: NodeOptions<T>): Memo<T>;
export declare function effect<T>(compute: (prev: T | null) => T | PromiseLike<T>, apply: (value: T, prev: T | null) => void | (() => void), error?: (arg0: any) => void): void;
export declare function renderEffect<T>(compute: (prev: T | null) => T | PromiseLike<T>, apply: (value: T, prev: T | null) => void | (() => void), error?: (arg0: any) => void): void;
export declare function flush(): void;
export declare function untrack<T>(fn: () => T): T;
export declare function root<T>(fn: (dispose: () => void) => T): T;
export declare function onCleanup(fn: () => void): void;
export declare function onSettled(fn: () => void): void;
export declare function isPending(fn: () => unknown): boolean;
export declare function For<T>(props: ForProps<T>): unknown;
export declare function Repeat(props: { count: Read<number>; children: (arg0: number) => unknown }): unknown;
export declare function Show<T>(props: { when: Read<T>; fallback?: unknown; children?: unknown | ((arg0: Read<T>) => unknown) }): unknown;
export declare function Switch(props: { fallback?: unknown; children?: unknown }): unknown;
export declare function Match<T>(props: { when: Read<T>; children?: unknown }): unknown;
export declare function Loading(props: { fallback?: unknown; children?: unknown }): unknown;
export declare function Errored(props: { fallback: (error: any, reset: () => void) => unknown; children?: unknown }): unknown;

declare global {
	namespace JSX {
		type Element = View;
		// components may return any content
		type ElementType = string | ((props: any) => unknown);
		interface ElementChildrenAttribute {
			children: {};
		}
		// a component's props: Read as what makes one
		type LibraryManagedAttributes<C, P> = {[K in keyof P]: NonNullable<P[K]> extends Read<infer T> ? ReadFrom<T> | Extract<P[K], undefined> : P[K]};
		// HTML's and SVG's elements: each handler given its event, as lib.dom types it (onClick, onPointerDown),
		// the element its currentTarget; other attributes (and other renderers' elements) the renderer's to check
		type Handlers<E> = {[K in keyof HTMLElementEventMap as `on${Capitalize<K>}` | `on${EventNames[K & keyof EventNames]}`]?: (event: HTMLElementEventMap[K] & {currentTarget: E}) => void};
		type Attributes<E> = Handlers<E> & {[attribute: string]: unknown};
		type Tags = {[K in keyof HTMLElementTagNameMap]: Attributes<HTMLElementTagNameMap[K]>} & {[K in Exclude<keyof SVGElementTagNameMap, keyof HTMLElementTagNameMap>]: Attributes<SVGElementTagNameMap[K]>};
		// (the events whose names are two words: their camelCase handler)
		type EventNames = {pointerdown: "PointerDown"; pointerup: "PointerUp"; pointermove: "PointerMove"; pointerenter: "PointerEnter"; pointerleave: "PointerLeave"; pointerover: "PointerOver"; pointerout: "PointerOut"; pointercancel: "PointerCancel"; gotpointercapture: "GotPointerCapture"; lostpointercapture: "LostPointerCapture"; mousedown: "MouseDown"; mouseup: "MouseUp"; mousemove: "MouseMove"; mouseenter: "MouseEnter"; mouseleave: "MouseLeave"; mouseover: "MouseOver"; mouseout: "MouseOut"; keydown: "KeyDown"; keyup: "KeyUp"; keypress: "KeyPress"; focusin: "FocusIn"; focusout: "FocusOut"; dblclick: "DoubleClick"; contextmenu: "ContextMenu"; beforeinput: "BeforeInput"; touchstart: "TouchStart"; touchend: "TouchEnd"; touchmove: "TouchMove"; touchcancel: "TouchCancel"; dragstart: "DragStart"; dragend: "DragEnd"; dragenter: "DragEnter"; dragleave: "DragLeave"; dragover: "DragOver"; animationstart: "AnimationStart"; animationend: "AnimationEnd"; animationiteration: "AnimationIteration"; transitionend: "TransitionEnd"; transitionstart: "TransitionStart"; compositionstart: "CompositionStart"; compositionend: "CompositionEnd"; scrollend: "ScrollEnd"};
		interface IntrinsicElements extends Tags {
			[tag: string]: {[attribute: string]: unknown};
		}
	}
}

export {};
