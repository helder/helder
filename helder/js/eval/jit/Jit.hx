package helder.js.eval.jit;

import helder.js.eval.Def;
import helder.js.eval.Run;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
// Which tier a function runs in. The interpreter counts its calls, and its loops' turns, then hands it to
// MirTier (MirJit). jitState: 0 counted, 7 MirTier, -1 interpreted, -2 MirTier's leaf for compiled callers only.
@:hxmc.unsafe(gc)
@:allow(helder.js.eval.jit.MirTier)
class Jit {
	public static var enabled = true;
	// Number of calls before attempting tier-up compilation.
	public static var threshold = 8;
	// Backward branches before a loop is compiled and entered (OSR): a cold loop's few hundred turns cost less in the
	// interpreter than its compile does. Once its code is there, osrAgain more turns enter it again.
	public static var osrThreshold = 300;
	static inline var osrAgain = 32;
	public static var osrCompiledCount(default, null) = 0;
	public static var osrEntryCount(default, null) = 0;

	// (a loop's run to its function's end: its result)
	public static var outVal:Dynamic = null;
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;

	// b about to be called (jitState 0): counted toward its tier, and handed to it once hot
	public static function hit(b:Code):Void {
		if (!enabled || b.jitState != 0) return;
		if (++b.jitHits < threshold) return;
		if (!MirTier.adopt(b)) b.jitState = -1;
	}

	// Attempt OSR entry at loop header `entryPc` with current interpreter frame `f` and stack pointer `sp`.
	// Returns:
	//   0 = not taken (continue interpreting at entryPc)
	//   1 = function returned (value in outIsNum / outNum / outVal)
	//   2 = clean deopt back to interpreter (f.pc, f.sp, and locals/stack already synced)
	// Throws on uncaught JS exception (locals/stack already synced for Run.exec try/catch).
	public static function tryOsr(f:Frame, entryPc:Int, sp:Int):Int {
		if (!enabled || !JitMem.isAvailable()) return 0;
		var b = f.c.code;
		if (b.funcKind != FuncKind.NORMAL || b.needArgs || b.isClassConstructor || b.isDerivedClassConstructor) {
			b.osrState = -1;
			return 0;
		}
		// (while its code is compiled, or bailed, osrAgain more turns)
		var mir = MirTier.osr(f, entryPc, sp);
		if (mir >= 0) {
			if (mir > 0) osrEntryCount++;
			if (mir != 1) b.osrHits = osrThreshold - osrAgain;
			else {
				outIsNum = MirJit.outIsNum;
				outNum = MirJit.outNum;
				outVal = MirJit.outVal;
			}
			return mir;
		}
		b.osrHits = 0;
		return 0;
	}
}
#else
class Jit {
	public static var enabled = false;
	public static var threshold = 8;
	public static var osrThreshold = 32;
	public static var osrCompiledCount(default, null) = 0;
	public static var osrEntryCount(default, null) = 0;
	public static var outVal:Dynamic = null;
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;

	public static inline function hit(b:Code):Void {}

	public static inline function tryOsr(f:Frame, entryPc:Int, sp:Int):Int
		return 0;
}
#end
