import helder.js.Val.Heap;
import helder.js.Host;
import helder.js.ModuleFiles;
import helder.js.ModuleRt;
import helder.js.PromiseRt;
import helder.js.Rt;
import helder.js.Val;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;
import hxmc.I64;

// test262 on the engine that runs (helder.js's Val/Rt/Vm and its JIT),
// nothing of the old runtime installed: a gap is a failure. One test a
// process (`engine <batch.json> <i>`), so no test sees another's changes
// to the built-ins and a crash ends that test alone. Prints the lines
// run.mjs reads: `# i`, then `P i` or `F i why`.
@:hxmc.unsafe(gc)
class Engine {
	static var done = 0;
	static var doneError:I64 = (0 : I64);
	static var hasDoneError = false;

	static function str(v:I64):String {
		var s = Rt.toStrPtr(v);
		Rt.hasExc = false;
		return s.isNull() ? "?" : Heap.toHx(s);
	}

	static function key(name:String) return Heap.internHx(name);

	// (an error's constructor's name, else its type)
	static function name(e:I64):String {
		if (!Val.isObj(e) && !Val.isFn(e) && !Val.isArr(e)) return Val.isStr(e) ? "string" : "primitive";
		var c = Rt.getProp(e, key("constructor"));
		Rt.hasExc = false;
		if (!Val.isFn(c) && !Val.isObj(c)) return "?";
		var n = Rt.getProp(c, Rt.sName);
		Rt.hasExc = false;
		return str(n);
	}

	static function describe(e:I64):String {
		var text = if (Val.isObj(e) || Val.isFn(e)) {
			name(e) + ": " + str(Rt.getProp(e, key("message")));
		} else str(e);
		Rt.hasExc = false;
		return StringTools.replace(text, "\n", " ").substr(0, 300);
	}

	// a parse error is thrown by the front end as text: its error type first
	static function parseErrorName(e:Dynamic):String {
		var s = Std.string(e);
		var colon = s.indexOf(":");
		return colon > 0 ? s.substr(0, colon) : s;
	}

	static function run(source:String, url:String):{threw:Bool, error:I64, early:Dynamic} {
		var r = try Host.eval(source, url) catch (e:Dynamic) return {threw: true, error: (0 : I64), early: e};
		if (r == Val.EXC() || Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			return {threw: true, error: err, early: null};
		}
		return {threw: false, error: (0 : I64), early: null};
	}

	static function runModule(path:String, source:String):{threw:Bool, error:I64, early:Dynamic} {
		var m = ModuleRt.compile(path, source);
		if (m == null || !ModuleRt.link(m)) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			return {threw: true, error: err, early: null};
		}
		var p = ModuleRt.evaluate(m);
		PromiseRt.drainMicrotasks();
		if (PromiseRt.getState(p) == PromiseRt.STATE_REJECTED) return {threw: true, error: PromiseRt.getResult(p), early: null};
		return {threw: false, error: (0 : I64), early: null};
	}

	static function main() {
		var args = Sys.args();
		var batch:{harness:haxe.DynamicAccess<String>, tests:Array<{source:String, includes:Array<String>, negative:Null<{phase:String, type:String}>, async:Bool, flags:Array<String>, path:String}>} = haxe.Json.parse(sys.io.File.getContent(args[0]));
		var i = Std.parseInt(args[1]);
		var t = batch.tests[i];
		Host.init(null, Sys.getEnv("JIT") != "0");
		Host.defineGlobal("$DONE", Host.newNativeFn("$DONE", 1, (_, a, _) -> {
			done++;
			if (a.length > 0 && a[0] != Val.UNDEF()) {
				doneError = a[0];
				hasDoneError = true;
			}
			return Val.UNDEF();
		}));
		Host.defineGlobal("print", Host.newNativeFn("print", 1, (_, _, _) -> Val.UNDEF()));
		var host = Val.ofObj(Heap.newObj(Rt.objProto));
		Rt.setProp(host, key("evalScript"), Host.newNativeFn("evalScript", 1, (_, a, _) -> {
			var src = a.length > 0 ? str(a[0]) : "undefined";
			return try Host.eval(src) catch (e:Dynamic) Rt.throwError(parseErrorName(e), Std.string(e));
		}));
		Host.defineGlobal("$262", host);

		Sys.println("# " + i);
		Sys.stdout().flush();
		var negative = t.negative;
		// (modules from the files beside the test: its fixtures)
		ModuleRt.host = ModuleFiles.host();
		var isModule = t.flags.indexOf("module") >= 0;
		var prefix = t.flags.indexOf("onlyStrict") >= 0 ? "\"use strict\";\n" : "";
		if (negative != null && negative.phase == "parse") {
			// (an early error: the source alone does not compile)
			var src = isModule ? t.source : prefix + t.source;
			var threw:Dynamic = null, ok = false;
			try Resolve.create(Parser.program(src, isModule ? Parser.MODULE : Parser.SCRIPT), src) catch (e:Dynamic) {
				threw = e;
				ok = true;
			}
			if (!ok) Sys.println("F " + i + " expected a " + negative.type + " when parsed");
			else if (parseErrorName(threw) == negative.type) Sys.println("P " + i);
			else Sys.println("F " + i + " expected a " + negative.type + ", threw " + StringTools.replace(Std.string(threw), "\n", " ").substr(0, 300));
			return;
		}
		var b = new StringBuf();
		if (!isModule) b.add(prefix);
		if (t.flags.indexOf("raw") < 0) for (inc in ["assert.js", "sta.js"].concat(t.includes)) {
			b.add(batch.harness.get(inc));
			b.add("\n");
		}
		var r:{threw:Bool, error:I64, early:Dynamic};
		if (isModule) {
			// (the harness a script, the test a module: its URL its path, a resolution error its link's)
			r = run(b.toString(), t.path);
			if (!r.threw) r = runModule(t.path, t.source);
		} else {
			b.add(t.source);
			r = run(b.toString(), t.path);
		}
		if (!r.threw && t.async) {
			PromiseRt.drainAll();
			if (Rt.hasExc) {
				r = {threw: true, error: Rt.excVal, early: null};
				Rt.hasExc = false;
			}
		}
		var why = r.early != null ? StringTools.replace(Std.string(r.early), "\n", " ").substr(0, 300) : r.threw ? describe(r.error) : "";
		var errName = r.early != null ? parseErrorName(r.early) : r.threw ? name(r.error) : "";
		if (negative != null) {
			if (!r.threw) Sys.println("F " + i + " expected a " + negative.type);
			else if (errName == negative.type) Sys.println("P " + i);
			else Sys.println("F " + i + " expected a " + negative.type + ", threw " + why);
		} else if (r.threw) Sys.println("F " + i + " " + why);
		else if (t.async && done != 1) Sys.println("F " + i + " $DONE called " + done + " times");
		else if (t.async && hasDoneError) Sys.println("F " + i + " " + describe(doneError));
		else Sys.println("P " + i);
	}
}
