package helder.js.eval;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.Node;
import helder.js.Values;

// A page's scripts run as a browser runs them, through the same bindings
// compiled TypeScript sees the DOM by (helder.js.dom): its classic scripts
// (inline and src) in document order, its deferred ones and module scripts
// after, then DOMContentLoaded and load; its on* attributes its elements'
// event handlers, compiled when the page loads. Scripts run after the whole
// document is parsed, not as the parser reaches them (no document.write).
class Scripts {
	// the document parsed from `html` at `url`, its scripts run; `fetch` gives a
	// script's or module's source by its URL. The event loop is the caller's.
	public static function load(html:String, url:String, fetch:String->Null<String>):Document {
		Seed.libInit();
		// (a page's names come as it runs: every group)
		Groups.installEvery();
		Eval.install();
		Modules.install();
		Modules.fetch = fetch;
		var doc = helder.engine.dom.Dom.parse(html);
		doc.url = url;
		helder.js.dom.Dom.adopt(doc);
		var elements = [];
		walk(doc, elements);
		for (el in elements) handlers(doc, el);
		var deferred = [], modules = [];
		for (el in elements) {
			if (el.localName != "script" || el.namespaceURI != helder.engine.dom.Namespaces.HTML) continue;
			var type = StringTools.trim((el.getAttribute("type") ?? "").toLowerCase());
			var src = el.getAttribute("src");
			if (type == "importmap") guard(() -> Modules.importMap(el.textContent ?? "", url));
			else if (type == "module") modules.push(el);
			else if (!classic(type) || el.hasAttribute("nomodule")) continue;
			else if (src != null && (el.hasAttribute("defer") || el.hasAttribute("async"))) deferred.push(el);
			else run(el, url, fetch);
		}
		for (el in deferred) run(el, url, fetch);
		var n = 0;
		for (el in modules) guard(() -> {
			var src = el.getAttribute("src");
			var m = src != null ? Modules.load(resolve(src, url)) : Modules.compile(url + "#module" + n++, el.textContent ?? "");
			Modules.link(m);
			var p = Modules.evaluate(m);
			if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
				helder.js.dom.Dom.report(Lib.arg(a, 0));
				return Lib.undef();
			})]);
		});
		doc.dispatchEvent(new Event("DOMContentLoaded", {bubbles: true}));
		helder.js.dom.Dom.window.dispatchEvent(new Event("load"));
		return doc;
	}

	static final CLASSIC = ["", "text/javascript", "application/javascript", "text/ecmascript", "application/ecmascript", "text/jscript", "text/livescript"];

	// (a src attribute is a URL: a bare name is relative to the page, unlike a module specifier)
	static function resolve(src:String, base:String):String
		return Modules.resolve(src.indexOf("://") > 0 || StringTools.startsWith(src, "/") || StringTools.startsWith(src, "./")
			|| StringTools.startsWith(src, "../") ? src : "./" + src, base);

	static function classic(type:String):Bool return CLASSIC.indexOf(type) >= 0;

	static function walk(n:Node, out:Array<Element>) {
		var c = n.firstChild;
		while (c != null) {
			if (Std.isOfType(c, Element)) out.push(cast c);
			walk(c, out);
			c = c.nextSibling;
		}
	}

	// (an error a script throws: the window's error event, as a browser reports it)
	static function guard(f:() -> Void) try f() catch (e:Dynamic) helder.js.dom.Dom.report(e);

	static function run(el:Element, url:String, fetch:String->Null<String>) {
		var src = el.getAttribute("src");
		var code = src == null ? el.textContent ?? "" : fetch(resolve(src, url));
		if (code == null) {
			el.dispatchEvent(new Event("error"));
			return;
		}
		// (document.currentScript: this one while it runs; a module's null)
		var was = helder.js.dom.Dom.currentScript;
		helder.js.dom.Dom.currentScript = el;
		guard(() -> Eval.script(code, src == null ? url : resolve(src, url)));
		helder.js.dom.Dom.currentScript = was;
		if (src != null) el.dispatchEvent(new Event("load"));
	}

	// on* content attributes: functions of `event` whose scope has the element,
	// its form and the document before the global one (the HTML standard's
	// event handler scope, as with statements)
	static function handlers(doc:Document, el:Element) {
		for (name in el.getAttributeNames()) {
			if (!StringTools.startsWith(name, "on") || name.length < 3) continue;
			var body = el.getAttribute(name);
			guard(() -> {
				var maker = Eval.run("(function (document, form, element) { with (document) with (form) with (element) return function " + name
					+ "(event) {\n" + body + "\n} })");
				var w = helder.js.dom.Bind.wrap;
				var form:Node = el.parentNode;
				while (form != null && !(Std.isOfType(form, Element) && (cast form : Element).localName == "form")) form = form.parentNode;
				var o = w(el);
				var fn = Lib.call(maker, Lib.undef(), [w(doc), form == null ? new JsObject(null) : w(form), o]);
				// (the element's IDL handler attribute where its interface has one, else a listener of its own)
				if (Lib.has(Lib.prototypeOf(o), name)) Lib.put(o, name, fn);
				else Lib.callNamed(o, "addEventListener", [name.substr(2), fn]);
			});
		}
	}
}
