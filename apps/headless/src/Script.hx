import helder.core.async.Loop;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.js.Builtins;
import helder.js.Inspect;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.dom.CustomElements;
import helder.js.dom.Dom;
import helder.js.dom.Frames;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Run;
import helder.js.eval.Scripts;

using StringTools;

private typedef Property = {name:String, value:Dynamic, attr:Int};
private typedef Saved = {object:JsObject, properties:Array<Property>, names:Map<String, Bool>};

// The scripts' side of a page: the engine booted once, at the first page
// that runs any, its built-ins put back as they were before each document.
@:access(helder.js.Promises)
@:access(helder.js.dom.Dom)
@:access(helder.js.dom.Frames)
@:access(helder.js.dom.CustomElements)
@:access(helder.js.eval.Scripts)
@:access(helder.js.eval.Modules)
class Script {
	static inline var MODULES = 200;

	static var booted = false;
	static final saved:Array<Saved> = [];
	// exceptions nothing caught, the current document's
	public static var errors = 0;
	// performance.now's time in seconds (null: the system's)
	public static var clock:Null<Void->Float> = null;

	static function boot() {
		if (booted) return;
		booted = true;
		Builtins.freezeBuiltins = false;
		Seed.libInit();
		Builtins.unfreeze();
		helder.js.Interop.hostLoop();
		helder.js.Groups.installEvery();
		Eval.install();
		Modules.install();
		Modules.defaultReferrer = () -> Dom.document?.url;
		@:privateAccess Document.pending = null;
		time();
		var told = Inspect.thrown;
		Inspect.thrown = (e, promise) -> {
			errors++;
			if (told != null) told(e, promise);
		};
		save();
	}

	static function time() {
		var performance:JsObject = Builtins.globals.get("performance"), system = performance.getOwn("now");
		performance.setOwn("now", Builtins.nativeFunction("now", 0, (t, _, _) -> {
			var c = clock;
			return c == null ? Lib.call(system, t, []) : (c() * 1000 : Float);
		}), performance.attr("now"));
	}

	// (the global object, what it names and their prototypes)
	static function save() {
		var seen = new haxe.ds.ObjectMap<JsObject, Bool>();
		function keep(v:Dynamic, depth:Int) {
			if (!Std.isOfType(v, JsObject)) return;
			var o:JsObject = v;
			if (o.locked || seen.exists(o) || o == Dom.document?.script) return;
			seen.set(o, true);
			var properties = [], names = new Map();
			for (k in o.ownNames() ?? []) {
				properties.push({name: k, value: o.getOwn(k), attr: o.attr(k)});
				names.set(k, true);
			}
			saved.push({object: o, properties: properties, names: names});
			if (depth > 0) for (p in properties) if (p.name != "document") keep(p.value, p.name == "prototype" ? 0 : depth - 1);
		}
		keep(Dom.global, 2);
	}

	static function restore() {
		for (s in saved) {
			var o = s.object;
			for (k in (o.ownNames() ?? []).copy()) if (!s.names.exists(k)) o.removeOwn(k);
			for (p in s.properties) if (!o.hasOwn(p.name) || o.getOwn(p.name) != p.value || o.attr(p.name) != p.attr) o.setOwn(p.name, p.value, p.attr);
		}
	}

	// what the last document left let go: its timers, frames, observers, modules and globals
	public static function reset() {
		errors = 0;
		if (!booted) return;
		for (cancel in [for (c in Promises.hostTimers) c]) cancel();
		Promises.hostTimers.clear();
		Promises.clearQueues();
		Frames.callbacks = [];
		Frames.scheduled = false;
		Frames.watchers.resize(0);
		Frames.lists.resize(0);
		Frames.smoothAnims.resize(0);
		Frames.pendingScrollEnds.resize(0);
		Frames.docScroll.clear();
		Frames.elScroll.clear();
		Frames.docWinPos.clear();
		Frames.activeDocAnim.clear();
		Frames.activeElAnim.clear();
		Run.resetLexicals();
		Modules.reset();
		Dom.globalHandlers.clear();
		var custom = CustomElements.globalRegistry;
		if (custom != null) {
			custom.byName.clear();
			custom.byCtor.clear();
			custom.waiting.clear();
		}
		restore();
	}

	// doc the window's, before its scripts
	public static function adopt(doc:Document, net:Net) {
		boot();
		Modules.fetch = url -> Tab.allowed(url, doc.url) ? net.text(url, "Script") : null;
		Dom.adopt(doc);
	}

	// its scripts in their order, then DOMContentLoaded and load; live: whether doc is still the page's
	public static function run(doc:Document, base:String, net:Net, live:Void->Bool, parsed:Void->Void) {
		var elements:Array<Element> = [], deferred = [], modules = [];
		Scripts.walk(doc, elements);
		for (el in elements) Scripts.handlers(doc, el);
		function fetch(url:String):Null<String>
			return Tab.allowed(url, doc.url) ? net.text(url, "Script") : null;
		for (el in elements) {
			if (!live()) return;
			if (el.localName != "script" || el.namespaceURI != helder.engine.dom.Namespaces.HTML) continue;
			var type = (el.getAttribute("type") ?? "").toLowerCase().trim(), src = el.getAttribute("src");
			if (type == "importmap") Scripts.guard(() -> Modules.importMap(el.textContent ?? "", base));
			else if (type == "module") modules.push(el);
			else if (!Scripts.classic(type) || el.hasAttribute("nomodule")) continue;
			else if (src != null && (el.hasAttribute("defer") || el.hasAttribute("async"))) deferred.push(el);
			else classic(el, base, fetch);
		}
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
		Dom.window.dispatchEvent(new Event("load"));
		turn();
	}

	static function classic(el:Element, base:String, fetch:String->Null<String>) {
		Scripts.run(el, base, fetch);
		turn();
	}

	static function module(el:Element, base:String, index:Int) {
		var src = el.getAttribute("src");
		var m = src != null ? Modules.load(Scripts.resolve(src, base)) : Modules.compile('$base#module$index', el.textContent ?? "");
		Modules.link(m);
		var p = Modules.evaluate(m);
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

	// (the modules' imports fetched a level at a time, not one by one as each is linked)
	static function graph(modules:Array<Element>, base:String, net:Net) {
		var seen = new Map<String, Bool>(), count = 0, wave:Array<String> = [];
		function add(spec:String, from:String) {
			var url = try Modules.resolve(spec, from) catch (_:Dynamic) return;
			if (seen.exists(url) || !Net.remote(url) || !Tab.allowed(url, base) || count++ >= MODULES) return;
			seen.set(url, true);
			wave.push(url);
		}
		function scan(code:String, from:String) {
			var spec = ~/(?:\bfrom|\bimport)\s*["']([^"'\n]+)["']/, pos = 0;
			while (spec.matchSub(code, pos)) {
				add(spec.matched(1), from);
				pos = spec.matchedPos().pos + spec.matchedPos().len;
			}
		}
		for (el in modules) {
			var src = el.getAttribute("src");
			if (src == null) scan(el.textContent ?? "", base) else try add(Scripts.resolve(src, base), base) catch (_:Dynamic) {}
		}
		while (wave.length > 0) {
			var now = wave;
			wave = [];
			net.all(now, "Script");
			for (u in now) {
				var code = net.text(u, "Script");
				if (code != null) scan(code, u);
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
		return booted && (@:privateAccess helder.js.dom.WebSockets.Socket.live.length > 0 || @:privateAccess helder.js.dom.EventSources.Source.live.length > 0);

	// an expression's value as JSON, its promise awaited by wait (false: give up)
	public static function eval(source:String, wait:Void->Bool):String {
		var v:Dynamic = try Eval.run(source) catch (e:Dynamic) throw message(e);
		if (Std.isOfType(v, JsPromise)) {
			var p:JsPromise = v;
			p.handled = true;
			turn();
			while (p.state == 0) if (!wait()) throw "The expression's promise did not settle";
			if (p.state == 2) throw message(p.value);
			v = p.value;
		}
		var json = try Lib.callNamed(Builtins.globals.get("JSON"), "stringify", [v]) catch (e:Dynamic) throw message(e);
		return Std.isOfType(json, String) ? json : "null";
	}

	public static function message(e:Dynamic):String {
		if (Std.isOfType(e, haxe.Exception)) {
			var x:haxe.Exception = e;
			var inner = Std.downcast(x, haxe.ValueException)?.value;
			return inner == null ? x.message : message(inner);
		}
		return try Seed.text(e) catch (_:Dynamic) Std.string(e);
	}
}
