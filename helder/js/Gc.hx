package helder.js;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.JitA64;
#if (hxmc.arch != "arm64")
import helder.js.jit.JitX64;
#end
import helder.js.jit.SsaIr;
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.unsafe.Callback;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

#if helder_jit3
@:hxmc.c @:hxmc.fast(gc) extern class GcStubCall {
#else
@:hxmc.c extern class GcStubCall {
#end
	@:hxmc.indirect static function call1(stub:Ptr, cb:Ptr):Void;
}

// Stop-the-world Linear-Span Mark-Sweep Garbage Collector for the engine's off-heap JS heap.
// - Exact tracing of all JS heap objects (Obj, Arr, Fn, Str, Cell, Dict, Upvals, Iter)
// - Conservative C-stack + flushed callee-saved register scan validated in O(1) via per-slab
//   object-start bitmaps (zero stack maps required in JIT code!)
// - Weak interned-string table sweeping
// - Immediate reclamation of empty 1 MiB slabs + contiguous free-span coalescing inside
//   partially-live slabs so JIT inline bump-allocation stays at full native speed!
@:hxmc.unsafe(gc)
class Gc {
	public static var stackTop:Ptr = Ptr.nil();
	// Called at each collection with the stack's range, callee-saved registers spilled into it (a JIT
	// frees there the code it replaced that nothing on the stack runs or returns into any more)
	public static var onStack:(Ptr, Ptr) -> Void = null;
	static var flushStub:Ptr = Ptr.nil();
	public static var wbStub:Ptr = Ptr.nil();

	// Off-heap mark stack (never touches JS heap during GC)
	static var markBuf:Ptr = Ptr.nil();
	static var markTop:Int = 0;
	static var markCap:Int = 0;

	// Off-heap generational remembered set: remCtl = [0]=remBuf(Ptr), [8]=remTop(i32), [12]=remCap(i32)
	public static var remCtl:Ptr = Ptr.nil();
	static var isMinor:Bool = false;
	static var minorCount:Int = 0;
	static var oldBytes:I64 = (0 : I64);
	static var majorThreshold:I64 = (16 * 1024 * 1024 : I64);
	static var adaptNurs:I64 = (8 * 1024 * 1024 : I64);
	static var lowSurvStreak:Int = 0;
	static var highSurvStreak:Int = 0;
	static var bypassMajorLeft:Int = 0;
	public static var bypassAll:Bool = true;
	static var curGcStart:Float = 0.0;
	static var lastMajorEnd:Float = 0.0;
	static var cycleSlabs:Int = 0; // the most slabs in use at a collection since the last major one
	static var lastCycleSlabs:Int = 0; // the same, for the cycle before
	static var majorMultX2:Int = 5; // half-units for >32MB live: 5=2.5x .. 8=4.0x
	static var youngProtoStart:Int = 0;
	public static var minorTotal:Int = 0;
	public static var majorTotal:Int = 0;
	public static var markMs:Float = 0.0;
	public static var internMs:Float = 0.0;
	public static var sweepMs:Float = 0.0;

	// Any JS Val embedded directly in JIT machine code (tiny list)
	public static var jitPinnedVals:Array<I64> = [];

	@:hxmc.callback
	static function hGrowRemBuf():Void {
		var oldCap = Mem.getI32(remCtl, 12);
		var oldTop = Mem.getI32(remCtl, 8);
		var oldBuf = Mem.getPtr(remCtl, 0);
		var ncap = oldCap * 2;
		var nb = LibC.malloc((ncap * 8 : I64));
		if (!oldBuf.isNull()) {
			LibC.memcpy(nb, oldBuf, (oldTop * 8 : I64));
			LibC.free(oldBuf);
		}
		Mem.setPtr(remCtl, 0, nb);
		Mem.setI32(remCtl, 12, ncap);
	}

	public static function rememberSlow(obj:Ptr) {
		if (obj.isNull() || Mem.getU8(obj, -3) != 2) return;
		Mem.setI8(obj, -3, 4); // GC_OLD | GC_REM (clears bit 1 so barrier won't re-fire)
		var top = Mem.getI32(remCtl, 8);
		var cap = Mem.getI32(remCtl, 12);
		if (top >= cap) hGrowRemBuf();
		var buf = Mem.getPtr(remCtl, 0);
		Mem.setPtr(buf, top * 8, obj);
		Mem.setI32(remCtl, 8, top + 1);
	}

	static function emitWbStub():Ptr {
		if (!JitMem.isAvailable()) return Ptr.nil();
		#if (hxmc.arch != "x86_64")
		if (JitMem.isArm64()) {
			var a = new hxmc.a64.Asm();
			// Input: x16 = objPtr. Preserves ALL GPRs (x0..x15, x19..x28) and ALL FPRs (d0..d31)!
			var slowL = a.newLabel(), storeL = a.newLabel();
			a.pair(false, 0, 1, hxmc.a64.Asm.SP, -32, 1);
			a.pair(false, 2, 3, hxmc.a64.Asm.SP, 16, 0);
			a.movz(false, 0, 4, 0);
			a.addSubI(2, true, 1, 16, 3);
			a.ldst(false, 1, false, false, 0, 1, 0); // obj[-3] = 4 (OLD | REM, bit 1 = 0)
			a.bind(storeL);
			var rc = remCtl.toI64();
			a.movz(true, 1, (rc & (0xFFFF : I64)).toInt(), 0);
			a.movk(true, 1, ((rc >>> 16) & (0xFFFF : I64)).toInt(), 1);
			a.movk(true, 1, ((rc >>> 32) & (0xFFFF : I64)).toInt(), 2);
			a.movk(true, 1, ((rc >>> 48) & (0xFFFF : I64)).toInt(), 3);
			a.ldst(true, 4, false, false, 2, 1, 8);  // w2 = remTop
			a.ldst(true, 4, false, false, 3, 1, 12); // w3 = remCap
			a.cmpR(false, 2, 3);
			a.bcond(hxmc.a64.Asm.HS, slowL);
			a.ldst(true, 8, false, false, 0, 1, 0);  // x0 = remBuf
			a.ldstR(false, 8, false, true, 16, 0, 2, true, 2); // remBuf[remTop] = obj
			a.addSubI(0, false, 2, 2, 1);
			a.ldst(false, 4, false, false, 2, 1, 8);
			a.pair(true, 2, 3, hxmc.a64.Asm.SP, 16, 0);
			a.pair(true, 0, 1, hxmc.a64.Asm.SP, 32, 2);
			a.ret();

			// Slow path: save all remaining caller-saved GPRs + d0..d7 + d16..d31 + x16 + x30, call hGrowRemBuf()
			a.bind(slowL);
			a.pair(false, 4, 5, hxmc.a64.Asm.SP, -320, 1);
			a.pair(false, 6, 7, hxmc.a64.Asm.SP, 16, 0);
			a.pair(false, 8, 9, hxmc.a64.Asm.SP, 32, 0);
			a.pair(false, 10, 11, hxmc.a64.Asm.SP, 48, 0);
			a.pair(false, 12, 13, hxmc.a64.Asm.SP, 64, 0);
			a.pair(false, 14, 15, hxmc.a64.Asm.SP, 80, 0);
			a.pair(false, 16, 30, hxmc.a64.Asm.SP, 96, 0);
			for (i in 0...8) a.b.u32(0xFD000000 | ((((112 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | i); // str d(i)
			for (i in 0...16) a.b.u32(0xFD000000 | ((((176 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (16 + i)); // str d(16+i)
			var cb = JitMem.codeAddr(Callback.addr(hGrowRemBuf).toI64());
			a.movz(true, 17, (cb & (0xFFFF : I64)).toInt(), 0);
			a.movk(true, 17, ((cb >>> 16) & (0xFFFF : I64)).toInt(), 1);
			a.movk(true, 17, ((cb >>> 32) & (0xFFFF : I64)).toInt(), 2);
			a.movk(true, 17, ((cb >>> 48) & (0xFFFF : I64)).toInt(), 3);
			a.blr(17);
			for (i in 0...16) a.b.u32(0xFD400000 | ((((176 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (16 + i)); // ldr d(16+i)
			for (i in 0...8) a.b.u32(0xFD400000 | ((((112 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | i); // ldr d(i)
			a.pair(true, 16, 30, hxmc.a64.Asm.SP, 96, 0);
			a.pair(true, 14, 15, hxmc.a64.Asm.SP, 80, 0);
			a.pair(true, 12, 13, hxmc.a64.Asm.SP, 64, 0);
			a.pair(true, 10, 11, hxmc.a64.Asm.SP, 48, 0);
			a.pair(true, 8, 9, hxmc.a64.Asm.SP, 32, 0);
			a.pair(true, 6, 7, hxmc.a64.Asm.SP, 16, 0);
			a.pair(true, 4, 5, hxmc.a64.Asm.SP, 320, 2);
			a.bLabel(storeL);
			a.finish(0, "wbStub");
			return JitMem.emitRawBytes(a.b.b, a.b.len);
		}
		#end
		#if (hxmc.arch != "arm64")
		if (JitMem.isX64()) {
			var a = new hxmc.x64.Asm();
			var isWin = hxmc.Platform.os() == 2;
			// Input: R11 = objPtr. Preserves ALL GPRs and XMM0..XMM15!
			var slowL = a.newLabel(), storeL = a.newLabel();
			a.push(hxmc.x64.Asm.RAX);
			a.push(hxmc.x64.Asm.RCX);
			a.push(hxmc.x64.Asm.RDX);
			a.movRI(4, hxmc.x64.Asm.RAX, 4);
			a.store(1, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.R11, -3), hxmc.x64.Asm.RAX);
			a.bind(storeL);
			var rc = remCtl.toI64();
			a.movRI64(hxmc.x64.Asm.RAX, rc.toInt(), (rc >>> 32).toInt());
			a.load(4, hxmc.x64.Asm.RCX, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RAX, 8));
			a.aluRM(hxmc.x64.Asm.CMP, 4, hxmc.x64.Asm.RCX, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RAX, 12));
			a.jcc(hxmc.x64.Asm.CC.AE, slowL);
			a.load(8, hxmc.x64.Asm.RDX, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RAX, 0));
			a.movRR(4, hxmc.x64.Asm.RCX, hxmc.x64.Asm.RCX);
			a.store(8, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RDX, 0, hxmc.x64.Asm.RCX, 8), hxmc.x64.Asm.R11);
			a.aluRI(hxmc.x64.Asm.ADD, 4, hxmc.x64.Asm.RCX, 1);
			a.store(4, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RAX, 8), hxmc.x64.Asm.RCX);
			a.pop(hxmc.x64.Asm.RDX);
			a.pop(hxmc.x64.Asm.RCX);
			a.pop(hxmc.x64.Asm.RAX);
			a.ret();

			a.bind(slowL);
			// Save remaining caller-saved GPRs + XMM0..XMM15 (stack was 16-aligned before call -> ret(8)+3 pushes(24)=32B, 16-aligned!)
			a.push(hxmc.x64.Asm.RSI);
			a.push(hxmc.x64.Asm.RDI);
			a.push(hxmc.x64.Asm.R8);
			a.push(hxmc.x64.Asm.R9);
			a.push(hxmc.x64.Asm.R10);
			a.push(hxmc.x64.Asm.R11);
			// 6 pushes = 48B (still 16-aligned!). Reserve 128B for XMM0..XMM15 + 32B shadow on Win64 = 160B
			var spSub = isWin ? 160 : 128;
			var xmmOff = isWin ? 32 : 0;
			a.aluRI(hxmc.x64.Asm.SUB, 8, hxmc.x64.Asm.RSP, spSub);
			for (i in 0...16) a.movsdMR(new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RSP, xmmOff + i * 8), i);
			var cb = JitMem.codeAddr(Callback.addr(hGrowRemBuf).toI64());
			a.movRI64(hxmc.x64.Asm.RAX, cb.toInt(), (cb >>> 32).toInt());
			a.callR(hxmc.x64.Asm.RAX);
			for (i in 0...16) a.movsdRM(i, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RSP, xmmOff + i * 8));
			a.aluRI(hxmc.x64.Asm.ADD, 8, hxmc.x64.Asm.RSP, spSub);
			a.pop(hxmc.x64.Asm.R11);
			a.pop(hxmc.x64.Asm.R10);
			a.pop(hxmc.x64.Asm.R9);
			a.pop(hxmc.x64.Asm.R8);
			a.pop(hxmc.x64.Asm.RDI);
			a.pop(hxmc.x64.Asm.RSI);
			a.jmp(storeL);
			a.finish(0);
			return JitMem.emitRawBytes(a.b.b, a.b.len);
		}
		#end
		return Ptr.nil();
	}

	public static function init(mainStackPtr:Ptr) {
		stackTop = mainStackPtr;
		Heap.onCollect = collect;
		Heap.onWriteBarrier = rememberSlow;
		if (markBuf.isNull()) {
			markCap = 16384;
			markBuf = LibC.malloc((markCap * 8 : I64));
		}
		if (markRing.isNull()) markRing = LibC.malloc((MARK_RING * 8 : I64));
		if (remCtl.isNull()) {
			remCtl = LibC.malloc((24 : I64));
			var rcap = 16384;
			Mem.setPtr(remCtl, 0, LibC.malloc((rcap * 8 : I64)));
			Mem.setI32(remCtl, 8, 0);
			Mem.setI32(remCtl, 12, rcap);
		}
		if (wbStub.isNull()) wbStub = emitWbStub();
		if (flushStub.isNull() && JitMem.isAvailable()) {
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) {
				var a = new hxmc.a64.Asm();
				// Spill ALL ARM64 callee-saved GPRs (x19..x28) AND FPRs (d8..d15, used by JitA64 local pinning!)
				a.pair(false, 29, 30, hxmc.a64.Asm.SP, -160, 1);
				a.movSp(29, hxmc.a64.Asm.SP);
				a.pair(false, 19, 20, hxmc.a64.Asm.SP, 16, 0);
				a.pair(false, 21, 22, hxmc.a64.Asm.SP, 32, 0);
				a.pair(false, 23, 24, hxmc.a64.Asm.SP, 48, 0);
				a.pair(false, 25, 26, hxmc.a64.Asm.SP, 64, 0);
				a.pair(false, 27, 28, hxmc.a64.Asm.SP, 80, 0);
				for (i in 0...8) a.b.u32(0xFD000000 | ((((96 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (8 + i)); // str d(8+i), [sp, #96+i*8]
				a.movR(true, 16, 0); // x16 = cb
				a.movSp(0, hxmc.a64.Asm.SP); // x0 = curSp
				a.blr(16);
				for (i in 0...8) a.b.u32(0xFD400000 | ((((96 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (8 + i)); // ldr d(8+i), [sp, #96+i*8]
				a.pair(true, 27, 28, hxmc.a64.Asm.SP, 80, 0);
				a.pair(true, 25, 26, hxmc.a64.Asm.SP, 64, 0);
				a.pair(true, 23, 24, hxmc.a64.Asm.SP, 48, 0);
				a.pair(true, 21, 22, hxmc.a64.Asm.SP, 32, 0);
				a.pair(true, 19, 20, hxmc.a64.Asm.SP, 16, 0);
				a.pair(true, 29, 30, hxmc.a64.Asm.SP, 160, 2);
				a.ret();
				flushStub = JitMem.emitRawBytes(a.b.b, a.b.len);
			}
			#end
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) {
				var a = new hxmc.x64.Asm();
				var isWin = hxmc.Platform.os() == 2;
				a.push(hxmc.x64.Asm.RBP);
				a.movRR(8, hxmc.x64.Asm.RBP, hxmc.x64.Asm.RSP);
				a.push(hxmc.x64.Asm.RBX);
				a.push(hxmc.x64.Asm.R12);
				a.push(hxmc.x64.Asm.R13);
				a.push(hxmc.x64.Asm.R14);
				a.push(hxmc.x64.Asm.R15);
				if (isWin) {
					a.push(hxmc.x64.Asm.RSI);
					a.push(hxmc.x64.Asm.RDI);
					// 8 pushes + ret = 72 -> sub 40 (32 shadow + 8 align)
					a.movRR(8, hxmc.x64.Asm.RAX, hxmc.x64.Asm.RCX);
					a.movRR(8, hxmc.x64.Asm.RCX, hxmc.x64.Asm.RSP);
					a.aluRI(hxmc.x64.Asm.SUB, 8, hxmc.x64.Asm.RSP, 40);
					a.callR(hxmc.x64.Asm.RAX);
					a.aluRI(hxmc.x64.Asm.ADD, 8, hxmc.x64.Asm.RSP, 40);
					a.pop(hxmc.x64.Asm.RDI);
					a.pop(hxmc.x64.Asm.RSI);
				} else {
					// 6 pushes + ret = 56 -> sub 8 for 16-byte stack alignment
					a.aluRI(hxmc.x64.Asm.SUB, 8, hxmc.x64.Asm.RSP, 8);
					a.movRR(8, hxmc.x64.Asm.RAX, hxmc.x64.Asm.RDI);
					a.movRR(8, hxmc.x64.Asm.RDI, hxmc.x64.Asm.RSP);
					a.callR(hxmc.x64.Asm.RAX);
					a.aluRI(hxmc.x64.Asm.ADD, 8, hxmc.x64.Asm.RSP, 8);
				}
				a.pop(hxmc.x64.Asm.R15);
				a.pop(hxmc.x64.Asm.R14);
				a.pop(hxmc.x64.Asm.R13);
				a.pop(hxmc.x64.Asm.R12);
				a.pop(hxmc.x64.Asm.RBX);
				a.pop(hxmc.x64.Asm.RBP);
				a.ret();
				flushStub = JitMem.emitRawBytes(a.b.b, a.b.len);
			}
			#end
		}
	}

	static var forceMajor:Bool = false;

	public static function collectMajor() {
		forceMajor = true;
		collect();
	}

	public static function collect() {
		if (Heap.gcInProgress || !Heap.gcEnabled) return;
		if (!flushStub.isNull()) {
			GcStubCall.call1(flushStub, Callback.addr(collectFromSp));
		} else {
			collectFromSp(Mem.stack(8));
		}
	}

	static inline function pushGray(p:Ptr) {
		if (markTop >= markCap) growMarkStack();
		Mem.setPtr(markBuf, markTop * 8, p);
		markTop++;
	}

	@:noInline
	static function growMarkStack() {
		var ncap = markCap * 2;
		var nb = LibC.malloc((ncap * 8 : I64));
		for (i in 0...markTop) Mem.setPtr(nb, i * 8, Mem.getPtr(markBuf, i * 8));
		LibC.free(markBuf);
		markBuf = nb;
		markCap = ncap;
	}

	// Reusable scratch arrays for sweep() so GC allocates zero Haxe arrays per slab
	static var sweepSpanStarts:Array<Ptr> = [];
	static var sweepSpanEnds:Array<Ptr> = [];
	static var sweepSmallStarts:Array<Ptr> = [];
	static var sweepSmallSizes:Array<Int> = [];

	static var lastMarkedSlab:GcSlab = null;
	static var dirtySlabs:Array<GcSlab> = [];

	static function markSlabHasMarked(p:Ptr) {
		var rawI = p.toI64();
		var ls = lastMarkedSlab;
		if (ls != null) {
			var lb = ls.base.toI64();
			if (!Mem.ult(rawI, lb) && Mem.ult(rawI, lb + (ls.cap : I64))) {
				ls.hasMarked = true;
				return;
			}
		}
		var slabs = dirtySlabs;
		var lo = 0, hi = slabs.length - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >>> 1;
			var sl = slabs[mid];
			var sb = sl.base.toI64();
			if (Mem.ult(rawI, sb)) {
				hi = mid - 1;
			} else if (Mem.ult(rawI, sb + (sl.cap : I64))) {
				sl.hasMarked = true;
				lastMarkedSlab = sl;
				return;
			} else {
				lo = mid + 1;
			}
		}
	}

	public static inline function markPtr(p:Ptr) {
		if (!p.isNull()) {
			var hdr = p.add(-Val.GC_HDR);
			var m = Mem.getU8(hdr, 5);
			if (isMinor) {
				if (m == 0) {
					Mem.setI8(hdr, 5, 1);
					markSlabHasMarked(p);
					if (Mem.getU8(hdr, 4) != Val.GC_STR) pushGray(p);
				}
			} else {
				if ((m & 1) == 0) {
					Mem.setI8(hdr, 5, m | 1);
					if (Mem.getU8(hdr, 4) != Val.GC_STR) pushGray(p);
				}
			}
		}
	}

	public static inline function markVal(v:I64) {
		var t = Val.tagOf(v);
		if (t >= Val.T_CELL && t <= Val.T_STR) {
			var p = Val.asPtr(v);
			if (t == Val.T_STR) {
				var hdr = p.add(-Val.GC_HDR);
				var m = Mem.getU8(hdr, 5);
				if (isMinor) {
					if (m == 0) {
						Mem.setI8(hdr, 5, 1);
						markSlabHasMarked(p);
						if (Mem.getU8(hdr, 4) == Val.GC_ROPE) pushGray(p);
					}
				} else if ((m & 1) == 0) {
					Mem.setI8(hdr, 5, m | 1);
					if (Mem.getU8(hdr, 4) == Val.GC_ROPE) pushGray(p);
				}
			} else {
				markPtr(p);
			}
		} else if (t == Val.T_SPEC && (v & Val.PTR_MASK()) > (5 : I64)) {
			markPtr(Val.asPtr(v));
		}
	}

	static inline function markPtrMajor(p:Ptr) {
		if (!p.isNull()) {
			var hdr = p.add(-Val.GC_HDR);
			var m = Mem.getU8(hdr, 5);
			if ((m & 1) == 0) {
				Mem.setI8(hdr, 5, m | 1);
				if (Mem.getU8(hdr, 4) != Val.GC_STR) pushGray(p);
			}
		}
	}

	// First visit of an unmarked array during a major drain (mark bit already set by the caller):
	// push it, or for a primitive-only array with no own props mark its proto inline.
	@:noInline
	static function markNewArrMajor(p:Ptr) {
		var ak = Mem.getI32(p, Val.ARR_KIND);
		if (ak != Val.ELEM_VAL && ak != Val.ELEM_HOLEY && Mem.getPtr(p, Val.ARR_PROPS).isNull() && (Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) == 0) {
			// Primitive-only array with no own props: mark proto inline if non-default, skip markBuf!
			var pv = Mem.getI64(p, Val.ARR_PROTO);
			if (pv != Rt.arrProto) {
				var pt = Val.tagOf(pv);
				if (pt >= Val.T_CELL && pt <= Val.T_STR) {
					var pp = Val.asPtr(pv);
					var ph = pp.add(-Val.GC_HDR);
					var pm = Mem.getU8(ph, 5);
					if ((pm & 1) == 0) {
						Mem.setI8(ph, 5, pm | 1);
						if (pt != Val.T_STR) pushGray(pp);
					}
				}
			}
		} else {
			pushGray(p);
		}
	}

	static inline function markValMajor(v:I64) {
		var t = Val.tagOf(v);
		if (t >= Val.T_CELL && t <= Val.T_STR) {
			var p = Val.asPtr(v);
			var hdr = p.add(-Val.GC_HDR);
			var m = Mem.getU8(hdr, 5);
			if ((m & 1) == 0) {
				Mem.setI8(hdr, 5, m | 1);
				// Leaf string: never push to markBuf (a rope is not a leaf)
				if (t == Val.T_ARR) markNewArrMajor(p);
				else if (t != Val.T_STR || Mem.getU8(hdr, 4) == Val.GC_ROPE) pushGray(p);
			}
		} else if (t == Val.T_SPEC && (v & Val.PTR_MASK()) > (5 : I64)) {
			markPtrMajor(Val.asPtr(v));
		}
	}

	static inline function setBit(bm:Ptr, bitIdx:Int) {
		var byteIdx = bitIdx >>> 3;
		Mem.setI8(bm, byteIdx, Mem.getU8(bm, byteIdx) | (1 << (bitIdx & 7)));
	}

	static inline function clearBit(bm:Ptr, bitIdx:Int) {
		var byteIdx = bitIdx >>> 3;
		Mem.setI8(bm, byteIdx, Mem.getU8(bm, byteIdx) & ~(1 << (bitIdx & 7)));
	}

	static inline function getBit(bm:Ptr, bitIdx:Int):Bool {
		return (Mem.getU8(bm, bitIdx >>> 3) & (1 << (bitIdx & 7))) != 0;
	}

	static function buildSlabBitmap(slab:GcSlab) {
		Mem.zero(slab.bitmap, (slab.bitmapBytes : I64));
		var cur = slab.base;
		var end = slab.used;
		var baseI = slab.base.toI64();
		var pfEnd = end.toI64() - (SWEEP_AHEAD : I64);
		var touch = 0;
		while (Mem.ult(cur.toI64(), end.toI64())) {
			touch += touchAhead(cur, pfEnd);
			var sz = Mem.getI32(cur, 0);
			if (sz <= 0) break;
			var kind = Mem.getU8(cur, 4);
			if (kind != Val.GC_FREE) {
				var off = (cur.toI64() - baseI).toInt();
				setBit(slab.bitmap, off >>> 3);
			}
			cur = cur.add(sz);
		}
		sweepTouch += touch;
		slab.bmValid = true;
	}

	static function buildDirtySpansBitmap(slab:GcSlab) {
		var baseI = slab.base.toI64();
		var bm = slab.bitmap;
		var touch = 0;
		for (sp in slab.dirtySpans) {
			var cur = sp.base;
			var end = sp.isTail ? slab.used : sp.limit;
			if (!Mem.ult(cur.toI64(), end.toI64())) continue;
			var startBit = ((cur.toI64() - baseI).toInt()) >>> 3;
			var endBit = ((end.toI64() - baseI).toInt()) >>> 3;
			var b0 = startBit >>> 3;
			var b1 = (endBit + 7) >>> 3;
			if (b1 > slab.bitmapBytes) b1 = slab.bitmapBytes;
			if (b1 > b0) Mem.zero(bm.add(b0), (b1 - b0 : I64));
			var pfEnd = end.toI64() - (SWEEP_AHEAD : I64);
			while (Mem.ult(cur.toI64(), end.toI64())) {
				touch += touchAhead(cur, pfEnd);
				var sz = Mem.getI32(cur, 0);
				if (sz <= 0) break;
				if (Mem.getU8(cur, 4) != Val.GC_FREE) {
					var off = (cur.toI64() - baseI).toInt();
					setBit(bm, off >>> 3);
				}
				cur = cur.add(sz);
			}
		}
		sweepTouch += touch;
		slab.dirtyBmValid = true;
	}

	static function markConservative(raw:Ptr) {
		var rawI = raw.toI64();
		if ((rawI & (7 : I64)) != (0 : I64)) return;
		if (Mem.ult(rawI, Heap.minSlabAddr) || !Mem.ult(rawI, Heap.maxSlabAddr)) return;
		var slabs = Heap.slabs;
		var loIdx = 0;
		var hiIdx = slabs.length - 1;
		while (loIdx <= hiIdx) {
			var mid = (loIdx + hiIdx) >>> 1;
			var slab = slabs[mid];
			var base = slab.base.toI64();
			if (Mem.ult(rawI, base)) {
				hiIdx = mid - 1;
			} else {
				var hi = slab.used.toI64();
				if (Mem.ult(rawI, hi)) {
					if (isMinor && !slab.dirty) return;
					var lo = base + (Val.GC_HDR : I64);
					if (!Mem.ult(rawI, lo)) {
						if (isMinor && slab.hasOld) {
							var inDirty = false;
							for (sp in slab.dirtySpans) {
								var sLo = sp.base.toI64() + (Val.GC_HDR : I64);
								var sHi = (sp.isTail ? slab.used : sp.limit).toI64();
								if (!Mem.ult(rawI, sLo) && Mem.ult(rawI, sHi)) { inDirty = true; break; }
							}
							if (!inDirty) return;
						}
						var m = Mem.getU8(raw, -3);
						if (isMinor ? (m != 0) : ((m & 1) != 0)) return;
						if (isMinor && slab.hasOld && !slab.bmValid) {
							if (!slab.dirtyBmValid) buildDirtySpansBitmap(slab);
						} else if (!slab.bmValid) {
							buildSlabBitmap(slab);
						}
						var hdrOff = (rawI - lo).toInt();
						if (getBit(slab.bitmap, hdrOff >>> 3)) {
							markPtr(raw);
						}
					}
					return;
				}
				if (Mem.ult(rawI, base + (slab.cap : I64))) return;
				loIdx = mid + 1;
			}
		}
	}

	static function scanCStack(curSp:Ptr) {
		if (stackTop.isNull() || curSp.isNull()) return;
		var lo = curSp.toI64();
		var hi = stackTop.toI64();
		if (Mem.ult(hi, lo)) { var t = lo; lo = hi; hi = t; }
		lo = lo & ~((7 : I64));
		var addr = lo;
		while (Mem.ult(addr, hi)) {
			var w = Mem.getI64(Ptr.ofI64(addr), 0);
			if (Val.isPtr(w)) {
				markConservative(Val.asPtr(w));
			} else if ((w & (7 : I64)) == (0 : I64) && w != (0 : I64)) {
				markConservative(Ptr.ofI64(w));
			}
			addr += (8 : I64);
		}
	}

	static function traceExactRoots() {
		// 1. Heap fixed roots (emptyStr, ascii1, Shape keys — immutable once promoted to OLD!)
		if (!isMinor) {
			markPtr(Heap.emptyStr);
			if (!Heap.ascii1.isNull()) {
				for (c in 0...128) markPtr(Mem.getPtr(Heap.ascii1, c * 8));
			}
			for (sh in Heap.allShapes) {
				var k = Mem.getPtr(sh, Val.SH_KEY);
				if (!k.isNull()) markPtr(k);
			}
		} else {
			var nsh = Heap.allShapes.length;
			for (si in Heap.youngShapeStart...nsh) {
				var k = Mem.getPtr(Heap.allShapes[si], Val.SH_KEY);
				if (!k.isNull()) markPtr(k);
			}
		}

		// 2. Ir globals
		if (!Ir.globals.isNull()) {
			var gn = Ir.globalNames.length;
			for (i in 0...gn) markVal(Mem.getI64(Ir.globals, i * 8));
		}

		// 3. Ir.protos constants (immutable once OLD!) & inline caches
		inline function traceProto(p:Proto) {
			var scanConst = !isMinor || !p.constsOld;
			if (scanConst && !p.consts.isNull()) {
				for (i in 0...p.constsLen) markVal(Mem.getI64(p.consts, i * 8));
			}
			if (!p.propIcs.isNull()) {
				for (i in 0...p.propIcLen) {
					var ic = p.propIcs.add(i * Val.PIC_SIZE);
					if (scanConst) markPtr(Mem.getPtr(ic, Val.PIC_NAME));
					var cnt = Mem.getI32(ic, Val.PIC_COUNT);
					if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
					for (k in 0...cnt) {
						var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
						if (Mem.getI32(ic, off + 4) == -1) {
							markVal(Mem.getI64(ic, off + 8));
						}
					}
				}
			}
			if (scanConst) p.constsOld = true;
			if (!p.callIcs.isNull()) {
				for (i in 0...p.callIcLen) {
					var cic = p.callIcs.add(i * Val.CIC_SIZE);
					markPtr(Mem.getPtr(cic, Val.CIC_FN));
					var m = Mem.getI64(cic, Val.CIC_METHOD);
					if (m != (0 : I64)) markVal(m);
				}
			}
			if (!p.elemIcs.isNull()) {
				for (i in 0...p.elemIcLen) {
					var eic = p.elemIcs.add(i * Val.EIC_SIZE);
					var oc = Mem.getI32(eic, Val.EIC_OCOUNT);
					if (oc > Val.EIC_MAX_WAYS) oc = Val.EIC_MAX_WAYS;
					for (k in 0...oc) {
						markPtr(Mem.getPtr(eic, Val.EIC_WAYS + k * Val.EIC_WAY_SIZE + 8));
					}
				}
			}
		}
		if (!isMinor) {
			for (p in Ir.protos) traceProto(p);
		} else {
			var np = Ir.protos.length;
			for (pi in youngProtoStart...np) traceProto(Ir.protos[pi]);
			for (dp in Heap.dirtyIcVals) markPtr(dp);
		}

		// 4. JIT-embedded pinned Vals
		for (v in jitPinnedVals) markVal(v);

		// 5. Rt static roots
		Rt.traceRoots(markVal, markPtr);

		// 6. Vm register stack (conservative via bitmap in case temp/dead slots hold old Vals) + curNewTarget
		if (!Vm.regStack.isNull()) {
			for (i in 0...Vm.regTop) {
				var w = Mem.getI64(Vm.regStack, i * 8);
				if (Val.isPtr(w)) markConservative(Val.asPtr(w));
			}
		}
		markVal(Vm.getNewTarget());
	}

	static function traceObjectFields(p:Ptr) {
		var hdr = p.add(-Val.GC_HDR);
		var kind = Mem.getU8(hdr, 4);
		switch kind {
			case Val.GC_OBJ:
				markVal(Mem.getI64(p, Val.OBJ_PROTO));
				var sid = Mem.getI32(p, Val.OBJ_SHAPE_ID);
				if (sid == 0) {
					markPtr(Mem.getPtr(p, Val.OBJ_SHAPE)); // GC_DICT
					var cap = Mem.getI32(p, Val.OBJ_CAP);
					if ((cap & 0x40000000) == 0 && cap > 0) {
						var el = Mem.getPtr(p, Val.OBJ_OVERFLOW);
						if (!el.isNull()) {
							for (i in 0...cap) markVal(Mem.getI64(el, i * 8));
						}
					}
				} else {
					var sh = Mem.getPtr(p, Val.OBJ_SHAPE);
					if (!sh.isNull()) {
						var cnt = Mem.getI32(sh, Val.SH_COUNT);
						var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
						var inl = cnt < inlN ? cnt : inlN;
						for (i in 0...inl) markVal(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
						if (cnt > inlN) {
							var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
							if (!ov.isNull()) {
								var ovn = cnt - inlN;
								for (i in 0...ovn) markVal(Mem.getI64(ov, i * 8));
							}
						}
					}
				}
			case Val.GC_ARR:
				markVal(Mem.getI64(p, Val.ARR_PROTO));
				markPtr(Mem.getPtr(p, Val.ARR_PROPS));
				if ((Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0) markVal(Mem.getI64(p, Val.ARR_BUF));
				var ak = Mem.getI32(p, Val.ARR_KIND);
				if (ak == Val.ELEM_VAL || ak == Val.ELEM_HOLEY) {
					var len = Mem.getI32(p, Val.ARR_LEN);
					var data = Mem.getPtr(p, Val.ARR_DATA);
					if (!data.isNull()) {
						for (i in 0...len) markVal(Mem.getI64(data, i * 8));
					}
				}
			case Val.GC_FN:
				markPtr(Mem.getPtr(p, Val.FN_UPVALS));
				markPtr(Mem.getPtr(p, Val.FN_PROPS));
				markVal(Mem.getI64(p, Val.FN_CTOR_PROTO));
				markVal(Mem.getI64(p, Val.FN_PROTO));
				markVal(Mem.getI64(p, Val.FN_HOME));
			case Val.GC_CELL:
				markVal(Mem.getI64(p, 0));
			case Val.GC_DICT:
				var cap = Mem.getI32(p, Val.DICT_MASK) + 1;
				var entries = Mem.getPtr(p, Val.DICT_ENTRIES);
				if (!entries.isNull()) {
					for (i in 0...cap) {
						var k = Mem.getPtr(entries, i * 16);
						if (!k.isNull() && k.toI64() != (1 : I64)) {
							markPtr(k);
							markVal(Mem.getI64(entries, i * 16 + 8));
						}
					}
				}
				var oc = Mem.getI32(p, Val.DICT_OCOUNT);
				var ord = Mem.getPtr(p, Val.DICT_ORDER);
				if (!ord.isNull()) {
					for (i in 0...oc) markPtr(Mem.getPtr(ord, i * 8));
				}
			case Val.GC_UPVALS:
				var n = (Mem.getI32(hdr, 0) - Val.GC_HDR) >>> 3;
				for (i in 0...n) markPtr(Mem.getPtr(p, i * 8));
			case Val.GC_ITER:
				markVal(Mem.getI64(p, 0));
				markVal(Mem.getI64(p, 8));
			case Val.GC_SYM:
				var d = Mem.getPtr(p, Val.SYM_DESC);
				if (!d.isNull()) markPtr(d);
				var gk = Mem.getPtr(p, Val.SYM_GKEY);
				if (!gk.isNull()) markPtr(gk);
			case Val.GC_ROPE:
				markPtr(Mem.getPtr(p, Val.STR_ROPE_L));
				markPtr(Mem.getPtr(p, Val.STR_ROPE_R));
			case _: // GC_STR is leaf
		}
	}

	// Major marking pops objects in no address order, so each one is a likely cache miss. Popped
	// objects wait in a small FIFO ring before they are scanned; their kind byte is read as they
	// enter it, which starts the miss early. The marked set is the same, only the visit order moves.
	static inline var MARK_RING = 8;
	static var markRing:Ptr = Ptr.nil();
	static var markTouch:Int = 0;

	static function drainMarkStackMajor() {
		var objProto = Rt.objProto;
		var arrProto = Rt.arrProto;
		var ring = markRing;
		var rHead = 0;
		var rCount = 0;
		var touch = 0;
		while (true) {
			var p:Ptr;
			if (markTop > 0) {
				markTop--;
				var q = Mem.getPtr(markBuf, markTop * 8);
				touch += Mem.getU8(q, -4);
				if (rCount < MARK_RING) {
					Mem.setPtr(ring, ((rHead + rCount) & (MARK_RING - 1)) * 8, q);
					rCount++;
					continue;
				}
				p = Mem.getPtr(ring, rHead * 8);
				Mem.setPtr(ring, rHead * 8, q);
				rHead = (rHead + 1) & (MARK_RING - 1);
			} else if (rCount > 0) {
				p = Mem.getPtr(ring, rHead * 8);
				rHead = (rHead + 1) & (MARK_RING - 1);
				rCount--;
			} else {
				break;
			}
			var hdr = p.add(-Val.GC_HDR);
			var kind = Mem.getU8(hdr, 4);
			if (kind == Val.GC_OBJ) {
				var op = Mem.getI64(p, Val.OBJ_PROTO);
				if (op != objProto) markValMajor(op);
				var sc = Mem.getI64(p, Val.OBJ_SHAPE_ID);
				var sid = sc.toInt();
				if (sid != 0) {
					var sh = Mem.getPtr(p, Val.OBJ_SHAPE);
					var cnt = Mem.getI32(sh, Val.SH_COUNT);
					var cap = (sc >>> 32).toInt();
					if (cap == 0) {
						if (cnt == 2) {
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE));
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE + 8));
						} else if (cnt == 4) {
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE));
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE + 8));
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE + 16));
							markValMajor(Mem.getI64(p, Val.OBJ_INLINE + 24));
						} else {
							for (i in 0...cnt) markValMajor(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
						}
					} else {
						var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
						for (i in 0...inlN) markValMajor(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
						var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
						if (!ov.isNull()) {
							var ovn = cnt - inlN;
							for (i in 0...ovn) markValMajor(Mem.getI64(ov, i * 8));
						}
					}
				} else {
					markPtrMajor(Mem.getPtr(p, Val.OBJ_SHAPE));
					var cap = (sc >>> 32).toInt();
					if ((cap & 0x40000000) == 0 && cap > 0) {
						var el = Mem.getPtr(p, Val.OBJ_OVERFLOW);
						if (!el.isNull()) {
							for (i in 0...cap) markValMajor(Mem.getI64(el, i * 8));
						}
					}
				}
			} else if (kind == Val.GC_ARR) {
				var ap = Mem.getI64(p, Val.ARR_PROTO);
				if (ap != arrProto) markValMajor(ap);
				var pr = Mem.getPtr(p, Val.ARR_PROPS);
				if (!pr.isNull()) markPtrMajor(pr);
				if ((Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0) markValMajor(Mem.getI64(p, Val.ARR_BUF));
				var ak = Mem.getI32(p, Val.ARR_KIND);
				if (ak == Val.ELEM_VAL || ak == Val.ELEM_HOLEY) {
					var len = Mem.getI32(p, Val.ARR_LEN);
					var data = Mem.getPtr(p, Val.ARR_DATA);
					if (!data.isNull()) {
						for (i in 0...len) markValMajor(Mem.getI64(data, i * 8));
					}
				}
			} else {
				traceObjectFields(p);
			}
		}
		markTouch += touch;
	}

	// Slab range of lastMarkedSlab as seen by markNewMinor (refreshed when markSlabHasMarked moves it).
	static var minorSlabBase:I64 = (0 : I64);
	static var minorSlabEnd:I64 = (0 : I64);

	// First visit of an unmarked young object during a minor drain: the rare part of markValMinor,
	// kept out of line so that the drain loop's common case (already marked) stays small.
	@:noInline
	static function markNewMinor(tp:Ptr, t:Int) {
		Mem.setI8(tp, 5 - Val.GC_HDR, 1);
		var rawI = tp.toI64();
		if (Mem.ult(rawI, minorSlabBase) || !Mem.ult(rawI, minorSlabEnd)) {
			markSlabHasMarked(tp);
			if (lastMarkedSlab != null) {
				minorSlabBase = lastMarkedSlab.base.toI64();
				minorSlabEnd = minorSlabBase + (lastMarkedSlab.cap : I64);
			}
		}
		if (t != Val.T_STR) {
			if (t == Val.T_ARR) {
				var ak = Mem.getI32(tp, Val.ARR_KIND);
				if (ak != Val.ELEM_VAL && ak != Val.ELEM_HOLEY && Mem.getPtr(tp, Val.ARR_PROPS).isNull() && (Mem.getI32(tp, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) == 0) {
					var ap = Mem.getI64(tp, Val.ARR_PROTO);
					if (ap != Rt.arrProto) markVal(ap);
				} else {
					pushGray(tp);
				}
			} else {
				pushGray(tp);
			}
		} else if (Mem.getU8(tp, 4 - Val.GC_HDR) == Val.GC_ROPE) {
			pushGray(tp);
		}
	}

	static function drainMarkStackMinor() {
		var objProto = Rt.objProto;
		var arrProto = Rt.arrProto;
		minorSlabBase = (0 : I64);
		minorSlabEnd = (0 : I64);
		if (lastMarkedSlab != null) {
			minorSlabBase = lastMarkedSlab.base.toI64();
			minorSlabEnd = minorSlabBase + (lastMarkedSlab.cap : I64);
		}
		inline function markValMinor(v:I64) {
			var t = (v >>> 48).toInt() & 0xFFFF;
			if (t >= Val.T_CELL && t <= Val.T_STR) {
				var tp = Val.asPtr(v);
				if (Mem.getU8(tp, 5 - Val.GC_HDR) == 0) markNewMinor(tp, t);
			} else if (t == Val.T_SPEC && (v & Val.PTR_MASK()) > (5 : I64)) {
				markPtr(Val.asPtr(v));
			}
		}
		while (markTop > 0) {
			markTop--;
			var p = Mem.getPtr(markBuf, markTop * 8);
			var hdr = p.add(-Val.GC_HDR);
			var kind = Mem.getU8(hdr, 4);
			if (kind == Val.GC_OBJ) {
				var op = Mem.getI64(p, Val.OBJ_PROTO);
				if (op != objProto) markValMinor(op);
				var sc = Mem.getI64(p, Val.OBJ_SHAPE_ID);
				var sid = sc.toInt();
				if (sid != 0) {
					var sh = Mem.getPtr(p, Val.OBJ_SHAPE);
					var cnt = Mem.getI32(sh, Val.SH_COUNT);
					var cap = (sc >>> 32).toInt();
					if (cap == 0) {
						if (cnt == 2) {
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE));
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE + 8));
						} else if (cnt == 4) {
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE));
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE + 8));
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE + 16));
							markValMinor(Mem.getI64(p, Val.OBJ_INLINE + 24));
						} else {
							for (i in 0...cnt) markValMinor(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
						}
					} else {
						var inlN = Mem.getU8(sh, Val.SH_INLINE_N);
						for (i in 0...inlN) markValMinor(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
						var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
						if (!ov.isNull()) {
							var ovn = cnt - inlN;
							for (i in 0...ovn) markValMinor(Mem.getI64(ov, i * 8));
						}
					}
				} else {
					markPtr(Mem.getPtr(p, Val.OBJ_SHAPE));
					var cap = (sc >>> 32).toInt();
					if ((cap & 0x40000000) == 0 && cap > 0) {
						var el = Mem.getPtr(p, Val.OBJ_OVERFLOW);
						if (!el.isNull()) {
							for (i in 0...cap) markValMinor(Mem.getI64(el, i * 8));
						}
					}
				}
			} else if (kind == Val.GC_ARR) {
				var ap = Mem.getI64(p, Val.ARR_PROTO);
				if (ap != arrProto) markValMinor(ap);
				var pr = Mem.getPtr(p, Val.ARR_PROPS);
				if (!pr.isNull()) markPtr(pr);
				if ((Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0) markValMinor(Mem.getI64(p, Val.ARR_BUF));
				var ak = Mem.getI32(p, Val.ARR_KIND);
				if (ak == Val.ELEM_VAL || ak == Val.ELEM_HOLEY) {
					var len = Mem.getI32(p, Val.ARR_LEN);
					var data = Mem.getPtr(p, Val.ARR_DATA);
					if (!data.isNull()) {
						for (i in 0...len) markValMinor(Mem.getI64(data, i * 8));
					}
				}
			} else {
				traceObjectFields(p);
			}
		}
	}

	static function drainMarkStack() {
		if (!isMinor) { drainMarkStackMajor(); return; }
		drainMarkStackMinor();
	}

	static function scanRememberedSet() {
		var rtop = Mem.getI32(remCtl, 8);
		if (rtop == 0) return;
		var rbuf = Mem.getPtr(remCtl, 0);
		for (i in 0...rtop) {
			var p = Mem.getPtr(rbuf, i * 8);
			Mem.setI8(p, -3, 2); // clear GC_REM, keep GC_OLD
			traceObjectFields(p);
		}
		Mem.setI32(remCtl, 8, 0);
	}

	static function finalizeDeadObject(hdr:Ptr, kind:Int) {
		var p = hdr.add(Val.GC_HDR);
		var freedExt = liveExtSize(p, kind);
		if (freedExt > 0) {
			Heap.extBytesSinceGC -= (freedExt : I64);
			if (Heap.extBytesSinceGC < (0 : I64)) Heap.extBytesSinceGC = (0 : I64);
		}
		switch kind {
			case Val.GC_OBJ:
				var sid = Mem.getI32(p, Val.OBJ_SHAPE_ID);
				if (sid != 0 || ((Mem.getI32(p, Val.OBJ_CAP) & 0x40000000) == 0 && Mem.getI32(p, Val.OBJ_CAP) > 0)) {
					var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
					if (!ov.isNull()) Heap.rawFree(ov);
				}
				if ((Mem.getU16(hdr, 6) & 5) != 0 && Heap.onSweepDeadObj != null) {
					Heap.onSweepDeadObj(p);
				}
			case Val.GC_ARR:
				if (ProxyRt.hasWeak && (Mem.getU16(hdr, 6) & 1) != 0) ProxyRt.onSweepDeadKey(p);
				if ((Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) == 0) {
					var d = Mem.getPtr(p, Val.ARR_DATA);
					if (!d.isNull() && d != p.add(Val.ARR_INLINE)) Heap.rawFree(d);
				}
			case Val.GC_FN:
				if (ProxyRt.hasWeak && (Mem.getU16(hdr, 6) & 1) != 0) ProxyRt.onSweepDeadKey(p);
			case Val.GC_DICT:
				var e = Mem.getPtr(p, Val.DICT_ENTRIES);
				if (!e.isNull()) Heap.rawFree(e);
				var o = Mem.getPtr(p, Val.DICT_ORDER);
				if (!o.isNull()) Heap.rawFree(o);
				var at = Mem.getPtr(p, Val.DICT_ATTRS);
				if (!at.isNull()) Heap.rawFree(at);
			case _:
		}
	}

	static inline function liveExtSize(p:Ptr, kind:Int):Int {
		return switch kind {
			case Val.GC_OBJ:
				var sid = Mem.getI32(p, Val.OBJ_SHAPE_ID);
				var cap = Mem.getI32(p, Val.OBJ_CAP);
				(sid != 0 || (cap & 0x40000000) == 0) ? (cap & 0x3FFFFFFF) * 8 : 0;
			case Val.GC_ARR:
				if ((Mem.getI32(p, Val.ARR_FLAGS) & Val.ARR_FLAG_SHARED) != 0) 0 else {
					var d = Mem.getPtr(p, Val.ARR_DATA);
					d.isNull() || d == p.add(Val.ARR_INLINE) ? 0 : Mem.getI32(p, Val.ARR_CAP) * Heap.elemSize(Mem.getI32(p, Val.ARR_KIND));
				}
			case Val.GC_DICT:
				(Mem.getI32(p, Val.DICT_MASK) + 1) * (Mem.getPtr(p, Val.DICT_ATTRS).isNull() ? 16 : 17) + Mem.getI32(p, Val.DICT_OCAP) * 8;
			case _: 0;
		};
	}

	static function filterMinorSpans(arr:Array<GcSpan>):Array<GcSpan> {
		var out:Array<GcSpan> = [];
		for (sp in arr) {
			var sl = sp.slab;
			if (!sl.dirty || sl.hasOld) {
				out.push(sp);
			} else if (!sl.dirtyLo.isNull()) {
				var sLo = sp.base.toI64();
				var sHi = sp.limit.toI64();
				var dLo = sl.dirtyLo.toI64();
				var dHi = sl.dirtyHi.toI64();
				if (!Mem.ult(dLo, sHi) || !Mem.ult(sLo, dHi)) out.push(sp);
			}
		}
		return out;
	}

	// Sweep walks are a chain of dependent header loads (each object's size gives the next address),
	// so they run at memory latency. Reading a byte SWEEP_AHEAD bytes further on, which the walk will
	// reach anyway, starts that miss early. Only addresses below the walk's end are touched.
	static inline var SWEEP_AHEAD = 1024;
	static var sweepTouch:Int = 0;

	static inline function touchAhead(cur:Ptr, pfEnd:I64):Int {
		return Mem.ult(cur.toI64(), pfEnd) ? Mem.getU8(cur, SWEEP_AHEAD) : 0;
	}

	// Outputs of sweepRangeMajor (read once per slab by sweep()).
	static var swLive:I64 = (0 : I64);
	static var swReclaimed:I64 = (0 : I64);

	// Close a free run [runStart, end) found by a major sweep of a slab with no external storage:
	// write its GC_FREE header and remember it as a >=16KB span or a small hole, as sweep() does.
	@:noInline
	static function closeRunMajor(runStart:Ptr, end:Ptr) {
		var rsz = (end.toI64() - runStart.toI64()).toInt();
		Mem.setI32(runStart, 0, rsz);
		Mem.setI32(runStart, 4, 0); // GC_FREE
		if (rsz >= Heap.MIN_SPAN) {
			sweepSpanStarts.push(runStart);
			sweepSpanEnds.push(end);
		} else if (rsz >= 56 && sweepSpanStarts.length == 0) {
			sweepSmallStarts.push(runStart);
			sweepSmallSizes.push(rsz);
		}
	}

	// The major-GC walk of [cur, end) for a slab without external storage (!slab.hasExt): the same
	// per-object work as the general loop in sweep(), kept in a small function so that its few
	// variables stay in registers. Returns the pending free run start (or nil); live and reclaimed
	// byte counts go to swLive / swReclaimed.
	// Close a free run of a minor sweep: write its GC_FREE header; >=16KB runs become spans.
	@:noInline
	static function closeRunMinor(runStart:Ptr, end:Ptr) {
		var rsz = (end.toI64() - runStart.toI64()).toInt();
		Mem.setI32(runStart, 0, rsz);
		Mem.setI32(runStart, 4, 0); // GC_FREE
		if (rsz >= Heap.MIN_SPAN) {
			sweepSpanStarts.push(runStart);
			sweepSpanEnds.push(end);
		}
	}

	static var swPromoted:I64 = (0 : I64);

	// Dead object in a slab with external storage: free what it owns (the checks the general loop
	// in sweep() makes before calling finalizeDeadObject).
	@:noInline
	static function finalizeDeadExt(cur:Ptr, kind:Int) {
		if (kind == Val.GC_OBJ) {
			if (Mem.getI32(cur, Val.GC_HDR + Val.OBJ_CAP) != 0 || (Mem.getU16(cur, 6) & 5) != 0) finalizeDeadObject(cur, kind);
		} else if (kind == Val.GC_ARR) {
			var d = Mem.getPtr(cur, Val.GC_HDR + Val.ARR_DATA);
			if (!d.isNull() && d != cur.add(Val.GC_HDR + Val.ARR_INLINE)) finalizeDeadObject(cur, kind);
		} else if (kind == Val.GC_DICT) {
			finalizeDeadObject(cur, kind);
		}
	}

	static var swLiveExt:I64 = (0 : I64);
	static var swHasExt:Bool = false;

	// Live object of a major sweep in a slab with external storage: account its external bytes.
	@:noInline
	static function liveExtMajor(cur:Ptr, kind:Int) {
		if (kind == Val.GC_OBJ) {
			if (Mem.getI32(cur, Val.GC_HDR + Val.OBJ_CAP) != 0 || (Mem.getU16(cur, 6) & 5) != 0) {
				swLiveExt += (liveExtSize(cur.add(Val.GC_HDR), kind) : I64);
				swHasExt = true;
			}
		} else if (kind == Val.GC_ARR) {
			var d = Mem.getPtr(cur, Val.GC_HDR + Val.ARR_DATA);
			if (!d.isNull() && d != cur.add(Val.GC_HDR + Val.ARR_INLINE)) {
				var es = liveExtSize(cur.add(Val.GC_HDR), kind);
				swLiveExt += (es : I64);
				if (es > 0) swHasExt = true;
			}
		} else if (kind == Val.GC_DICT) {
			var es = liveExtSize(cur.add(Val.GC_HDR), kind);
			swLiveExt += (es : I64);
			if (es > 0) swHasExt = true;
		}
	}

	// The minor-GC walk of [cur, end), as the general loop in sweep() does it: promote survivors,
	// clear dead objects' bitmap bits (when bmValid), free dead objects' external storage (when
	// ext), coalesce free runs. Outputs as sweepRangeMajor, plus swPromoted; swLive counts all live
	// bytes. Specialized by the wrappers below so that each loop keeps its variables in registers.
	static inline function sweepRangeMinorImpl(cur:Ptr, end:Ptr, bm:Ptr, baseI:I64, bmValid:Bool, ext:Bool):Ptr {
		var live:I64 = (0 : I64);
		var prom:I64 = (0 : I64);
		var recl:I64 = (0 : I64);
		var runStart = Ptr.nil();
		var endI = end.toI64();
		var pfEnd = endI - (SWEEP_AHEAD : I64);
		var touch = 0;
		var stop = false;
		while (!stop && Mem.ult(cur.toI64(), endI)) {
			touch += touchAhead(cur, pfEnd);
			var h = Mem.getI64(cur, 0);
			var sz = h.toInt();
			if (sz <= 0) break;
			var hi = (h >>> 32).toInt();
			if ((hi & 0xFF00) != 0 && (hi & 0xFF) != Val.GC_FREE) {
				if ((hi & 0xFF00) == 0x100) {
					Mem.setI8(cur, 5, 2); // promote young -> OLD
					prom += (sz : I64);
				}
				live += (sz : I64);
				cur = cur.add(sz);
				continue;
			}
			// A free run starts here: walk it to the next live object (or the end).
			var rs = cur;
			while (true) {
				if ((hi & 0xFF) != Val.GC_FREE) {
					if (bmValid) clearBit(bm, ((cur.toI64() - baseI).toInt()) >>> 3);
					if (ext) finalizeDeadExt(cur, hi & 0xFF);
					recl += (sz : I64);
				}
				cur = cur.add(sz);
				if (!Mem.ult(cur.toI64(), endI)) {
					runStart = rs;
					stop = true;
					break;
				}
				touch += touchAhead(cur, pfEnd);
				h = Mem.getI64(cur, 0);
				sz = h.toInt();
				if (sz <= 0) {
					runStart = rs;
					stop = true;
					break;
				}
				hi = (h >>> 32).toInt();
				if ((hi & 0xFF00) != 0 && (hi & 0xFF) != Val.GC_FREE) break;
			}
			if (!stop) closeRunMinor(rs, cur);
		}
		swLive = live;
		swPromoted = prom;
		swReclaimed = recl;
		sweepTouch += touch;
		return runStart;
	}

	@:noInline
	static function sweepRangeMinor(cur:Ptr, end:Ptr, bm:Ptr, baseI:I64, bmValid:Bool):Ptr {
		return sweepRangeMinorImpl(cur, end, bm, baseI, bmValid, false);
	}

	@:noInline
	static function sweepRangeMinorExt(cur:Ptr, end:Ptr, bm:Ptr, baseI:I64, bmValid:Bool):Ptr {
		return sweepRangeMinorImpl(cur, end, bm, baseI, bmValid, true);
	}

	// The major-GC walk of [cur, end): clear marks of survivors, free dead objects' external storage
	// and account survivors' (when ext: swLiveExt / swHasExt), coalesce free runs. Returns the pending
	// free run start (or nil); live and reclaimed byte counts go to swLive / swReclaimed.
	static inline function sweepRangeMajorImpl(cur:Ptr, end:Ptr, ext:Bool):Ptr {
		var live:I64 = (0 : I64);
		var recl:I64 = (0 : I64);
		var runStart = Ptr.nil();
		var endI = end.toI64();
		var pfEnd = endI - (SWEEP_AHEAD : I64);
		var touch = 0;
		var stop = false;
		while (!stop && Mem.ult(cur.toI64(), endI)) {
			touch += touchAhead(cur, pfEnd);
			var h = Mem.getI64(cur, 0);
			var sz = h.toInt();
			if (sz <= 0) break;
			var hi = (h >>> 32).toInt();
			if ((hi & 0x100) != 0 && (hi & 0xFF) != Val.GC_FREE) {
				Mem.setI8(cur, 5, 2); // clear MARK/REM, keep OLD
				live += (sz : I64);
				if (ext) liveExtMajor(cur, hi & 0xFF);
				cur = cur.add(sz);
				continue;
			}
			// A free run starts here: walk it to the next live object (or the end).
			var rs = cur;
			while (true) {
				if ((hi & 0xFF) != Val.GC_FREE) {
					if (ext) finalizeDeadExt(cur, hi & 0xFF);
					recl += (sz : I64);
				}
				cur = cur.add(sz);
				if (!Mem.ult(cur.toI64(), endI)) {
					runStart = rs;
					stop = true;
					break;
				}
				touch += touchAhead(cur, pfEnd);
				h = Mem.getI64(cur, 0);
				sz = h.toInt();
				if (sz <= 0) {
					runStart = rs;
					stop = true;
					break;
				}
				hi = (h >>> 32).toInt();
				if ((hi & 0x100) != 0 && (hi & 0xFF) != Val.GC_FREE) break;
			}
			if (!stop) closeRunMajor(rs, cur);
		}
		swLive = live;
		swReclaimed = recl;
		sweepTouch += touch;
		return runStart;
	}

	@:noInline
	static function sweepRangeMajor(cur:Ptr, end:Ptr):Ptr {
		return sweepRangeMajorImpl(cur, end, false);
	}

	@:noInline
	static function sweepRangeMajorExt(cur:Ptr, end:Ptr):Ptr {
		return sweepRangeMajorImpl(cur, end, true);
	}

	// Whether a minor sweep of `slab` must look at each dead object for storage to free (sweepRangeMinorExt).
	// Only young objects die in a minor collection, and the young objects that own storage are listed
	// (slab.youngExtObjs, unless more than it holds: youngExtOverflow): the dead ones are finalized here,
	// so that the walk is the plain one, unless the list overflowed. Old objects with storage (slab.hasExt)
	// do not matter to it.
	static function minorSweepsExt(slab:GcSlab):Bool {
		if (!slab.hasExt) return false;
		if (slab.youngExtOverflow) return true;
		for (hdr in slab.youngExtObjs) {
			var kind = Mem.getU8(hdr, 4);
			if (kind != Val.GC_FREE && Mem.getU8(hdr, 5) == 0) {
				finalizeDeadObject(hdr, kind);
				Mem.setI8(hdr, 4, Val.GC_FREE);
			}
		}
		slab.youngExtObjs.resize(0);
		return false;
	}

	static function sweep(minor:Bool) {
		if (minor) {
			// Keep free spans that do NOT overlap the swept [dirtyLo, dirtyHi) range of dirty slabs!
			Heap.freeSpans = filterMinorSpans(Heap.freeSpans);
			Heap.medSpans = filterMinorSpans(Heap.medSpans);
			Heap.smallSpans = filterMinorSpans(Heap.smallSpans);
		} else {
			Heap.freeSpans.resize(0);
			Heap.medSpans.resize(0);
			Heap.smallSpans.resize(0);
			Heap.clearSmallFree();
		}
		var keepSlabs:Array<GcSlab> = [];
		var liveBytes:I64 = (0 : I64);
		var liveExt:I64 = (0 : I64);
		var promoted:I64 = (0 : I64);
		var reclaimed:I64 = (0 : I64);
		// Empty slabs kept for reuse: up to 3/4 of the slabs in use, or of the most the heap had in use in the
		// previous major cycle, so that the slabs a major collection empties are kept for the next cycle as long as
		// the heap regrows to that size (it maps no slab while one is kept, so keeping them adds nothing to its peak).
		if (Heap.slabs.length > cycleSlabs) cycleSlabs = Heap.slabs.length;
		if (!minor) {
			lastCycleSlabs = cycleSlabs;
			cycleSlabs = 0;
		}
		var limFree = ((Heap.slabs.length > lastCycleSlabs ? Heap.slabs.length : lastCycleSlabs) * 3) >>> 2;
		var maxFreeSlabs = limFree > 24 ? (limFree < 192 ? limFree : 192) : 24;

		for (slab in Heap.slabs) {
			if (minor && !slab.dirty) {
				keepSlabs.push(slab);
				continue;
			}
			// O(1) zero-survivor reclaim for BOTH pure-young (!hasOld) AND old (hasOld) slabs!
			if (minor && !slab.hasMarked && !slab.youngExtOverflow) {
				for (hdr in slab.youngExtObjs) {
					var kind = Mem.getU8(hdr, 4);
					if (kind != Val.GC_FREE) {
						finalizeDeadObject(hdr, kind);
						Mem.setI8(hdr, 4, Val.GC_FREE);
					}
				}
				if (!slab.hasOld) {
					reclaimed += (slab.used.toI64() - slab.base.toI64());
					Heap.retireSlab(slab, maxFreeSlabs);
					continue;
				} else {
					for (sp in slab.dirtySpans) {
						if (sp.isTail) {
							reclaimed += (slab.used.toI64() - sp.base.toI64());
							slab.used = sp.base;
							Heap.pushFreeSpan(sp);
						} else {
							var sz = (sp.limit.toI64() - sp.base.toI64()).toInt();
							Mem.setI32(sp.base, 0, sz);
							Mem.setI32(sp.base, 4, 0); // GC_FREE
							reclaimed += (sp.usedBytes : I64);
							Heap.pushFreeSpan(sp);
						}
					}
					slab.dirty = false;
					slab.dirtyLo = Ptr.nil();
					slab.dirtyHi = Ptr.nil();
					slab.dirtySpans.resize(0);
					slab.youngExtObjs.resize(0);
					slab.youngExtOverflow = false;
					slab.dirtyBmValid = false;
					keepSlabs.push(slab);
					continue;
				}
			}

			// Exact dirtySpans minor sweep for surviving hasOld slabs (avoids scanning untouched old objects!)
			if (minor && slab.hasOld) {
				var oldHasExt = minorSweepsExt(slab);
				for (sp in slab.dirtySpans) {
					var end = sp.isTail ? slab.used : sp.limit;
					sweepSpanStarts.resize(0);
					sweepSpanEnds.resize(0);
					// As before, this walk leaves bitmap bits alone (a slab with dirty spans has !bmValid).
					var runStart = oldHasExt ? sweepRangeMinorExt(sp.base, end, slab.bitmap, (0 : I64), false) : sweepRangeMinor(sp.base, end, slab.bitmap, (0 : I64), false);
					promoted += swPromoted;
					reclaimed += swReclaimed;
					for (k in 0...sweepSpanStarts.length) {
						Heap.pushFreeSpan(new GcSpan(sweepSpanStarts[k], sweepSpanEnds[k], slab, false));
					}
					if (sp.isTail) {
						if (!runStart.isNull()) slab.used = runStart;
						var tailRem = (slab.base.add(slab.cap).toI64() - slab.used.toI64()).toInt();
						if (tailRem >= Heap.MIN_SPAN) Heap.pushFreeSpan(new GcSpan(slab.used, slab.base.add(slab.cap), slab, true));
					} else if (!runStart.isNull()) {
						var rsz = (end.toI64() - runStart.toI64()).toInt();
						Mem.setI32(runStart, 0, rsz);
						Mem.setI32(runStart, 4, 0);
						if (rsz >= Heap.MIN_SPAN) Heap.pushFreeSpan(new GcSpan(runStart, end, slab, false));
					}
				}
				slab.dirty = false;
				slab.dirtyLo = Ptr.nil();
				slab.dirtyHi = Ptr.nil();
				slab.dirtySpans.resize(0);
				slab.youngExtObjs.resize(0);
				slab.youngExtOverflow = false;
				keepSlabs.push(slab);
				continue;
			}

			// Fast reclaim for 100% dead young slabs with youngExtOverflow
			if (minor && !slab.hasOld && !slab.hasMarked) {
				if (slab.hasExt) {
					var cur = slab.base;
					var end = slab.used;
					var pfEnd = end.toI64() - (SWEEP_AHEAD : I64);
					while (Mem.ult(cur.toI64(), end.toI64())) {
						sweepTouch += touchAhead(cur, pfEnd);
						var h = Mem.getI64(cur, 0);
						var sz = h.toInt();
						if (sz <= 0) break;
						var kind = ((h >>> 32).toInt()) & 0xFF;
						if (kind == Val.GC_OBJ) {
							if (Mem.getI32(cur, Val.GC_HDR + Val.OBJ_CAP) != 0 || (Mem.getU16(cur, 6) & 5) != 0) {
								finalizeDeadObject(cur, kind);
							}
						} else if (kind == Val.GC_ARR) {
							var d = Mem.getPtr(cur, Val.GC_HDR + Val.ARR_DATA);
							if (!d.isNull() && d != cur.add(Val.GC_HDR + Val.ARR_INLINE)) finalizeDeadObject(cur, kind);
						} else if (kind == Val.GC_DICT) {
							finalizeDeadObject(cur, kind);
						}
						cur = cur.add(sz);
					}
				}
				reclaimed += (slab.used.toI64() - slab.base.toI64());
				Heap.retireSlab(slab, maxFreeSlabs);
				continue;
			}
			var walkStart = slab.base;
			var walkEnd = slab.used;
			var isPartial = false;
			if (minor && slab.hasOld && !slab.dirtyLo.isNull()) {
				var dLo = slab.dirtyLo;
				var dHi = slab.dirtyHi;
				if (Mem.ult(slab.base.toI64(), dLo.toI64()) && Mem.ult(dLo.toI64(), slab.used.toI64())) {
					walkStart = dLo;
					isPartial = true;
				}
				if (Mem.ult(dHi.toI64(), slab.used.toI64())) {
					walkEnd = dHi;
					isPartial = true;
				}
			}
			var cur = walkStart;
			var end = walkEnd;
			var baseI = slab.base.toI64();
			var bm = slab.bitmap;
			var bmValid = slab.bmValid;
			var oldHasExt = slab.hasExt;
			var slabLive = isPartial ? 1 : 0;
			var slabHasExt = false;
			var slabHadDead = false;

			// Single linear pass: finalize dead objects, clear their bitmap bits in-place,
			// promote surviving young objects to OLD (2), and coalesce contiguous free runs!
			var runStart = Ptr.nil();
			sweepSpanStarts.resize(0);
			sweepSpanEnds.resize(0);
			if (!minor) {
				sweepSmallStarts.resize(0);
				sweepSmallSizes.resize(0);
			}

			if (!minor) {
				swLiveExt = (0 : I64);
				swHasExt = false;
				runStart = oldHasExt ? sweepRangeMajorExt(cur, end) : sweepRangeMajor(cur, end);
				liveBytes += swLive;
				liveExt += swLiveExt;
				slabHasExt = swHasExt;
				reclaimed += swReclaimed;
				if (swLive > (0 : I64)) slabLive++;
				slabHadDead = swReclaimed > (0 : I64);
			} else {
				runStart = minorSweepsExt(slab) ? sweepRangeMinorExt(cur, end, bm, baseI, bmValid) : sweepRangeMinor(cur, end, bm, baseI, bmValid);
				promoted += swPromoted;
				reclaimed += swReclaimed;
				if (swLive > (0 : I64)) slabLive++;
			}

			if (slabLive == 0) {
				// Entire slab is dead! Reclaim immediately!
				Heap.retireSlab(slab, maxFreeSlabs);
			} else {
				var reachedUsed = end.toI64() == slab.used.toI64();
				if (!runStart.isNull()) {
					if (reachedUsed) {
						slab.used = runStart;
					} else {
						var rsz = (end.toI64() - runStart.toI64()).toInt();
						Mem.setI32(runStart, 0, rsz);
						Mem.setI32(runStart, 4, 0); // GC_FREE
						if (rsz >= Heap.MIN_SPAN) {
							sweepSpanStarts.push(runStart);
							sweepSpanEnds.push(end);
						} else if (!minor && rsz >= 56 && sweepSpanStarts.length == 0) {
							sweepSmallStarts.push(runStart);
							sweepSmallSizes.push(rsz);
						}
					}
				}
				slab.dirty = false;
				slab.dirtyLo = Ptr.nil();
				slab.dirtyHi = Ptr.nil();
				slab.dirtySpans.resize(0);
				slab.youngExtObjs.resize(0);
				slab.youngExtOverflow = false;
				slab.hasOld = true;
				if (!minor) {
					slab.hasExt = slabHasExt;
					if (slabHadDead) slab.bmValid = false;
				}
				keepSlabs.push(slab);
				for (k in 0...sweepSpanStarts.length) {
					Heap.pushFreeSpan(new GcSpan(sweepSpanStarts[k], sweepSpanEnds[k], slab, false));
				}
				var tailRem = reachedUsed ? (slab.base.add(slab.cap).toI64() - slab.used.toI64()).toInt() : 0;
				if (!minor && sweepSpanStarts.length == 0 && tailRem < Heap.MIN_SPAN && sweepSmallStarts.length > 0) {
					// Fragmented old slab with no spans of MIN_SPAN or more: recycle all smaller holes via intrusive free-lists!
					for (k in 0...sweepSmallStarts.length) {
						Heap.pushSmallFree(sweepSmallStarts[k], sweepSmallSizes[k]);
					}
					slab.bmValid = false;
				}
				if (reachedUsed && tailRem >= Heap.MIN_SPAN) {
					Heap.pushFreeSpan(new GcSpan(slab.used, slab.base.add(slab.cap), slab, true));
				}
			}
		}

		Heap.slabs = keepSlabs;
		Heap.recomputeSlabBounds();
		Heap.gcReclaimedBytes += reclaimed;
		var allocInNurs = Heap.bytesSinceGC;
		Heap.bytesSinceGC = (0 : I64);
		var minNurs = (8 * 1024 * 1024 : I64);
		var maxNurs = (16 * 1024 * 1024 : I64);
		var maxBypass = (224 * 1024 * 1024 : I64);
		if (minor) {
			oldBytes += promoted;
			minorCount++;
			Heap.liveBytes = oldBytes;
			if (allocInNurs > (0 : I64) && promoted * (4 : I64) >= allocInNurs * (3 : I64)) {
				highSurvStreak++;
				if (highSurvStreak >= 2) bypassMajorLeft = 4;
			} else {
				highSurvStreak = 0;
			}
			if (promoted <= (Heap.gcThreshold >>> 3)) {
				lowSurvStreak++;
				if (minorTotal >= 48 && lowSurvStreak >= 8 && adaptNurs < maxNurs) {
					adaptNurs += (4 * 1024 * 1024 : I64);
					lowSurvStreak = 0;
				}
			} else if (promoted > (Heap.gcThreshold >>> 2)) {
				lowSurvStreak = 0;
				if (adaptNurs > minNurs) adaptNurs -= (2 * 1024 * 1024 : I64);
			}
			if (bypassMajorLeft > 0) {
				var headroom = majorThreshold - oldBytes;
				Heap.gcThreshold = headroom < minNurs ? minNurs : (headroom > maxBypass ? maxBypass : headroom);
			} else {
				var nurs = oldBytes >>> 1;
				if (nurs < adaptNurs) nurs = adaptNurs;
				Heap.gcThreshold = nurs < minNurs ? minNurs : (nurs > maxNurs ? maxNurs : nurs);
			}
		} else {
			oldBytes = liveBytes;
			minorCount = 0;
			Heap.liveBytes = liveBytes;
			Heap.externalBytes = liveExt;
			Heap.extBytesSinceGC = (0 : I64);
			var now = haxe.Timer.stamp();
			var thisGcMs = (now - curGcStart) * 1000.0;
			var mutMs = lastMajorEnd > 0.0 ? (curGcStart - lastMajorEnd) * 1000.0 : 1000.0;
			lastMajorEnd = now;
			var totalLive = liveBytes + liveExt;
			var nextMajor:I64;
			if (Heap.currentSlabBytes >= (40 * 1024 * 1024 : I64)) {
				if (thisGcMs * 3.0 > mutMs) {
					if (majorMultX2 < 8) majorMultX2++;
				} else if (thisGcMs * 8.0 < mutMs) {
					if (majorMultX2 > 5) majorMultX2--;
				}
				var baseLive = totalLive > (16 * 1024 * 1024 : I64) ? totalLive : (16 * 1024 * 1024 : I64);
				nextMajor = (baseLive * (majorMultX2 : I64)) >>> 1;
			} else {
				majorMultX2 = 5;
				nextMajor = totalLive * (2 : I64);
			}
			var minMajor = Heap.currentSlabBytes >= (32 * 1024 * 1024 : I64) ? (24 * 1024 * 1024 : I64) : (16 * 1024 * 1024 : I64);
			majorThreshold = nextMajor > minMajor ? nextMajor : minMajor;
			if (bypassMajorLeft > 0) {
				var headroom = majorThreshold - oldBytes;
				Heap.gcThreshold = headroom < minNurs ? minNurs : (headroom > maxBypass ? maxBypass : headroom);
			} else {
				var nurs = liveBytes >>> 1;
				if (nurs < adaptNurs) nurs = adaptNurs;
				Heap.gcThreshold = nurs < minNurs ? minNurs : (nurs > maxNurs ? maxNurs : nurs);
			}
			var extThresh = liveExt * (2 : I64);
			var minExtThresh = (8 * 1024 * 1024 : I64);
			Heap.extGcThreshold = extThresh > minExtThresh ? extThresh : minExtThresh;
		}
	}

	@:hxmc.callback
	static function collectFromSp(curSp:Ptr):Void {
		Heap.gcInProgress = true;
		RegExpRt.clearStrCache();
		Rt.megaGcClear();
		var t0 = haxe.Timer.stamp();
		curGcStart = t0;
		Heap.closeActiveSpan();
		oldBytes += Heap.reusedOldBytes;
		Heap.reusedOldBytes = (0 : I64);
		var doMajor = forceMajor
			|| (oldBytes >= majorThreshold)
			// (while survival is high every collection is a major one: a nursery capped at maxBypass that
			// ends short of the major threshold would otherwise be collected as a minor that promotes it
			// all, old dead objects in the remembered set keeping their young referents alive)
			|| (bypassMajorLeft > 0 && (bypassAll || oldBytes + Heap.bytesSinceGC >= majorThreshold))
			|| (Heap.extBytesSinceGC >= Heap.extGcThreshold * (4 : I64))
			|| (minorCount >= 64)
			|| (Heap.gcCount == 0);
		forceMajor = false;
		if (doMajor && bypassMajorLeft > 0) bypassMajorLeft--;
		isMinor = !doMajor;
		lastMarkedSlab = null;
		dirtySlabs.resize(0);
		for (sl in Heap.slabs) {
			if (sl.dirty) {
				sl.hasMarked = false;
				if (isMinor) dirtySlabs.push(sl);
			}
		}
		markTop = 0;
		if (isMinor) {
			scanRememberedSet();
		} else {
			Mem.setI32(remCtl, 8, 0);
		}
		traceExactRoots();
		scanCStack(curSp);
		if (onStack != null) onStack(curSp, stackTop);
		drainMarkStack();
		if (ProxyRt.hasWeak) {
			while (ProxyRt.markWeakValues(markVal, isMinor)) {
				drainMarkStack();
			}
		}
		var t1 = haxe.Timer.stamp();
		Heap.sweepInternTab(isMinor);
		var t2 = haxe.Timer.stamp();
		sweep(isMinor);
		var t3 = haxe.Timer.stamp();
		markMs += (t1 - t0) * 1000.0;
		internMs += (t2 - t1) * 1000.0;
		sweepMs += (t3 - t2) * 1000.0;
		// Install a fresh bump span so JIT inline allocation resumes at full speed
		if (Heap.freeSlabs.length > 0 || Heap.freeSpans.length > 0 || Heap.medSpans.length > 0 || Heap.smallSpans.length > 0) {
			Heap.installBestSpan(4096);
		}
		Heap.settleSlack(Ptr.nil());
		Heap.youngShapeStart = Heap.allShapes.length;
		youngProtoStart = Ir.protos.length;
		Heap.dirtyIcVals.resize(0);
		Heap.gcCount++;
		if (isMinor) minorTotal++ else majorTotal++;
		Heap.gcMs += (haxe.Timer.stamp() - t0) * 1000.0;
		Heap.gcInProgress = false;
	}
}
