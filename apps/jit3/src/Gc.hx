import Ir;
import Rt;
import Val;
import Vm;
import helder.js.eval.jit.JitMem;
import hxmc.I64;
import hxmc.unsafe.Callback;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

@:hxmc.c extern class GcStubCall {
	@:hxmc.indirect static function call1(stub:Ptr, cb:Ptr):Void;
}

// Stop-the-world Linear-Span Mark-Sweep Garbage Collector for jit3's off-heap JS heap.
// - Exact tracing of all JS heap objects (Obj, Arr, Fn, Str, Cell, Dict, Upvals, Iter)
// - Conservative C-stack + flushed callee-saved register scan validated in O(1) via per-slab
//   object-start bitmaps (zero stack maps required in JIT code!)
// - Weak interned-string table sweeping
// - Immediate reclamation of empty 1 MiB slabs + contiguous free-span coalescing inside
//   partially-live slabs so JIT inline bump-allocation stays at full native speed!
@:hxmc.unsafe(gc)
class Gc {
	public static var stackTop:Ptr = Ptr.nil();
	static var flushStub:Ptr = Ptr.nil();

	// Off-heap mark stack (never touches JS heap during GC)
	static var markBuf:Ptr = Ptr.nil();
	static var markTop:Int = 0;
	static var markCap:Int = 0;

	// Any JS Val embedded directly in JIT machine code (tiny list)
	public static var jitPinnedVals:Array<I64> = [];

	public static function init(mainStackPtr:Ptr) {
		stackTop = mainStackPtr;
		Heap.onCollect = collect;
		if (markBuf.isNull()) {
			markCap = 16384;
			markBuf = LibC.malloc((markCap * 8 : I64));
		}
		if (flushStub.isNull() && JitMem.isAvailable()) {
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
			} else if (JitMem.isX64()) {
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
		}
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

	public static inline function markPtr(p:Ptr) {
		if (!p.isNull()) {
			var hdr = p.add(-Val.GC_HDR);
			if (Mem.getU8(hdr, 5) == 0) {
				Mem.setI8(hdr, 5, 1);
				pushGray(p);
			}
		}
	}

	public static inline function markVal(v:I64) {
		if (Val.isPtr(v)) markPtr(Val.asPtr(v));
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

	static function buildBitmaps() {
		for (slab in Heap.slabs) {
			if (!slab.dirty) continue;
			Mem.zero(slab.bitmap, (slab.bitmapBytes : I64));
			var cur = slab.base;
			var end = slab.used;
			var baseI = slab.base.toI64();
			while (Mem.ult(cur.toI64(), end.toI64())) {
				var sz = Mem.getI32(cur, 0);
				if (sz <= 0) break;
				var kind = Mem.getU8(cur, 4);
				if (kind != Val.GC_FREE) {
					var off = (cur.toI64() - baseI).toInt();
					setBit(slab.bitmap, off >>> 3);
				}
				cur = cur.add(sz);
			}
		}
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
					var lo = base + (Val.GC_HDR : I64);
					if (!Mem.ult(rawI, lo)) {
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
		// 1. Heap fixed roots (emptyStr, ascii1, Shape keys)
		markPtr(Heap.emptyStr);
		if (!Heap.ascii1.isNull()) {
			for (c in 0...128) markPtr(Mem.getPtr(Heap.ascii1, c * 8));
		}
		for (sh in Heap.allShapes) {
			var k = Mem.getPtr(sh, Val.SH_KEY);
			if (!k.isNull()) markPtr(k);
		}

		// 2. Ir globals
		if (!Ir.globals.isNull()) {
			var gn = Ir.globalNames.length;
			for (i in 0...gn) markVal(Mem.getI64(Ir.globals, i * 8));
		}

		// 3. Ir.protos & Ir.optProtos constants & inline caches
		inline function traceProto(p:Proto) {
			if (!p.consts.isNull()) {
				for (i in 0...p.constsLen) markVal(Mem.getI64(p.consts, i * 8));
			}
			if (!p.propIcs.isNull()) {
				for (i in 0...p.propIcLen) {
					var ic = p.propIcs.add(i * Val.PIC_SIZE);
					markPtr(Mem.getPtr(ic, Val.PIC_NAME));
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
		for (p in Ir.protos) traceProto(p);
		for (p in Ir.optProtos) traceProto(p);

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

	static function drainMarkStack() {
		while (markTop > 0) {
			markTop--;
			var p = Mem.getPtr(markBuf, markTop * 8);
			var hdr = p.add(-Val.GC_HDR);
			var kind = Mem.getU8(hdr, 4);
			switch kind {
				case Val.GC_OBJ:
					markVal(Mem.getI64(p, Val.OBJ_PROTO));
					var sid = Mem.getI32(p, Val.OBJ_SHAPE_ID);
					if (sid == 0) {
						markPtr(Mem.getPtr(p, Val.OBJ_SHAPE)); // GC_DICT
					} else {
						var sh = Mem.getPtr(p, Val.OBJ_SHAPE);
						if (!sh.isNull()) {
							var cnt = Mem.getI32(sh, Val.SH_COUNT);
							var inl = cnt < Val.OBJ_INLINE_N ? cnt : Val.OBJ_INLINE_N;
							for (i in 0...inl) markVal(Mem.getI64(p, Val.OBJ_INLINE + i * 8));
							if (cnt > Val.OBJ_INLINE_N) {
								var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
								if (!ov.isNull()) {
									var ovn = cnt - Val.OBJ_INLINE_N;
									for (i in 0...ovn) markVal(Mem.getI64(ov, i * 8));
								}
							}
						}
					}
				case Val.GC_ARR:
					markVal(Mem.getI64(p, Val.ARR_PROTO));
					markPtr(Mem.getPtr(p, Val.ARR_PROPS));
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
				case _: // GC_STR is leaf
			}
		}
	}

	static function finalizeDeadObject(hdr:Ptr, kind:Int) {
		var p = hdr.add(Val.GC_HDR);
		switch kind {
			case Val.GC_OBJ:
				if (Mem.getI32(p, Val.OBJ_SHAPE_ID) != 0) {
					var ov = Mem.getPtr(p, Val.OBJ_OVERFLOW);
					if (!ov.isNull()) Heap.rawFree(ov);
				}
				if ((Mem.getU16(hdr, 6) & 5) != 0 && Heap.onSweepDeadObj != null) {
					Heap.onSweepDeadObj(p);
				}
			case Val.GC_ARR:
				var d = Mem.getPtr(p, Val.ARR_DATA);
				if (!d.isNull() && d != p.add(Val.ARR_INLINE)) Heap.rawFree(d);
			case Val.GC_DICT:
				var e = Mem.getPtr(p, Val.DICT_ENTRIES);
				if (!e.isNull()) Heap.rawFree(e);
				var o = Mem.getPtr(p, Val.DICT_ORDER);
				if (!o.isNull()) Heap.rawFree(o);
			case _:
		}
	}

	static inline function liveExtSize(p:Ptr, kind:Int):Int {
		return switch kind {
			case Val.GC_OBJ:
				Mem.getI32(p, Val.OBJ_SHAPE_ID) != 0 ? Mem.getI32(p, Val.OBJ_CAP) * 8 : 0;
			case Val.GC_ARR:
				var d = Mem.getPtr(p, Val.ARR_DATA);
				d.isNull() || d == p.add(Val.ARR_INLINE) ? 0 : Mem.getI32(p, Val.ARR_CAP) * Heap.elemSize(Mem.getI32(p, Val.ARR_KIND));
			case Val.GC_DICT:
				(Mem.getI32(p, Val.DICT_MASK) + 1) * 16 + Mem.getI32(p, Val.DICT_OCAP) * 8;
			case _: 0;
		};
	}

	static function sweep() {
		Heap.freeSpans.resize(0);
		var keepSlabs:Array<GcSlab> = [];
		var liveBytes:I64 = (0 : I64);
		var liveExt:I64 = (0 : I64);
		var reclaimed:I64 = (0 : I64);

		for (slab in Heap.slabs) {
			var cur = slab.base;
			var end = slab.used;
			var baseI = slab.base.toI64();
			var bm = slab.bitmap;
			var slabLive = 0;

			// Single linear pass: finalize dead objects, clear their bitmap bits in-place,
			// and coalesce contiguous free runs!
			var runStart = Ptr.nil();
			sweepSpanStarts.resize(0);
			sweepSpanEnds.resize(0);

			while (Mem.ult(cur.toI64(), end.toI64())) {
				var sz = Mem.getI32(cur, 0);
				if (sz <= 0) break;
				var kind = Mem.getU8(cur, 4);
				var mark = Mem.getU8(cur, 5);
				if (kind != Val.GC_FREE && mark != 0) {
					// Live object: close any pending free run
					if (!runStart.isNull()) {
						var rsz = (cur.toI64() - runStart.toI64()).toInt();
						Mem.setI32(runStart, 0, rsz);
						Mem.setI32(runStart, 4, 0); // GC_FREE
						if (rsz >= 1024) {
							sweepSpanStarts.push(runStart);
							sweepSpanEnds.push(cur);
						}
						runStart = Ptr.nil();
					}
					Mem.setI8(cur, 5, 0); // clear mark
					slabLive++;
					liveBytes += (sz : I64);
					if (kind == Val.GC_OBJ || kind == Val.GC_ARR || kind == Val.GC_DICT) {
						liveExt += (liveExtSize(cur.add(Val.GC_HDR), kind) : I64);
					}
				} else {
					if (kind != Val.GC_FREE) {
						var off = (cur.toI64() - baseI).toInt();
						clearBit(bm, off >>> 3);
						if (kind == Val.GC_OBJ || kind == Val.GC_ARR || kind == Val.GC_DICT) {
							finalizeDeadObject(cur, kind);
						}
						reclaimed += (sz : I64);
					}
					if (runStart.isNull()) runStart = cur;
				}
				cur = cur.add(sz);
			}

			if (slabLive == 0) {
				// Entire slab is dead! Reclaim immediately!
				if (slab.cap == Heap.SLAB_SIZE && Heap.freeSlabs.length < 2) {
					slab.used = slab.base;
					slab.dirty = true;
					Heap.freeSlabs.push(slab);
				} else {
					LibC.free(slab.base);
					LibC.free(slab.bitmap);
					Heap.currentSlabBytes -= (slab.cap : I64);
				}
			} else {
				// Shrink slab.used if trailing free run reached end
				if (!runStart.isNull()) {
					slab.used = runStart;
				}
				slab.dirty = false;
				keepSlabs.push(slab);
				for (k in 0...sweepSpanStarts.length) {
					Heap.freeSpans.push(new GcSpan(sweepSpanStarts[k], sweepSpanEnds[k], slab, false));
				}
				var slabEnd = slab.base.add(slab.cap);
				var tailRem = (slabEnd.toI64() - slab.used.toI64()).toInt();
				if (tailRem >= 4096) {
					Heap.freeSpans.push(new GcSpan(slab.used, slabEnd, slab, true));
				}
			}
		}

		Heap.slabs = keepSlabs;
		Heap.recomputeSlabBounds();
		Heap.liveBytes = liveBytes;
		Heap.externalBytes = liveExt;
		Heap.gcReclaimedBytes += reclaimed;
		Heap.bytesSinceGC = (0 : I64);
		Heap.extBytesSinceGC = (0 : I64);
		var totalLive = liveBytes + liveExt;
		var nextThresh = liveBytes > (16 * 1024 * 1024 : I64)
			? totalLive * (2 : I64) + (totalLive >>> 1)
			: totalLive * (2 : I64);
		var minThresh = (8 * 1024 * 1024 : I64);
		Heap.gcThreshold = nextThresh > minThresh ? nextThresh : minThresh;
		var extThresh = liveExt * (2 : I64);
		var minExtThresh = (4 * 1024 * 1024 : I64);
		Heap.extGcThreshold = extThresh > minExtThresh ? extThresh : minExtThresh;
	}

	@:hxmc.callback
	static function collectFromSp(curSp:Ptr):Void {
		Heap.gcInProgress = true;
		RegExpRt.clearStrCache();
		var t0 = haxe.Timer.stamp();
		Heap.closeActiveSpan();
		buildBitmaps();
		markTop = 0;
		traceExactRoots();
		scanCStack(curSp);
		drainMarkStack();
		Heap.sweepInternTab();
		sweep();
		// Install a fresh bump span so JIT inline allocation resumes at full speed
		if (Heap.freeSpans.length > 0 || Heap.freeSlabs.length > 0) {
			Heap.installBestSpan(4096);
		}
		Heap.gcCount++;
		Heap.gcMs += (haxe.Timer.stamp() - t0) * 1000.0;
		Heap.gcInProgress = false;
	}
}
