package helder.js.wasm;

import haxe.ds.Vector;
import helder.js.wasm.WasmTypes.WasmFunc;
import helder.js.wasm.WasmTypes.WasmInstance;
import helder.js.wasm.WasmTypes.WasmModule;
import hxmc.I64;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import helder.js.eval.jit.Arm64;
import helder.js.eval.jit.JitMem;
import helder.js.eval.jit.JitMem.JitCall;
import helder.js.eval.jit.X64;
import hxmc.unsafe.BytesPtr;
import hxmc.unsafe.Ptr;

@:hxmc.unsafe
class WasmJitCode {
	public final entry:Ptr;
	public final consts:Ptr;
	public final maxSlots:Int;

	public function new(entry:Ptr, consts:Ptr, maxSlots:Int) {
		this.entry = entry;
		this.consts = consts;
		this.maxSlots = maxSlots;
	}
}

// Stage 2 single-pass ARM64 and x86_64 Baseline JIT for Helder's WebAssembly runtime.
// Compiles validated flat-slot WasmIr streams into strict W^X native code via JitMem,
// reusing Arm64, X64, JitMem, and JitCall.call4.
//
// Calling convention:
//   int64_t fn(int64_t* slots, uint8_t* memBase, int64_t memLen, int64_t* consts)
// Return value:
//    0 = normal completion (results written to slots[0..ir.resultCount-1])
//   -1 = unreachable
//   -2 = integer divide by zero
//   -3 = integer overflow
//   -4 = out of bounds memory access
//   -5 = invalid conversion to integer
@:hxmc.unsafe(gc)
class WasmJit {
	public static var enabled:Bool = true;
	public static var compiledCount(default, null):Int = 0;

	static inline var MAX_OPS = 8192;
	static inline var MAX_SLOTS = 4095;
	static inline var MAX_CONSTS = 4095;
	static inline var I32_MIN:Int = -2147483648;

	// Off-heap scratch frame slots buffer (grown on demand, never moved by GC).
	static var scratchSlots:Ptr = Ptr.nil();
	static var scratchCap:Int = 0;

	// Extra x86_64 signed Jcc / SETcc / CMOVcc condition codes.
	static inline var CC_L = 0xC;
	static inline var CC_GE = 0xD;
	static inline var CC_LE = 0xE;
	static inline var CC_G = 0xF;

	static inline function isWin64():Bool {
		return hxmc.Platform.os() == 2;
	}

	static function ensureScratch(minSlots:Int):Bool {
		var need = minSlots < 64 ? 64 : minSlots;
		if (!scratchSlots.isNull() && scratchCap >= need) return true;
		var nextCap = scratchCap > 0 ? scratchCap : 64;
		while (nextCap < need) nextCap <<= 1;
		var buf = JitMem.allocOffHeap(nextCap * 8);
		if (buf.isNull()) return false;
		if (!scratchSlots.isNull()) JitMem.freeOffHeap(scratchSlots);
		scratchSlots = buf;
		scratchCap = nextCap;
		return true;
	}

	public static function tryCompile(mod:WasmModule, fn:WasmFunc, ir:WasmIr):Null<WasmJitCode> {
		if (!enabled || !JitMem.isAvailable()) return null;
		if (ir == null || ir.hasRefs || ir.hasCalls || ir.hasGlobals || ir.hasMemGrow || ir.hasSimd) {
			fn.jitFailed = true;
			return null;
		}
		if (ir.opCount <= 0 || ir.opCount > MAX_OPS || ir.maxSlots < 0 || ir.maxSlots > MAX_SLOTS) {
			fn.jitFailed = true;
			return null;
		}
		if (fn.paramCount > ir.maxSlots || ir.localCount > ir.maxSlots || ir.resultCount > ir.maxSlots) {
			fn.jitFailed = true;
			return null;
		}

		var nI64 = ir.i64Consts != null ? ir.i64Consts.length : 0;
		var nF64 = ir.f64Consts != null ? ir.f64Consts.length : 0;
		var nMem = ir.memOffsets != null ? ir.memOffsets.length : 0;
		var totalConsts = nI64 + nF64 + nMem;
		if (totalConsts > MAX_CONSTS) {
			fn.jitFailed = true;
			return null;
		}

		var constBuf = JitMem.allocOffHeap((totalConsts > 0 ? totalConsts : 1) * 8);
		if (constBuf.isNull()) {
			fn.jitFailed = true;
			return null;
		}
		var constI:Ptr<I64> = constBuf.raw();
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nI64) constI[i] = ir.i64Consts[i];
		for (i in 0...nF64) constF[nI64 + i] = ir.f64Consts[i];
		for (i in 0...nMem) constI[nI64 + nF64 + i] = ir.memOffsets[i];

		var entry:Ptr = Ptr.nil();
		if (JitMem.isX64()) {
			var bytes = emitX64(ir, nI64, nI64 + nF64);
			if (bytes == null) {
				JitMem.freeOffHeap(constBuf);
				fn.jitFailed = true;
				return null;
			}
			entry = JitMem.emitBytes(bytes);
		} else if (JitMem.isArm64()) {
			var words = emitArm64(ir, nI64, nI64 + nF64);
			if (words == null) {
				JitMem.freeOffHeap(constBuf);
				fn.jitFailed = true;
				return null;
			}
			entry = JitMem.emitWords(words);
		} else {
			JitMem.freeOffHeap(constBuf);
			fn.jitFailed = true;
			return null;
		}

		if (entry.isNull()) {
			JitMem.freeOffHeap(constBuf);
			fn.jitFailed = true;
			return null;
		}
		compiledCount++;
		var res = new WasmJitCode(entry, constBuf, ir.maxSlots);
		fn.jitCode = res;
		return res;
	}

	public static function invoke(code:WasmJitCode, inst:WasmInstance, fn:WasmFunc, ir:WasmIr, slots:Vector<I64>):Int {
		if (!ensureScratch(code.maxSlots > 0 ? code.maxSlots : 1)) return -1;
		var sPtr:Ptr<I64> = scratchSlots.raw();
		var paramCount = fn.paramCount;
		var localCount = ir.localCount;
		for (i in 0...paramCount) sPtr[i] = slots[i];
		for (i in paramCount...localCount) sPtr[i] = (0 : I64);

		var memBase = Ptr.nil();
		var memLen:I64 = (0 : I64);
		if (inst != null && inst.memories.length > 0) {
			var mem = inst.memories[0];
			if (mem != null && mem.data != null && mem.data.length > 0) {
				memBase = BytesPtr.of(mem.data, 0, mem.data.length);
				memLen = (mem.data.length : I64);
			}
		}

		var status:I64 = JitCall.call4(code.entry, scratchSlots, memBase, Ptr.ofI64(memLen), code.consts);
		if (status == (0 : I64)) {
			for (i in 0...ir.resultCount) slots[i] = sPtr[i];
		}
		return status.toInt();
	}

	// =========================================================================
	// ARM64 (AArch64) Single-Pass Baseline Backend
	// =========================================================================

	static inline var A_SLOTS = Arm64.X19;
	static inline var A_MEM_BASE = Arm64.X20;
	static inline var A_MEM_LEN = Arm64.X21;
	static inline var A_CONSTS = Arm64.X22;

	// Extra ARM64 instruction encoders (validated against ARMv8-A manual)
	static inline function aMovW(a:Arm64, rd:Int, rm:Int):Void
		a.emit(0x2A0003E0 | ((rm & 31) << 16) | (rd & 31));

	static inline function aAddW(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x0B000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aSubW(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x4B000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aMulW(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x1B007C00 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aSdivW(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x1AC00C00 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aUdivW(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x1AC00800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aMsubW(a:Arm64, rd:Int, rn:Int, rm:Int, ra:Int):Void
		a.emit(0x1B008000 | ((rm & 31) << 16) | ((ra & 31) << 10) | ((rn & 31) << 5) | (rd & 31));

	static inline function aAddWImm(a:Arm64, rd:Int, rn:Int, imm12:Int):Void
		a.emit(0x11000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));

	static inline function aSubWImm(a:Arm64, rd:Int, rn:Int, imm12:Int):Void
		a.emit(0x51000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));

	static inline function aSxtbW(a:Arm64, rd:Int, rn:Int):Void
		a.emit(0x13001C00 | ((rn & 31) << 5) | (rd & 31));

	static inline function aSxthW(a:Arm64, rd:Int, rn:Int):Void
		a.emit(0x13003C00 | ((rn & 31) << 5) | (rd & 31));

	static inline function aSxtwX(a:Arm64, rd:Int, rn:Int):Void
		a.emit(0x93407C00 | ((rn & 31) << 5) | (rd & 31));

	static inline function aSubX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0xCB000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aMulX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x9B007C00 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aAndX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x8A000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aOrrX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0xAA000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aLslvX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x9AC02000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aAsrvX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x9AC02800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aLsrvX(a:Arm64, rd:Int, rn:Int, rm:Int):Void
		a.emit(0x9AC02400 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aLsrXImm(a:Arm64, rd:Int, rn:Int, imm:Int):Void
		a.emit(0xD340FC00 | ((imm & 63) << 16) | ((rn & 31) << 5) | (rd & 31));

	static inline function aCselX(a:Arm64, rd:Int, rn:Int, rm:Int, cond:Int):Void
		a.emit(0x9A800000 | ((rm & 31) << 16) | ((cond & 15) << 12) | ((rn & 31) << 5) | (rd & 31));

	// Unscaled register-indexed memory ops: [Xn, Xm] (LSL #0)
	static inline function aLdrsbWIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x38E06800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrsbXIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x38A06800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrhIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x78606800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrshWIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x78E06800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrshXIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x78A06800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrWIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0xB8606800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrswIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0xB8A06800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aLdrXByteIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0xF8606800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aStrhIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0x78206800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aStrWIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0xB8206800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	static inline function aStrXByteIdx(a:Arm64, rt:Int, rn:Int, rm:Int):Void
		a.emit(0xF8206800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));

	// Extra FP instructions (f64 sqrt + f32 single-precision)
	static inline function aFsqrtD(a:Arm64, dd:Int, dn:Int):Void
		a.emit(0x1E61C000 | ((dn & 31) << 5) | (dd & 31));

	static inline function aFmovSFromW(a:Arm64, sd:Int, rn:Int):Void
		a.emit(0x1E270000 | ((rn & 31) << 5) | (sd & 31));

	static inline function aFmovWFromS(a:Arm64, rd:Int, sn:Int):Void
		a.emit(0x1E260000 | ((sn & 31) << 5) | (rd & 31));

	static inline function aFaddS(a:Arm64, sd:Int, sn:Int, sm:Int):Void
		a.emit(0x1E202800 | ((sm & 31) << 16) | ((sn & 31) << 5) | (sd & 31));

	static inline function aFsubS(a:Arm64, sd:Int, sn:Int, sm:Int):Void
		a.emit(0x1E203800 | ((sm & 31) << 16) | ((sn & 31) << 5) | (sd & 31));

	static inline function aFmulS(a:Arm64, sd:Int, sn:Int, sm:Int):Void
		a.emit(0x1E200800 | ((sm & 31) << 16) | ((sn & 31) << 5) | (sd & 31));

	static inline function aFdivS(a:Arm64, sd:Int, sn:Int, sm:Int):Void
		a.emit(0x1E201800 | ((sm & 31) << 16) | ((sn & 31) << 5) | (sd & 31));

	static inline function aFnegS(a:Arm64, sd:Int, sn:Int):Void
		a.emit(0x1E214000 | ((sn & 31) << 5) | (sd & 31));

	static inline function aFabsS(a:Arm64, sd:Int, sn:Int):Void
		a.emit(0x1E20C000 | ((sn & 31) << 5) | (sd & 31));

	static inline function aFsqrtS(a:Arm64, sd:Int, sn:Int):Void
		a.emit(0x1E21C000 | ((sn & 31) << 5) | (sd & 31));

	static inline function aFcmpS(a:Arm64, sn:Int, sm:Int):Void
		a.emit(0x1E202000 | ((sm & 31) << 16) | ((sn & 31) << 5));

	// Computes effective byte address into X9 and checks (uint64(uint32(addr)) + offset + width) <= memLen.
	static function emitArm64AddrCheck(a:Arm64, ir:WasmIr, addrSlot:Int, memArgIdx:Int, memConstBase:Int, width:Int, lblOob:Int):Bool {
		if (memArgIdx < 0 || ir.memOffsets == null || memArgIdx >= ir.memOffsets.length) return false;
		a.ldrX(Arm64.X9, A_SLOTS, addrSlot);
		aMovW(a, Arm64.X9, Arm64.X9); // zero-extend low 32 bits
		var off = ir.memOffsets[memArgIdx];
		if (off != (0 : I64)) {
			a.ldrX(Arm64.X10, A_CONSTS, memConstBase + memArgIdx);
			a.addX(Arm64.X9, Arm64.X9, Arm64.X10);
		}
		a.addXImm(Arm64.X10, Arm64.X9, width);
		a.cmpX(Arm64.X10, A_MEM_LEN);
		a.bCond(Arm64.COND_HI, lblOob);
		return true;
	}

	static function emitArm64(ir:WasmIr, f64ConstBase:Int, memConstBase:Int):Null<Array<Int>> {
		var a = new Arm64();
		var opCount = ir.opCount;
		var code = ir.code;

		var labels = new Vector<Int>(opCount + 1);
		for (i in 0...opCount + 1) labels[i] = a.newLabel();
		var lblRet = a.newLabel();
		var lblTrapUnreach = a.newLabel();
		var lblTrapDivZero = a.newLabel();
		var lblTrapIntOvfl = a.newLabel();
		var lblTrapOob = a.newLabel();
		var lblTrapInvalid = a.newLabel();

		// Prologue: save X29, X30, X19..X22 (48 bytes, 16-byte aligned)
		a.stpPre(Arm64.X29, Arm64.X30, -48);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.movX(A_SLOTS, Arm64.X0);
		a.movX(A_MEM_BASE, Arm64.X1);
		a.movX(A_MEM_LEN, Arm64.X2);
		a.movX(A_CONSTS, Arm64.X3);

		for (pc in 0...opCount) {
			a.bind(labels[pc]);
			var base = pc << 2;
			var op = code[base];
			var dst = code[base + 1];
			var argA = code[base + 2];
			var argB = code[base + 3];

			switch op {
				case WasmIr.OP_NOP:
					// nothing

				case WasmIr.OP_UNREACHABLE:
					a.b(lblTrapUnreach);

				case WasmIr.OP_JMP:
					if (argA < 0 || argA > opCount) return null;
					a.b(labels[argA]);

				case WasmIr.OP_BR_IF:
					if (argA < 0 || argA > opCount) return null;
					a.ldrX(Arm64.X9, A_SLOTS, dst);
					a.cbnzW(Arm64.X9, labels[argA]);

				case WasmIr.OP_BR_IF_Z:
					if (argA < 0 || argA > opCount) return null;
					a.ldrX(Arm64.X9, A_SLOTS, dst);
					a.cbzW(Arm64.X9, labels[argA]);

				case WasmIr.OP_RETURN:
					var count = argA;
					if (dst != 0) {
						for (i in 0...count) {
							a.ldrX(Arm64.X9, A_SLOTS, dst + i);
							a.strX(Arm64.X9, A_SLOTS, i);
						}
					}
					a.movImm32(Arm64.X0, 0);
					a.b(lblRet);

				case WasmIr.OP_MOV:
					if (dst != argA) {
						a.ldrX(Arm64.X9, A_SLOTS, argA);
						a.strX(Arm64.X9, A_SLOTS, dst);
					}

				case WasmIr.OP_MOV_RANGE:
					var count = argB;
					if (dst != argA && count > 0) {
						if (dst < argA) {
							for (i in 0...count) {
								a.ldrX(Arm64.X9, A_SLOTS, argA + i);
								a.strX(Arm64.X9, A_SLOTS, dst + i);
							}
						} else {
							var i = count - 1;
							while (i >= 0) {
								a.ldrX(Arm64.X9, A_SLOTS, argA + i);
								a.strX(Arm64.X9, A_SLOTS, dst + i);
								i--;
							}
						}
					}

				case WasmIr.OP_SELECT:
					var v1Slot = argA >>> 16;
					var v2Slot = argA & 0xFFFF;
					a.ldrX(Arm64.X9, A_SLOTS, v1Slot);
					a.ldrX(Arm64.X10, A_SLOTS, v2Slot);
					a.ldrX(Arm64.X11, A_SLOTS, argB);
					a.cmpWImm(Arm64.X11, 0);
					aCselX(a, Arm64.X9, Arm64.X9, Arm64.X10, Arm64.COND_NE);
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- Constants ----
				case WasmIr.OP_I32_CONST | WasmIr.OP_F32_CONST:
					a.movImm32(Arm64.X9, argA);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_CONST:
					a.ldrX(Arm64.X9, A_CONSTS, argA);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_F64_CONST:
					a.ldrX(Arm64.X9, A_CONSTS, f64ConstBase + argA);
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- i32 arithmetic / bitwise / compare / immediate ----
				case WasmIr.OP_I32_ADD:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aAddW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_SUB:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aSubW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_MUL:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aMulW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_DIV_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cbzW(Arm64.X10, lblTrapDivZero);
					var divOk = a.newLabel();
					a.movImm32(Arm64.X11, I32_MIN);
					a.cmpW(Arm64.X9, Arm64.X11);
					a.bCond(Arm64.COND_NE, divOk);
					a.movImm32(Arm64.X11, -1);
					a.cmpW(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_EQ, lblTrapIntOvfl);
					a.bind(divOk);
					aSdivW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_DIV_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cbzW(Arm64.X10, lblTrapDivZero);
					aUdivW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_REM_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cbzW(Arm64.X10, lblTrapDivZero);
					aSdivW(a, Arm64.X11, Arm64.X9, Arm64.X10);
					aMsubW(a, Arm64.X9, Arm64.X11, Arm64.X10, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_REM_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cbzW(Arm64.X10, lblTrapDivZero);
					aUdivW(a, Arm64.X11, Arm64.X9, Arm64.X10);
					aMsubW(a, Arm64.X9, Arm64.X11, Arm64.X10, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_AND:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_OR:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.orrW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_XOR:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.eorW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_SHL:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.lslvW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_SHR_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.asrvW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_SHR_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.lsrvW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_EQZ:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.cmpWImm(Arm64.X9, 0);
					a.csetW(Arm64.X9, Arm64.COND_EQ);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_EQ | WasmIr.OP_I32_NE | WasmIr.OP_I32_LT_S | WasmIr.OP_I32_LT_U | WasmIr.OP_I32_GT_S | WasmIr.OP_I32_GT_U | WasmIr.OP_I32_LE_S | WasmIr.OP_I32_LE_U | WasmIr.OP_I32_GE_S | WasmIr.OP_I32_GE_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cmpW(Arm64.X9, Arm64.X10);
					a.csetW(Arm64.X9, arm64IntCond(op));
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_ADD_IMM:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					if (argB >= 0 && argB <= 4095) {
						aAddWImm(a, Arm64.X9, Arm64.X9, argB);
					} else if (argB < 0 && argB >= -4095) {
						aSubWImm(a, Arm64.X9, Arm64.X9, -argB);
					} else {
						a.movImm32(Arm64.X10, argB);
						aAddW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					}
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_SUB_IMM:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					if (argB >= 0 && argB <= 4095) {
						aSubWImm(a, Arm64.X9, Arm64.X9, argB);
					} else if (argB < 0 && argB >= -4095) {
						aAddWImm(a, Arm64.X9, Arm64.X9, -argB);
					} else {
						a.movImm32(Arm64.X10, argB);
						aSubW(a, Arm64.X9, Arm64.X9, Arm64.X10);
					}
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_LT_S_IMM:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					if (argB >= 0 && argB <= 4095) {
						a.cmpWImm(Arm64.X9, argB);
					} else {
						a.movImm32(Arm64.X10, argB);
						a.cmpW(Arm64.X9, Arm64.X10);
					}
					a.csetW(Arm64.X9, Arm64.COND_LT);
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- i64 arithmetic / bitwise / compare ----
				case WasmIr.OP_I64_ADD:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.addX(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_SUB:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aSubX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_MUL:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aMulX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_AND:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aAndX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_OR:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aOrrX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_XOR:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.eorX(Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_SHL:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aLslvX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_SHR_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aAsrvX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_SHR_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aLsrvX(a, Arm64.X9, Arm64.X9, Arm64.X10);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_EQZ:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.cmpXImm(Arm64.X9, 0);
					a.csetW(Arm64.X9, Arm64.COND_EQ);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_EQ | WasmIr.OP_I64_NE | WasmIr.OP_I64_LT_S | WasmIr.OP_I64_LT_U | WasmIr.OP_I64_GT_S | WasmIr.OP_I64_GT_U | WasmIr.OP_I64_LE_S | WasmIr.OP_I64_LE_U | WasmIr.OP_I64_GE_S | WasmIr.OP_I64_GE_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					a.cmpX(Arm64.X9, Arm64.X10);
					a.csetW(Arm64.X9, arm64Int64Cond(op));
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- f64 arithmetic / compare ----
				case WasmIr.OP_F64_ADD:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.ldrD(Arm64.D1, A_SLOTS, argB);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_SUB:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.ldrD(Arm64.D1, A_SLOTS, argB);
					a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_MUL:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.ldrD(Arm64.D1, A_SLOTS, argB);
					a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_DIV:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.ldrD(Arm64.D1, A_SLOTS, argB);
					a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_NEG:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.fneg(Arm64.D0, Arm64.D0);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_ABS:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.fabs(Arm64.D0, Arm64.D0);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_SQRT:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					aFsqrtD(a, Arm64.D0, Arm64.D0);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_EQ | WasmIr.OP_F64_NE | WasmIr.OP_F64_LT | WasmIr.OP_F64_GT | WasmIr.OP_F64_LE | WasmIr.OP_F64_GE:
					a.ldrD(Arm64.D0, A_SLOTS, argA);
					a.ldrD(Arm64.D1, A_SLOTS, argB);
					a.fcmp(Arm64.D0, Arm64.D1);
					a.csetW(Arm64.X9, arm64FpCond(op));
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- f32 arithmetic / compare ----
				case WasmIr.OP_F32_ADD | WasmIr.OP_F32_SUB | WasmIr.OP_F32_MUL | WasmIr.OP_F32_DIV:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aFmovSFromW(a, 0, Arm64.X9);
					aFmovSFromW(a, 1, Arm64.X10);
					switch op {
						case WasmIr.OP_F32_ADD: aFaddS(a, 0, 0, 1);
						case WasmIr.OP_F32_SUB: aFsubS(a, 0, 0, 1);
						case WasmIr.OP_F32_MUL: aFmulS(a, 0, 0, 1);
						default: aFdivS(a, 0, 0, 1);
					}
					aFmovWFromS(a, Arm64.X9, 0);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_F32_NEG | WasmIr.OP_F32_ABS | WasmIr.OP_F32_SQRT:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					aFmovSFromW(a, 0, Arm64.X9);
					switch op {
						case WasmIr.OP_F32_NEG: aFnegS(a, 0, 0);
						case WasmIr.OP_F32_ABS: aFabsS(a, 0, 0);
						default: aFsqrtS(a, 0, 0);
					}
					aFmovWFromS(a, Arm64.X9, 0);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_F32_EQ | WasmIr.OP_F32_NE | WasmIr.OP_F32_LT | WasmIr.OP_F32_GT | WasmIr.OP_F32_LE | WasmIr.OP_F32_GE:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ldrX(Arm64.X10, A_SLOTS, argB);
					aFmovSFromW(a, 0, Arm64.X9);
					aFmovSFromW(a, 1, Arm64.X10);
					aFcmpS(a, 0, 1);
					a.csetW(Arm64.X9, arm64F32Cond(op));
					a.strX(Arm64.X9, A_SLOTS, dst);

				// ---- Conversions & reinterprets ----
				case WasmIr.OP_I32_WRAP_I64 | WasmIr.OP_I64_EXTEND_I32_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					aMovW(a, Arm64.X9, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_EXTEND_I32_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					aSxtwX(a, Arm64.X9, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_F64_CONVERT_I32_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_F64_CONVERT_I32_U:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					a.ucvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, A_SLOTS, dst);

				case WasmIr.OP_I32_EXTEND8_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					aSxtbW(a, Arm64.X9, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_EXTEND16_S:
					a.ldrX(Arm64.X9, A_SLOTS, argA);
					aSxthW(a, Arm64.X9, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_REINTERPRET_F64 | WasmIr.OP_F64_REINTERPRET_I64 | WasmIr.OP_I32_REINTERPRET_F32 | WasmIr.OP_F32_REINTERPRET_I32:
					if (dst != argA) {
						a.ldrX(Arm64.X9, A_SLOTS, argA);
						a.strX(Arm64.X9, A_SLOTS, dst);
					}

				// ---- Linear memory loads & stores ----
				case WasmIr.OP_I32_LOAD | WasmIr.OP_F32_LOAD | WasmIr.OP_I64_LOAD32_U:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					aLdrWIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_LOAD32_S:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					aLdrswIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_LOAD | WasmIr.OP_F64_LOAD:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 8, lblTrapOob)) return null;
					aLdrXByteIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_LOAD8_U | WasmIr.OP_I64_LOAD8_U:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					a.ldrbIdx(Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_LOAD8_S:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					aLdrsbWIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_LOAD8_S:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					aLdrsbXIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_LOAD16_U | WasmIr.OP_I64_LOAD16_U:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					aLdrhIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_LOAD16_S:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					aLdrshWIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I64_LOAD16_S:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					aLdrshXIdx(a, Arm64.X9, A_MEM_BASE, Arm64.X9);
					a.strX(Arm64.X9, A_SLOTS, dst);

				case WasmIr.OP_I32_STORE | WasmIr.OP_F32_STORE | WasmIr.OP_I64_STORE32:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					a.ldrX(Arm64.X10, A_SLOTS, dst);
					aStrWIdx(a, Arm64.X10, A_MEM_BASE, Arm64.X9);

				case WasmIr.OP_I64_STORE | WasmIr.OP_F64_STORE:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 8, lblTrapOob)) return null;
					a.ldrX(Arm64.X10, A_SLOTS, dst);
					aStrXByteIdx(a, Arm64.X10, A_MEM_BASE, Arm64.X9);

				case WasmIr.OP_I32_STORE8 | WasmIr.OP_I64_STORE8:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					a.ldrX(Arm64.X10, A_SLOTS, dst);
					a.strbIdx(Arm64.X10, A_MEM_BASE, Arm64.X9);

				case WasmIr.OP_I32_STORE16 | WasmIr.OP_I64_STORE16:
					if (!emitArm64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					a.ldrX(Arm64.X10, A_SLOTS, dst);
					aStrhIdx(a, Arm64.X10, A_MEM_BASE, Arm64.X9);

				case WasmIr.OP_MEM_SIZE:
					if (argA != 0) return null;
					aLsrXImm(a, Arm64.X9, A_MEM_LEN, 16);
					a.strX(Arm64.X9, A_SLOTS, dst);

				default:
					return null;
			}
			if (a.failed) return null;
		}

		// Fallthrough normal return
		a.bind(labels[opCount]);
		a.movImm32(Arm64.X0, 0);
		a.b(lblRet);

		// Shared trap stubs
		a.bind(lblTrapUnreach);
		a.movImm32(Arm64.X0, -1);
		a.b(lblRet);

		a.bind(lblTrapDivZero);
		a.movImm32(Arm64.X0, -2);
		a.b(lblRet);

		a.bind(lblTrapIntOvfl);
		a.movImm32(Arm64.X0, -3);
		a.b(lblRet);

		a.bind(lblTrapOob);
		a.movImm32(Arm64.X0, -4);
		a.b(lblRet);

		a.bind(lblTrapInvalid);
		a.movImm32(Arm64.X0, -5);

		// Shared epilogue
		a.bind(lblRet);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 48);
		a.ret();

		return a.finish();
	}

	static inline function arm64IntCond(op:Int):Int {
		return switch op {
			case WasmIr.OP_I32_EQ: Arm64.COND_EQ;
			case WasmIr.OP_I32_NE: Arm64.COND_NE;
			case WasmIr.OP_I32_LT_S: Arm64.COND_LT;
			case WasmIr.OP_I32_LT_U: Arm64.COND_CC;
			case WasmIr.OP_I32_GT_S: Arm64.COND_GT;
			case WasmIr.OP_I32_GT_U: Arm64.COND_HI;
			case WasmIr.OP_I32_LE_S: Arm64.COND_LE;
			case WasmIr.OP_I32_LE_U: Arm64.COND_LS;
			case WasmIr.OP_I32_GE_S: Arm64.COND_GE;
			default: Arm64.COND_CS; // OP_I32_GE_U
		};
	}

	static inline function arm64Int64Cond(op:Int):Int {
		return switch op {
			case WasmIr.OP_I64_EQ: Arm64.COND_EQ;
			case WasmIr.OP_I64_NE: Arm64.COND_NE;
			case WasmIr.OP_I64_LT_S: Arm64.COND_LT;
			case WasmIr.OP_I64_LT_U: Arm64.COND_CC;
			case WasmIr.OP_I64_GT_S: Arm64.COND_GT;
			case WasmIr.OP_I64_GT_U: Arm64.COND_HI;
			case WasmIr.OP_I64_LE_S: Arm64.COND_LE;
			case WasmIr.OP_I64_LE_U: Arm64.COND_LS;
			case WasmIr.OP_I64_GE_S: Arm64.COND_GE;
			default: Arm64.COND_CS; // OP_I64_GE_U
		};
	}

	static inline function arm64FpCond(op:Int):Int {
		return switch op {
			case WasmIr.OP_F64_EQ: Arm64.COND_EQ;
			case WasmIr.OP_F64_NE: Arm64.COND_NE;
			case WasmIr.OP_F64_LT: Arm64.COND_MI;
			case WasmIr.OP_F64_LE: Arm64.COND_LS;
			case WasmIr.OP_F64_GT: Arm64.COND_GT;
			default: Arm64.COND_GE; // OP_F64_GE
		};
	}

	static inline function arm64F32Cond(op:Int):Int {
		return switch op {
			case WasmIr.OP_F32_EQ: Arm64.COND_EQ;
			case WasmIr.OP_F32_NE: Arm64.COND_NE;
			case WasmIr.OP_F32_LT: Arm64.COND_MI;
			case WasmIr.OP_F32_LE: Arm64.COND_LS;
			case WasmIr.OP_F32_GT: Arm64.COND_GT;
			default: Arm64.COND_GE; // OP_F32_GE
		};
	}

	// =========================================================================
	// x86_64 Single-Pass Baseline Backend (Win64 + System V AMD64)
	// =========================================================================

	static inline var X_SLOTS = X64.RBX;
	static inline var X_MEM_BASE = X64.R12;
	static inline var X_MEM_LEN = X64.R13;
	static inline var X_CONSTS = X64.R14;

	static inline function xb(a:X64, v:Int):Void
		a.bytes.push(v & 0xFF);

	static inline function xi32(a:X64, v:Int):Void {
		a.bytes.push(v & 0xFF);
		a.bytes.push((v >>> 8) & 0xFF);
		a.bytes.push((v >>> 16) & 0xFF);
		a.bytes.push((v >>> 24) & 0xFF);
	}

	static inline function xrex(a:X64, w:Bool, r:Int, x:Int, rm:Int):Void {
		var v = 0x40 | (w ? 8 : 0) | ((r & 8) >> 1) | ((x & 8) >> 2) | ((rm & 8) >> 3);
		if (v != 0x40) xb(a, v);
	}

	static inline function xrexByte(a:X64, r:Int, x:Int, rm:Int):Void {
		var v = 0x40 | ((r & 8) >> 1) | ((x & 8) >> 2) | ((rm & 8) >> 3);
		if (v != 0x40 || r >= 4 || rm >= 4) xb(a, v);
	}

	static inline function xmodrm(a:X64, mod:Int, reg:Int, rm:Int):Void
		xb(a, ((mod & 3) << 6) | ((reg & 7) << 3) | (rm & 7));

	// [base + idx*1]
	static inline function xmodrmSib(a:X64, reg:Int, base:Int, idx:Int):Void {
		var b3 = base & 7;
		var mod = b3 == 5 ? 1 : 0;
		xmodrm(a, mod, reg, 4);
		xb(a, ((idx & 7) << 3) | b3);
		if (mod == 1) xb(a, 0);
	}

	static inline function xMov32RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, false, src, 0, dst);
		xb(a, 0x89);
		xmodrm(a, 3, src, dst);
	}

	static inline function xAdd32RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, false, src, 0, dst);
		xb(a, 0x01);
		xmodrm(a, 3, src, dst);
	}

	static inline function xSub32RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, false, src, 0, dst);
		xb(a, 0x29);
		xmodrm(a, 3, src, dst);
	}

	static inline function xImul32RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0xAF);
		xmodrm(a, 3, dst, src);
	}

	static inline function xAdd32Imm(a:X64, dst:Int, imm:Int):Void {
		if (imm == 0) return;
		xrex(a, false, 0, 0, dst);
		if (imm >= -128 && imm <= 127) {
			xb(a, 0x83);
			xmodrm(a, 3, 0, dst);
			xb(a, imm);
		} else {
			xb(a, 0x81);
			xmodrm(a, 3, 0, dst);
			xi32(a, imm);
		}
	}

	static inline function xSub32Imm(a:X64, dst:Int, imm:Int):Void {
		if (imm == 0) return;
		xrex(a, false, 0, 0, dst);
		if (imm >= -128 && imm <= 127) {
			xb(a, 0x83);
			xmodrm(a, 3, 5, dst);
			xb(a, imm);
		} else {
			xb(a, 0x81);
			xmodrm(a, 3, 5, dst);
			xi32(a, imm);
		}
	}

	static inline function xCdq(a:X64):Void
		xb(a, 0x99);

	static inline function xIdiv32(a:X64, src:Int):Void {
		xrex(a, false, 0, 0, src);
		xb(a, 0xF7);
		xmodrm(a, 3, 7, src);
	}

	static inline function xDiv32(a:X64, src:Int):Void {
		xrex(a, false, 0, 0, src);
		xb(a, 0xF7);
		xmodrm(a, 3, 6, src);
	}

	static inline function xCmp32RR(a:X64, lhs:Int, rhs:Int):Void {
		xrex(a, false, rhs, 0, lhs);
		xb(a, 0x39);
		xmodrm(a, 3, rhs, lhs);
	}

	static inline function xSetcc(a:X64, cc:Int, dst:Int):Void {
		xrexByte(a, 0, 0, dst);
		xb(a, 0x0F);
		xb(a, 0x90 | (cc & 0xF));
		xmodrm(a, 3, 0, dst);
	}

	static inline function xMovzx8RR(a:X64, dst:Int, src:Int):Void {
		xrexByte(a, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0xB6);
		xmodrm(a, 3, dst, src);
	}

	static inline function xMovsx8_32(a:X64, dst:Int, src:Int):Void {
		xrexByte(a, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0xBE);
		xmodrm(a, 3, dst, src);
	}

	static inline function xMovsx16_32(a:X64, dst:Int, src:Int):Void {
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0xBF);
		xmodrm(a, 3, dst, src);
	}

	static inline function xMovsxd(a:X64, dst:Int, src:Int):Void {
		xrex(a, true, dst, 0, src);
		xb(a, 0x63);
		xmodrm(a, 3, dst, src);
	}

	static inline function xAdd64RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, true, src, 0, dst);
		xb(a, 0x01);
		xmodrm(a, 3, src, dst);
	}

	static inline function xSub64RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, true, src, 0, dst);
		xb(a, 0x29);
		xmodrm(a, 3, src, dst);
	}

	static inline function xImul64RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, true, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0xAF);
		xmodrm(a, 3, dst, src);
	}

	static inline function xAnd64RR(a:X64, dst:Int, src:Int):Void {
		xrex(a, true, src, 0, dst);
		xb(a, 0x21);
		xmodrm(a, 3, src, dst);
	}

	static inline function xShl64Cl(a:X64, dst:Int):Void {
		xrex(a, true, 0, 0, dst);
		xb(a, 0xD3);
		xmodrm(a, 3, 4, dst);
	}

	static inline function xSar64Cl(a:X64, dst:Int):Void {
		xrex(a, true, 0, 0, dst);
		xb(a, 0xD3);
		xmodrm(a, 3, 7, dst);
	}

	static inline function xShr64Cl(a:X64, dst:Int):Void {
		xrex(a, true, 0, 0, dst);
		xb(a, 0xD3);
		xmodrm(a, 3, 5, dst);
	}

	static inline function xShr64Imm(a:X64, dst:Int, imm:Int):Void {
		xrex(a, true, 0, 0, dst);
		xb(a, 0xC1);
		xmodrm(a, 3, 5, dst);
		xb(a, imm & 63);
	}

	static inline function xCmp64RR(a:X64, lhs:Int, rhs:Int):Void {
		xrex(a, true, rhs, 0, lhs);
		xb(a, 0x39);
		xmodrm(a, 3, rhs, lhs);
	}

	static inline function xTest64RR(a:X64, lhs:Int, rhs:Int):Void {
		xrex(a, true, rhs, 0, lhs);
		xb(a, 0x85);
		xmodrm(a, 3, rhs, lhs);
	}

	static inline function xCmov64(a:X64, cc:Int, dst:Int, src:Int):Void {
		xrex(a, true, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x40 | (cc & 0xF));
		xmodrm(a, 3, dst, src);
	}

	// Memory SIB loads/stores at [base + idx]
	static inline function xMovLoad32Sib(a:X64, dst:Int, base:Int, idx:Int):Void {
		xrex(a, false, dst, idx, base);
		xb(a, 0x8B);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovLoad64Sib(a:X64, dst:Int, base:Int, idx:Int):Void {
		xrex(a, true, dst, idx, base);
		xb(a, 0x8B);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovsx8Sib(a:X64, dst:Int, base:Int, idx:Int, wide64:Bool):Void {
		xrex(a, wide64, dst, idx, base);
		xb(a, 0x0F);
		xb(a, 0xBE);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovzx16Sib(a:X64, dst:Int, base:Int, idx:Int):Void {
		xrex(a, false, dst, idx, base);
		xb(a, 0x0F);
		xb(a, 0xB7);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovsx16Sib(a:X64, dst:Int, base:Int, idx:Int, wide64:Bool):Void {
		xrex(a, wide64, dst, idx, base);
		xb(a, 0x0F);
		xb(a, 0xBF);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovsxdSib(a:X64, dst:Int, base:Int, idx:Int):Void {
		xrex(a, true, dst, idx, base);
		xb(a, 0x63);
		xmodrmSib(a, dst, base, idx);
	}

	static inline function xMovStore16Sib(a:X64, base:Int, idx:Int, src:Int):Void {
		xb(a, 0x66);
		xrex(a, false, src, idx, base);
		xb(a, 0x89);
		xmodrmSib(a, src, base, idx);
	}

	static inline function xMovStore32Sib(a:X64, base:Int, idx:Int, src:Int):Void {
		xrex(a, false, src, idx, base);
		xb(a, 0x89);
		xmodrmSib(a, src, base, idx);
	}

	static inline function xMovStore64Sib(a:X64, base:Int, idx:Int, src:Int):Void {
		xrex(a, true, src, idx, base);
		xb(a, 0x89);
		xmodrmSib(a, src, base, idx);
	}

	// SSE / SSE2 extras
	static inline function xSqrtsd(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF2);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x51);
		xmodrm(a, 3, dst, src);
	}

	static inline function xMovdXmmFromGpr(a:X64, xmm:Int, gpr:Int):Void {
		xb(a, 0x66);
		xrex(a, false, xmm, 0, gpr);
		xb(a, 0x0F);
		xb(a, 0x6E);
		xmodrm(a, 3, xmm, gpr);
	}

	static inline function xMovdGprFromXmm(a:X64, gpr:Int, xmm:Int):Void {
		xb(a, 0x66);
		xrex(a, false, xmm, 0, gpr);
		xb(a, 0x0F);
		xb(a, 0x7E);
		xmodrm(a, 3, xmm, gpr);
	}

	static inline function xAddss(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF3);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x58);
		xmodrm(a, 3, dst, src);
	}

	static inline function xSubss(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF3);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x5C);
		xmodrm(a, 3, dst, src);
	}

	static inline function xMulss(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF3);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x59);
		xmodrm(a, 3, dst, src);
	}

	static inline function xDivss(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF3);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x5E);
		xmodrm(a, 3, dst, src);
	}

	static inline function xSqrtss(a:X64, dst:Int, src:Int):Void {
		xb(a, 0xF3);
		xrex(a, false, dst, 0, src);
		xb(a, 0x0F);
		xb(a, 0x51);
		xmodrm(a, 3, dst, src);
	}

	static inline function xUcomiss(a:X64, lhs:Int, rhs:Int):Void {
		xrex(a, false, lhs, 0, rhs);
		xb(a, 0x0F);
		xb(a, 0x2E);
		xmodrm(a, 3, lhs, rhs);
	}

	// Computes effective byte address into RAX and checks (uint64(uint32(addr)) + offset + width) <= memLen.
	static function emitX64AddrCheck(a:X64, ir:WasmIr, addrSlot:Int, memArgIdx:Int, memConstBase:Int, width:Int, lblOob:Int):Bool {
		if (memArgIdx < 0 || ir.memOffsets == null || memArgIdx >= ir.memOffsets.length) return false;
		a.movLoad64(X64.RAX, X_SLOTS, addrSlot * 8);
		xMov32RR(a, X64.RAX, X64.RAX); // zero-extend low 32 bits
		var off = ir.memOffsets[memArgIdx];
		if (off != (0 : I64)) {
			a.movLoad64(X64.RCX, X_CONSTS, (memConstBase + memArgIdx) * 8);
			xAdd64RR(a, X64.RAX, X64.RCX);
		}
		a.leaDisp(X64.RCX, X64.RAX, width);
		xCmp64RR(a, X64.RCX, X_MEM_LEN);
		a.jcc(X64.CC_A, lblOob);
		return true;
	}

	static function emitX64(ir:WasmIr, f64ConstBase:Int, memConstBase:Int):Null<Array<Int>> {
		var a = new X64();
		var opCount = ir.opCount;
		var code = ir.code;

		var labels = new Vector<Int>(opCount + 1);
		for (i in 0...opCount + 1) labels[i] = a.newLabel();
		var lblRet = a.newLabel();
		var lblTrapUnreach = a.newLabel();
		var lblTrapDivZero = a.newLabel();
		var lblTrapIntOvfl = a.newLabel();
		var lblTrapOob = a.newLabel();
		var lblTrapInvalid = a.newLabel();

		// Prologue: 5 pushes = 40 bytes (+ 8-byte return addr = 48 bytes, 16-byte aligned)
		a.push(X64.RBX);
		a.push(X64.R12);
		a.push(X64.R13);
		a.push(X64.R14);
		a.push(X64.RBP);
		if (isWin64()) {
			a.movRR(X_SLOTS, X64.RCX);
			a.movRR(X_MEM_BASE, X64.RDX);
			a.movRR(X_MEM_LEN, X64.R8);
			a.movRR(X_CONSTS, X64.R9);
		} else {
			a.movRR(X_SLOTS, X64.RDI);
			a.movRR(X_MEM_BASE, X64.RSI);
			a.movRR(X_MEM_LEN, X64.RDX);
			a.movRR(X_CONSTS, X64.RCX);
		}

		for (pc in 0...opCount) {
			a.bind(labels[pc]);
			var base = pc << 2;
			var op = code[base];
			var dst = code[base + 1];
			var argA = code[base + 2];
			var argB = code[base + 3];

			switch op {
				case WasmIr.OP_NOP:
					// nothing

				case WasmIr.OP_UNREACHABLE:
					a.jmp(lblTrapUnreach);

				case WasmIr.OP_JMP:
					if (argA < 0 || argA > opCount) return null;
					a.jmp(labels[argA]);

				case WasmIr.OP_BR_IF:
					if (argA < 0 || argA > opCount) return null;
					a.movLoad64(X64.RAX, X_SLOTS, dst * 8);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_NE, labels[argA]);

				case WasmIr.OP_BR_IF_Z:
					if (argA < 0 || argA > opCount) return null;
					a.movLoad64(X64.RAX, X_SLOTS, dst * 8);
					a.test32RR(X64.RAX, X64.RAX);
					a.jcc(X64.CC_E, labels[argA]);

				case WasmIr.OP_RETURN:
					var count = argA;
					if (dst != 0) {
						for (i in 0...count) {
							a.movLoad64(X64.RAX, X_SLOTS, (dst + i) * 8);
							a.movStore64(X_SLOTS, i * 8, X64.RAX);
						}
					}
					a.xor32(X64.RAX, X64.RAX);
					a.jmp(lblRet);

				case WasmIr.OP_MOV:
					if (dst != argA) {
						a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
						a.movStore64(X_SLOTS, dst * 8, X64.RAX);
					}

				case WasmIr.OP_MOV_RANGE:
					var count = argB;
					if (dst != argA && count > 0) {
						if (dst < argA) {
							for (i in 0...count) {
								a.movLoad64(X64.RAX, X_SLOTS, (argA + i) * 8);
								a.movStore64(X_SLOTS, (dst + i) * 8, X64.RAX);
							}
						} else {
							var i = count - 1;
							while (i >= 0) {
								a.movLoad64(X64.RAX, X_SLOTS, (argA + i) * 8);
								a.movStore64(X_SLOTS, (dst + i) * 8, X64.RAX);
								i--;
							}
						}
					}

				case WasmIr.OP_SELECT:
					var v1Slot = argA >>> 16;
					var v2Slot = argA & 0xFFFF;
					a.movLoad64(X64.RAX, X_SLOTS, v1Slot * 8);
					a.movLoad64(X64.RCX, X_SLOTS, v2Slot * 8);
					a.movLoad64(X64.R8, X_SLOTS, argB * 8);
					a.test32RR(X64.R8, X64.R8);
					xCmov64(a, X64.CC_E, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- Constants ----
				case WasmIr.OP_I32_CONST | WasmIr.OP_F32_CONST:
					a.movImm32(X64.RAX, argA);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_CONST:
					a.movLoad64(X64.RAX, X_CONSTS, argA * 8);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_CONST:
					a.movLoad64(X64.RAX, X_CONSTS, (f64ConstBase + argA) * 8);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- i32 arithmetic / bitwise / compare / immediate ----
				case WasmIr.OP_I32_ADD:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xAdd32RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_SUB:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xSub32RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_MUL:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xImul32RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_DIV_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.test32RR(X64.RCX, X64.RCX);
					a.jcc(X64.CC_E, lblTrapDivZero);
					var divOk = a.newLabel();
					a.cmp32Imm(X64.RAX, I32_MIN);
					a.jcc(X64.CC_NE, divOk);
					a.cmp32Imm(X64.RCX, -1);
					a.jcc(X64.CC_E, lblTrapIntOvfl);
					a.bind(divOk);
					xCdq(a);
					xIdiv32(a, X64.RCX);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_DIV_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.test32RR(X64.RCX, X64.RCX);
					a.jcc(X64.CC_E, lblTrapDivZero);
					a.xor32(X64.RDX, X64.RDX);
					xDiv32(a, X64.RCX);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_REM_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.test32RR(X64.RCX, X64.RCX);
					a.jcc(X64.CC_E, lblTrapDivZero);
					var remNormal = a.newLabel();
					var remDone = a.newLabel();
					a.cmp32Imm(X64.RAX, I32_MIN);
					a.jcc(X64.CC_NE, remNormal);
					a.cmp32Imm(X64.RCX, -1);
					a.jcc(X64.CC_NE, remNormal);
					a.xor32(X64.RDX, X64.RDX);
					a.jmp(remDone);
					a.bind(remNormal);
					xCdq(a);
					xIdiv32(a, X64.RCX);
					a.bind(remDone);
					xMov32RR(a, X64.RDX, X64.RDX);
					a.movStore64(X_SLOTS, dst * 8, X64.RDX);

				case WasmIr.OP_I32_REM_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.test32RR(X64.RCX, X64.RCX);
					a.jcc(X64.CC_E, lblTrapDivZero);
					a.xor32(X64.RDX, X64.RDX);
					xDiv32(a, X64.RCX);
					xMov32RR(a, X64.RDX, X64.RDX);
					a.movStore64(X_SLOTS, dst * 8, X64.RDX);

				case WasmIr.OP_I32_AND:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.and32(X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_OR:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.or32(X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_XOR:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.xor32(X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_SHL:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.shl32Cl(X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_SHR_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.sar32Cl(X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_SHR_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.shr32Cl(X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_EQZ:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.test32RR(X64.RAX, X64.RAX);
					xSetcc(a, X64.CC_E, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_EQ | WasmIr.OP_I32_NE | WasmIr.OP_I32_LT_S | WasmIr.OP_I32_LT_U | WasmIr.OP_I32_GT_S | WasmIr.OP_I32_GT_U | WasmIr.OP_I32_LE_S | WasmIr.OP_I32_LE_U | WasmIr.OP_I32_GE_S | WasmIr.OP_I32_GE_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xCmp32RR(a, X64.RAX, X64.RCX);
					xSetcc(a, x64IntCond(op), X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_ADD_IMM:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xAdd32Imm(a, X64.RAX, argB);
					if (argB == 0) xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_SUB_IMM:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xSub32Imm(a, X64.RAX, argB);
					if (argB == 0) xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_LT_S_IMM:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.cmp32Imm(X64.RAX, argB);
					xSetcc(a, CC_L, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- i64 arithmetic / bitwise / compare ----
				case WasmIr.OP_I64_ADD:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xAdd64RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_SUB:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xSub64RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_MUL:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xImul64RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_AND:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xAnd64RR(a, X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_OR:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.orRR(X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_XOR:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					a.xorRR(X64.RAX, X64.RCX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_SHL:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xShl64Cl(a, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_SHR_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xSar64Cl(a, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_SHR_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xShr64Cl(a, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_EQZ:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xTest64RR(a, X64.RAX, X64.RAX);
					xSetcc(a, X64.CC_E, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_EQ | WasmIr.OP_I64_NE | WasmIr.OP_I64_LT_S | WasmIr.OP_I64_LT_U | WasmIr.OP_I64_GT_S | WasmIr.OP_I64_GT_U | WasmIr.OP_I64_LE_S | WasmIr.OP_I64_LE_U | WasmIr.OP_I64_GE_S | WasmIr.OP_I64_GE_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xCmp64RR(a, X64.RAX, X64.RCX);
					xSetcc(a, x64Int64Cond(op), X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- f64 arithmetic / compare ----
				case WasmIr.OP_F64_ADD | WasmIr.OP_F64_SUB | WasmIr.OP_F64_MUL | WasmIr.OP_F64_DIV:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					switch op {
						case WasmIr.OP_F64_ADD: a.addsd(X64.XMM0, X64.XMM1);
						case WasmIr.OP_F64_SUB: a.subsd(X64.XMM0, X64.XMM1);
						case WasmIr.OP_F64_MUL: a.mulsd(X64.XMM0, X64.XMM1);
						default: a.divsd(X64.XMM0, X64.XMM1);
					}
					a.movsdStore(X_SLOTS, dst * 8, X64.XMM0);

				case WasmIr.OP_F64_NEG:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.btc64Imm(X64.RAX, 63);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_ABS:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.btr64Imm(X64.RAX, 63);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_SQRT:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					xSqrtsd(a, X64.XMM0, X64.XMM0);
					a.movsdStore(X_SLOTS, dst * 8, X64.XMM0);

				case WasmIr.OP_F64_EQ:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM0, X64.XMM1);
					xSetcc(a, X64.CC_E, X64.RAX);
					xSetcc(a, X64.CC_NP, X64.RCX);
					a.and32(X64.RAX, X64.RCX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_NE:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM0, X64.XMM1);
					xSetcc(a, X64.CC_NE, X64.RAX);
					xSetcc(a, X64.CC_P, X64.RCX);
					a.or32(X64.RAX, X64.RCX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_LT:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM1, X64.XMM0);
					xSetcc(a, X64.CC_A, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_LE:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM1, X64.XMM0);
					xSetcc(a, X64.CC_AE, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_GT:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM0, X64.XMM1);
					xSetcc(a, X64.CC_A, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_GE:
					a.movsdLoad(X64.XMM0, X_SLOTS, argA * 8);
					a.movsdLoad(X64.XMM1, X_SLOTS, argB * 8);
					a.ucomisd(X64.XMM0, X64.XMM1);
					xSetcc(a, X64.CC_AE, X64.RAX);
					xMovzx8RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- f32 arithmetic / compare ----
				case WasmIr.OP_F32_ADD | WasmIr.OP_F32_SUB | WasmIr.OP_F32_MUL | WasmIr.OP_F32_DIV:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xMovdXmmFromGpr(a, X64.XMM0, X64.RAX);
					xMovdXmmFromGpr(a, X64.XMM1, X64.RCX);
					switch op {
						case WasmIr.OP_F32_ADD: xAddss(a, X64.XMM0, X64.XMM1);
						case WasmIr.OP_F32_SUB: xSubss(a, X64.XMM0, X64.XMM1);
						case WasmIr.OP_F32_MUL: xMulss(a, X64.XMM0, X64.XMM1);
						default: xDivss(a, X64.XMM0, X64.XMM1);
					}
					xMovdGprFromXmm(a, X64.RAX, X64.XMM0);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F32_NEG:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.btc64Imm(X64.RAX, 31);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F32_ABS:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.btr64Imm(X64.RAX, 31);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F32_SQRT:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMovdXmmFromGpr(a, X64.XMM0, X64.RAX);
					xSqrtss(a, X64.XMM0, X64.XMM0);
					xMovdGprFromXmm(a, X64.RAX, X64.XMM0);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F32_EQ | WasmIr.OP_F32_NE | WasmIr.OP_F32_LT | WasmIr.OP_F32_LE | WasmIr.OP_F32_GT | WasmIr.OP_F32_GE:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.movLoad64(X64.RCX, X_SLOTS, argB * 8);
					xMovdXmmFromGpr(a, X64.XMM0, X64.RAX);
					xMovdXmmFromGpr(a, X64.XMM1, X64.RCX);
					switch op {
						case WasmIr.OP_F32_EQ:
							xUcomiss(a, X64.XMM0, X64.XMM1);
							xSetcc(a, X64.CC_E, X64.RAX);
							xSetcc(a, X64.CC_NP, X64.RCX);
							a.and32(X64.RAX, X64.RCX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
						case WasmIr.OP_F32_NE:
							xUcomiss(a, X64.XMM0, X64.XMM1);
							xSetcc(a, X64.CC_NE, X64.RAX);
							xSetcc(a, X64.CC_P, X64.RCX);
							a.or32(X64.RAX, X64.RCX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
						case WasmIr.OP_F32_LT:
							xUcomiss(a, X64.XMM1, X64.XMM0);
							xSetcc(a, X64.CC_A, X64.RAX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
						case WasmIr.OP_F32_LE:
							xUcomiss(a, X64.XMM1, X64.XMM0);
							xSetcc(a, X64.CC_AE, X64.RAX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
						case WasmIr.OP_F32_GT:
							xUcomiss(a, X64.XMM0, X64.XMM1);
							xSetcc(a, X64.CC_A, X64.RAX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
						default: // OP_F32_GE
							xUcomiss(a, X64.XMM0, X64.XMM1);
							xSetcc(a, X64.CC_AE, X64.RAX);
							xMovzx8RR(a, X64.RAX, X64.RAX);
					}
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				// ---- Conversions & reinterprets ----
				case WasmIr.OP_I32_WRAP_I64 | WasmIr.OP_I64_EXTEND_I32_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_EXTEND_I32_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMovsxd(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_F64_CONVERT_I32_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					a.cvtsi2sd32(X64.XMM0, X64.RAX);
					a.movsdStore(X_SLOTS, dst * 8, X64.XMM0);

				case WasmIr.OP_F64_CONVERT_I32_U:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMov32RR(a, X64.RAX, X64.RAX);
					a.cvtsi2sd64(X64.XMM0, X64.RAX);
					a.movsdStore(X_SLOTS, dst * 8, X64.XMM0);

				case WasmIr.OP_I32_EXTEND8_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMovsx8_32(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_EXTEND16_S:
					a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
					xMovsx16_32(a, X64.RAX, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_REINTERPRET_F64 | WasmIr.OP_F64_REINTERPRET_I64 | WasmIr.OP_I32_REINTERPRET_F32 | WasmIr.OP_F32_REINTERPRET_I32:
					if (dst != argA) {
						a.movLoad64(X64.RAX, X_SLOTS, argA * 8);
						a.movStore64(X_SLOTS, dst * 8, X64.RAX);
					}

				// ---- Linear memory loads & stores ----
				case WasmIr.OP_I32_LOAD | WasmIr.OP_F32_LOAD | WasmIr.OP_I64_LOAD32_U:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					xMovLoad32Sib(a, X64.RAX, X_MEM_BASE, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_LOAD32_S:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					xMovsxdSib(a, X64.RAX, X_MEM_BASE, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_LOAD | WasmIr.OP_F64_LOAD:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 8, lblTrapOob)) return null;
					xMovLoad64Sib(a, X64.RAX, X_MEM_BASE, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_LOAD8_U | WasmIr.OP_I64_LOAD8_U:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					a.movzx8Sib(X64.RAX, X_MEM_BASE, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_LOAD8_S:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					xMovsx8Sib(a, X64.RAX, X_MEM_BASE, X64.RAX, false);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_LOAD8_S:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					xMovsx8Sib(a, X64.RAX, X_MEM_BASE, X64.RAX, true);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_LOAD16_U | WasmIr.OP_I64_LOAD16_U:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					xMovzx16Sib(a, X64.RAX, X_MEM_BASE, X64.RAX);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_LOAD16_S:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					xMovsx16Sib(a, X64.RAX, X_MEM_BASE, X64.RAX, false);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I64_LOAD16_S:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					xMovsx16Sib(a, X64.RAX, X_MEM_BASE, X64.RAX, true);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				case WasmIr.OP_I32_STORE | WasmIr.OP_F32_STORE | WasmIr.OP_I64_STORE32:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 4, lblTrapOob)) return null;
					a.movLoad64(X64.RCX, X_SLOTS, dst * 8);
					xMovStore32Sib(a, X_MEM_BASE, X64.RAX, X64.RCX);

				case WasmIr.OP_I64_STORE | WasmIr.OP_F64_STORE:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 8, lblTrapOob)) return null;
					a.movLoad64(X64.RCX, X_SLOTS, dst * 8);
					xMovStore64Sib(a, X_MEM_BASE, X64.RAX, X64.RCX);

				case WasmIr.OP_I32_STORE8 | WasmIr.OP_I64_STORE8:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 1, lblTrapOob)) return null;
					a.movLoad64(X64.RCX, X_SLOTS, dst * 8);
					a.movStore8Sib(X_MEM_BASE, X64.RAX, 0, X64.RCX);

				case WasmIr.OP_I32_STORE16 | WasmIr.OP_I64_STORE16:
					if (!emitX64AddrCheck(a, ir, argA, argB, memConstBase, 2, lblTrapOob)) return null;
					a.movLoad64(X64.RCX, X_SLOTS, dst * 8);
					xMovStore16Sib(a, X_MEM_BASE, X64.RAX, X64.RCX);

				case WasmIr.OP_MEM_SIZE:
					if (argA != 0) return null;
					a.movRR(X64.RAX, X_MEM_LEN);
					xShr64Imm(a, X64.RAX, 16);
					a.movStore64(X_SLOTS, dst * 8, X64.RAX);

				default:
					return null;
			}
			if (a.failed) return null;
		}

		// Fallthrough normal return
		a.bind(labels[opCount]);
		a.xor32(X64.RAX, X64.RAX);
		a.jmp(lblRet);

		// Shared trap stubs
		a.bind(lblTrapUnreach);
		a.movImm32(X64.RAX, -1);
		a.jmp(lblRet);

		a.bind(lblTrapDivZero);
		a.movImm32(X64.RAX, -2);
		a.jmp(lblRet);

		a.bind(lblTrapIntOvfl);
		a.movImm32(X64.RAX, -3);
		a.jmp(lblRet);

		a.bind(lblTrapOob);
		a.movImm32(X64.RAX, -4);
		a.jmp(lblRet);

		a.bind(lblTrapInvalid);
		a.movImm32(X64.RAX, -5);

		// Shared epilogue
		a.bind(lblRet);
		a.pop(X64.RBP);
		a.pop(X64.R14);
		a.pop(X64.R13);
		a.pop(X64.R12);
		a.pop(X64.RBX);
		a.ret();

		return a.finish();
	}

	static inline function x64IntCond(op:Int):Int {
		return switch op {
			case WasmIr.OP_I32_EQ: X64.CC_E;
			case WasmIr.OP_I32_NE: X64.CC_NE;
			case WasmIr.OP_I32_LT_S: CC_L;
			case WasmIr.OP_I32_LT_U: X64.CC_B;
			case WasmIr.OP_I32_GT_S: CC_G;
			case WasmIr.OP_I32_GT_U: X64.CC_A;
			case WasmIr.OP_I32_LE_S: CC_LE;
			case WasmIr.OP_I32_LE_U: X64.CC_BE;
			case WasmIr.OP_I32_GE_S: CC_GE;
			default: X64.CC_AE; // OP_I32_GE_U
		};
	}

	static inline function x64Int64Cond(op:Int):Int {
		return switch op {
			case WasmIr.OP_I64_EQ: X64.CC_E;
			case WasmIr.OP_I64_NE: X64.CC_NE;
			case WasmIr.OP_I64_LT_S: CC_L;
			case WasmIr.OP_I64_LT_U: X64.CC_B;
			case WasmIr.OP_I64_GT_S: CC_G;
			case WasmIr.OP_I64_GT_U: X64.CC_A;
			case WasmIr.OP_I64_LE_S: CC_LE;
			case WasmIr.OP_I64_LE_U: X64.CC_BE;
			case WasmIr.OP_I64_GE_S: CC_GE;
			default: X64.CC_AE; // OP_I64_GE_U
		};
	}
}
#else
class WasmJitCode {
	public function new() {}
}

class WasmJit {
	public static var enabled:Bool = false;
	public static var compiledCount(default, null):Int = 0;

	public static function tryCompile(mod:WasmModule, fn:WasmFunc, ir:WasmIr):Null<WasmJitCode> {
		fn.jitFailed = true;
		return null;
	}

	public static function invoke(code:WasmJitCode, inst:WasmInstance, fn:WasmFunc, ir:WasmIr, slots:Vector<I64>):Int
		return -1;
}
#end
