package helder.js.eval.jit;

import helder.js.eval.Def;
import helder.js.eval.Run;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import hxmc.unsafe.Ptr;

// (a loop's entry into SlotsJit's code: entry nil where it has none)
private class OsrEntry {
	public final entry:Ptr;
	public final height:Int;

	public function new(entry:Ptr, height:Int) {
		this.entry = entry;
		this.height = height;
	}
}

// Which tier a function runs in. The interpreter counts its calls, and its loops' turns, then hands it to
// SlotsJit (arm64) or to MirTier (x86-64, MirJit alone). jitState: 0 counted, 5 SlotsJit, 6 SlotsJit after
// more calls, 7 MirTier, -1 interpreted, -2 MirTier's leaf for compiled callers only.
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

	// (a function SlotsJit compiled before, its page loaded again: compiled at its second call)
	static function reuse(b:Code):Bool {
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (!SlotsJit.enabled) return false;
		var known = SlotsJit.compiledBefore(b);
		if (known == null) return false;
		b.jitEntry = known;
		b.jitState = 5;
		return true;
		#else
		return false;
		#end
	}

	// b about to be called: counted toward its tier, and handed to it once hot
	public static function tryCompile(b:Code):Void {
		if (!enabled) return;
		var state = b.jitState;
		if (state == 0) {
			b.jitHits++;
			if (b.jitHits == 1 && threshold <= SlotsJit.threshold && reuse(b)) return;
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (MirJit.enabled && SlotsJit.enabled && b.osrEntries != null && b.jitHits >= 2 && threshold <= SlotsJit.threshold) {
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
					return;
				}
			}
			#end
			if (b.jitHits < threshold) return;
			#if (!hxmc.target || hxmc.target == "macos-arm64")
			if (SlotsJit.enabled) {
				if (b.jitHits < SlotsJit.threshold) {
					b.jitState = 6;
					return;
				}
				var sj = SlotsJit.compile(b);
				if (sj != null) {
					b.jitEntry = sj;
					b.jitState = 5;
					return;
				}
			}
			#end
			if (MirTier.adopt(b)) return;
			b.jitState = -1;
		} else if (state == 6) {
			slotsAgain(b);
		}
	}

	// b called by the interpreter: counted toward its tier, and handed to it once hot
	public static function hit(b:Code):Void {
		if (!enabled) return;
		var state = b.jitState;
		if (state == 6) {
			slotsAgain(b);
			return;
		}
		if (state != 0) return;
		b.jitHits++;
		if (b.jitHits == 1 && threshold <= SlotsJit.threshold && reuse(b)) return;
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (MirJit.enabled && SlotsJit.enabled && b.osrEntries != null && b.jitHits >= 2 && threshold <= SlotsJit.threshold) {
			var sj = SlotsJit.compile(b);
			if (sj != null) {
				b.jitEntry = sj;
				b.jitState = 5;
				return;
			}
		}
		#end
		if (b.jitHits < threshold) return;
		// (MirJit's where it runs alone (x86-64))
		if (MirTier.adopt(b)) return;
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (SlotsJit.enabled) {
			if (b.jitHits < SlotsJit.threshold) {
				b.jitState = 6;
				return;
			}
			var sj = SlotsJit.compile(b);
			if (sj != null) {
				b.jitEntry = sj;
				b.jitState = 5;
				return;
			}
		}
		#end
		if (!MirTier.adopt(b)) b.jitState = -1;
	}

	// (jitState 6: SlotsJit's once its calls reach SlotsJit's threshold)
	static function slotsAgain(b:Code):Void {
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (!SlotsJit.enabled) {
			b.jitState = -1;
			return;
		}
		b.jitHits++;
		if (b.jitHits < SlotsJit.threshold) return;
		var sj = SlotsJit.compile(b);
		if (sj != null) {
			b.jitEntry = sj;
			b.jitState = 5;
		} else {
			b.jitState = -1;
		}
		#else
		b.jitState = -1;
		#end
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
		// (MirJit's where it runs alone (x86-64); while its code is compiled, or bailed, osrAgain more turns)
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
		#if (!hxmc.target || hxmc.target == "macos-arm64")
		if (SlotsJit.enabled) {
			var map:Map<Int, OsrEntry> = cast b.osrEntries;
			if (map == null) {
				map = new Map<Int, OsrEntry>();
				b.osrEntries = map;
			}
			var slot = map.get(entryPc);
			if (slot == null) {
				slot = new OsrEntry(Ptr.nil(), 0);
				var comp:helder.js.eval.jit.SlotsJit.SlotsCompiled = b.jitState == 5 ? cast b.jitEntry : null;
				if (comp == null && (b.jitState == 0 || b.jitState == 6 || b.jitState == -1)) {
					comp = SlotsJit.compile(b);
					if (comp != null) {
						b.jitEntry = comp;
						b.jitState = 5;
					}
				}
				if (comp != null) {
					var osrEntry:Ptr = comp.findOsr(entryPc);
					if (!osrEntry.isNull()) {
						osrCompiledCount++;
						if (JitTrace.on()) JitTrace.osr(b, entryPc);
						slot = new OsrEntry(osrEntry, comp.osrHeight(entryPc));
					}
				}
				map.set(entryPc, slot);
			}
			if (!slot.entry.isNull()) {
				if (sp != f.stackBase + slot.height) {
					b.osrHits = osrThreshold - osrAgain;
					return 0;
				}
				osrEntryCount++;
				if (SlotsJit.runAt(f, slot.entry)) {
					outIsNum = SlotsJit.outIsNum;
					outNum = SlotsJit.outNum;
					outVal = SlotsJit.outVal;
					return 1;
				}
				b.osrHits = osrThreshold - osrAgain;
				return 0;
			}
		}
		#end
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

	public static inline function tryCompile(b:Code):Void {}

	public static inline function hit(b:Code):Void {}

	public static inline function tryOsr(f:Frame, entryPc:Int, sp:Int):Int
		return 0;
}
#end
