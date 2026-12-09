package helder.js.eval;

import haxe.io.Bytes;
import helder.engine.css.CssCascade;
import helder.engine.css.CssUrl;
import helder.engine.dom.CustomHooks;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.Policies;
import helder.js.Values;
import helder.web.fetch.Integrity;

// A page's scripts run as a browser runs them, through the same bindings
// compiled TypeScript sees the DOM by (helder.js.dom): its classic scripts
// (inline and src) in document order, its deferred ones and module scripts
// after, then DOMContentLoaded and load; its on* attributes its elements'
// event handlers, compiled when the page loads. Scripts run after the whole
// document is parsed, not as the parser reaches them (no document.write).
@:access(helder.engine.dom.Element)
@:access(helder.js.eval.Modules)
class Scripts {
	// Optional async host prefetcher for dynamically inserted <script src> elements (set by Realm.imports)
	public static var prefetch:Null<(url:String, run:Void->Void, fail:Dynamic->Void) -> Bool> = null;
	// What a <link> loads that a script can wait for (a sheet; a script or a sheet preloaded), the host's to
	// load, then to fire load or error at it (null: none are)
	public static var linked:Null<(el:Element, url:String, kind:String) -> Void> = null;
	static var dynamicInstalled = false;
	static var nextDynId = 0;
	// (the list of scripts that will execute in order as soon as possible: those inserted with async
	// false, each run once it and those before it are fetched)
	static var ordered:Array<{go:Null<Void->Void>}> = [];
	static var draining = false;

	public static function installDynamic():Void {
		policies();
		if (dynamicInstalled) return;
		dynamicInstalled = true;
		Element.custom = new ScriptHooks(Element.custom);
		helder.js.dom.Images.install();
	}

	public static function resetDynamic():Void {
		nextDynId = 0;
		ordered = [];
		draining = false;
	}

	// run when fetched (fetch: whether there is a fetch to wait for), or failed: in insertion order where
	// the script is neither async nor force async
	static function whenFetched(el:Element, url:String, fetch:Bool, run:Void->Void, fail:Void->Void):Void {
		var slot = el.hasAttribute("async") || el.forceAsync ? null : {go: null};
		if (slot != null) ordered.push(slot);
		function done(go:Void->Void) {
			if (slot == null) return go();
			slot.go = go;
			// (a script run can wait for its source in a nested event loop (Resources.sync), where the
			// next ones come: they are this loop's to run, after it, not that one's)
			if (draining) return;
			draining = true;
			try {
				while (ordered.length > 0 && ordered[0].go != null) ordered.shift().go();
			} catch (e:Dynamic) {
				draining = false;
				throw e;
			}
			draining = false;
		}
		if (!fetch || prefetch == null || !prefetch(url, () -> done(run), _ -> done(fail))) done(run);
	}

	public static function markStarted(el:Element):Void {
		el.started = true;
	}

	// the document parsed from `html` at `url`, its scripts run; `fetch` gives a
	// script's or module's source by its URL. The event loop is the caller's.
	public static function load(html:String, url:String, fetch:String->Null<String>):Document {
		Seed.libInit();
		// (a page's names come as it runs: every group)
		Groups.installEvery();
		Eval.install();
		Modules.install();
		installDynamic();
		resetDynamic();
		Modules.fetch = fetch;
		var doc = helder.engine.dom.Dom.parse(html);
		doc.url = url;
		Policies.deliver(doc, url, []);
		Policies.parsed(doc);
		helder.js.dom.Dom.adopt(doc);
		var elements = [];
		walk(doc, elements);
		for (el in elements) {
			if (el.localName == "script" && el.namespaceURI == Namespaces.HTML) el.started = true;
			handlers(doc, el);
		}
		var deferred = [], modules = [];
		doc.ready("loading");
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
		doc.ready("interactive");
		for (el in deferred) run(el, url, fetch);
		var n = 0;
		for (el in modules) guard(() -> {
			var src = el.getAttribute("src");
			var index = n++;
			if (!runs(el, src == null ? null : resolve(src, url), true)) return;
			var m = withOptions(el, true, () -> src != null ? Modules.load(resolve(src, url)) : Modules.compile(url + "#module" + index, el.textContent ?? ""));
			Modules.link(m);
			var p = Modules.evaluate(m);
			if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
				helder.js.dom.Dom.report(Lib.arg(a, 0));
				return Lib.undef();
			})]);
		});
		doc.dispatchEvent(new Event("DOMContentLoaded", {bubbles: true}));
		doc.ready("complete");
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
		if (!runs(el, src == null ? null : resolve(src, url), true)) return;
		var code = src == null ? el.textContent ?? "" : fetch(resolve(src, url));
		if (code == null || src != null && !intact(el, code)) {
			el.dispatchEvent(new Event("error"));
			return;
		}
		// (document.currentScript: this one while it runs; a module's null)
		var was = helder.js.dom.Dom.currentScript;
		helder.js.dom.Dom.currentScript = el;
		withOptions(el, true, () -> guard(() -> Eval.script(code, src == null ? url : resolve(src, url))));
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
			if (helder.js.dom.Events.refused(el, name, body)) continue;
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

	// HTML's prepare the script element, its Content Security Policy steps: an inline script's
	// source checked as inline behavior (blocked: it is not run), an external one's request
	// (blocked: its error event); url null for inline. False: it doesn't run.
	public static function runs(el:Element, url:Null<String>, parserInserted:Bool):Bool {
		var doc = el.ownerDocument;
		if (url == null) return !Policies.behavior(el, "script", el.textContent ?? "", parserInserted);
		if (!Policies.request(doc, el, "script", url, el.nonce, el.getAttribute("integrity") ?? "", parserInserted)) return true;
		el.dispatchEvent(new Event("error"));
		return false;
	}

	// (a module's request, the document's policies')
	public static function policies() {
		Modules.blocked = (url, o) -> {
			var doc = helder.js.dom.Dom.here();
			doc != null && Policies.request(doc, null, "script", url, o.nonce, o.integrity ?? "", o.parserInserted);
		};
		Eval.allowed = source -> {
			var doc = helder.js.dom.Dom.here();
			doc == null || !Policies.eval(doc, source);
		};
		helder.js.wasm.WebAssembly.allowed = () -> {
			var doc = helder.js.dom.Dom.here();
			doc == null || !Policies.wasm(doc);
		};
	}

	// (Subresource Integrity: an external script's source against its integrity attribute)
	public static function intact(el:Element, code:String):Bool {
		var integrity = el.getAttribute("integrity");
		return integrity == null || Integrity.matches(Bytes.ofString(code), integrity);
	}

	// (a module script's graph fetched with its element's options: its nonce and parser metadata, Modules.options)
	public static function withOptions<T>(el:Element, parserInserted:Bool, f:() -> T):T
		return Modules.withOptions({nonce: el.nonce, parserInserted: parserInserted, integrity: el.getAttribute("integrity")}, f);

	static function docBase():String {
		var d = helder.js.dom.Dom.document;
		return d != null && d.url != null && d.url != "" ? d.url : "about:blank";
	}

	static function decodeDataScript(src:String):Null<String> {
		var comma = src.indexOf(",");
		if (comma < 0) return null;
		var meta = src.substr(5, comma - 5).toLowerCase();
		var body = src.substr(comma + 1);
		if (meta.indexOf(";base64") >= 0) {
			try return haxe.crypto.Base64.decode(StringTools.urlDecode(body)).toString() catch (_:Dynamic) return null;
		}
		return try StringTools.urlDecode(body) catch (_:Dynamic) body;
	}

	static function evalDynamicClassic(el:Element, url:String, ?inlineCode:String):Void {
		var code = inlineCode != null ? inlineCode : (Modules.fetch != null ? Modules.fetch(url) : null);
		if (code == null || !intact(el, code)) {
			el.dispatchEvent(new Event("error"));
			return;
		}
		var was = helder.js.dom.Dom.currentScript;
		helder.js.dom.Dom.currentScript = el;
		withOptions(el, false, () -> guard(() -> Eval.script(code, url)));
		helder.js.dom.Dom.currentScript = was;
		el.dispatchEvent(new Event("load"));
	}

	static function evalDynamicModule(el:Element, url:String):Void {
		var m:Dynamic = null;
		try {
			m = withOptions(el, false, () -> Modules.load(url));
		} catch (e:Dynamic) {
			helder.js.dom.Dom.report(e);
			el.dispatchEvent(new Event("error"));
			return;
		}
		guard(() -> {
			Modules.link(m);
			var p = Modules.evaluate(m);
			if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
				helder.js.dom.Dom.report(Lib.arg(a, 0));
				return Lib.undef();
			})]);
		});
		el.dispatchEvent(new Event("load"));
	}

	public static function onLink(el:Element):Void {
		if (linked == null || el.namespaceURI != Namespaces.HTML) return;
		var href = el.getAttribute("href");
		if (href == null || href == "") return;
		var rel = (el.getAttribute("rel") ?? "").toLowerCase().split(" ");
		var kind = if (rel.contains("stylesheet")) "Stylesheet" else if (rel.contains("modulepreload")) "Script" else if (rel.contains("preload"))
			switch (el.getAttribute("as") ?? "").toLowerCase() {
				case "style": "Stylesheet";
				case "script": "Script";
				case _: null;
			} else null;
		if (kind != null) linked(el, CssUrl.resolve(CssCascade.baseUrl(el.ownerDocument, docBase()), href), kind);
	}

	public static function onScriptConnected(el:Element):Void {
		if (el.localName != "script" || el.namespaceURI != Namespaces.HTML) return;
		if (helder.js.dom.Nodes.suppressScripts > 0) {
			el.started = true;
			return;
		}
		if (el.ownerDocument != helder.js.dom.Dom.document) return;
		if (el.started) return;
		var type = StringTools.trim((el.getAttribute("type") ?? "").toLowerCase());
		var base = docBase();
		if (type == "importmap") {
			el.started = true;
			guard(() -> Modules.importMap(el.textContent ?? "", base));
			return;
		}
		if (type == "module") {
			if (el.hasAttribute("src")) {
				var src = el.getAttribute("src");
				if (src == null || src == "") return;
				el.started = true;
				var url = try resolve(src, base) catch (_:Dynamic) null;
				if (url == null) {
					el.dispatchEvent(new Event("error"));
					return;
				}
				if (!runs(el, url, false)) return;
				whenFetched(el, url, !Modules.registry.exists(url), () -> evalDynamicModule(el, url), () -> el.dispatchEvent(new Event("error")));
			} else {
				var code = el.textContent ?? "";
				if (code == "") return;
				el.started = true;
				if (!runs(el, null, false)) return;
				var mUrl = base + "#dyn-module" + (nextDynId++);
				guard(() -> {
					var m = withOptions(el, false, () -> Modules.compile(mUrl, code));
					Modules.link(m);
					var p = Modules.evaluate(m);
					if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
						helder.js.dom.Dom.report(Lib.arg(a, 0));
						return Lib.undef();
					})]);
				});
			}
			return;
		}
		if (!classic(type) || el.hasAttribute("nomodule")) return;
		if (el.hasAttribute("src")) {
			var src = el.getAttribute("src");
			if (src == null || src == "") return;
			el.started = true;
			if (StringTools.startsWith(src.toLowerCase(), "data:")) {
				if (!runs(el, src, false)) return;
				var decoded = decodeDataScript(src);
				function fail()
					el.dispatchEvent(new Event("error"));
				whenFetched(el, src, false, decoded == null ? fail : () -> evalDynamicClassic(el, src, decoded), fail);
				return;
			}
			var url = try resolve(src, base) catch (_:Dynamic) null;
			if (url == null) {
				el.dispatchEvent(new Event("error"));
				return;
			}
			if (!runs(el, url, false)) return;
			whenFetched(el, url, true, () -> evalDynamicClassic(el, url), () -> el.dispatchEvent(new Event("error")));
		} else {
			var code = el.textContent ?? "";
			if (code == "") return;
			el.started = true;
			if (!runs(el, null, false)) return;
			var was = helder.js.dom.Dom.currentScript;
			helder.js.dom.Dom.currentScript = el;
			withOptions(el, false, () -> guard(() -> Eval.script(code, base + "#inline")));
			helder.js.dom.Dom.currentScript = was;
		}
	}
}

@:access(helder.engine.dom.Element)
private class ScriptHooks implements CustomHooks {
	public var next:Null<CustomHooks>;

	public function new(next:Null<CustomHooks>)
		this.next = next;

	public function connected(el:Element) {
		if (next != null) next.connected(el);
		if (el.localName == "link") link(el);
		else Scripts.onScriptConnected(el);
	}

	// (a page's own, mounted with their document: Realm.links)
	function link(el:Element)
		if (el.ownerDocument == helder.js.dom.Dom.document && !helder.js.dom.Nodes.mounting) Scripts.onLink(el);

	public function disconnected(el:Element) {
		if (next != null) next.disconnected(el);
	}

	public function adopted(el:Element, old:Document, now:Document)
		if (next != null) next.adopted(el, old, now);

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		if (next != null) next.attributeChanged(el, name, old, value, namespace);
		if (namespace == null && (name == "href" || name == "rel") && old != value && el.localName == "link" && el.isConnected) link(el);
		// (the async attribute added sets force async false)
		if (namespace == null && name == "async" && old == null && value != null && el.localName == "script") el.forceAsync = false;
		if (namespace == null && name == "src" && el.isConnected && el.localName == "script" && el.namespaceURI == Namespaces.HTML)
			Scripts.onScriptConnected(el);
		if (namespace == null && name == "src" && el.localName == "img" && el.namespaceURI == Namespaces.HTML && el.ownerDocument == helder.js.dom.Dom.document && !helder.js.dom.Nodes.mounting)
			helder.js.dom.Images.changed(el);
	}

	public function shadowDisabled(el:Element):Bool
		return next != null && next.shadowDisabled(el);
}
