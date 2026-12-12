package helder.js.eval.jit;

import helder.js.eval.Def;

using StringTools;

// Diagnostics of the JS tiers that an agent reads, as JSON lines (one object a line, "ev" its kind), modeled on V8's
// flags so they diff against node's: --trace-tier (each function's tier changes, with its counts, bytecode size and
// compile time by phase), --trace-deopt (each bailout out of compiled code: function, pc, op, reason), --print-code
// (bytecode, MIR before and after Opt, machine code), --print-ic (the inline caches' feedback when the program ends)
// and a summary (--jit-stats). Off, each place that reports is a static Bool's load and a branch.
class JitTrace {
	public static var tier = false;
	public static var deopt = false;
	public static var stats = false;
	public static var printCode:Null<String> = null;
	public static var printIc:Null<String> = null;

	static var out:Null<haxe.io.Output> = null;
	static var t0 = 0.0;
	static final ids = new haxe.ds.ObjectMap<Code, Int>();
	static final known:Array<Code> = [];
	static final roots:Array<Code> = [];
	// (by tier: compiles, their ms; deopts by reason)
	public static final compiles = new Map<String, Int>();
	public static final compileMs = new Map<String, Float>();
	public static final phaseMs = new Map<String, Float>();
	public static final deopts = new Map<String, Int>();
	public static final rejects = new Map<String, Int>();
	static final said = new Map<String, Bool>();

	// (only apps/js traces: elsewhere, -D helder.jit_trace unset, what it guards compiles to nothing)
	public static inline function on():Bool {
		#if helder.jit_trace
		return tier || deopt || stats || printCode != null || printIc != null;
		#else
		return false;
		#end
	}

	public static function open(path:String) {
		out = sys.io.File.write(path, false);
	}

	public static function start() {
		t0 = now();
	}

	// (ms, a monotonic clock's)
	public static inline function now():Float return haxe.Timer.stamp() * 1000.0;

	public static function line(s:String) {
		var o = out ?? Sys.stderr();
		o.writeString(s + "\n");
	}

	public static function q(s:Null<String>):String {
		if (s == null) return "null";
		var b = new StringBuf();
		b.addChar('"'.code);
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			switch c {
				case '"'.code: b.add("\\\"");
				case '\\'.code: b.add("\\\\");
				case '\n'.code: b.add("\\n");
				case '\r'.code: b.add("\\r");
				case '\t'.code: b.add("\\t");
				case _ if (c < 0x20): b.add("\\u" + StringTools.hex(c, 4));
				case _: b.addChar(c);
			}
		}
		b.addChar('"'.code);
		return b.toString();
	}

	static function num(f:Float):String {
		if (Math.isNaN(f) || !Math.isFinite(f)) return "null";
		return Std.string(Math.round(f * 1000) / 1000);
	}

	// a function's number in the trace (the order it was first reported)
	public static function id(b:Code):Int {
		var i = ids.get(b);
		if (i == null) {
			i = known.length + 1;
			ids.set(b, i);
			known.push(b);
		}
		return i;
	}

	public static function root(b:Code) {
		roots.push(b);
	}

	public static function name(b:Code):String {
		if (b.name != null && b.name != "") return b.name;
		// (a method's name is set when its class is made, not compiled: its source starts with it)
		var t = b.text;
		if (t != null) {
			var r = ~/^(?:static\s+)?(?:async\s+)?\*?\s*(?:get\s+|set\s+)?([A-Za-z_$#][\w$]*)\s*\(/;
			if (r.match(t.src.substr(b.sourceStart, 80)) && r.matched(1) != "function") return r.matched(1);
		}
		return "(anonymous)";
	}

	// where it is: its URL's file, line and column (1-based)
	public static function loc(b:Code):String {
		var t = b.text;
		var url = b.url ?? (t != null ? t.url : null) ?? "";
		var slash = url.lastIndexOf("/");
		var file = slash >= 0 ? url.substr(slash + 1) : url;
		if (t == null) return file;
		var src = t.src, line = 1, col = 1, end = b.sourceStart < src.length ? b.sourceStart : src.length;
		for (i in 0...end) {
			if (StringTools.fastCodeAt(src, i) == '\n'.code) {
				line++;
				col = 1;
			} else col++;
		}
		return file + ":" + line + ":" + col;
	}

	public static function fnFields(b:Code):String
		return '"fn":${q(name(b))},"id":${id(b)},"loc":${q(loc(b))},"bc":${b.code == null ? 0 : b.code.length}';

	// whether --print-code wants b
	public static function wants(b:Code):Bool {
		var p = printCode;
		return p != null && (p == "*" || p == name(b));
	}

	public static function wantsIc(b:Code):Bool {
		var p = printIc;
		return p != null && (p == "*" || p == name(b));
	}

	// a tier change: `to` the tier entered ("slots", "mir", "osr", "tier1a"), with `extra` JSON fields
	public static function tierUp(b:Code, to:String, extra = "") {
		count(compiles, to, 1);
		if (!tier) return;
		line('{"ev":"tier","t":${num(now() - t0)},${fnFields(b)},"to":${q(to)},"calls":${b.jitHits},"loopIters":${b.osrHits}${extra == "" ? "" : "," + extra}}');
	}

	// SlotsJit's code for b: `reused` a template another function made (only b's constants made anew)
	public static function slots(b:Code, reused:Bool, ms:Float) {
		countF(compileMs, "slots", ms);
		tierUp(b, "slots", '"reused":$reused,"ms":${num(ms)}');
	}

	// OSR into SlotsJit's code at a loop's pc
	public static function osr(b:Code, pc:Int) {
		tierUp(b, "osr", '"pc":$pc');
	}

	static final MIR_PHASES = ["prepare", "opt", "isel", "regalloc", "emit", "install"];

	// MirJit's code for b (or none: ok false, lowering failed): on the worker or not, how long it waited for it,
	// its phases' ms, its machine code's bytes; with --print-code its MIR before and after Opt and its machine code
	public static function mir(b:Code, ok:Bool, sync:Bool, waitMs:Float, times:Array<Float>, bytes:Int, before:Null<String>, after:Null<String>, hex:Null<String>, at = "", ?map:String) {
		var total = 0.0;
		for (t in times) total += t;
		var names = MIR_PHASES.slice(0, times.length);
		compileTime("mir", total, names, times);
		if (!ok) {
			reject(b, "mir", "lowering failed");
		} else {
			tierUp(b, "mir", '"sync":$sync,"waitMs":${num(sync ? 0 : waitMs)},"ms":${num(total)},${phasesJson(names, times)},"bytes":$bytes');
		}
		if (before != null) code(b, "mir", before);
		if (after != null) code(b, "mir-opt", after);
		if (hex != null) code(b, "machine" + at, hex);
		if (map != null) code(b, "map" + at, map);
	}

	// a compile's time: ms by phase, then the total
	public static function compileTime(to:String, ms:Float, phases:Null<Array<String>>, times:Null<Array<Float>>) {
		countF(compileMs, to, ms);
		if (phases != null) for (i in 0...phases.length) countF(phaseMs, to + "." + phases[i], times[i]);
	}

	public static function phasesJson(phases:Array<String>, times:Array<Float>):String {
		var parts = [for (i in 0...phases.length) q(phases[i]) + ":" + num(times[i])];
		return '"phases":{' + parts.join(",") + '}';
	}

	public static function reject(b:Code, tierName:String, reason:String) {
		count(rejects, tierName + ": " + reason, 1);
		// (once a function, tier and reason: OSR asks again at every loop)
		var key = id(b) + " " + tierName + " " + reason;
		if (!tier || said.exists(key)) return;
		said.set(key, true);
		line('{"ev":"reject","t":${num(now() - t0)},${fnFields(b)},"tier":${q(tierName)},"reason":${q(reason)}}');
	}

	// code thrown away: its tier's, why
	public static function drop(b:Code, tierName:String, reason:String) {
		if (!tier && !deopt) return;
		line('{"ev":"drop","t":${num(now() - t0)},${fnFields(b)},"tier":${q(tierName)},"reason":${q(reason)}}');
	}

	// a bailout out of `tierName`'s code at pc (-1: at its entry, before anything ran) for `reason`; `count` its code's bails so far
	public static function bail(b:Code, tierName:String, pc:Int, reason:String, count:Int) {
		JitTrace.count(deopts, tierName + ": " + reason, 1);
		if (!deopt) return;
		var op = b.code != null && pc >= 0 && pc < b.code.length ? opName(b.code[pc]) : null;
		line('{"ev":"deopt","t":${num(now() - t0)},${fnFields(b)},"tier":${q(tierName)},"pc":$pc,"op":${q(op)},"reason":${q(reason)},"count":$count}');
	}

	// (Op's names where the build keeps them: -D helder_eval_dump)
	public static function opName(op:Int):String {
		#if helder_eval_dump
		if (op >= 0 && op < Op.NAMES.length) return Op.NAMES[op];
		#end
		return "op" + op;
	}

	public static function code(b:Code, what:String, text:String) {
		line('{"ev":"code","t":${num(now() - t0)},${fnFields(b)},"what":${q(what)},"text":${q(text)}}');
	}

	static inline function count(m:Map<String, Int>, k:String, n:Int) m.set(k, (m.get(k) ?? 0) + n);

	static inline function countF(m:Map<String, Float>, k:String, n:Float) m.set(k, (m.get(k) ?? 0.0) + n);

	// a function's bytecode, an op a line: pc, name, operands
	public static function bytecode(b:Code):String {
		var code = b.code, out = new StringBuf();
		if (code == null) return "";
		var p = 0;
		while (p < code.length) {
			var op = code[p], n = op >= 0 && op < Op.SIZE.length ? Op.SIZE[op] : 0;
			out.add(StringTools.lpad(Std.string(p), " ", 5) + "  " + opName(op));
			for (i in 0...n) out.add(" " + code[p + 1 + i]);
			if ((op == Op.push_const || op == Op.get_field || op == Op.put_field || op == Op.get_loc_field || op == Op.get_this_field) && n > 0 && b.consts != null) {
				var ci = code[p + (op == Op.get_loc_field ? 2 : 1)];
				if (ci >= 0 && ci < b.consts.length) out.add("    ; " + constText(b.consts[ci]));
			}
			out.add("\n");
			p += 1 + n;
		}
		return out.toString();
	}

	static function constText(c:Dynamic):String {
		if (c == null) return "null";
		if (Std.isOfType(c, helder.js.Sites.Site)) return "." + (c : helder.js.Sites.Site).key;
		if (Std.isOfType(c, String)) return q(c);
		if (Std.isOfType(c, Code)) return "function " + name(c);
		if (helder.js.Kind.number(c)) return Std.string(c);
		var cl = Type.getClass(c);
		return cl == null ? "?" : Type.getClassName(cl);
	}

	// a function's inline caches: each site's key, the shapes it saw and what it found
	public static function ics(b:Code):String {
		var parts = [];
		if (b.consts != null) for (i in 0...b.consts.length) {
			var c:Dynamic = b.consts[i];
			if (!Std.isOfType(c, helder.js.Sites.Site)) continue;
			var s:helder.js.Sites.Site = c;
			var found = [for (f in s.found) '{"kind":${q(FOUND[f.kind])},"shape":${f.shape.id},"slot":${f.slot}${f.hasNum ? ',"num":true' : ""}}'];
			var own = s.ownShape == helder.js.Shapes.none ? "null" : Std.string(s.ownShape.id);
			var proto = s.protoShape == helder.js.Shapes.none ? "null" : Std.string(s.protoShape.id);
			var state = s.found.length == 0 && own == "null" && proto == "null" ? "uninitialized" : s.found.length > 4 || s.polyEvictions > 0 ? "megamorphic" : s.found.length > 1 ? "polymorphic" : "monomorphic";
			parts.push('{"const":$i,"key":${q(s.key)},"state":${q(state)},"own":$own,"proto":$proto,"found":[${found.join(",")}],"evictions":${s.polyEvictions}}');
		}
		var calls = [];
		if (b.callTargets != null) for (pc => t in b.callTargets) calls.push('{"pc":$pc,"callee":${t == Code.POLY_CALLEE ? q("polymorphic") : q(name(t))}}');
		return '[${parts.join(",")}],"calls":[${calls.join(",")}]';
	}

	static final FOUND = ["own", "getter", "field", "proto", "inherited-getter", "absent", "set", "field-set", "add", "setter"];

	// every function that was compiled, or that is in a root's code
	static function allCodes():Array<Code> {
		var seen = new haxe.ds.ObjectMap<Code, Bool>(), list = [];
		function walk(b:Code) {
			if (b == null || seen.exists(b)) return;
			seen.set(b, true);
			list.push(b);
			if (b.consts != null) for (c in b.consts) if (Std.isOfType(c, Code)) walk(c);
		}
		for (r in roots) walk(r);
		for (b in known.copy()) walk(b);
		return list;
	}

	public static function finish() {
		if (printCode != null) for (b in allCodes()) if (b.code != null && wants(b)) code(b, "bytecode", bytecode(b));
		if (printIc != null) for (b in allCodes()) if (b.code != null && wantsIc(b)) line('{"ev":"ic",${fnFields(b)},"tier":${q(tierOf(b))},"sites":${ics(b)}}');
		if (stats) line('{"ev":"stats",' + summary() + '}');
	}

	public static function tierOf(b:Code):String {
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (b.jitState == 5 && SlotsJit.hasMir(b)) return "mir";
		#end
		return switch b.jitState {
			case 5: "slots";
			case 1: "tier1a";
			case _: "interp";
		}
	}

	static function obj(m:Map<String, Int>):String
		return "{" + [for (k => v in m) q(k) + ":" + v].join(",") + "}";

	static function objF(m:Map<String, Float>):String
		return "{" + [for (k => v in m) q(k) + ":" + num(v)].join(",") + "}";

	public static function summary():String {
		var s = '"ms":${num(now() - t0)},"compiles":${obj(compiles)},"compileMs":${objF(compileMs)},"phaseMs":${objF(phaseMs)},"deopts":${obj(deopts)},"rejects":${obj(rejects)}';
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		s += ',"slots":{"compiled":${SlotsJit.compiledCount},"specialized":${SlotsJit.specializedCount},"polyIcs":${SlotsJit.polyIcCount}}';
		s += ',"mir":{"compiled":${MirJit.compiledCount},"inlined":${MirJit.inlinedCount},"runs":${MirJit.runCount},"bails":${MirJit.bailoutCount},"midBails":${MirJit.midBailoutCount},"leafBails":${SlotsJit.mirLeafBails()},"bytes":${MirJit.totalBytes}}';
		s += ',"osr":{"compiled":${Jit.osrCompiledCount},"entries":${Jit.osrEntryCount},"bails":${Jit.osrBailoutCount}}';
		s += ',"tier1a":{"compiled":${Jit.compiledCount},"bails":${Jit.bailoutCount}}';
		#end
		return s;
	}
}
