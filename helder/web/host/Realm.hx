package helder.web.host;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.dom.Bind;
import helder.js.dom.Cookies;
import helder.js.dom.CustomElements;
import helder.js.dom.Dom;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Run;
import helder.js.eval.Scripts;

using StringTools;

@:structInit
private class Property {
	public var name:String;
	public var value:Dynamic;
	public var attr:Int;
}
private typedef Saved = {object:JsObject, properties:Array<Property>, names:Map<String, Bool>};

enum abstract ScriptKind(Int) {
	var ImportMap;
	var Module;
	var Deferred;
	var Classic;
}

// The scripts' side of a program that shows any page: the engine booted
// once, at the first page that runs any, and cleared between documents.
// Linked by what names it alone: it has every built-in and the compiler.
@:access(helder.js.Promises)
@:access(helder.js.dom.Cookies)
@:access(helder.js.eval.Modules)
@:access(helder.js.eval.Scripts)
class Realm {
	public static var booted(default, null) = false;
	static final saved:Array<Saved> = [];

	// depth: how far from the global object properties are kept for reset
	// (0: its own); ready: what the host adds before they are
	public static function boot(depth:Int, ready:Void->Void) {
		if (booted) return;
		booted = true;
		Builtins.freezeBuiltins = false;
		Seed.libInit();
		Builtins.unfreeze();
		helder.js.Interop.hostLoop();
		helder.js.Groups.installEvery();
		Eval.install();
		Modules.install();
		Scripts.installDynamic();
		Modules.defaultReferrer = () -> Dom.document?.url;
		@:privateAccess Document.pending = null;
		ready();
		save(depth);
	}

	// (the global object, what it names and their prototypes)
	static function save(depth:Int) {
		var seen = new haxe.ds.ObjectMap<JsObject, Bool>();
		function keep(v:Dynamic, depth:Int) {
			if (!Std.isOfType(v, JsObject)) return;
			var o:JsObject = v;
			if (o.locked || seen.exists(o) || o == Dom.document?.script) return;
			seen.set(o, true);
			var properties:Array<Property> = [], names = new Map();
			for (k in o.ownNames() ?? []) {
				properties.push({name: k, value: o.getOwn(k), attr: o.attr(k)});
				names.set(k, true);
			}
			saved.push({object: o, properties: properties, names: names});
			if (depth > 0) for (p in properties) if (p.name != "document") keep(p.value, p.name == "prototype" ? 0 : depth - 1);
		}
		keep(Dom.global, depth);
	}

	// what a document's scripts left let go: timers, modules, custom elements
	// and the globals they added; restore: those they changed put back too
	// (not where the document stays shown, its handlers still running)
	public static function reset(restore:Bool) {
		if (!booted) return;
		for (cancel in [for (c in Promises.hostTimers) c]) try cancel() catch (_:Dynamic) {}
		Promises.hostTimers.clear();
		Promises.timers = [];
		Promises.immediates = [];
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && helder.eval)
		helder.js.Bridge.reset();
		#end
		Run.resetLexicals();
		Modules.reset();
		Scripts.resetDynamic();
		CustomElements.reset();
		for (s in saved) {
			var o = s.object;
			for (k in (o.ownNames() ?? []).copy()) if (!s.names.exists(k)) try o.removeOwn(k) catch (_:Dynamic) {}
			if (restore) for (p in s.properties) if (!o.hasOwn(p.name) || o.getOwn(p.name) != p.value || o.attr(p.name) != p.attr) o.setOwn(p.name, p.value, p.attr);
		}
	}

	// ---- a document's scripts

	// its elements in their order, their on* attributes made handlers
	public static function elements(doc:Document):Array<Element> {
		var out = [];
		Scripts.walk(doc, out);
		for (el in out) {
			if (el.localName == "script") Scripts.markStarted(el);
			Scripts.handlers(doc, el);
		}
		return out;
	}

	// the loads of its <link>s told, once its first scripts had the time to listen
	public static function links(elements:Array<Element>)
		for (el in elements) if (el.localName == "link" && el.isConnected) Scripts.onLink(el);

	// when a script element runs (null: it doesn't)
	public static function kind(el:Element):Null<ScriptKind> {
		var type = (el.getAttribute("type") ?? "").toLowerCase().trim();
		if (type == "importmap") return ImportMap;
		if (type == "module") return Module;
		if (!Scripts.classic(type) || el.hasAttribute("nomodule")) return null;
		return el.hasAttribute("src") && (el.hasAttribute("defer") || el.hasAttribute("async")) ? Deferred : Classic;
	}

	// a module script's URL: an inline one's the page's, numbered
	public static function moduleUrl(el:Element, base:String, index:Int):String {
		var src = el.getAttribute("src");
		return src != null ? Scripts.resolve(src, base) : '$base#module$index';
	}

	// a module script run: the promise of its end where it awaits
	public static function module(el:Element, url:String):Dynamic {
		if (!Scripts.runs(el, el.hasAttribute("src") ? url : null, true)) return null;
		return Scripts.withOptions(el, true, () -> {
			var m = el.hasAttribute("src") ? Modules.load(url) : Modules.compile(url, el.textContent ?? "");
			Modules.link(m);
			Modules.evaluate(m);
		});
	}

	// import() not waiting on the network: prefetch brings a module and what
	// it imports, then calls run or fail (or neither, the page gone); false:
	// nothing to wait for
	public static function imports(prefetch:(url:String, run:Void->Void, fail:Dynamic->Void) -> Bool) {
		Scripts.prefetch = prefetch;
		Run.dynamicImport = (spec, referrer) -> {
			var p = new JsPromise(Promises.PromiseProto);
			function fail(e:Dynamic)
				Promises.reject(p, e);
			try {
				var base = referrer != null && referrer != "" && referrer != "<anonymous>" ? referrer : Modules.defaultReferrer();
				var url = Modules.resolve(Seed.text(spec), base);
				function run()
					try settle(p, url) catch (e:Dynamic) fail(e);
				if (Modules.registry.exists(url) || !prefetch(url, run, fail)) run();
			} catch (e:Dynamic) fail(e);
			return p;
		};
	}

	static function settle(p:JsPromise, url:String) {
		var m = Modules.load(url);
		Modules.link(m);
		var end = Modules.evaluate(m), ns = Modules.namespace(m);
		if (end == null) return Promises.resolve(p, ns);
		Lib.callNamed(end, "then", [
			Builtins.nativeFunction("", 1, (_, _, _) -> {
				Promises.resolve(p, ns);
				return Lib.undef();
			}),
			Builtins.nativeFunction("", 1, (_, a, _) -> {
				Promises.reject(p, Lib.arg(a, 0));
				return Lib.undef();
			})
		]);
	}

	// ---- cookies kept elsewhere

	// told of each document.cookie a script sets
	public static function cookies(written:(doc:Document, cookie:String) -> Void)
		Bind.attr(Bind.proto("Document"), "cookie", t -> Cookies.read(Bind.self(t, Document)), (t, v) -> {
			var doc = Bind.self(t, Document), cookie = Bind.str(v);
			Cookies.write(doc, cookie);
			written(doc, cookie);
		});

	// doc's cookies those of a Cookie header
	public static function seedCookies(doc:Document, url:String, header:String) {
		var https = url.toLowerCase().startsWith("https://");
		Cookies.jar(doc).resize(0);
		for (pair in header.split(";")) {
			var p = pair.trim(), low = p.toLowerCase();
			if (p == "") continue;
			var secure = https && (low.startsWith("__host-") || low.startsWith("__secure-"));
			Cookies.write(doc, secure ? p + "; Path=/; Secure" : p);
		}
	}

	// ---- devtools

	#if helder.devtools
	// its DOM and scripts there for DevTools clients (a page a target by helder.app.ui.PageAgent.addPage)
	public static function inspect() {
		helder.js.dom.DomAgent.install();
		helder.js.eval.Inspector.install();
	}
	#end

	// ---- errors

	public static function message(e:Dynamic):String {
		if (Std.isOfType(e, haxe.Exception)) {
			var x:haxe.Exception = e;
			var inner = Std.downcast(x, haxe.ValueException)?.value;
			return inner == null ? x.message : message(inner);
		}
		return try Seed.text(e) catch (_:Dynamic) Std.string(e);
	}

	// with its stack (called where e is caught)
	public static function describe(e:Dynamic):String {
		if (e == null) return "null";
		try {
			if (Lib.isObject(e)) {
				function text(name:String):String {
					var s = try Seed.text(Lib.get(e, name)) catch (_:Dynamic) "";
					return s == "undefined" ? "" : s;
				}
				var name = text("name"), msg = text("message"), stack = text("stack");
				var head = name != "" && msg != "" ? '$name: $msg' : name;
				if (stack != "") return head != "" && !stack.startsWith(head) ? head + "\n" + stack : stack;
				return head != "" ? head : helder.js.Inspect.inspect(e, 2);
			}
		} catch (_:Dynamic) {}
		var stack = haxe.CallStack.toString(haxe.CallStack.exceptionStack());
		return Std.string(e) + (stack != "" ? "\n" + stack : "");
	}
}
