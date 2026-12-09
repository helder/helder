package helder.js;

import helder.js.Values;
import helder.js.Symbols.JsSymbol;
import helder.js.Lib.*;
import helder.js.Objects.*;
import helder.js.Arrays.*;
import helder.js.Strings.*;
import helder.js.Collections.*;
import helder.js.Globals.*;

// Built-in objects: prototypes, constructors and their methods.
@:access(helder.js.Objects)
@:access(helder.js.Arrays)
@:access(helder.js.Strings)
@:access(helder.js.Collections)
@:access(helder.js.Globals)
class Builtins {
	public static var ObjectProto:JsObject;
	public static var FunctionProto:JsObject;
	public static var ArrayProto:JsObject;
	public static var StringProto:JsObject;
	public static var NumberProto:JsObject;
	public static var BooleanProto:JsObject;
	public static var SymbolProto:JsObject;
	public static var ErrorProto:JsObject;
	public static var IteratorProto:JsObject;
	public static var ArrayIteratorProto:JsObject;
	public static var MapIteratorProto:JsObject;
	public static var SetIteratorProto:JsObject;
	public static var StringIteratorProto:JsObject;
	public static var MapProto:JsObject;
	public static var SetProto:JsObject;
	public static var globals:Map<String, Dynamic> = null;
	public static var arrayIterationChanged = false;
	// (Array.prototype's push or pop replaced or deleted: Seed.libPushNumber's guard)
	public static var arrayMethodsChanged = false;
	static var watching = false;

	public static function arrayProtoChanged(k:String):Void {
		if (!watching) return;
		if (k == "push" || k == "pop") arrayMethodsChanged = true;
		if (k == Symbols.iterator) arrayIterationChanged = true;
	}
	public static var boundTarget = "\x00@target";
	static var errors:Map<String, JsFunction> = [];
	static var ready = false;
	static var asyncExpected = false;
	static var asyncDone = 0;
	public static function checkAsyncTest():Void {
		if (asyncExpected && asyncDone != 1) error("Test262Error", "$DONE was not called exactly once");
	}

	public static function nativeFunction(name:String, arity:Int, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic, constructor = false):JsFunction return native(name, arity, fn, constructor);

	static function native(name:String, arity:Int, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic, constructor = false):JsFunction {
		var f = new JsFunction(FunctionProto, constructor ? JsFunction.PLAIN : JsFunction.METHOD, name, arity);
		f.native = fn;
		return f;
	}

	static function method(target:JsObject, name:String, arity:Int, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic):Void
		target.setOwn(name, native(Symbols.functionName(name), arity, fn), Attr.HIDDEN);

	// a method reading at most three arguments, each by its place: its fixed
	// entry (JsFunction.fixed, what Lib.call0...3 call: no list), the list's form made from it
	static function fixed(target:JsObject, name:String, arity:Int, fn:(Dynamic, Dynamic, Dynamic, Dynamic) -> Dynamic):Void {
		var f = native(Symbols.functionName(name), arity, (t, a, _) -> fn(t, arg(a, 0), arg(a, 1), arg(a, 2)));
		f.fixed = fn;
		target.setOwn(name, f, Attr.HIDDEN);
	}

	static function getter(target:JsObject, name:String, fn:Dynamic->Dynamic):Void
		target.setOwn(name, new Accessor(native("get " + Symbols.functionName(name), 0, (t, _, _) -> fn(t)), null), Attr.HIDDEN);

	static function constant(target:JsObject, name:String, v:Dynamic):Void target.setOwn(name, v, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);

	// (source the page's own markup gave, an event handler attribute's, compiled by the Function constructor: not a
	// string a script compiles, so not eval's to allow; Eval.ensure)
	@:noCompletion public static var markup = 0;
	// (a javascript: URL's script, its navigation checked already: run once as it is, by eval or a string timer)
	@:noCompletion public static var navigated:Array<String> = [];

	static function constructor(name:String, arity:Int, proto:JsObject, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic):JsFunction {
		var c = native(name, arity, fn, true);
		c.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		proto.setOwn("constructor", c, Attr.HIDDEN);
		globals.set(name, c);
		return c;
	}

	static function callback(f:Dynamic):Dynamic {
		if (!isCallable(f)) error("TypeError", Seed.text(f) + " is not a function");
		return f;
	}

	public static function init():Void {
		if (ready) return;
		ready = true;
		#if (hxmc.dev || helder.devtools)
		// (devtools: the Runtime and Debugger domains)
		helder.js.eval.Inspector.install();
		#end
		globals = [];
		ObjectProto = new JsObject(null);
		FunctionProto = new JsFunction(ObjectProto, JsFunction.METHOD, "", 0);
		(cast FunctionProto : JsFunction).native = (_, _, _) -> undef();
		ArrayProto = new JsArray(ObjectProto);
		// (its own shape: its writes are watched, so no site writes it from a record)
		ArrayProto.shape = ArrayProto.shape.dictionary();
		StringProto = new JsObject(ObjectProto);
		NumberProto = new JsObject(ObjectProto);
		BooleanProto = new JsObject(ObjectProto);
		SymbolProto = new JsObject(ObjectProto);
		ErrorProto = new JsObject(ObjectProto);
		IteratorProto = new JsObject(ObjectProto);
		ArrayIteratorProto = new JsObject(IteratorProto);
		MapIteratorProto = new JsObject(IteratorProto);
		SetIteratorProto = new JsObject(IteratorProto);
		StringIteratorProto = new JsObject(IteratorProto);
		MapProto = new JsObject(ObjectProto);
		SetProto = new JsObject(ObjectProto);
		setupObject();
		setupFunction();
		setupArray();
		setupString();
		setupNumber();
		setupBoolean();
		setupSymbol();
		setupErrors();
		setupIterators();
		setupCollections();
		setupGlobals();
		Numbers.setup();
		Async.setup();
		freeze();
		watching = true;
	}

	// The built-ins' members frozen (Attr.FROZEN), those of Object, Array,
	// String, Number, Boolean, Symbol, Map, Set, WeakMap, WeakSet, Promise,
	// RegExp, Date, JSON, Math, Reflect and the typed arrays, their
	// constructors and prototypes: compiled code calls them as they are
	// (lower.Expressions' iteration loops), and a write to one throws.
	// Members a later installer adds are frozen after it.
	static final frozen = ["Object", "Array", "String", "Number", "Boolean", "Symbol", "Map", "Set", "WeakMap", "WeakSet", "Promise", "RegExp", "Date", "JSON", "Math",
		"Reflect", "ArrayBuffer", "DataView", "Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "Float16Array",
		"Float32Array", "Float64Array"];

	// Whether built-in constructors and prototypes are frozen (true for closed-world Helder apps;
	// web browser content processes disable this so page polyfills like core-js can patch globals).
	public static var freezeBuiltins = true;

	public static function unfreeze():Void {
		freezeBuiltins = false;
		if (globals != null) (globals.get("Math") : JsObject).extensible = true;
		function members(o:JsObject) {
			var names = o.ownNames();
			if (names != null) for (k in names.copy()) {
				var a = o.attr(k);
				if (a & Attr.FROZEN != 0) o.setOwn(k, o.getOwn(k), a & ~(Attr.FROZEN | Attr.LOCKED));
			}
		}
		for (name in frozen) {
			var g:Dynamic = globals.get(name);
			if (!Std.isOfType(g, JsObject)) continue;
			var o:JsObject = g;
			members(o);
			if (!Std.isOfType(o, JsFunction) || !o.hasOwn("prototype")) continue;
			var p:JsObject = o.getOwn("prototype");
			while (p != null && p != ObjectProto) {
				members(p);
				p = p.proto;
			}
		}
		members(ObjectProto);
	}

	static function freeze():Void {
		if (!freezeBuiltins) return;
		function members(o:JsObject) {
			var names = o.ownNames();
			if (names != null) for (k in names.copy()) {
				var a = o.attr(k);
				// (one locked already cannot change: unfreeze leaves it)
				if (a & (Attr.FROZEN | Attr.LOCKED) == 0) o.setOwn(k, o.getOwn(k), a | Attr.FROZEN | Attr.LOCKED);
			}
		}
		for (name in frozen) {
			var g:Dynamic = globals.get(name);
			if (!Std.isOfType(g, JsObject)) continue;
			var o:JsObject = g;
			members(o);
			if (!Std.isOfType(o, JsFunction) || !o.hasOwn("prototype")) continue;
			var p:JsObject = o.getOwn("prototype");
			while (p != null && p != ObjectProto) {
				members(p);
				p = p.proto;
			}
		}
		members(ObjectProto);
	}

	// The built-ins a program installs when it uses them (the frontend calls
	// these, helder.tools.tsc.lower.Features): what it does not install is
	// code nothing reaches, which hxmc leaves out.
	static var installed:Map<String, Bool> = [];

	static function once(group:String):Bool {
		if (installed.exists(group)) return false;
		installed.set(group, true);
		return true;
	}

	public static function installRegExp() if (once("RegExp")) {
		Regex.setup();
		RegexEscapes.setup();
		createRegExp = Regex.create;
		freeze();
		publish();
	}

	public static function installNormalize() if (once("normalize")) normalizeString = Normalization.normalize;

	// (\p{...}'s tables: a program whose patterns name a property)
	public static function installRegExpProperties() if (once("RegExp properties")) {
		installRegExp();
		RegexParser.properties = UnicodeProperties.lookup;
	}

	public static function installDate() if (once("Date")) {
		Dates.setup();
		freeze();
		publish();
	}

	public static function installBuffers() if (once("buffers")) {
		Buffers.setup();
		freeze();
		publish();
	}

	public static function installTypedArrays() if (once("typed arrays")) {
		TypedArrays.install();
		freeze();
		publish();
	}

	public static function installJson() if (once("JSON")) {
		Json.setup();
		freeze();
		publish();
	}

	public static function installIteratorHelpers() if (once("Iterator")) {
		Iterators.setup();
		freeze();
		publish();
	}

	public static function installPromise() if (once("Promise")) {
		Promises.setup();
		freeze();
		publish();
	}

	public static function installFromAsync() if (once("fromAsync")) {
		installPromise();
		AsyncArray.setup();
		freeze();
	}

	public static function installSetMethods() if (once("Set methods")) {
		Sets.setup();
		freeze();
	}

	public static function installUri() if (once("URI")) {
		globals.set("encodeURIComponent", native("encodeURIComponent", 1, (_, a, _) -> encodeUri(Seed.text(arg(a, 0)), "-_.!~*'()")));
		globals.set("encodeURI", native("encodeURI", 1, (_, a, _) -> encodeUri(Seed.text(arg(a, 0)), "-_.!~*'();/?:@&=+$,#")));
		globals.set("decodeURIComponent", native("decodeURIComponent", 1, (_, a, _) -> decodeUri(Seed.text(arg(a, 0)), "")));
		globals.set("decodeURI", native("decodeURI", 1, (_, a, _) -> decodeUri(Seed.text(arg(a, 0)), ";/?:@&=+$,#")));
		globals.set("escape", native("escape", 1, (_, a, _) -> escapeString(Seed.text(arg(a, 0)))));
		globals.set("unescape", native("unescape", 1, (_, a, _) -> unescapeString(Seed.text(arg(a, 0)))));
		freeze();
		publish();
	}

	public static function installProxy() if (once("Proxy")) {
		Proxies.setup();
		freeze();
		publish();
	}

	public static function installReflect() if (once("Reflect")) {
		Globals.setupReflect();
		freeze();
		publish();
	}

	public static function installWeakRefs() if (once("weak refs")) {
		Weaks.setup();
		publish();
	}

	public static function installWebGlobals() if (once("web globals")) {
		WebGlobals.setup();
		publish();
	}

	// Web Cryptography API's crypto.subtle, SubtleCrypto and CryptoKey (WebBind's, from helder.web.crypto)
	public static function installWebCrypto() if (once("web crypto")) {
		helder.js.dom.Cryptos.setup();
		publish();
	}

	// navigator: the user's languages (helder.web.Navigator), userAgent, onLine
	public static function installNavigator() if (once("navigator")) {
		helder.js.dom.Navigators.setup();
		publish();
	}

	// the Web Storage API: localStorage, sessionStorage (helder.web.storage.Storage)
	public static function installStorage() if (once("storage")) {
		helder.js.dom.Storages.setup();
		publish();
	}

	// the Indexed Database API: indexedDB, IDBFactory, IDBDatabase, IDBTransaction, ... (helder.js.dom.IndexedDb)
	public static function installIndexedDb() if (once("idb")) {
		installEvents();
		helder.js.dom.IndexedDb.setup();
		publish();
	}

	// the Fetch Standard: fetch, Headers, Request, Response (helder.web.fetch through WebBind)
	public static function installFetch() if (once("fetch")) {
		installPromise();
		installFile();
		Interop.hostLoop();
		helder.js.dom.Fetches.setup();
		publish();
	}

	// Service Workers & Cache API: caches, CacheStorage, Cache, navigator.serviceWorker, ServiceWorker*, FetchEvent, ExtendableEvent
	public static function installServiceWorker() if (once("serviceworker")) {
		installNavigator();
		installFetch();
		installEvents();
		helder.js.dom.CacheStorage.setup();
		helder.js.dom.ServiceWorkers.setup();
		publish();
	}

	// WebAssembly: binary decoder, validator, flat-slot interpreter, ARM64/x86_64 Baseline JIT, and WebAssembly JS API
	public static function installWebAssembly() if (once("wasm")) {
		installBuffers();
		installTypedArrays();
		installBigInt();
		installPromise();
		helder.js.wasm.WebAssembly.setup();
		publish();
	}

	// hook registered by installFile() so DOM controls installed later get FileList / DataTransfer.items
	static var onDomControls:Null<Void->Void> = null;

	// the W3C File API: Blob, File, FileReader, URL.createObjectURL / revokeObjectURL
	public static function installFile() if (once("file")) {
		installEvents();
		helder.js.dom.Files.setup();
		onDomControls = helder.js.dom.Files.attachDomControls;
		publish();
	}

	// the XMLHttpRequest Standard: XMLHttpRequest, XMLHttpRequestUpload, ProgressEvent, FormData
	public static function installXhr() if (once("xhr")) {
		installEvents();
		Interop.hostLoop();
		helder.js.dom.Xhrs.setup();
		publish();
	}

	// RFC 6455's client as a script's WebSocket, CloseEvent (helder.web.net)
	public static function installWebSocket() if (once("websocket")) {
		installFile();
		installTypedArrays();
		Interop.hostLoop();
		helder.js.dom.WebSockets.setup();
		publish();
	}

	// server-sent events: EventSource (helder.web.net)
	public static function installEventSource() if (once("eventsource")) {
		installEvents();
		Interop.hostLoop();
		helder.js.dom.EventSources.setup();
		publish();
	}

	// the WHATWG Streams, Compression Streams, and Encoding Streams Standards
	public static function installStreams() if (once("streams")) {
		installPromise();
		helder.js.dom.Streams.setup();
		publish();
	}

	// DOM Events, EventTarget, AbortController/AbortSignal, DOMException (without Nodes/CssSelector)
	public static function installEvents() if (once("events")) {
		installPromise();
		helder.js.dom.Events.setup();
		publish();
	}

	// the DOM: the window as the global object, its document (helder.js.dom)
	public static function installDom() if (once("dom")) {
		installEvents();
		helder.js.dom.Dom.setup();
	}

	// the rendering's update: animation frames, observers, matchMedia (on helder.engine.ui's clock)
	public static function installDomFrames() if (once("dom frames")) {
		installDom();
		helder.js.dom.Frames.setup();
		publish();
	}

	// a script writing attributes, classes or markup from strings: the open world (the cascade styles the window's document)
	public static function installDomOpen() if (once("dom open")) {
		installDom();
		helder.engine.ui.HtmlOpen.use();
		helder.engine.css.CssInline.parsing();
	}

	// an element's inline style: CSSStyleDeclaration (helder.js.dom.Styles), the cascade styling what it sets
	public static function installDomStyle() if (once("dom style")) {
		installDomOpen();
		helder.js.dom.Styles.setupInline();
		publish();
	}

	// URL and URLSearchParams (helder.js.Urls)
	public static function installWebUrl() if (once("URL")) {
		Urls.setup();
		publish();
	}

	// ECMA-402 Internationalization API (helder.js.Intl)
	public static function installIntl() if (once("Intl")) {
		Intl.setup();
		publish();
	}

	// BigInt (helder.js.BigInts)
	public static function installBigInt() if (once("BigInt")) {
		BigInts.setup();
		publish();
	}

	// window.location and document.location (helder.js.dom.Locations)
	public static function installDomLocation() if (once("dom location")) {
		installDom();
		helder.js.dom.Locations.setup();
		publish();
	}

	// iframes' windows and documents, window.parent, top and frames (helder.js.dom.Iframes)
	public static function installDomIframe() if (once("dom iframe")) {
		installDomLocation();
		installDomMessaging();
		helder.js.dom.Iframes.setup();
		publish();
	}

	// custom elements (helder.js.dom.CustomElements)
	public static function installDomCustom() if (once("dom custom")) {
		installDom();
		helder.js.dom.CustomElements.setup();
		publish();
	}

	// XPath (helder.js.dom.XPaths, helder.engine.dom.XPath)
	public static function installDomXPath() if (once("dom xpath")) {
		installDom();
		helder.js.dom.XPaths.setup();
		publish();
	}

	// an element's dataset (helder.js.dom.Datasets)
	public static function installDomDataset() if (once("dom dataset")) {
		installDom();
		helder.js.dom.Datasets.setup();
		publish();
	}

	// shadow trees: attachShadow, ShadowRoot, slots (helder.js.dom.Shadows)
	public static function installDomShadow() if (once("dom shadow")) {
		installDom();
		helder.js.dom.Shadows.setup();
		publish();
	}

	// document.cookie (helder.js.dom.Cookies)
	public static function installDomCookie() if (once("dom cookie")) {
		installDom();
		helder.js.dom.Cookies.setup();
	}

	// form controls, forms and labels (helder.js.dom.Forms)
	public static function installDomForms() if (once("dom forms")) {
		installDom();
		helder.js.dom.Forms.setup();
		if (onDomControls != null) onDomControls();
		publish();
	}

	// the document's selection (helder.js.dom.Selections)
	public static function installDomSelection() if (once("dom selection")) {
		installDom();
		helder.js.dom.Selections.setup();
		publish();
	}

	// the Clipboard API: navigator.clipboard, ClipboardItem, ClipboardEvent, DataTransfer
	public static function installDomClipboard() if (once("dom clipboard")) {
		installDom();
		helder.js.dom.Clipboards.setup();
		if (onDomControls != null) onDomControls();
		publish();
	}

	// Canvas 2D: a <canvas>'s context, Path2D, ImageData, DOMMatrix and the rest (WebBind's, from helder.engine.dom.canvas)
	public static function installDomCanvas() if (once("dom canvas")) {
		installDom();
		helder.js.dom.Canvases.setup();
		publish();
	}

	// MessageChannel, MessagePort and MessageEvent (helder.js.dom.Messages)
	public static function installDomMessaging() if (once("dom messaging")) {
		installDom();
		helder.js.dom.Messages.setup();
		publish();
	}

	public static function installStructuredClone() if (once("structuredClone")) {
		globals.set("structuredClone", native("structuredClone", 1, (_, a, _) -> {
			var opt = arg(a, 1);
			var transfer:Null<Array<Dynamic>> = null;
			if (opt != null && !same(opt, undef())) {
				if (!isObject(opt)) error("TypeError", "The provided value is not of type 'StructuredSerializeOptions'.");
				var t = getNamed(opt, "transfer");
				if (t != null && !same(t, undef())) transfer = toList(t);
			}
			return cloneWithTransfer(arg(a, 0), transfer);
		}));
		freeze();
		publish();
	}

	// everything, for a program the frontend cannot see through (globalThis by a computed name)
	public static function installAll() {
		installRegExp();
		installRegExpProperties();
		installNormalize();
		installDate();
		installBuffers();
		installTypedArrays();
		installJson();
		installIteratorHelpers();
		installPromise();
		installFromAsync();
		installSetMethods();
		installUri();
		installStructuredClone();
		installProxy();
		installReflect();
		installWeakRefs();
		installWebGlobals();
		installNavigator();
		installStorage();
		installWebUrl();
		installIntl();
		installBigInt();
	}

	// an installer's new globals, also as globalThis's properties
	static function publish() {
		var g:JsObject = globals.get("globalThis");
		for (name => v in globals) if (name != "globalThis" && !g.hasOwn(name)) g.setOwn(name, v, Attr.HIDDEN);
	}

	// (set by their installers: the string methods that need them reach them through these)
	static var createRegExp:(String, String) -> Dynamic = null;
	static var normalizeString:(String, String) -> String = null;

	public static function global(name:String):Dynamic {
		if (globals.exists(name)) return globals.get(name);
		// (the global object's own properties are globals too: an accessor, a property written later)
		var g:JsObject = globals.get("globalThis");
		if (g != null && Lib.has(g, name)) return Lib.get(g, name);
		var n = named == null ? null : named(name);
		if (n != null) return n;
		return error("ReferenceError", name + " is not defined");
	}

	// (the window's named properties, where a document is the global's: its elements by id or name)
	public static var named:Null<String->Dynamic> = null;

	// Function
	public static var thrower:JsFunction;
	// (a function's source, where it was interpreted: helder.js.eval's)
	public static var sourceOf:JsFunction->Null<String> = null;

	static function setupFunction():Void {
		var p = FunctionProto;
		// (%ThrowTypeError%, one function: a strict arguments' callee too)
		thrower = native("", 0, (_, _, _) -> error("TypeError", "'caller', 'callee' and 'arguments' may not be accessed on strict functions or their arguments"));
		thrower.setOwn("length", 0, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		thrower.setOwn("name", "", Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		thrower.extensible = false;
		for (name in ["caller", "arguments"]) p.setOwn(name, new Accessor(thrower, thrower), Attr.HIDDEN);
		Named.only("call", method(p, "call", 1, (t, a, _) -> call(t, arg(a, 0), a.slice(1))));
		Named.only("apply", fixed(p, "apply", 2, (t, a0:Dynamic, a1:Dynamic, _) -> call(t, a0, a1 == null || a1 == undef() ? [] : arrayLikeList(a1))));
		Named.only("bind", method(p, "bind", 1, (t, a, _) -> {
			var target:JsFunction = callback(t);
			var self = arg(a, 0);
			var bound = a.slice(1);
			var f:JsFunction = null;
			var length = 0.0;
			if (hasOwnKey(target, "length")) {
				var n = getNamed(target, "length");
				if (isNumber(n)) length = Math.max(0, toIntegerOrInfinity(n) - bound.length);
			}
			var name = getNamed(target, "name");
			var hasBound = bound.length > 0;
			f = native("bound " + (Std.isOfType(name, String) ? name : ""), length < 1e9 ? Std.int(length) : 0,
				(_, more, nt) -> {
					var passed = hasBound ? bound.concat(more) : more;
					return nt == undef() ? call(target, self, passed) : construct(target, passed, nt == f ? target : nt);
				},
				isConstructor(target));
			if (target.bits & JsObject.PROXY == 0) {
				if (!hasBound && target.boundFn != null && target.boundArgs == null) {
					f.boundFn = target.boundFn;
					f.boundSelf = target.boundSelf;
				} else {
					f.boundFn = target;
					f.boundSelf = self;
					if (hasBound) f.boundArgs = bound;
				}
			}
			if (length >= 1e9) f.setOwn("length", length, Attr.HIDDEN | Attr.READONLY);
			f.proto = prototypeOf(target);
			f.setOwn(boundTarget, target, Attr.HIDDEN);
			return f;
		}));
		fixed(p, "toString", 0, (t, _, _, _) -> {
			if (!Std.isOfType(t, JsFunction)) error("TypeError", "Function.prototype.toString requires that 'this' be a Function");
			var f:JsFunction = cast t;
			return (sourceOf == null ? null : sourceOf(f)) ?? (f.kind >= JsFunction.BASE && f.native == null ? "class " + f.name + " { }" : "function " + f.name + "() { [native code] }");});
		fixed(p, Symbols.hasInstance, 1, (t, a0:Dynamic, _, _) -> {
			return Std.isOfType(t, JsFunction) && ordinaryInstance(a0, t);});
		p.setOwn(Symbols.hasInstance, p.getOwn(Symbols.hasInstance), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		// (`Function("return this")`, how libraries find the global object, lodash's: a
		// sloppy function's `this` is globalThis; any other code is no string to compile)
		var c = constructor("Function", 1, p, (_, a, _) -> a.length == 1 && Std.isOfType(a[0], String) && StringTools.trim(a[0]) == "return this"
			? native("anonymous", 0, (_, _, _) -> globals.get("globalThis")) : error("EvalError", "Code generation from strings is not supported"));
	}

	// Number, Boolean, Symbol
	static function setupNumber():Void {
		var p = NumberProto;
		p.setOwn(Objects.PRIMITIVE, 0.0, Attr.HIDDEN);
		var c = constructor("Number", 1, p, (_, a, nt) -> {
			var given:Dynamic = a.length == 0 ? 0 : toPrimitive(a[0], "number");
			var v = Seed.isBigInt(given) ? Seed.bigIntNumber(given) : Seed.numeric(given);
			if (nt == undef()) return (v : Dynamic);
			var o = wrap(v);
			o.proto = protoFrom(nt, NumberProto);
			return o;});
		Named.only("isNaN", fixed(c, "isNaN", 1, (_, a0:Dynamic, _, _) -> isNumber(a0) && Math.isNaN(a0)));
		Named.only("isFinite", fixed(c, "isFinite", 1, (_, a0:Dynamic, _, _) -> isNumber(a0) && Math.isFinite(a0)));
		Named.only("isInteger", fixed(c, "isInteger", 1, (_, a0:Dynamic, _, _) -> {
			var v:Dynamic = a0;
			return isNumber(v) && Math.isFinite(v) && Math.ffloor(v) == v;}));
		Named.only("isSafeInteger", fixed(c, "isSafeInteger", 1, (_, a0:Dynamic, _, _) -> {
			var v:Dynamic = a0;
			return isNumber(v) && Math.isFinite(v) && Math.ffloor(v) == v && Math.abs(v) <= 9007199254740991.0;}));
		constant(c, "NaN", Math.NaN);
		constant(c, "POSITIVE_INFINITY", Math.POSITIVE_INFINITY);
		constant(c, "NEGATIVE_INFINITY", Math.NEGATIVE_INFINITY);
		constant(c, "MAX_SAFE_INTEGER", 9007199254740991.0);
		constant(c, "MIN_SAFE_INTEGER", -9007199254740991.0);
		constant(c, "EPSILON", 2.220446049250313e-16);
		constant(c, "MAX_VALUE", 1.7976931348623157e308);
		constant(c, "MIN_VALUE", 5e-324);
		fixed(p, "valueOf", 0, (t, _, _, _) -> primitive(t, "number"));
	}

	static function setupBoolean():Void {
		var p = BooleanProto;
		p.setOwn(Objects.PRIMITIVE, false, Attr.HIDDEN);
		constructor("Boolean", 1, p, (_, a, nt) -> {
			var v = Seed.truth(arg(a, 0));
			if (nt == undef()) return (v : Dynamic);
			var o = wrap(v);
			o.proto = protoFrom(nt, BooleanProto);
			return o;});
		fixed(p, "toString", 0, (t, _, _, _) -> primitive(t, "boolean") ? "true" : "false");
		fixed(p, "valueOf", 0, (t, _, _, _) -> primitive(t, "boolean"));
	}

	static function setupSymbol():Void {
		var p = SymbolProto;
		var c = constructor("Symbol", 0, p, (_, a, nt) -> {
			if (nt != undef()) error("TypeError", "Symbol is not a constructor");
			return Symbols.create(arg(a, 0) == undef() ? undef() : Seed.text(arg(a, 0)));});
		for (name in ["iterator", "asyncIterator", "hasInstance", "toPrimitive", "toStringTag", "isConcatSpreadable", "match", "matchAll", "replace", "search", "split", "species", "unscopables", "dispose", "asyncDispose"]) constant(c, name, Symbols.wellKnown(name));
		fixed(c, "for", 1, (_, a0:Dynamic, _, _) -> Symbols.symbolFor(Seed.text(a0)));
		Named.only("keyFor", fixed(c, "keyFor", 1, (_, a0:Dynamic, _, _) -> {
			var s = a0;
			if (!Std.isOfType(s, Symbols.JsSymbol)) error("TypeError", Seed.text(s) + " is not a symbol");
			for (k => v in Symbols.registry) if (v == s) return k;
			return undef();}));
		fixed(p, "toString", 0, (t, _, _, _) -> Symbols.text(primitive(t, "symbol")));
		fixed(p, "valueOf", 0, (t, _, _, _) -> primitive(t, "symbol"));
		getter(p, "description", t -> (primitive(t, "symbol") : Symbols.JsSymbol).description);
		p.setOwn(Symbols.toStringTag, "Symbol", Attr.HIDDEN | Attr.READONLY);
		fixed(p, Symbols.toPrimitive, 1, (t, _, _, _) -> primitive(t, "symbol"));
		p.setOwn(Symbols.toPrimitive, p.getOwn(Symbols.toPrimitive), Attr.HIDDEN | Attr.READONLY);
	}

	// Errors
	public static function makeError(name:String, message:String):Dynamic {
		if (!ready) init();
		var c = errors.exists(name) ? errors.get(name) : errors.get("Error");
		return construct(c, [message], c);
	}

	static function setupErrors():Void {
		var base:JsFunction = null;
		for (name in ["Error", "TypeError", "RangeError", "ReferenceError", "SyntaxError", "URIError", "EvalError", "AggregateError", "Test262Error"]) {
			var p = name == "Error" ? ErrorProto : new JsObject(ErrorProto);
			p.setOwn("name", name, Attr.HIDDEN);
			p.setOwn("message", "", Attr.HIDDEN);
			var aggregate = name == "AggregateError";
			var c:JsFunction = null;
			c = constructor(name, aggregate ? 2 : 1, p, (_, a, nt) -> {
				var o = new JsError(protoFrom(nt == undef() ? c : nt, p));
				o.frames = Frames.capture();
				o.script = Frames.script();
				o.site = Frames.site;
				o.awaits = Async.awaits();
				var message = arg(a, aggregate ? 1 : 0);
				if (message != undef()) o.setOwn("message", Seed.text(message), Attr.HIDDEN);
				var options = arg(a, aggregate ? 2 : 1);
				if (isObject(options) && has(options, "cause")) o.setOwn("cause", get(options, "cause"), Attr.HIDDEN);
				if (aggregate) o.setOwn("errors", array(toList(arg(a, 0))), Attr.HIDDEN);
				return o;
			});
			if (name == "Error") {
				base = c;
				// (the stack written when first read: Frames)
				p.setOwn("stack", new Accessor(native("get stack", 0, (t, _, _) -> isObject(t) ? stackText(t) : error("TypeError", "Error.prototype.stack getter called on non-object")),
					native("set stack", 1, (t, v, _) -> {
						if (!isObject(t)) error("TypeError", "Error.prototype.stack setter called on non-object");
						if (!Std.isOfType(arg(v, 0), String)) error("TypeError", "Error.prototype.stack must be a string");
						if (t == p) error("TypeError", "Cannot assign to Error.prototype's stack");
						if (hasOwnKey(t, "stack")) put(t, "stack", v[0]);
						else Objects.createDataProperty(t, "stack", v[0]);
						return undef();
					})), Attr.HIDDEN);
				Named.only("isError", fixed(c, "isError", 1, (_, a0:Dynamic, _, _) -> Std.isOfType(a0, JsError)));
				c.setOwn("stackTraceLimit", (Frames.MAX : Float), 0);
				// (constructorOpt, the frames above a function left out, is not: the stack is from here)
				Named.only("captureStackTrace", fixed(c, "captureStackTrace", 1, (_, a0:Dynamic, _, _) -> {
					var o = a0;
					if (!isObject(o)) error("TypeError", "Invalid argument");
					put(o, "stack", errorText(o) + Frames.text(Frames.capture(), Frames.site, Async.awaits(), stackTraceLimit(), Frames.script()));
					return undef();}));
				fixed(p, "toString", 0, (t, _, _, _) -> {
					if (!isObject(t)) error("TypeError", "Error.prototype.toString called on non-object");
					return errorText(t);});
			}
			else c.proto = base;
			errors.set(name, c);
		}
	}

	// an error's stack: its text as it is when first read, then where it was made
	static function stackText(t:Dynamic):Dynamic {
		if (!Std.isOfType(t, JsError)) return undef();
		var e:JsError = t;
		if (e.stack == null) {
			e.stack = errorText(e) + Frames.text(e.frames, e.site, e.awaits, stackTraceLimit(), e.script);
			e.frames = null;
			e.awaits = null;
		}
		return e.stack;
	}

	// (Error.stackTraceLimit, when the stack is written)
	static function stackTraceLimit():Int {
		var v:Dynamic = get(errors.get("Error"), "stackTraceLimit");
		return Std.isOfType(v, Float) && v > 0 ? (v > 1000 ? 1000 : Std.int(v)) : 0;
	}

	// what an uncaught error prints: its stack, else (a value thrown that is
	// no error) the value and where it was thrown
	public static function uncaughtText(e:Dynamic, ?thrown:haxe.io.Bytes):String {
		if (Std.isOfType(e, JsError)) {
			var s = get(e, "stack");
			return Std.isOfType(s, String) ? s : errorText(e);
		}
		// (inspected as console.log has it where the program has a console; else as a string)
		return Named.either("console", Inspect.inspect(e), Seed.text(e)) + (thrown == null ? "" : Frames.text(thrown, Frames.site, null, stackTraceLimit()));
	}

	public static function errorText(t:Dynamic):String {
		var name = get(t, "name");
		var message = get(t, "message");
		var n = name == undef() ? "Error" : Seed.text(name);
		var m = message == undef() ? "" : Seed.text(message);
		return n == "" ? m : m == "" ? n : n + ": " + m;
	}

	// Iterators
	// (their own next methods: Steps)
	public static final stepping:Array<Dynamic> = [];

	static function setupIterators():Void {
		fixed(IteratorProto, Symbols.iterator, 0, (t, _, _, _) -> t);
		for (p in [ArrayIteratorProto, MapIteratorProto, SetIteratorProto, StringIteratorProto]) {
			Named.only("next", fixed(p, "next", 0, (t, _, _, _) -> {
				if (!Std.isOfType(t, JsIterator)) error("TypeError", "next method called on incompatible receiver " + describe(t));
				return iteratorNext(t);}));
			stepping.push(p.getOwn("next"));
		}
		ArrayIteratorProto.setOwn(Symbols.toStringTag, "Array Iterator", Attr.HIDDEN | Attr.READONLY);
		MapIteratorProto.setOwn(Symbols.toStringTag, "Map Iterator", Attr.HIDDEN | Attr.READONLY);
		SetIteratorProto.setOwn(Symbols.toStringTag, "Set Iterator", Attr.HIDDEN | Attr.READONLY);
		StringIteratorProto.setOwn(Symbols.toStringTag, "String Iterator", Attr.HIDDEN | Attr.READONLY);
	}

	public static function iteratorNext(it:JsIterator):Dynamic {
		var v = it.finished ? finished : iteratorStep(it);
		if (v == finished) {
			it.finished = true;
			return iterResult(undef(), true);
		}
		return iterResult(v, false);
	}

	public static function iteratorStep(it:JsIterator):Dynamic {
		var target:Dynamic = it.target;
		if (Std.isOfType(target, JsMap)) {
			var m:JsMap = target;
			while (it.index < m.keys.length) {
				var i = Std.int(it.index++);
				if (!m.active[i]) continue;
				return it.kind == "keys" ? m.keys[i] : it.kind == "entries" ? array([m.keys[i], m.values[i]]) : m.values[i];
			}
			return finished;
		}
		if (Std.isOfType(target, String)) {
			var s:String = target;
			if (it.index >= s.length) return finished;
			var i = Std.int(it.index++);
			var c = s.charCodeAt(i);
			// (iteration combines a valid surrogate pair, unlike indexed access)
			if (c >= 0xd800 && c <= 0xdbff && it.index < s.length) {
				var low = s.charCodeAt(i + 1);
				if (low >= 0xdc00 && low <= 0xdfff) {
					it.index++;
					return s.substr(i, 2);
				}
			}
			return s.charAt(i);
		}
		if (it.index >= (isObject(target) && (target : JsObject).form == Form.TYPED ? TypedArrays.elementCount(target) : lengthOf(target))) return finished;
		var i = it.index++;
		return it.kind == "keys" ? i : it.kind == "entries" ? array([i, get(target, i)]) : get(target, i);
	}
}
