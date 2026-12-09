package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Window;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.JsDom;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Run;
import helder.js.eval.Scripts;

// (a frame document's: its realm, its modules, the elements whose scripts and handlers were made)
private class Scope {
	public final realm:Realm;
	public final modules = new Map<String, Module>();
	public final seen = new ObjectMap<Element, Bool>();

	public function new(global:JsObject)
		realm = new Realm(global);
}

// An iframe's scripts (Iframes), in a realm of the interpreter's: its own
// globals, timers that end with its document, its errors its window's.
// Linked where a program installs every group (Groups.installEvery).
@:access(helder.js.Builtins)
@:access(helder.js.eval.Scripts)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class FrameScripts {
	static var evaluates:Null<JsFunction> = null;

	public static function install() {
		var enter = Dom.enter, base = Globals.realmBaseUrl;
		Dom.enter = (scope, f) -> {
			if (enter != null && !Std.isOfType(scope, Window)) return enter(scope, f);
			Run.withRealm(Std.isOfType(scope, FrameWindow) ? scopeOf(cast scope).realm : null, () -> try f() catch (e:Dynamic) Dom.report(e));
		};
		Dom.defaultTarget ??= () -> {
			var g = Run.currentRealm?.global;
			return Std.isOfType(g, JsDom) ? (cast g : JsDom).target : null;
		};
		Globals.realmBaseUrl = () -> {
			var s = Dom.scope();
			return Std.isOfType(s, FrameWindow) ? (cast s : FrameWindow).document.baseUrl() : base == null ? null : base();
		};
		Iframes.made = timers;
		Iframes.run = run;
		Dom.unloads.push(Shared.end);
		ServiceWorkers.realmHost = {
			createRealm: g -> new Realm(g),
			withRealm: (r, fn) -> Run.withRealm(cast r, fn),
			currentGlobal: () -> Run.currentRealm?.global,
			evalScript: (r, src, url, isModule, fetchSrc) -> {
				var realm:Realm = cast r;
				var out:Null<Dynamic> = null;
				Run.withRealm(realm, () -> {
					if (isModule) {
						var reg = new Map<String, Module>();
						Modules.withRegistry(reg, fetchSrc, () -> {
							var m = Modules.compile(url, src);
							Modules.link(m);
							out = Modules.evaluate(m);
						});
					} else {
						var fn = Eval.compile(src, helder.js.eval.Parser.SCRIPT, url);
						Run.call(fn, fn.code, realm.global, [], undef());
					}
				});
				return out;
			}
		};
	}

	static function scopeOf(w:FrameWindow):Scope {
		if (w.scope == null) {
			evaluate();
			// (a window gone foreign keeps no script: its object is not a realm's)
			w.scope = new Scope(w.script ?? Bind.wrap(w));
		}
		return w.scope;
	}

	// frame.contentWindow.eval(...): the frame's global code, not the caller's
	static function evaluate() {
		var f:JsFunction = Builtins.globals.get("eval");
		if (f == null || f == evaluates) return;
		evaluates = f;
		var native = f.native;
		f.native = (t, a, nt) -> {
			var w = Std.isOfType(t, JsDom) && Std.isOfType((t : JsDom).target, FrameWindow) ? (cast (t : JsDom).target : FrameWindow) : null;
			return w == null ? native(t, a, nt) : Run.withRealm(scopeOf(w).realm, () -> native(undef(), a, nt));
		};
	}

	static function timers(w:FrameWindow, g:JsDom) {
		evaluate();
		for (name in "setTimeout setInterval setImmediate requestAnimationFrame".split(" ")) {
			var host = Builtins.globals.get(name);
			if (host == null) continue;
			var rest = name == "setImmediate" ? 1 : 2, frame = name == "requestAnimationFrame";
			g.setOwn(name, Builtins.native(name, 1, (_, a, _) -> {
				if (w.closed) return 0.0;
				var f = arg(a, 0), args = a.slice(rest), scope = scopeOf(w), id:Dynamic = null;
				if (frame && !isCallable(f)) return error("TypeError", "The callback provided as parameter 1 is not a function.");
				if (!frame && rest == 2 && !isCallable(f) && !Eval.allows(Seed.text(f))) return 0.0;
				return id = call(host, undef(), [Builtins.native("", 0, (_, given, _) -> {
					if (!w.closed && w.scope == scope) Dom.within(w, () -> if (isCallable(f)) call(f, g, frame ? given : args) else Eval.timer(Seed.text(f)));
					else if (name == "setInterval") call(Builtins.globals.get("clearInterval"), undef(), [id]);
					return undef();
				})].concat(rest == 2 && !frame ? [arg(a, 1)] : []));
			}), Attr.HIDDEN);
		}
	}

	// the scripts not run yet, in a browser's order; loaded: the document's and the window's events after
	static function run(w:FrameWindow, loaded:Bool) {
		if (!w.scripted || w.document.getElementsByTagName("script").length == 0) return scripts(w, loaded);
		var scope = scopeOf(w);
		Shared.during(w, scope.realm, () -> scripts(w, loaded), () -> !w.closed && w.scope == scope);
	}

	static function scripts(w:FrameWindow, loaded:Bool) {
		var doc = w.document, elements = [], url = doc.baseUrl();
		Scripts.walk(doc, elements);
		var scope = scopeOf(w);
		// (a script may navigate or remove its own frame: the rest is not run)
		function each(list:Array<Element>, f:Element->Void)
			for (el in list) if (!w.closed && w.document == doc) f(el);
		function fetch(u:String):Null<String>
			return Modules.fetch == null ? null : Modules.fetch(u);
		Dom.within(w, () -> {
			if (w.scripted) {
				var fresh = elements.filter(el -> !scope.seen.exists(el)), deferred = [], modules = [];
				for (el in fresh) scope.seen.set(el, true);
				each(fresh, el -> Scripts.handlers(doc, el));
				each(fresh, el -> {
					if (el.localName != "script" || el.namespaceURI != Namespaces.HTML) return;
					var type = StringTools.trim((el.getAttribute("type") ?? "").toLowerCase());
					if (type == "module") modules.push(el);
					else if (!Scripts.classic(type) || el.hasAttribute("nomodule")) return;
					else if (el.hasAttribute("src") && (el.hasAttribute("defer") || el.hasAttribute("async"))) deferred.push(el);
					else Scripts.run(el, url, fetch);
				});
				each(deferred, el -> Scripts.run(el, url, fetch));
				each(modules, el -> Scripts.guard(() -> Modules.withRegistry(scope.modules, null, () -> {
					var src = el.getAttribute("src");
					var at = src != null ? Scripts.resolve(src, url) : null;
					if (!Scripts.runs(el, at, true)) return;
					var p = Scripts.withOptions(el, true, () -> {
						var m = at != null ? Modules.load(at) : Modules.compile(url + "#module" + elements.indexOf(el), el.textContent ?? "");
						Modules.link(m);
						Modules.evaluate(m);
					});
					if (p != null) callNamed(p, "catch", [Builtins.native("", 1, (_, a, _) -> {
						Dom.within(w, () -> throw arg(a, 0));
						return undef();
					})]);
				})));
			}
			if (!loaded || w.closed || w.document != doc) return;
			fire(doc, new Event("DOMContentLoaded", {bubbles: true}));
			fire(w, new Event("load"));
		});
	}

	static function fire(t:helder.engine.dom.EventTarget, e:Event) {
		e.isTrusted = true;
		t.dispatch(e);
	}
}
