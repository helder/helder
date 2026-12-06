package helder.js.eval;

import haxe.Json;
import helder.core.dev.Agent;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Run.Closure;

// The devtools' Runtime and Debugger domains (CDP's): the program's scripts
// as V8's inspector shows them. Each target's document is one execution
// context (its frame's default, auxData.frameId the target's id), with the
// isolated worlds clients make (Page.createIsolatedWorld,
// addScriptToEvaluateOnNewDocument's worldName): helder has one realm, so a
// world is another context of the same global. console.* (page scripts' and
// compiled TypeScript's) is Runtime.consoleAPICalled, an exception nothing
// caught exceptionThrown (its stack the interpreter's frames, Run.trace),
// both kept for a client that enables Runtime later, as V8 does.
// Runtime.evaluate and callFunctionOn run through the interpreter; objects
// are RemoteObjects by id until released. Debugger: each compiled script
// (Resolve.parsed) with its source; breakpoints and stepping are a later
// slice (the statements' places are in each Code's positions already).
// Installed in programs with devtools (Builtins.init, -D hxmc.dev or
// helder.devtools).
class Inspector {
	static inline var KEEP = 500;

	static var installed = false;
	static final objects = new Map<String, Dynamic>();
	static final groups = new Map<String, Array<String>>();
	static var nextObject = 1;
	static final contexts:Array<Context> = [];
	static var nextContext = 1;
	// (what a new document runs first, and the worlds it makes: Page.addScriptToEvaluateOnNewDocument)
	static final onNew:Array<{id:String, source:String, world:Null<String>}> = [];
	static var nextScript = 1;
	// (the console's calls and the exceptions so far, for a session that enables Runtime later)
	static final kept:Array<{method:String, params:Dynamic}> = [];
	static final sources:Array<Source> = [];
	static final functions = new Map<String, Dynamic>();
	static final bindings = new Map<String, Bool>();
	static var nextException = 1;

	public static function install() {
		if (installed) return;
		installed = true;
		Inspect.console = consoleCalled;
		Inspect.thrown = thrown;
		Resolve.parsed = parsed;
		var known = ["Runtime.runIfWaitingForDebugger", "Runtime.setAsyncCallStackDepth", "Runtime.setCustomObjectFormatterEnabled",
			"Runtime.setMaxCallStackSizeToCapture", "Runtime.discardConsoleEntries", "Debugger.setPauseOnExceptions", "Debugger.setAsyncCallStackDepth",
			"Debugger.setBlackboxPatterns", "Debugger.setBlackboxExecutionContexts", "Debugger.setBreakpointsActive", "Debugger.setSkipAllPauses",
			"Debugger.setInstrumentationBreakpoint", "Debugger.removeBreakpoint", "Debugger.resume", "Console.enable", "Console.disable",
			"Console.clearMessages", "Runtime.releaseObjectGroup",
			// (domains clients enable on every page that helder has none of yet: answered, nothing sent)
			"Audits.enable", "Audits.disable", "Performance.enable", "Performance.disable", "Inspector.enable", "Inspector.disable", "WebMCP.enable",
			"ServiceWorker.enable", "Security.enable", "CSS.enable", "Overlay.enable"];
		for (m in known) Agent.handle(m, (_, _) -> Agent.ok());
		Agent.handle("Runtime.enable", (_, s) -> {
			for (c in contextsOf(s.target)) s.event("Runtime.executionContextCreated", {context: c.description()});
			for (k in kept) s.event(k.method, k.params);
			return {};
		});
		Agent.handle("Runtime.releaseObjectGroup", (p, _) -> {
			for (id in groups.get(p.objectGroup) ?? []) objects.remove(id);
			groups.remove(p.objectGroup);
			return {};
		});
		Agent.handle("Runtime.releaseObject", (p, _) -> {
			objects.remove(p.objectId);
			return {};
		});
		Agent.handle("Runtime.getIsolateId", (_, _) -> {id: "helder"});
		Agent.handle("Runtime.getHeapUsage", (_, _) -> heap());
		Agent.handle("Runtime.globalLexicalScopeNames", (_, _) -> {names: []});
		Agent.handle("Runtime.evaluate", (p, s) -> evaluate(p, s));
		Agent.handle("Runtime.callFunctionOn", (p, s) -> callFunctionOn(p, s));
		Agent.handle("Runtime.getProperties", (p, _) -> properties(p));
		Agent.handle("Runtime.compileScript", (p, _) -> {
			try Eval.compile(p.expression, Parser.SCRIPT, p.sourceURL) catch (e:Dynamic) return ({exceptionDetails: details(e, "Uncaught")} : Dynamic);
			return Agent.ok();
		});
		Agent.handle("Runtime.addBinding", (p, _) -> {
			var name:String = p.name;
			if (bindings.exists(name)) return {};
			bindings.set(name, true);
			global().setOwn(name, Builtins.nativeFunction(name, 1, (_, a, _) -> {
				var payload = Lib.arg(a, 0);
				Agent.event("Runtime.bindingCalled", {name: name, payload: Std.isOfType(payload, String) ? payload : Seed.text(payload), executionContextId: contexts[0]?.id ?? 1});
				return Lib.undef();
			}), Attr.HIDDEN);
			return {};
		});
		Agent.handle("Runtime.removeBinding", (p, _) -> {
			bindings.remove(p.name);
			global().removeOwn(p.name);
			return {};
		});
		Agent.handle("Debugger.enable", (_, s) -> {
			for (x in sources) s.event("Debugger.scriptParsed", scriptParsed(x));
			return {debuggerId: "helder"};
		});
		Agent.handle("Debugger.getScriptSource", (p, _) -> {
			for (x in sources) if (x.id == p.scriptId) return {scriptSource: x.src};
			throw new RpcError(-32000, "No script for id: " + p.scriptId);
		});
		Agent.handle("Page.createIsolatedWorld", (p, s) -> {
			var t = target(p.frameId) ?? s.target;
			return {executionContextId: world(t, p.worldName ?? "", false).id};
		});
		Agent.handle("Page.addScriptToEvaluateOnNewDocument", (p, _) -> {
			var id = Std.string(nextScript++);
			onNew.push({id: id, source: p.source ?? "", world: p.worldName == "" ? null : p.worldName});
			return {identifier: id};
		});
		Agent.handle("Page.removeScriptToEvaluateOnNewDocument", (p, _) -> {
			for (x in onNew.copy()) if (x.id == p.identifier) onNew.remove(x);
			return {};
		});
	}

	static inline function global():JsObject
		return Builtins.globals.get("globalThis");

	// ---- contexts

	// the contexts of a target's document (made at first: its default)
	static function contextsOf(t:Null<Target>):Array<Context> {
		var t = t ?? Agent.list()[0];
		var mine = [for (c in contexts) if (c.target == t) c];
		if (mine.length == 0) mine.push(world(t, "", true));
		return mine;
	}

	static function world(t:Target, name:String, isDefault:Bool):Context {
		for (c in contexts) if (c.target == t && c.name == name && c.isDefault == isDefault) return c;
		var c = new Context(nextContext++, t, name, isDefault);
		contexts.push(c);
		Agent.event("Runtime.executionContextCreated", {context: c.description()}, t);
		return c;
	}

	static function target(frameId:Null<String>):Null<Target>
		return frameId == null ? null : Agent.find(frameId);

	// a document to run scripts in (helder.js.dom.Dom.adopt): its target's
	// contexts made again, what clients asked to run on a new document run
	public static function newDocument(doc:Dynamic) {
		var t = Lambda.find(Agent.list(), x -> x.document == doc) ?? Agent.list()[0];
		var old = [for (c in contexts) if (c.target == t) c];
		for (c in old) {
			contexts.remove(c);
			Agent.event("Runtime.executionContextDestroyed", {executionContextId: c.id, executionContextUniqueId: c.unique}, t);
		}
		if (old.length > 0) {
			// (replacing an existing document on navigation: release previous page's retained sources, remote objects, and console buffer)
			sources.resize(0);
			objects.clear();
			groups.clear();
			kept.resize(0);
			functions.clear();
		}
		world(t, "", true);
		for (x in onNew) {
			if (x.world != null) world(t, x.world, false);
			try Eval.script(x.source, "") catch (_:Dynamic) {};
		}
	}

	// ---- evaluating

	static function ensure() {
		Eval.install();
		Modules.install();
	}

	static function evaluate(p:Dynamic, s:Session):Dynamic {
		ensure();
		var v:Dynamic;
		try v = Eval.run(p.expression) catch (e:Dynamic) return thrownResult(e, p);
		return result(v, p);
	}

	static function callFunctionOn(p:Dynamic, s:Session):Dynamic {
		ensure();
		var decl:String = p.functionDeclaration;
		var self:Dynamic = p.objectId != null ? object(p.objectId) : Lib.undef();
		var args = [for (a in (p.arguments ?? [] : Array<Dynamic>)) argument(a)];
		var v:Dynamic;
		try {
			var fn = functions.get(decl);
			if (fn == null) {
				fn = Eval.run("(" + decl + "\n)");
				if (Lambda.count(functions) > 200) functions.clear();
				functions.set(decl, fn);
			}
			v = Lib.call(fn, self, args);
		} catch (e:Dynamic) return thrownResult(e, p);
		return result(v, p);
	}

	// (a value, its promise's answer when asked to wait for it)
	static function result(v:Dynamic, p:Dynamic):Dynamic {
		if (p.awaitPromise == true && Std.isOfType(v, Promises.JsPromise)) {
			var later = Agent.later();
			Promises.observe(v, x -> later.resolve({result: remote(x, p.objectGroup, p.returnByValue == true, p.generatePreview == true)}),
				e -> later.resolve(thrownResult(e, p)));
			Promises.drain();
			return later;
		}
		Promises.drain();
		return {result: remote(v, p.objectGroup, p.returnByValue == true, p.generatePreview == true)};
	}

	static function thrownResult(e:Dynamic, p:Dynamic):Dynamic {
		var o = remote(e, p.objectGroup, false, p.generatePreview == true);
		return {result: o, exceptionDetails: details(e, "Uncaught")};
	}

	// a CallArgument's value
	static function argument(a:Dynamic):Dynamic {
		if (a.objectId != null) return object(a.objectId);
		if (a.unserializableValue != null) return switch (a.unserializableValue : String) {
			case "NaN": Math.NaN;
			case "Infinity": Math.POSITIVE_INFINITY;
			case "-Infinity": Math.NEGATIVE_INFINITY;
			case "-0": -0.0;
			case u: Eval.run(u);
		}
		if (!Reflect.hasField(a, "value")) return Lib.undef();
		return Interop.toJs(a.value);
	}

	// an object by its id (an error: none)
	public static function object(id:String):Dynamic {
		if (!objects.exists(id)) throw new RpcError(-32000, "Could not find object with given id");
		return objects.get(id);
	}

	// ---- RemoteObjects

	public static function remote(v:Dynamic, ?group:String, byValue = false, preview = false):Dynamic {
		if (Lib.same(v, Lib.undef())) return {type: "undefined"};
		if (v == null) return {type: "object", subtype: "null", value: null};
		if (Std.isOfType(v, Bool)) return {type: "boolean", value: v};
		if (Std.isOfType(v, String)) return {type: "string", value: v};
		if (Std.isOfType(v, Int)) return {type: "number", value: v, description: Std.string(v)};
		if (Std.isOfType(v, Float)) {
			var x:Float = v;
			var u = Math.isNaN(x) ? "NaN" : x == Math.POSITIVE_INFINITY ? "Infinity" : x == Math.NEGATIVE_INFINITY ? "-Infinity" : x == 0 && 1 / x < 0 ? "-0" : null;
			var d = Seed.consoleNumber(x);
			return u != null ? {type: "number", unserializableValue: u, description: u} : {type: "number", value: x, description: d};
		}
		if (Std.isOfType(v, Symbols.JsSymbol)) return {type: "symbol", description: Symbols.text(v), objectId: keep(v, group)};
		if (byValue) {
			var json = try Json.parse(Seed.text(Lib.callNamed(Builtins.globals.get("JSON"), "stringify", [v]))) catch (_:Dynamic) null;
			return {type: Seed.typeOf(v), value: json};
		}
		if (!Std.isOfType(v, JsObject)) return {type: "object", className: "Object", description: Std.string(v), objectId: keep(v, group)};
		var o:JsObject = v, sub = subtype(o);
		var r:Dynamic = {type: Std.isOfType(v, JsFunction) ? "function" : "object", className: className(o), description: describe(o, sub), objectId: keep(v, group)};
		if (sub != null) r.subtype = sub;
		if (preview && !Std.isOfType(v, JsFunction)) r.preview = previewOf(o, sub);
		return r;
	}

	static function keep(v:Dynamic, group:Null<String>):String {
		var id = '{"injectedScriptId":1,"id":${nextObject++}}';
		objects.set(id, v);
		if (group != null) {
			var g = groups.get(group);
			if (g == null) groups.set(group, g = []);
			g.push(id);
		}
		return id;
	}

	// (a DOM node's name as DevTools gives it, null for no node: helder.js.dom's, DomAgent)
	public static var node:Null<JsObject->Null<String>> = null;

	static function subtype(o:JsObject):Null<String> {
		if (node != null && node(o) != null) return "node";
		return switch o.tag() {
			case "Array": "array";
			case "Error": "error";
			case "Promise": "promise";
			case "Map": "map";
			case "Set": "set";
			case "RegExp": "regexp";
			case "Date": "date";
			case "ArrayBuffer": "arraybuffer";
			case "DataView": "dataview";
			case "Generator" | "AsyncGenerator": "generator";
			case t if (StringTools.endsWith(t, "Array")): "typedarray";
			case _: o.bits & JsObject.PROXY != 0 ? "proxy" : null;
		}
	}

	// (the constructor's name, read without running anything: a data property on the prototype chain)
	static function className(o:JsObject):String {
		var p = o.bits & JsObject.PROXY != 0 ? null : o.proto, n = 0;
		while (p != null && n++ < 50) {
			if (p.hasOwn("constructor")) {
				var c:Dynamic = p.getOwn("constructor");
				if (Std.isOfType(c, JsFunction)) {
					var f:JsFunction = c;
					var name:Dynamic = f.hasOwn("name") ? f.getOwn("name") : f.name;
					if (Std.isOfType(name, String) && name != "") return name;
				}
				break;
			}
			p = p.proto;
		}
		return Std.isOfType(o, JsFunction) ? "Function" : "Object";
	}

	static function describe(o:JsObject, sub:Null<String>):String {
		return try switch sub {
			case "node": node(o);
			case "array": className(o) + "(" + Seed.text(Lib.get(o, "length")) + ")";
			case "error":
				var s = Lib.get(o, "stack");
				Std.isOfType(s, String) ? s : Builtins.errorText(o);
			case "map" | "set": className(o) + "(" + Lib.get(o, "size") + ")";
			case "regexp" | "date": Inspect.inspect(o, 0);
			case "promise": "Promise";
			case _ if (Std.isOfType(o, JsFunction)):
				var c:Dynamic = (cast o : JsFunction).code;
				var src = c != null ? (c : Closure).code.sourceText() : null;
				src != null ? src : "function " + (cast o : JsFunction).name + "() { [native code] }";
			case _: className(o);
		} catch (_:Dynamic) className(o);
	}

	static function previewOf(o:JsObject, sub:Null<String>):Dynamic {
		var props:Array<Dynamic> = [], overflow = false;
		var keys = try Objects.ownPropertyKeys(o) catch (_:Dynamic) [];
		for (k in keys) {
			if (Symbols.isSymbolKey(k) || sub == "array" && k == "length") continue;
			if (props.length >= 5) {
				overflow = true;
				break;
			}
			var d:Dynamic = try Objects.descriptor(o, k) catch (_:Dynamic) null;
			if (d == null || !Lib.isObject(d)) continue;
			var acc = (d : JsObject).hasOwn("get");
			var v:Dynamic = acc ? null : (d : JsObject).getOwn("value");
			var t = acc ? "accessor" : Seed.typeOf(v);
			var p:Dynamic = {name: k, type: t};
			if (!acc) p.value = Std.isOfType(v, JsObject) ? (Std.isOfType(v, JsFunction) ? "" : className(v)) : Std.isOfType(v, String) ? v : Seed.consoleText(v);
			var s = Std.isOfType(v, JsObject) ? subtype(v) : v == null && !acc ? "null" : null;
			if (s != null) p.subtype = s;
			props.push(p);
		}
		var r:Dynamic = {type: "object", description: describe(o, sub), overflow: overflow, properties: props};
		if (sub != null) r.subtype = sub;
		return r;
	}

	static function properties(p:Dynamic):Dynamic {
		var v = object(p.objectId);
		if (!Std.isOfType(v, JsObject)) return {result: []};
		var o:JsObject = v, out:Array<Dynamic> = [], preview = p.generatePreview == true;
		var group:Null<String> = null;
		for (id => x in objects) if (x == v) for (g => ids in groups) if (ids.contains(id)) group = g;
		var own = p.ownProperties != false, seen = new Map<String, Bool>(), at = o, depth = 0;
		while (at != null && depth++ < 20) {
			var keys = try Objects.ownPropertyKeys(at) catch (_:Dynamic) [];
			for (k in keys) {
				if (seen.exists(k)) continue;
				var d:Dynamic = try Objects.descriptor(at, k) catch (_:Dynamic) null;
				if (d == null || !Lib.isObject(d)) continue;
				var dj:JsObject = d, acc = dj.hasOwn("get");
				// (inherited: only accessors, as V8 lists them)
				if (at != o && !acc) continue;
				if (p.accessorPropertiesOnly == true && !acc) continue;
				seen.set(k, true);
				var r:Dynamic = {name: Symbols.isSymbolKey(k) ? Symbols.functionName(k) : k, configurable: dj.getOwn("configurable") == true,
					enumerable: dj.getOwn("enumerable") == true, isOwn: at == o};
				if (acc) {
					var g = dj.getOwn("get"), st = dj.getOwn("set");
					if (!Lib.same(g, Lib.undef())) r.get = remote(g, group);
					if (!Lib.same(st, Lib.undef())) r.set = remote(st, group);
				} else {
					r.value = remote(dj.getOwn("value"), group, false, preview);
					r.writable = dj.getOwn("writable") == true;
				}
				out.push(r);
			}
			if (own) break;
			at = o.bits & JsObject.PROXY != 0 ? null : at.proto;
		}
		var internal:Array<Dynamic> = [];
		var proto = o.bits & JsObject.PROXY != 0 ? null : o.proto;
		if (proto != null) internal.push({name: "[[Prototype]]", value: remote(proto, group)});
		if (Std.isOfType(o, Promises.JsPromise)) {
			var pr:Promises.JsPromise = cast o;
			internal.push({name: "[[PromiseState]]", value: {type: "string", value: pr.state == 0 ? "pending" : pr.state == 1 ? "fulfilled" : "rejected"}});
			if (pr.state != 0) internal.push({name: "[[PromiseResult]]", value: remote(pr.value, group)});
		}
		return {result: out, internalProperties: internal};
	}

	// ---- console and exceptions

	static function consoleCalled(type:String, args:Array<Dynamic>) {
		var c = contextsOf(null)[0];
		var params:Dynamic = {type: type, args: [for (a in args) remote(a, "console", false, true)], executionContextId: c.id, timestamp: now()};
		var st = stack(Run.trace(32));
		if (st != null) params.stackTrace = st;
		keep2("Runtime.consoleAPICalled", params);
	}

	static function thrown(e:Dynamic, promise:Bool)
		keep2("Runtime.exceptionThrown", {timestamp: now(), exceptionDetails: details(e, promise ? "Uncaught (in promise)" : "Uncaught")});

	static function keep2(method:String, params:Dynamic) {
		kept.push({method: method, params: params});
		if (kept.length > KEEP) kept.shift();
		Agent.event(method, params);
	}

	public static function details(e:Dynamic, text:String):Dynamic {
		var d:Dynamic = {exceptionId: nextException++, text: text, lineNumber: 0, columnNumber: 0, exception: remote(e, "console"),
			executionContextId: contexts[0]?.id ?? 1};
		var frames:Null<Array<Dynamic>> = Std.isOfType(e, JsError) ? (e : JsError).script : null;
		var st = frames == null ? null : stack(frames);
		if (st != null && st.callFrames.length > 0) {
			d.stackTrace = st;
			var top = st.callFrames[0];
			d.lineNumber = top.lineNumber;
			d.columnNumber = top.columnNumber;
			d.url = top.url;
			d.scriptId = top.scriptId;
		}
		// (a syntax error's place: in its message, the lexer's)
		var m = ~/\(line (\d+), column (\d+)\)/;
		if (st == null && Std.isOfType(e, JsError) && m.match(Seed.text(Lib.get(e, "message")))) {
			d.lineNumber = Std.parseInt(m.matched(1)) - 1;
			d.columnNumber = Std.parseInt(m.matched(2)) - 1;
		}
		return d;
	}

	// a trace's frames (Run.trace) as a StackTrace
	static function stack(t:Array<Dynamic>):Null<Dynamic> {
		if (t.length == 0) return null;
		var frames:Array<Dynamic> = [], i = 0;
		while (i < t.length) {
			var b:Code = t[i], pc:Int = t[i + 1];
			i += 2;
			var x = b.text;
			if (x == null) continue;
			var at = b.offset(pc);
			frames.push({functionName: b.name == null || b.name.charAt(0) == "<" ? "" : b.name, scriptId: x.id, url: x.url ?? "",
				lineNumber: at < 0 ? 0 : x.line(at), columnNumber: at < 0 ? 0 : x.column(at)});
		}
		return {callFrames: frames};
	}

	// ---- scripts

	static inline var MAX_SOURCES = 256;

	static function parsed(x:Source) {
		if (sources.length >= MAX_SOURCES) sources.shift();
		sources.push(x);
		if (Agent.enabled("Debugger")) Agent.event("Debugger.scriptParsed", scriptParsed(x));
	}

	static function scriptParsed(x:Source):Dynamic {
		var lines = x.lines(), last = lines.length - 1;
		var r:Dynamic = {scriptId: x.id, url: x.url ?? "", startLine: 0, startColumn: 0, endLine: last, endColumn: x.src.length - lines[last],
			executionContextId: contexts[0]?.id ?? 1, hash: "", length: x.src.length};
		var map = ~/\/\/[#@] sourceMappingURL=(\S+)\s*$/;
		if (map.match(x.src)) r.sourceMapURL = map.matched(1);
		return r;
	}

	static function heap():Dynamic {
		#if (target.name == "hxmc")
		return {usedSize: hxmc.GcStats.liveBytes(), totalSize: hxmc.GcStats.bytesAllocated()};
		#else
		return {usedSize: 0, totalSize: 0};
		#end
	}

	static inline function now():Float
		return Date.now().getTime();
}

private class Context {
	public final id:Int;
	public final target:Target;
	public final name:String;
	public final isDefault:Bool;
	public final unique:String;

	public function new(id, target, name, isDefault) {
		this.id = id;
		this.target = target;
		this.name = name;
		this.isDefault = isDefault;
		unique = "helder-" + id;
	}

	public function description():Dynamic
		return {id: id, origin: origin(target.url), name: name, uniqueId: unique,
			auxData: {isDefault: isDefault, type: isDefault ? "default" : "isolated", frameId: target.id}};

	static function origin(url:String):String {
		var m = ~/^([a-z][a-z0-9+.-]*:\/\/[^\/]*)/i;
		return m.match(url) ? m.matched(1) : "://";
	}
}
