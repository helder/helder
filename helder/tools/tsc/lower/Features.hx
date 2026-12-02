package helder.tools.tsc.lower;

import helder.tools.tsc.check.Ast;
import helder.tools.tsc.check.Kind;
import helder.tools.tsc.check.Project;

// Which of the runtime's optional built-ins a program installs
// (helder.js.Builtins.install*): those whose global it names,
// whose methods it may call (by name: any receiver), whose syntax it has.
// What it does not install, nothing reaches, and hxmc leaves the code out.
// A program the names do not describe (globalThis, a method called by a
// computed name) installs them all; so does one that names eval or calls
// Function with source (helder.js.eval: what the source names is known only
// when it runs).
class Features {
	// the installers' names (Seed.libInstall<name>), by what makes a program need them
	static final byName:Map<String, Array<String>> = {
		var m = new Map<String, Array<String>>();
		function add(group:String, names:Array<String>) for (n in names) m.set(n, (m.get(n) ?? []).concat([group]));
		add("RegExp", ["RegExp", "match", "matchAll", "search"]);
		add("Normalize", ["normalize"]);
		add("Date", ["Date"]);
		add("Buffers", ["ArrayBuffer", "DataView", "SharedArrayBuffer"]);
		add("TypedArrays", ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "Float16Array", "Float32Array", "Float64Array"]);
		add("Json", ["JSON", "rawJSON", "isRawJSON"]);
		add("IteratorHelpers", ["Iterator", "take", "drop", "toArray", "flatMap", "map", "filter", "reduce", "forEach", "some", "every", "find"]);
		add("Promise", ["Promise", "then", "setTimeout", "setInterval", "setImmediate", "clearTimeout", "clearInterval", "clearImmediate", "queueMicrotask"]);
		add("FromAsync", ["fromAsync"]);
		add("SetMethods", ["union", "intersection", "difference", "symmetricDifference", "isSubsetOf", "isSupersetOf", "isDisjointFrom"]);
		add("Uri", ["encodeURI", "decodeURI", "encodeURIComponent", "decodeURIComponent"]);
		add("StructuredClone", ["structuredClone"]);
		add("Proxy", ["Proxy"]);
		add("Reflect", ["Reflect"]);
		add("WebGlobals", ["TextEncoder", "TextDecoder", "crypto", "performance", "atob", "btoa"]);
		add("Dom", ["document", "window", "self", "EventTarget", "Event", "CustomEvent", "UIEvent", "MouseEvent", "PointerEvent", "KeyboardEvent",
			"FocusEvent", "WheelEvent", "InputEvent", "ErrorEvent", "Node", "Element", "HTMLElement", "Document", "DocumentFragment", "Text", "Comment",
			"DOMException", "DOMParser", "AbortController", "AbortSignal", "NodeList", "HTMLCollection", "addEventListener", "removeEventListener",
			"dispatchEvent", "MutationObserver", "MutationRecord", "NodeFilter", "NodeIterator", "TreeWalker", "Range", "StaticRange"]);
		add("DomFrames", ["requestAnimationFrame", "cancelAnimationFrame", "matchMedia", "ResizeObserver", "IntersectionObserver", "getBoundingClientRect",
			"getClientRects", "DOMRect", "DOMRectReadOnly", "innerWidth", "innerHeight", "devicePixelRatio", "MediaQueryList", "getComputedStyle"]);
		add("DomOpen", ["setAttribute", "setAttributeNS", "toggleAttribute", "className", "classList", "innerHTML", "outerHTML", "createElement",
			"createElementNS", "DOMParser", "insertAdjacentHTML", "cssText"]);
		add("DomClipboard", ["navigator", "ClipboardItem", "ClipboardEvent", "DataTransfer", "writeText", "readText", "clipboardData"]);
		// (Canvas 2D: a <canvas>'s context and what it draws with, helder.engine.dom.canvas's through WebBind)
		add("DomCanvas", ["getContext", "toDataURL", "CanvasRenderingContext2D", "Path2D", "ImageData", "DOMMatrix", "CanvasGradient", "CanvasPattern",
			"TextMetrics"]);
		add("All", ["globalThis"]);
		m;
	};

	// (a property escape, \p{...} or \P{...}: its tables)
	static final properties = ~/\\[pP]\{/;

	// a call or a new of the global Function with source to compile
	static function source(n:Node):Bool {
		var callee = n.expression();
		if (callee == null || callee.kind != KindIdentifier || callee.text != "Function") return false;
		var args = n.arguments() ?? [];
		return !(args.length == 1 && (args[0].kind == KindStringLiteral || args[0].kind == KindNoSubstitutionTemplateLiteral) && StringTools.trim(args[0].text) == "return this");
	}

	public static function of(project:Project):Array<String> {
		var groups = new Map<String, Bool>();
		for (sf in project.files) for (i in 1...sf.count) switch sf.kindAt(i) {
			case KindIdentifier:
				var n = sf.node(i);
				var g = byName.get(n.text);
				if (g != null) for (x in g) groups.set(x, true);
				// (eval the global: not a property named so)
				if (n.text == "eval" && !(n.parent != null && n.parent.kind == KindPropertyAccessExpression && n.parent.name() == n)) groups.set("Eval", true);
			// (Function(...) and new Function(...) of source; Function("return this") alone is how libraries find the global object: Builtins')
			case KindNewExpression if (source(sf.node(i))):
				groups.set("Eval", true);
			case KindRegularExpressionLiteral:
				groups.set("RegExp", true);
				if (properties.match(sf.node(i).text)) groups.set("RegExpProperties", true);
			// (a pattern made from a string: new RegExp("\\p{L}", "u"))
			case KindStringLiteral | KindNoSubstitutionTemplateLiteral | KindTemplateHead | KindTemplateMiddle | KindTemplateTail:
				if (properties.match(sf.node(i).text)) groups.set("RegExpProperties", true);
			// (a TSX handler: its event a script's Event)
			case KindJsxAttribute:
				var name = sf.node(i).name();
				if (name != null && StringTools.startsWith(name.text, "on")) groups.set("Dom", true);
			case KindAwaitExpression | KindAsyncKeyword | KindAwaitKeyword:
				groups.set("Promise", true);
			case KindCallExpression:
				if (source(sf.node(i))) groups.set("Eval", true);
				var callee = sf.node(i).expression();
				if (callee != null && callee.kind == KindElementAccessExpression) {
					var key = callee.argumentExpression();
					if (key != null && key.kind == KindStringLiteral) {
						var g = byName.get(key.text);
						if (g != null) for (x in g) groups.set(x, true);
					} else if (key != null && key.kind != KindNumericLiteral) groups.set("All", true);
				}
			case _:
		}
		// (the DOM only where named: a program of globalThis alone links no document)
		if (groups.exists("Eval")) return ["All", "Eval"].concat([for (g in ["Dom", "DomFrames", "DomOpen", "DomClipboard", "DomCanvas"]) if (groups.exists(g)) g]);
		if (groups.exists("All")) return ["All"].concat([for (g in ["Dom", "DomFrames", "DomOpen", "DomClipboard", "DomCanvas"]) if (groups.exists(g)) g]);
		var out = [for (g in groups.keys()) g];
		out.sort(Reflect.compare);
		return out;
	}
}
