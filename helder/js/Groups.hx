package helder.js;

// The runtime's parts a TypeScript program installs by use, listed here
// alone: each group's name (a dotted one a part of another's: dom.frames),
// its installer (Builtins.install<installer>, Seed.libInstall<installer>)
// and the names a program spells that need it (a global, or a member called
// by name on any receiver). The frontend's Features reads it, the build's
// report names the groups, and package.json's "helder": {"include",
// "exclude"} take their names. What no group's names reach a program has
// always (Object, Array, Math...).
class Groups {
	public static final list:Array<Group> = [
		{name: "regexp", installer: "RegExp", names: ["RegExp", "match", "matchAll", "search"]},
		// (also a pattern's \p{...}: Features)
		{name: "regexp.properties", installer: "RegExpProperties", names: []},
		{name: "string.normalize", installer: "Normalize", names: ["normalize"]},
		{name: "date", installer: "Date", names: ["Date"]},
		{name: "buffers", installer: "Buffers", names: ["ArrayBuffer", "DataView", "SharedArrayBuffer"]},
		{name: "typedarrays", installer: "TypedArrays", names: ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array",
			"Uint32Array", "Float16Array", "Float32Array", "Float64Array"]},
		{name: "json", installer: "Json", names: ["JSON", "rawJSON", "isRawJSON"]},
		{name: "iterator.helpers", installer: "IteratorHelpers", names: ["Iterator", "take", "drop", "toArray", "flatMap", "map", "filter", "reduce",
			"forEach", "some", "every", "find"]},
		// (also await and async: Features)
		{name: "promise", installer: "Promise", names: ["Promise", "then", "setTimeout", "setInterval", "setImmediate", "clearTimeout", "clearInterval",
			"clearImmediate", "queueMicrotask"]},
		{name: "array.fromasync", installer: "FromAsync", names: ["fromAsync"]},
		{name: "set.methods", installer: "SetMethods", names: ["union", "intersection", "difference", "symmetricDifference", "isSubsetOf",
			"isSupersetOf", "isDisjointFrom"]},
		{name: "uri", installer: "Uri", names: ["encodeURI", "decodeURI", "encodeURIComponent", "decodeURIComponent"]},
		{name: "structuredclone", installer: "StructuredClone", names: ["structuredClone"]},
		{name: "proxy", installer: "Proxy", names: ["Proxy"]},
		{name: "reflect", installer: "Reflect", names: ["Reflect"]},
		{name: "web", installer: "WebGlobals", names: ["TextEncoder", "TextDecoder", "crypto", "performance", "atob", "btoa"]},
		// (navigator's language and languages: helder.web.Navigator)
		{name: "navigator", installer: "Navigator", names: ["navigator"]},
		// (localStorage, kept between runs, and sessionStorage: helder.web.storage.Storage)
		{name: "storage", installer: "Storage", names: ["localStorage", "sessionStorage", "Storage", "getItem", "setItem", "removeItem"]},
		// (also a TSX handler, onClick: its event a script's Event)
		{name: "dom", installer: "Dom", names: ["document", "window", "self", "EventTarget", "Event", "CustomEvent", "UIEvent", "MouseEvent",
			"PointerEvent", "KeyboardEvent", "FocusEvent", "WheelEvent", "InputEvent", "ErrorEvent", "Node", "Element", "HTMLElement", "Document",
			"DocumentFragment", "Text", "Comment", "DOMException", "DOMParser", "AbortController", "AbortSignal", "NodeList", "HTMLCollection",
			"addEventListener", "removeEventListener", "dispatchEvent", "MutationObserver", "MutationRecord", "NodeFilter", "NodeIterator", "TreeWalker",
			"Range", "StaticRange"]},
		{name: "dom.frames", installer: "DomFrames", names: ["requestAnimationFrame", "cancelAnimationFrame", "matchMedia", "ResizeObserver",
			"IntersectionObserver", "getBoundingClientRect", "getClientRects", "DOMRect", "DOMRectReadOnly", "innerWidth", "innerHeight",
			"devicePixelRatio", "MediaQueryList", "getComputedStyle"]},
		// (a script writing attributes, classes or markup from strings: the open world, the cascade and every tag)
		{name: "dom.open", installer: "DomOpen", names: ["setAttribute", "setAttributeNS", "toggleAttribute", "className", "classList", "innerHTML",
			"outerHTML", "createElement", "createElementNS", "DOMParser", "insertAdjacentHTML", "cssText"]},
		{name: "clipboard", installer: "DomClipboard", names: ["clipboard", "ClipboardItem", "ClipboardEvent", "DataTransfer", "writeText", "readText",
			"clipboardData"]},
		// (Canvas 2D: a <canvas>'s context and what it draws with, helder.engine.dom.canvas's through WebBind)
		{name: "canvas", installer: "DomCanvas", names: ["getContext", "toDataURL", "CanvasRenderingContext2D", "Path2D", "ImageData", "DOMMatrix",
			"CanvasGradient", "CanvasPattern", "TextMetrics"]},
		// (eval, Function of source: the interpreter, with every group; Features finds them, Seed.libInstallEval where helder.eval is defined)
		{name: "eval", installer: "Eval", names: []},
		// (every group, for a program the names do not describe: globalThis, a method called by a computed name)
		{name: "all", installer: "All", names: ["globalThis"]}
	];

	// a group by its name (null: none is called that)
	public static function named(name:String):Null<Group> {
		for (g in list) if (g.name == name) return g;
		return null;
	}
}

typedef Group = {
	final name:String;
	final installer:String;
	final names:Array<String>;
}
