package helder.js.eval;

import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Run.Ref;

// eval and Function for a program that names them, and a page's scripts:
// source compiled to bytecode when the program runs (Parser, Resolve) and
// run by Run, over the runtime's own values and built-ins. Installed by
// Eval.install; a program that does not install it links none of this.
// (Seed.libInstallEval, for compiled TypeScript, exists where the frontend
// defines helder.eval.)
class Eval {
	static var installed = false;

	public static function install() {
		if (installed) return;
		installed = true;
		Builtins.init();
		var eval = Builtins.nativeFunction("eval", 1, (_, a, _) -> {
			var x = Lib.arg(a, 0);
			if (!Std.isOfType(x, String)) return x;
			ensure(x);
			return run(x);
		});
		Promises.strings = {allows: allows, run: run};
		Builtins.globals.set("eval", eval);
		var g = global();
		g.setOwn("eval", eval, Attr.HIDDEN);
		// (the global object's own names the global scope reads: compiled code has them as keywords or by name)
		if (!g.hasOwn("globalThis")) g.setOwn("globalThis", g, Attr.HIDDEN);
		// (undefined, NaN and Infinity: not writable, not configurable)
		var constants:Map<String, Dynamic> = ["undefined" => Lib.undef(), "NaN" => Math.NaN, "Infinity" => Math.POSITIVE_INFINITY];
		for (k => v in constants) g.setOwn(k, v, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		Run.intrinsicEval = eval;
		Run.direct = direct;
		Frames.scripts = Run.trace;
		Frames.scriptText = Run.traceText;
		var f:JsFunction = Builtins.globals.get("Function");
		f.native = (_, a, nt) -> Functions.create(FuncKind.NORMAL, a, nt);
	}

	static inline function global():JsObject return Run.currentGlobal();

	// (HostEnsureCanCompileStrings: CSP's EnsureCSPDoesNotBlockStringCompilation where a host has policies, Scripts.policies;
	// eval, the Function constructors and string timers ask it, not a page's own handlers or devtools)
	public static var allowed:(source:String) -> Bool = _ -> true;

	public static function allows(source:String):Bool
		return Builtins.markup > 0 || Builtins.navigated.remove(source) || allowed(source);

	public static function ensure(source:String)
		if (!allows(source)) Lib.error("EvalError", "Refused to evaluate a string as JavaScript because 'unsafe-eval' is not an allowed source of script in the Content Security Policy.");

	// (a timer's string handler, allowed as it was set: HTML's timer initialization steps)
	public static function timer(source:String):Dynamic
		return run(source);

	// source to a function of no arguments that runs it (a SyntaxError where it does not parse)
	public static function compile(src:String, kind = Parser.SCRIPT, ?url:String, ?etag:String):JsFunction
		return Run.make(url != null && Run.currentRealm != null ? CodeCache.get(src, kind, url, etag) : code(src, kind, url, etag), Run.EMPTY_REFS);

	public static function code(src:String, kind:Int, ?url:String, ?etag:String):Code {
		if (url != null && BytecodeCache.isEnabled()) {
			var key = etag != null && etag.length > 0 ? etag : BytecodeCache.hashContent(src);
			var cached = BytecodeCache.lookup(url, key, src, kind);
			if (cached != null) {
				if (Resolve.parsed != null && cached.text != null) Resolve.parsed(cached.text);
				return cached;
			}
			var fd = Parser.program(src, kind);
			fd.url = url;
			var code = Resolve.create(fd, src);
			BytecodeCache.store(url, key, code, kind);
			return code;
		}
		var fd = Parser.program(src, kind);
		fd.url = url;
		return Resolve.create(fd, src);
	}

	// an indirect eval's value: global code, sloppy unless it says "use strict"
	public static function run(src:String):Dynamic {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && helder.eval)
		return helder.js.Bridge.evalScript(src);
		#else
		var fn = compile(src, Parser.EVAL);
		return Run.call(fn, fn.code, global(), [], Lib.undef());
		#end
	}

	// a classic script: its vars and functions the global object's, its
	// lexical names the global scope's
	// (its URL: what its import() calls resolve against)
	public static function script(src:String, ?url:String, ?etag:String):Dynamic {
		try {
			#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && helder.eval)
			return helder.js.Bridge.evalScript(src, url);
			#else
			var fn = compile(src, Parser.SCRIPT, url, etag);
			return Run.call(fn, fn.code, global(), [], Lib.undef());
			#end
		} catch (e:Dynamic) {
			// (a script's exception nothing in it caught: devtools told, whoever ran it decides)
			Inspect.report(e, false);
			throw e;
		}
	}

	// a direct eval: its caller's variables in `refs`, in `scope`'s order
	static function direct(src:String, scope:EvalScope, refs:haxe.ds.Vector<Ref>):Dynamic {
		ensure(src);
		var fd = Parser.program(src, Parser.EVAL, scope);
		var fn = Run.make(Resolve.create(fd, src), refs);
		return Run.call(fn, fn.code, Lib.undef(), [], Lib.undef());
	}
}
