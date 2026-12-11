package helder.js.eval.jit;

import helder.js.eval.Def;
import helder.js.eval.Run.Frame;

#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
import helder.js.eval.jit.MirJit.MirCompiled;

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

	var mir:Null<MirCompiled> = null;
	var budget:Int;
	var pending = false;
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
		b.jitEntry = new MirTier(calls, b.code.length >= minLength || SlotsJit.codeHasLoop(b));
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
		if (m.bails >= MAX_BAILS || m.flipped) drop(b, t);
		return ok;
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
		if (m == null) rejected(b, t);
		// (a short one no compiled caller can call directly: nothing to keep)
		else if (!t.entered && !m.isLeaf) giveUp(b);
		else {
			t.mir = m;
			// (a short one's code only for compiled callers: the interpreter's calls without this tier's checks)
			if (!t.entered) b.jitState = -2;
		}
	}

	// (MirJit said no: again after more calls where a callee it calls may yet be compiled, a leaf it then calls
	// directly instead of through Haxe, three times at most; else interpreted)
	static function rejected(b:Code, t:MirTier):Void {
		if (b.mirRecompiles >= MAX_RECOMPILES || !awaitsCallee(b)) {
			giveUp(b);
			return;
		}
		b.mirRecompiles++;
		t.budget = calls;
	}

	static function awaitsCallee(b:Code):Bool {
		if (b.callTargets == null) return false;
		for (c in b.callTargets)
			if (c != null && c != Code.POLY_CALLEE && c != b && (c.jitState == 0 || c.jitState == 7 && mirOf(c) == null)) return true;
		return false;
	}

	// (MirJit said no, or gave up on it: interpreted from now on, its calls without this tier's checks)
	static function giveUp(b:Code):Void {
		b.jitEntry = null;
		b.jitState = -1;
	}

	static function land(owner:Dynamic, m:Null<MirCompiled>):Void {
		var job:MirTierJob = owner;
		var t = job.tier;
		t.pending = false;
		// (a function dropped meanwhile: no longer this one's)
		if (job.code.jitEntry != t) return;
		landed(job.code, t, m);
	}

	static function drop(b:Code, t:MirTier):Void {
		if (JitTrace.on()) JitTrace.drop(b, "mir", t.mir.flipped ? "feedback" : "8 bails");
		t.mir = null;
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

	public static function tierUp(b:Code):Bool {
		if (b.jitState != 7 && !adopt(b)) return false;
		var t:MirTier = cast b.jitEntry;
		landAll();
		if (t.mir == null) t.mir = MirJit.compile(b);
		return t.mir != null;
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
}
#end
