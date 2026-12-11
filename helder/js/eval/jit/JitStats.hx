package helder.js.eval.jit;

using StringTools;

// What the JITs did, where HELDER_JIT_STATS=1 or 2 (read once): the tiers' functions, their rejects by reason, bailouts,
// the slow helpers compiled code reached and the natives their calls went to, on stderr when the process ends
// (Sys.exit: hxmc's exit hook) or by report(). Off, a helper's count is a load and a branch; compiled code has none.
class JitStats {
	public static final on = Sys.getEnv("HELDER_JIT_STATS") == "1" || Sys.getEnv("HELDER_JIT_STATS") == "2";
	// (2: also the kinds of the values each slow operation had, which costs a string a call)
	public static final detail = Sys.getEnv("HELDER_JIT_STATS") == "2";

	public static inline var GET_FIELD = 0;
	public static inline var PUT_FIELD = 1;
	public static inline var GET_ARRAY_EL = 2;
	public static inline var PUT_ARRAY_EL = 3;
	public static inline var GET_LENGTH = 4;
	public static inline var CALL = 5;
	public static inline var CALL_METHOD = 6;
	public static inline var CALL_CTOR = 7;
	public static inline var BINOP = 8;
	public static inline var UNOP = 9;
	public static inline var CMP = 10;
	public static inline var CMP_LOC_NUM = 11;
	public static inline var TRUTH = 12;
	public static inline var LOC_SLOW = 13;
	public static inline var VAR_OP = 14;
	public static inline var MISC = 15;
	public static inline var DEFINE_FIELD = 16;
	public static inline var NEW_CELL = 17;
	public static inline var EXIT = 18;
	public static inline var FRAME = 19;
	public static inline var MIR_CALL = 20;
	public static inline var MIR_SET_NUM = 21;
	static final NAMES = [
		"sj_get_field", "sj_put_field", "sj_get_array_el", "sj_put_array_el", "sj_get_length", "sj_call", "sj_call_method",
		"sj_call_ctor", "sj_binop", "sj_unop", "sj_cmp", "sj_cmp_loc_num", "sj_truth", "sj_loc_slow", "sj_var_op", "sj_misc",
		"sj_define_field", "sj_new_cell", "sj_exit", "sj_frame", "mir_call", "mir_set_num"
	];

	// (by helper; the Frames sj_frame made)
	static final hits = [for (_ in NAMES) 0];
	public static var framesMade = 0;
	static final by = new Map<String, Map<String, Int>>();
	static var hooked = false;

	public static inline function hit(helper:Int):Void
		if (on) hits[helper]++;

	// one more of `what` in `group`: a reject's reason, a native a slow call went to, an op a helper did
	public static function count(group:String, what:String):Void {
		if (!on) return;
		hook();
		var m = by.get(group);
		if (m == null) by.set(group, m = new Map());
		m.set(what, (m.get(what) ?? 0) + 1);
	}

	// a call sj_call or sj_call_method made to a native (its receiver's kind and its name), or to an interpreted function
	// compiled code did not call itself (why not)
	public static function callee(self:Dynamic, fn:helder.js.Values.JsFunction, method:Bool):Void {
		if (!on) return;
		var c:Null<helder.js.eval.Run.Closure> = fn.code;
		if (c == null) {
			count("natives sj_call reached", calleeName(self, fn, method));
			return;
		}
		count("functions sj_call reached (why compiled code did not call them)", calleeName(self, fn, method));
	}

	// a native by its receiver's kind and its name, an interpreted function by why compiled code did not call it itself
	public static function calleeName(self:Dynamic, fn:helder.js.Values.JsFunction, method:Bool):String {
		var c:Null<helder.js.eval.Run.Closure> = fn.code;
		if (c == null) return (method ? kind(self) + "." : "") + (fn.name ?? "?");
		var b = c.code;
		return b.funcKind != helder.js.eval.Def.FuncKind.NORMAL ? "not a plain function"
			: b.jitState != 5 ? "not compiled"
			: b.needArgs ? "uses arguments"
			: b.isClassConstructor ? "a class"
			: #if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64")) SlotsJit.hasMir(b) ? "has MirJit code" : #end "no room, a primitive this, a bound function's arguments";
	}

	// a MirJit reject's reason without its function ("f:op79" an op's, "f:len=1200" a length's)
	public static function why(reason:String):String {
		var r = reason.substr(reason.indexOf(":") + 1), n = r.startsWith("op") ? Std.parseInt(r.substr(2)) : null;
		if (n != null) return op(n);
		var eq = r.indexOf("=");
		return eq < 0 ? r : r.substr(0, eq);
	}

	// (Op's names are kept only in dumps: tests/bench/speedometer.mjs names the numbers)
	public static function op(op:Int):String
		return "op " + op;

	// (the kind of the value in Slots at i)
	public static function slot(i:Int):String {
		if (helder.js.eval.Slots.tags[i]) return "num";
		var v:Dynamic = helder.js.eval.Slots.refs[i];
		if (Std.isOfType(v, helder.js.eval.StrRope)) return "Rope";
		if (Std.isOfType(v, helder.js.Values.JsObject)) {
			var o:helder.js.Values.JsObject = v;
			return kind(v) + (o.shape.dict ? "(dict)" : "") + (o.shape.layout != null ? "(layout)" : "") + (o.shape.keys.length > 32 ? "(big)" : "");
		}
		return kind(v);
	}

	static function kind(v:Dynamic):String {
		if (v == null) return "null";
		if (Std.isOfType(v, String) || Std.isOfType(v, helder.js.eval.StrRope)) return "String";
		if (helder.js.Kind.number(v)) return "Number";
		var c = Type.getClass(v);
		if (c == null) return "?";
		var n = Type.getClassName(c);
		return n.substr(n.lastIndexOf(".") + 1);
	}

	public static function report():String {
		var out = ["== JIT stats (HELDER_JIT_STATS) =="];
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		out.push('tiers: slots ${SlotsJit.compiledCount} compiled (${SlotsJit.specializedCount} specialized, ${SlotsJit.polyIcCount} poly ICs), '
			+ 'mir ${MirJit.compiledCount} compiled (${MirJit.inlinedCount} inlined, ${MirJit.runCount} runs), '
			+ 'tier1 ${Jit.compiledCount} compiled, osr ${Jit.osrCompiledCount} compiled / ${Jit.osrEntryCount} entries');
		out.push('bailouts: mir entry ${MirJit.bailoutCount - MirJit.midBailoutCount}, mid ${MirJit.midBailoutCount}, '
			+ 'leaf ${SlotsJit.mirLeafBails()}; osr ${Jit.osrBailoutCount}; tier1 ${Jit.bailoutCount}');
		out.push('calls in compiled code: ${SlotsJit.calls(0)} to SlotsJit, ${SlotsJit.calls(1)} to MirJit leaves; '
			+ 'Frames made for ${SlotsJit.calls(2) + framesMade} of them when a helper needed one (${SlotsJit.calls(3)} times, '
			+ '$framesMade by sj_frame)');
		out.push('stubs: ${SlotsJit.stubsAt}');
		#end
		var total = 0;
		for (n in hits) total += n;
		out.push('slow helpers: $total');
		for (i in sorted([for (i in 0...NAMES.length) i], i -> hits[i])) if (hits[i] > 0) out.push('  ${pad(hits[i])} ${NAMES[i]}');
		var groups = [for (g in by.keys()) g];
		groups.sort(Reflect.compare);
		for (g in groups) {
			var m = by.get(g), keys = [for (k in m.keys()) k], sum = 0;
			for (k in keys) sum += m.get(k);
			out.push('$g: $sum');
			var top = sorted(keys, k -> m.get(k));
			for (k in top.slice(0, 25)) out.push('  ${pad(m.get(k))} $k');
			if (top.length > 25) out.push('  (${top.length - 25} more)');
		}
		return out.join("\n");
	}

	static function sorted<T>(a:Array<T>, n:T->Int):Array<T> {
		a.sort((x, y) -> n(y) - n(x));
		return a;
	}

	static function pad(n:Int):String {
		var s = Std.string(n);
		while (s.length < 10) s = " " + s;
		return s;
	}

	// (the report on stderr when the program ends: Sys.exit, main returning)
	public static function hook():Void {
		if (hooked || !on #if helder_op_counts && counts.length == 0 #end) return;
		hooked = true;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		install();
		#end
	}

	// Os.exiting calls the hook from a fast call, as compiled code calls a helper: an export, no callback's wrapper (which
	// would end the program there). Nothing below it keeps a reference in a register: the process ends after it.
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	@:hxmc.unsafe static function install():Void
		if (hxmc.rt.Os.exitHook.isNull()) hxmc.rt.Os.exitHook = hxmc.unsafe.Mem.sym("helder_jit_stats_exit");

	@:keep @:hxmc.export("helder_jit_stats_exit")
	static function exiting(code:Int):Void {
		if (on) Sys.stderr().writeString(report() + "\n");
		#if helder_op_counts
		// (one line a function: what jitdb reads)
		var out = new StringBuf();
		for (b in counts) out.add('{"ev":"ops",${JitTrace.fnFields(b)},"ops":${b.opCount}}\n');
		Sys.stderr().writeString(out.toString());
		#end
	}

	#end
	#if helder_op_counts
	static var counts:Array<helder.js.eval.Def.Code> = [];

	public static function counted(b:helder.js.eval.Def.Code):Void {
		counts.push(b);
		if (counts.length == 1) hook();
	}
	#end
}
