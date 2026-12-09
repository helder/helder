package helder.js;

// The runtime's parts a TypeScript program installs by use, listed here
// alone: each group's name (a dotted one a part of another's: dom.frames),
// its installer (Builtins.install<installer>, Seed.libInstall<installer>)
// and the names a program spells that need it (a global, or a member called
// by name on any receiver); within another group, only when that one is
// installed (a name as common as value then links no DOM of its own). The frontend's Features reads it, the build's
// report names the groups, and package.json's "helder": {"include",
// "exclude"} take their names. What no group's names reach a program has
// always (Object, Array, Math...). A program whose names come when it runs
// (an interpreter's: helder.js.eval) installs every one (installEvery).
@:hxmc.memo
class Groups {
	// every group's installer called (Seed.libInstall<installer>), but eval's own: made from the
	// table when compiled, so a group added is installed too; one with no installer an error here
	public static macro function installEvery():haxe.macro.Expr {
		var seed = switch haxe.macro.Context.getType("helder.js.Seed") {
			case TInst(c, _): [for (f in c.get().statics.get()) f.name];
			case _: [];
		}
		var calls = [];
		for (g in list) {
			// (eval's the caller's own; a worker's only where helder.worker is defined, as Seed's)
			if (g.installer == "Eval" || g.installer == "DomWorker" && !haxe.macro.Context.defined("helder.worker")) continue;
			var name = "libInstall" + g.installer;
			if (!seed.contains(name)) haxe.macro.Context.error('Groups: ${g.name}\'s installer Seed.$name is missing', haxe.macro.Context.currentPos());
			calls.push(macro helder.js.Seed.$name());
		}
		// (an iframe's scripts: the interpreter is there)
		calls.push(macro helder.js.dom.FrameScripts.install());
		// (CSP's violations: the console's)
		calls.push(macro helder.js.dom.Violations.install());
		calls.push(macro helder.js.eval.Scripts.policies());
		calls.push(macro helder.js.dom.Csps.install());
		return macro $b{calls};
	}

	public static final list:Array<Group> = [
		{name: "regexp", installer: "RegExp", names: ["RegExp", "match", "matchAll", "search"]},
		// (also a pattern's \p{...}: Features)
		{name: "regexp.properties", installer: "RegExpProperties", names: []},
		{name: "string.normalize", installer: "Normalize", names: ["normalize"]},
		{name: "date", installer: "Date", names: ["Date"]},
		{name: "intl", installer: "Intl", names: ["Intl"]},
		{name: "bigint", installer: "BigInt", names: ["BigInt"]},
		{name: "buffers", installer: "Buffers", names: ["ArrayBuffer", "DataView", "SharedArrayBuffer"]},
		{name: "typedarrays", installer: "TypedArrays", names: ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array",
			"Uint32Array", "Float16Array", "Float32Array", "Float64Array", "BigInt64Array", "BigUint64Array"]},
		{name: "json", installer: "Json", names: ["JSON", "rawJSON", "isRawJSON"]},
		{name: "iterator.helpers", installer: "IteratorHelpers", names: ["Iterator", "take", "drop", "toArray", "flatMap", "map", "filter", "reduce",
			"forEach", "some", "every", "find"]},
		// (also await and async: Features)
		{name: "promise", installer: "Promise", names: ["Promise", "then", "setTimeout", "setInterval", "setImmediate", "clearTimeout", "clearInterval",
			"clearImmediate", "queueMicrotask"]},
		{name: "array.fromasync", installer: "FromAsync", names: ["fromAsync"]},
		{name: "set.methods", installer: "SetMethods", names: ["union", "intersection", "difference", "symmetricDifference", "isSubsetOf",
			"isSupersetOf", "isDisjointFrom"]},
		{name: "uri", installer: "Uri", names: ["encodeURI", "decodeURI", "encodeURIComponent", "decodeURIComponent", "escape", "unescape"]},
		{name: "structuredclone", installer: "StructuredClone", names: ["structuredClone"]},
		{name: "proxy", installer: "Proxy", names: ["Proxy"]},
		{name: "reflect", installer: "Reflect", names: ["Reflect"]},
		{name: "weakrefs", installer: "WeakRefs", names: ["WeakRef", "FinalizationRegistry"]},
		// (the WHATWG URL and URLPattern Standards: URL, URLSearchParams, URLPattern: helder.core.url)
		{name: "url", installer: "WebUrl", names: ["URL", "URLSearchParams", "URLPattern"]},
		{name: "web", installer: "WebGlobals", names: ["TextEncoder", "TextDecoder", "crypto", "performance", "atob", "btoa", "PerformanceEntry",
			"PerformanceMark", "PerformanceMeasure"]},
		// (Web Cryptography API's crypto.subtle, SubtleCrypto and CryptoKey: helder.web.crypto through WebBind)
		{name: "crypto.subtle", installer: "WebCrypto", names: ["subtle", "SubtleCrypto", "CryptoKey"]},
		// (navigator's language and languages: helder.web.Navigator)
		{name: "navigator", installer: "Navigator", names: ["navigator"]},
		// (localStorage, kept between runs, and sessionStorage: helder.web.storage.Storage)
		{name: "storage", installer: "Storage", names: ["localStorage", "sessionStorage", "Storage", "getItem", "setItem", "removeItem"]},
		// (IndexedDB: indexedDB backed by system libsqlite3 with in-memory fallback)
		{name: "idb", installer: "IndexedDb", names: ["indexedDB", "IDBFactory", "IDBDatabase", "IDBTransaction", "IDBObjectStore", "IDBIndex",
			"IDBCursor", "IDBCursorWithValue", "IDBRequest", "IDBOpenDBRequest", "IDBKeyRange", "IDBVersionChangeEvent"]},
		// (the Fetch Standard: fetch, Headers, Request, Response; helder.web.fetch through WebBind)
		{name: "fetch", installer: "Fetch", names: ["fetch", "Headers", "Request", "Response"]},
		// (the XMLHttpRequest Standard: XMLHttpRequest, XMLHttpRequestEventTarget, XMLHttpRequestUpload, ProgressEvent, FormData)
		{name: "xhr", installer: "Xhr", names: ["XMLHttpRequest", "XMLHttpRequestEventTarget", "XMLHttpRequestUpload", "ProgressEvent", "FormData"]},
		// (the WebSockets Standard: RFC 6455's client, helder.web.net)
		{name: "websocket", installer: "WebSocket", names: ["WebSocket", "CloseEvent"]},
		// (server-sent events: HTML 9.2)
		{name: "eventsource", installer: "EventSource", names: ["EventSource"]},
		// (the WHATWG Streams, Compression Streams, and Encoding Streams Standards)
		{name: "streams", installer: "Streams", names: ["ReadableStream", "ReadableStreamDefaultReader", "ReadableStreamBYOBReader",
			"ReadableStreamDefaultController", "ReadableByteStreamController", "ReadableStreamBYOBRequest", "WritableStream",
			"WritableStreamDefaultWriter", "WritableStreamDefaultController", "TransformStream", "TransformStreamDefaultController",
			"ByteLengthQueuingStrategy", "CountQueuingStrategy", "CompressionStream", "DecompressionStream", "TextEncoderStream", "TextDecoderStream"]},
		// (also a TSX handler, onClick: its event a script's Event)
		{name: "dom", installer: "Dom", names: ["document", "window", "self", "EventTarget", "Event", "CustomEvent", "UIEvent", "MouseEvent",
			"PointerEvent", "KeyboardEvent", "FocusEvent", "WheelEvent", "InputEvent", "ErrorEvent", "Node", "Element", "HTMLElement", "Document",
			"DocumentFragment", "Text", "Comment", "DOMException", "DOMParser", "XMLSerializer", "AbortController", "AbortSignal", "NodeList", "HTMLCollection",
			"addEventListener", "removeEventListener", "dispatchEvent", "MutationObserver", "MutationRecord", "NodeFilter", "NodeIterator", "TreeWalker",
			"Range", "StaticRange", "execCommand", "queryCommandSupported", "queryCommandEnabled", "queryCommandState", "queryCommandIndeterm",
			"queryCommandValue", "designMode", "contentEditable", "isContentEditable"]},
		{name: "dom.frames", installer: "DomFrames", names: ["requestAnimationFrame", "cancelAnimationFrame", "matchMedia", "ResizeObserver",
			"IntersectionObserver", "getBoundingClientRect", "getClientRects", "DOMRect", "DOMRectReadOnly", "DOMRectList", "DOMPoint",
			"DOMPointReadOnly", "DOMQuad", "DOMMatrixReadOnly", "WebKitCSSMatrix", "innerWidth", "innerHeight",
			"devicePixelRatio", "MediaQueryList", "getComputedStyle", "innerText", "outerText"]},
		// (a script writing attributes, classes or markup from strings: the open world, the cascade and every tag)
		{name: "dom.open", installer: "DomOpen", names: ["setAttribute", "setAttributeNS", "toggleAttribute", "className", "classList", "innerHTML",
			"outerHTML", "createElement", "createElementNS", "DOMParser", "insertAdjacentHTML", "cssText"]},
		// (an element's inline style, CSSStyleDeclaration's and CSSOM: within the DOM, style and its members' names)
		{name: "dom.style", installer: "DomStyle", names: ["style", "setProperty", "getPropertyValue", "getPropertyPriority",
			"removeProperty", "cssFloat", "CSSStyleDeclaration", "CSS", "CSSStyleSheet", "StyleSheet", "StyleSheetList", "CSSRule", "CSSRuleList",
			"CSSStyleRule", "CSSNestedDeclarations", "CSSGroupingRule", "CSSConditionRule", "CSSMediaRule", "CSSSupportsRule", "CSSImportRule", "CSSNamespaceRule",
			"CSSKeyframesRule", "CSSKeyframeRule", "CSSFontFaceRule", "CSSPageRule", "MediaList", "styleSheets", "sheet", "adoptedStyleSheets",
			"animate", "getAnimations", "Animation", "AnimationEffect", "KeyframeEffect", "AnimationTimeline", "DocumentTimeline",
			"AnimationPlaybackEvent", "CSSAnimation", "CSSTransition", "timeline"]},
		// (form controls' members, a form's and a label's: within the DOM, their names as common as value and type)
		{name: "dom.forms", installer: "DomForms", names: ["HTMLInputElement", "HTMLSelectElement", "HTMLTextAreaElement",
			"HTMLOptionElement", "HTMLButtonElement", "HTMLFormElement", "HTMLLabelElement", "HTMLOptionsCollection", "HTMLFormControlsCollection", "Option",
			"value", "defaultValue", "checked", "defaultChecked", "indeterminate", "selectedIndex", "options", "selectedOptions", "selected",
			"defaultSelected", "selectionStart", "selectionEnd", "selectionDirection", "setSelectionRange", "setRangeText", "select", "form", "elements",
			"submit", "requestSubmit", "reset", "labels", "htmlFor", "control", "disabled", "readOnly", "required", "placeholder", "multiple", "type",
			"name", "textLength", "valueAsNumber"]},
		// (the window's Location: its document's URL, a navigation through what shows it)
		{name: "dom.location", installer: "DomLocation", names: ["location", "Location", "baseURI"]},
		// (iframes' windows and documents, a window's parent, top and frames; within the DOM)
		{name: "dom.iframe", installer: "DomIframe", names: ["contentWindow", "contentDocument", "frameElement"]},
		// (custom elements: customElements, the registry)
		{name: "dom.custom", installer: "DomCustom", names: ["customElements", "CustomElementRegistry"]},
		// (XPath 1.0: document.evaluate, XPathEvaluator, within the DOM)
		{name: "dom.xpath", installer: "DomXPath", names: ["evaluate", "XPathEvaluator", "XPathResult", "XPathExpression", "createExpression",
			"createNSResolver"]},
		// (shadow trees: attachShadow, ShadowRoot, slots, declarative shadow roots; within the DOM)
		{name: "dom.shadow", installer: "DomShadow", names: ["attachShadow", "shadowRoot", "ShadowRoot", "HTMLSlotElement", "assignedSlot",
			"assignedNodes", "assignedElements", "getHTML", "setHTMLUnsafe", "parseHTMLUnsafe", "shadowRootMode", "shadowRootDelegatesFocus",
			"shadowRootClonable", "shadowRootSerializable"]},
		// (an element's dataset: its data-* attributes, DOMStringMap's (a Proxy's))
		{name: "dom.dataset", installer: "DomDataset", names: ["dataset", "DOMStringMap"]},
		// (document.cookie: a jar of each document's own)
		{name: "dom.cookie", installer: "DomCookie", names: ["cookie"]},
		// (the document's selection: within the DOM)
		{name: "dom.selection", installer: "DomSelection", names: ["getSelection", "Selection", "anchorNode", "anchorOffset",
			"focusNode", "focusOffset", "rangeCount", "getRangeAt", "addRange", "removeRange", "removeAllRanges", "extend", "collapseToStart",
			"collapseToEnd", "setBaseAndExtent", "selectAllChildren", "containsNode", "deleteFromDocument"]},
		{name: "clipboard", installer: "DomClipboard", names: ["clipboard", "ClipboardItem", "ClipboardEvent", "DataTransfer", "writeText", "readText",
			"clipboardData"]},
		// (MessageChannel's ports: a task posted, after the microtasks)
		{name: "messaging", installer: "DomMessaging", names: ["MessageChannel", "MessagePort", "MessageEvent"]},
		// (Web Workers: dedicated worker script execution over Messages and isolated realms; Seed.libInstallDomWorker where helder.worker is defined)
		{name: "worker", installer: "DomWorker", names: ["Worker", "WorkerGlobalScope", "DedicatedWorkerGlobalScope"]},
		// (Service Workers & Cache API: caches, CacheStorage, Cache, navigator.serviceWorker, FetchEvent, ExtendableEvent)
		{name: "serviceworker", installer: "ServiceWorker", names: ["caches", "CacheStorage", "Cache", "serviceWorker", "ServiceWorker",
			"ServiceWorkerRegistration", "ServiceWorkerContainer", "FetchEvent", "ExtendableEvent"]},
		// (Canvas 2D & WebGPU: a <canvas>'s context and what it draws with, helder.engine.dom.canvas's & helder.gfx's)
		{name: "canvas", installer: "DomCanvas", names: ["getContext", "toDataURL", "CanvasRenderingContext2D", "Path2D", "ImageData", "DOMMatrix",
			"CanvasGradient", "CanvasPattern", "TextMetrics", "gpu", "GPUBufferUsage", "GPUTextureUsage", "GPUShaderStage", "GPUMapMode", "GPUColorWrite"]},
		// (W3C File API: Blob, File, FileReader, URL.createObjectURL / revokeObjectURL)
		{name: "file", installer: "File", names: ["Blob", "File", "FileReader", "createObjectURL", "revokeObjectURL"]},
		// (WebAssembly: decoder, validator, flat-slot interpreter, ARM64/x86_64 Baseline JIT, and WebAssembly JS API)
		{name: "wasm", installer: "WebAssembly", names: ["WebAssembly"]},
		// (eval, Function of source: the interpreter, with every group; Features finds them, Seed.libInstallEval where helder.eval is defined)
		{name: "eval", installer: "Eval", names: []},
		// (every group, for a program the names do not describe: globalThis, a method called by a computed name)
		{name: "all", installer: "All", names: ["globalThis"]}
	];

	// (the groups within another: installed by their names only where that one is)
	public static final within:Map<String, String> = ["dom.style" => "dom", "dom.forms" => "dom", "dom.cookie" => "dom", "dom.selection" => "dom",
		"dom.dataset" => "dom", "dom.xpath" => "dom", "dom.shadow" => "dom",
		"dom.iframe" => "dom"];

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
