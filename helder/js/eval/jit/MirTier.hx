package helder.js.eval.jit;

import helder.js.eval.Def;
import helder.js.eval.Run.Frame;

#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
import helder.js.eval.jit.MirJit.MirCompiled;
import helder.js.eval.Run.Closure;
import hxmc.I64;

// A function's MirJit code where no baseline tier runs under it (x86-64: jitState 7, this its jitEntry). The
// interpreter gathers the feedback (its sites) for `calls` calls, then MirJit compiles it on the worker and its
// next calls enter that code at pc 0; a bail resumes in the interpreter. Code that bailed 8 times, or that a bail
// taught another guess, is dropped and compiled again after more calls, three times at most; a function MirJit
// rejects, or that dropped its code a fourth time, is interpreted (jitState -1). One MirJit rejects while a
// callee of it may yet be compiled is tried again after more calls (a leaf its code then calls directly).
// A short function without a loop is compiled for compiled callers only: a leaf they call directly, the
// interpreter's calls of it interpreted (jitState -2).
@:hxmc.unsafe(gc)
class MirTier {
	// Calls before a function is compiled, counted after Jit's threshold, and again after a drop
	public static var calls = 32;
	static inline var AGAIN = 16;
	// Bytecode words a function without a loop has at least
	public static var minLength = Std.parseInt(Sys.getEnv("HELDER_MIR_MIN") ?? "") ?? 12;
	static inline var MAX_BAILS = 8;
	static inline var MAX_RECOMPILES = 3;
	static inline var MAX_LEARNS = 8;
	static final MAX_WAITS = Std.parseInt(Sys.getEnv("HELDER_MIR_WAITS") ?? "") ?? 8;

	var mir:Null<MirCompiled> = null;
	var budget:Int;
	var pending = false;
	// (the times it waited for a callee's compile on its way, to call its code directly; the callers that wait for its
	// own)
	var waits = 0;
	var learns = 0;
	var waiters:Null<Array<Code>> = null;
	// (compiled code that calls this one through Haxe, as it had no code then: flipped when it has)
	var awaiting:Null<Array<MirCompiled>> = null;
	// (whether the interpreter enters its code: not a short one's, which only compiled callers call directly)
	final entered:Bool;

	function new(budget:Int, entered:Bool) {
		this.budget = budget;
		this.entered = entered;
	}

	// b counted by the interpreter to Jit's threshold: false where MirJit is not for it, nor for this machine
	public static function adopt(b:Code):Bool {
		if (!MirJit.enabled || JitMem.isArm64() || !JitMem.isAvailable()) return false;
		if (b.code == null) return false;
		// (a few ops without a loop cost less interpreted than run mode's entry: compiled for compiled callers only)
		b.jitEntry = new MirTier(calls, b.code.length >= minLength || helder.js.eval.SlowOps.codeHasLoop(b));
		b.jitState = 7;
		return true;
	}

	// f run at pc 0 by its code (MirJit.outIsNum/outNum/outVal its result), or false: the interpreter runs it.
	// Throws what the code threw.
	public static function run(f:Frame):Bool {
		var b = f.c.code;
		// (what landed may be f's own: MirJit said no, and it is interpreted from now on)
		if (MirJit.finished != MirJit.installed) {
			MirJit.poll(land);
			if (b.jitState != 7) return false;
		}
		var t:MirTier = cast b.jitEntry;
		var m = t.mir;
		if (m == null) {
			if (!t.pending && --t.budget <= 0) compile(b, t);
			return false;
		}
		if (!t.entered) return false;
		var ok = MirJit.run(m, f);
		// (dropped meanwhile, by a call in it: not again)
		if (t.mir == m && (m.bails >= MAX_BAILS || m.flipped)) drop(b, t);
		return ok;
	}

	// b's leaf code run in place of a call to it, without a Frame: its arguments (argc, at least as many as it takes)
	// from slot `at` on, self its this. MirJit.callLeaf's status (0 its number at `at`, 1 undefined, 2 null, more a
	// reference), or -1 where it has no leaf code or bailed: the call is then made as before.
	public static function callLeaf(b:Code, c:Closure, self:Dynamic, at:Int, argc:Int):I64 {
		var t:MirTier = cast b.jitEntry;
		var m = t.mir;
		if (m == null || !m.isLeaf || argc < b.argCount || at + (m.depth + 1) * 128 > Slots.LIMIT) return -1;
		var st = MirJit.callLeaf(m, Slots.refs.ptr(at), Slots.nums.ptr(at), Slots.tags.ptr(at), self, c.refs, b.consts);
		if (st >= 0) return st;
		// (the young space full where it allocated: the call made as before, the next taking the next)
		if (st == MirJit.YOUNG_FULL) return -1;
		m.bails++;
		MirJit.noteBail(m, b, st, at);
		if (m.bails >= MAX_BAILS || m.flipped) {
			// (a short one's code counted again by run, compiled again for its compiled callers)
			if (!t.entered) b.jitState = 7;
			drop(b, t);
		}
		return -1;
	}

	static function compile(b:Code, t:MirTier):Void {
		if (MirJit.async) {
			t.pending = MirJit.submit(b, new MirTierJob(b, t));
			if (!t.pending) rejected(b, t);
			return;
		}
		landed(b, t, MirJit.compile(b));
	}

	static function landed(b:Code, t:MirTier, m:Null<MirCompiled>):Void {
		if (m != null && t.awaiting != null) {
			for (w in t.awaiting) {
				w.flipped = true;
				w.forCallee = true;
			}
			t.awaiting = null;
		}
		if (m == null) rejected(b, t);
		// (a short one no compiled caller can call directly: nothing to keep)
		else if (!t.entered && !m.isLeaf) giveUp(b);
		else {
			t.mir = m;
			MirJit.publish(b, m);
			// (a short one's code only for compiled callers: the interpreter's calls without this tier's checks)
			if (!t.entered) b.jitState = -2;
		}
	}

	// (MirJit said no: again after more calls where a callee it calls may yet be compiled, a leaf it then calls
	// directly instead of through Haxe, three times at most; else interpreted)
	static function rejected(b:Code, t:MirTier):Void {
		// (a callee still compiling: tried again at the next call after it lands, not a try of its own)
		if (t.waits < MAX_WAITS && waitFor(b)) {
			t.waits++;
			t.budget = 1 << 30;
			return;
		}
		// (rejected for its calls out, which may be a loop's that had not run yet: its callees unseen, taken for Haxe's;
		// once more after more calls, as many more as its calls cost, whatever they cost then: the interpreter, which
		// runs it meanwhile, costs more than its calls do)
		if (b.mirRecompiles == 0 && MirJit.lastReject.indexOf(":calls=") >= 0) {
			b.mirRecompiles++;
			b.mirUngated = true;
			t.budget = calls * 8 * (MirJit.lastExcess < 16 ? MirJit.lastExcess : 16);
			return;
		}
		if (b.mirRecompiles >= MAX_RECOMPILES || !awaitsCallee(b)) {
			giveUp(b);
			return;
		}
		b.mirRecompiles++;
		t.budget = calls;
	}

	static function waitFor(b:Code):Bool {
		if (b.callTargets == null) return false;
		var any = false;
		for (c in b.callTargets) if (c != null && c != Code.POLY_CALLEE && c != b && c.jitState == 7) {
			var ct:MirTier = cast c.jitEntry;
			if (!ct.pending) continue;
			if (ct.waiters == null) ct.waiters = [];
			if (ct.waiters.indexOf(b) < 0) ct.waiters.push(b);
			any = true;
		}
		return any;
	}

	// (t's compile landed: those that wait for it compiled at their next call)
	static function wake(t:MirTier):Void {
		var ws = t.waiters;
		if (ws == null) return;
		t.waiters = null;
		for (w in ws) if (w.jitState == 7) {
			var wt:MirTier = cast w.jitEntry;
			if (wt.mir == null && !wt.pending) wt.budget = 1;
		}
	}

	static function awaitsCallee(b:Code):Bool {
		if (b.callTargets == null) return false;
		for (c in b.callTargets)
			if (c != null && c != Code.POLY_CALLEE && c != b && (c.jitState == 0 || c.jitState == 7 && mirOf(c) == null)) return true;
		return false;
	}

	// (MirJit said no, or gave up on it: interpreted from now on, its calls without this tier's checks)
	static function giveUp(b:Code):Void {
		MirJit.publish(b, null);
		b.jitEntry = null;
		b.jitState = -1;
	}

	// f at the header of a loop the interpreter turned Jit.osrThreshold times, sp its stack: 1 where MirJit's code
	// for the loop ran f to its end (MirJit.outIsNum/outNum/outVal its result), 0 where the interpreter goes on at
	// f.pc (2 where the code bailed before any effect), -1 where MirJit is not for the loop (Jit's tiers then). Compiled on the worker while the interpreter
	// goes on; code that bailed 8 times, or taught another guess, compiled again, three times at most.
	public static function osr(f:Frame, pc:Int, sp:Int):Int {
		if (!MirJit.enabled || JitMem.isArm64() || !JitMem.isAvailable()) return -1;
		var b = f.c.code;
		if (MirJit.finished != MirJit.installed) MirJit.poll(land);
		// (one code for all its loops, entered at the header the interpreter is at: a guess one learns the next compile
		// takes for every loop)
		var o:MirOsr = b.mirOsr;
		if (o == null) {
			b.mirOsr = o = new MirOsr(b, MirJit.OSR_ALL);
			compileOsr(o);
		}
		if (o.dead) return -1;
		var m = o.mir;
		if (m == null) return 0;
		if (sp != f.stackBase || m.osrPcs.indexOf(pc) < 0) return -1;
		// (a bail mid-way runs the rest in the interpreter, which comes back here at the loop's next turn: not into
		// the code that bailed, once it is to be compiled again)
		if (m.bails >= MAX_BAILS || m.flipped) {
			retire(o);
			return 0;
		}
		var ran = MirJit.run(m, f, pc);
		if (o.mir == m && (m.bails >= MAX_BAILS || m.flipped)) retire(o);
		return ran ? 1 : 2;
	}

	static function retire(o:MirOsr):Void {
		var own = o.mir == null || !o.mir.forCallee || o.mir.bails > 0;
		// (code that taught another guess: one of MAX_LEARNS, as a drop's)
		var learned = o.mir != null && o.mir.flipped && o.learns < MAX_LEARNS;
		o.mir = null;
		if (learned) o.learns++;
		if (!own || learned) compileOsr(o);
		else if (o.recompiles++ >= MAX_RECOMPILES) o.dead = true;
		else compileOsr(o);
	}

	static function compileOsr(o:MirOsr):Void {
		if (MirJit.async) {
			o.pending = MirJit.submit(o.code, o, o.pc);
			if (!o.pending) o.dead = true;
			return;
		}
		o.mir = MirJit.compile(o.code, o.pc);
		if (o.mir == null) o.dead = true;
		else Jit.osrCompiledCount++;
	}

	// (MirJit's one queue of finished jobs: SlotsJit's to SlotsJit)
	public static function land(owner:Dynamic, m:Null<MirCompiled>):Void {
		if (!Std.isOfType(owner, MirOsr) && !Std.isOfType(owner, MirTierJob)) {
			SlotsJit.landMirOf(owner, m);
			return;
		}
		if (Std.isOfType(owner, MirOsr)) {
			var o:MirOsr = owner;
			o.pending = false;
			o.mir = m;
			if (m == null) o.dead = true;
			else Jit.osrCompiledCount++;
			return;
		}
		var job:MirTierJob = owner;
		var t = job.tier;
		t.pending = false;
		wake(t);
		// (a function dropped meanwhile: no longer this one's)
		if (job.code.jitEntry != t) return;
		landed(job.code, t, m);
	}

	static function drop(b:Code, t:MirTier):Void {
		if (t.mir == null) return;
		if (JitTrace.on()) JitTrace.drop(b, "mir", t.mir.forCallee && t.mir.bails == 0 ? "callee" : t.mir.flipped ? "feedback" : "8 bails");
		var own = !t.mir.forCallee || t.mir.bails > 0;
		// (a drop that taught it another guess: one of MAX_LEARNS, as each makes the next code bail less)
		var learned = t.mir.flipped && t.learns < MAX_LEARNS;
		t.mir = null;
		MirJit.publish(b, null);
		if (!own || learned) {
			if (own) t.learns++;
			t.budget = AGAIN;
			return;
		}
		if (b.mirRecompiles >= MAX_RECOMPILES) {
			giveUp(b);
			return;
		}
		b.mirRecompiles++;
		t.budget = AGAIN;
	}

	// Waits for the worker and installs what it made (tests).
	public static function landAll():Void {
		MirJit.flush(land);
	}

	// b's MIR code, compiled now where it has none (tests): whether it has it.
	// b's MIR, where it has some (a caller's direct call to it)
	public static inline function mirOf(b:Code):Null<MirCompiled> return (cast b.jitEntry : MirTier).mir;

	// (m, b's code that compiled code calls directly, bailed: at its limit, or taught another guess, dropped as run drops
	// it; its callers call what b has next)
	public static function calleeBailed(b:Code, m:MirCompiled):Void {
		if (m.bails < MAX_BAILS && !m.flipped) return;
		if ((b.jitState == 7 || b.jitState == -2) && mirOf(b) == m) {
			// (a short one's code counted again by run, compiled again for its compiled callers)
			b.jitState = 7;
			drop(b, cast b.jitEntry);
		}
	}

	// (comp, compiled code that calls these through Haxe as they had no code yet: flipped once one of them has, to
	// call it directly; at once where one already has)
	public static function awaitCallees(comp:MirCompiled, callees:Array<Code>):Void {
		for (c in callees) if (c.jitState == 7) {
			var t:MirTier = cast c.jitEntry;
			if (t.mir != null) {
				comp.flipped = true;
				comp.forCallee = true;
				return;
			}
			if (t.awaiting == null) t.awaiting = [];
			t.awaiting.push(comp);
		}
	}

	public static function tierUp(b:Code):Bool {
		if (b.jitState != 7 && !adopt(b)) return false;
		var t:MirTier = cast b.jitEntry;
		landAll();
		if (t.mir == null) {
			t.mir = MirJit.compile(b);
			MirJit.publish(b, t.mir);
		}
		return t.mir != null;
	}
}

// A function's loops' entry into MirJit's code (Code.mirOsr)
private class MirOsr {
	public final code:Code;
	public final pc:Int;
	public var mir:Null<MirCompiled> = null;
	public var pending = false;
	// (MirJit rejected it, or gave up: Jit's tiers then)
	public var dead = false;
	public var recompiles = 0;
	public var learns = 0;

	public function new(code:Code, pc:Int) {
		this.code = code;
		this.pc = pc;
	}
}

private class MirTierJob {
	public final code:Code;
	public final tier:MirTier;

	public function new(code:Code, tier:MirTier) {
		this.code = code;
		this.tier = tier;
	}
}
#else
class MirTier {
	public static inline function adopt(b:Code):Bool return false;
	public static inline function run(f:Frame):Bool return false;
	public static inline function landAll():Void {}
	public static inline function tierUp(b:Code):Bool return false;
	public static inline function mirOf(b:Code):Dynamic return null;
	public static inline function calleeBailed(b:Code, m:Dynamic):Void {}
	public static inline function osr(f:Frame, pc:Int, sp:Int):Int return -1;
	public static inline function land(owner:Dynamic, m:Dynamic):Void {}
	#if (target.name == "hxmc")
	public static inline function callLeaf(b:Code, c:Dynamic, self:Dynamic, at:Int, argc:Int):hxmc.I64 return -1;
	#end
}
#end
