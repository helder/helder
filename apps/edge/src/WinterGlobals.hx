import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Values;
import helder.js.eval.Eval;
import helder.js.eval.Modules;

// The globals: ECMAScript's (with Intl), and the Minimum Common Web API's
// (WinterCG / WinterTC) that helder has: console, timers, queueMicrotask,
// structuredClone, performance, TextEncoder/TextDecoder, URL and
// URLSearchParams, atob/btoa, crypto.getRandomValues/randomUUID,
// AbortController/AbortSignal, EventTarget/Event, DOMException. What the
// installers bring besides (the DOM's events, navigator) is taken off the
// global object, so a script finds only these.
class WinterGlobals {
	// (the web's, beyond ECMAScript's own)
	static final WEB = [
		"console", "setTimeout", "setInterval", "clearTimeout", "clearInterval", "queueMicrotask", "structuredClone", "performance",
		"TextEncoder", "TextDecoder", "URL", "URLSearchParams", "atob", "btoa", "crypto", "Crypto", "AbortController", "AbortSignal",
		"EventTarget", "Event", "CustomEvent", "DOMException", "Performance", "PerformanceEntry", "PerformanceMark", "PerformanceMeasure",
		"PerformanceObserver", "PerformanceObserverEntryList", "reportError", "self", "globalThis"
	];

	// ECMAScript's own globals (ECMA-262 §19, ECMA-402's Intl)
	static final ES = [
		"globalThis", "Infinity", "NaN", "undefined", "eval", "isFinite", "isNaN", "parseFloat", "parseInt", "decodeURI", "decodeURIComponent",
		"encodeURI", "encodeURIComponent", "escape", "unescape", "AggregateError", "Array", "ArrayBuffer", "BigInt", "BigInt64Array",
		"BigUint64Array", "Boolean", "DataView", "Date", "Error", "EvalError", "FinalizationRegistry", "Float16Array", "Float32Array",
		"Float64Array", "Function", "Int8Array", "Int16Array", "Int32Array", "Iterator", "Map", "Number", "Object", "Promise", "Proxy",
		"RangeError", "ReferenceError", "RegExp", "Set", "SharedArrayBuffer", "String", "Symbol", "SyntaxError", "TypeError", "Uint8Array",
		"Uint8ClampedArray", "Uint16Array", "Uint32Array", "URIError", "WeakMap", "WeakRef", "WeakSet", "Atomics", "JSON", "Math", "Reflect",
		"Intl", "SuppressedError", "DisposableStack", "AsyncDisposableStack"
	];

	public static function install() {
		Seed.libInit();
		Builtins.installRegExp();
		Builtins.installRegExpProperties();
		Builtins.installNormalize();
		Builtins.installDate();
		Builtins.installBuffers();
		Builtins.installTypedArrays();
		Builtins.installJson();
		Builtins.installIteratorHelpers();
		Builtins.installPromise();
		Builtins.installFromAsync();
		Builtins.installSetMethods();
		Builtins.installUri();
		Builtins.installStructuredClone();
		Builtins.installProxy();
		Builtins.installReflect();
		Builtins.installWeakRefs();
		Builtins.installWebGlobals();
		Builtins.installWebUrl();
		Builtins.installIntl();
		Builtins.installBigInt();
		Builtins.installEvents();
		Eval.install();
		Modules.install();
		var g:JsObject = Builtins.globals.get("globalThis");
		if (!g.hasOwn("self")) g.setOwn("self", g, Attr.HIDDEN);
		prune(g);
	}

	// (the rest off the global object; the engine's own table keeps them, for what it calls itself)
	static function prune(g:JsObject) {
		var keep = new Map<String, Bool>();
		for (n in ES) keep.set(n, true);
		for (n in WEB) keep.set(n, true);
		var names = g.ownNames();
		if (names == null) return;
		for (s in names.copy()) {
			if (keep.exists(s)) continue;
			g.removeOwn(s);
			Builtins.globals.remove(s);
		}
	}
}
