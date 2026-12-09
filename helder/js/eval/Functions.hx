package helder.js.eval;

import helder.js.Values;
import helder.js.eval.Def;

// Functions made from text (Function, GeneratorFunction, AsyncFunction and
// AsyncGeneratorFunction), and the prototypes the last three's have: only
// their prototypes' constructor names them.
class Functions {
	static final NAMES = ["Function", "GeneratorFunction", "AsyncFunction", "AsyncGeneratorFunction"];
	static final PREFIXES = ["function", "function*", "async function", "async function*"];
	static final protos:Array<JsObject> = [];

	// a kind of function's prototype (FuncKind)
	public static function proto(kind:Int):JsObject {
		if (protos.length == 0) setup();
		return protos[kind];
	}

	static function setup():Void {
		Builtins.installPromise();
		protos.push(Builtins.FunctionProto);
		for (kind in 1...4) {
			var p = new JsObject(Builtins.FunctionProto), c = Builtins.nativeFunction(NAMES[kind], 1, (_, a, nt) -> create(kind, a, nt), true);
			var generators = kind == FuncKind.GENERATOR ? Async.GeneratorProto : kind == FuncKind.ASYNC_GENERATOR ? Promises.AsyncGeneratorProto : null;
			c.proto = Builtins.globals.get("Function");
			c.setOwn("prototype", p, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
			p.setOwn("constructor", c, Attr.HIDDEN | Attr.READONLY);
			p.setOwn(Symbols.toStringTag, NAMES[kind], Attr.HIDDEN | Attr.READONLY);
			if (generators != null) {
				p.setOwn("prototype", generators, Attr.HIDDEN | Attr.READONLY);
				generators.setOwn("constructor", p, Attr.HIDDEN | Attr.READONLY);
			}
			protos.push(p);
		}
	}

	// CreateDynamicFunction
	public static function create(kind:Int, a:Array<Dynamic>, target:Dynamic):Dynamic {
		var n = a.length, prefix = "(" + PREFIXES[kind] + " anonymous(";
		var params = [for (i in 0...n - 1) Seed.text(a[i])].join(","), body = n > 0 ? Seed.text(a[n - 1]) : "";
		Eval.ensure(PREFIXES[kind] + " anonymous(" + params + "\n) {\n" + body + "\n}");
		// (each alone first: neither may close its part and go on)
		Eval.compile(prefix + "\n) {\n" + body + "\n})", Parser.EVAL);
		Eval.compile(prefix + params + "\n) {\n})", Parser.EVAL);
		var fn:JsFunction = Eval.run(prefix + params + "\n) {\n" + body + "\n})");
		if (Lib.isObject(target)) fn.proto = Lib.protoFrom(target, proto(kind));
		return fn;
	}
}
