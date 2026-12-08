import helder.core.async.Loop;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.js.Builtins;
import helder.js.Inspect;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Values;
import helder.js.dom.Dom;
import helder.js.dom.Frames;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Scripts;
import helder.web.host.ModuleGraph;
import helder.web.host.Realm;

using StringTools;

// A page's scripts run one after the other, its built-ins put back as they
// were before each document
@:access(helder.js.Promises)
@:access(helder.js.dom.Dom)
@:access(helder.js.dom.Frames)
@:access(helder.js.eval.Scripts)
class Script {
	// exceptions nothing caught, the current document's
	public static var errors = 0;
	// performance.now's time in seconds (null: the system's)
	public static var clock:Null<Void->Float> = null;

	static function boot()
		Realm.boot(2, () -> {
			time();
			var told = Inspect.thrown;
			Inspect.thrown = (e, promise) -> {
				errors++;
				if (told != null) told(e, promise);
			};
		});

	static function time() {
		var performance:JsObject = Builtins.globals.get("performance"), system = performance.getOwn("now");
		performance.setOwn("now", Builtins.nativeFunction("now", 0, (t, _, _) -> {
			var c = clock;
			return c == null ? Lib.call(system, t, []) : (c() * 1000 : Float);
		}), performance.attr("now"));
	}

	// what the last document left let go: its timers, frames, observers, modules and globals
	public static function reset() {
		errors = 0;
		if (!Realm.booted) return;
		Promises.clearQueues();
		Frames.callbacks = [];
		Frames.scheduled = false;
		Frames.lists.resize(0);
		Frames.smoothAnims.resize(0);
		Frames.pendingScrollEnds.resize(0);
		Frames.docScroll.clear();
		Frames.elScroll.clear();
		Frames.docWinPos.clear();
		Frames.activeDocAnim.clear();
		Frames.activeElAnim.clear();
		if (Frames.onReset != null) Frames.onReset();
		// (a live page's document stays, its listeners don't)
		helder.js.dom.Watchers.reset();
		Dom.globalHandlers.clear();
		Realm.reset(true);
	}

	// doc the window's, before its scripts
	public static function adopt(doc:Document, net:Net) {
		boot();
		Modules.fetch = url -> Tab.allowed(url, doc.url) ? net.text(url, "Script") : null;
		Scripts.linked = (el, url, kind) ->
			Promises.enqueue(() -> el.dispatchEvent(new Event(url.startsWith("data:") || Tab.allowed(url, doc.url) && net.text(url, kind) != null ? "load" : "error")));
		Dom.adopt(doc);
	}

	// its scripts in their order, then DOMContentLoaded and load; live: whether doc is still the page's
	public static function run(doc:Document, base:String, net:Net, live:Void->Bool, parsed:Void->Void) {
		var elements = Realm.elements(doc), deferred = [], modules = [];
		function fetch(url:String):Null<String>
			return Tab.allowed(url, doc.url) ? net.text(url, "Script") : null;
		doc.ready("loading");
		for (el in elements) {
			if (!live()) return;
			if (el.localName != "script" || el.namespaceURI != helder.engine.dom.Namespaces.HTML) continue;
			switch Realm.kind(el) {
				case null:
				case ImportMap: Scripts.guard(() -> Modules.importMap(el.textContent ?? "", base));
				case Module: modules.push(el);
				case Deferred: deferred.push(el);
				case Classic: classic(el, base, fetch);
			}
		}
		Realm.links(elements);
		doc.ready("interactive");
		for (el in deferred) {
			if (!live()) return;
			classic(el, base, fetch);
		}
		graph(modules, base, net);
		for (i => el in modules) {
			if (!live()) return;
			Scripts.guard(() -> module(el, base, i));
			turn();
		}
		if (!live()) return;
		doc.dispatchEvent(new Event("DOMContentLoaded", {bubbles: true}));
		turn();
		parsed();
		for (el in elements) if (el.localName == "img") image(el, base, net);
		if (!live()) return;
		doc.ready("complete");
		Dom.window.dispatchEvent(new Event("load"));
		turn();
	}

	static function classic(el:Element, base:String, fetch:String->Null<String>) {
		Scripts.run(el, base, fetch);
		turn();
	}

	static function module(el:Element, base:String, index:Int) {
		var p = Realm.module(el, Realm.moduleUrl(el, base, index));
		if (p != null) Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
			Dom.report(Lib.arg(a, 0));
			return Lib.undef();
		})]);
	}

	static function image(el:Element, base:String, net:Net) {
		var src = el.getAttribute("src");
		if (src == null || src == "") return;
		var url = helder.engine.css.CssUrl.resolve(base, src);
		el.dispatchEvent(new Event(url.startsWith("data:") || net.peek(url) != null ? "load" : "error"));
	}

	static function graph(modules:Array<Element>, base:String, net:Net) {
		var graph = new ModuleGraph(url -> Tab.allowed(url, base));
		graph.scripts(modules, base);
		var wave;
		while ((wave = graph.next()).length > 0) {
			net.all(wave, "Script");
			for (u in wave) {
				var code = net.text(u, "Script");
				if (code != null) graph.scan(code, u);
			}
		}
	}

	// what is ready on the loop: microtasks, replies
	public static function turn()
		try {
			Promises.drain();
			Loop.current().turn(0);
		} catch (e:Dynamic) Dom.report(e);

	// connections that never end: no reply to wait for
	public static function streaming():Bool
		return Realm.booted && (@:privateAccess helder.js.dom.WebSockets.Socket.live.length > 0 || @:privateAccess helder.js.dom.EventSources.Source.live.length > 0);

	// an expression's value as JSON, its promise awaited by wait (false: give up)
	public static function eval(source:String, wait:Void->Bool):String {
		var v:Dynamic = try Eval.run(source) catch (e:Dynamic) throw Realm.message(e);
		if (Std.isOfType(v, JsPromise)) {
			var p:JsPromise = v;
			p.handled = true;
			turn();
			while (p.state == 0) if (!wait()) throw "The expression's promise did not settle";
			if (p.state == 2) throw Realm.message(p.value);
			v = p.value;
		}
		var json = try Lib.callNamed(Builtins.globals.get("JSON"), "stringify", [v]) catch (e:Dynamic) throw Realm.message(e);
		return Std.isOfType(json, String) ? json : "null";
	}
}
