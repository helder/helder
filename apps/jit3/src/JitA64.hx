import Gc;
import Ir;
import IrOpt;
import Rt;
import SsaA64;
import SsaIr;
import Val;
import Vm;
import helder.js.eval.jit.JitMem;
import hxmc.I64;
import hxmc.a64.Asm;
import hxmc.unsafe.Callback;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Pure-leaf C-ABI callbacks (@:hxmc.unsafe without gc): zero rt_blocking_enter/leave overhead!
@:hxmc.unsafe
class JitLeaf {
	@:hxmc.callback @:hxmc.unsafe
	public static function hTruthy(v:I64):Int {
		if (Val.isInt(v)) return Val.asInt(v) != 0 ? 1 : 0;
		if (Val.isDbl(v)) { var f = Val.asDbl(v); return (f != 0.0 && f == f) ? 1 : 0; }
		if (v == Val.FALSE() || v == Val.NULL() || v == Val.UNDEF()) return 0;
		if (v == Val.TRUE()) return 1;
		if (Val.isStr(v)) return Mem.getI32(Val.asPtr(v), Val.STR_LEN) > 0 ? 1 : 0;
		return 1;
	}

	@:hxmc.callback @:hxmc.unsafe
	public static function hStrictEq(a:I64, b:I64):Int {
		if (a == b) {
			if (Val.isDbl(a)) { var f = Val.asDbl(a); return f == f ? 1 : 0; }
			return 1;
		}
		if (Val.isNum(a) && Val.isNum(b)) return Val.toNumFast(a) == Val.toNumFast(b) ? 1 : 0;
		if (Val.isStr(a) && Val.isStr(b)) {
			var sa = Val.asPtr(a), sb = Val.asPtr(b);
			var la = Mem.getI32(sa, Val.STR_LEN);
			if (la != Mem.getI32(sb, Val.STR_LEN)) return 0;
			var u16a = (Mem.getI32(sa, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) != 0;
			var u16b = (Mem.getI32(sb, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) != 0;
			var da = sa.add(Val.STR_DATA), db = sb.add(Val.STR_DATA);
			if (!u16a && !u16b) {
				for (i in 0...la) if (Mem.getU8(da, i) != Mem.getU8(db, i)) return 0;
				return 1;
			}
			for (i in 0...la) {
				var ca = u16a ? Mem.getU16(da, i * 2) : Mem.getU8(da, i);
				var cb = u16b ? Mem.getU16(db, i * 2) : Mem.getU8(db, i);
				if (ca != cb) return 0;
			}
			return 1;
		}
		return 0;
	}

	@:hxmc.callback @:hxmc.unsafe
	public static function hMathSin(v:I64):I64 return Val.ofDbl(Math.sin(Val.toNumFast(v)));

	@:hxmc.callback @:hxmc.unsafe
	public static function hMathCos(v:I64):I64 return Val.ofDbl(Math.cos(Val.toNumFast(v)));
}

// Direct ARM64 JIT compiler using hxmc.a64.Asm + JitMem (MAP_JIT).
// - Zero MIR/Regalloc compile overhead (< 0.2ms/fn)
// - 4 hot locals pinned in callee-saved registers x23..x26
// - Direct native JS-to-JS calls via flat regStack window (zero Haxe bridge)
// - Inline 4-way polymorphic PropIC (load, store, shape transitions)
// - Inline packed-array GET_ELEM / SET_ELEM (INT32 / DBL / VAL / U8 / I32 / F64)
// - Inline bump-allocation for NEW_OBJ & monomorphic CALL_NEW
// - Inline builtins (Math.imul/abs/sqrt/floor/ceil/trunc/min/max, Array.push/pop/isArray, String.charCodeAt/charAt)
// - O(1) ARM64 jump table for SWITCH_INT
// - OSR entry at hot loop headers
// - Cold slow-path stubs emitted out-of-line after epilogue
@:hxmc.unsafe(gc)
class JitA64 {
	// Pinned ABI registers
	static inline var R_REGS = 19; // x19: Val* regs
	static inline var R_FN   = 20; // x20: Fn* fn
	static inline var R_GLOB = 21; // x21: Val* globals
	static inline var R_HELP = 22; // x22: Ptr* helpers
	static inline var R_PIN0 = 23; // x23..x26: top 4 hot locals
	static inline var R_TINT = 27; // x27: TAG_INT (0xFFFF_0000_0000_0000)
	static inline var R_TMIN = 28; // x28: TAG_MIN (0xFFF9_0000_0000_0000)

	// Helper table indices (offsets in bytes = idx * 8 from R_HELP)
	public static inline var H_ADD        = 0;
	public static inline var H_SUB        = 1;
	public static inline var H_MUL        = 2;
	public static inline var H_DIV        = 3;
	public static inline var H_MOD        = 4;
	public static inline var H_POW        = 5;
	public static inline var H_TO_INT32   = 6;
	public static inline var H_TO_NUM     = 7;
	public static inline var H_TRUTHY     = 8;
	public static inline var H_STRICT_EQ  = 9;
	public static inline var H_LOOSE_EQ   = 10;
	public static inline var H_REL_CMP    = 11;
	public static inline var H_GET_PROP   = 12;
	public static inline var H_SET_PROP   = 13;
	public static inline var H_GET_ELEM   = 14;
	public static inline var H_SET_ELEM   = 15;
	public static inline var H_GET_LEN    = 16;
	public static inline var H_NEW_OBJ    = 17;
	public static inline var H_NEW_ARR    = 18;
	public static inline var H_CALL       = 19;
	public static inline var H_CALL_METH  = 20;
	public static inline var H_CALL_NEW   = 21;
	public static inline var H_CLOSURE    = 22;
	public static inline var H_TYPEOF     = 23;
	public static inline var H_IN_OP      = 24;
	public static inline var H_INSTOF     = 25;
	public static inline var H_DEL_ELEM   = 26;
	public static inline var H_TO_STR     = 27;
	public static inline var H_TO_OBJ     = 28;
	public static inline var H_FORIN_ST   = 29;
	public static inline var H_FORIN_NX   = 30;
	public static inline var H_THROW      = 31;
	public static inline var H_REF_ERR    = 32;
	public static inline var H_ARR_PUSH   = 33;
	public static inline var H_ARR_POP    = 34;
	public static inline var H_HEAP_ALLOC = 35;
	public static inline var H_COMPILE_FN = 36;
	public static inline var H_NEW_CELL   = 37;
	public static inline var H_CLOSE_LOC  = 38;
	public static inline var H_GLOB_DECL  = 39;
	public static inline var H_DEF_CLASS  = 40;
	public static inline var H_DEF_METH   = 41;
	public static inline var H_APPEND_ARR = 42;
	public static inline var H_COPY_PROPS = 43;
	public static inline var H_APPLY_CALL = 44;
	public static inline var H_SET_PROTO  = 45;
	public static inline var H_CHAR_AT    = 46;
	public static inline var H_CHAR_CODE  = 47;
	public static inline var H_FOROF_ST   = 48;
	public static inline var H_FOROF_NX   = 49;
	public static inline var H_REST_ARGS  = 50;
	public static inline var H_STACK_OVF  = 51;
	public static inline var H_CHECK_CTOR     = 52;
	public static inline var H_THROW_CTOR_RET = 53;
	public static inline var H_GET_SUPER_VAL  = 54;
	public static inline var H_MATH_SIN       = 55;
	public static inline var H_MATH_COS       = 56;
	public static inline var H_COUNT          = 57;

	// Constants stored at end of helpers table for single-load access
	public static inline var H_CONST_HEAP_CTL      = 57;
	public static inline var H_CONST_ROOT_SHAPE    = 58;
	public static inline var H_CONST_OBJ_PROTO     = 59;
	public static inline var H_CONST_ASCII1        = 60;
	public static inline var H_CONST_EMPTY_STR     = 61;
	public static inline var H_CONST_REG_LIMIT     = 62;
	public static inline var H_CONST_EPOCH_PTR     = 63;
	public static inline var H_CONST_ARR_PROTO     = 64;
	public static inline var H_CONST_GLOBALS       = 65;
	public static inline var H_CONST_NEWTARGET_PTR = 66;
	public static inline var H_DEOPT               = 67;
	public static inline var H_DEOPT_INLINE        = 68;
	public static inline var H_MAT_OBJ             = 69;
	public static inline var H_REGEXP              = 70;
	public static inline var H_TOTAL               = 71;

	public static var helpersTable:Ptr = Ptr.nil();
	public static var compileCount:Int = 0;
	public static var compileMs:Float = 0.0;
	public static var totalCodeBytes:Int = 0;
	public static var trace:Bool = false;
	public static var profile:Bool = false;
	static var profName:Array<String> = [
		"add","sub","mul","div","mod","pow","toInt32","toNum","truthy","seq","eq","relCmp",
		"getProp","setProp","getElem","setElem","getLen","newObj","newArr","call","callMeth","callNew","closure"
	];
	static var profCnt:Array<Int> = [for (_ in 0...24) 0];
	static var profProps:Map<String, Int> = new Map();
	static var profCalls:Map<String, Int> = new Map();
	static inline function prof(id:Int) if (profile) profCnt[id]++;
	public static function dumpProfile() {
		if (!profile) return;
		var parts:Array<String> = [];
		for (i in 0...profName.length) if (profCnt[i] > 0) parts.push(profName[i] + "=" + profCnt[i]);
		Sys.stderr().writeString("[prof] " + parts.join(" ") + "\n");
		var pList = [for (k => v in profProps) {k: k, v: v}];
		pList.sort((a, b) -> b.v - a.v);
		if (pList.length > 0) {
			var s = [for (i in 0...(pList.length < 8 ? pList.length : 8)) pList[i].k + ":" + pList[i].v];
			Sys.stderr().writeString("[prof-prop] " + s.join(" ") + "\n");
		}
		var cList = [for (k => v in profCalls) {k: k, v: v}];
		cList.sort((a, b) -> b.v - a.v);
		if (cList.length > 0) {
			var s = [for (i in 0...(cList.length < 8 ? cList.length : 8)) cList[i].k + ":" + cList[i].v];
			Sys.stderr().writeString("[prof-call] " + s.join(" ") + "\n");
		}
	}

	public static function initHelpers() {
		if (!helpersTable.isNull()) return;
		helpersTable = Heap.rawCalloc(H_TOTAL * 8);
		Mem.setPtr(helpersTable, H_ADD * 8, Callback.addr(hAdd));
		Mem.setPtr(helpersTable, H_SUB * 8, Callback.addr(hSub));
		Mem.setPtr(helpersTable, H_MUL * 8, Callback.addr(hMul));
		Mem.setPtr(helpersTable, H_DIV * 8, Callback.addr(hDiv));
		Mem.setPtr(helpersTable, H_MOD * 8, Callback.addr(hMod));
		Mem.setPtr(helpersTable, H_POW * 8, Callback.addr(hPow));
		Mem.setPtr(helpersTable, H_TO_INT32 * 8, Callback.addr(hToInt32));
		Mem.setPtr(helpersTable, H_TO_NUM * 8, Callback.addr(hToNum));
		Mem.setPtr(helpersTable, H_TRUTHY * 8, Callback.addr(JitLeaf.hTruthy));
		Mem.setPtr(helpersTable, H_STRICT_EQ * 8, Callback.addr(JitLeaf.hStrictEq));
		Mem.setPtr(helpersTable, H_LOOSE_EQ * 8, Callback.addr(hLooseEq));
		Mem.setPtr(helpersTable, H_REL_CMP * 8, Callback.addr(hRelCmp));
		Mem.setPtr(helpersTable, H_GET_PROP * 8, Callback.addr(hGetProp));
		Mem.setPtr(helpersTable, H_SET_PROP * 8, Callback.addr(hSetProp));
		Mem.setPtr(helpersTable, H_GET_ELEM * 8, Callback.addr(hGetElem));
		Mem.setPtr(helpersTable, H_SET_ELEM * 8, Callback.addr(hSetElem));
		Mem.setPtr(helpersTable, H_GET_LEN * 8, Callback.addr(hGetLen));
		Mem.setPtr(helpersTable, H_NEW_OBJ * 8, Callback.addr(hNewObj));
		Mem.setPtr(helpersTable, H_NEW_ARR * 8, Callback.addr(hNewArr));
		Mem.setPtr(helpersTable, H_CALL * 8, Callback.addr(hCall));
		Mem.setPtr(helpersTable, H_CALL_METH * 8, Callback.addr(hCallMethod));
		Mem.setPtr(helpersTable, H_CALL_NEW * 8, Callback.addr(hCallNew));
		Mem.setPtr(helpersTable, H_CLOSURE * 8, Callback.addr(hClosure));
		Mem.setPtr(helpersTable, H_TYPEOF * 8, Callback.addr(hTypeof));
		Mem.setPtr(helpersTable, H_IN_OP * 8, Callback.addr(hInOp));
		Mem.setPtr(helpersTable, H_INSTOF * 8, Callback.addr(hInstOf));
		Mem.setPtr(helpersTable, H_DEL_ELEM * 8, Callback.addr(hDelElem));
		Mem.setPtr(helpersTable, H_TO_STR * 8, Callback.addr(hToStr));
		Mem.setPtr(helpersTable, H_TO_OBJ * 8, Callback.addr(hToObj));
		Mem.setPtr(helpersTable, H_FORIN_ST * 8, Callback.addr(hForInStart));
		Mem.setPtr(helpersTable, H_FORIN_NX * 8, Callback.addr(hForInNext));
		Mem.setPtr(helpersTable, H_THROW * 8, Callback.addr(hThrow));
		Mem.setPtr(helpersTable, H_REF_ERR * 8, Callback.addr(hRefErr));
		Mem.setPtr(helpersTable, H_ARR_PUSH * 8, Callback.addr(hArrPush));
		Mem.setPtr(helpersTable, H_ARR_POP * 8, Callback.addr(hArrPop));
		Mem.setPtr(helpersTable, H_HEAP_ALLOC * 8, Callback.addr(hHeapAlloc));
		Mem.setPtr(helpersTable, H_COMPILE_FN * 8, Callback.addr(hCompileFn));
		Mem.setPtr(helpersTable, H_NEW_CELL * 8, Callback.addr(hNewCell));
		Mem.setPtr(helpersTable, H_CLOSE_LOC * 8, Callback.addr(hCloseLoc));
		Mem.setPtr(helpersTable, H_GLOB_DECL * 8, Callback.addr(hGlobDecl));
		Mem.setPtr(helpersTable, H_DEF_CLASS * 8, Callback.addr(hDefClass));
		Mem.setPtr(helpersTable, H_DEF_METH * 8, Callback.addr(hDefMeth));
		Mem.setPtr(helpersTable, H_APPEND_ARR * 8, Callback.addr(hAppendArr));
		Mem.setPtr(helpersTable, H_COPY_PROPS * 8, Callback.addr(hCopyProps));
		Mem.setPtr(helpersTable, H_APPLY_CALL * 8, Callback.addr(hApplyCall));
		Mem.setPtr(helpersTable, H_SET_PROTO * 8, Callback.addr(hSetProto));
		Mem.setPtr(helpersTable, H_CHAR_AT * 8, Callback.addr(hCharAt));
		Mem.setPtr(helpersTable, H_CHAR_CODE * 8, Callback.addr(hCharCode));
		Mem.setPtr(helpersTable, H_FOROF_ST * 8, Callback.addr(hForOfStart));
		Mem.setPtr(helpersTable, H_FOROF_NX * 8, Callback.addr(hForOfNext));
		Mem.setPtr(helpersTable, H_REST_ARGS * 8, Callback.addr(hRestArgs));
		Mem.setPtr(helpersTable, H_STACK_OVF * 8, Callback.addr(hStackOvf));
		Mem.setPtr(helpersTable, H_CHECK_CTOR * 8, Callback.addr(hCheckCtor));
		Mem.setPtr(helpersTable, H_THROW_CTOR_RET * 8, Callback.addr(hThrowCtorRet));
		Mem.setPtr(helpersTable, H_GET_SUPER_VAL * 8, Callback.addr(hGetSuperVal));
		Mem.setPtr(helpersTable, H_MATH_SIN * 8, Callback.addr(JitLeaf.hMathSin));
		Mem.setPtr(helpersTable, H_MATH_COS * 8, Callback.addr(JitLeaf.hMathCos));
		Mem.setPtr(helpersTable, H_REGEXP * 8, Callback.addr(hRegExp));

		Mem.setPtr(helpersTable, H_CONST_HEAP_CTL * 8, Heap.ctl);
		Mem.setPtr(helpersTable, H_CONST_ROOT_SHAPE * 8, Heap.rootShape);
		Mem.setI64(helpersTable, H_CONST_OBJ_PROTO * 8, Rt.objProto);
		Mem.setPtr(helpersTable, H_CONST_ASCII1 * 8, Heap.ascii1);
		Mem.setPtr(helpersTable, H_CONST_EMPTY_STR * 8, Heap.emptyStr);
		Mem.setPtr(helpersTable, H_CONST_REG_LIMIT * 8, Mem.stack(8).add(-(4 * 1024 * 1024)));
		Mem.setPtr(helpersTable, H_CONST_EPOCH_PTR * 8, Heap.protoEpochPtr);
		Mem.setI64(helpersTable, H_CONST_ARR_PROTO * 8, Rt.arrProto);
		Mem.setPtr(helpersTable, H_CONST_GLOBALS * 8, Ir.globals);
		Mem.setPtr(helpersTable, H_CONST_NEWTARGET_PTR * 8, Vm.curNewTargetPtr);
		Mem.setPtr(helpersTable, H_DEOPT * 8, Callback.addr(hDeopt));
		Mem.setPtr(helpersTable, H_DEOPT_INLINE * 8, Callback.addr(hDeoptInline));
		Mem.setPtr(helpersTable, H_MAT_OBJ * 8, Callback.addr(hMatObj));
	}

	static function emitEntryTramp():Ptr {
		// Outer C/Haxe -> JIT entry trampoline: saves & pins VM-constant regs (R_GLOB=x21, R_HELP=x22,
		// R_TINT=x27, R_TMIN=x28) ONCE so JIT-to-JIT calls never save/restore/reload them!
		// Args: x0=target, x1=regs, x2=fn, x3=globals, x4=helpers
		var a = new Asm();
		a.pair(false, 29, 30, Asm.SP, -48, 1);
		a.movSp(29, Asm.SP);
		a.pair(false, 21, 22, Asm.SP, 16, 0);
		a.pair(false, 27, 28, Asm.SP, 32, 0);
		a.movR(true, 16, 0);
		a.movR(true, 0, 1);
		a.movR(true, 1, 2);
		a.movR(true, R_GLOB, 3);
		a.movR(true, R_HELP, 4);
		var ti = Val.TAG_INT(), tm = Val.TAG_MIN();
		a.movI(true, R_TINT, ti.toInt(), (ti >>> 32).toInt());
		a.movI(true, R_TMIN, tm.toInt(), (tm >>> 32).toInt());
		a.blr(16);
		a.pair(true, 27, 28, Asm.SP, 32, 0);
		a.pair(true, 21, 22, Asm.SP, 16, 0);
		a.pair(true, 29, 30, Asm.SP, 48, 2);
		a.ret();
		a.finish(0, "jitEntryTramp");
		return JitMem.emitRawBytes(a.b.b, a.b.len);
	}

	public static function init() {
		if (!JitMem.isAvailable() || !JitMem.isArm64()) return;
		initHelpers();
		Vm.jitHelpers = helpersTable;
		Vm.jitEntryTramp = emitEntryTramp();
		Vm.jitCompileFn = compileFn;
		Vm.jitCompileOsr = compileOsr;
		Vm.jitMaybeRecompile = maybeRecompile;
	}

	public static function computeIcChecksum(p:Proto):Int {
		var s = 0;
		for (i in 0...p.propIcLen) {
			s = s * 31 + Mem.getI32(p.propIcs, i * Val.PIC_SIZE + Val.PIC_COUNT);
			s = s * 31 + Mem.getI32(p.propIcs, i * Val.PIC_SIZE + Val.PIC_EPOCH);
		}
		for (i in 0...p.elemIcLen) s = s * 31 + Mem.getI32(p.elemIcs, i * Val.EIC_SIZE + Val.EIC_KINDS);
		for (i in 0...p.callIcLen) {
			s = s * 31 + Mem.getI32(p.callIcs, i * Val.CIC_SIZE + Val.CIC_PID);
			s = s * 31 + Mem.getI32(p.callIcs, i * Val.CIC_SIZE + Val.CIC_POLY_N);
		}
		return s;
	}

	public static function maybeRecompile(p:Proto) {
		// Also refresh direct & polymorphic JIT-to-JIT callees whose ICs warmed up since tier-1 compile!
		if (!p.callIcs.isNull()) {
			inline function tryCallee(cpid:Int) {
				if (cpid >= 0 && cpid < Ir.protos.length && cpid != p.id) {
					var cp = Ir.protos[cpid];
					if (cp.recompileCount < 3 && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 1 && (computeIcChecksum(cp) != cp.icChecksum || (!cp.isTier2 && SsaBuilder.enabled))) {
						maybeRecompileOne(cp);
					}
				}
			}
			for (i in 0...p.callIcLen) {
				var cic = p.callIcs.add(i * Val.CIC_SIZE);
				var cpid = Mem.getI32(cic, Val.CIC_PID);
				if (cpid >= 0) {
					tryCallee(cpid);
				} else if (cpid == -2) {
					var pn = Mem.getI32(cic, Val.CIC_POLY_N);
					if (pn > 4) pn = 4;
					for (k in 0...pn) tryCallee(Mem.getI32(cic, Val.CIC_POLY_PIDS + k * 4));
				}
			}
		}
		maybeRecompileOne(p);
	}

	static function maybeRecompileOne(p:Proto) {
		if (p.recompileCount >= 3 || Mem.getI32(p.meta, Val.FM_JIT_STATE) != 1) return;
		var cs = computeIcChecksum(p);
		var trySsa = SsaBuilder.enabled && !p.isTier2 && p.deoptCount < 3 && SsaBuilder.canCompile(p);
		if (cs == p.icChecksum && !trySsa) return;
		p.recompileCount++;
		p.icChecksum = cs;
		Mem.setI32(p.meta, Val.FM_JIT_STATE, 2);
		var t0 = haxe.Timer.stamp();
		var ptr = Ptr.nil();
		if (trySsa) {
			ptr = SsaA64.compile(p);
			if (!ptr.isNull()) {
				p.isTier2 = true;
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa] compiled ${p.name}#${p.id} (ARM64)\n');
			}
		}
		if (ptr.isNull()) {
			var c = new JitA64(p, -1);
			ptr = c.build();
			if (!ptr.isNull()) p.tier1Entry = ptr;
		}
		compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		if (!ptr.isNull()) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, ptr);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
			compileCount++;
		} else {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
		}
	}

	// ---- @:hxmc.callback C-ABI slow-path helpers ----

	@:hxmc.callback @:hxmc.fast static function hAdd(a:I64, b:I64):I64 { prof(0); return Rt.addVals(a, b); }
	@:hxmc.callback @:hxmc.fast static function hSub(a:I64, b:I64):I64 { prof(1); return Rt.subVals(a, b); }
	@:hxmc.callback @:hxmc.fast static function hMul(a:I64, b:I64):I64 { prof(2); return Rt.mulVals(a, b); }
	@:hxmc.callback @:hxmc.fast static function hDiv(a:I64, b:I64):I64 { prof(3); return Rt.divVals(a, b); }
	@:hxmc.callback @:hxmc.fast static function hMod(a:I64, b:I64):I64 { prof(4); return Rt.modVals(a, b); }
	@:hxmc.callback @:hxmc.fast static function hPow(a:I64, b:I64):I64 { prof(5); return Val.ofNum(Math.pow(Rt.toNum(a), Rt.toNum(b))); }
	@:hxmc.callback @:hxmc.fast static function hToInt32(v:I64):Int { prof(6); return Rt.toInt32(v); }
	@:hxmc.callback @:hxmc.fast static function hToNum(v:I64):I64 {
		prof(7);
		if (Val.isNum(v)) return v;
		var f = Rt.toNum(v);
		return Rt.hasExc ? Val.EXC() : Val.ofNum(f);
	}
	@:hxmc.callback @:hxmc.fast static function hTruthy(v:I64):Int { prof(8); return Rt.truthy(v) ? 1 : 0; }
	@:hxmc.callback @:hxmc.fast static function hStrictEq(a:I64, b:I64):Int { prof(9); return Rt.strictEq(a, b) ? 1 : 0; }
	@:hxmc.callback @:hxmc.fast static function hLooseEq(a:I64, b:I64):Int { prof(10); var r = Rt.looseEq(a, b); return Rt.hasExc ? -1 : (r ? 1 : 0); }
	@:hxmc.callback @:hxmc.fast static function hRelCmp(a:I64, b:I64, op:Int):Int { prof(11); var r = Rt.relCmp(a, b, op); return Rt.hasExc ? -1 : (r ? 1 : 0); }
	@:hxmc.callback @:hxmc.fast static function hGetProp(v:I64, ic:Ptr):I64 {
		prof(12);
		if (profile) {
			var k = Heap.toHx(Mem.getPtr(ic, Val.PIC_NAME)) + "(t=" + Val.tagOf(v) + ",cnt=" + Mem.getI32(ic, Val.PIC_COUNT) + ")";
			var prev = profProps.get(k);
			profProps.set(k, prev == null ? 1 : prev + 1);
		}
		return Rt.getPropIC(v, ic);
	}
	@:hxmc.callback @:hxmc.fast static function hSetProp(v:I64, ic:Ptr, val:I64):I64 { prof(13); return Rt.setPropIC(v, ic, val); }
	@:hxmc.callback @:hxmc.fast static function hGetElem(o:I64, k:I64, eic:Ptr):I64 { prof(14); return Rt.getElemIC(o, k, eic); }
	@:hxmc.callback @:hxmc.fast static function hSetElem(o:I64, k:I64, v:I64, eic:Ptr):I64 { prof(15); return Rt.setElemIC(o, k, v, eic); }
	@:hxmc.callback @:hxmc.fast static function hGetLen(v:I64):I64 {
		prof(16);
		if (Val.isArr(v)) return Val.ofInt(Mem.getI32(Val.asPtr(v), Val.ARR_LEN));
		if (Val.isStr(v)) return Val.ofInt(Heap.strLen(Val.asPtr(v)));
		return Rt.getProp(v, Rt.sLength);
	}
	@:hxmc.callback @:hxmc.fast static function hNewObj(proto:I64):I64 { prof(17); return Val.ofObj(Heap.newObj(proto)); }
	@:hxmc.callback @:hxmc.fast static function hNewArr(base:Ptr, n:Int):I64 {
		prof(18);
		var a = Heap.newArr(0, n > 0 ? n : 4, Val.ELEM_INT, Rt.arrProto);
		for (i in 0...n) Heap.arrPush(a, Mem.getI64(base, i * 8));
		return Val.ofArr(a);
	}
	@:hxmc.callback @:hxmc.fast static function hCall(callee:I64, args:Ptr, argc:Int, cic:Ptr):I64 {
		prof(19);
		if (!cic.isNull() && Val.isFn(callee)) {
			var cf = Val.asPtr(callee);
			Val.recordCic(cic, cf, Mem.getI32(cf, Val.FN_PROTO_ID));
		}
		return Vm.callValue(callee, Val.UNDEF(), args, argc);
	}
	@:hxmc.callback @:hxmc.fast static function hCallMethod(recv:I64, callee:I64, args:Ptr, argc:Int, cic:Ptr):I64 {
		prof(20);
		if (profile && Val.isFn(callee)) {
			var cpid = Mem.getI32(Val.asPtr(callee), Val.FN_PROTO_ID);
			var k = (cpid >= 0 ? Ir.protos[cpid].name + "#" + cpid : "B#" + (-(cpid + 1))) + "(argc=" + argc + ",cic=" + (cic.isNull() ? -9 : Mem.getI32(cic, Val.CIC_PID)) + ")";
			var prev = profCalls.get(k);
			profCalls.set(k, prev == null ? 1 : prev + 1);
		}
		if (!cic.isNull() && Val.isFn(callee)) {
			var cf = Val.asPtr(callee);
			var cpid = Mem.getI32(cf, Val.FN_PROTO_ID);
			Val.recordCic(cic, cf, cpid);
			if (cpid == -(Rt.B_FN_CALL + 1) && Val.isFn(recv)) {
				var rpid = Mem.getI32(Val.asPtr(recv), Val.FN_PROTO_ID);
				if (rpid >= 0) Val.recordCallTarget(cic, rpid);
			}
		}
		return Vm.callValue(callee, recv, args, argc);
	}
	@:hxmc.callback @:hxmc.fast static function hCallNew(baseRegs:Ptr, argc:Int, cic:Ptr):I64 {
		prof(21);
		var callee = Mem.getI64(baseRegs, 0);
		var nt = Mem.getI64(baseRegs, 8);
		if (!cic.isNull() && Val.isFn(callee)) {
			var cf = Val.asPtr(callee);
			var cpid = Mem.getI32(cf, Val.FN_PROTO_ID);
			Val.recordCic(cic, cf, cpid);
			if (cpid >= 0 && !Ir.protos[cpid].forwardInitKey.isNull()) {
				var cproto = Rt.fnGetCtorProto(cf);
				var initFn = Rt.getProp(cproto, Ir.protos[cpid].forwardInitKey);
				if (Val.isFn(initFn)) {
					var ipid = Mem.getI32(Val.asPtr(initFn), Val.FN_PROTO_ID);
					if (ipid >= 0) Val.recordForwardCtor(cic, cproto, ipid);
				}
			}
		}
		return Vm.callNewWithTarget(callee, baseRegs.add(16), argc, Val.isFn(nt) ? nt : callee);
	}
	@:hxmc.callback @:hxmc.fast static function hClosure(childPid:Int, parentPid:Int, regs:Ptr, fn:Ptr):I64 {
		prof(22);
		return Vm.makeClosure(childPid, Ir.protos[parentPid], regs, Mem.getPtr(fn, Val.FN_UPVALS));
	}
	@:hxmc.callback @:hxmc.fast static function hTypeof(v:I64):I64 return Rt.typeofVal(v);
	@:hxmc.callback @:hxmc.fast static function hInOp(k:I64, o:I64):I64 return Val.ofBool(Rt.inOp(k, o));
	@:hxmc.callback @:hxmc.fast static function hInstOf(v:I64, c:I64):I64 return Val.ofBool(Rt.instanceofOp(v, c));
	@:hxmc.callback @:hxmc.fast static function hDelElem(o:I64, k:I64):I64 return Rt.delElem(o, k);
	@:hxmc.callback @:hxmc.fast static function hToStr(v:I64):I64 {
		var s = Rt.toStrPtr(v);
		return Rt.hasExc ? Val.EXC() : Val.ofStr(s);
	}
	@:hxmc.callback @:hxmc.fast static function hToObj(v:I64):I64 {
		if (v == Val.UNDEF() || v == Val.NULL()) return Rt.throwError("TypeError", "Cannot convert null/undefined to object");
		return v;
	}
	@:hxmc.callback @:hxmc.fast static function hForInStart(v:I64):I64 return Rt.forInStart(v);
	@:hxmc.callback @:hxmc.fast static function hForInNext(it:I64):I64 return Rt.forInNext(it);
	@:hxmc.callback @:hxmc.fast static function hThrow(v:I64):I64 return Rt.throwExc(v);
	@:hxmc.callback @:hxmc.fast static function hRefErr(slot:Int):I64 return Rt.throwError("ReferenceError", Ir.globalNames[slot] + " is not defined");
	@:hxmc.callback @:hxmc.fast static function hArrPush(arrVal:I64, val:I64):I64 {
		if (!Val.isArr(arrVal)) return Val.ofInt(0);
		return Val.ofInt(Heap.arrPush(Val.asPtr(arrVal), val));
	}
	@:hxmc.callback @:hxmc.fast static function hArrPop(arrVal:I64):I64 {
		if (!Val.isArr(arrVal)) return Val.UNDEF();
		return Heap.arrPop(Val.asPtr(arrVal));
	}
	@:hxmc.callback @:hxmc.fast static function hHeapAlloc(bytes:Int):Ptr return Heap.allocGc(bytes, Val.GC_OBJ);
	@:hxmc.callback @:hxmc.fast static function hCompileFn(pid:Int):Ptr return Vm.jitCompileFn != null ? Vm.jitCompileFn(Ir.protos[pid]) : Ptr.nil();
	@:hxmc.callback @:hxmc.fast static function hNewCell(v:I64):I64 return Val.ofCell(Heap.newCell(v));
	@:hxmc.callback @:hxmc.fast static function hCloseLoc(v:I64):I64 {
		return Val.isCell(v) ? Val.ofCell(Heap.newCell(Mem.getI64(Val.asPtr(v), 0))) : v;
	}
	@:hxmc.callback @:hxmc.fast static function hGlobDecl(pid:Int, declIdx:Int, regs:Ptr, fn:Ptr):Void {
		var p = Ir.protos[pid];
		var upvals = Mem.getPtr(fn, Val.FN_UPVALS);
		for (e in p.globalDecls[declIdx]) {
			if (e.kind == 1 && e.childProtoId >= 0) {
				Mem.setI64(Ir.globals, e.slot * 8, Vm.makeClosure(e.childProtoId, p, regs, upvals));
			} else if (Mem.getI64(Ir.globals, e.slot * 8) == Val.HOLE()) {
				Mem.setI64(Ir.globals, e.slot * 8, Val.UNDEF());
			}
		}
	}
	@:hxmc.callback @:hxmc.fast static function hDefClass(superVal:I64, ctorVal:I64):I64 {
		var parentProto = Val.isFn(superVal) ? Rt.fnGetCtorProto(Val.asPtr(superVal)) : Rt.objProto;
		var protoObj = Heap.newObj(parentProto);
		Rt.objSetOwn(protoObj, Rt.sConstructor, ctorVal);
		var pv = Val.ofObj(protoObj);
		if (Val.isFn(ctorVal)) {
			Mem.setI64(Val.asPtr(ctorVal), Val.FN_CTOR_PROTO, pv);
		}
		return pv;
	}
	@:hxmc.callback @:hxmc.fast static function hDefMeth(objVal:I64, fnVal:I64, namePtr:Ptr, flags:Int):Void {
		if (Val.isFn(fnVal)) Mem.setI64(Val.asPtr(fnVal), Val.FN_HOME, objVal);
		Rt.setProp(objVal, namePtr, fnVal);
		if ((flags & 4) == 0) Rt.markNonEnum(objVal, namePtr);
	}
	@:hxmc.callback @:hxmc.fast static function hAppendArr(dst:I64, src:I64):Void {
		if (Val.isArr(dst) && Val.isArr(src)) {
			var da = Val.asPtr(dst), sa = Val.asPtr(src);
			var n = Mem.getI32(sa, Val.ARR_LEN);
			for (i in 0...n) Heap.arrPush(da, Heap.arrGet(sa, i));
		}
	}
	@:hxmc.callback @:hxmc.fast static function hCopyProps(dst:I64, src:I64):Void {
		if (Val.isObj(dst) && Val.isObj(src)) {
			var ks = Rt.getOwnKeysArr(src);
			var n = Mem.getI32(ks, Val.ARR_LEN);
			var kd = Mem.getPtr(ks, Val.ARR_DATA);
			for (i in 0...n) {
				var kp = Val.asPtr(Mem.getI64(kd, i * 8));
				Rt.objSetOwn(Val.asPtr(dst), kp, Rt.objGetOwn(Val.asPtr(src), kp));
			}
		}
	}
	@:hxmc.callback @:hxmc.fast static function hApplyCall(recv:I64, callee:I64, arrArg:I64):I64 {
		if (!Val.isArr(arrArg)) return Vm.callValue(callee, recv, Ptr.nil(), 0);
		var aa = Val.asPtr(arrArg);
		var n = Mem.getI32(aa, Val.ARR_LEN);
		var abuf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
		for (i in 0...n) Mem.setI64(abuf, i * 8, Heap.arrGet(aa, i));
		var r = Vm.callValue(callee, recv, abuf, n);
		if (n > 16) LibC.free(abuf);
		return r;
	}
	@:hxmc.callback @:hxmc.fast static function hSetProto(o:I64, pr:I64):Void {
		if (Val.isObj(o)) {
			if (Val.isObj(pr)) Heap.markProto(pr);
			Mem.setI64(Val.asPtr(o), Val.OBJ_PROTO, pr);
			Heap.bumpEpoch();
		}
	}
	@:hxmc.callback @:hxmc.fast static function hCharAt(sVal:I64, idxVal:I64):I64 {
		var s = Rt.toStrPtr(sVal);
		var i = Rt.toInt32(idxVal);
		if (i < 0 || i >= Heap.strLen(s)) return Val.ofStr(Heap.emptyStr);
		return Val.ofStr(Heap.strCharStr(s, i));
	}
	@:hxmc.callback @:hxmc.fast static function hCharCode(sVal:I64, idxVal:I64):I64 {
		var s = Rt.toStrPtr(sVal);
		var i = Rt.toInt32(idxVal);
		if (i < 0 || i >= Heap.strLen(s)) return Val.CANON_NAN();
		return Val.ofInt(Heap.strCodeAt(s, i));
	}
	@:hxmc.callback @:hxmc.fast static function hForOfStart(src:I64):I64 {
		return Val.ofCell(Heap.newIter(src, Val.UNDEF(), 0));
	}
	@:hxmc.callback @:hxmc.fast static function hForOfNext(itVal:I64):I64 {
		var it = Val.asPtr(itVal);
		var src = Mem.getI64(it, 0);
		var idx = Mem.getI32(it, 16);
		if (Val.isArr(src)) {
			var arr = Val.asPtr(src);
			if (idx < Mem.getI32(arr, Val.ARR_LEN)) { Mem.setI32(it, 16, idx + 1); return Heap.arrGet(arr, idx); }
		} else if (Val.isStr(src)) {
			var s = Val.asPtr(src);
			if (idx < Heap.strLen(s)) {
				Mem.setI32(it, 16, idx + 1);
				return Val.ofStr(Heap.strCharStr(s, idx));
			}
		}
		return Val.HOLE();
	}
	@:hxmc.callback @:hxmc.fast static function hRestArgs():I64 return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, Rt.arrProto));
	@:hxmc.callback @:hxmc.fast static function hStackOvf():I64 return Rt.throwError("RangeError", "Maximum call stack size exceeded");
	@:hxmc.callback @:hxmc.fast static function hCheckCtor():I64 {
		if (Vm.getNewTarget() == Val.UNDEF()) return Rt.throwError("TypeError", "Class constructor cannot be invoked without 'new'");
		return Val.UNDEF();
	}
	@:hxmc.callback @:hxmc.fast static function hThrowCtorRet():I64 {
		return Rt.throwError("TypeError", "Derived constructors may only return object or undefined");
	}
	@:hxmc.callback @:hxmc.fast static function hGetSuperVal(pr:I64, kv:I64):I64 {
		return (pr == Val.NULL() || pr == Val.UNDEF()) ? Val.UNDEF() : Rt.getElemIC(pr, kv, Ptr.nil());
	}
	@:hxmc.callback @:hxmc.fast static function hMathSin(v:I64):I64 return Val.ofDbl(Math.sin(Val.toNumFast(v)));
	@:hxmc.callback @:hxmc.fast static function hMathCos(v:I64):I64 return Val.ofDbl(Math.cos(Val.toNumFast(v)));
	@:hxmc.callback @:hxmc.fast static function hRegExp(pat:I64, flags:I64):I64 return RegExpRt.makeFromVals(pat, flags);
	@:hxmc.callback @:hxmc.fast static function hDeopt(regs:Ptr, fn:Ptr, startPc:Int, pid:Int):I64 {
		var p = Ir.protos[pid];
		p.deoptCount++;
		p.markDeoptPc(startPc);
		if (SsaBuilder.trace) {
			var dop = startPc >= 0 && startPc < p.insLen ? (Mem.getI32(p.ins, startPc * 8) & 0xFF) : -1;
			Sys.stderr().writeString('[ssa-deopt] ${p.name}#${p.id} pc=${startPc} op=${dop} cnt=${p.deoptCount}\n');
		}
		var res = Vm.interpLoop(p, fn, regs, Ptr.nil(), 0, startPc);
		if (p.deoptCount <= 2) {
			// Recompile Tier-2 SSA with the newly recorded sawDbl & IC feedback from interpLoop!
			var np = JitMem.isX64() ? SsaX64.compile(p) : SsaA64.compile(p);
			if (!np.isNull()) {
				Mem.setPtr(p.meta, Val.FM_ENTRY, np);
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-reopt] ${p.name}#${p.id}\n');
			} else if (!p.tier1Entry.isNull()) {
				Mem.setPtr(p.meta, Val.FM_ENTRY, p.tier1Entry);
				p.isTier2 = false;
			}
		} else if (!p.tier1Entry.isNull()) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, p.tier1Entry);
			p.isTier2 = false;
		}
		return res;
	}

	@:hxmc.callback @:hxmc.fast static function hMatObj(protoOrNt:I64, isCtor:Int, shapePtr:Ptr, shapeId:Int, fieldsBuf:Ptr, nFields:Int):I64 {
		var protoVal = isCtor != 0 ? Mem.getI64(Val.asPtr(protoOrNt), Val.FN_CTOR_PROTO) : Rt.objProto;
		var obj = Heap.newObj(protoVal);
		if (!shapePtr.isNull() && shapeId > 0) {
			Mem.setPtr(obj, Val.OBJ_SHAPE, shapePtr);
			Mem.setI32(obj, Val.OBJ_SHAPE_ID, shapeId);
		}
		for (i in 0...nFields) {
			Mem.setI64(obj, Val.OBJ_INLINE + i * 8, Mem.getI64(fieldsBuf, i * 8));
		}
		return Val.ofObj(obj);
	}

	@:hxmc.callback @:hxmc.fast static function hDeoptInline(regs:Ptr, rootFn:Ptr, valsBuf:Ptr, chainId:Int):I64 {
		var chain = SsaIr.SsaDeoptChain.table[chainId];
		var rootP = Ir.protos[chain.rootProtoId];
		rootP.deoptCount++;
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-deopt-inline] root=${rootP.name}#${rootP.id} frames=${chain.frames.length} cnt=${rootP.deoptCount}\n');
		}
		var prevRes:I64 = Val.UNDEF();
		var prevRetVreg = -1;
		for (i in 0...chain.frames.length) {
			var fd = chain.frames[i];
			var cp = Ir.protos[fd.protoId];
			if (i == 0) cp.markDeoptPc(fd.pc);
			var fRegs = LibC.malloc((cp.numRegs * 8 : I64));
			for (k in 0...cp.numRegs) Mem.setI64(fRegs, k * 8, Val.UNDEF());
			for (j in 0...fd.vregs.length) {
				Mem.setI64(fRegs, fd.vregs[j] * 8, Mem.getI64(valsBuf, (fd.valsOff + j) * 8));
			}
			if (i > 0 && prevRetVreg >= 0) {
				Mem.setI64(fRegs, prevRetVreg * 8, prevRes);
			}
			var cfnVal = Mem.getI64(valsBuf, fd.fnOff * 8);
			var cfn = Val.asPtr(cfnVal);
			var r = Vm.interpLoop(cp, cfn, fRegs, Ptr.nil(), 0, fd.pc);
			LibC.free(fRegs);
			if (r == Val.EXC()) {
				prevRes = Val.EXC();
				break;
			}
			if (fd.isCtor && !Val.isObj(r) && !Val.isArr(r) && !Val.isFn(r)) {
				r = Mem.getI64(valsBuf, fd.thisOff * 8);
			}
			prevRes = r;
			prevRetVreg = fd.retVreg;
		}
		var finalRes:I64;
		if (prevRes == Val.EXC()) {
			finalRes = Val.EXC();
		} else {
			if (prevRetVreg >= 0) Mem.setI64(regs, prevRetVreg * 8, prevRes);
			finalRes = Vm.interpLoop(rootP, rootFn, regs, Ptr.nil(), 0, chain.rootPc);
		}
		if (rootP.deoptCount <= 2) {
			var np = JitMem.isX64() ? SsaX64.compile(rootP) : SsaA64.compile(rootP);
			if (!np.isNull()) {
				Mem.setPtr(rootP.meta, Val.FM_ENTRY, np);
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-reopt] ${rootP.name}#${rootP.id}\n');
			} else if (!rootP.tier1Entry.isNull()) {
				Mem.setPtr(rootP.meta, Val.FM_ENTRY, rootP.tier1Entry);
				rootP.isTier2 = false;
			}
		} else if (!rootP.tier1Entry.isNull()) {
			Mem.setPtr(rootP.meta, Val.FM_ENTRY, rootP.tier1Entry);
			rootP.isTier2 = false;
		}
		return finalRes;
	}

	// ---- Public Compilation Entry Points ----

	public static function compileFn(p:Proto):Ptr {
		var existing = Mem.getPtr(p.meta, Val.FM_ENTRY);
		if (!existing.isNull()) return existing;
		if (Mem.getI32(p.meta, Val.FM_JIT_STATE) != 0) return Ptr.nil();
		// Don't JIT functions with try/catch/finally or `arguments` yet — stay in fast interpreter
		if (!isEligible(p)) {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
			return Ptr.nil();
		}
		Mem.setI32(p.meta, Val.FM_JIT_STATE, 2); // compiling (breaks mutual recursion!)
		p.icChecksum = computeIcChecksum(p);
		var t0 = haxe.Timer.stamp();
		if (trace) Sys.stderr().writeString('[jit] compileFn ${p.name} (id=${p.id} ins=${p.insLen} regs=${p.numRegs})\n');
		var c = new JitA64(p, -1);
		var ptr = c.build();
		compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		if (!ptr.isNull()) {
			p.tier1Entry = ptr;
			Mem.setPtr(p.meta, Val.FM_ENTRY, ptr);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
			compileCount++;
		} else {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
		}
		return ptr;
	}

	public static function compileOsr(p:Proto, loopPc:Int):Ptr {
		var ex = p.osrEntries.get(loopPc);
		if (ex != null) return ex;
		if (!isEligible(p)) {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
			return Ptr.nil();
		}
		var t0 = haxe.Timer.stamp();
		if (trace) Sys.stderr().writeString('[jit] compileOsr ${p.name} (id=${p.id} osrPc=${loopPc} ins=${p.insLen} regs=${p.numRegs})\n');
		var c = new JitA64(p, loopPc);
		var ptr = c.build();
		compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		if (!ptr.isNull()) {
			p.osrEntries.set(loopPc, ptr);
			compileCount++;
		}
		return ptr;
	}

	public static function isEligible(p:Proto):Bool {
		if (p.hasCatch) return false;
		var ins = p.ins;
		for (i in 0...p.insLen) {
			var op = Mem.getI32(ins, i * 8) & 0xFF;
			if (op == IrOp.PUSH_CATCH || op == IrOp.POP_CATCH || op == IrOp.GOSUB || op == IrOp.FIN_RET
				|| op == IrOp.REST_ARGS || op == IrOp.GET_ARGUMENTS
				|| op == IrOp.INIT_CTOR || op == IrOp.DEF_CLASS
				|| (op >= IrOp.WITH_GET_VAR && op <= IrOp.EVAL_CALL))
				return false;
		}
		return true;
	}

	// ---- Per-function ARM64 Emitter ----

	var p:Proto;
	var origP:Proto;
	var osrPc:Int; // -1 for normal entry, >= 0 for OSR entry at loop header
	var a:Asm;
	var pcLabels:Array<Int>;
	var epiLabel:Int;
	var excLabel:Int;
	var cold:Array<Void -> Void>;
	var switchPatches:Array<{tblPos:Int, tbl:SwitchTable}>;
	var fastLoops:Map<Int, FastLoop>;
	var slowHdrLabels:Map<Int, Int>;

	// Pinned hot vregs: pinReg[vreg] = 0..31 (GPR) or 32..39 (d8..d15 FPR) or -1
	var pinReg:Array<Int>;
	var pinVregs:Array<Int>;
	var pinHwRegs:Array<Int>;
	var fprPinCount:Int = 0;
	var usesFn:Bool = false;
	var usesGlob:Bool = false;
	// Loop-carried hot array header cache (x14=Arr* or 0 if invalid, x8=data*, w9=len, verified kind+flags==0+epoch!)
	var hotArrVreg:Int = -1;
	var hotArrKind:Int = -1;
	var hotArrCapSlack:Int = 0;
	// Second loop-carried READ-ONLY array cache (callee-saved roDataReg=data* or 0, roLenReg=len!)
	var roArrVreg:Int = -1;
	var roArrKind:Int = -1;
	var roDataReg:Int = -1;
	var roLenReg:Int = -1;
	var roArrEager:Bool = false;
	var hotArrDirtyLen:Bool = false;
	var coldHotArrDirty:Bool = false;
	// Proven always-int32 locals (survive clearKnownInt() once initialized!)
	var alwaysInt:Array<Bool>;
	var firstWritePc:Array<Int>;
	// Fused GET_PROP + CALL_METHOD builtin sites: skipProp[pc]=true, fusedCallBid[callPc]=bid
	var skipProp:Array<Bool>;
	var fusedCallBid:Map<Int, Int>;
	var fusedCallPic:Map<Int, Int>;
	var fusedCallRecv:Map<Int, Int>; // real local recv vreg (e.g. `stack` instead of temp `S0`)!
	var deadCallDst:Map<Int, Bool>;
	// Direct inlining state (up to 2 levels, using negative fp-relative stack slots)
	var inlineDepth:Int = 0;
	var inlineFpOff:Int = 0; // 0 when outer fn; -256 (depth 1) or -512 (depth 2) when inlined
	var inlineBytes:Int = 0; // 0 or 512 reserved below x29 in prologue
	var inlineStack:Array<Int>;
	// Basic-block knownInt, knownF64, epochChecked, shadow GPR (x10..x13), and shadow FPR (d2..d7) caches
	var knownInt:Array<Bool>;
	var knownF64:Array<Bool>;
	var isIrTgt:Array<Bool>;
	var epochChecked:Bool = false;
	var shadowVreg:Array<Int>; // length 4: vreg cached in x10..x13, or -1
	var shadowNext:Int = 0;
	var inCold:Bool = false;
	var coldShadowSnap:Array<Int>;
	var fprShadowVreg:Array<Int>; // length 6: knownF64 vreg cached in d2..d7, or -1
	var fprShadowNext:Int = 0;
	var coldFprSnap:Array<Int>;

	function new(p:Proto, osrPc:Int, ?origP:Proto) {
		this.p = p;
		this.origP = origP != null ? origP : p;
		this.osrPc = osrPc;
		this.a = new Asm();
		this.cold = [];
		this.switchPatches = [];
		this.fastLoops = new Map();
		this.slowHdrLabels = new Map();
		this.pinReg = [];
		this.pinVregs = [];
		this.pinHwRegs = [];
		this.skipProp = [];
		this.fusedCallBid = new Map();
		this.fusedCallPic = new Map();
		this.fusedCallRecv = new Map();
		this.deadCallDst = new Map();
		this.inlineStack = [p.id];
		this.knownInt = [];
		this.knownF64 = [];
		this.isIrTgt = [];
		this.alwaysInt = [];
		this.firstWritePc = [];
		this.shadowVreg = [-1, -1, -1, -1];
		this.coldShadowSnap = [-1, -1, -1, -1];
		this.fprShadowVreg = [-1, -1, -1, -1, -1, -1];
		this.coldFprSnap = [-1, -1, -1, -1, -1, -1];
	}

	inline function clearFprShadow() {
		fprShadowVreg[0] = -1; fprShadowVreg[1] = -1; fprShadowVreg[2] = -1;
		fprShadowVreg[3] = -1; fprShadowVreg[4] = -1; fprShadowVreg[5] = -1;
	}
	inline function invalidateFprShadow(vreg:Int) {
		if (!inCold) {
			for (k in 0...6) if (fprShadowVreg[k] == vreg) fprShadowVreg[k] = -1;
		}
	}
	inline function invalidateGprShadow(vreg:Int) {
		if (!inCold) {
			for (k in 0...4) if (shadowVreg[k] == vreg) shadowVreg[k] = -1;
		}
	}
	inline function findFprShadow(vreg:Int):Int {
		if (inCold) return -1;
		if (fprShadowVreg[0] == vreg) return 2;
		if (fprShadowVreg[1] == vreg) return 3;
		if (fprShadowVreg[2] == vreg) return 4;
		if (fprShadowVreg[3] == vreg) return 5;
		if (fprShadowVreg[4] == vreg) return 6;
		if (fprShadowVreg[5] == vreg) return 7;
		return -1;
	}
	inline function clearShadow() {
		shadowVreg[0] = -1; shadowVreg[1] = -1; shadowVreg[2] = -1; shadowVreg[3] = -1;
		clearFprShadow();
	}
	inline function clearBbState(pc:Int = 0) {
		clearKnownInt();
		clearKnownF64();
		if (inlineFpOff == 0) {
			for (r in 0...alwaysInt.length) {
				if (alwaysInt[r] && firstWritePc[r] >= 0 && firstWritePc[r] < pc) knownInt[r] = true;
			}
		}
		clearShadow();
		epochChecked = false;
		hotArrCapSlack = 0;
		hotArrDirtyLen = false;
	}
	inline function emitFlushHotArrLen() {
		if (hotArrDirtyLen) {
			var skipF = a.newLabel();
			a.cbz(true, 14, skipF);
			a.ldst(false, 4, false, false, 9, 14, Val.ARR_LEN);
			a.bind(skipF);
			hotArrDirtyLen = false;
		}
	}
	inline function emitColdFlushHotArrLen(wasDirty:Bool) {
		if (wasDirty) {
			var skipF = a.newLabel();
			a.cbz(true, 14, skipF);
			a.ldst(false, 4, false, false, 9, 14, Val.ARR_LEN);
			a.bind(skipF);
		}
	}
	inline function emitInvalidateHotArr() {
		emitFlushHotArrLen();
		if (hotArrVreg >= 0) a.movI(true, 14, 0, 0);
		hotArrCapSlack = 0;
	}
	inline function emitInvalidateRoArr() {
		if (roArrVreg >= 0) a.movI(true, roDataReg, 0, 0);
	}
	inline function findShadow(vreg:Int):Int {
		if (inCold) return -1;
		if (shadowVreg[0] == vreg) return 10;
		if (shadowVreg[1] == vreg) return 11;
		if (shadowVreg[2] == vreg) return 12;
		if (shadowVreg[3] == vreg) return 13;
		return -1;
	}
	function restoreColdShadow() {
		// Invalidate hotArr (x14=0), roArr (roDataReg=0), and reload live x10..x13 + d2..d7 after cold C/JS call!
		if (hotArrVreg >= 0) a.movI(true, 14, 0, 0);
		if (roArrVreg >= 0) a.movI(true, roDataReg, 0, 0);
		for (k in 0...4) {
			var v = coldShadowSnap[k];
			if (v >= 0) loadVNoShadow(10 + k, v);
		}
		for (k in 0...6) {
			var v = coldFprSnap[k];
			if (v >= 0) loadF64NoShadow(2 + k, v);
		}
	}
	// Inline refresh stub (emitted in cold section) for roArrVreg -> roDataReg=data*, roLenReg=len!
	// Verifies roArr != hotArr (zero aliasing!) and preserves x0..x7, x8, x9, x10..x13, x14!
	function emitRoArrRefresh(refreshL:Int, retryL:Int, fallbackL:Int) {
		var failL = a.newLabel();
		a.bind(refreshL);
		loadVNoShadow(16, roArrVreg);
		if (hotArrVreg >= 0) {
			loadVNoShadow(17, hotArrVreg);
			a.cmpR(true, 16, 17);
			a.bcond(Asm.EQ, failL); // alias with mutable hotArr -> fallback!
		}
		checkTagIn(16, 17, 5); // T_ARR (-5)
		a.bcond(Asm.NE, failL);
		a.logicI(0, true, 16, 16, -1, 0xFFFF); // x16 = Arr*
		a.ldst(true, 4, false, false, roLenReg, 16, Val.ARR_LEN);
		a.pair(true, 17, roDataReg, 16, Val.ARR_KIND, 0); // x17 = kind|flags, roDataReg = data*
		a.cbz(true, roDataReg, failL); // empty array has data* == 0!
		a.cmpI(false, 17, roArrKind); // 32-bit kind check!
		a.bcond(Asm.NE, failL);
		a.bLabel(retryL);
		a.bind(failL);
		a.movI(true, roDataReg, 0, 0);
		a.bLabel(fallbackL);
	}
	// Inline refresh stub (emitted in cold section) for hotArrVreg -> x14=Arr*, x8=data*, w9=len!
	// Preserves x0..x7 and x10..x13!
	function emitHotArrRefresh(refreshL:Int, retryL:Int, slowL:Int) {
		var curEpoch = Heap.protoEpoch;
		var failL = a.newLabel();
		a.bind(refreshL);
		ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
		a.ldst(true, 4, false, false, 17, 16, 0);
		if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
		else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
		a.bcond(Asm.NE, failL);
		loadVNoShadow(14, hotArrVreg);
		checkTag(14, 5); // T_ARR (-5)
		a.bcond(Asm.NE, failL);
		a.logicI(0, true, 14, 14, -1, 0xFFFF); // x14 = Arr*
		a.pair(true, 17, 8, 14, Val.ARR_KIND, 0); // x17 = kind|flags, x8 = data*
		a.cmpI(true, 17, hotArrKind); // 64-bit: checks BOTH kind == hotArrKind AND flags == 0!
		a.bcond(Asm.NE, failL);
		a.ldst(true, 4, false, false, 9, 14, Val.ARR_LEN); // w9 = len
		a.bLabel(retryL);
		a.bind(failL);
		a.movI(true, 14, 0, 0);
		a.bLabel(slowL);
	}

	inline function addCold(fn:Void -> Void) {
		var capP = p;
		var capOff = inlineFpOff;
		var capPin = pinReg;
		var capGlob = usesGlob;
		var capDirty = hotArrDirtyLen;
		var capSnap = [shadowVreg[0], shadowVreg[1], shadowVreg[2], shadowVreg[3]];
		var capFprSnap = [fprShadowVreg[0], fprShadowVreg[1], fprShadowVreg[2], fprShadowVreg[3], fprShadowVreg[4], fprShadowVreg[5]];
		cold.push(() -> {
			var prevP = p, prevOff = inlineFpOff, prevPin = pinReg, prevGlob = usesGlob, prevCold = inCold, prevSnap = coldShadowSnap, prevFprSnap = coldFprSnap, prevDirty = coldHotArrDirty;
			p = capP; inlineFpOff = capOff; pinReg = capPin; usesGlob = capGlob; inCold = true; coldShadowSnap = capSnap; coldFprSnap = capFprSnap; coldHotArrDirty = capDirty;
			fn();
			p = prevP; inlineFpOff = prevOff; pinReg = prevPin; usesGlob = prevGlob; inCold = prevCold; coldShadowSnap = prevSnap; coldFprSnap = prevFprSnap; coldHotArrDirty = prevDirty;
		});
	}

	inline function resetKnownInt(n:Int) {
		knownInt = new Array<Bool>();
		knownInt.resize(n);
		for (i in 0...n) knownInt[i] = false;
	}
	inline function clearKnownInt() {
		for (i in 0...knownInt.length) knownInt[i] = false;
	}
	inline function isKnownInt(vreg:Int):Bool {
		return vreg >= 0 && vreg < knownInt.length && knownInt[vreg];
	}
	inline function setKnownInt(vreg:Int, v:Bool) {
		if (vreg >= 0 && vreg < knownInt.length) knownInt[vreg] = v;
	}
	inline function resetKnownF64(n:Int) {
		knownF64 = new Array<Bool>();
		knownF64.resize(n);
		for (i in 0...n) knownF64[i] = false;
	}
	inline function clearKnownF64() {
		for (i in 0...knownF64.length) knownF64[i] = false;
	}
	inline function isKnownF64(vreg:Int):Bool {
		return vreg >= 0 && vreg < knownF64.length && knownF64[vreg];
	}
	inline function setKnownF64(vreg:Int, v:Bool) {
		if (vreg >= 0 && vreg < knownF64.length) knownF64[vreg] = v;
	}

	// Extra ARM64 instruction encodings not in hxmc.a64.Asm
	inline function fmovD(dd:Int, dn:Int) a.b.u32(0x1E604000 | ((dn & 31) << 5) | (dd & 31));
	inline function smull(xd:Int, wn:Int, wm:Int) a.b.u32(0x9B207C00 | (wm << 16) | (wn << 5) | xd);
	inline function frintz(d:Int, n:Int) a.b.u32(0x1E65C000 | ((n & 31) << 5) | (d & 31));
	inline function fmin(d:Int, n:Int, m:Int) a.b.u32(0x1E605800 | ((m & 31) << 16) | ((n & 31) << 5) | (d & 31));
	inline function fmax(d:Int, n:Int, m:Int) a.b.u32(0x1E604800 | ((m & 31) << 16) | ((n & 31) << 5) | (d & 31));
	inline function cneg(x:Bool, d:Int, n:Int, cond:Int) a.b.u32((x ? 0x80000000 : 0) | 0x5A800400 | (n << 16) | ((cond ^ 1) << 12) | (n << 5) | d);
	inline function strD(dt:Int, rn:Int, off:Int) a.b.u32(0xFD000000 | (((off >>> 3) & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	inline function ldrD(dt:Int, rn:Int, off:Int) a.b.u32(0xFD400000 | (((off >>> 3) & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	inline function checkTag(r:Int, negTag:Int) {
		a.asrI(true, 16, r, 48);
		a.cmnI(true, 16, negTag); // STR=3, OBJ=4, ARR=5, FN=6, CELL=7
	}
	inline function checkTagIn(r:Int, tmp:Int, negTag:Int) {
		a.asrI(true, tmp, r, 48);
		a.cmnI(true, tmp, negTag);
	}
	inline function subSp(bytes:Int) {
		if (bytes < 4096) a.addSubI(2, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(2, true, Asm.SP, Asm.SP, 16); }
	}
	inline function addSp(bytes:Int) {
		if (bytes < 4096) a.addSubI(0, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(0, true, Asm.SP, Asm.SP, 16); }
	}
	inline function movI64(d:Int, v:I64) a.movI(true, d, v.toInt(), (v >>> 32).toInt());
	inline function movPtr(d:Int, ptr:Ptr) movI64(d, ptr.toI64());

	// Load/store with arbitrary signed offset from base reg (handles offsets outside ldst range via scratch x15)
	function ldr64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(true, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, 15, off, 0);
				a.ldstR(true, 8, false, true, rt, rn, 15, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, 15, rn, pos);
				else { a.movI(true, 15, pos, 0); a.addSubR(2, true, 15, rn, 15); }
				a.ldst(true, 8, false, true, rt, 15, 0);
			}
		}
	}

	function str64(rt:Int, rn:Int, off:Int) {
		if (!a.ldst(false, 8, false, true, rt, rn, off)) {
			if (off >= 0) {
				a.movI(true, 15, off, 0);
				a.ldstR(false, 8, false, true, rt, rn, 15, false, 3);
			} else {
				var pos = -off;
				if (pos < 4096) a.addSubI(2, true, 15, rn, pos);
				else { a.movI(true, 15, pos, 0); a.addSubR(2, true, 15, rn, 15); }
				a.ldst(false, 8, false, true, rt, 15, 0);
			}
		}
	}

	function ldrD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			ldrD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, 15, off, 0);
			a.addSubR(0, true, 15, rn, 15);
			ldrD(dt, 15, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, 15, rn, pos);
			else { a.movI(true, 15, pos, 0); a.addSubR(2, true, 15, rn, 15); }
			ldrD(dt, 15, 0);
		}
	}

	function strD64(dt:Int, rn:Int, off:Int) {
		if (off >= 0 && off < 32760 && (off & 7) == 0) {
			strD(dt, rn, off);
		} else if (off >= 0) {
			a.movI(true, 15, off, 0);
			a.addSubR(0, true, 15, rn, 15);
			strD(dt, 15, 0);
		} else {
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, 15, rn, pos);
			else { a.movI(true, 15, pos, 0); a.addSubR(2, true, 15, rn, 15); }
			strD(dt, 15, 0);
		}
	}

	function loadF64NoShadow(dt:Int, vreg:Int) {
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) {
			var pd = pr - 32 + 8;
			if (pd != dt) fmovD(dt, pd);
		} else if (pr >= 0) {
			a.fmovFromGpr(dt, pr);
		} else if (inlineFpOff == 0) {
			ldrD64(dt, R_REGS, vreg * 8);
		} else {
			ldrD64(dt, 29, inlineFpOff + vreg * 8);
		}
	}

	function getKnownF64Reg(vreg:Int, scratchD:Int, avoidD:Int):Int {
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) return pr - 32 + 8;
		var fs = findFprShadow(vreg);
		if (fs >= 0) return fs;
		if (pr >= 0) {
			a.fmovFromGpr(scratchD, pr);
			return scratchD;
		}
		var sr = findShadow(vreg);
		if (sr >= 0) {
			a.fmovFromGpr(scratchD, sr);
			return scratchD;
		}
		// Load directly into an FPR shadow slot if hot so repeated reads (x*x) hit at 0 cost!
		if (!inCold) {
			var slot = fprShadowNext;
			fprShadowNext = (fprShadowNext + 1) % 6;
			if (2 + slot == avoidD) { slot = fprShadowNext; fprShadowNext = (fprShadowNext + 1) % 6; }
			fprShadowVreg[slot] = vreg;
			var dt = 2 + slot;
			if (inlineFpOff == 0) ldrD64(dt, R_REGS, vreg * 8);
			else ldrD64(dt, 29, inlineFpOff + vreg * 8);
			return dt;
		}
		loadF64NoShadow(scratchD, vreg);
		return scratchD;
	}

	function pickF64Dst(ra:Int, avoid1:Int, avoid2:Int):Int {
		var pr = (inlineFpOff == 0 && ra < pinReg.length) ? pinReg[ra] : -1;
		if (pr >= 32) return pr - 32 + 8;
		if (!inCold) {
			for (k in 0...6) {
				if (fprShadowVreg[k] == ra && 2 + k != avoid1 && 2 + k != avoid2) return 2 + k;
			}
			for (_ in 0...6) {
				var slot = fprShadowNext;
				fprShadowNext = (fprShadowNext + 1) % 6;
				if (2 + slot != avoid1 && 2 + slot != avoid2) return 2 + slot;
			}
		}
		return Asm.D0;
	}

	function storeF64(vreg:Int, dSrc:Int) {
		if (!inCold && inlineFpOff == 0) {
			if (vreg == hotArrVreg) emitInvalidateHotArr();
			if (vreg == roArrVreg) emitInvalidateRoArr();
		}
		invalidateGprShadow(vreg);
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) {
			var pd = pr - 32 + 8;
			if (pd != dSrc) fmovD(pd, dSrc);
			invalidateFprShadow(vreg);
		} else {
			if (pr >= 0) a.fmovToGpr(pr, dSrc);
			else if (inlineFpOff == 0) strD64(dSrc, R_REGS, vreg * 8);
			else strD64(dSrc, 29, inlineFpOff + vreg * 8);
			if (!inCold) {
				var slot = -1;
				for (k in 0...6) if (fprShadowVreg[k] == vreg) { slot = k; break; }
				if (dSrc >= 2 && dSrc <= 7) {
					if (slot >= 0 && slot != dSrc - 2) fprShadowVreg[slot] = -1;
					fprShadowVreg[dSrc - 2] = vreg;
				} else {
					if (slot < 0) {
						slot = fprShadowNext;
						fprShadowNext = (fprShadowNext + 1) % 6;
						fprShadowVreg[slot] = vreg;
					}
					fmovD(2 + slot, dSrc);
				}
			}
		}
		setKnownInt(vreg, false);
		setKnownF64(vreg, true);
	}

	// Compute address of vreg slot into `rt` (for passing contiguous arg slices to helpers)
	function addrV(rt:Int, vreg:Int) {
		if (inlineFpOff == 0) {
			var off = vreg * 8;
			if (off < 4096) a.addSubI(0, true, rt, R_REGS, off);
			else { a.movI(true, rt, off, 0); a.addSubR(0, true, rt, R_REGS, rt); }
		} else {
			var off = inlineFpOff + vreg * 8; // negative
			var pos = -off;
			if (pos < 4096) a.addSubI(2, true, rt, 29, pos);
			else { a.movI(true, rt, pos, 0); a.addSubR(2, true, rt, 29, rt); }
		}
	}

	inline function loadVNoShadow(rt:Int, vreg:Int) {
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) {
			a.fmovToGpr(rt, pr - 32 + 8);
		} else if (pr >= 0) {
			if (rt != pr) a.movR(true, rt, pr);
		} else if (inlineFpOff == 0) {
			ldr64(rt, R_REGS, vreg * 8);
		} else {
			ldr64(rt, 29, inlineFpOff + vreg * 8);
		}
	}

	inline function loadV(rt:Int, vreg:Int) {
		var sr = findShadow(vreg);
		if (sr >= 0) {
			if (rt != sr) a.movR(true, rt, sr);
		} else {
			loadVNoShadow(rt, vreg);
		}
	}

	inline function regOf(vreg:Int, scratch:Int):Int {
		var sr = findShadow(vreg);
		if (sr >= 0) return sr;
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) { a.fmovToGpr(scratch, pr - 32 + 8); return scratch; }
		if (pr >= 0) return pr;
		if (inlineFpOff == 0) ldr64(scratch, R_REGS, vreg * 8);
		else ldr64(scratch, 29, inlineFpOff + vreg * 8);
		return scratch;
	}

	inline function storeV(vreg:Int, rs:Int) {
		if (!inCold) {
			setKnownF64(vreg, false);
			invalidateFprShadow(vreg);
		}
		if (!inCold && inlineFpOff == 0) {
			if (vreg == hotArrVreg) emitInvalidateHotArr();
			if (vreg == roArrVreg && !roArrEager) emitInvalidateRoArr();
		}
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 0 && pr < 32) {
			if (pr != rs) a.movR(true, pr, rs);
		} else {
			if (pr >= 32) a.fmovFromGpr(pr - 32 + 8, rs);
			else if (inlineFpOff == 0) str64(rs, R_REGS, vreg * 8);
			else str64(rs, 29, inlineFpOff + vreg * 8);
			// Write-through into 4-slot shadow GPR cache (x10..x13) for 0-cycle consumer reads!
			if (!inCold) {
				var slot = -1;
				for (k in 0...4) if (shadowVreg[k] == vreg) { slot = k; break; }
				if (slot < 0) {
					slot = shadowNext;
					shadowNext = (shadowNext + 1) & 3;
					if (10 + slot == rs) { slot = shadowNext; shadowNext = (shadowNext + 1) & 3; }
					shadowVreg[slot] = vreg;
				}
				if (10 + slot != rs) a.movR(true, 10 + slot, rs);
			}
		}
		if (!inCold && inlineFpOff == 0 && vreg == roArrVreg && roArrEager) {
			var clearL = a.newLabel(), doneRo = a.newLabel();
			if (hotArrVreg >= 0) {
				loadVNoShadow(17, hotArrVreg);
				a.cmpR(true, rs, 17);
				a.bcond(Asm.EQ, clearL);
			}
			checkTagIn(rs, 17, 5); // T_ARR (-5)
			a.bcond(Asm.NE, clearL);
			a.logicI(0, true, 16, rs, -1, 0xFFFF);
			a.ldst(true, 4, false, false, roLenReg, 16, Val.ARR_LEN);
			a.pair(true, 17, roDataReg, 16, Val.ARR_KIND, 0);
			a.cmpI(false, 17, roArrKind);
			a.bcond(Asm.NE, clearL);
			a.bind(doneRo);
			addCold(() -> {
				a.bind(clearL);
				a.movI(true, roDataReg, 0, 0);
				a.bLabel(doneRo);
			});
		}
	}

	// Flush pinned vregs back to [R_REGS] (touches ZERO GPRs!)
	function flushPins() {
		for (i in 0...pinVregs.length) {
			var hw = pinHwRegs[i];
			if (hw >= 32) strD(hw - 32 + 8, R_REGS, pinVregs[i] * 8);
			else str64(hw, R_REGS, pinVregs[i] * 8);
		}
	}

	function reloadPins() {
		for (i in 0...pinVregs.length) {
			var hw = pinHwRegs[i];
			if (hw >= 32) ldrD(hw - 32 + 8, R_REGS, pinVregs[i] * 8);
			else ldr64(hw, R_REGS, pinVregs[i] * 8);
		}
	}

	inline function loadGlobalsReg(rt:Int) {
		if (usesGlob) {
			if (rt != R_GLOB) a.movR(true, rt, R_GLOB);
		} else {
			ldr64(rt, R_HELP, H_CONST_GLOBALS * 8);
		}
	}

	inline function callHelper(hid:Int) {
		if (inCold) emitColdFlushHotArrLen(coldHotArrDirty);
		else emitFlushHotArrLen();
		ldr64(16, R_HELP, hid * 8);
		a.blr(16);
		if (inCold) {
			restoreColdShadow();
		} else {
			clearShadow();
			emitInvalidateHotArr();
			emitInvalidateRoArr();
		}
	}

	// Check if return value in x0 is Val.EXC() -> jump to excLabel
	inline function checkExc() {
		movI64(16, Val.EXC());
		a.cmpR(true, 0, 16);
		a.bcond(Asm.EQ, excLabel);
	}

	// Check if a callee Proto is eligible to be directly inlined (loop-free small helpers!)
	function canInline(cp:Proto, isNew:Bool = false):Bool {
		if (inlineDepth >= 2) return false;
		if (cp.insLen > 48 || cp.numRegs > 32) return false;
		if (cp.closureVars.length > 0 || cp.switches.length > 0 || cp.needsNewTarget || cp.isDerivedCtor) return false;
		if (!isNew && (cp.hasCheckCtor || cp.isClassCtor)) return false;
		if (!isEligible(cp)) return false;
		for (id in inlineStack) if (id == cp.id) return false;
		// Disallow inline callees that create closures/global decls OR contain loops (keep pinned regs for loops!)
		for (i in 0...cp.insLen) {
			var op = Mem.getI32(cp.ins, i * 8) & 0xFF;
			if (op == IrOp.CLOSURE || op == IrOp.GLOBAL_DECL || op == IrOp.THIS_FUNC || op == IrOp.HOME_OBJECT) return false;
			if (op >= IrOp.JMP && op <= IrOp.NGTE_K_JMP) {
				var tgt = Mem.getI32(cp.ins, i * 8 + 4);
				if (tgt <= i && tgt >= 0) return false;
			}
		}
		return true;
	}

	function computeIrTargets(pr:Proto):Array<Bool> {
		var n = pr.insLen;
		var tgts = new Array<Bool>();
		tgts.resize(n);
		for (i in 0...n) tgts[i] = false;
		var ins = pr.ins;
		for (i in 0...n) {
			var w0 = Mem.getI32(ins, i * 8);
			var op = w0 & 0xFF;
			if (IrOp.isJumpOp(op)) {
				var t = Mem.getI32(ins, i * 8 + 4);
				if (t >= 0 && t < n) tgts[t] = true;
			} else if (op == IrOp.SWITCH_INT) {
				var tbl = pr.switches[Mem.getI32(ins, i * 8 + 4)];
				if (tbl.defaultPc >= 0 && tbl.defaultPc < n) tgts[tbl.defaultPc] = true;
				for (t in tbl.targets) if (t >= 0 && t < n) tgts[t] = true;
			}
		}
		return tgts;
	}

	function hasInlinableCall(pr:Proto):Bool {
		for (i in 0...pr.callIcLen) {
			var pid = Mem.getI32(pr.callIcs, i * Val.CIC_SIZE + Val.CIC_PID);
			if (pid >= 0 && pid != pr.id && canInline(Ir.protos[pid])) return true;
		}
		return false;
	}

	// Scan for fusable `GET_PROP fnReg, recvReg, ic("push"/"pop"/"charCodeAt"/"charAt")` + `CALL_METHOD` pairs!
	function scanFusedMethodCalls() {
		var n = p.insLen;
		skipProp = new Array<Bool>();
		skipProp.resize(n);
		for (i in 0...n) skipProp[i] = false;
		fusedCallBid = new Map();
		fusedCallPic = new Map();
		fusedCallRecv = new Map();
		deadCallDst = new Map();
		isIrTgt = computeIrTargets(p);
		var ins = p.ins;
		var sBase = p.localCount + 1;
		for (i in 0...n) {
			var w0 = Mem.getI32(ins, i * 8);
			if ((w0 & 0xFF) != IrOp.GET_PROP) continue;
			var fnReg = (w0 >>> 8) & 0xFFF;
			var recvReg = (w0 >>> 20) & 0xFFF;
			if (fnReg < sBase) continue; // only fuse temp stack-slot fnReg
			var picIdx = Mem.getI32(ins, i * 8 + 4);
			var pname = Mem.getPtr(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_NAME);
			if (pname != Rt.sPush && pname != Rt.sPop && pname != Rt.sCharCodeAt && pname != Rt.sCharAt) continue;
			// Look ahead for CALL_METHOD using fnReg = rb + 1 (allowing pure forward diamonds like `a < b ? 1 : 0`!)
			var j = i + 1;
			var lim = i + 16 < n ? i + 16 : n;
			var hasBranch = false;
			var maxFwdTgt = -1;
			while (j < lim) {
				if (isIrTgt[j]) hasBranch = true;
				var jw0 = Mem.getI32(ins, j * 8);
				var jop = jw0 & 0xFF;
				var jra = (jw0 >>> 8) & 0xFFF;
				var jrb = (jw0 >>> 20) & 0xFFF;
				var jc  = Mem.getI32(ins, j * 8 + 4);
				if (jop == IrOp.CALL_METHOD && jrb + 1 == fnReg && (jrb == recvReg || (i > 0 && (Mem.getI32(ins, (i - 1) * 8) & 0xFF) == IrOp.MOV && ((Mem.getI32(ins, (i - 1) * 8) >>> 8) & 0xFFF) == jrb))) {
					// If any internal branch/target occurred, verify pure closed diamond dominated by `i`!
					var cfgOk = true;
					if (hasBranch) {
						if (maxFwdTgt > j) cfgOk = false;
						if (cfgOk) {
							for (m in 0...n) {
								if (m > i && m < j) continue;
								var mw0 = Mem.getI32(ins, m * 8);
								var mop = mw0 & 0xFF;
								if (mop >= IrOp.JMP && mop <= IrOp.NGTE_K_JMP) {
									var t = Mem.getI32(ins, m * 8 + 4);
									if (t > i && t <= j) { cfgOk = false; break; }
								} else if (mop == IrOp.SWITCH_INT) {
									var tbl = p.switches[Mem.getI32(ins, m * 8 + 4)];
									if (tbl.defaultPc > i && tbl.defaultPc <= j) { cfgOk = false; break; }
									for (t in tbl.targets) if (t > i && t <= j) { cfgOk = false; break; }
									if (!cfgOk) break;
								}
							}
						}
					}
					if (!cfgOk) break;
					var nargs = jc & 0xFF;
					var cicIdx = jc >>> 8;
					var cicPid = Mem.getI32(p.callIcs, cicIdx * Val.CIC_SIZE + Val.CIC_PID);
					// NEVER fuse if CallIC already saw a JS method (e.g. BinaryHeap.prototype.pop/push!) or PropIC saw a T_OBJ!
					var picCnt = Mem.getI32(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_COUNT);
					var picSid0 = picCnt > 0 ? Mem.getI32(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_WAYS) : 0;
					if (cicPid >= 0 || picSid0 > 0) break;
					var bid = if (pname == Rt.sPush && nargs == 1) Rt.B_ARR_PUSH
						else if (pname == Rt.sPop && nargs == 0) Rt.B_ARR_POP
						else if (pname == Rt.sCharCodeAt && nargs == 1) Rt.B_STR_CHARCODEAT
						else if (pname == Rt.sCharAt && nargs == 1) Rt.B_STR_CHARAT
						else if (pname == Rt.sIsArray && nargs == 1) Rt.B_ARR_ISARRAY
						else if (pname == Rt.sSubstring && nargs == 1) Rt.B_STR_SUBSTRING
						else 0;
					if (bid > 0) {
						skipProp[i] = true;
						fusedCallBid.set(j, bid);
						fusedCallPic.set(j, picIdx);
						// Trace back `MOV jrb, localRecv` right before GET_PROP so hotArrVreg matches `stack`!
						var realRecv = jrb;
						if (i > 0 && !isIrTgt[i]) {
							var pw0 = Mem.getI32(ins, (i - 1) * 8);
							if ((pw0 & 0xFF) == IrOp.MOV && ((pw0 >>> 8) & 0xFFF) == jrb) {
								var cand = (pw0 >>> 20) & 0xFFF;
								if (cand < sBase) {
									// Verify cand is not overwritten between i and j
									var ok = true;
									for (m in (i + 1)...j) {
										var mw0 = Mem.getI32(ins, m * 8);
										var mop = mw0 & 0xFF;
										var mra = (mw0 >>> 8) & 0xFFF;
										if (mra == cand && !(mop >= IrOp.JMP && mop <= IrOp.LOOP) && mop != IrOp.SET_PROP && mop != IrOp.DEF_PROP && mop != IrOp.SET_ELEM && mop != IrOp.SET_GLOB && mop != IrOp.SET_UPVAL) { ok = false; break; }
									}
									if (ok) realRecv = cand;
								}
							}
						}
						fusedCallRecv.set(j, realRecv);
						// Check if call result jra (temp slot >= sBase) is immediately dead (e.g. `stack.push(x);`)!
						if (jra >= sBase) {
							var k = j + 1;
							while (k < n && (Mem.getI32(ins, k * 8) & 0xFF) == IrOp.NOP && !isIrTgt[k]) k++;
							if (k >= n) {
								deadCallDst.set(j, true);
							} else if (!isIrTgt[k]) {
								var kw0 = Mem.getI32(ins, k * 8);
								var kop = kw0 & 0xFF;
								var kra = (kw0 >>> 8) & 0xFFF;
								var krb = (kw0 >>> 20) & 0xFFF;
								if (kop == IrOp.JMP || kop == IrOp.RET_UNDEF) {
									deadCallDst.set(j, true);
								} else if (kra == jra && (kop == IrOp.LOAD_K || kop == IrOp.LOAD_INT || kop == IrOp.LOAD_SPEC
									|| kop == IrOp.LOAD_THIS || kop == IrOp.GET_GLOB || kop == IrOp.GET_GLOB_UNDEF
									|| kop == IrOp.NEW_OBJ || ((kop == IrOp.MOV || kop == IrOp.GET_PROP || kop == IrOp.GET_LEN) && krb != jra))) {
									deadCallDst.set(j, true);
								}
							}
						}
					}
					break;
				}
				if (jop == IrOp.RET || jop == IrOp.RET_UNDEF || jop == IrOp.THROW || jop == IrOp.SWITCH_INT || jop == IrOp.LOOP
					|| jop == IrOp.CALL || jop == IrOp.CALL_METHOD || jop == IrOp.CALL_NEW
					|| jop == IrOp.SET_PROP || jop == IrOp.DEF_PROP || jop == IrOp.SET_PROTO) break;
				if (jop >= IrOp.JMP && jop <= IrOp.NGTE_K_JMP) {
					if (jc <= j || jc >= lim) break;
					hasBranch = true;
					if (jc > maxFwdTgt) maxFwdTgt = jc;
				} else if ((jra == fnReg || jra == recvReg) && jop != IrOp.SET_ELEM && jop != IrOp.SET_GLOB && jop != IrOp.SET_UPVAL) {
					break;
				}
				j++;
			}
		}
	}

	// Choose top 12..14 hottest vregs (locals + hot temp stack slots!) to pin in callee-saved GPRs + d8..d15!
	function selectPinnedLocals() {
		var nreg = p.numRegs;
		var nloc = p.localCount + 1;
		pinReg.resize(nreg);
		for (i in 0...nreg) pinReg[i] = -1;

		var score = new Array<Int>();
		score.resize(nreg);
		for (i in 0...nreg) score[i] = 0;

		var ins = p.ins;
		// Estimate loop depth by backward jumps first (needed for globScore, hotArr, roArr, alwaysInt!)
		var loopDepth = new Array<Int>();
		loopDepth.resize(p.insLen);
		for (i in 0...p.insLen) loopDepth[i] = 0;
		for (i in 0...p.insLen) {
			var w0 = Mem.getI32(ins, i * 8);
			var op = w0 & 0xFF;
			if (op >= IrOp.JMP && op <= IrOp.NGTE_K_JMP) {
				var tgt = Mem.getI32(ins, i * 8 + 4);
				if (tgt <= i && tgt >= 0) {
					for (k in tgt...(i + 1)) loopDepth[k]++;
				}
			} else if (op == IrOp.SWITCH_INT) {
				var tbl = p.switches[Mem.getI32(ins, i * 8 + 4)];
				var minT = i + 1;
				if (tbl.defaultPc >= 0 && tbl.defaultPc < minT) minT = tbl.defaultPc;
				for (t in tbl.targets) if (t >= 0 && t < minT) minT = t;
				if (minT <= i) {
					for (k in minT...(i + 1)) loopDepth[k]++;
				}
			}
		}

		usesFn = false;
		var globScore = 0;
		for (i in 0...p.insLen) {
			var op = Mem.getI32(ins, i * 8) & 0xFF;
			if (op == IrOp.GET_UPVAL || op == IrOp.SET_UPVAL || op == IrOp.INC_UPVAL || op == IrOp.CLOSURE || op == IrOp.GLOBAL_DECL || op == IrOp.THIS_FUNC || op == IrOp.HOME_OBJECT)
				usesFn = true;
			if (op == IrOp.GET_GLOB || op == IrOp.GET_GLOB_UNDEF || op == IrOp.SET_GLOB)
				globScore += loopDepth[i] == 0 ? 1 : (loopDepth[i] == 1 ? 16 : 128);
		}
		usesGlob = true; // x21=R_GLOB is pinned VM-wide by jitEntryTramp
		var gprPool:Array<Int> = [23, 24, 25, 26];
		if (!usesFn) gprPool.push(20);

		inline function bump(r:Int, w:Int) {
			if (r >= 0 && r < nreg) score[r] += w;
		}

		var isCellLoc = new Array<Bool>();
		isCellLoc.resize(nreg);
		for (i in 0...nreg) isCellLoc[i] = false;

		var hasSwitch = p.switches.length > 0;
		var firstSwitchPc = p.insLen;
		var dispatchStartPc = 0;
		if (hasSwitch) {
			for (i in 0...p.insLen) {
				if ((Mem.getI32(ins, i * 8) & 0xFF) == IrOp.SWITCH_INT) { firstSwitchPc = i; break; }
			}
			var k = firstSwitchPc;
			while (k > 0 && !isIrTgt[k]) k--;
			dispatchStartPc = k;
		}
		for (i in 0...p.insLen) {
			var w0 = Mem.getI32(ins, i * 8);
			var c  = Mem.getI32(ins, i * 8 + 4);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			var ld = loopDepth[i];
			var w = if (ld == 0) 1
				else if (hasSwitch) (ld == 1 ? ((i >= dispatchStartPc && i <= firstSwitchPc) ? 128 : 16) : 4)
				else (ld == 1 ? 16 : 128);
			if (op == IrOp.NEW_CELL || op == IrOp.NEW_CELL_UNINIT || op == IrOp.CLOSE_LOC || op == IrOp.GET_CELL || op == IrOp.SET_CELL) {
				if (ra < nreg) isCellLoc[ra] = true;
				if (rb < nreg) isCellLoc[rb] = true;
				continue;
			}
			if (op != IrOp.NOP && op != IrOp.JMP && op != IrOp.LOOP && op != IrOp.RET_UNDEF
				&& op != IrOp.POP_CATCH && op != IrOp.PUSH_CATCH && op != IrOp.GLOBAL_DECL && op != IrOp.CLOSE_LOC) {
				var rw = (op == IrOp.INC || op == IrOp.DEC) ? w * 3 : w;
				bump(ra, rw);
			}
			if (op == IrOp.MOV || (op >= IrOp.ADD && op <= IrOp.TYPEOF) || (op >= IrOp.ADD_INT && op <= IrOp.IS_NULL)
				|| (op >= IrOp.LT_JMP && op <= IrOp.NGTE_JMP) || (op >= IrOp.ADD_I32 && op <= IrOp.POST_DEC)
				|| op == IrOp.GET_PROP || op == IrOp.SET_PROP || op == IrOp.DEF_PROP
				|| op == IrOp.GET_LEN || op == IrOp.GET_ELEM || op == IrOp.SET_ELEM) {
				bump(rb, op == IrOp.POST_INC || op == IrOp.POST_DEC ? w * 2 : w);
			}
			if ((op >= IrOp.ADD && op <= IrOp.SHR) || (op >= IrOp.LT && op <= IrOp.INSTANCEOF)
				|| (op >= IrOp.ADD_I32 && op <= IrOp.DIV_I32)) {
				bump(c, w);
			} else if (op == IrOp.GET_ELEM || op == IrOp.SET_ELEM) {
				bump(c & 0xFFF, w);
			} else if (op == IrOp.CALL || op == IrOp.CALL_METHOD || op == IrOp.CALL_NEW) {
				var nargs = c & 0xFF;
				for (k in 0...(nargs + 2)) bump(rb + k, w);
			}
		}

		// Select ONE hottest loop-invariant plain-array local for persistent x14(Arr*)/x8(data*)/w9(len) caching,
		// AND ONE second READ-ONLY array local (loop-invariant or outer-loop-written!) for callee-saved roDataReg/roLenReg!
		hotArrVreg = -1; hotArrKind = -1;
		roArrVreg = -1; roArrKind = -1; roDataReg = -1; roLenReg = -1; roArrEager = false;
		var arrScore = new Array<Int>();
		var arrKinds = new Array<Int>();
		var arrPushPop = new Array<Bool>();
		var arrMutated = new Array<Bool>();
		var writtenInLoop = new Array<Bool>();
		var maxWriteDepth = new Array<Int>();
		var maxReadDepth = new Array<Int>();
		arrScore.resize(nloc); arrKinds.resize(nloc); arrPushPop.resize(nloc); arrMutated.resize(nloc);
		writtenInLoop.resize(nloc); maxWriteDepth.resize(nloc); maxReadDepth.resize(nloc);
		for (i in 0...nloc) {
			arrScore[i] = 0; arrKinds[i] = 0; arrPushPop[i] = false; arrMutated[i] = false;
			writtenInLoop[i] = false; maxWriteDepth[i] = -1; maxReadDepth[i] = 0;
		}
		for (i in 0...p.insLen) {
			var ld = loopDepth[i];
			if (ld == 0) continue;
			var w0 = Mem.getI32(ins, i * 8);
			var c  = Mem.getI32(ins, i * 8 + 4);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			if (ra < nloc && op != IrOp.NOP && op != IrOp.SET_PROP && op != IrOp.DEF_PROP && op != IrOp.SET_ELEM
				&& op != IrOp.DEF_ARR_EL && op != IrOp.APPEND_ARR && op != IrOp.SET_PROTO && op != IrOp.SET_GLOB
				&& op != IrOp.SET_CELL && op != IrOp.SET_UPVAL && op != IrOp.INC_UPVAL && op != IrOp.RET
				&& op != IrOp.RET_UNDEF && op != IrOp.THROW && op != IrOp.DEF_METHOD && op != IrOp.DEF_METHOD_COMP
				&& op != IrOp.COPY_PROPS && !(op >= IrOp.JMP && op <= IrOp.LOOP)) {
				writtenInLoop[ra] = true;
				if (ld > maxWriteDepth[ra]) maxWriteDepth[ra] = ld;
			}
			if ((op == IrOp.POST_INC || op == IrOp.POST_DEC) && rb < nloc) {
				writtenInLoop[rb] = true;
				if (ld > maxWriteDepth[rb]) maxWriteDepth[rb] = ld;
			}
			var w = ld == 1 ? 16 : 128;
			if (op == IrOp.GET_ELEM && rb < nloc && !isCellLoc[rb]) {
				arrScore[rb] += w;
				if (ld > maxReadDepth[rb]) maxReadDepth[rb] = ld;
				arrKinds[rb] |= Mem.getI32(p.elemIcs, (c >>> 12) * Val.EIC_SIZE + Val.EIC_KINDS);
			} else if (op == IrOp.SET_ELEM && ra < nloc && !isCellLoc[ra]) {
				arrScore[ra] += w;
				arrMutated[ra] = true;
				arrKinds[ra] |= Mem.getI32(p.elemIcs, (c >>> 12) * Val.EIC_SIZE + Val.EIC_KINDS);
			} else if (op == IrOp.GET_LEN && rb < nloc && !isCellLoc[rb]) {
				arrScore[rb] += w;
				if (ld > maxReadDepth[rb]) maxReadDepth[rb] = ld;
			} else if (op == IrOp.CALL_METHOD && fusedCallBid.exists(i)) {
				var bid = fusedCallBid.get(i);
				var rv = fusedCallRecv.exists(i) ? fusedCallRecv.get(i) : rb;
				if ((bid == Rt.B_ARR_PUSH || bid == Rt.B_ARR_POP) && rv < nloc && !isCellLoc[rv]) {
					arrScore[rv] += w * 2;
					arrPushPop[rv] = true;
					arrMutated[rv] = true;
				}
			}
		}
		var bestA = -1, bestAS = 31;
		for (r in 0...nloc) {
			if (!writtenInLoop[r] && arrScore[r] > bestAS) { bestAS = arrScore[r]; bestA = r; }
		}
		if (bestA >= 0) {
			var ks = arrKinds[bestA];
			if ((ks & (1 << Val.ELEM_VAL)) != 0) { hotArrVreg = bestA; hotArrKind = Val.ELEM_VAL; }
			else if ((ks & (1 << Val.ELEM_INT)) != 0 && (ks & (1 << Val.ELEM_DBL)) == 0) { hotArrVreg = bestA; hotArrKind = Val.ELEM_INT; }
			else if ((ks & (1 << Val.ELEM_DBL)) != 0 && (ks & (1 << Val.ELEM_INT)) == 0) { hotArrVreg = bestA; hotArrKind = Val.ELEM_DBL; }
			else if (arrPushPop[bestA]) { hotArrVreg = bestA; hotArrKind = Val.ELEM_VAL; }
		}
		// Pick second READ-ONLY array (loop-invariant OR outer-loop-written/inner-loop-read like `row`/`src`!)
		if (gprPool.length >= 5) {
			var bestR2 = -1, bestRS2 = 31;
			for (r in 0...nloc) {
				var invarOk = !writtenInLoop[r] || (maxWriteDepth[r] < maxReadDepth[r]);
				if (r != hotArrVreg && invarOk && !arrMutated[r] && arrScore[r] > bestRS2) {
					var ks = arrKinds[r];
					if (ks == (1 << Val.ELEM_INT) || ks == (1 << Val.ELEM_DBL) || ks == (1 << Val.ELEM_VAL)) {
						bestRS2 = arrScore[r];
						bestR2 = r;
					}
				}
			}
			if (bestR2 >= 0) {
				var ks = arrKinds[bestR2];
				roArrVreg = bestR2;
				roArrKind = ks == (1 << Val.ELEM_INT) ? Val.ELEM_INT : (ks == (1 << Val.ELEM_DBL) ? Val.ELEM_DBL : Val.ELEM_VAL);
				roArrEager = writtenInLoop[bestR2];
				roLenReg = gprPool.pop();
				roDataReg = gprPool.pop();
			}
		}

		// Proven always-int32 locals: firstWritePc[r] dominates all reads of r, and r is only written by int32 ops
		// (or INC with a small constant upper bound)!
		var firstBranchPc = p.insLen;
		for (i in 0...p.insLen) {
			var op = Mem.getI32(ins, i * 8) & 0xFF;
			if ((op >= IrOp.JMP && op <= IrOp.SWITCH_INT) || op == IrOp.RET || op == IrOp.RET_UNDEF || op == IrOp.THROW) {
				firstBranchPc = i;
				break;
			}
		}
		alwaysInt = new Array<Bool>(); firstWritePc = new Array<Int>();
		alwaysInt.resize(nloc); firstWritePc.resize(nloc);
		var hasInc = new Array<Bool>(); var hasSmallUpper = new Array<Bool>();
		var firstReadPc = new Array<Int>(); var lastReadPc = new Array<Int>();
		hasInc.resize(nloc); hasSmallUpper.resize(nloc);
		firstReadPc.resize(nloc); lastReadPc.resize(nloc);
		for (r in 0...nloc) {
			alwaysInt[r] = (r >= p.argCount && r < p.localCount && !isCellLoc[r]);
			firstWritePc[r] = -1;
			firstReadPc[r] = -1;
			lastReadPc[r] = -1;
			hasInc[r] = false;
			hasSmallUpper[r] = false;
		}
		inline function noteRead(r:Int, pc:Int) {
			if (r >= 0 && r < nloc) {
				if (firstReadPc[r] < 0) firstReadPc[r] = pc;
				lastReadPc[r] = pc;
			}
		}
		for (i in 0...p.insLen) {
			var w0 = Mem.getI32(ins, i * 8);
			var c  = Mem.getI32(ins, i * 8 + 4);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			// Record all reads of local vregs
			if (op == IrOp.INC || op == IrOp.DEC || op == IrOp.RET || op == IrOp.THROW
				|| op == IrOp.SET_PROP || op == IrOp.DEF_PROP || op == IrOp.SET_ELEM
				|| op == IrOp.DEF_ARR_EL || op == IrOp.APPEND_ARR || op == IrOp.SET_PROTO
				|| op == IrOp.SET_GLOB || op == IrOp.SET_CELL || op == IrOp.SET_UPVAL
				|| op == IrOp.DEF_METHOD || op == IrOp.DEF_METHOD_COMP || op == IrOp.COPY_PROPS
				|| (op >= IrOp.JMP_T && op <= IrOp.SWITCH_INT)) {
				noteRead(ra, i);
			}
			if (op == IrOp.MOV || (op >= IrOp.ADD && op <= IrOp.TYPEOF) || (op >= IrOp.ADD_INT && op <= IrOp.IS_NULL)
				|| (op >= IrOp.LT_JMP && op <= IrOp.NGTE_JMP) || (op >= IrOp.ADD_I32 && op <= IrOp.POST_DEC)
				|| op == IrOp.GET_PROP || op == IrOp.SET_PROP || op == IrOp.DEF_PROP
				|| op == IrOp.GET_LEN || op == IrOp.GET_ELEM || op == IrOp.SET_ELEM
				|| op == IrOp.DEF_ARR_EL || op == IrOp.APPEND_ARR || op == IrOp.SET_PROTO
				|| op == IrOp.DEF_METHOD || op == IrOp.DEF_METHOD_COMP || op == IrOp.COPY_PROPS) {
				noteRead(rb, i);
			}
			if ((op == IrOp.POST_INC || op == IrOp.POST_DEC) && rb < nloc) {
				alwaysInt[rb] = false;
			}
			if ((op >= IrOp.ADD && op <= IrOp.SHR) || (op >= IrOp.LT && op <= IrOp.INSTANCEOF)
				|| (op >= IrOp.ADD_I32 && op <= IrOp.DIV_I32)) {
				noteRead(c, i);
			} else if (op == IrOp.GET_ELEM || op == IrOp.SET_ELEM) {
				noteRead(c & 0xFFF, i);
			} else if (op == IrOp.CALL || op == IrOp.CALL_METHOD || op == IrOp.CALL_NEW) {
				var nargs = c & 0xFF;
				for (k in 0...(nargs + 2)) noteRead(rb + k, i);
			}
			if ((op == IrOp.GT_K_JMP || op == IrOp.GTE_K_JMP || op == IrOp.NLT_K_JMP || op == IrOp.NLTE_K_JMP) && ra < nloc) {
				var kv = Mem.getI64(p.consts, rb * 8);
				if (Val.isInt(kv)) {
					var ki = Val.asInt(kv);
					if (ki >= -1000000 && ki <= 1000000) hasSmallUpper[ra] = true;
				}
			}
			if (ra >= nloc || op == IrOp.NOP || op == IrOp.SET_PROP || op == IrOp.DEF_PROP || op == IrOp.SET_ELEM
				|| op == IrOp.DEF_ARR_EL || op == IrOp.APPEND_ARR || op == IrOp.SET_PROTO || op == IrOp.SET_GLOB
				|| op == IrOp.SET_CELL || op == IrOp.SET_UPVAL || op == IrOp.INC_UPVAL || op == IrOp.RET
				|| op == IrOp.RET_UNDEF || op == IrOp.THROW || op == IrOp.DEF_METHOD || op == IrOp.DEF_METHOD_COMP
				|| op == IrOp.COPY_PROPS || (op >= IrOp.JMP && op <= IrOp.LOOP)) continue;
			if (firstWritePc[ra] < 0) firstWritePc[ra] = i;
			if (op == IrOp.LOAD_INT) {
				if (c < -1000000 || c > 1000000) alwaysInt[ra] = false;
			} else if (op == IrOp.LOAD_K) {
				var kv = Mem.getI64(p.consts, c * 8);
				if (!Val.isInt(kv) || Val.asInt(kv) < -1000000 || Val.asInt(kv) > 1000000) alwaysInt[ra] = false;
			} else if (op == IrOp.INC) {
				hasInc[ra] = true;
			} else if (op == IrOp.BAND || op == IrOp.BOR || op == IrOp.BXOR || op == IrOp.SHL || op == IrOp.SAR
				|| op == IrOp.BNOT || op == IrOp.ADD_I32 || op == IrOp.SUB_I32 || op == IrOp.DIV_I32) {
				// always int32!
			} else {
				alwaysInt[ra] = false;
			}
		}
		for (r in 0...nloc) {
			if (!alwaysInt[r]) continue;
			var fw = firstWritePc[r];
			var fr = firstReadPc[r];
			var lr = lastReadPc[r];
			if (fw < 0 || (fr >= 0 && fr <= fw) || (hasInc[r] && !hasSmallUpper[r])) {
				alwaysInt[r] = false;
				continue;
			}
			if (osrPc >= 0 && osrPc > fw && fw >= firstBranchPc) {
				alwaysInt[r] = false;
				continue;
			}
			if (fw >= firstBranchPc && lr > fw) {
				// Verify no branch before fw jumps over fw into (fw, lr]
				var ok = true;
				for (m in 0...fw) {
					var mw0 = Mem.getI32(ins, m * 8);
					var mop = mw0 & 0xFF;
					if (mop >= IrOp.JMP && mop <= IrOp.SNEQ_K_JMP) {
						var t = Mem.getI32(ins, m * 8 + 4);
						if (t > fw && t <= lr) { ok = false; break; }
					} else if (mop == IrOp.SWITCH_INT) {
						var tbl = p.switches[Mem.getI32(ins, m * 8 + 4)];
						if (tbl.defaultPc > fw && tbl.defaultPc <= lr) { ok = false; break; }
						for (t in tbl.targets) if (t > fw && t <= lr) { ok = false; break; }
						if (!ok) break;
					}
				}
				if (!ok) alwaysInt[r] = false;
			}
		}

		// Pin hottest remaining vregs into remaining GPRs + d8..d15:
		// Allocate callee-saved GPRs to REAL LOCALS (r < nloc) FIRST so temp slots (which already sit in
		// the 4-slot shadow GPR cache x10..x13!) NEVER steal x23..x26 from hot loop variables!
		var availRegs = gprPool.copy();
		for (d in 0...8) availRegs.push(32 + d);
		fprPinCount = 0;
		for (slot in 0...availRegs.length) {
			var hw = availRegs[slot];
			var minScore = hw >= 34 ? 48 : (hw >= 32 ? 16 : 2);
			var bestR = -1, bestS = minScore;
			if (hw < 32) {
				for (r in 0...nloc) {
					if (r != roArrVreg && r != hotArrVreg && !isCellLoc[r] && pinReg[r] < 0 && score[r] > bestS) {
						bestS = score[r];
						bestR = r;
					}
				}
			}
			if (bestR < 0) {
				for (r in 0...nreg) {
					if (r != roArrVreg && r != hotArrVreg && !isCellLoc[r] && pinReg[r] < 0 && score[r] > bestS) {
						bestS = score[r];
						bestR = r;
					}
				}
			}
			if (bestR < 0) break;
			pinReg[bestR] = hw;
			pinVregs.push(bestR);
			pinHwRegs.push(hw);
			if (hw >= 32) fprPinCount++;
		}
	}

	function build():Ptr {
		scanFusedMethodCalls();
		selectPinnedLocals();
		inlineBytes = hasInlinableCall(p) ? 512 : 0;
		if (trace && (hotArrVreg >= 0 || roArrVreg >= 0 || p.insLen >= 40)) {
			var ps = [for (i in 0...pinVregs.length) '${pinVregs[i]}->${pinHwRegs[i] >= 32 ? "d" + (pinHwRegs[i] - 32 + 8) : "x" + pinHwRegs[i]}'].join(",");
			var ais = [for (r in 0...alwaysInt.length) if (alwaysInt[r]) Std.string(r)].join(",");
			Sys.stderr().writeString('[jit]   hotArr=${p.name} v=${hotArrVreg}(k=${hotArrKind}) roArr=${roArrVreg}(k=${roArrKind},d=${roDataReg},l=${roLenReg},e=${roArrEager}) sw=${p.switches.length} nloc=${p.localCount} pins=[${ps}] ai=[${ais}]\n');
		}
		var n = p.insLen;
		fastLoops = IrOpt.analyze(p);
		slowHdrLabels = new Map();
		for (hdr => _ in fastLoops) slowHdrLabels.set(hdr, a.newLabel());
		pcLabels = [for (_ in 0...(n + 1)) a.newLabel()];
		epiLabel = a.newLabel();
		excLabel = a.newLabel();
		resetKnownInt(p.numRegs);
		resetKnownF64(p.numRegs);
		clearShadow();
		epochChecked = false;
		hotArrCapSlack = 0;
		hotArrDirtyLen = false;

		// ---- Prologue (save fp, lr, x19, x20, x23..x26 = 64B, + exact fprPinCount FPRs aligned to 16B; x21/x22/x27/x28 pinned by outer trampoline!) ----
		var fprBytes = ((fprPinCount * 8) + 15) & ~15;
		var frameSz = 64 + fprBytes;
		var localRegsBytes = (osrPc < 0 && p.numRegs > origP.numRegs) ? ((p.numRegs * 8 + 15) & ~15) : 0;
		a.pair(false, 29, 30, Asm.SP, -frameSz, 1); // stp x29, x30, [sp, #-frameSz]!
		a.movSp(29, Asm.SP);
		a.pair(false, 19, 20, Asm.SP, 16, 0);
		a.pair(false, 23, 24, Asm.SP, 32, 0);
		a.pair(false, 25, 26, Asm.SP, 48, 0);
		for (d in 0...fprPinCount) strD(8 + d, Asm.SP, 64 + d * 8);
		if (inlineBytes + localRegsBytes > 0) subSp(inlineBytes + localRegsBytes);

		if (localRegsBytes > 0) {
			// Copy caller-initialized args & `this`, initialize remaining locals to UNDEF!
			a.movSp(R_REGS, Asm.SP);
			for (i in 0...origP.argCount) {
				ldr64(16, 0, i * 8);
				str64(16, R_REGS, i * 8);
			}
			if (origP.argCount < origP.localCount) {
				movI64(16, Val.UNDEF());
				for (i in origP.argCount...origP.localCount) str64(16, R_REGS, i * 8);
			}
			ldr64(16, 0, origP.thisReg * 8);
			str64(16, R_REGS, origP.thisReg * 8);
		} else {
			a.movR(true, R_REGS, 0);
		}
		if (usesFn) a.movR(true, R_FN, 1);
		if (osrPc < 0) {
			var ovfL = a.newLabel();
			a.movSp(16, Asm.SP);
			ldr64(17, R_HELP, H_CONST_REG_LIMIT * 8);
			a.cmpR(true, 16, 17);
			a.bcond(Asm.LO, ovfL);
			addCold(() -> {
				a.bind(ovfL);
				ldr64(16, R_HELP, H_STACK_OVF * 8);
				a.blr(16);
				a.bLabel(excLabel);
			});
		}
		if (hotArrVreg >= 0) a.movI(true, 14, 0, 0);
		if (roArrVreg >= 0) a.movI(true, roDataReg, 0, 0);

		// Load pinned vregs from [x19] (on normal entry skip loading uninit temp slots > localCount!)
		for (i in 0...pinVregs.length) {
			var vr = pinVregs[i];
			var hw = pinHwRegs[i];
			if (osrPc < 0 && vr > p.localCount) continue;
			if (osrPc < 0 && vr >= p.argCount && vr < p.localCount) {
				if (hw >= 32) { movI64(16, Val.UNDEF()); a.fmovFromGpr(hw - 32 + 8, 16); }
				else movI64(hw, Val.UNDEF());
			} else {
				if (hw >= 32) ldrD(hw - 32 + 8, R_REGS, vr * 8);
				else ldr64(hw, R_REGS, vr * 8);
			}
		}

		// OSR jumps straight to loop header!
		if (osrPc >= 0) {
			a.bLabel(pcLabels[osrPc]);
		}

		// ---- Emit each IR instruction ----
		var ins = p.ins;
		for (pc in 0...n) {
			if (isIrTgt[pc]) {
				emitFlushHotArrLen();
				clearBbState(pc);
			}
			a.bind(pcLabels[pc]);
			if (fastLoops.exists(pc)) {
				emitFlushHotArrLen();
				emitFastLoop(fastLoops.get(pc), slowHdrLabels.get(pc));
				a.bind(slowHdrLabels.get(pc));
				clearBbState(pc);
			}
			var w0 = Mem.getI32(ins, pc * 8);
			var c  = Mem.getI32(ins, pc * 8 + 4);
			var op = w0 & 0xFF;
			var ra = (w0 >>> 8) & 0xFFF;
			var rb = (w0 >>> 20) & 0xFFF;
			emitOp(pc, op, ra, rb, c);
		}
		a.bind(pcLabels[n]);
		movI64(0, Val.UNDEF());
		a.bLabel(epiLabel);

		// ---- Exception exit ----
		a.bind(excLabel);
		movI64(0, Val.EXC());

		// ---- Epilogue ----
		a.bind(epiLabel);
		if (inlineBytes + localRegsBytes > 0) a.movSp(Asm.SP, 29);
		for (d in 0...fprPinCount) ldrD(8 + d, Asm.SP, 64 + d * 8);
		a.pair(true, 25, 26, Asm.SP, 48, 0);
		a.pair(true, 23, 24, Asm.SP, 32, 0);
		a.pair(true, 19, 20, Asm.SP, 16, 0);
		a.pair(true, 29, 30, Asm.SP, frameSz, 2); // ldp x29, x30, [sp], #frameSz
		a.ret();

		// ---- Out-of-line Cold Stubs ----
		var ci = 0;
		while (ci < cold.length) { cold[ci](); ci++; }

		var map = a.finish(0, p.name);
		// Patch SWITCH_INT relative jump table entries (if code relaxed, adjust offsets via map!)
		for (sp in switchPatches) {
			var tblPos = map != null ? map(sp.tblPos) : sp.tblPos;
			var tgs = sp.tbl.targets;
			for (i in 0...tgs.length) {
				var targetOff = a.labelPos(pcLabels[tgs[i]]);
				a.b.set32(tblPos + i * 4, targetOff - tblPos);
			}
		}

		var ptr = JitMem.emitRawBytes(a.b.b, a.b.len);
		if (!ptr.isNull()) {
			origP.jitCodeBytes += a.b.len;
			totalCodeBytes += a.b.len;
		}
		return ptr;
	}

	function emitOp(pc:Int, op:Int, ra:Int, rb:Int, c:Int) {
		if (hotArrDirtyLen && inlineFpOff == 0) {
			var keepDirty = (op <= IrOp.IS_NULL)
				|| (op >= IrOp.ADD_I32 && op <= IrOp.POST_DEC)
				|| (op == IrOp.GET_ELEM && (rb == hotArrVreg || rb == roArrVreg))
				|| (op == IrOp.SET_ELEM && ra == hotArrVreg)
				|| (op == IrOp.GET_LEN && (rb == hotArrVreg || rb == roArrVreg))
				|| (op == IrOp.CALL_METHOD && fusedCallBid.exists(pc)
					&& (fusedCallBid.get(pc) == Rt.B_ARR_PUSH || fusedCallBid.get(pc) == Rt.B_ARR_POP)
					&& (fusedCallRecv.exists(pc) ? fusedCallRecv.get(pc) : rb) == hotArrVreg);
			if (!keepDirty) emitFlushHotArrLen();
		}
		switch op {
			case IrOp.NOP:

			case IrOp.MOV:
				if (isKnownF64(rb)) {
					if (ra != rb) {
						var da = getKnownF64Reg(rb, Asm.D0, -1);
						storeF64(ra, da);
					}
				} else {
					var kb = isKnownInt(rb);
					if (ra != rb) {
						var r1 = regOf(rb, 0);
						storeV(ra, r1);
					}
					setKnownInt(ra, kb);
				}

			case IrOp.LOAD_K:
				var v = Mem.getI64(p.consts, c * 8);
				var prA = (inlineFpOff == 0 && ra < pinReg.length) ? pinReg[ra] : -1;
				if (Val.isDbl(v)) {
					if (prA >= 32) {
						movI64(16, v);
						a.fmovFromGpr(prA - 32 + 8, 16);
						invalidateGprShadow(ra);
						invalidateFprShadow(ra);
						setKnownInt(ra, false);
						setKnownF64(ra, true);
					} else if (prA >= 0) {
						movI64(prA, v);
						invalidateFprShadow(ra);
						setKnownInt(ra, false);
						setKnownF64(ra, true);
					} else {
						movI64(0, v);
						storeV(ra, 0);
						setKnownInt(ra, false);
						setKnownF64(ra, true);
					}
				} else {
					if (prA >= 0 && prA < 32) {
						movI64(prA, v);
						setKnownF64(ra, false);
						invalidateFprShadow(ra);
					} else {
						movI64(0, v);
						storeV(ra, 0);
					}
					setKnownInt(ra, Val.isInt(v));
				}

			case IrOp.LOAD_INT:
				var v = Val.ofInt(c);
				var prA = (inlineFpOff == 0 && ra < pinReg.length) ? pinReg[ra] : -1;
				if (prA >= 0 && prA < 32) {
					movI64(prA, v);
					setKnownF64(ra, false);
					invalidateFprShadow(ra);
				} else {
					movI64(0, v);
					storeV(ra, 0);
				}
				setKnownInt(ra, true);

			case IrOp.LOAD_SPEC:
				var v = Val.TAG_SPEC() | (c : I64);
				var prA = (inlineFpOff == 0 && ra < pinReg.length) ? pinReg[ra] : -1;
				if (prA >= 0 && prA < 32) {
					movI64(prA, v);
					setKnownF64(ra, false);
					invalidateFprShadow(ra);
				} else {
					movI64(0, v);
					storeV(ra, 0);
				}
				setKnownInt(ra, false);

			case IrOp.LOAD_THIS:
				var rs = regOf(p.thisReg, 0);
				storeV(ra, rs);
				setKnownInt(ra, false);

			// ---- Arithmetic: Hardware INT32 + Inline F64 fast paths ----
			case IrOp.ADD:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 0, false, (0 : I64), (0 : I64))
				else emitBinArith(ra, rb, c, 0);
			case IrOp.SUB:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 1, false, (0 : I64), (0 : I64))
				else emitBinArith(ra, rb, c, 1);
			case IrOp.MUL:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitBinF64(ra, rb, c, 2, false, (0 : I64), (0 : I64))
				else emitBinArith(ra, rb, c, 2);
			case IrOp.DIV:
				emitBinF64(ra, rb, c, 3, false, (0 : I64), (0 : I64));
			case IrOp.MOD:
				emitMod(ra, rb, c);
			case IrOp.POW:
				loadV(0, rb); loadV(1, c); callHelper(H_POW); storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.ADD_I32 | IrOp.SUB_I32:
				var k1 = isKnownInt(rb), k2 = isKnownInt(c);
				var r1 = regOf(rb, 0), r2 = regOf(c, 1);
				var isAdd = op == IrOp.ADD_I32;
				if (k1 && k2) {
					a.addSubR(isAdd ? 0 : 2, false, 2, r1, r2);
					a.logicR(1, true, 0, 2, R_TINT);
					storeV(ra, 0);
				} else {
					var slow = a.newLabel(), done = a.newLabel();
					if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow); }
					if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, slow); }
					a.addSubR(isAdd ? 0 : 2, false, 2, r1, r2); // wrapping 32-bit add/sub!
					a.logicR(1, true, 0, 2, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					addCold(() -> {
						a.bind(slow);
						loadV(0, rb); loadV(1, c);
						callHelper(isAdd ? H_ADD : H_SUB);
						if (isAdd) checkExc();
						callHelper(H_TO_INT32);
						a.movR(false, 2, 0);
						a.logicR(1, true, 0, 2, R_TINT);
						a.bLabel(done);
					});
				}
				setKnownInt(ra, true);

			case IrOp.DIV_I32:
				var k1 = isKnownInt(rb), k2 = isKnownInt(c);
				var r1 = regOf(rb, 0), r2 = regOf(c, 1);
				var slow = a.newLabel(), okDiv = a.newLabel(), done = a.newLabel();
				if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow); }
				if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, slow); }
				a.cbz(false, r2, slow);
				a.cmnI(false, r2, 1); // check r2 == -1 (could overflow INT_MIN / -1)
				a.bcond(Asm.NE, okDiv);
				a.movI(false, 16, 0x80000000, 0);
				a.cmpR(false, r1, 16);
				a.bcond(Asm.EQ, slow);
				a.bind(okDiv);
				a.dp2(1, false, 2, r1, r2); // sdiv w2, w1, w2
				a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, true);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb); loadV(1, c);
					callHelper(H_DIV);
					callHelper(H_TO_INT32);
					a.movR(false, 2, 0);
					a.logicR(1, true, 0, 2, R_TINT);
					a.bLabel(done);
				});

			case IrOp.POST_INC | IrOp.POST_DEC:
				var kB = isKnownInt(rb);
				var r1 = regOf(rb, 0);
				var isInc = op == IrOp.POST_INC;
				var slow = a.newLabel(), done = a.newLabel();
				if (!kB) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow); }
				a.addSubI(isInc ? 1 : 3, false, 2, r1, 1);
				a.bcond(Asm.VS, slow);
				if (r1 != 0) a.movR(true, 0, r1);
				a.logicR(1, true, 1, 2, R_TINT);
				storeV(rb, 1);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, kB);
				setKnownInt(rb, false);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb);
					callHelper(H_TO_NUM);
					a.pair(false, 0, 1, Asm.SP, -16, 1);
					movI64(1, Val.ofInt(isInc ? 1 : -1));
					callHelper(H_ADD);
					storeV(rb, 0);
					for (k in 0...4) if (coldShadowSnap[k] == rb) a.movR(true, 10 + k, 0);
					a.pair(true, 0, 1, Asm.SP, 16, 2);
					a.bLabel(done);
				});

			case IrOp.ADD_INT:
				var kB = isKnownInt(rb);
				var r1 = regOf(rb, 0);
				var slow = a.newLabel(), done = a.newLabel();
				if (!kB) {
					a.cmpR(true, r1, R_TINT);
					a.bcond(Asm.LO, slow);
				}
				if (c >= 0 && c < 4096) {
					a.addSubI(1, false, 2, r1, c); // adds w2, w1, #c
				} else if (c < 0 && -c < 4096) {
					a.addSubI(3, false, 2, r1, -c); // subs w2, w1, #-c
				} else {
					a.movI(false, 3, c, 0);
					a.addSubR(1, false, 2, r1, 3);
				}
				a.bcond(Asm.VS, slow);
				a.logicR(1, true, 0, 2, R_TINT); // orr x0, x2, x27
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					if (r1 != 0) a.movR(true, 0, r1);
					movI64(1, Val.ofInt(c));
					callHelper(H_ADD);
					checkExc();
					a.bLabel(done);
				});

			case IrOp.ADD_K | IrOp.SUB_K | IrOp.MUL_K:
				var kv = Mem.getI64(p.consts, c * 8);
				var kind = op == IrOp.ADD_K ? 0 : op == IrOp.SUB_K ? 1 : 2;
				if (Val.isDbl(kv) || (Val.isInt(kv) && (isKnownF64(rb) || p.hasSawDbl(pc)))) {
					var kvDbl = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
					emitBinF64(ra, rb, 0, kind, true, kvDbl, kv);
				} else {
					var kB = isKnownInt(rb);
					var r1 = regOf(rb, 0);
					movI64(1, kv);
					if (r1 != 0) a.movR(true, 0, r1);
					emitBinRegs(ra, 0, 1, kind, kB, Val.isInt(kv));
				}

			case IrOp.INC | IrOp.DEC:
				var kA = isKnownInt(ra);
				var isAlwaysI = inlineFpOff == 0 && ra < alwaysInt.length && alwaysInt[ra];
				var r1 = regOf(ra, 0);
				if (kA && isAlwaysI && op == IrOp.INC) {
					a.addSubI(0, false, 2, r1, 1);
					a.logicR(1, true, 0, 2, R_TINT);
					storeV(ra, 0);
					setKnownInt(ra, true);
				} else {
					var slow = a.newLabel(), done = a.newLabel();
					if (!kA) {
						a.cmpR(true, r1, R_TINT);
						a.bcond(Asm.LO, slow);
					}
					a.addSubI(op == IrOp.INC ? 1 : 3, false, 2, r1, 1); // adds/subs w2, w1, #1
					a.bcond(Asm.VS, slow);
					a.logicR(1, true, 0, 2, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, isAlwaysI);
					addCold(() -> {
						a.bind(slow);
						if (r1 != 0) a.movR(true, 0, r1);
						movI64(1, Val.ofInt(1));
						callHelper(op == IrOp.INC ? H_ADD : H_SUB);
						a.bLabel(done);
					});
				}

			case IrOp.BAND | IrOp.BOR | IrOp.BXOR | IrOp.SHL | IrOp.SAR | IrOp.SHR:
				emitBitwise(op, ra, rb, c);

			case IrOp.BNOT:
				var kB = isKnownInt(rb);
				var r1 = regOf(rb, 0);
				if (kB) {
					a.mvn(false, 2, r1);
					a.logicR(1, true, 0, 2, R_TINT);
					storeV(ra, 0);
				} else {
					var slow = a.newLabel(), done = a.newLabel();
					a.cmpR(true, r1, R_TINT);
					a.bcond(Asm.LO, slow);
					a.mvn(false, 2, r1);
					a.logicR(1, true, 0, 2, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					addCold(() -> {
						a.bind(slow);
						if (r1 != 0) a.movR(true, 0, r1);
						callHelper(H_TO_INT32);
						a.mvn(false, 2, 0);
						a.logicR(1, true, 0, 2, R_TINT);
						a.bLabel(done);
					});
				}
				setKnownInt(ra, true);

			case IrOp.NEG:
				if (isKnownF64(rb) || p.hasSawDbl(pc)) {
					emitNegF64(ra, rb);
				} else {
					var r1 = regOf(rb, 0);
					var notInt = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
					a.cmpR(true, r1, R_TINT);
					a.bcond(Asm.LO, notInt);
					a.cbz(false, r1, slow); // -0 -> -0.0 double!
					a.addSubR(3, false, 2, Asm.ZR, r1); // negs w2, w1
					a.bcond(Asm.VS, slow);
					a.logicR(1, true, 0, 2, R_TINT);
					a.bLabel(done);
					a.bind(notInt);
					a.cmpR(true, r1, R_TMIN);
					a.bcond(Asm.HS, slow);
					// Double neg: flip sign bit (eor x0, r1, #0x8000000000000000)!
					a.logicI(2, true, 0, r1, 0, 0x80000000);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						a.bind(slow);
						movI64(0, Val.ofDbl(0.0));
						if (r1 != 1) a.movR(true, 1, r1);
						callHelper(H_SUB);
						checkExc();
						a.bLabel(done);
					});
				}

			case IrOp.POS | IrOp.TO_NUM:
				var kB = isKnownInt(rb);
				if (kB) {
					if (ra != rb) { var r1 = regOf(rb, 0); storeV(ra, r1); }
					setKnownInt(ra, true);
				} else {
					emitToNum(ra, rb);
					setKnownInt(ra, false);
				}

			case IrOp.LNOT:
				var r1 = regOf(rb, 0);
				var notSpec = a.newLabel(), notInt = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
				// 1) Spec (UNDEF=0, NULL=1, FALSE=2 -> TRUE; TRUE=3 -> FALSE!)
				a.asrI(true, 16, r1, 48);
				a.cmnI(true, 16, 2); // T_SPEC (-2)
				a.bcond(Asm.NE, notSpec);
				a.cmpI(false, r1, 3);
				movI64(2, Val.FALSE()); movI64(3, Val.TRUE());
				a.csel(true, 0, 2, 3, Asm.EQ);
				a.bLabel(done);
				// 2) Int32
				a.bind(notSpec);
				a.cmpR(true, r1, R_TINT);
				a.bcond(Asm.LO, notInt);
				a.cmpI(false, r1, 0);
				movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
				a.csel(true, 0, 2, 3, Asm.EQ);
				a.bLabel(done);
				// 3) Obj/Arr/Fn (-4,-5,-6) -> always FALSE
				a.bind(notInt);
				a.addSubI(0, true, 16, 16, 6);
				a.cmpI(true, 16, 2);
				a.bcond(Asm.HI, slow);
				movI64(0, Val.FALSE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					if (r1 != 0) a.movR(true, 0, r1);
					callHelper(H_TRUTHY);
					a.cmpI(false, 0, 0);
					movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
					a.csel(true, 0, 2, 3, Asm.EQ);
					a.bLabel(done);
				});

			case IrOp.TYPEOF:
				loadV(0, rb); callHelper(H_TYPEOF); storeV(ra, 0);
				setKnownInt(ra, false);

			// ---- Comparisons ----
			case IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE:
				if (isKnownF64(rb) || isKnownF64(c) || p.hasSawDbl(pc)) emitRelCmpValF64(op, ra, rb, c)
				else emitRelCmpVal(op, ra, rb, c);
				setKnownInt(ra, false);
			case IrOp.SEQ | IrOp.SNEQ:
				emitStrictEqVal(op == IrOp.SEQ, ra, rb, c);
				setKnownInt(ra, false);
			case IrOp.EQ | IrOp.NEQ:
				var isEq = op == IrOp.EQ;
				var notBothInt = a.newLabel(), notBothObj = a.newLabel(), notANull = a.newLabel();
				var slow = a.newLabel(), done = a.newLabel();
				loadV(0, rb); loadV(1, c);
				movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
				// Fast 1: both INT
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, notBothInt);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, notBothInt);
				a.cmpR(false, 0, 1);
				a.csel(true, 0, 2, 3, isEq ? Asm.EQ : Asm.NE);
				a.bLabel(done);
				a.bind(notBothInt);
				// Fast 2: both in Object family (FN/ARR/OBJ: signed top16 + 6 <= 2 unsigned)
				a.asrI(true, 16, 0, 48); a.addSubI(0, true, 16, 16, 6);
				a.cmpI(true, 16, 2); a.bcond(Asm.HI, notBothObj);
				a.asrI(true, 17, 1, 48); a.addSubI(0, true, 17, 17, 6);
				a.cmpI(true, 17, 2); a.bcond(Asm.HI, notBothObj);
				a.cmpR(true, 0, 1);
				a.csel(true, 0, 2, 3, isEq ? Asm.EQ : Asm.NE);
				a.bLabel(done);
				a.bind(notBothObj);
				// Fast 3: either is null/undefined ((v - UNDEF) <= 1 unsigned)
				movI64(16, Val.UNDEF());
				a.addSubR(2, true, 17, 0, 16); a.cmpI(true, 17, 1); a.bcond(Asm.HI, notANull);
				a.addSubR(2, true, 17, 1, 16); a.cmpI(true, 17, 1);
				a.csel(true, 0, 2, 3, isEq ? Asm.LS : Asm.HI);
				a.bLabel(done);
				a.bind(notANull);
				a.addSubR(2, true, 17, 1, 16); a.cmpI(true, 17, 1); a.bcond(Asm.HI, slow);
				a.movR(true, 0, isEq ? 3 : 2);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					callHelper(H_LOOSE_EQ);
					a.tbz(0, 31, excLabel, true); // -1 => exception!
					a.cmpI(false, 0, 0);
					movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
					a.csel(true, 0, 2, 3, isEq ? Asm.NE : Asm.EQ);
					a.bLabel(done);
				});
			case IrOp.IN_OP:
				loadV(0, rb); loadV(1, c); callHelper(H_IN_OP); storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.INSTANCEOF:
				loadV(0, rb); loadV(1, c); callHelper(H_INSTOF); storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.IS_NULLISH:
				var r1 = regOf(rb, 0);
				movI64(2, Val.UNDEF()); movI64(3, Val.NULL());
				a.cmpR(true, r1, 2);
				var yes = a.newLabel(), done = a.newLabel();
				a.bcond(Asm.EQ, yes);
				a.cmpR(true, r1, 3);
				a.bcond(Asm.EQ, yes);
				movI64(0, Val.FALSE());
				a.bLabel(done);
				a.bind(yes);
				movI64(0, Val.TRUE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.IS_UNDEF | IrOp.IS_NULL:
				var r1 = regOf(rb, 0);
				movI64(2, op == IrOp.IS_UNDEF ? Val.UNDEF() : Val.NULL());
				a.cmpR(true, r1, 2);
				movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
				a.csel(true, 0, 2, 3, Asm.EQ);
				storeV(ra, 0);
				setKnownInt(ra, false);

			// ---- Branches & Jump Table ----
			case IrOp.JMP:
				if (inlineFpOff == 0 && slowHdrLabels.exists(c) && pc >= c && pc <= fastLoops.get(c).backPc) {
					a.bLabel(slowHdrLabels.get(c));
				} else {
					a.bLabel(pcLabels[c]);
				}

			case IrOp.JMP_T | IrOp.JMP_F:
				emitCondJump(op == IrOp.JMP_T, ra, pcLabels[c]);

			case IrOp.LT_JMP | IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP | IrOp.SEQ_JMP | IrOp.SNEQ_JMP
				| IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP:
				emitCmpJump(pc, op, ra, rb, pcLabels[c], false);

			case IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP | IrOp.SEQ_K_JMP | IrOp.SNEQ_K_JMP
				| IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP:
				emitCmpJump(pc, op, ra, rb, pcLabels[c], true);

			case IrOp.SWITCH_INT:
				var tbl = p.switches[c];
				var span = tbl.targets.length;
				var defL = pcLabels[tbl.defaultPc];
				var r1 = regOf(ra, 0);
				if (!isKnownInt(ra)) {
					a.cmpR(true, r1, R_TINT);
					a.bcond(Asm.LO, defL);
				}
				if (tbl.minVal == 0) {
					a.movR(false, 16, r1);
				} else if (tbl.minVal > 0 && tbl.minVal < 4096) {
					a.addSubI(2, false, 16, r1, tbl.minVal);
				} else {
					a.movI(false, 17, tbl.minVal, 0);
					a.addSubR(2, false, 16, r1, 17);
				}
				if (span < 4096) a.cmpI(false, 16, span);
				else { a.movI(false, 17, span, 0); a.cmpR(false, 16, 17); }
				a.bcond(Asm.HS, defL);
				var jtL = a.newLabel();
				a.adrLabel(17, jtL);
				a.ldstR(true, 4, true, true, 16, 17, 16, true, 3); // ldrsw x16, [x17, x16, lsl #2]
				a.addSubR(0, true, 17, 17, 16);
				a.br(17);
				a.bind(jtL);
				var tblPos = a.pos();
				for (_ in 0...span) a.b.u32(0);
				switchPatches.push({tblPos: tblPos, tbl: tbl});

			// ---- Objects, Arrays, Inline ICs ----
			case IrOp.NEW_OBJ:
				emitInlineNewObj(ra, Val.NULL(), true);
				setKnownInt(ra, false);

			case IrOp.NEW_ARR:
				if (c == 0 || c == 1) {
					emitInlineNewArr(ra, rb, c);
				} else {
					if (inlineFpOff == 0) flushPins();
					addrV(0, rb);
					a.movI(false, 1, c, 0);
					callHelper(H_NEW_ARR);
					storeV(ra, 0);
				}
				setKnownInt(ra, false);

			case IrOp.GET_PROP:
				if (!skipProp[pc]) { emitGetPropIC(ra, rb, c); setKnownInt(ra, false); }

			case IrOp.SET_PROP | IrOp.DEF_PROP:
				emitSetPropIC(ra, rb, c);
				epochChecked = false;
				emitInvalidateHotArr();
				emitInvalidateRoArr();

			case IrOp.GET_LEN:
				if (inlineFpOff == 0 && hotArrVreg >= 0 && rb == hotArrVreg) {
					var retry = a.newLabel(), refresh = a.newLabel(), fallback = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
					a.bind(retry);
					a.cbz(true, 14, refresh);
					a.logicR(1, true, 0, 9, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						emitHotArrRefresh(refresh, retry, fallback);
						a.bind(fallback);
						loadV(0, rb);
						checkTag(0, 5); a.bcond(Asm.NE, slow);
						a.logicI(0, true, 16, 0, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 0, 16, Val.ARR_LEN);
						a.logicR(1, true, 0, 0, R_TINT);
						a.bLabel(done);
						a.bind(slow);
						loadV(0, rb);
						callHelper(H_GET_LEN);
						checkExc();
						a.bLabel(done);
					});
				} else if (inlineFpOff == 0 && roArrVreg >= 0 && rb == roArrVreg) {
					var retry = a.newLabel(), refresh = a.newLabel(), fallback = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
					a.bind(retry);
					a.cbz(true, roDataReg, refresh);
					a.logicR(1, true, 0, roLenReg, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						emitRoArrRefresh(refresh, retry, fallback);
						a.bind(fallback);
						loadV(0, rb);
						checkTag(0, 5); a.bcond(Asm.NE, slow);
						a.logicI(0, true, 16, 0, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 0, 16, Val.ARR_LEN);
						a.logicR(1, true, 0, 0, R_TINT);
						a.bLabel(done);
						a.bind(slow);
						loadV(0, rb);
						callHelper(H_GET_LEN);
						checkExc();
						a.bLabel(done);
					});
				} else {
					var r1 = regOf(rb, 0);
					var notArr = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
					a.asrI(true, 16, r1, 48);
					a.cmnI(true, 16, 5); // T_ARR (-5)
					a.bcond(Asm.NE, notArr);
					a.logicI(0, true, 16, r1, -1, 0xFFFF); // ptr mask 48-bit
					a.ldst(true, 4, false, false, 0, 16, Val.ARR_LEN);
					a.logicR(1, true, 0, 0, R_TINT);
					a.bLabel(done);
					a.bind(notArr);
					a.cmnI(true, 16, 3); // T_STR (-3)
					a.bcond(Asm.NE, slow);
					a.logicI(0, true, 16, r1, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 0, 16, Val.STR_LEN);
					a.logicR(1, true, 0, 0, R_TINT);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						a.bind(slow);
						if (r1 != 0) a.movR(true, 0, r1);
						callHelper(H_GET_LEN);
						checkExc();
						a.bLabel(done);
					});
				}

			case IrOp.GET_ELEM:
				emitGetElemIC(ra, rb, c & 0xFFF, c >>> 12);

			case IrOp.SET_ELEM:
				emitSetElemIC(ra, rb, c & 0xFFF, c >>> 12);
				if (inlineFpOff != 0 || ra != hotArrVreg) { emitInvalidateHotArr(); emitInvalidateRoArr(); }

			case IrOp.DEF_ARR_EL:
				loadV(0, ra); loadV(1, rb); loadV(2, c); movPtr(3, Ptr.nil());
				callHelper(H_SET_ELEM); checkExc();

			case IrOp.APPEND_ARR:
				loadV(0, ra); loadV(1, rb); callHelper(H_APPEND_ARR);

			case IrOp.DEL_ELEM:
				loadV(0, rb); loadV(1, c); callHelper(H_DEL_ELEM); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.SET_PROTO:
				loadV(0, ra); loadV(1, rb); callHelper(H_SET_PROTO);
				epochChecked = false;

			case IrOp.TO_OBJ:
				loadV(0, rb); callHelper(H_TO_OBJ); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.TO_STR:
				loadV(0, rb); callHelper(H_TO_STR); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);

			// ---- Globals, Cells, Upvalues ----
			case IrOp.GET_GLOB:
				if (usesGlob) ldr64(0, R_GLOB, c * 8)
				else { ldr64(16, R_HELP, H_CONST_GLOBALS * 8); ldr64(0, 16, c * 8); }
				movI64(16, Val.HOLE());
				var slow = a.newLabel(), done = a.newLabel();
				a.cmpR(true, 0, 16);
				a.bcond(Asm.EQ, slow);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					a.movI(false, 0, c, 0);
					callHelper(H_REF_ERR);
					a.bLabel(excLabel);
				});

			case IrOp.GET_GLOB_UNDEF:
				if (usesGlob) ldr64(0, R_GLOB, c * 8)
				else { ldr64(16, R_HELP, H_CONST_GLOBALS * 8); ldr64(0, 16, c * 8); }
				movI64(16, Val.HOLE());
				a.cmpR(true, 0, 16);
				movI64(17, Val.UNDEF());
				a.csel(true, 0, 17, 0, Asm.EQ);
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.SET_GLOB:
				var r1 = regOf(ra, 0);
				if (usesGlob) str64(r1, R_GLOB, c * 8)
				else { ldr64(16, R_HELP, H_CONST_GLOBALS * 8); str64(r1, 16, c * 8); }

			case IrOp.GLOBAL_DECL:
				flushPins();
				a.movI(false, 0, p.id, 0);
				a.movI(false, 1, c, 0);
				a.movR(true, 2, R_REGS);
				a.movR(true, 3, R_FN);
				callHelper(H_GLOB_DECL);

			case IrOp.NEW_CELL | IrOp.NEW_CELL_UNINIT:
				var slow = a.newLabel(), done = a.newLabel();
				if (op == IrOp.NEW_CELL) loadV(0, ra) else movI64(0, Val.UNDEF());
				ldr64(16, R_HELP, H_CONST_HEAP_CTL * 8);
				a.pair(true, 1, 17, 16, 0, 0); // x1 = bump, x17 = limit
				a.addSubI(0, true, 2, 1, Val.GC_CELL_ALLOC);
				a.cmpR(true, 2, 17);
				a.bcond(Asm.HI, slow);
				str64(2, 16, Val.HCTL_BUMP);
				a.movI(true, 17, Val.GC_CELL_ALLOC, Val.GC_CELL);
				str64(17, 1, 0);
				str64(0, 1, Val.GC_HDR);
				a.addSubI(0, true, 0, 1, Val.GC_HDR);
				movI64(16, Val.TAG_CELL());
				a.logicR(1, true, 0, 0, 16);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					callHelper(H_NEW_CELL);
					a.bLabel(done);
				});
			case IrOp.CLOSE_LOC:
				loadV(0, ra); callHelper(H_CLOSE_LOC); storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.GET_CELL:
				loadV(0, rb);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				ldr64(0, 16, 0);
				storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.SET_CELL:
				loadV(0, ra); loadV(1, rb);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				str64(1, 16, 0);
			case IrOp.GET_UPVAL:
				ldr64(16, R_FN, Val.FN_UPVALS);
				ldr64(16, 16, c * 8);
				ldr64(0, 16, 0);
				storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.SET_UPVAL:
				var r1 = regOf(ra, 0);
				ldr64(16, R_FN, Val.FN_UPVALS);
				ldr64(16, 16, c * 8);
				str64(r1, 16, 0);
			case IrOp.INC_UPVAL:
				ldr64(16, R_FN, Val.FN_UPVALS);
				ldr64(16, 16, c * 8);
				ldr64(0, 16, 0);
				var slow = a.newLabel(), done = a.newLabel();
				a.cmpR(true, 0, R_TINT);
				a.bcond(Asm.LO, slow);
				a.addSubI(1, false, 2, 0, 1);
				a.bcond(Asm.VS, slow);
				a.logicR(1, true, 0, 2, R_TINT);
				str64(0, 16, 0);
				a.bind(done);
				addCold(() -> {
					a.bind(slow);
					movI64(1, Val.ofInt(1));
					callHelper(H_ADD);
					ldr64(16, R_FN, Val.FN_UPVALS);
					ldr64(16, 16, c * 8);
					str64(0, 16, 0);
					a.bLabel(done);
				});
			case IrOp.CLOSURE:
				var childP = Ir.protos[c];
				var nup = childP.closureVars.length;
				if (nup <= 32) {
					flushPins();
					var slow = a.newLabel(), done = a.newLabel();
					var hasParentUpv = false;
					var nLocal = 0;
					for (i in 0...nup) {
						if (childP.closureVars[i].isLocal) nLocal++ else hasParentUpv = true;
					}
					var upvAlloc = nup > 0 ? (Val.GC_HDR + nup * 8) : 0;
					var baseAlloc = Val.GC_FN_ALLOC + upvAlloc;
					var maxAlloc = baseAlloc + nLocal * Val.GC_CELL_ALLOC;
					ldr64(16, R_HELP, H_CONST_HEAP_CTL * 8);
					a.pair(true, 0, 17, 16, 0, 0); // x0 = bump, x17 = limit
					a.addSubI(0, true, 1, 0, maxAlloc);
					a.cmpR(true, 1, 17);
					a.bcond(Asm.HI, slow);
					a.addSubI(0, true, 1, 0, baseAlloc); // x1 = current bump cursor after Fn+Upvals
					// Init Fn header & fields (x0 = fnHdr, x2 = fnPayload)
					a.movI(true, 17, Val.GC_FN_ALLOC, Val.GC_FN);
					str64(17, 0, 0);
					a.addSubI(0, true, 2, 0, Val.GC_HDR);
					a.movI(true, 16, c, childP.argCount); // FN_PROTO_ID | (FN_ARITY << 32)
					str64(16, 2, Val.FN_PROTO_ID);
					movI64(16, childP.meta.toI64());
					str64(16, 2, Val.FN_META);
					if (nup > 0) {
						a.addSubI(0, true, 3, 0, Val.GC_FN_ALLOC); // x3 = upvHdr
						a.movI(true, 17, upvAlloc, Val.GC_UPVALS);
						str64(17, 3, 0);
						a.addSubI(0, true, 3, 3, Val.GC_HDR); // x3 = upvPayload
						str64(3, 2, Val.FN_UPVALS);
						if (hasParentUpv) ldr64(4, R_FN, Val.FN_UPVALS);
						if (nLocal > 0) movI64(5, Val.TAG_CELL());
						for (i in 0...nup) {
							var cv = childP.closureVars[i];
							if (cv.isLocal) {
								var slot = cv.isArg ? cv.varIdx : (p.argCount + cv.varIdx);
								var isCell = a.newLabel(), gotCell = a.newLabel();
								ldr64(6, R_REGS, slot * 8);
								a.asrI(true, 16, 6, 48);
								a.addSubI(0, true, 16, 16, 7); // T_CELL(-7) + 7 == 0
								a.cbz(true, 16, isCell);
								// Inline-allocate 16B Cell at x1 (already checked against limit!)
								a.movI(true, 17, Val.GC_CELL_ALLOC, Val.GC_CELL);
								str64(17, 1, 0);
								a.addSubI(0, true, 16, 1, Val.GC_HDR); // x16 = Cell*
								str64(6, 16, 0);
								a.addSubI(0, true, 1, 1, Val.GC_CELL_ALLOC);
								a.logicR(1, true, 17, 16, 5); // TAG_CELL | Cell*
								str64(17, R_REGS, slot * 8);
								a.bLabel(gotCell);
								a.bind(isCell);
								a.logicI(0, true, 16, 6, -1, 0xFFFF); // untag Cell*
								a.bind(gotCell);
								str64(16, 3, i * 8);
							} else {
								ldr64(16, 4, cv.varIdx * 8);
								str64(16, 3, i * 8);
							}
						}
					} else {
						str64(Asm.ZR, 2, Val.FN_UPVALS);
					}
					// Commit final bump pointer x1
					ldr64(16, R_HELP, H_CONST_HEAP_CTL * 8);
					str64(1, 16, Val.HCTL_BUMP);
					str64(Asm.ZR, 2, Val.FN_PROPS);
					movI64(16, Val.NULL());
					str64(16, 2, Val.FN_CTOR_PROTO);
					str64(Asm.ZR, 2, Val.FN_CTOR_SHAPE);
					str64(16, 2, Val.FN_PROTO);
					str64(16, 2, Val.FN_HOME);
					movI64(16, Val.TAG_FN());
					a.logicR(1, true, 0, 2, 16);
					a.bind(done);
					storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						a.bind(slow);
						a.movI(false, 0, c, 0);
						a.movI(false, 1, p.id, 0);
						a.movR(true, 2, R_REGS);
						a.movR(true, 3, R_FN);
						callHelper(H_CLOSURE);
						a.bLabel(done);
					});
				} else {
					flushPins();
					a.movI(false, 0, c, 0);
					a.movI(false, 1, p.id, 0);
					a.movR(true, 2, R_REGS);
					a.movR(true, 3, R_FN);
					callHelper(H_CLOSURE);
					storeV(ra, 0);
					setKnownInt(ra, false);
				}

			// ---- Calls, Constructors, Builtins & Returns ----
			case IrOp.CALL:
				emitCall(pc, ra, rb, c & 0xFF, c >>> 8, false);
			case IrOp.CALL_METHOD:
				emitCall(pc, ra, rb, c & 0xFF, c >>> 8, true);
			case IrOp.CALL_NEW:
				emitCallNew(ra, rb, c & 0xFF, c >>> 8);
			case IrOp.APPLY_CALL:
				loadV(0, rb); loadV(1, rb + 1); loadV(2, rb + 2);
				callHelper(H_APPLY_CALL); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);
				epochChecked = false;

			case IrOp.RET:
				loadV(0, ra);
				a.bLabel(epiLabel);

			case IrOp.RET_UNDEF:
				movI64(0, Val.UNDEF());
				a.bLabel(epiLabel);

			case IrOp.CHECK_CTOR_RET:
				var r1 = regOf(rb, 0);
				var isObjL = a.newLabel(), isUndefL = a.newLabel(), badL = a.newLabel(), done = a.newLabel();
				a.asrI(true, 16, r1, 48);
				a.addSubI(0, true, 16, 16, 6); // FN=-6->0, ARR=-5->1, OBJ=-4->2
				a.cmpI(true, 16, 2);
				a.bcond(Asm.LS, isObjL);
				movI64(16, Val.UNDEF());
				a.cmpR(true, r1, 16);
				a.bcond(Asm.NE, badL);
				movI64(0, Val.TRUE());
				a.bLabel(done);
				a.bind(isObjL);
				movI64(0, Val.FALSE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(badL);
					callHelper(H_THROW_CTOR_RET);
					checkExc();
					a.bLabel(done);
				});

			case IrOp.THIS_FUNC:
				movI64(16, Val.TAG_FN());
				a.logicR(1, true, 0, R_FN, 16);
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.NEW_TARGET:
				ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
				ldr64(0, 16, 0);
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.CHECK_CTOR:
				var badL = a.newLabel(), okL = a.newLabel();
				ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
				ldr64(17, 16, 0);
				movI64(16, Val.UNDEF());
				a.cmpR(true, 17, 16);
				a.bcond(Asm.EQ, badL);
				a.bind(okL);
				addCold(() -> {
					a.bind(badL);
					callHelper(H_CHECK_CTOR);
					checkExc();
					a.bLabel(okL);
				});

			case IrOp.HOME_OBJECT:
				ldr64(0, R_FN, Val.FN_HOME);
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.SET_HOME_OBJ:
				var rFn = regOf(rb, 1);
				var skipL = a.newLabel();
				checkTag(rFn, 6); // T_FN (-6)
				a.bcond(Asm.NE, skipL);
				a.logicI(0, true, 16, rFn, -1, 0xFFFF);
				loadV(0, ra);
				str64(0, 16, Val.FN_HOME);
				a.bind(skipL);

			case IrOp.GET_SUPER:
				var rIn = regOf(rb, 1);
				var notFn = a.newLabel(), notObj = a.newLabel(), notArr = a.newLabel(), checkZero = a.newLabel(), done = a.newLabel();
				a.asrI(true, 16, rIn, 48);
				a.cmnI(true, 16, 6); // T_FN (-6)
				a.bcond(Asm.NE, notFn);
				a.logicI(0, true, 17, rIn, -1, 0xFFFF);
				ldr64(0, 17, Val.FN_PROTO);
				a.bLabel(checkZero);
				a.bind(notFn);
				a.cmnI(true, 16, 4); // T_OBJ (-4)
				a.bcond(Asm.NE, notObj);
				a.logicI(0, true, 17, rIn, -1, 0xFFFF);
				ldr64(0, 17, Val.OBJ_PROTO);
				a.bLabel(checkZero);
				a.bind(notObj);
				a.cmnI(true, 16, 5); // T_ARR (-5)
				a.bcond(Asm.NE, notArr);
				a.logicI(0, true, 17, rIn, -1, 0xFFFF);
				ldr64(0, 17, Val.ARR_PROTO);
				a.bind(checkZero);
				a.cbz(true, 0, notArr);
				a.bLabel(done);
				a.bind(notArr);
				movI64(0, Val.NULL());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.GET_SUPER_VAL:
				loadV(0, rb);
				loadV(1, c);
				callHelper(H_GET_SUPER_VAL);
				checkExc();
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.DEF_CLASS:
				loadV(0, ra); loadV(1, rb);
				callHelper(H_DEF_CLASS);
				// regs[ra] = ctor (was rb), regs[rb] = proto (in x0)
				loadV(1, rb);
				storeV(ra, 1);
				storeV(rb, 0);
				setKnownInt(ra, false);
				setKnownInt(rb, false);

			case IrOp.DEF_METHOD:
				loadV(0, ra); loadV(1, rb);
				var nptr = Val.asPtr(Mem.getI64(p.consts, (c & 0xFFFF) * 8));
				movPtr(2, nptr);
				a.movI(false, 3, (c >>> 16) & 0xFF, 0);
				callHelper(H_DEF_METH);

			case IrOp.DEF_METHOD_COMP:
				loadV(0, ra); loadV(1, rb); loadV(2, c); movPtr(3, Ptr.nil());
				callHelper(H_SET_ELEM);

			case IrOp.COPY_PROPS:
				loadV(0, ra); loadV(1, rb); callHelper(H_COPY_PROPS);

			case IrOp.REGEXP:
				loadV(0, rb); loadV(1, c); callHelper(H_REGEXP);
				checkExc();
				storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.THROW:
				loadV(0, ra); callHelper(H_THROW); a.bLabel(excLabel);

			case IrOp.FOR_IN_START:
				loadV(0, rb); callHelper(H_FORIN_ST); storeV(ra, 0);
				setKnownInt(ra, false);

			case IrOp.FOR_IN_NEXT:
				loadV(0, c);
				callHelper(H_FORIN_NX);
				movI64(16, Val.HOLE());
				a.cmpR(true, 0, 16);
				var isDone = a.newLabel(), end = a.newLabel();
				a.bcond(Asm.EQ, isDone);
				storeV(ra, 0);
				movI64(1, Val.FALSE());
				storeV(rb, 1);
				a.bLabel(end);
				a.bind(isDone);
				movI64(0, Val.UNDEF());
				storeV(ra, 0);
				movI64(1, Val.TRUE());
				storeV(rb, 1);
				a.bind(end);
				setKnownInt(ra, false);
				setKnownInt(rb, false);

			case IrOp.FOR_OF_START:
				loadV(0, ra); callHelper(H_FOROF_ST); storeV(ra, 0);
				movI64(0, Val.UNDEF()); storeV(rb, 0); storeV(c, 0);
				setKnownInt(ra, false);
				setKnownInt(rb, false);
				setKnownInt(c, false);

			case IrOp.FOR_OF_NEXT:
				loadV(0, c);
				callHelper(H_FOROF_NX);
				movI64(16, Val.HOLE());
				a.cmpR(true, 0, 16);
				var isDone = a.newLabel(), end = a.newLabel();
				a.bcond(Asm.EQ, isDone);
				storeV(ra, 0);
				movI64(1, Val.FALSE());
				storeV(rb, 1);
				a.bLabel(end);
				a.bind(isDone);
				movI64(0, Val.UNDEF());
				storeV(ra, 0);
				movI64(1, Val.TRUE());
				storeV(rb, 1);
				a.bind(end);
				setKnownInt(ra, false);
				setKnownInt(rb, false);

			case _:
				// Fallback
		}
	}

	function emitToNum(ra:Int, rb:Int) {
		loadV(0, rb);
		var done = a.newLabel(), slow = a.newLabel();
		a.cmpR(true, 0, R_TINT);
		a.bcond(Asm.HS, done);
		a.cmpR(true, 0, R_TMIN);
		a.bcond(Asm.HS, slow);
		a.bind(done);
		storeV(ra, 0);
		addCold(() -> {
			a.bind(slow);
			callHelper(H_TO_NUM);
			a.bLabel(done);
		});
	}

	// kind: 0=ADD, 1=SUB, 2=MUL
	function emitBinArith(ra:Int, rb:Int, rc:Int, kind:Int) {
		var k1 = isKnownInt(rb), k2 = isKnownInt(rc);
		var r1 = regOf(rb, 0);
		var r2 = regOf(rc, 1);
		emitBinRegs(ra, r1, r2, kind, k1, k2);
	}

	function emitBinRegs(ra:Int, r1:Int, r2:Int, kind:Int, k1:Bool, k2:Bool) {
		var slow = a.newLabel(), done = a.newLabel();
		var intOvfl = a.newLabel();
		var bothInt = k1 && k2;
		var notInt = bothInt ? slow : a.newLabel();
		// Fast int32 path: both >= TAG_INT
		if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, notInt); }
		if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, notInt); }
		if (kind == 0) {
			a.addSubR(1, false, 2, r1, r2); // adds w2, w1, w2
			a.bcond(Asm.VS, intOvfl);
		} else if (kind == 1) {
			a.addSubR(3, false, 2, r1, r2); // subs w2, w1, w2
			a.bcond(Asm.VS, intOvfl);
		} else {
			smull(2, r1, r2);
			a.sxtw(3, 2);
			a.cmpR(true, 2, 3);
			a.bcond(Asm.NE, intOvfl);
			// Check -0: if result == 0 and (r1 < 0 || r2 < 0) -> intOvfl
			var okMul = a.newLabel();
			a.cbz(false, 2, okMul, true); // cbnz w2, okMul
			a.logicR(1, false, 3, r1, r2); // orr w3, w1, w2
			a.tbz(3, 31, intOvfl, true);   // tbnz w3, #31, intOvfl
			a.bind(okMul);
			a.movR(false, 2, 2); // zero upper 32 bits of x2!
		}
		a.logicR(1, true, 0, 2, R_TINT);
		a.bind(done);
		storeV(ra, 0);
		setKnownInt(ra, false);

		addCold(() -> {
			a.bind(intOvfl);
			a.scvtf(false, Asm.D0, r1);
			a.scvtf(false, Asm.D0 + 1, r2);
			a.fop2(kind == 0 ? 2 : kind == 1 ? 3 : 0, Asm.D0, Asm.D0, Asm.D0 + 1);
			a.fmovToGpr(0, Asm.D0);
			a.bLabel(done);
			if (!bothInt) {
				// Fast double/mixed-number path (in cold section so integer hot loops stay compact!)
				a.bind(notInt);
				if (k1) {
					a.scvtf(false, Asm.D0, r1);
				} else {
					var aIsInt = a.newLabel(), gotA = a.newLabel();
					a.cmpR(true, r1, R_TINT);
					a.bcond(Asm.HS, aIsInt);
					a.cmpR(true, r1, R_TMIN);
					a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, r1);
					a.bLabel(gotA);
					a.bind(aIsInt);
					a.scvtf(false, Asm.D0, r1);
					a.bind(gotA);
				}
				if (k2) {
					a.scvtf(false, Asm.D0 + 1, r2);
				} else {
					var bIsInt = a.newLabel(), gotB = a.newLabel();
					a.cmpR(true, r2, R_TINT);
					a.bcond(Asm.HS, bIsInt);
					a.cmpR(true, r2, R_TMIN);
					a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0 + 1, r2);
					a.bLabel(gotB);
					a.bind(bIsInt);
					a.scvtf(false, Asm.D0 + 1, r2);
					a.bind(gotB);
				}

				a.fop2(kind == 0 ? 2 : kind == 1 ? 3 : 0, Asm.D0, Asm.D0, Asm.D0 + 1); // fadd/fsub/fmul
				a.fcmp(Asm.D0, Asm.D0); // check NaN
				a.bcond(Asm.VS, slow);
				a.fmovToGpr(0, Asm.D0);
				a.bLabel(done);
			}
			a.bind(slow);
			if (r1 != 0 && r2 == 0) {
				a.movR(true, 2, r2);
				a.movR(true, 0, r1);
				a.movR(true, 1, 2);
			} else {
				if (r1 != 0) a.movR(true, 0, r1);
				if (r2 != 1) a.movR(true, 1, r2);
			}
			callHelper(kind == 0 ? H_ADD : kind == 1 ? H_SUB : H_MUL);
			if (kind == 0) checkExc();
			a.bLabel(done);
		});
	}

	// Inline F64 hot-path binary arithmetic (0=ADD, 1=SUB, 2=MUL, 3=DIV) with FPR shadow cache!
	function emitBinF64(ra:Int, rb:Int, rc:Int, kind:Int, isK:Bool, kvDbl:I64, origKv:I64) {
		var kF1 = isKnownF64(rb);
		var kI1 = isKnownInt(rb);
		var kF2 = isK ? true : isKnownF64(rc);
		var kI2 = isK ? false : isKnownInt(rc);
		var bothKnownNum = (kF1 || kI1) && (kF2 || kI2);
		var sameOp = !isK && rb == rc;
		var canKeepF64 = bothKnownNum || kind != 0;
		var slow = a.newLabel();
		var done = a.newLabel();
		var aNotDbl = -1, aGot = -1, r1 = -1;
		var bNotDbl = -1, bGot = -1, r2 = -1;

		// 1) Unbox operand A into da (0 instructions when already in d2..d7 or d8..d15!)
		var da:Int;
		if (kF1) {
			da = getKnownF64Reg(rb, Asm.D0, -1);
		} else if (kI1) {
			r1 = regOf(rb, 0);
			a.scvtf(false, Asm.D0, r1);
			da = Asm.D0;
		} else {
			r1 = regOf(rb, 0);
			aNotDbl = a.newLabel();
			aGot = a.newLabel();
			a.cmpR(true, r1, R_TMIN);
			a.bcond(Asm.HS, aNotDbl);
			a.fmovFromGpr(Asm.D0, r1);
			a.bind(aGot);
			da = Asm.D0;
		}

		// 2) Unbox operand B into db
		var db:Int;
		if (sameOp) {
			db = da;
		} else if (isK) {
			movI64(16, kvDbl);
			a.fmovFromGpr(Asm.D0 + 1, 16);
			db = Asm.D0 + 1;
		} else if (kF2) {
			db = getKnownF64Reg(rc, Asm.D0 + 1, da);
		} else if (kI2) {
			r2 = regOf(rc, 1);
			a.scvtf(false, Asm.D0 + 1, r2);
			db = Asm.D0 + 1;
		} else {
			r2 = regOf(rc, 1);
			bNotDbl = a.newLabel();
			bGot = a.newLabel();
			a.cmpR(true, r2, R_TMIN);
			a.bcond(Asm.HS, bNotDbl);
			a.fmovFromGpr(Asm.D0 + 1, r2);
			a.bind(bGot);
			db = Asm.D0 + 1;
		}

		// 3) Emit FP operation directly in the hot stream!
		var fopCode = switch kind { case 0: 2; case 1: 3; case 2: 0; case _: 1; };
		var dDst = canKeepF64 ? pickF64Dst(ra, da, db) : Asm.D0;
		a.fop2(fopCode, dDst, da, db);

		if (bothKnownNum) {
			storeF64(ra, dDst);
			return;
		}

		if (canKeepF64) {
			a.bind(done);
			storeF64(ra, dDst);
		} else {
			a.fmovToGpr(0, dDst);
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
		}

		addCold(() -> {
			if (aNotDbl >= 0) {
				a.bind(aNotDbl);
				a.cmpR(true, r1, R_TINT);
				a.bcond(Asm.LO, slow);
				a.scvtf(false, Asm.D0, r1);
				a.bLabel(aGot);
			}
			if (bNotDbl >= 0) {
				a.bind(bNotDbl);
				a.cmpR(true, r2, R_TINT);
				a.bcond(Asm.LO, slow);
				a.scvtf(false, Asm.D0 + 1, r2);
				a.bLabel(bGot);
			}
			a.bind(slow);
			loadV(0, rb);
			if (isK) movI64(1, origKv) else loadV(1, rc);
			callHelper(kind == 0 ? H_ADD : kind == 1 ? H_SUB : kind == 2 ? H_MUL : H_DIV);
			checkExc();
			if (canKeepF64) {
				var sIsInt = a.newLabel();
				a.cmpR(true, 0, R_TINT);
				a.bcond(Asm.HS, sIsInt);
				a.fmovFromGpr(dDst, 0);
				a.bLabel(done);
				a.bind(sIsInt);
				a.scvtf(false, dDst, 0);
			}
			a.bLabel(done);
		});
	}

	function emitNegF64(ra:Int, rb:Int) {
		var kF = isKnownF64(rb);
		var kI = isKnownInt(rb);
		if (kF || kI) {
			var da:Int;
			if (kF) {
				da = getKnownF64Reg(rb, Asm.D0, -1);
			} else {
				var r1 = regOf(rb, 0);
				a.scvtf(false, Asm.D0, r1);
				da = Asm.D0;
			}
			var dDst = pickF64Dst(ra, da, -1);
			a.fop1(2, dDst, da); // fneg
			storeF64(ra, dDst);
			return;
		}
		var r1 = regOf(rb, 0);
		var notDbl = a.newLabel(), gotA = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		a.cmpR(true, r1, R_TMIN);
		a.bcond(Asm.HS, notDbl);
		a.fmovFromGpr(Asm.D0, r1);
		a.bind(gotA);
		var dDst = pickF64Dst(ra, Asm.D0, -1);
		a.fop1(2, dDst, Asm.D0); // fneg
		a.bind(done);
		storeF64(ra, dDst);
		addCold(() -> {
			a.bind(notDbl);
			a.cmpR(true, r1, R_TINT);
			a.bcond(Asm.LO, slow);
			a.scvtf(false, Asm.D0, r1);
			a.bLabel(gotA);
			a.bind(slow);
			movI64(0, Val.ofDbl(0.0));
			loadV(1, rb);
			callHelper(H_SUB);
			checkExc();
			var sIsInt = a.newLabel();
			a.cmpR(true, 0, R_TINT);
			a.bcond(Asm.HS, sIsInt);
			a.fmovFromGpr(dDst, 0);
			a.bLabel(done);
			a.bind(sIsInt);
			a.scvtf(false, dDst, 0);
			a.bLabel(done);
		});
	}

	function emitDiv(ra:Int, rb:Int, rc:Int) {
		var r1 = regOf(rb, 0), r2 = regOf(rc, 1);
		var slow = a.newLabel(), done = a.newLabel();
		var aIsInt = a.newLabel(), gotA = a.newLabel();
		a.cmpR(true, r1, R_TINT);
		a.bcond(Asm.HS, aIsInt);
		a.cmpR(true, r1, R_TMIN);
		a.bcond(Asm.HS, slow);
		a.fmovFromGpr(Asm.D0, r1);
		a.bLabel(gotA);
		a.bind(aIsInt);
		a.scvtf(false, Asm.D0, r1);
		a.bind(gotA);

		var bIsInt = a.newLabel(), gotB = a.newLabel();
		a.cmpR(true, r2, R_TINT);
		a.bcond(Asm.HS, bIsInt);
		a.cmpR(true, r2, R_TMIN);
		a.bcond(Asm.HS, slow);
		a.fmovFromGpr(Asm.D0 + 1, r2);
		a.bLabel(gotB);
		a.bind(bIsInt);
		a.scvtf(false, Asm.D0 + 1, r2);
		a.bind(gotB);

		a.fop2(1, Asm.D0, Asm.D0, Asm.D0 + 1); // fdiv
		a.fcmp(Asm.D0, Asm.D0);
		a.bcond(Asm.VS, slow);
		a.fmovToGpr(0, Asm.D0);
		a.bind(done);
		storeV(ra, 0);

		addCold(() -> {
			a.bind(slow);
			if (r1 != 0 && r2 == 0) { a.movR(true, 2, r2); a.movR(true, 0, r1); a.movR(true, 1, 2); }
			else { if (r1 != 0) a.movR(true, 0, r1); if (r2 != 1) a.movR(true, 1, r2); }
			callHelper(H_DIV);
			a.bLabel(done);
		});
	}

	function emitMod(ra:Int, rb:Int, rc:Int) {
		var k1 = isKnownInt(rb), k2 = isKnownInt(rc);
		var r1 = regOf(rb, 0), r2 = regOf(rc, 1);
		var r1Dbl = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, slow); }
		a.cbz(false, r2, slow);
		a.tbz(r2, 31, slow, true); // negative divisor -> slow
		if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, r1Dbl); }
		a.tbz(r1, 31, slow, true); // negative dividend -> handle -0 in slow
		// Branchless wrap-around modulo (0 <= a < b => a; b <= a < 2b => a - b; avoids sdiv & branches!)
		var modOk = a.newLabel(), modDiv = a.newLabel();
		a.addSubR(3, false, 2, r1, r2); // subs w2, r1, r2 (LO iff r1 < r2)
		a.csel(false, 2, r1, 2, Asm.LO); // w2 = (r1 < r2) ? r1 : (r1 - r2)
		a.cmpR(false, 2, r2);
		a.bcond(Asm.HS, modDiv); // cold sdiv/msub when r1 >= 2*r2
		a.bind(modOk);
		a.logicR(1, true, 0, 2, R_TINT);
		a.bind(done);
		storeV(ra, 0);
		setKnownInt(ra, false);
		addCold(() -> {
			a.bind(modDiv);
			a.dp2(1, false, 2, r1, r2); // sdiv w2, w1, w2
			a.msub(false, 2, 2, r2, r1); // msub w2, w2, wr2, wr1
			a.bLabel(modOk);
			if (!k1) {
				// Fast path for non-negative integer doubles (e.g. `(state >>> 0) % n` in RNGs!)
				a.bind(r1Dbl);
				a.cmpR(true, r1, R_TMIN);
				a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, r1);
				a.fcvtzs(true, 2, Asm.D0); // x2 = int64(f)
				a.tbz(2, 63, slow, true);  // negative -> slow
				a.scvtf(true, Asm.D0 + 1, 2);
				a.fcmp(Asm.D0, Asm.D0 + 1);
				a.bcond(Asm.NE, slow);     // not exact integer -> slow
				a.movR(false, 3, r2);      // x3 = zero-extended positive int32 divisor
				a.dp2(0, true, 4, 2, 3);   // udiv x4, x2, x3
				a.msub(true, 2, 4, 3, 2);  // msub x2, x4, x3, x2 (result < divisor < 2^31!)
				a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
			}
			a.bind(slow);
			if (r1 != 0 && r2 == 0) { a.movR(true, 2, r2); a.movR(true, 0, r1); a.movR(true, 1, 2); }
			else { if (r1 != 0) a.movR(true, 0, r1); if (r2 != 1) a.movR(true, 1, r2); }
			callHelper(H_MOD);
			a.bLabel(done);
		});
	}

	function emitBitwise(op:Int, ra:Int, rb:Int, rc:Int) {
		var k1 = isKnownInt(rb), k2 = isKnownInt(rc);
		var r1 = regOf(rb, 0), r2 = regOf(rc, 1);
		var bothInt = k1 && k2;
		var slow = a.newLabel(), doOp = a.newLabel(), done = a.newLabel();
		var r1Dbl = a.newLabel(), got1 = a.newLabel(), r2Dbl = a.newLabel();
		var lhsReg = 2, rhsReg = 3;
		if (k1) {
			if (bothInt) lhsReg = r1 else a.movR(false, 2, r1);
		} else {
			a.cmpR(true, r1, R_TINT);
			a.bcond(Asm.LO, r1Dbl);
			a.movR(false, 2, r1);
			a.bind(got1);
		}
		if (k2) {
			if (bothInt) rhsReg = r2 else a.movR(false, 3, r2);
		} else {
			a.cmpR(true, r2, R_TINT);
			a.bcond(Asm.LO, r2Dbl);
			a.movR(false, 3, r2);
		}

		if (!bothInt) a.bind(doOp);
		switch op {
			case IrOp.BAND: a.logicR(0, false, 2, lhsReg, rhsReg);
			case IrOp.BOR:  a.logicR(1, false, 2, lhsReg, rhsReg);
			case IrOp.BXOR: a.logicR(2, false, 2, lhsReg, rhsReg);
			case IrOp.SHL:  a.dp2(2, false, 2, lhsReg, rhsReg);
			case IrOp.SAR:  a.dp2(4, false, 2, lhsReg, rhsReg);
			case IrOp.SHR:
				a.dp2(3, false, 2, lhsReg, rhsReg);
				var big = a.newLabel();
				a.tbz(2, 31, big, true); // bit 31 set -> unsigned double!
				a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				a.bind(big);
				a.movR(false, 2, 2); // zero-extend u32 -> x2
				a.scvtf(true, Asm.D0, 2);
				a.fmovToGpr(0, Asm.D0);
				a.bLabel(done);
			case _:
		}
		if (op != IrOp.SHR) {
			a.logicR(1, true, 0, 2, R_TINT);
		}
		a.bind(done);
		storeV(ra, 0);
		setKnownInt(ra, op != IrOp.SHR);

		if (!bothInt) {
			addCold(() -> {
				if (!k1) {
					a.bind(r1Dbl);
					a.cmpR(true, r1, R_TMIN);
					a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, r1);
					a.fcvtzs(true, 2, Asm.D0);
					a.asrI(true, 16, 2, 52);
					a.cmnI(true, 16, 1);
					a.bcond(Asm.EQ, got1);
					a.cbz(true, 16, got1);
					a.bLabel(slow);
				}
				if (!k2) {
					a.bind(r2Dbl);
					a.cmpR(true, r2, R_TMIN);
					a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, r2);
					a.fcvtzs(true, 3, Asm.D0);
					a.asrI(true, 16, 3, 52);
					a.cmnI(true, 16, 1);
					a.bcond(Asm.EQ, doOp);
					a.cbz(true, 16, doOp);
					a.bLabel(slow);
				}
				a.bind(slow);
				loadV(0, rb);
				callHelper(H_TO_INT32);
				a.pair(false, 0, 1, Asm.SP, -16, 1);
				loadV(0, rc);
				callHelper(H_TO_INT32);
				a.movR(false, 3, 0);
				a.pair(true, 2, 1, Asm.SP, 16, 2);
				a.bLabel(doOp);
			});
		}
	}

	function emitRelCmpValF64(op:Int, ra:Int, rb:Int, rc:Int) {
		var kF1 = isKnownF64(rb), kI1 = isKnownInt(rb);
		var kF2 = isKnownF64(rc), kI2 = isKnownInt(rc);
		var fcond = switch op { case IrOp.LT: Asm.MI; case IrOp.LTE: Asm.LS; case IrOp.GT: Asm.GT; case _: Asm.GE; };
		var rop = switch op { case IrOp.LT: 0; case IrOp.LTE: 1; case IrOp.GT: 2; case _: 3; };
		var bothNum = (kF1 || kI1) && (kF2 || kI2);
		var slow = a.newLabel(), done = a.newLabel();
		var aNotDbl = -1, aGot = -1, r1 = -1;
		var bNotDbl = -1, bGot = -1, r2 = -1;
		var da:Int;
		if (kF1) da = getKnownF64Reg(rb, Asm.D0, -1)
		else if (kI1) { r1 = regOf(rb, 0); a.scvtf(false, Asm.D0, r1); da = Asm.D0; }
		else {
			r1 = regOf(rb, 0); aNotDbl = a.newLabel(); aGot = a.newLabel();
			a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, aNotDbl);
			a.fmovFromGpr(Asm.D0, r1); a.bind(aGot); da = Asm.D0;
		}
		var db:Int;
		if (rb == rc) db = da
		else if (kF2) db = getKnownF64Reg(rc, Asm.D0 + 1, da)
		else if (kI2) { r2 = regOf(rc, 1); a.scvtf(false, Asm.D0 + 1, r2); db = Asm.D0 + 1; }
		else {
			r2 = regOf(rc, 1); bNotDbl = a.newLabel(); bGot = a.newLabel();
			a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, bNotDbl);
			a.fmovFromGpr(Asm.D0 + 1, r2); a.bind(bGot); db = Asm.D0 + 1;
		}
		a.fcmp(da, db);
		movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
		a.csel(true, 0, 2, 3, fcond);
		if (bothNum) { storeV(ra, 0); return; }
		a.bind(done);
		storeV(ra, 0);
		addCold(() -> {
			if (aNotDbl >= 0) {
				a.bind(aNotDbl); a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow);
				a.scvtf(false, Asm.D0, r1); a.bLabel(aGot);
			}
			if (bNotDbl >= 0) {
				a.bind(bNotDbl); a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, slow);
				a.scvtf(false, Asm.D0 + 1, r2); a.bLabel(bGot);
			}
			a.bind(slow);
			loadV(0, rb); loadV(1, rc); a.movI(false, 2, rop, 0);
			callHelper(H_REL_CMP);
			a.tbz(0, 31, excLabel, true);
			a.cmpI(false, 0, 0);
			movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
			a.csel(true, 0, 2, 3, Asm.NE);
			a.bLabel(done);
		});
	}

	function emitRelCmpVal(op:Int, ra:Int, rb:Int, rc:Int) {
		var k1 = isKnownInt(rb), k2 = isKnownInt(rc);
		var r1 = regOf(rb, 0), r2 = regOf(rc, 1);
		var cond = switch op { case IrOp.LT: Asm.LT; case IrOp.LTE: Asm.LE; case IrOp.GT: Asm.GT; case _: Asm.GE; };
		if (k1 && k2) {
			a.cmpR(false, r1, r2);
			movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
			a.csel(true, 0, 2, 3, cond);
			storeV(ra, 0);
			return;
		}
		var notInt = a.newLabel(), notNum = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
		var fcond = switch op { case IrOp.LT: Asm.MI; case IrOp.LTE: Asm.LS; case IrOp.GT: Asm.GT; case _: Asm.GE; };
		var rop = switch op { case IrOp.LT: 0; case IrOp.LTE: 1; case IrOp.GT: 2; case _: 3; };

		if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, notInt); }
		if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, notInt); }
		a.cmpR(false, r1, r2);
		movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
		a.csel(true, 0, 2, 3, cond);
		a.bLabel(done);

		a.bind(notInt);
		if (k1) {
			a.scvtf(false, Asm.D0, r1);
		} else {
			var aI = a.newLabel(), gA = a.newLabel();
			a.cmpR(true, r1, R_TINT); a.bcond(Asm.HS, aI);
			a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, notNum);
			a.fmovFromGpr(Asm.D0, r1); a.bLabel(gA);
			a.bind(aI); a.scvtf(false, Asm.D0, r1);
			a.bind(gA);
		}
		if (k2) {
			a.scvtf(false, Asm.D0 + 1, r2);
		} else {
			var bI = a.newLabel(), gB = a.newLabel();
			a.cmpR(true, r2, R_TINT); a.bcond(Asm.HS, bI);
			a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, slow);
			a.fmovFromGpr(Asm.D0 + 1, r2); a.bLabel(gB);
			a.bind(bI); a.scvtf(false, Asm.D0 + 1, r2);
			a.bind(gB);
		}
		a.fcmp(Asm.D0, Asm.D0 + 1);
		movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
		a.csel(true, 0, 2, 3, fcond);
		a.bLabel(done);

		// Full inline byte-by-byte string comparison (zero C-callbacks for String < / > in sort!)
		a.bind(notNum);
		checkTag(r1, 3); a.bcond(Asm.NE, slow);
		checkTag(r2, 3); a.bcond(Asm.NE, slow);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.logicI(0, true, 17, r2, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 2, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 3, 17, Val.STR_FLAGS);
		a.logicR(1, false, 2, 2, 3);
		a.tbz(2, 1, slow, true);
		a.ldst(true, 4, false, false, 4, 16, Val.STR_LEN); // w4 = la
		a.ldst(true, 4, false, false, 5, 17, Val.STR_LEN); // w5 = lb
		a.cmpR(false, 4, 5);
		a.csel(false, 6, 4, 5, Asm.LO); // w6 = min(la, lb)
		var cmpLen = a.newLabel(), sLoop = a.newLabel(), sDiff = a.newLabel();
		a.cbz(false, 6, cmpLen);
		a.addSubI(0, true, 16, 16, Val.STR_DATA);
		a.addSubI(0, true, 17, 17, Val.STR_DATA);
		a.movI(true, 7, 0, 0);
		a.bind(sLoop);
		a.ldstR(true, 1, false, false, 2, 16, 7, false, 3);
		a.ldstR(true, 1, false, false, 3, 17, 7, false, 3);
		a.cmpR(false, 2, 3);
		a.bcond(Asm.NE, sDiff);
		a.addSubI(0, true, 7, 7, 1);
		a.cmpR(false, 7, 6);
		a.bcond(Asm.LO, sLoop);
		a.bind(cmpLen);
		a.cmpR(false, 4, 5);
		a.bind(sDiff);
		movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
		a.csel(true, 0, 2, 3, cond);
		a.bind(done);
		storeV(ra, 0);

		addCold(() -> {
			a.bind(slow);
			loadV(0, rb); loadV(1, rc); a.movI(false, 2, rop, 0);
			callHelper(H_REL_CMP);
			a.cmpI(false, 0, 0);
			movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
			a.csel(true, 0, 2, 3, Asm.NE);
			a.bLabel(done);
		});
	}

	function emitStrictEqVal(isEq:Bool, ra:Int, rb:Int, rc:Int) {
		var r1 = regOf(rb, 0), r2 = regOf(rc, 1);
		var slow = a.newLabel(), dblEq = a.newLabel(), notSame = a.newLabel(), resSame = a.newLabel(), resDiff = a.newLabel(), done = a.newLabel();
		a.cmpR(true, r1, R_TMIN); a.bcond(Asm.LO, dblEq); // double (NaN or -0 === +0 or int === dbl)
		a.cmpR(true, r2, R_TMIN); a.bcond(Asm.LO, dblEq);
		// Fast identity check: identical tagged words (including interned strings!) are ALWAYS strictly equal!
		a.cmpR(true, r1, r2);
		a.bcond(Asm.NE, notSame);
		a.bind(resSame);
		movI64(0, isEq ? Val.TRUE() : Val.FALSE());
		a.bLabel(done);
		a.bind(notSame);
		// Only if BOTH are strings could unequal pointers have equal content;
		// if BOTH are interned (flags & 1) or lengths differ -> guaranteed NOT equal!
		checkTag(r1, 3);
		a.bcond(Asm.NE, resDiff);
		checkTag(r2, 3);
		a.bcond(Asm.NE, resDiff);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.logicI(0, true, 17, r2, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 2, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 3, 17, Val.STR_FLAGS);
		a.logicR(0, false, 2, 2, 3); // both interned => bit 0 == 1 => unequal ptrs means unequal!
		a.tbz(2, 0, resDiff, true);
		a.ldst(true, 4, false, false, 2, 16, Val.STR_LEN);
		a.ldst(true, 4, false, false, 3, 17, Val.STR_LEN);
		a.cmpR(false, 2, 3);
		a.bcond(Asm.EQ, slow);
		a.bind(resDiff);
		movI64(0, isEq ? Val.FALSE() : Val.TRUE());
		a.bind(done);
		storeV(ra, 0);

		addCold(() -> {
			a.bind(dblEq);
			// At least one operand is double (< R_TMIN): equal iff both are numbers and IEEE-754 fcmp == EQ
			var d1Int = a.newLabel(), d1Ok = a.newLabel(), d2Int = a.newLabel(), d2Ok = a.newLabel();
			a.cmpR(true, r1, R_TINT); a.bcond(Asm.HS, d1Int);
			a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, resDiff);
			a.fmovFromGpr(Asm.D0, r1); a.bLabel(d1Ok);
			a.bind(d1Int); a.scvtf(false, Asm.D0, r1);
			a.bind(d1Ok);
			a.cmpR(true, r2, R_TINT); a.bcond(Asm.HS, d2Int);
			a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, resDiff);
			a.fmovFromGpr(Asm.D0 + 1, r2); a.bLabel(d2Ok);
			a.bind(d2Int); a.scvtf(false, Asm.D0 + 1, r2);
			a.bind(d2Ok);
			a.fcmp(Asm.D0, Asm.D0 + 1);
			a.bcond(Asm.EQ, resSame);
			a.bLabel(resDiff);
			a.bind(slow);
			loadV(0, rb); loadV(1, rc);
			callHelper(H_STRICT_EQ);
			a.cmpI(false, 0, 0);
			movI64(2, Val.TRUE()); movI64(3, Val.FALSE());
			a.csel(true, 0, 2, 3, isEq ? Asm.NE : Asm.EQ);
			a.bLabel(done);
		});
	}

	function emitCondJump(jumpIfTrue:Bool, ra:Int, targetL:Int) {
		var r1 = regOf(ra, 0);
		if (isKnownInt(ra)) {
			a.cbz(false, r1, targetL, jumpIfTrue);
			return;
		}
		var fall = a.newLabel(), notInt = a.newLabel(), notSpec = a.newLabel(), notStr = a.newLabel(), slow = a.newLabel();
		var trueL = jumpIfTrue ? targetL : fall;
		var falseL = jumpIfTrue ? fall : targetL;
		// 1) Int32: non-zero is truthy
		a.cmpR(true, r1, R_TINT);
		a.bcond(Asm.LO, notInt);
		a.cbz(false, r1, falseL);
		if (jumpIfTrue) a.bLabel(targetL); else a.bLabel(fall);
		// 2) Spec (UNDEF=0, NULL=1, FALSE=2 -> falsy; TRUE=3 -> truthy!)
		a.bind(notInt);
		a.asrI(true, 16, r1, 48);
		a.cmnI(true, 16, 2); // T_SPEC (-2)
		a.bcond(Asm.NE, notSpec);
		a.cmpI(false, r1, 3); // TRUE == 3
		a.bcond(Asm.EQ, trueL);
		a.bLabel(falseL);
		// 3) String: len > 0 is truthy
		a.bind(notSpec);
		a.cmnI(true, 16, 3); // T_STR (-3)
		a.bcond(Asm.NE, notStr);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
		a.cbz(false, 17, falseL);
		a.bLabel(trueL);
		// 4) Obj / Arr / Fn (-4, -5, -6): ALWAYS truthy!
		a.bind(notStr);
		a.addSubI(0, true, 16, 16, 6);
		a.cmpI(true, 16, 2);
		a.bcond(Asm.LS, trueL);
		// 5) Double: f != 0.0 && !isNaN(f)
		a.cmpR(true, r1, R_TMIN);
		a.bcond(Asm.HS, slow);
		a.fmovFromGpr(Asm.D0, r1);
		a.fcmpZero(Asm.D0);
		a.bcond(Asm.EQ, falseL);
		a.bcond(Asm.VS, falseL); // NaN -> falsy
		if (jumpIfTrue) a.bLabel(targetL);
		a.bind(fall);
		addCold(() -> {
			a.bind(slow);
			if (r1 != 0) a.movR(true, 0, r1);
			callHelper(H_TRUTHY);
			a.cbz(false, 0, targetL, jumpIfTrue);
			a.bLabel(fall);
		});
	}

	function emitCmpJump(pc:Int, op:Int, ra:Int, rbOrKi:Int, targetL:Int, isK:Bool) {
		var baseOp = isK ? (op - IrOp.LT_K_JMP) : (op - IrOp.LT_JMP); // 0=lt,1=lte,2=gt,3=gte,4=seq,5=sneq,6=nlt,7=nlte,8=ngt,9=ngte
		var kv:I64 = isK ? Mem.getI64(p.consts, rbOrKi * 8) : (0 : I64);

		// Inline F64 hot-path relational branch (0 GPR moves when operand is in d2..d7/d8..d15!)
		if ((baseOp <= 3 || baseOp >= 6) && (!isK || Val.isNum(kv))
			&& (isKnownF64(ra) || (!isK && isKnownF64(rbOrKi)) || (isK && Val.isDbl(kv)) || p.hasSawDbl(pc))) {
			var isNeg = baseOp >= 6;
			var relOp = isNeg ? (baseOp - 6) : baseOp;
			var fcond = if (!isNeg) {
				switch relOp { case 0: Asm.MI; case 1: Asm.LS; case 2: Asm.GT; case _: Asm.GE; }
			} else {
				switch relOp { case 0: Asm.PL; case 1: Asm.HI; case 2: Asm.LE; case _: Asm.LT; }
			};
			var kF1 = isKnownF64(ra), kI1 = isKnownInt(ra);
			var kF2 = isK ? true : isKnownF64(rbOrKi), kI2 = isK ? false : isKnownInt(rbOrKi);
			var bothNum = (kF1 || kI1) && (kF2 || kI2);
			var fall = a.newLabel(), slow = a.newLabel();
			var aNotDbl = -1, aGot = -1, r1 = -1;
			var bNotDbl = -1, bGot = -1, r2 = -1;
			var da:Int;
			if (kF1) da = getKnownF64Reg(ra, Asm.D0, -1)
			else if (kI1) { r1 = regOf(ra, 0); a.scvtf(false, Asm.D0, r1); da = Asm.D0; }
			else {
				r1 = regOf(ra, 0); aNotDbl = a.newLabel(); aGot = a.newLabel();
				a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, aNotDbl);
				a.fmovFromGpr(Asm.D0, r1); a.bind(aGot); da = Asm.D0;
			}
			var isZeroK = isK && (kv == (0 : I64) || kv == Val.ofInt(0) || kv == ((1 : I64) << 63));
			if (isZeroK) {
				a.fcmpZero(da);
			} else {
				var db:Int;
				if (!isK && ra == rbOrKi) db = da
				else if (isK) {
					var kvDbl = Val.isDbl(kv) ? kv : Val.ofDbl((Val.asInt(kv) : Float));
					movI64(16, kvDbl);
					a.fmovFromGpr(Asm.D0 + 1, 16);
					db = Asm.D0 + 1;
				} else if (kF2) db = getKnownF64Reg(rbOrKi, Asm.D0 + 1, da)
				else if (kI2) { r2 = regOf(rbOrKi, 1); a.scvtf(false, Asm.D0 + 1, r2); db = Asm.D0 + 1; }
				else {
					r2 = regOf(rbOrKi, 1); bNotDbl = a.newLabel(); bGot = a.newLabel();
					a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, bNotDbl);
					a.fmovFromGpr(Asm.D0 + 1, r2); a.bind(bGot); db = Asm.D0 + 1;
				}
				a.fcmp(da, db);
			}
			a.bcond(fcond, targetL);
			if (bothNum) return;
			a.bind(fall);
			addCold(() -> {
				if (aNotDbl >= 0) {
					a.bind(aNotDbl); a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow);
					a.scvtf(false, Asm.D0, r1); a.bLabel(aGot);
				}
				if (bNotDbl >= 0) {
					a.bind(bNotDbl); a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, slow);
					a.scvtf(false, Asm.D0 + 1, r2); a.bLabel(bGot);
				}
				a.bind(slow);
				loadV(0, ra);
				if (isK) movI64(1, kv) else loadV(1, rbOrKi);
				a.movI(false, 2, relOp, 0);
				callHelper(H_REL_CMP);
				a.tbz(0, 31, excLabel, true);
				a.cbz(false, 0, targetL, !isNeg);
				a.bLabel(fall);
			});
			return;
		}

		var k1 = isKnownInt(ra);
		var r1 = regOf(ra, 0);
		var r2:Int;
		var k2:Bool;
		var ki = 0;
		var isSmallU12 = false;
		if (isK) {
			k2 = Val.isInt(kv);
			if (k2) {
				ki = Val.asInt(kv);
				isSmallU12 = ki >= 0 && ki < 4096;
			}
			if (!isSmallU12) movI64(1, kv);
			r2 = 1;
		} else {
			k2 = isKnownInt(rbOrKi);
			r2 = regOf(rbOrKi, 1);
		}
		if (k1 && k2) {
			if (isSmallU12 && ki == 0 && (baseOp == 4 || baseOp == 5)) {
				a.cbz(false, r1, targetL, baseOp == 5);
				return;
			}
			var cond = switch baseOp {
				case 0 | 9: Asm.LT;
				case 1 | 8: Asm.LE;
				case 2 | 7: Asm.GT;
				case 3 | 6: Asm.GE;
				case 4: Asm.EQ;
				case _: Asm.NE;
			};
			if (isSmallU12) a.cmpI(false, r1, ki) else a.cmpR(false, r1, r2);
			a.bcond(cond, targetL);
			return;
		}
		var fall = a.newLabel(), slow = a.newLabel();
		if (baseOp <= 3 || baseOp >= 6) {
			var isNeg = baseOp >= 6;
			var relOp = isNeg ? (baseOp - 6) : baseOp;
			var notInt = a.newLabel();
			var cond = switch baseOp {
				case 0 | 9: Asm.LT;
				case 1 | 8: Asm.LE;
				case 2 | 7: Asm.GT;
				case _: Asm.GE;
			};
			var fcond = if (!isNeg) {
				switch relOp { case 0: Asm.MI; case 1: Asm.LS; case 2: Asm.GT; case _: Asm.GE; }
			} else {
				// IEEE-754 exact negated float compare (jumps on NaN too!)
				switch relOp { case 0: Asm.PL; case 1: Asm.HI; case 2: Asm.LE; case _: Asm.LT; }
			};
			if (!k1) { a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, notInt); }
			if (!k2) { a.cmpR(true, r2, R_TINT); a.bcond(Asm.LO, notInt); }
			if (isSmallU12) a.cmpI(false, r1, ki) else a.cmpR(false, r1, r2);
			a.bcond(cond, targetL);
			a.bind(fall);

			addCold(() -> {
				var notNum = a.newLabel();
				a.bind(notInt);
				if (isSmallU12) movI64(1, kv);
				if (k1) {
					a.scvtf(false, Asm.D0, r1);
				} else {
					var aI = a.newLabel(), gA = a.newLabel();
					a.cmpR(true, r1, R_TINT); a.bcond(Asm.HS, aI);
					a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, (!k2 && !isSmallU12) ? notNum : slow);
					a.fmovFromGpr(Asm.D0, r1); a.bLabel(gA);
					a.bind(aI); a.scvtf(false, Asm.D0, r1);
					a.bind(gA);
				}
				if (k2) {
					a.scvtf(false, Asm.D0 + 1, r2);
				} else {
					var bI = a.newLabel(), gB = a.newLabel();
					a.cmpR(true, r2, R_TINT); a.bcond(Asm.HS, bI);
					a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0 + 1, r2); a.bLabel(gB);
					a.bind(bI); a.scvtf(false, Asm.D0 + 1, r2);
					a.bind(gB);
				}
				a.fcmp(Asm.D0, Asm.D0 + 1);
				a.bcond(fcond, targetL);
				a.bLabel(fall);

				if (!k1 && !k2 && !isSmallU12) {
					// Full inline ARM64 byte-by-byte string comparison (zero C-callbacks for String < / > in sort!)
					a.bind(notNum);
					checkTag(r1, 3); a.bcond(Asm.NE, slow);
					checkTag(r2, 3); a.bcond(Asm.NE, slow);
					a.logicI(0, true, 16, r1, -1, 0xFFFF);
					a.logicI(0, true, 17, r2, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 2, 16, Val.STR_FLAGS);
					a.ldst(true, 4, false, false, 3, 17, Val.STR_FLAGS);
					a.logicR(1, false, 2, 2, 3);
					a.tbz(2, 1, slow, true);
					a.ldst(true, 4, false, false, 4, 16, Val.STR_LEN);
					a.ldst(true, 4, false, false, 5, 17, Val.STR_LEN);
					a.cmpR(false, 4, 5);
					a.csel(false, 6, 4, 5, Asm.LO);
					var cmpLen = a.newLabel(), sLoop = a.newLabel(), sDiff = a.newLabel();
					a.cbz(false, 6, cmpLen);
					a.addSubI(0, true, 16, 16, Val.STR_DATA);
					a.addSubI(0, true, 17, 17, Val.STR_DATA);
					a.movI(true, 7, 0, 0);
					a.bind(sLoop);
					a.ldstR(true, 1, false, false, 2, 16, 7, false, 3);
					a.ldstR(true, 1, false, false, 3, 17, 7, false, 3);
					a.cmpR(false, 2, 3);
					a.bcond(Asm.NE, sDiff);
					a.addSubI(0, true, 7, 7, 1);
					a.cmpR(false, 7, 6);
					a.bcond(Asm.LO, sLoop);
					a.bind(cmpLen);
					a.cmpR(false, 4, 5);
					a.bind(sDiff);
					a.bcond(cond, targetL);
					a.bLabel(fall);
				}

				a.bind(slow);
				loadV(0, ra);
				if (isK) movI64(1, kv) else loadV(1, rbOrKi);
				a.movI(false, 2, relOp, 0);
				callHelper(H_REL_CMP);
				a.tbz(0, 31, excLabel, true);
				a.cbz(false, 0, targetL, !isNeg);
				a.bLabel(fall);
			});
		} else if (isSmallU12) {
			// Ultra-tight `r1 === smallInt` / `r1 !== smallInt`: 3 instructions hot!
			var isEq = baseOp == 4;
			var notInt = a.newLabel();
			a.cmpR(true, r1, R_TINT);
			a.bcond(Asm.LO, notInt);
			if (ki == 0) a.cbz(false, r1, targetL, !isEq);
			else { a.cmpI(false, r1, ki); a.bcond(isEq ? Asm.EQ : Asm.NE, targetL); }
			a.bind(fall);
			addCold(() -> {
				a.bind(notInt);
				a.cmpR(true, r1, R_TMIN);
				a.bcond(Asm.HS, isEq ? fall : targetL); // Spec/Str/Obj/Arr/Fn never === int!
				// r1 is double (< R_TMIN): exact IEEE-754 compare against smallInt ki (handles -0.0 === 0 & NaN!)
				a.fmovFromGpr(Asm.D0, r1);
				a.movI(false, 16, ki, 0);
				a.scvtf(false, Asm.D0 + 1, 16);
				a.fcmp(Asm.D0, Asm.D0 + 1);
				a.bcond(isEq ? Asm.EQ : Asm.NE, targetL);
				a.bLabel(fall);
			});
		} else {
			var isEq = baseOp == 4;
			var dblJmp = a.newLabel();
			if (!k1) { a.cmpR(true, r1, R_TMIN); a.bcond(Asm.LO, dblJmp); }
			if (!k2 && (!isK || Val.isDbl(kv) || Val.isStr(kv))) {
				a.cmpR(true, r2, R_TMIN); a.bcond(Asm.LO, dblJmp);
			}
			// Fast identity check first (resolves interned string equality in 2 instrs!)
			a.cmpR(true, r1, r2);
			a.bcond(Asm.EQ, isEq ? targetL : fall);
			// Only if BOTH are strings could unequal pointers have equal content!
			var notEqL = isEq ? fall : targetL;
			if (!k1 && !k2) {
				checkTag(r1, 3); a.bcond(Asm.NE, notEqL);
				if (!isK || Val.isStr(kv)) {
					checkTag(r2, 3); a.bcond(Asm.NE, notEqL);
					a.logicI(0, true, 16, r1, -1, 0xFFFF);
					a.logicI(0, true, 17, r2, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 2, 16, Val.STR_FLAGS);
					a.ldst(true, 4, false, false, 3, 17, Val.STR_FLAGS);
					a.logicR(0, false, 2, 2, 3);
					a.tbz(2, 0, notEqL, true);
					a.ldst(true, 4, false, false, 2, 16, Val.STR_LEN);
					a.ldst(true, 4, false, false, 3, 17, Val.STR_LEN);
					a.cmpR(false, 2, 3);
					a.bcond(Asm.EQ, slow);
				}
			}
			if (!isEq) a.bLabel(targetL);
			a.bind(fall);
			addCold(() -> {
				a.bind(dblJmp);
				// At least one side is double: unbox both numbers and fcmp (non-number => notEqL!)
				var d1Int = a.newLabel(), d1Ok = a.newLabel(), d2Int = a.newLabel(), d2Ok = a.newLabel();
				a.cmpR(true, r1, R_TINT); a.bcond(Asm.HS, d1Int);
				a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, notEqL);
				a.fmovFromGpr(Asm.D0, r1); a.bLabel(d1Ok);
				a.bind(d1Int); a.scvtf(false, Asm.D0, r1);
				a.bind(d1Ok);
				a.cmpR(true, r2, R_TINT); a.bcond(Asm.HS, d2Int);
				a.cmpR(true, r2, R_TMIN); a.bcond(Asm.HS, notEqL);
				a.fmovFromGpr(Asm.D0 + 1, r2); a.bLabel(d2Ok);
				a.bind(d2Int); a.scvtf(false, Asm.D0 + 1, r2);
				a.bind(d2Ok);
				a.fcmp(Asm.D0, Asm.D0 + 1);
				a.bcond(isEq ? Asm.EQ : Asm.NE, targetL);
				a.bLabel(fall);
				a.bind(slow);
				loadV(0, ra);
				if (isK) movI64(1, kv) else loadV(1, rbOrKi);
				callHelper(H_STRICT_EQ);
				a.cbz(false, 0, targetL, isEq);
				a.bLabel(fall);
			});
		}
	}

	// ---- Inline Bump-Alloc Obj (8-byte GC header + 64-byte Obj = 72 bytes) ----
	// If useDefaultProto: proto = Rt.objProto; else proto is in x2 (already loaded).
	// Result Val in x0 (and stored to ra if ra >= 0).
	function emitInlineNewObj(ra:Int, fixedProto:I64, useDefaultProto:Bool) {
		var slow = a.newLabel(), doneTagged = a.newLabel();
		if (!useDefaultProto) {
			// Ensure ctorProto (x2) is a marked prototype object with a dedicated root Shape* in OBJ_OVERFLOW -> x4
			checkTag(2, 4); // T_OBJ (-4)
			a.bcond(Asm.NE, slow);
			a.logicI(0, true, 16, 2, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
			a.cbz(false, 17, slow, true); // sid != 0 -> not yet marked proto -> slow
			ldr64(4, 16, Val.OBJ_OVERFLOW);
			a.cbz(true, 4, slow);
		}
		ldr64(16, R_HELP, H_CONST_HEAP_CTL * 8);
		a.pair(true, 0, 17, 16, 0, 0); // ldp x0(bump), x17(limit), [x16]
		a.addSubI(0, true, 1, 0, Val.GC_OBJ_ALLOC); // 72 bytes (8B GC hdr + 64B Obj)
		a.cmpR(true, 1, 17);
		a.bcond(Asm.HI, slow);
		str64(1, 16, Val.HCTL_BUMP);
		// Write 8-byte GC header: [0..3]=72, [4]=GC_OBJ(1), [5..7]=0
		a.movI(true, 17, Val.GC_OBJ_ALLOC, Val.GC_OBJ);
		str64(17, 0, 0);
		a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = payload Obj*
		// Initialize 64-byte Obj at x0
		if (useDefaultProto) {
			a.movI(false, 16, 1, 0); // shapeId = 1 (rootShape)
			a.ldst(false, 4, false, false, 16, 0, Val.OBJ_SHAPE_ID);
			a.ldst(false, 4, false, false, Asm.ZR, 0, Val.OBJ_CAP);
			ldr64(16, R_HELP, H_CONST_ROOT_SHAPE * 8);
			str64(16, 0, Val.OBJ_SHAPE);
			str64(Asm.ZR, 0, Val.OBJ_OVERFLOW);
			ldr64(16, R_HELP, H_CONST_OBJ_PROTO * 8);
			str64(16, 0, Val.OBJ_PROTO);
		} else {
			a.ldst(true, 4, false, false, 16, 4, Val.SH_ID);
			a.ldst(false, 4, false, false, 16, 0, Val.OBJ_SHAPE_ID);
			a.ldst(false, 4, false, false, Asm.ZR, 0, Val.OBJ_CAP);
			str64(4, 0, Val.OBJ_SHAPE);
			str64(Asm.ZR, 0, Val.OBJ_OVERFLOW);
			str64(2, 0, Val.OBJ_PROTO);
		}
		movI64(16, Val.TAG_OBJ());
		a.logicR(1, true, 0, 0, 16);
		a.bind(doneTagged);
		if (ra >= 0) storeV(ra, 0);

		addCold(() -> {
			a.bind(slow);
			if (useDefaultProto) ldr64(0, R_HELP, H_CONST_OBJ_PROTO * 8)
			else a.movR(true, 0, 2);
			callHelper(H_NEW_OBJ);
			a.bLabel(doneTagged);
		});
	}

	// ---- Inline GC-Headered Bump-Alloc Small Arr (80 bytes: 8B GC hdr + 40B header + 32B inline data) ----
	function emitInlineNewArr(ra:Int, rb:Int, c:Int) {
		var slow = a.newLabel(), doneTagged = a.newLabel();
		if (c == 1) loadV(2, rb); // x2 = elem0 (must load before bump-alloc clobbers scratch)
		ldr64(16, R_HELP, H_CONST_HEAP_CTL * 8);
		a.pair(true, 0, 17, 16, 0, 0); // x0 = bump, x17 = limit
		a.addSubI(0, true, 1, 0, Val.GC_ARR_ALLOC); // 80 bytes
		a.cmpR(true, 1, 17);
		a.bcond(Asm.HI, slow);
		str64(1, 16, Val.HCTL_BUMP);
		a.movI(true, 17, Val.GC_ARR_ALLOC, Val.GC_ARR);
		str64(17, 0, 0);
		a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = payload Arr*
		a.addSubI(0, true, 16, 0, Val.ARR_INLINE);
		str64(16, 0, Val.ARR_DATA);
		ldr64(16, R_HELP, H_CONST_ARR_PROTO * 8);
		str64(16, 0, Val.ARR_PROTO);
		str64(Asm.ZR, 0, Val.ARR_PROPS);
		if (c == 0) {
			a.movI(true, 16, 0, Val.ARR_INLINE_INT_CAP); // ARR_LEN=0, ARR_CAP=12
			str64(16, 0, Val.ARR_LEN);
			str64(Asm.ZR, 0, Val.ARR_KIND); // ARR_KIND=ELEM_INT(0), ARR_FLAGS=0
		} else {
			var notInt = a.newLabel(), isVal = a.newLabel(), elemDone = a.newLabel();
			a.cmpR(true, 2, R_TINT); a.bcond(Asm.LO, notInt);
			a.movI(true, 16, 1, Val.ARR_INLINE_INT_CAP); // ARR_LEN=1, ARR_CAP=12
			str64(16, 0, Val.ARR_LEN);
			str64(Asm.ZR, 0, Val.ARR_KIND); // ELEM_INT, flags=0
			a.ldst(false, 4, false, false, 2, 0, Val.ARR_INLINE);
			a.bLabel(elemDone);
			a.bind(notInt);
			a.movI(true, 16, 1, Val.ARR_INLINE_VAL_CAP); // ARR_LEN=1, ARR_CAP=6
			str64(16, 0, Val.ARR_LEN);
			str64(2, 0, Val.ARR_INLINE);
			a.cmpR(true, 2, R_TMIN); a.bcond(Asm.HS, isVal);
			a.movI(true, 16, Val.ELEM_DBL, 0);
			str64(16, 0, Val.ARR_KIND);
			a.bLabel(elemDone);
			a.bind(isVal);
			a.movI(true, 16, Val.ELEM_VAL, 0);
			str64(16, 0, Val.ARR_KIND);
			a.bind(elemDone);
		}
		movI64(16, Val.TAG_ARR());
		a.logicR(1, true, 0, 0, 16);
		a.bind(doneTagged);
		storeV(ra, 0);
		addCold(() -> {
			a.bind(slow);
			if (c > 0 && inlineFpOff == 0) flushPins();
			addrV(0, rb);
			a.movI(false, 1, c, 0);
			callHelper(H_NEW_ARR);
			a.bLabel(doneTagged);
		});
	}

	// ---- Inline 4-way Polymorphic GET_PROP IC (Own + Obj Proto + Arr Proto + Str Proto!) ----
	function emitGetPropIC(ra:Int, rb:Int, icIdx:Int) {
		var ic = p.propIcs.add(icIdx * Val.PIC_SIZE);
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		var icEpoch = Mem.getI32(ic, Val.PIC_EPOCH);

		// Fast path for `.length` even if IC wasn't populated!
		if (nameKey == Rt.sLength && cnt == 0) {
			emitOp(0, IrOp.GET_LEN, ra, rb, 0);
			return;
		}

		// Speculative fast path for well-known Array/String methods even on cold OSR arms!
		if (cnt == 0 && (nameKey == Rt.sPush || nameKey == Rt.sPop || nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt)) {
			var isStrM = nameKey == Rt.sCharCodeAt || nameKey == Rt.sCharAt;
			var cachedFn = Rt.getProp(isStrM ? Rt.strProto : Rt.arrProto, nameKey);
			Gc.jitPinnedVals.push(cachedFn);
			var curEpoch = Heap.protoEpoch;
			var rObj = regOf(rb, 0);
			var slow = a.newLabel(), done = a.newLabel();
			checkTag(rObj, isStrM ? 3 : 5);
			a.bcond(Asm.NE, slow);
			if (!isStrM) {
				a.logicI(0, true, 16, rObj, -1, 0xFFFF);
				ldr64(17, 16, Val.ARR_PROPS);
				a.cbz(true, 17, slow, true); // non-null own props -> slow
				ldr64(17, 16, Val.ARR_PROTO);
				ldr64(16, R_HELP, H_CONST_ARR_PROTO * 8);
				a.cmpR(true, 17, 16); a.bcond(Asm.NE, slow);
			}
			ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
			a.ldst(true, 4, false, false, 17, 16, 0);
			if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
			else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
			a.bcond(Asm.NE, slow);
			movI64(0, cachedFn);
			a.bind(done);
			storeV(ra, 0);
			addCold(() -> {
				a.bind(slow);
				var propSlow = a.newLabel();
				emitDynGetProp(rb, ic, propSlow, done);
				a.bind(propSlow);
				loadV(0, rb);
				movPtr(1, ic);
				callHelper(H_GET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		if (Mem.getPtr(ic, Val.PIC_NAME) == Rt.sPrototype) {
			var rObj = regOf(rb, 0);
			var slow = a.newLabel(), done = a.newLabel();
			a.asrI(true, 16, rObj, 48);
			a.cmnI(true, 16, 6); // T_FN (-6)
			a.bcond(Asm.NE, slow);
			a.logicI(0, true, 16, rObj, -1, 0xFFFF); // Fn*
			ldr64(0, 16, Val.FN_CTOR_PROTO);
			a.cbz(true, 0, slow);
			movI64(17, Val.NULL());
			a.cmpR(true, 0, 17);
			a.bcond(Asm.EQ, slow);
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				a.bind(slow);
				loadV(0, rb);
				movPtr(1, ic);
				callHelper(H_GET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
			var hasObjWays = false;
			var arrVal:I64 = (0 : I64);
			var strVal:I64 = (0 : I64);
			var numVal:I64 = (0 : I64);
			var hasFnWays = false;
			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				if (sid > 0 || sid <= -100000000) hasObjWays = true;
				else if (sid == -5) arrVal = Mem.getI64(ic, off + 8);
				else if (sid == -3) strVal = Mem.getI64(ic, off + 8);
				else if (sid == -1) numVal = Mem.getI64(ic, off + 8);
				else if (sid == -6 || (sid <= -10000 && sid > -100000000) || (sid < -1000 && sid > -10000)) hasFnWays = true;
			}

			if (!hasObjWays && arrVal == (0 : I64) && strVal == (0 : I64) && numVal == (0 : I64) && !hasFnWays) {
				loadV(0, rb);
				movPtr(1, ic);
				callHelper(H_GET_PROP);
				checkExc();
				storeV(ra, 0);
				setKnownInt(ra, false);
				return;
			}
			var rObj = regOf(rb, 0);
			var slow = a.newLabel(), done = a.newLabel();
			a.asrI(true, 16, rObj, 48); // x16 = signed tag (-1=INT, -3=STR, -4=OBJ, -5=ARR, -6=FN)

			if (hasObjWays) {
				var notObj = a.newLabel();
				a.cmnI(true, 16, 4); // T_OBJ (-4)
				a.bcond(Asm.NE, (arrVal != (0 : I64) || strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) ? notObj : slow);
				a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
				a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID); // w17 = shapeId

				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var sid = Mem.getI32(ic, off);
					if (sid <= 0 && sid > -100000000) continue;
					var sl  = Mem.getI32(ic, off + 4);
					var nextWay = a.newLabel();
					if (sid <= -100000000) {
						// Marked prototype own-prop hit (OBJ_SHAPE_ID == 0, OBJ_OVERFLOW->SH_ID == rshId, protoEpoch == icEpoch)
						var rshId = -100000000 - sid;
						a.cbz(false, 17, nextWay, true); // cbnz w17, nextWay
						ldr64(1, 16, Val.OBJ_OVERFLOW);
						a.cbz(true, 1, nextWay);
						a.ldst(true, 4, false, false, 2, 1, Val.SH_ID);
						if (rshId < 4096) a.cmpI(false, 2, rshId);
						else { a.movI(false, 1, rshId, 0); a.cmpR(false, 2, 1); }
						a.bcond(Asm.NE, nextWay);
						ldr64(1, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 2, 1, 0);
						if (icEpoch < 4096) a.cmpI(false, 2, icEpoch);
						else { a.movI(false, 1, icEpoch, 0); a.cmpR(false, 2, 1); }
						a.bcond(Asm.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(0, pval);
						a.bLabel(done);
						a.bind(nextWay);
						continue;
					}
					if (sid < 4096) a.cmpI(false, 17, sid);
					else { a.movI(false, 1, sid, 0); a.cmpR(false, 17, 1); }
					a.bcond(Asm.NE, nextWay);
					if (sl >= 0) {
						if (sl < Val.OBJ_INLINE_N) {
							ldr64(0, 16, Val.OBJ_INLINE + sl * 8);
						} else {
							ldr64(16, 16, Val.OBJ_OVERFLOW);
							ldr64(0, 16, (sl - Val.OBJ_INLINE_N) * 8);
						}
					} else {
						// Prototype hit! Check Heap.protoEpoch == icEpoch (2 instrs!)
						ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 1, 16, 0);
						if (icEpoch < 4096) a.cmpI(false, 1, icEpoch);
						else { a.movI(false, 2, icEpoch, 0); a.cmpR(false, 1, 2); }
						a.bcond(Asm.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(0, pval);
					}
					a.bLabel(done);
					a.bind(nextWay);
				}
				a.bLabel(slow);
				if (arrVal != (0 : I64) || strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) a.bind(notObj);
			}

			if (arrVal != (0 : I64)) {
				var notArr = a.newLabel();
				a.cmnI(true, 16, 5); // T_ARR (-5)
				a.bcond(Asm.NE, (strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) ? notArr : slow);
				a.logicI(0, true, 16, rObj, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_FLAGS);
				a.cbz(false, 17, slow, true);
				ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
				a.ldst(true, 4, false, false, 17, 16, 0);
				if (icEpoch < 4096) a.cmpI(false, 17, icEpoch);
				else { a.movI(false, 16, icEpoch, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, slow);
				Gc.jitPinnedVals.push(arrVal);
				movI64(0, arrVal);
				a.bLabel(done);
				if (strVal != (0 : I64) || numVal != (0 : I64) || hasFnWays) a.bind(notArr);
			}

			if (strVal != (0 : I64)) {
				var notStr = a.newLabel();
				a.cmnI(true, 16, 3); // T_STR (-3)
				a.bcond(Asm.NE, (numVal != (0 : I64) || hasFnWays) ? notStr : slow);
				ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
				a.ldst(true, 4, false, false, 17, 16, 0);
				if (icEpoch < 4096) a.cmpI(false, 17, icEpoch);
				else { a.movI(false, 16, icEpoch, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, slow);
				Gc.jitPinnedVals.push(strVal);
				movI64(0, strVal);
				if (numVal != (0 : I64) || hasFnWays) { a.bLabel(done); a.bind(notStr); }
			}

			if (numVal != (0 : I64)) {
				var isNum = a.newLabel(), notNum = a.newLabel();
				a.cmpR(true, rObj, R_TINT); a.bcond(Asm.HS, isNum);
				a.cmpR(true, rObj, R_TMIN); a.bcond(Asm.HS, hasFnWays ? notNum : slow);
				a.bind(isNum);
				ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
				a.ldst(true, 4, false, false, 17, 16, 0);
				if (icEpoch < 4096) a.cmpI(false, 17, icEpoch);
				else { a.movI(false, 16, icEpoch, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, slow);
				Gc.jitPinnedVals.push(numVal);
				movI64(0, numVal);
				if (hasFnWays) { a.bLabel(done); a.bind(notNum); }
			}

			if (hasFnWays) {
				a.cmnI(true, 16, 6); // T_FN (-6)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Fn*
				ldr64(17, 16, Val.FN_PROPS); // x17 = FN_PROPS (Ptr or 0)
				for (k in 0...cnt) {
					var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
					var ws = Mem.getI32(ic, off);
					var sl = Mem.getI32(ic, off + 4);
					if (ws == -6 && sl >= 0) {
						var psid = Mem.getI64(ic, off + 8).toInt();
						var nextW = a.newLabel();
						a.cbz(true, 17, nextW);
						a.ldst(true, 4, false, false, 1, 17, Val.OBJ_SHAPE_ID);
						if (psid < 4096) a.cmpI(false, 1, psid);
						else { a.movI(false, 2, psid, 0); a.cmpR(false, 1, 2); }
						a.bcond(Asm.NE, nextW);
						if (sl < Val.OBJ_INLINE_N) {
							ldr64(0, 17, Val.OBJ_INLINE + sl * 8);
						} else {
							ldr64(1, 17, Val.OBJ_OVERFLOW);
							ldr64(0, 1, (sl - Val.OBJ_INLINE_N) * 8);
						}
						a.bLabel(done);
						a.bind(nextW);
					} else if (ws == -6 && sl == -1) {
						var nextW = a.newLabel();
						a.cbz(true, 17, nextW, true);
						ldr64(1, 16, Val.FN_PROTO);
						movI64(2, Val.NULL());
						a.cmpR(true, 1, 2);
						a.bcond(Asm.NE, nextW);
						ldr64(1, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 2, 1, 0);
						if (icEpoch < 4096) a.cmpI(false, 2, icEpoch);
						else { a.movI(false, 1, icEpoch, 0); a.cmpR(false, 2, 1); }
						a.bcond(Asm.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(0, pval);
						a.bLabel(done);
						a.bind(nextW);
					} else if (ws <= -10000 && ws > -100000000 && sl == -1) {
						var psid = -10000 - ws;
						var nextW = a.newLabel();
						a.cbz(true, 17, nextW);
						a.ldst(true, 4, false, false, 1, 17, Val.OBJ_SHAPE_ID);
						if (psid < 4096) a.cmpI(false, 1, psid);
						else { a.movI(false, 2, psid, 0); a.cmpR(false, 1, 2); }
						a.bcond(Asm.NE, nextW);
						ldr64(1, 16, Val.FN_PROTO);
						movI64(2, Val.NULL());
						a.cmpR(true, 1, 2);
						a.bcond(Asm.NE, nextW);
						ldr64(1, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 2, 1, 0);
						if (icEpoch < 4096) a.cmpI(false, 2, icEpoch);
						else { a.movI(false, 1, icEpoch, 0); a.cmpR(false, 2, 1); }
						a.bcond(Asm.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(0, pval);
						a.bLabel(done);
						a.bind(nextW);
					} else if (ws < -1000 && ws > -10000 && sl == -1) {
						var bpid = ws + 1000;
						var nextW = a.newLabel();
						a.ldst(true, 4, false, false, 1, 16, Val.FN_PROTO_ID);
						var negPid = -bpid;
						if (negPid < 4096) a.cmnI(false, 1, negPid);
						else { a.movI(false, 2, bpid, 0); a.cmpR(false, 1, 2); }
						a.bcond(Asm.NE, nextW);
						ldr64(1, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 2, 1, 0);
						if (icEpoch < 4096) a.cmpI(false, 2, icEpoch);
						else { a.movI(false, 1, icEpoch, 0); a.cmpR(false, 2, 1); }
						a.bcond(Asm.NE, slow);
						var pval = Mem.getI64(ic, off + 8);
						Gc.jitPinnedVals.push(pval);
						movI64(0, pval);
						a.bLabel(done);
						a.bind(nextW);
					}
				}
				a.bLabel(slow);
			}

			a.bind(done);
			storeV(ra, 0);

			addCold(() -> {
				a.bind(slow);
				if (cnt < Val.PIC_MAX_WAYS) {
					var realSlow = a.newLabel();
					emitDynGetProp(rb, ic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(0, rb);
				movPtr(1, ic);
				callHelper(H_GET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		// Cold site (cnt == 0, e.g. OSR or early-compiled branch): emit dynamic polymorphic IC loop!
		if (cnt == 0) {
			var slow = a.newLabel(), done = a.newLabel();
			emitDynGetProp(rb, ic, slow, done);
			a.bind(done);
			storeV(ra, 0);
			addCold(() -> {
				a.bind(slow);
				loadV(0, rb);
				movPtr(1, ic);
				callHelper(H_GET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		loadV(0, rb);
		movPtr(1, ic);
		callHelper(H_GET_PROP);
		checkExc();
		storeV(ra, 0);
	}

	// Dynamic runtime PropIC loop for GET_PROP (handles cold sites & newly-added/epoch-refreshed ways!)
	function emitDynGetProp(rb:Int, ic:Ptr, slow:Int, done:Int) {
		var rObj = regOf(rb, 0);
		var loop = a.newLabel(), hit = a.newLabel(), protoHit = a.newLabel(), ovfHit = a.newLabel();
		checkTag(rObj, 4); // T_OBJ (-4)
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
		a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
		a.cbz(false, 17, slow);
		movPtr(1, ic);
		a.ldst(true, 4, false, false, 3, 1, Val.PIC_COUNT); // w3 = cnt
		a.cbz(false, 3, slow);
		a.cmpI(false, 3, Val.PIC_MAX_WAYS);
		a.bcond(Asm.HI, slow);
		a.addSubI(0, true, 4, 1, Val.PIC_WAYS); // x4 = &ways[0]
		a.bind(loop);
		a.ldst(true, 4, false, false, 2, 4, 0); // way.shapeId
		a.cmpR(false, 17, 2);
		a.bcond(Asm.EQ, hit);
		a.addSubI(0, true, 4, 4, Val.PIC_WAY_SIZE);
		a.addSubI(3, false, 3, 3, 1); // subs w3, w3, #1
		a.bcond(Asm.NE, loop);
		a.bLabel(slow);
		a.bind(hit);
		a.ldst(true, 4, false, false, 2, 4, 4); // way.slot
		a.tbz(2, 31, protoHit, true); // < 0 -> proto/negative hit!
		a.cmpI(false, 2, Val.OBJ_INLINE_N);
		a.bcond(Asm.HS, ovfHit);
		a.addSubI(0, true, 16, 16, Val.OBJ_INLINE);
		a.ldstR(true, 8, false, true, 0, 16, 2, true, 6);
		a.bLabel(done);
		a.bind(ovfHit);
		ldr64(16, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 2, 2, Val.OBJ_INLINE_N);
		a.ldstR(true, 8, false, true, 0, 16, 2, true, 6);
		a.bLabel(done);
		a.bind(protoHit);
		ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
		a.ldst(true, 4, false, false, 3, 16, 0);
		a.ldst(true, 4, false, false, 5, 1, Val.PIC_EPOCH);
		a.cmpR(false, 3, 5);
		a.bcond(Asm.NE, slow);
		ldr64(0, 4, 8);
		a.bLabel(done);
	}

	// Dynamic runtime PropIC loop for SET_PROP (handles cold sites & newly-added ways, own + inline shape transitions!)
	function emitDynSetProp(ra:Int, rb:Int, ic:Ptr, slow:Int, done:Int) {
		var rObj = regOf(ra, 0);
		var rVal = regOf(rb, 1);
		var loop = a.newLabel(), hit = a.newLabel(), ovfWrite = a.newLabel(), noTrans = a.newLabel();
		checkTag(rObj, 4); // T_OBJ (-4)
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
		a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
		a.cbz(false, 17, slow);
		movPtr(2, ic);
		a.ldst(true, 4, false, false, 3, 2, Val.PIC_COUNT);
		a.cbz(false, 3, slow);
		a.cmpI(false, 3, Val.PIC_MAX_WAYS);
		a.bcond(Asm.HI, slow);
		a.addSubI(0, true, 4, 2, Val.PIC_WAYS); // x4 = &ways[0]
		a.bind(loop);
		a.ldst(true, 4, false, false, 5, 4, 0); // way.shapeId
		a.cmpR(false, 17, 5);
		a.bcond(Asm.EQ, hit);
		a.addSubI(0, true, 4, 4, Val.PIC_WAY_SIZE);
		a.addSubI(3, false, 3, 3, 1);
		a.bcond(Asm.NE, loop);
		a.bLabel(slow);
		a.bind(hit);
		a.ldst(true, 4, false, false, 5, 4, 4); // w5 = slot
		a.tbz(5, 31, slow, true); // slot < 0 -> slow
		ldr64(6, 4, 8); // x6 = dstSh (0 if overwrite)
		a.cmpI(false, 5, Val.OBJ_INLINE_N);
		a.bcond(Asm.HS, ovfWrite);
		// Inline slot write (+ optional shape transition!)
		a.addSubI(0, true, 7, 16, Val.OBJ_INLINE);
		a.ldstR(false, 8, false, true, rVal, 7, 5, true, 6);
		a.cbz(true, 6, done);
		str64(6, 16, Val.OBJ_SHAPE);
		a.ldst(true, 4, false, false, 7, 6, Val.SH_ID);
		a.ldst(false, 4, false, false, 7, 16, Val.OBJ_SHAPE_ID);
		a.bLabel(done);
		a.bind(ovfWrite);
		// Overflow overwrite only (transition needs overflow growth -> slow)
		a.cbz(true, 6, slow, true);
		ldr64(7, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 5, 5, Val.OBJ_INLINE_N);
		a.ldstR(false, 8, false, true, rVal, 7, 5, true, 6);
		a.bLabel(done);
	}

	// ---- Inline 4-way Polymorphic SET_PROP / DEF_PROP IC (+ Arr.length truncate!) ----
	function emitSetPropIC(ra:Int, rb:Int, icIdx:Int) {
		var ic = p.propIcs.add(icIdx * Val.PIC_SIZE);
		var nameKey = Mem.getPtr(ic, Val.PIC_NAME);
		// Fast path for `arr.length = newLen` (shrinking array, e.g. `stack.length = base` in bytecode_vm!)
		if (nameKey == Rt.sLength) {
			var rObj = regOf(ra, 0);
			var rVal = regOf(rb, 1);
			var slow = a.newLabel(), done = a.newLabel();
			checkTag(rObj, 5); // T_ARR (-5)
			a.bcond(Asm.NE, slow);
			a.cmpR(true, rVal, R_TINT);
			a.bcond(Asm.LO, slow);
			a.logicI(0, true, 16, rObj, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
			a.cmpI(false, 17, Val.ELEM_U8); a.bcond(Asm.HS, slow);
			a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
			a.cmpR(false, rVal, 17); a.bcond(Asm.HI, slow); // unsigned > curLen (covers < 0 or growing) -> slow
			a.ldst(false, 4, false, false, rVal, 16, Val.ARR_LEN);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				loadV(0, ra); movPtr(1, ic); loadV(2, rb);
				callHelper(H_SET_PROP); checkExc();
				a.bLabel(done);
			});
			return;
		}
		var cnt = Mem.getI32(ic, Val.PIC_COUNT);
		if (cnt > 0 && cnt <= Val.PIC_MAX_WAYS) {
			var rObj = regOf(ra, 0);
			var rVal = regOf(rb, 1);
			var slow = a.newLabel(), done = a.newLabel();
			checkTag(rObj, 4); // T_OBJ (-4)
			a.bcond(Asm.NE, slow);
			a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);

			for (k in 0...cnt) {
				var off = Val.PIC_WAYS + k * Val.PIC_WAY_SIZE;
				var sid = Mem.getI32(ic, off);
				var sl  = Mem.getI32(ic, off + 4);
				var dstSh = Ptr.ofI64(Mem.getI64(ic, off + 8));
				if (sl < 0) continue;
				// Inline overwrite for any slot; inline shape transition for inline slots (<4)
				if (!dstSh.isNull() && sl >= Val.OBJ_INLINE_N) continue;
				var nextWay = a.newLabel();
				if (sid < 4096) a.cmpI(false, 17, sid);
				else { a.movI(false, 2, sid, 0); a.cmpR(false, 17, 2); }
				a.bcond(Asm.NE, nextWay);
				if (sl < Val.OBJ_INLINE_N) {
					str64(rVal, 16, Val.OBJ_INLINE + sl * 8);
				} else {
					ldr64(2, 16, Val.OBJ_OVERFLOW);
					str64(rVal, 2, (sl - Val.OBJ_INLINE_N) * 8);
				}
				if (!dstSh.isNull()) {
					movPtr(2, dstSh);
					str64(2, 16, Val.OBJ_SHAPE);
					var dsid = Mem.getI32(dstSh, Val.SH_ID);
					a.movI(false, 2, dsid, 0);
					a.ldst(false, 4, false, false, 2, 16, Val.OBJ_SHAPE_ID);
				}
				a.bLabel(done);
				a.bind(nextWay);
			}
			a.bLabel(slow);
			a.bind(done);

			addCold(() -> {
				a.bind(slow);
				if (cnt < Val.PIC_MAX_WAYS) {
					var realSlow = a.newLabel();
					emitDynSetProp(ra, rb, ic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(0, ra);
				movPtr(1, ic);
				loadV(2, rb);
				callHelper(H_SET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		if (cnt == 0) {
			var slow = a.newLabel(), done = a.newLabel();
			emitDynSetProp(ra, rb, ic, slow, done);
			a.bind(done);
			addCold(() -> {
				a.bind(slow);
				loadV(0, ra);
				movPtr(1, ic);
				loadV(2, rb);
				callHelper(H_SET_PROP);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		loadV(0, ra);
		movPtr(1, ic);
		loadV(2, rb);
		callHelper(H_SET_PROP);
		checkExc();
	}

	// ---- Inline Packed-Array GET_ELEM ----
	function emitGetElemIC(ra:Int, rb:Int, rk:Int, eicIdx:Int) {
		var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var kIdx = isKnownInt(rk);

		// Ultra-fast loop-carried hot array path (x14=Arr*, x8=data*, w9=len -> ZERO header loads!)
		if (inlineFpOff == 0 && hotArrVreg >= 0 && rb == hotArrVreg && (kinds & Val.EIC_BIT_OBJ) == 0) {
			var rIdx = regOf(rk, 1);
			var retry = a.newLabel(), refresh = a.newLabel(), fallback = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
			a.bind(retry);
			a.cbz(true, 14, refresh);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow); }
			a.cmpR(false, rIdx, 9); a.bcond(Asm.HS, slow);
			if (hotArrKind == Val.ELEM_INT) {
				a.ldstR(true, 4, false, false, 0, 8, rIdx, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
			} else {
				a.ldstR(true, 8, false, true, 0, 8, rIdx, true, 6);
			}
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				emitHotArrRefresh(refresh, retry, fallback);
				// Inline fallback for kind transitions (e.g. BinaryHeap INT -> DBL!) before C-callback!
				a.bind(fallback);
				loadV(0, rb); loadV(1, rk);
				checkTag(0, 5); a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.pair(true, 17, 16, 16, Val.ARR_KIND, 0);
				var fDbl = a.newLabel(), fVal = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, fDbl);
				a.ldstR(true, 4, false, false, 0, 16, 1, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bLabel(done);
				a.bind(fDbl);
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, fVal);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(fVal);
				var fHoley1 = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.NE, fHoley1);
				// Record ELEM_VAL in eic->seenKinds so call-entry/recompile knows this array became ELEM_VAL!
				movPtr(2, eic);
				a.ldst(true, 4, false, false, 3, 2, Val.EIC_KINDS);
				a.movI(false, 4, 1 << Val.ELEM_VAL, 0);
				a.logicR(1, false, 3, 3, 4);
				a.ldst(false, 4, false, false, 3, 2, Val.EIC_KINDS);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(fHoley1);
				a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				movI64(17, Val.HOLE());
				a.cmpR(true, 0, 17); a.bcond(Asm.EQ, slow);
				a.bLabel(done);
				a.bind(slow);
				loadV(0, rb); loadV(1, rk); movPtr(2, eic);
				callHelper(H_GET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}

		// Second loop-carried READ-ONLY array path (callee-saved roDataReg=data*, roLenReg=len -> 1 single load!)
		if (inlineFpOff == 0 && roArrVreg >= 0 && rb == roArrVreg && (kinds & Val.EIC_BIT_OBJ) == 0) {
			var rIdx = regOf(rk, 1);
			var retry = a.newLabel(), refresh = a.newLabel(), fallback = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
			a.bind(retry);
			a.cbz(true, roDataReg, refresh);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow); }
			a.cmpR(false, rIdx, roLenReg); a.bcond(Asm.HS, slow);
			if (roArrKind == Val.ELEM_INT) {
				a.ldstR(true, 4, false, false, 0, roDataReg, rIdx, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
			} else {
				a.ldstR(true, 8, false, true, 0, roDataReg, rIdx, true, 6);
			}
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				emitRoArrRefresh(refresh, retry, fallback);
				a.bind(fallback);
				loadV(0, rb); loadV(1, rk);
				checkTag(0, 5); a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.pair(true, 17, 16, 16, Val.ARR_KIND, 0);
				var fDbl = a.newLabel(), fVal = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, fDbl);
				a.ldstR(true, 4, false, false, 0, 16, 1, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bLabel(done);
				a.bind(fDbl);
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, fVal);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(fVal);
				var fHoley2 = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.NE, fHoley2);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(fHoley2);
				a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, 1, true, 6);
				movI64(17, Val.HOLE());
				a.cmpR(true, 0, 17); a.bcond(Asm.EQ, slow);
				a.bLabel(done);
				a.bind(slow);
				loadV(0, rb); loadV(1, rk); movPtr(2, eic);
				callHelper(H_GET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}

		var rArr = regOf(rb, 0);
		var rIdx = regOf(rk, 1);
		var slow = a.newLabel(), done = a.newLabel();

		// String indexing fast path when seenKinds has string bit (13)
		if (kinds == Val.EIC_BIT_STR) {
			checkTag(rArr, 3); // T_STR (-3)
			a.bcond(Asm.NE, slow);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow); }
			a.logicI(0, true, 16, rArr, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
			a.tbz(17, 1, slow, true);
			a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
			a.cmpR(false, rIdx, 17); a.bcond(Asm.HS, slow);
			a.addSubI(0, true, 16, 16, Val.STR_DATA);
			a.ldstR(true, 1, false, false, 0, 16, rIdx, false, 6); // ldrb w0, [x16, wIdx, sxtw]
			a.cmpI(false, 0, 128); a.bcond(Asm.HS, slow);
			ldr64(16, R_HELP, H_CONST_ASCII1 * 8);
			a.ldstR(true, 8, false, true, 0, 16, 0, true, 3);
			movI64(16, Val.TAG_STR());
			a.logicR(1, true, 0, 0, 16);
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				a.bind(slow);
				loadV(0, rb); loadV(1, rk); movPtr(2, eic);
				callHelper(H_GET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}

		// Array fast path (handles ELEM_INT, ELEM_DBL, ELEM_VAL, ELEM_HOLEY, ELEM_U8, ELEM_I32, ELEM_F64!)
		if ((kinds & Val.EIC_BIT_OBJ) == 0) {
			var idxDbl = -1, idxOk = -1;
			checkTag(rArr, 5); // T_ARR (-5)
			a.bcond(Asm.NE, slow);
			if (isKnownF64(rk)) {
				var dIdx = getKnownF64Reg(rk, Asm.D0, -1);
				a.fcvtzs(false, 1, dIdx);
				a.scvtf(false, Asm.D0 + 1, 1);
				a.fcmp(dIdx, Asm.D0 + 1);
				a.bcond(Asm.NE, slow);
				rIdx = 1;
				kIdx = true;
			} else if (!kIdx) {
				if (rIdx == 1) {
					idxDbl = a.newLabel(); idxOk = a.newLabel();
					a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, idxDbl);
					a.bind(idxOk);
				} else {
					a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow);
				}
			}
			a.logicI(0, true, 16, rArr, -1, 0xFFFF); // x16 = Arr*
			a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
			a.cmpR(false, rIdx, 17); a.bcond(Asm.HS, slow); // unsigned bounds check!
			// Load ARR_KIND|FLAGS (x17) and ARR_DATA (x16) in ONE ldp instruction!
			a.pair(true, 17, 16, 16, Val.ARR_KIND, 0);

			// Monomorphic single-kind fast path (+ ELEM_INT -> ELEM_DBL / ELEM_VAL -> ELEM_HOLEY!) or ordered multi-kind fallback
			if (kinds == (1 << Val.ELEM_INT)) {
				var tryDbl = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
				a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bLabel(done);
				a.bind(tryDbl);
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
			} else if (kinds == (1 << Val.ELEM_VAL)) {
				var tryHoley = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.NE, tryHoley);
				a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
				a.bLabel(done);
				a.bind(tryHoley);
				a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
				movI64(17, Val.HOLE());
				a.cmpR(true, 0, 17); a.bcond(Asm.EQ, slow);
			} else if (kinds == (1 << Val.ELEM_DBL)) {
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
			} else if (kinds == (1 << Val.ELEM_HOLEY_DBL)) {
				a.cmpI(false, 17, Val.ELEM_HOLEY_DBL); a.bcond(Asm.NE, slow);
				a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
			} else if (kinds == (1 << Val.ELEM_F64) || kinds == (1 << Val.ELEM_I32) || kinds == (1 << Val.ELEM_U8)) {
				var preferKind = kinds == (1 << Val.ELEM_F64) ? Val.ELEM_F64 : (kinds == (1 << Val.ELEM_I32) ? Val.ELEM_I32 : Val.ELEM_U8);
				a.cmpI(false, 17, preferKind); a.bcond(Asm.NE, slow);
				if (preferKind == Val.ELEM_F64) a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
				else if (preferKind == Val.ELEM_I32) { a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6); a.logicR(1, true, 0, 0, R_TINT); }
				else { a.ldstR(true, 1, false, false, 0, 16, rIdx, false, 6); a.logicR(1, true, 0, 0, R_TINT); }
			} else {
				// Record observed kind into eic->kinds when site was cold at compile time so tier-2 IrOpt specializes it!
				if (kinds == 0) {
					movPtr(3, eic);
					a.movI(false, 4, 1, 0);
					a.dp2(2, false, 4, 4, 17); // w4 = 1 << kind (lslv)
					a.ldst(true, 4, false, false, 5, 3, Val.EIC_KINDS);
					a.logicR(1, false, 5, 5, 4);
					a.ldst(false, 4, false, false, 5, 3, Val.EIC_KINDS);
				}
				var preferKind = if ((kinds & (1 << Val.ELEM_INT)) != 0 && (kinds & ~((1 << Val.ELEM_INT) | (1 << Val.ELEM_I32))) == 0) Val.ELEM_INT
					else if ((kinds & (1 << Val.ELEM_DBL)) != 0 && (kinds & ~(1 << Val.ELEM_DBL)) == 0) Val.ELEM_DBL
					else if ((kinds & (1 << Val.ELEM_VAL)) != 0 && (kinds & ~(1 << Val.ELEM_VAL)) == 0) Val.ELEM_VAL
					else if ((kinds & (1 << Val.ELEM_HOLEY)) != 0 && (kinds & ~(1 << Val.ELEM_HOLEY)) == 0) Val.ELEM_HOLEY
					else if ((kinds & (1 << Val.ELEM_HOLEY_DBL)) != 0 && (kinds & ~(1 << Val.ELEM_HOLEY_DBL)) == 0) Val.ELEM_HOLEY_DBL
					else -1;
				var order = switch preferKind {
					case Val.ELEM_DBL:   [Val.ELEM_DBL, Val.ELEM_INT, Val.ELEM_VAL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL];
					case Val.ELEM_VAL:   [Val.ELEM_VAL, Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL];
					case Val.ELEM_HOLEY: [Val.ELEM_HOLEY, Val.ELEM_HOLEY_DBL, Val.ELEM_VAL, Val.ELEM_DBL, Val.ELEM_INT];
					case Val.ELEM_HOLEY_DBL: [Val.ELEM_HOLEY_DBL, Val.ELEM_HOLEY, Val.ELEM_DBL, Val.ELEM_VAL, Val.ELEM_INT];
					case _:              [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_F64, Val.ELEM_VAL, Val.ELEM_HOLEY];
				};
				for (ki in 0...order.length) {
					var k = order[ki];
					var nxt = ki + 1 < order.length ? a.newLabel() : slow;
					a.cmpI(false, 17, k); a.bcond(Asm.NE, nxt);
					if (k == Val.ELEM_INT) {
						a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6);
						a.logicR(1, true, 0, 0, R_TINT);
					} else if (k == Val.ELEM_DBL || k == Val.ELEM_F64 || k == Val.ELEM_VAL) {
						a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
					} else {
						a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
						movI64(17, Val.HOLE());
						a.cmpR(true, 0, 17);
						movI64(17, Val.UNDEF());
						a.csel(true, 0, 17, 0, Asm.EQ);
					}
					if (ki + 1 < order.length) { a.bLabel(done); a.bind(nxt); }
				}
			}
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				if (idxDbl >= 0) {
					a.bind(idxDbl);
					a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, 1);
					a.fcvtzs(false, 1, Asm.D0);
					a.scvtf(false, Asm.D0 + 1, 1);
					a.fcmp(Asm.D0, Asm.D0 + 1);
					a.bcond(Asm.NE, slow);
					a.bLabel(idxOk);
				}
				a.bind(slow);
				if (kinds == 0) {
					var realSlow = a.newLabel();
					emitDynKeyedGetElem(rb, rk, eic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(0, rb); loadV(1, rk); movPtr(2, eic);
				callHelper(H_GET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}

		// Keyed-object ElemIC fast path (`obj[strKey]` when bit 12 seen!)
		if ((kinds & Val.EIC_BIT_OBJ) != 0) {
			var slow2 = a.newLabel(), done2 = a.newLabel();
			emitDynKeyedGetElem(rb, rk, eic, slow2, done2);
			a.bind(done2);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				a.bind(slow2);
				loadV(0, rb); loadV(1, rk); movPtr(2, eic);
				callHelper(H_GET_ELEM); checkExc();
				a.bLabel(done2);
			});
			return;
		}

		loadV(0, rb); loadV(1, rk); movPtr(2, eic);
		callHelper(H_GET_ELEM); checkExc(); storeV(ra, 0);
		setKnownInt(ra, false);
	}

	// Dynamic 6-way keyed-object GET_ELEM IC: matches (obj.shapeId, key Str*) -> inline/overflow slot!
	function emitDynKeyedGetElem(rb:Int, rk:Int, eic:Ptr, slow:Int, done:Int) {
		var rObj = regOf(rb, 0);
		var rKey = regOf(rk, 1);
		var loop = a.newLabel(), hit = a.newLabel(), nextW = a.newLabel(), ovfHit = a.newLabel();
		var dictPath = a.newLabel(), dictProbe = a.newLabel(), dictHit = a.newLabel(), dictNext = a.newLabel(), cmpLoop = a.newLabel();
		checkTag(rObj, 4); a.bcond(Asm.NE, slow); // T_OBJ (-4)
		checkTag(rKey, 3); a.bcond(Asm.NE, slow); // T_STR (-3)
		a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
		a.logicI(0, true, 2, rKey, -1, 0xFFFF); // x2 = Str*
		a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
		a.cbz(false, 17, dictPath);
		movPtr(3, eic);
		a.ldst(true, 4, false, false, 4, 3, Val.EIC_OCOUNT);
		a.cbz(false, 4, slow);
		a.cmpI(false, 4, Val.EIC_MAX_WAYS); a.bcond(Asm.HI, slow);
		a.addSubI(0, true, 5, 3, Val.EIC_WAYS); // x5 = &ways[0]
		a.bind(loop);
		a.ldst(true, 4, false, false, 6, 5, 0); // way.shapeId
		a.cmpR(false, 17, 6); a.bcond(Asm.NE, nextW);
		ldr64(7, 5, 8); // way.keyPtr
		a.cmpR(true, 2, 7); a.bcond(Asm.EQ, hit);
		a.bind(nextW);
		a.addSubI(0, true, 5, 5, Val.EIC_WAY_SIZE);
		a.addSubI(3, false, 4, 4, 1);
		a.bcond(Asm.NE, loop);
		a.bLabel(slow);
		a.bind(hit);
		a.ldst(true, 4, false, false, 6, 5, 4); // w6 = slot
		a.cmpI(false, 6, Val.OBJ_INLINE_N); a.bcond(Asm.HS, ovfHit);
		a.addSubI(0, true, 16, 16, Val.OBJ_INLINE);
		a.ldstR(true, 8, false, true, 0, 16, 6, true, 6);
		a.bLabel(done);
		a.bind(ovfHit);
		ldr64(16, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 6, 6, Val.OBJ_INLINE_N);
		a.ldstR(true, 8, false, true, 0, 16, 6, true, 6);
		a.bLabel(done);
		// Inline Dict-mode linear probe fast path (x16=Obj*, x2=Str*, x0/x1/x3..x7/x15/x17 scratch)
		a.bind(dictPath);
		a.ldst(true, 4, false, false, 3, 2, Val.STR_HASH);
		a.cbz(false, 3, slow);
		a.ldst(true, 4, false, false, 4, 2, Val.STR_FLAGS);
		a.tbz(4, 1, slow, true); // UTF-16 -> slow
		ldr64(4, 16, Val.OBJ_SHAPE); // x4 = Dict*
		a.ldst(true, 4, false, false, 5, 4, Val.DICT_MASK);
		ldr64(6, 4, Val.DICT_ENTRIES);
		a.logicR(0, false, 7, 3, 5); // w7 = idx = h & mask (zero-extended into x7)
		a.bind(dictProbe);
		a.addSubR(0, true, 17, 6, 7, 0, 4); // x17 = &entries[idx]
		ldr64(15, 17, 0); // x15 = entry.key
		a.cbz(true, 15, slow); // empty -> miss (slow checks objProto)
		a.cmpR(true, 15, 2); a.bcond(Asm.EQ, dictHit);
		a.cmpI(true, 15, 1); a.bcond(Asm.EQ, dictNext); // tombstone
		a.ldst(true, 4, false, false, 4, 15, Val.STR_HASH);
		a.cmpR(false, 4, 3); a.bcond(Asm.NE, dictNext);
		a.ldst(true, 4, false, false, 4, 15, Val.STR_FLAGS);
		a.tbz(4, 1, dictNext, true);
		a.ldst(true, 4, false, false, 4, 15, Val.STR_LEN);
		a.ldst(true, 4, false, false, 0, 2, Val.STR_LEN);
		a.cmpR(false, 4, 0); a.bcond(Asm.NE, dictNext);
		a.cbz(false, 4, dictHit);
		a.addSubI(0, true, 15, 15, Val.STR_DATA);
		a.addSubI(0, true, 16, 2, Val.STR_DATA);
		a.bind(cmpLoop);
		a.addSubI(2, false, 4, 4, 1);
		a.ldstR(true, 1, false, false, 0, 15, 4, false, 3);
		a.ldstR(true, 1, false, false, 1, 16, 4, false, 3);
		a.cmpR(false, 0, 1); a.bcond(Asm.NE, dictNext);
		a.cbz(false, 4, cmpLoop, true);
		a.bind(dictHit);
		ldr64(0, 17, 8);
		a.bLabel(done);
		a.bind(dictNext);
		a.addSubI(0, false, 7, 7, 1);
		a.logicR(0, false, 7, 7, 5);
		a.bLabel(dictProbe);
	}

	// Dynamic 6-way keyed-object SET_ELEM IC: matches (obj.shapeId, key Str*) -> own slot + inline shape transition!
	function emitDynKeyedSetElem(ra:Int, rb:Int, rv:Int, eic:Ptr, slow:Int, done:Int) {
		var rObj = regOf(ra, 0);
		var rKey = regOf(rb, 1);
		var rVal = regOf(rv, 2);
		var loop = a.newLabel(), hit = a.newLabel(), nextW = a.newLabel(), ovfWrite = a.newLabel();
		var dictPath = a.newLabel(), dictProbe = a.newLabel(), dictHit = a.newLabel(), dictNext = a.newLabel(), cmpLoop = a.newLabel();
		checkTag(rObj, 4); a.bcond(Asm.NE, slow); // T_OBJ (-4)
		checkTag(rKey, 3); a.bcond(Asm.NE, slow); // T_STR (-3)
		a.logicI(0, true, 16, rObj, -1, 0xFFFF); // x16 = Obj*
		a.logicI(0, true, 3, rKey, -1, 0xFFFF); // x3 = Str*
		a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
		a.cbz(false, 17, dictPath);
		movPtr(4, eic);
		a.ldst(true, 4, false, false, 5, 4, Val.EIC_OCOUNT);
		a.cbz(false, 5, slow);
		a.cmpI(false, 5, Val.EIC_MAX_WAYS); a.bcond(Asm.HI, slow);
		a.addSubI(0, true, 6, 4, Val.EIC_WAYS); // x6 = &ways[0]
		a.bind(loop);
		a.ldst(true, 4, false, false, 7, 6, 0); // way.shapeId
		a.cmpR(false, 17, 7); a.bcond(Asm.NE, nextW);
		ldr64(15, 6, 8); // way.keyPtr
		a.cmpR(true, 3, 15); a.bcond(Asm.EQ, hit);
		a.bind(nextW);
		a.addSubI(0, true, 6, 6, Val.EIC_WAY_SIZE);
		a.addSubI(3, false, 5, 5, 1);
		a.bcond(Asm.NE, loop);
		a.bLabel(slow);
		a.bind(hit);
		a.ldst(true, 4, false, false, 7, 6, 4); // w7 = slot
		ldr64(15, 6, 16); // x15 = dstSh (0 if overwrite)
		a.cmpI(false, 7, Val.OBJ_INLINE_N); a.bcond(Asm.HS, ovfWrite);
		a.addSubI(0, true, 4, 16, Val.OBJ_INLINE);
		a.ldstR(false, 8, false, true, rVal, 4, 7, true, 6);
		a.cbz(true, 15, done);
		str64(15, 16, Val.OBJ_SHAPE);
		a.ldst(true, 4, false, false, 4, 15, Val.SH_ID);
		a.ldst(false, 4, false, false, 4, 16, Val.OBJ_SHAPE_ID);
		a.bLabel(done);
		a.bind(ovfWrite);
		a.cbz(true, 15, slow, true);
		ldr64(4, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 7, 7, Val.OBJ_INLINE_N);
		a.ldstR(false, 8, false, true, rVal, 4, 7, true, 6);
		a.bLabel(done);
		// Inline Dict-mode overwrite fast path (x16=Obj*, x3=Str*, rVal untouched!)
		a.bind(dictPath);
		a.ldst(true, 4, false, false, 4, 16, Val.OBJ_CAP);
		a.tbz(4, 30, slow, true); // proto object -> slow (needs Heap.bumpEpoch)
		a.ldst(true, 4, false, false, 4, 3, Val.STR_HASH);
		a.cbz(false, 4, slow);
		a.ldst(true, 4, false, false, 5, 3, Val.STR_FLAGS);
		a.tbz(5, 1, slow, true); // UTF-16 -> slow
		ldr64(5, 16, Val.OBJ_SHAPE); // x5 = Dict*
		a.ldst(true, 4, false, false, 6, 5, Val.DICT_MASK);
		ldr64(7, 5, Val.DICT_ENTRIES);
		a.logicR(0, false, 1, 4, 6); // w1 = idx = h & mask (x1 free!)
		a.bind(dictProbe);
		a.addSubR(0, true, 17, 7, 1, 0, 4); // x17 = &entries[idx]
		ldr64(15, 17, 0); // x15 = entry.key
		a.cbz(true, 15, slow); // empty -> insert in slow
		a.cmpR(true, 15, 3); a.bcond(Asm.EQ, dictHit);
		a.cmpI(true, 15, 1); a.bcond(Asm.EQ, dictNext); // tombstone
		a.ldst(true, 4, false, false, 0, 15, Val.STR_HASH);
		a.cmpR(false, 0, 4); a.bcond(Asm.NE, dictNext);
		a.ldst(true, 4, false, false, 0, 15, Val.STR_FLAGS);
		a.tbz(0, 1, dictNext, true);
		a.ldst(true, 4, false, false, 5, 15, Val.STR_LEN);
		a.ldst(true, 4, false, false, 0, 3, Val.STR_LEN);
		a.cmpR(false, 5, 0); a.bcond(Asm.NE, dictNext);
		a.cbz(false, 5, dictHit);
		a.addSubI(0, true, 15, 15, Val.STR_DATA);
		a.addSubI(0, true, 16, 3, Val.STR_DATA);
		a.bind(cmpLoop);
		a.addSubI(2, false, 5, 5, 1);
		a.ldstR(true, 1, false, false, 0, 15, 5, false, 3);
		a.ldstR(true, 1, false, false, 17, 16, 5, false, 3);
		a.cmpR(false, 0, 17); a.bcond(Asm.NE, dictNext);
		a.cbz(false, 5, cmpLoop, true);
		a.bind(dictHit);
		a.addSubR(0, true, 17, 7, 1, 0, 4);
		str64(rVal, 17, 8);
		a.bLabel(done);
		a.bind(dictNext);
		a.addSubI(0, false, 1, 1, 1);
		a.logicR(0, false, 1, 1, 6);
		a.bLabel(dictProbe);
	}

	// ---- Inline Packed-Array SET_ELEM ----
	function emitSetElemIC(ra:Int, rb:Int, rv:Int, eicIdx:Int) {
		var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		if (inlineFpOff == 0 && hotArrVreg >= 0 && ra == hotArrVreg && (kinds & Val.EIC_BIT_OBJ) == 0) {
			var kIdx = isKnownInt(rb), kVal = isKnownInt(rv);
			var rIdx = regOf(rb, 1);
			var rVal = regOf(rv, 2);
			var retry = a.newLabel(), refresh = a.newLabel(), fallback = a.newLabel(), slow = a.newLabel(), done = a.newLabel();
			a.bind(retry);
			a.cbz(true, 14, refresh);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow); }
			a.cmpR(false, rIdx, 9); a.bcond(Asm.HS, slow);
			if (hotArrKind == Val.ELEM_VAL) {
				a.ldstR(false, 8, false, true, rVal, 8, rIdx, true, 6);
			} else if (hotArrKind == Val.ELEM_INT) {
				if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow); }
				a.ldstR(false, 4, false, false, rVal, 8, rIdx, true, 6);
			} else {
				if (kVal) {
					a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
				} else {
					var vIsInt = a.newLabel(), doSt = a.newLabel();
					a.cmpR(true, rVal, R_TINT); a.bcond(Asm.HS, vIsInt);
					a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, slow);
					a.movR(true, 3, rVal); a.bLabel(doSt);
					a.bind(vIsInt); a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
					a.bind(doSt);
				}
				a.ldstR(false, 8, false, true, 3, 8, rIdx, true, 6);
			}
			a.bind(done);
			addCold(() -> {
				emitHotArrRefresh(refresh, retry, fallback);
				a.bind(fallback);
				loadV(0, ra); loadV(1, rb); loadV(2, rv);
				checkTag(0, 5); a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.pair(true, 17, 16, 16, Val.ARR_KIND, 0);
				var fDbl = a.newLabel(), fVal = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, fVal);
				var vI = a.newLabel(), dSt = a.newLabel();
				a.cmpR(true, 2, R_TINT); a.bcond(Asm.HS, vI);
				a.cmpR(true, 2, R_TMIN); a.bcond(Asm.HS, slow);
				a.movR(true, 3, 2); a.bLabel(dSt);
				a.bind(vI); a.scvtf(false, Asm.D0, 2); a.fmovToGpr(3, Asm.D0);
				a.bind(dSt);
				a.ldstR(false, 8, false, true, 3, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(fVal);
				a.cmpI(false, 17, Val.ELEM_VAL);
				var doStVal = a.newLabel();
				a.bcond(Asm.EQ, doStVal);
				a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, slow);
				a.bind(doStVal);
				a.ldstR(false, 8, false, true, 2, 16, 1, true, 6);
				a.bLabel(done);
				a.bind(slow);
				loadV(0, ra); loadV(1, rb); loadV(2, rv); movPtr(3, eic);
				callHelper(H_SET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}
		if ((kinds & Val.EIC_BIT_OBJ) == 0) {
			var kIdx = isKnownInt(rb), kVal = isKnownInt(rv);
			var rArr = regOf(ra, 0);
			var rIdx = isKnownF64(rb) ? 1 : regOf(rb, 1);
			var rVal = regOf(rv, 2);
			var slow = a.newLabel(), done = a.newLabel();
			var idxDbl = -1, idxOk = -1;
			checkTag(rArr, 5); // T_ARR (-5)
			a.bcond(Asm.NE, slow);
			if (isKnownF64(rb)) {
				var dIdx = getKnownF64Reg(rb, Asm.D0, -1);
				a.fcvtzs(false, 1, dIdx);
				a.scvtf(false, Asm.D0 + 1, 1);
				a.fcmp(dIdx, Asm.D0 + 1);
				a.bcond(Asm.NE, slow);
				rIdx = 1;
				kIdx = true;
			} else if (!kIdx) {
				if (rIdx == 1) {
					idxDbl = a.newLabel(); idxOk = a.newLabel();
					a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, idxDbl);
					a.bind(idxOk);
				} else {
					a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow);
				}
			}
			a.logicI(0, true, 16, rArr, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.ARR_LEN);
			a.cmpR(false, rIdx, 17); a.bcond(Asm.HS, slow);
			a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
			ldr64(16, 16, Val.ARR_DATA);

			var preferKind = if (kinds == (1 << Val.ELEM_INT)) Val.ELEM_INT
				else if (kinds == (1 << Val.ELEM_DBL)) Val.ELEM_DBL
				else if (kinds == (1 << Val.ELEM_VAL)) Val.ELEM_VAL
				else if (kinds == (1 << Val.ELEM_HOLEY)) Val.ELEM_HOLEY
				else if (kinds == (1 << Val.ELEM_HOLEY_DBL)) Val.ELEM_HOLEY_DBL
				else if (kinds == (1 << Val.ELEM_F64)) Val.ELEM_F64
				else if (kinds == (1 << Val.ELEM_I32)) Val.ELEM_I32
				else if (kinds == (1 << Val.ELEM_U8))  Val.ELEM_U8
				else -1;

			if (preferKind == Val.ELEM_F64 || preferKind == Val.ELEM_HOLEY_DBL || preferKind == Val.ELEM_I32 || preferKind == Val.ELEM_U8) {
				a.cmpI(false, 17, preferKind); a.bcond(Asm.NE, slow);
				if (preferKind == Val.ELEM_F64 || preferKind == Val.ELEM_HOLEY_DBL) {
					if (kVal) {
						a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
					} else {
						var vIsInt = a.newLabel(), doSt = a.newLabel();
						a.cmpR(true, rVal, R_TINT); a.bcond(Asm.HS, vIsInt);
						a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, slow);
						a.movR(true, 3, rVal); a.bLabel(doSt);
						a.bind(vIsInt); a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
						a.bind(doSt);
					}
					a.ldstR(false, 8, false, true, 3, 16, rIdx, true, 6);
				} else if (preferKind == Val.ELEM_I32) {
					if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow); }
					a.ldstR(false, 4, false, false, rVal, 16, rIdx, true, 6);
				} else {
					if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow); }
					a.ldstR(false, 1, false, false, rVal, 16, rIdx, false, 6);
				}
			} else {
				if (kinds == 0) {
					movPtr(3, eic);
					a.movI(false, 4, 1, 0);
					a.dp2(2, false, 4, 4, 17); // lslv
					a.ldst(true, 4, false, false, 5, 3, Val.EIC_KINDS);
					a.logicR(1, false, 5, 5, 4);
					a.ldst(false, 4, false, false, 5, 3, Val.EIC_KINDS);
				}
				var order = switch preferKind {
					case Val.ELEM_DBL: [Val.ELEM_DBL, Val.ELEM_INT, Val.ELEM_VAL];
					case Val.ELEM_VAL | Val.ELEM_HOLEY: [Val.ELEM_VAL, Val.ELEM_INT, Val.ELEM_DBL];
					case _: [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_F64, Val.ELEM_VAL];
				};
				for (ki in 0...order.length) {
					var k = order[ki];
					var nxt = ki + 1 < order.length ? a.newLabel() : slow;
					if (k == Val.ELEM_VAL) {
						var doValSt = a.newLabel();
						a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.EQ, doValSt);
						a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, nxt);
						a.bind(doValSt);
						a.ldstR(false, 8, false, true, rVal, 16, rIdx, true, 6);
					} else if (k == Val.ELEM_INT) {
						a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, nxt);
						if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow); }
						a.ldstR(false, 4, false, false, rVal, 16, rIdx, true, 6);
					} else {
						a.cmpI(false, 17, k); a.bcond(Asm.NE, nxt);
						if (kVal) {
							a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
						} else {
							var vIsInt = a.newLabel(), doSt = a.newLabel();
							a.cmpR(true, rVal, R_TINT); a.bcond(Asm.HS, vIsInt);
							a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, slow);
							a.movR(true, 3, rVal); a.bLabel(doSt);
							a.bind(vIsInt); a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(3, Asm.D0);
							a.bind(doSt);
						}
						a.ldstR(false, 8, false, true, 3, 16, rIdx, true, 6);
					}
					if (ki + 1 < order.length) { a.bLabel(done); a.bind(nxt); }
				}
			}
			a.bind(done);
			addCold(() -> {
				if (idxDbl >= 0) {
					a.bind(idxDbl);
					a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, 1);
					a.fcvtzs(false, 1, Asm.D0);
					a.scvtf(false, Asm.D0 + 1, 1);
					a.fcmp(Asm.D0, Asm.D0 + 1);
					a.bcond(Asm.NE, slow);
					a.bLabel(idxOk);
				}
				a.bind(slow);
				if (kinds == 0) {
					var realSlow = a.newLabel();
					emitDynKeyedSetElem(ra, rb, rv, eic, realSlow, done);
					a.bind(realSlow);
				}
				loadV(0, ra); loadV(1, rb); loadV(2, rv); movPtr(3, eic);
				callHelper(H_SET_ELEM); checkExc();
				a.bLabel(done);
			});
			return;
		}

		// Keyed-object SET_ELEM IC fast path (`obj[strKey] = val` when bit 12 seen!)
		if ((kinds & Val.EIC_BIT_OBJ) != 0) {
			var slow2 = a.newLabel(), done2 = a.newLabel();
			emitDynKeyedSetElem(ra, rb, rv, eic, slow2, done2);
			a.bind(done2);
			addCold(() -> {
				a.bind(slow2);
				loadV(0, ra); loadV(1, rb); loadV(2, rv); movPtr(3, eic);
				callHelper(H_SET_ELEM); checkExc();
				a.bLabel(done2);
			});
			return;
		}

		loadV(0, ra); loadV(1, rb); loadV(2, rv); movPtr(3, eic);
		callHelper(H_SET_ELEM); checkExc();
	}

	// ---- Direct 2-Level Inlining (zero call frame/prologue/epilogue overhead!) ----
	function emitInlineCall(cp:Proto, ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, isNew:Bool, cic:Ptr) {
		var slow = a.newLabel(), inlineDone = a.newLabel(), done = a.newLabel();
		var nextFpOff = -(inlineDepth + 1) * 256;

		// Guard callee is still this exact JS function (T_FN + protoId == cp.id)
		loadV(1, fnReg);
		checkTag(1, 6); // T_FN (-6)
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
		a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
		if (cp.id < 4096) a.cmpI(false, 16, cp.id);
		else { a.movI(false, 17, cp.id, 0); a.cmpR(false, 16, 17); }
		a.bcond(Asm.NE, slow);

		var ctorExplicitRet = false;
		if (isNew) {
			// Guard newTarget (regs[rb + 1]) is T_FN, load ctorProto from ntFn, and inline-alloc `inst`!
			loadV(2, rb + 1);
			checkTag(2, 6); // T_FN (-6)
			a.bcond(Asm.NE, slow);
			a.logicI(0, true, 16, 2, -1, 0xFFFF); // x16 = ntFn*
			ldr64(2, 16, Val.FN_CTOR_PROTO);
			movI64(16, Val.NULL());
			a.cmpR(true, 2, 16); a.bcond(Asm.EQ, slow);
			a.cbz(true, 2, slow);
			emitInlineNewObj(-1, Val.NULL(), false); // x0 = Val.ofObj(inst)
			str64(0, 29, nextFpOff + cp.thisReg * 8);
			for (i in 0...cp.insLen) {
				if ((Mem.getI32(cp.ins, i * 8) & 0xFF) == IrOp.RET) { ctorExplicitRet = true; break; }
			}
		} else if (isMethod) {
			loadV(2, rb);
			str64(2, 29, nextFpOff + cp.thisReg * 8);
		} else {
			movI64(2, Val.UNDEF());
			str64(2, 29, nextFpOff + cp.thisReg * 8);
		}

		// Copy args from caller frame -> callee frame [x29, nextFpOff + i*8]
		var copyN = nargs < cp.argCount ? nargs : cp.argCount;
		var argKnownInt = new Array<Bool>();
		var argKnownF64 = new Array<Bool>();
		for (i in 0...copyN) {
			argKnownInt.push(isKnownInt(argBase + i));
			argKnownF64.push(isKnownF64(argBase + i));
			loadV(2, argBase + i);
			str64(2, 29, nextFpOff + i * 8);
		}
		if (copyN < cp.localCount) {
			movI64(2, Val.UNDEF());
			for (i in copyN...cp.localCount) str64(2, 29, nextFpOff + i * 8);
		}

		// Save caller compilation state
		var prevP = p;
		var prevLabels = pcLabels;
		var prevEpi = epiLabel;
		var prevPin = pinReg;
		var prevSkip = skipProp;
		var prevFusedBid = fusedCallBid;
		var prevFusedPic = fusedCallPic;
		var prevFusedRecv = fusedCallRecv;
		var prevDeadDst = deadCallDst;
		var prevIrTgt = isIrTgt;
		var prevKnownInt = knownInt;
		var prevKnownF64 = knownF64;
		var prevFpOff = inlineFpOff;

		// Switch to callee state
		p = cp;
		inlineDepth++;
		inlineFpOff = nextFpOff;
		inlineStack.push(cp.id);
		pinReg = [];
		pcLabels = [for (_ in 0...(cp.insLen + 1)) a.newLabel()];
		epiLabel = inlineDone;
		scanFusedMethodCalls();
		resetKnownInt(cp.numRegs);
		resetKnownF64(cp.numRegs);
		clearShadow();
		epochChecked = false;
		hotArrCapSlack = 0;
		hotArrDirtyLen = false;
		for (i in 0...copyN) { knownInt[i] = argKnownInt[i]; knownF64[i] = argKnownF64[i]; }

		// Emit callee body inline!
		var cins = cp.ins;
		for (ipc in 0...cp.insLen) {
			a.bind(pcLabels[ipc]);
			if (isIrTgt[ipc]) clearBbState();
			var w0 = Mem.getI32(cins, ipc * 8);
			var cc = Mem.getI32(cins, ipc * 8 + 4);
			var cop = w0 & 0xFF;
			if (isNew && cop == IrOp.CHECK_CTOR) continue; // statically invoked with `new`!
			emitOp(ipc, cop, (w0 >>> 8) & 0xFFF, (w0 >>> 20) & 0xFFF, cc);
		}
		a.bind(pcLabels[cp.insLen]);
		movI64(0, Val.UNDEF());
		a.bind(inlineDone);

		if (isNew) {
			if (ctorExplicitRet) {
				// If ctor returned an Obj/Arr/Fn keep x0, else reload inst from callee thisReg
				a.asrI(true, 16, 0, 48);
				a.addSubI(0, true, 16, 16, 6);
				a.cmpI(true, 16, 2);
				a.bcond(Asm.LS, done);
			}
			ldr64(0, 29, nextFpOff + cp.thisReg * 8);
		}

		// Restore caller compilation state
		inlineStack.pop();
		inlineDepth--;
		p = prevP;
		pcLabels = prevLabels;
		epiLabel = prevEpi;
		pinReg = prevPin;
		skipProp = prevSkip;
		fusedCallBid = prevFusedBid;
		fusedCallPic = prevFusedPic;
		fusedCallRecv = prevFusedRecv;
		deadCallDst = prevDeadDst;
		isIrTgt = prevIrTgt;
		knownInt = prevKnownInt;
		knownF64 = prevKnownF64;
		inlineFpOff = prevFpOff;
		clearShadow();
		epochChecked = false;
		hotArrCapSlack = 0;
		hotArrDirtyLen = false;

		a.bind(done);
		storeV(ra, 0);
		setKnownInt(ra, false);

		addCold(() -> {
			a.bind(slow);
			if (isNew) {
				if (inlineFpOff == 0) flushPins();
				addrV(0, rb);
				a.movI(false, 1, nargs, 0);
				movPtr(2, cic);
				callHelper(H_CALL_NEW);
				checkExc();
			} else if (nargs <= 6) {
				var realSlow = a.newLabel();
				emitPolyCallChecked(rb, fnReg, argBase, nargs, isMethod, realSlow, done);
				a.bind(realSlow);
				emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			} else {
				emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic);
			}
			a.bLabel(done);
		});
	}

	// Direct polymorphic JS-to-JS call helper: checks fnReg is compiled JS Fn, allocates frame, calls native!
	function emitPolyCallChecked(rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, slow:Int, done:Int) {
		loadV(1, fnReg);
		checkTag(1, 6); // T_FN (-6)
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
		a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
		a.tbz(16, 31, slow, true); // negative protoId -> builtin -> slow
		ldr64(4, 1, Val.FN_META);  // x4 = FnMeta*
		a.ldst(true, 4, false, false, 16, 4, Val.FM_FLAGS);
		a.cbz(false, 16, slow, true); // class ctor / needsNewTarget -> slow (enforces curNewTarget=UNDEF!)
		ldr64(17, 4, Val.FM_ENTRY); // x17 = jitEntry
		a.cbz(true, 17, slow);      // not yet JIT-compiled -> slow
		// Allocate [old_sp (16B), calleeRegs (frameBytes)] dynamically on native stack
		a.ldst(true, 4, false, false, 5, 4, Val.FM_FRAME_BYTES);
		a.addSubI(0, true, 5, 5, 16);
		a.movSp(6, Asm.SP);
		a.addSubR(2, true, 7, 6, 5);
		a.movSp(Asm.SP, 7);
		str64(6, Asm.SP, 0);
		a.addSubI(0, true, 0, 7, 16);
		// Fill 0..localCount-1 with UNDEF
		a.ldst(true, 4, false, false, 7, 4, Val.FM_LOCAL_CNT);
		var fillEnd = a.newLabel(), fillLoop = a.newLabel();
		a.cbz(false, 7, fillEnd);
		movI64(8, Val.UNDEF());
		a.movI(true, 9, 0, 0);
		a.bind(fillLoop);
		a.ldstR(false, 8, false, true, 8, 0, 9, true, 3);
		a.addSubI(0, false, 9, 9, 1);
		a.cmpR(false, 9, 7);
		a.bcond(Asm.LO, fillLoop);
		a.bind(fillEnd);
		if (nargs > 0) {
			a.ldst(true, 4, false, false, 7, 4, Val.FM_ARG_COUNT);
			for (i in 0...nargs) {
				var skipA = a.newLabel();
				a.cmpI(false, 7, i);
				a.bcond(Asm.LS, skipA);
				loadV(8, argBase + i);
				str64(8, 0, i * 8);
				a.bind(skipA);
			}
		}
		a.ldst(true, 4, false, false, 7, 4, Val.FM_THIS_REG);
		if (isMethod) loadV(8, rb) else movI64(8, Val.UNDEF());
		a.ldstR(false, 8, false, true, 8, 0, 7, true, 3);
		loadGlobalsReg(2);
		a.movR(true, 3, R_HELP);
		a.blr(17);
		ldr64(16, Asm.SP, 0);
		a.movSp(Asm.SP, 16);
		checkExc();
		if (inCold) restoreColdShadow() else { clearShadow(); emitInvalidateHotArr(); emitInvalidateRoArr(); }
		a.bLabel(done);
	}

	// ---- Direct Native JS-to-JS Calls & Inlined Builtins ----
	function emitCall(pc:Int, ra:Int, rb:Int, nargs:Int, cicIdx:Int, isMethod:Bool) {
		var cic = p.callIcs.add(cicIdx * Val.CIC_SIZE);
		var targetPid = Mem.getI32(cic, Val.CIC_PID);
		var fnReg = isMethod ? (rb + 1) : rb;
		var argBase = isMethod ? (rb + 2) : (rb + 1);

		// 0) Fused GET_PROP + CALL_METHOD builtin (zero fnReg store/reload, zero guardBuiltin!)
		if (isMethod && fusedCallBid.exists(pc)) {
			var bid = fusedCallBid.get(pc);
			var picIdx = fusedCallPic.get(pc);
			if (tryEmitFusedMethodBuiltin(pc, bid, picIdx, ra, rb, argBase, nargs, cic)) return;
		}
		epochChecked = false;
		// 1) Inline hot builtins when CallIC is monomorphic!
		if (targetPid < -2) {
			var bid = -(targetPid + 1);
			if (tryEmitInlineBuiltin(bid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
		}
		// 1b) Speculatively inline hot builtins on cold OSR/early-compiled arms (guarded by exact builtin ID!)
		if (targetPid == -1 && isMethod) {
			// Scan back up to 8 instructions for `GET_PROP fnReg, ...`
			var scan = pc - 1;
			var lim = pc > 8 ? pc - 8 : 0;
			while (scan >= lim) {
				var sw0 = Mem.getI32(p.ins, scan * 8);
				if ((sw0 & 0xFF) == IrOp.GET_PROP && ((sw0 >>> 8) & 0xFFF) == fnReg) {
					var picIdx = Mem.getI32(p.ins, scan * 8 + 4);
					var pname = Mem.getPtr(p.propIcs, picIdx * Val.PIC_SIZE + Val.PIC_NAME);
					var pstr = Heap.toHx(pname);
					var specBid = if (pname == Rt.sPush && nargs == 1) Rt.B_ARR_PUSH
						else if (pname == Rt.sPop && nargs == 0) Rt.B_ARR_POP
						else if (pname == Rt.sCharCodeAt && nargs == 1) Rt.B_STR_CHARCODEAT
						else if (pname == Rt.sCharAt && nargs == 1) Rt.B_STR_CHARAT
						else if (pname == Rt.sImul && nargs == 2) Rt.B_MATH_IMUL
						else if (pstr == "floor" && nargs == 1) Rt.B_MATH_FLOOR
						else if (pstr == "ceil" && nargs == 1) Rt.B_MATH_CEIL
						else if (pstr == "round" && nargs == 1) Rt.B_MATH_ROUND
						else if (pstr == "trunc" && nargs == 1) Rt.B_MATH_TRUNC
						else if (pstr == "sqrt" && nargs == 1) Rt.B_MATH_SQRT
						else if (pstr == "abs" && nargs == 1) Rt.B_MATH_ABS
						else if (pstr == "sin" && nargs == 1) Rt.B_MATH_SIN
						else if (pstr == "cos" && nargs == 1) Rt.B_MATH_COS
						else if (pstr == "min" && nargs == 2) Rt.B_MATH_MIN
						else if (pstr == "max" && nargs == 2) Rt.B_MATH_MAX
						else if (pstr == "pow" && nargs == 2) Rt.B_MATH_POW
						else 0;
					if (specBid > 0 && tryEmitInlineBuiltin(specBid, ra, rb, fnReg, argBase, nargs, isMethod, cic)) return;
					break;
				}
				scan--;
			}
		}

		// 2) Direct Inlining or Native JS-to-JS call when CallIC is monomorphic JS function!
		if (targetPid >= 0) {
			var cp = Ir.protos[targetPid];
			if (inlineBytes > 0 && canInline(cp, false)) {
				emitInlineCall(cp, ra, rb, fnReg, argBase, nargs, isMethod, false, cic);
				return;
			}
			if (isEligible(cp) && !cp.needsNewTarget && !cp.hasCheckCtor && !cp.isClassCtor) {
				// Trigger eager compile of callee if not yet compiled (recursive safe: check state!)
				var calleeEntry = Mem.getPtr(cp.meta, Val.FM_ENTRY);
				if (calleeEntry.isNull() && cp.id != p.id && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 0) {
					calleeEntry = compileFn(cp);
				}
				// Even self-recursion (`cp.id == p.id`) works via `cp.meta->jitEntry` loaded dynamically!
				var slow = a.newLabel(), done = a.newLabel();
				loadV(1, fnReg);
				checkTag(1, 6); // T_FN (-6)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
				a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
				if (targetPid < 4096) a.cmpI(false, 16, targetPid);
				else { a.movI(false, 17, targetPid, 0); a.cmpR(false, 16, 17); }
				a.bcond(Asm.NE, slow);

				// Load callee native entry dynamically from FnMeta so tier-2 recompiles take effect immediately!
				ldr64(16, 1, Val.FN_META);
				ldr64(17, 16, Val.FM_ENTRY);
				if (calleeEntry.isNull()) a.cbz(true, 17, slow);

				// Allocate callee register frame right on native ARM64 stack (zero overlap with Vm.regStack!)
				var fbytes = (cp.numRegs * 8 + 15) & ~15;
				subSp(fbytes);
				a.movSp(0, Asm.SP);

				// Copy args into callee frame [x0, #0..]
				var copyN = nargs < cp.argCount ? nargs : cp.argCount;
				for (i in 0...copyN) {
					loadV(2, argBase + i);
					str64(2, 0, i * 8);
				}
				if (copyN < cp.localCount) {
					movI64(2, Val.UNDEF());
					for (i in copyN...cp.localCount) str64(2, 0, i * 8);
				}
				// Set callee `this`
				if (isMethod) { loadV(2, rb); str64(2, 0, cp.thisReg * 8); }
				else { movI64(2, Val.UNDEF()); str64(2, 0, cp.thisReg * 8); }

				// Direct ARM64 call! (x0=calleeRegs, x1=calleeFn, x2=globals, x3=helpers)
				loadGlobalsReg(2);
				a.movR(true, 3, R_HELP);
				a.blr(17);
				addSp(fbytes);
				checkExc();
				clearShadow();
				emitInvalidateHotArr();
				emitInvalidateRoArr();
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);

				addCold(() -> {
					a.bind(slow);
					if (nargs <= 6) {
						var realSlow = a.newLabel();
						emitPolyCallChecked(rb, fnReg, argBase, nargs, isMethod, realSlow, done);
						a.bind(realSlow);
					}
					emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic);
					a.bLabel(done);
				});
				return;
			}
		}

		// 3) Direct Polymorphic JS-to-JS call (ANY already-JIT'd JS function, zero C-callback!)
		if (nargs <= 6) {
			var slow = a.newLabel(), done = a.newLabel();
			emitPolyCallChecked(rb, fnReg, argBase, nargs, isMethod, slow, done);
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				a.bind(slow);
				emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic);
				a.bLabel(done);
			});
			return;
		}

		// Generic call via helper
		emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic);
		storeV(ra, 0);
		setKnownInt(ra, false);
	}

	function emitCallSlow(rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, cic:Ptr) {
		if (inlineFpOff == 0) flushPins();
		if (isMethod) {
			loadV(0, rb);
			loadV(1, fnReg);
			addrV(2, argBase);
			a.movI(false, 3, nargs, 0);
			movPtr(4, cic);
			callHelper(H_CALL_METH);
		} else {
			loadV(0, fnReg);
			addrV(1, argBase);
			a.movI(false, 2, nargs, 0);
			movPtr(3, cic);
			callHelper(H_CALL);
		}
		checkExc();
	}

	// ---- Direct Monomorphic `new Ctor(...)` with Inline Obj Bump-Alloc! ----
	function emitCallNew(ra:Int, rb:Int, nargs:Int, cicIdx:Int) {
		epochChecked = false;
		var cic = p.callIcs.add(cicIdx * Val.CIC_SIZE);
		var targetPid = Mem.getI32(cic, Val.CIC_PID);
		var argBase = rb + 2;

		if (targetPid >= 0) {
			var cp = Ir.protos[targetPid];
			if (inlineBytes > 0 && canInline(cp, true)) {
				emitInlineCall(cp, ra, rb, rb, argBase, nargs, false, true, cic);
				return;
			}
			if (isEligible(cp)) {
				var calleeEntry = Mem.getPtr(cp.meta, Val.FM_ENTRY);
				if (calleeEntry.isNull() && cp.id != p.id && Mem.getI32(cp.meta, Val.FM_JIT_STATE) == 0) {
					calleeEntry = compileFn(cp);
				}
				var slow = a.newLabel(), done = a.newLabel();
				loadV(1, rb);
				checkTag(1, 6); // T_FN (-6)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
				a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
				if (targetPid < 4096) a.cmpI(false, 16, targetPid);
				else { a.movI(false, 17, targetPid, 0); a.cmpR(false, 16, 17); }
				a.bcond(Asm.NE, slow);

				// Load & guard newTarget (regs[rb + 1]) is T_FN -> x5 = nt Val, x6 = ntFn*
				loadV(5, rb + 1);
				checkTag(5, 6); // T_FN (-6)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 6, 5, -1, 0xFFFF); // x6 = ntFn*

				if (calleeEntry.isNull()) {
					ldr64(16, 1, Val.FN_META);
					ldr64(17, 16, Val.FM_ENTRY);
					a.cbz(true, 17, slow);
				}

				if (!cp.isDerivedCtor) {
					// Check ntFn.ctorProto already initialized (!= NULL && != 0)
					ldr64(2, 6, Val.FN_CTOR_PROTO);
					movI64(16, Val.NULL());
					a.cmpR(true, 2, 16); a.bcond(Asm.EQ, slow);
					a.cbz(true, 2, slow);

					// Save (Fn*, ntVal) on stack while inline-allocating `inst` into x0 (x2 = ctorProto)
					a.pair(false, 1, 5, Asm.SP, -16, 1);
					emitInlineNewObj(-1, Val.NULL(), false); // x0 = Val.ofObj(inst)
					a.pair(true, 1, 5, Asm.SP, 16, 2); // x1 = Fn*, x5 = ntVal
				} else {
					movI64(0, Val.UNDEF()); // derived ctor starts with this = UNDEF (super() allocates!)
				}

				// Save prevNt = *curNewTargetPtr into x6 and set *curNewTargetPtr = ntVal (x5)
				ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
				ldr64(6, 16, 0);
				str64(5, 16, 0);

				// Allocate callee register frame + 16B saved (inst, prevNt) on native stack
				var fbytes = (cp.numRegs * 8 + 15) & ~15;
				a.pair(false, 0, 6, Asm.SP, -16, 1); // save (inst=x0, prevNt=x6)
				subSp(fbytes);
				a.movSp(3, Asm.SP);

				// Store `this = inst` and args into calleeRegs (x3)
				str64(0, 3, cp.thisReg * 8);
				var copyN = nargs < cp.argCount ? nargs : cp.argCount;
				for (i in 0...copyN) {
					loadV(4, argBase + i);
					str64(4, 3, i * 8);
				}
				if (copyN < cp.localCount) {
					movI64(4, Val.UNDEF());
					for (i in copyN...cp.localCount) str64(4, 3, i * 8);
				}

				a.movR(true, 0, 3); // x0 = calleeRegs, x1 = Fn*
				loadGlobalsReg(2);
				a.movR(true, 3, R_HELP);
				ldr64(16, 1, Val.FN_META);
				ldr64(17, 16, Val.FM_ENTRY);
				a.blr(17);
				addSp(fbytes);
				a.pair(true, 2, 6, Asm.SP, 16, 2); // x2 = inst, x6 = prevNt
				// ALWAYS restore prevNt BEFORE checkExc()!
				ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
				str64(6, 16, 0);
				checkExc();
				clearShadow();
				emitInvalidateHotArr();
				emitInvalidateRoArr();
				// If ctor returned an Obj/Arr/Fn use x0, else use inst (x2)
				a.asrI(true, 16, 0, 48);
				a.addSubI(0, true, 16, 16, 6);
				a.cmpI(true, 16, 2);
				a.bcond(Asm.LS, done);
				a.movR(true, 0, 2);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);

				addCold(() -> {
					a.bind(slow);
					if (nargs <= 6) {
						var realSlow = a.newLabel();
						emitPolyCallNewChecked(rb, argBase, nargs, realSlow, done);
						a.bind(realSlow);
					}
					if (inlineFpOff == 0) flushPins();
					addrV(0, rb);
					a.movI(false, 1, nargs, 0);
					movPtr(2, cic);
					callHelper(H_CALL_NEW);
					checkExc();
					a.bLabel(done);
				});
				return;
			}
		}

		// Dynamic / polymorphic native `new Ctor(...)` fast path for cold/poly sites!
		if (nargs <= 6) {
			var slow = a.newLabel(), done = a.newLabel();
			emitPolyCallNewChecked(rb, argBase, nargs, slow, done);
			a.bind(done);
			storeV(ra, 0);
			setKnownInt(ra, false);
			addCold(() -> {
				a.bind(slow);
				if (inlineFpOff == 0) flushPins();
				addrV(0, rb);
				a.movI(false, 1, nargs, 0);
				movPtr(2, cic);
				callHelper(H_CALL_NEW);
				checkExc();
				a.bLabel(done);
			});
			return;
		}

		if (inlineFpOff == 0) flushPins();
		addrV(0, rb);
		a.movI(false, 1, nargs, 0);
		movPtr(2, cic);
		callHelper(H_CALL_NEW);
		checkExc();
		storeV(ra, 0);
		setKnownInt(ra, false);
	}

	// Dynamic polymorphic native `new Ctor(...)` (handles any already-JIT'd non-derived JS ctor!)
	function emitPolyCallNewChecked(rb:Int, argBase:Int, nargs:Int, slow:Int, done:Int) {
		loadV(1, rb);
		checkTag(1, 6); // T_FN (-6)
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 1, 1, -1, 0xFFFF); // x1 = Fn*
		a.ldst(true, 4, false, false, 16, 1, Val.FN_PROTO_ID);
		a.tbz(16, 31, slow, true); // builtin -> slow
		ldr64(4, 1, Val.FN_META); // x4 = FnMeta*
		a.ldst(true, 4, false, false, 16, 4, Val.FM_FLAGS);
		a.tbz(16, 1, slow, true); // bit 1 = isDerivedCtor -> slow
		ldr64(17, 4, Val.FM_ENTRY);
		a.cbz(true, 17, slow); // not yet compiled -> slow

		loadV(5, rb + 1); // ntVal
		checkTag(5, 6);
		a.bcond(Asm.NE, slow);
		a.logicI(0, true, 6, 5, -1, 0xFFFF); // ntFn*
		ldr64(2, 6, Val.FN_CTOR_PROTO);
		movI64(16, Val.NULL());
		a.cmpR(true, 2, 16); a.bcond(Asm.EQ, slow);
		a.cbz(true, 2, slow);

		// Save (Fn*, ntVal, FnMeta*, jitEntry) across inline bump-alloc
		a.pair(false, 1, 5, Asm.SP, -32, 1);
		a.pair(false, 4, 17, Asm.SP, 16, 0);
		emitInlineNewObj(-1, Val.NULL(), false); // x0 = Val.ofObj(inst)
		a.pair(true, 4, 17, Asm.SP, 16, 0);
		a.pair(true, 1, 5, Asm.SP, 32, 2);

		// Save prevNt = *curNewTargetPtr -> x6; write *curNewTargetPtr = ntVal (x5)
		ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
		ldr64(6, 16, 0);
		str64(5, 16, 0);

		// Allocate [old_sp, inst, prevNt, pad] (32B) + dynamic FM_FRAME_BYTES on stack
		// NOTE: Never clobber x10..x13 (shadow regs) before loadV(argBase + i)!
		a.ldst(true, 4, false, false, 5, 4, Val.FM_FRAME_BYTES);
		a.addSubI(0, true, 5, 5, 32);
		a.movSp(7, Asm.SP);
		a.addSubR(2, true, 15, 7, 5);
		a.movSp(Asm.SP, 15);
		a.pair(false, 7, 0, Asm.SP, 0, 0); // [sp+0]=old_sp, [sp+8]=inst
		str64(6, Asm.SP, 16);              // [sp+16]=prevNt
		a.addSubI(0, true, 14, 15, 32);    // x14 = calleeRegs

		// Fill 0..localCount-1 with UNDEF
		a.ldst(true, 4, false, false, 7, 4, Val.FM_LOCAL_CNT);
		var fillEnd = a.newLabel(), fillLoop = a.newLabel();
		a.cbz(false, 7, fillEnd);
		movI64(8, Val.UNDEF());
		a.movI(true, 9, 0, 0);
		a.bind(fillLoop);
		a.ldstR(false, 8, false, true, 8, 14, 9, true, 3);
		a.addSubI(0, false, 9, 9, 1);
		a.cmpR(false, 9, 7);
		a.bcond(Asm.LO, fillLoop);
		a.bind(fillEnd);

		if (nargs > 0) {
			a.ldst(true, 4, false, false, 7, 4, Val.FM_ARG_COUNT);
			for (i in 0...nargs) {
				var skipA = a.newLabel();
				a.cmpI(false, 7, i);
				a.bcond(Asm.LS, skipA);
				loadV(8, argBase + i);
				str64(8, 14, i * 8);
				a.bind(skipA);
			}
		}
		a.ldst(true, 4, false, false, 7, 4, Val.FM_THIS_REG);
		a.ldstR(false, 8, false, true, 0, 14, 7, true, 3); // calleeRegs[thisReg] = inst

		a.movR(true, 0, 14);
		loadGlobalsReg(2);
		a.movR(true, 3, R_HELP);
		a.blr(17);

		// Restore prevNt, inst, sp BEFORE checkExc()!
		ldr64(6, Asm.SP, 16);
		ldr64(2, Asm.SP, 8);
		ldr64(16, Asm.SP, 0);
		a.movSp(Asm.SP, 16);
		ldr64(16, R_HELP, H_CONST_NEWTARGET_PTR * 8);
		str64(6, 16, 0);
		checkExc();
		if (inCold) restoreColdShadow() else { clearShadow(); emitInvalidateHotArr(); emitInvalidateRoArr(); }
		// If ctor returned Obj/Arr/Fn keep x0, else use inst (x2)
		a.asrI(true, 16, 0, 48);
		a.addSubI(0, true, 16, 16, 6);
		a.cmpI(true, 16, 2);
		a.bcond(Asm.LS, done);
		a.movR(true, 0, 2);
		a.bLabel(done);
	}

	// ---- Ultra-tight Fused GET_PROP + CALL_METHOD for push/pop/charCodeAt/charAt ----
	function tryEmitFusedMethodBuiltin(pc:Int, bid:Int, picIdx:Int, ra:Int, rb:Int, argBase:Int, nargs:Int, cic:Ptr):Bool {
		var pic = p.propIcs.add(picIdx * Val.PIC_SIZE);
		var curEpoch = Heap.protoEpoch;
		var slow = a.newLabel(), done = a.newLabel();
		var isDead = deadCallDst.exists(pc);
		var recv = fusedCallRecv.exists(pc) ? fusedCallRecv.get(pc) : rb;
		inline function guardEpoch() {
			if (!epochChecked) {
				ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
				a.ldst(true, 4, false, false, 17, 16, 0);
				if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
				else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
				a.bcond(Asm.NE, slow);
				epochChecked = true;
			}
		}
		switch bid {
			case Rt.B_ARR_PUSH if (nargs == 1):
				var multiKind = a.newLabel();
				var growSlow = a.newLabel();
				var hasHot = inlineFpOff == 0 && hotArrVreg >= 0 && recv == hotArrVreg;
				var kVal = isKnownInt(argBase);
				if (hasHot) {
					var rVal = regOf(argBase, 1);
					var hasSlack = hotArrCapSlack > 0;
					var retry = a.newLabel(), refresh = a.newLabel();
					a.bind(retry);
					a.cbz(true, 14, hasSlack ? multiKind : refresh);
					if (hasSlack) {
						hotArrCapSlack--;
					} else {
						a.ldst(true, 4, false, false, 3, 14, Val.ARR_CAP);
						a.cmpR(false, 9, 3); a.bcond(Asm.HS, growSlow);
					}
					if (hotArrKind == Val.ELEM_VAL) {
						a.ldstR(false, 8, false, true, rVal, 8, 9, true, 6);
					} else if (hotArrKind == Val.ELEM_INT) {
						if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, multiKind); }
						a.ldstR(false, 4, false, false, rVal, 8, 9, true, 6);
					} else {
						if (kVal) {
							a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(4, Asm.D0);
						} else {
							var pInt = a.newLabel(), pSt = a.newLabel();
							a.cmpR(true, rVal, R_TINT); a.bcond(Asm.HS, pInt);
							a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, multiKind);
							a.movR(true, 4, rVal); a.bLabel(pSt);
							a.bind(pInt); a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(4, Asm.D0);
							a.bind(pSt);
						}
						a.ldstR(false, 8, false, true, 4, 8, 9, true, 6);
					}
					var wasDirtyPush = hotArrDirtyLen;
					a.addSubI(0, false, 9, 9, 1);
					a.ldst(false, 4, false, false, 9, 14, Val.ARR_LEN);
					hotArrDirtyLen = false;
					if (!isDead) a.logicR(1, true, 0, 9, R_TINT);
					a.bind(done);
					if (!isDead) storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						if (!hasSlack) emitHotArrRefresh(refresh, retry, multiKind);
						a.bind(multiKind);
						emitColdFlushHotArrLen(wasDirtyPush);
						ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 17, 16, 0);
						if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
						else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.NE, slow);
						var rArr = regOf(rb, 0);
						var rV = regOf(argBase, 1);
						checkTag(rArr, 5); a.bcond(Asm.NE, slow);
						a.logicI(0, true, 16, rArr, -1, 0xFFFF);
						ldr64(2, 16, Val.ARR_LEN);
						a.lsrI(true, 3, 2, 32);
						a.cmpR(false, 2, 3); a.bcond(Asm.HS, growSlow);
						a.pair(true, 17, 3, 16, Val.ARR_KIND, 0);
						var tryInt = a.newLabel(), tryDbl = a.newLabel();
						a.cmpI(true, 17, Val.ELEM_VAL); a.bcond(Asm.NE, tryInt);
						a.ldstR(false, 8, false, true, rV, 3, 2, true, 6);
						a.addSubI(0, false, 2, 2, 1);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
						a.bLabel(done);
						a.bind(tryInt);
						a.cmpI(true, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
						var transInt1 = a.newLabel();
						if (!kVal) { a.cmpR(true, rV, R_TINT); a.bcond(Asm.LO, transInt1); }
						a.ldstR(false, 4, false, false, rV, 3, 2, true, 6);
						a.addSubI(0, false, 2, 2, 1);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
						a.bLabel(done);
						if (!kVal) {
							a.bind(transInt1);
							a.cbz(false, 2, growSlow, true); // only len == 0
							a.ldst(true, 4, false, false, 4, 16, Val.ARR_CAP);
							a.cmpI(false, 4, 2); a.bcond(Asm.LO, growSlow);
							a.lsrI(false, 4, 4, 1);
							a.ldst(false, 4, false, false, 4, 16, Val.ARR_CAP);
							var trVal1 = a.newLabel(), trSt1 = a.newLabel();
							a.cmpR(true, rV, R_TMIN); a.bcond(Asm.HS, trVal1);
							a.movI(false, 4, Val.ELEM_DBL, 0); a.bLabel(trSt1);
							a.bind(trVal1); a.movI(false, 4, Val.ELEM_VAL, 0);
							a.bind(trSt1);
							a.ldst(false, 4, false, false, 4, 16, Val.ARR_KIND);
							str64(rV, 3, 0);
							a.movI(false, 2, 1, 0);
							a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
							a.movI(true, 14, 0, 0);
							if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
							a.bLabel(done);
						}
						a.bind(tryDbl);
						a.cmpI(true, 17, Val.ELEM_DBL); a.bcond(Asm.NE, growSlow);
						if (kVal) {
							a.scvtf(false, Asm.D0, rV); a.fmovToGpr(4, Asm.D0);
						} else {
							var pInt = a.newLabel(), pSt = a.newLabel();
							a.cmpR(true, rV, R_TINT); a.bcond(Asm.HS, pInt);
							a.cmpR(true, rV, R_TMIN); a.bcond(Asm.HS, growSlow);
							a.movR(true, 4, rV); a.bLabel(pSt);
							a.bind(pInt); a.scvtf(false, Asm.D0, rV); a.fmovToGpr(4, Asm.D0);
							a.bind(pSt);
						}
						a.ldstR(false, 8, false, true, 4, 3, 2, true, 6);
						a.addSubI(0, false, 2, 2, 1);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
						a.bLabel(done);
						a.bind(growSlow);
						// Direct H_ARR_PUSH when normal unpatched Array (epoch+T_ARR already verified!)
						loadV(0, rb);
						a.logicI(0, true, 16, 0, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 17, 16, Val.ARR_FLAGS);
						a.cbz(false, 17, slow, true);
						ldr64(17, 16, Val.ARR_PROPS);
						a.cbz(true, 17, slow, true);
						ldr64(17, 16, Val.ARR_PROTO);
						ldr64(16, R_HELP, H_CONST_ARR_PROTO * 8);
						a.cmpR(true, 17, 16); a.bcond(Asm.NE, slow);
						loadV(1, argBase);
						callHelper(H_ARR_PUSH);
						a.movI(true, 14, 0, 0);
						a.bLabel(done);
						a.bind(slow);
						var propSlow1 = a.newLabel(), gotProp1 = a.newLabel(), callSlow1 = a.newLabel();
						emitDynGetProp(rb, pic, propSlow1, gotProp1);
						a.bind(propSlow1);
						loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
						a.bind(gotProp1);
						storeV(rb + 1, 0);
						a.movI(true, 14, 0, 0);
						emitPolyCallChecked(rb, rb + 1, argBase, nargs, true, callSlow1, done);
						a.bind(callSlow1);
						emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
						a.bLabel(done);
					});
					return true;
				}
				guardEpoch();
				var rArr = regOf(rb, 0);
				var rVal = regOf(argBase, 1);
				checkTag(rArr, 5); a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, rArr, -1, 0xFFFF);
				ldr64(2, 16, Val.ARR_LEN);
				a.lsrI(true, 3, 2, 32);
				a.cmpR(false, 2, 3); a.bcond(Asm.HS, growSlow);
				a.pair(true, 17, 3, 16, Val.ARR_KIND, 0);
				var tryInt = a.newLabel(), tryDbl = a.newLabel();
				a.cmpI(true, 17, Val.ELEM_VAL); a.bcond(Asm.NE, tryInt);
				a.ldstR(false, 8, false, true, rVal, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				a.bind(tryInt);
				a.cmpI(true, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
				var transInt2 = a.newLabel();
				if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, transInt2); }
				a.ldstR(false, 4, false, false, rVal, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				if (!kVal) {
					a.bind(transInt2);
					a.cbz(false, 2, growSlow, true); // only len == 0
					a.ldst(true, 4, false, false, 4, 16, Val.ARR_CAP);
					a.cmpI(false, 4, 2); a.bcond(Asm.LO, growSlow);
					a.lsrI(false, 4, 4, 1);
					a.ldst(false, 4, false, false, 4, 16, Val.ARR_CAP);
					var trVal2 = a.newLabel(), trSt2 = a.newLabel();
					a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, trVal2);
					a.movI(false, 4, Val.ELEM_DBL, 0); a.bLabel(trSt2);
					a.bind(trVal2); a.movI(false, 4, Val.ELEM_VAL, 0);
					a.bind(trSt2);
					a.ldst(false, 4, false, false, 4, 16, Val.ARR_KIND);
					str64(rVal, 3, 0);
					a.movI(false, 2, 1, 0);
					a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
					if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
					a.bLabel(done);
				}
				a.bind(tryDbl);
				a.cmpI(true, 17, Val.ELEM_DBL); a.bcond(Asm.NE, growSlow);
				if (kVal) {
					a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(4, Asm.D0);
				} else {
					var pInt = a.newLabel(), pSt = a.newLabel();
					a.cmpR(true, rVal, R_TINT); a.bcond(Asm.HS, pInt);
					a.cmpR(true, rVal, R_TMIN); a.bcond(Asm.HS, growSlow);
					a.movR(true, 4, rVal); a.bLabel(pSt);
					a.bind(pInt); a.scvtf(false, Asm.D0, rVal); a.fmovToGpr(4, Asm.D0);
					a.bind(pSt);
				}
				a.ldstR(false, 8, false, true, 4, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
				emitInvalidateHotArr(); emitInvalidateRoArr(); // pushing to another array could alias hotArr/roArr!
				if (!isDead) storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(growSlow);
					loadV(0, rb);
					a.logicI(0, true, 16, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 17, 16, Val.ARR_FLAGS);
					a.cbz(false, 17, slow, true);
					ldr64(17, 16, Val.ARR_PROPS);
					a.cbz(true, 17, slow, true);
					ldr64(17, 16, Val.ARR_PROTO);
					ldr64(16, R_HELP, H_CONST_ARR_PROTO * 8);
					a.cmpR(true, 17, 16); a.bcond(Asm.NE, slow);
					loadV(1, argBase);
					callHelper(H_ARR_PUSH);
					a.bLabel(done);
					a.bind(slow);
					var propSlow2 = a.newLabel(), gotProp2 = a.newLabel(), callSlow2 = a.newLabel();
					emitDynGetProp(rb, pic, propSlow2, gotProp2);
					a.bind(propSlow2);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					a.bind(gotProp2);
					storeV(rb + 1, 0);
					emitPolyCallChecked(rb, rb + 1, argBase, nargs, true, callSlow2, done);
					a.bind(callSlow2);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case Rt.B_ARR_POP if (nargs == 0):
				var multiKind = a.newLabel();
				var hasHot = inlineFpOff == 0 && hotArrVreg >= 0 && recv == hotArrVreg;
				if (hasHot) {
					var wasDirtyPop = hotArrDirtyLen;
					var retry = a.newLabel(), refresh = a.newLabel();
					a.bind(retry);
					a.cbz(true, 14, refresh);
					a.cbz(false, 9, slow);
					a.addSubI(2, false, 9, 9, 1);
					hotArrDirtyLen = true;
					if (!isDead) {
						if (hotArrKind == Val.ELEM_INT) {
							a.ldstR(true, 4, false, false, 0, 8, 9, true, 6);
							a.logicR(1, true, 0, 0, R_TINT);
						} else {
							a.ldstR(true, 8, false, true, 0, 8, 9, true, 6);
						}
					}
					hotArrCapSlack++;
					a.bind(done);
					if (!isDead) storeV(ra, 0);
					setKnownInt(ra, false);
					addCold(() -> {
						emitHotArrRefresh(refresh, retry, multiKind);
						a.bind(multiKind);
						emitColdFlushHotArrLen(wasDirtyPop);
						ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
						a.ldst(true, 4, false, false, 17, 16, 0);
						if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
						else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
						a.bcond(Asm.NE, slow);
						var rArr = regOf(rb, 0);
						checkTag(rArr, 5); a.bcond(Asm.NE, slow);
						a.logicI(0, true, 16, rArr, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
						a.cbz(false, 2, slow);
						a.addSubI(2, false, 2, 2, 1);
						a.pair(true, 17, 3, 16, Val.ARR_KIND, 0);
						var tryInt = a.newLabel(), tryDbl = a.newLabel();
						a.cmpI(true, 17, Val.ELEM_VAL); a.bcond(Asm.NE, tryInt);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
						a.bLabel(done);
						a.bind(tryInt);
						a.cmpI(true, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) { a.ldstR(true, 4, false, false, 0, 3, 2, true, 6); a.logicR(1, true, 0, 0, R_TINT); }
						a.bLabel(done);
						a.bind(tryDbl);
						a.cmpI(true, 17, Val.ELEM_DBL); a.bcond(Asm.NE, slow);
						a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
						a.movI(true, 14, 0, 0);
						if (!isDead) a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
						a.bLabel(done);
						a.bind(slow);
						var propSlow3 = a.newLabel(), gotProp3 = a.newLabel(), callSlow3 = a.newLabel();
						emitDynGetProp(rb, pic, propSlow3, gotProp3);
						a.bind(propSlow3);
						loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
						a.bind(gotProp3);
						storeV(rb + 1, 0);
						a.movI(true, 14, 0, 0);
						emitPolyCallChecked(rb, rb + 1, argBase, nargs, true, callSlow3, done);
						a.bind(callSlow3);
						emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
						a.bLabel(done);
					});
					return true;
				}
				guardEpoch();
				var rArr = regOf(rb, 0);
				checkTag(rArr, 5); a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, rArr, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
				a.cbz(false, 2, slow);
				a.addSubI(2, false, 2, 2, 1);
				a.pair(true, 17, 3, 16, Val.ARR_KIND, 0);
				var tryInt = a.newLabel(), tryDbl = a.newLabel();
				a.cmpI(true, 17, Val.ELEM_VAL); a.bcond(Asm.NE, tryInt);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
				a.bLabel(done);
				a.bind(tryInt);
				a.cmpI(true, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) { a.ldstR(true, 4, false, false, 0, 3, 2, true, 6); a.logicR(1, true, 0, 0, R_TINT); }
				a.bLabel(done);
				a.bind(tryDbl);
				a.cmpI(true, 17, Val.ELEM_DBL); a.bcond(Asm.NE, slow);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				if (!isDead) a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
				a.bind(done);
				emitInvalidateHotArr(); emitInvalidateRoArr(); // popping from another array could alias hotArr/roArr!
				if (!isDead) storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					var propSlow4 = a.newLabel(), gotProp4 = a.newLabel(), callSlow4 = a.newLabel();
					emitDynGetProp(rb, pic, propSlow4, gotProp4);
					a.bind(propSlow4);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					a.bind(gotProp4);
					storeV(rb + 1, 0);
					emitPolyCallChecked(rb, rb + 1, argBase, nargs, true, callSlow4, done);
					a.bind(callSlow4);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case Rt.B_STR_CHARCODEAT if (nargs == 1):
				guardEpoch();
				loadV(0, rb); loadV(1, argBase);
				checkTag(0, 3); a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				a.tbz(17, 1, slow, true);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, 0, 16, 1, false, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					storeV(rb + 1, 0);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case Rt.B_STR_CHARAT if (nargs == 1):
				guardEpoch();
				loadV(0, rb); loadV(1, argBase);
				checkTag(0, 3); a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				a.tbz(17, 1, slow, true);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, 0, 16, 1, false, 6);
				a.cmpI(false, 0, 128); a.bcond(Asm.HS, slow);
				ldr64(16, R_HELP, H_CONST_ASCII1 * 8);
				a.ldstR(true, 8, false, true, 0, 16, 0, true, 3);
				movI64(16, Val.TAG_STR());
				a.logicR(1, true, 0, 0, 16);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					storeV(rb + 1, 0);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case Rt.B_ARR_ISARRAY if (nargs == 1):
				guardEpoch();
				var rRecv = regOf(rb, 0);
				var rArg = regOf(argBase, 1);
				checkTag(rRecv, 6); a.bcond(Asm.NE, slow); // T_FN (-6)
				a.logicI(0, true, 16, rRecv, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.FN_PROTO_ID);
				a.cmnI(false, 17, Rt.B_ARR_CTOR + 1); a.bcond(Asm.NE, slow);
				var notArr = a.newLabel();
				checkTag(rArg, 5); a.bcond(Asm.NE, notArr); // T_ARR (-5)
				movI64(0, Val.TRUE()); a.bLabel(done);
				a.bind(notArr);
				movI64(0, Val.FALSE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					storeV(rb + 1, 0);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case Rt.B_STR_SUBSTRING if (nargs == 1):
				guardEpoch();
				loadV(0, rb); loadV(1, argBase);
				checkTag(0, 3); a.bcond(Asm.NE, slow); // T_STR (-3)
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.NE, slow); // fast path: start === 0 -> return str unchanged!
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> {
					a.bind(slow);
					loadV(0, rb); movPtr(1, pic); callHelper(H_GET_PROP); checkExc();
					storeV(rb + 1, 0);
					emitCallSlow(rb, rb + 1, argBase, nargs, true, cic);
					a.bLabel(done);
				});
				return true;

			case _:
				return false;
		}
	}

	// ---- Inline Hot Builtins ----
	function tryEmitInlineBuiltin(bid:Int, ra:Int, rb:Int, fnReg:Int, argBase:Int, nargs:Int, isMethod:Bool, cic:Ptr):Bool {
		// Guard callee is still this exact builtin protoId
		var wantPid = -(bid + 1);
		inline function guardBuiltin(slow:Int) {
			loadV(16, fnReg);
			checkTagIn(16, 17, 6); // T_FN (-6)
			a.bcond(Asm.NE, slow);
			a.logicI(0, true, 16, 16, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.FN_PROTO_ID);
			a.movI(false, 16, wantPid, 0);
			a.cmpR(false, 17, 16); a.bcond(Asm.NE, slow);
		}

		switch bid {
			case Rt.B_MATH_IMUL if (nargs == 2):
				var slow = a.newLabel(), done = a.newLabel(), aOk = a.newLabel(), bOk = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase); loadV(1, argBase + 1);
				// Arg 0: T_INT fast path, or finite double |d| < 2^52 -> exact int64 trunc -> low 32 bits!
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.HS, aOk);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.lsrI(true, 16, 0, 52);
				a.movI(false, 17, 0x7FF, 0);
				a.logicR(0, false, 16, 16, 17);
				a.cmpI(false, 16, 1075); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 0);
				a.fcvtzs(true, 0, Asm.D0);
				a.bind(aOk);
				// Arg 1: T_INT fast path, or finite double |d| < 2^52 (e.g. 0x9e3779b1!)
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.HS, bOk);
				a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, slow);
				a.lsrI(true, 16, 1, 52);
				a.movI(false, 17, 0x7FF, 0);
				a.logicR(0, false, 16, 16, 17);
				a.cmpI(false, 16, 1075); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 1);
				a.fcvtzs(true, 1, Asm.D0);
				a.bind(bOk);
				a.mul(false, 0, 0, 1);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, true);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_SIN | Rt.B_MATH_COS if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel(), isOk = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase);
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.HS, isOk);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.bind(isOk);
				callHelper(bid == Rt.B_MATH_SIN ? H_MATH_SIN : H_MATH_COS);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_SQRT if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				if (isKnownF64(argBase)) {
					var da = getKnownF64Reg(argBase, Asm.D0, -1);
					a.fop1(3, Asm.D0, da); // fsqrt (AArch64 produces canonical NaN on < 0!)
				} else {
					var isI = a.newLabel(), got = a.newLabel();
					var r1 = regOf(argBase, 0);
					a.cmpR(true, r1, R_TMIN); a.bcond(Asm.HS, isI);
					a.fmovFromGpr(Asm.D0, r1); a.bLabel(got);
					a.bind(isI);
					a.cmpR(true, r1, R_TINT); a.bcond(Asm.LO, slow);
					a.scvtf(false, Asm.D0, r1);
					a.bind(got);
					a.fop1(3, Asm.D0, Asm.D0); // fsqrt
				}
				a.fmovToGpr(0, Asm.D0);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_ABS if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				if (isKnownF64(argBase)) {
					var da = getKnownF64Reg(argBase, Asm.D0, -1);
					a.fop1(1, Asm.D0, da); // fabs
					a.fmovToGpr(0, Asm.D0);
				} else {
					var notInt = a.newLabel();
					loadV(0, argBase);
					a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, notInt);
					a.cmpI(false, 0, 0);
					cneg(false, 2, 0, Asm.LT);
					a.tbz(2, 31, slow, true); // INT_MIN overflow
					a.logicR(1, true, 0, 2, R_TINT);
					a.bLabel(done);
					a.bind(notInt);
					a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
					a.fmovFromGpr(Asm.D0, 0);
					a.fop1(1, Asm.D0, Asm.D0); // fabs
					a.fmovToGpr(0, Asm.D0);
				}
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_ROUND if (nargs == 1):
				// Exact ECMA-262 Math.round: t = floor(x); if (x - t >= 0.5) t += 1.0; handle -0.0 via slow!
				var slow = a.newLabel(), done = a.newLabel(), noInc = a.newLabel(), okI = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase);
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.HS, done);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 0); // d0 = x
				a.fop1(4, Asm.D0 + 1, Asm.D0); // d1 = t = floor(x)
				a.fop2(3, Asm.D0 + 2, Asm.D0, Asm.D0 + 1); // d2 = x - t
				movI64(2, Val.ofDbl(0.5));
				a.fmovFromGpr(Asm.D0 + 3, 2); // d3 = 0.5
				a.fcmp(Asm.D0 + 2, Asm.D0 + 3);
				a.bcond(Asm.LT, noInc);
				movI64(2, Val.ofDbl(1.0));
				a.fmovFromGpr(Asm.D0 + 3, 2);
				a.fop2(2, Asm.D0 + 1, Asm.D0 + 1, Asm.D0 + 3); // d1 = t + 1.0
				a.bind(noInc);
				a.fcvtzs(false, 2, Asm.D0 + 1); // w2 = int32(d1)
				a.scvtf(false, Asm.D0 + 2, 2);
				a.fcmp(Asm.D0 + 1, Asm.D0 + 2);
				a.bcond(Asm.NE, slow); // out of int32 range or NaN
				a.cbz(false, 2, okI, true); // non-zero -> ok
				a.tbz(0, 63, slow, true); // result == 0 and original x < 0 -> -0.0 -> slow!
				a.bind(okI);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_FLOOR | Rt.B_MATH_CEIL | Rt.B_MATH_TRUNC if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase);
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.HS, done);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 0);
				if (bid == Rt.B_MATH_FLOOR) a.fop1(4, Asm.D0, Asm.D0);
				else if (bid == Rt.B_MATH_CEIL) a.fop1(5, Asm.D0, Asm.D0);
				else frintz(Asm.D0, Asm.D0);
				// Convert to int32 if exact and non-negative-zero!
				a.fcvtzs(false, 2, Asm.D0);
				a.scvtf(false, Asm.D0 + 1, 2);
				a.fcmp(Asm.D0, Asm.D0 + 1);
				a.bcond(Asm.NE, slow); // out of int32 range or NaN
				a.fmovToGpr(3, Asm.D0);
				var okI = a.newLabel();
				a.cbz(false, 2, okI, true);
				a.tbz(3, 63, slow, true); // -0.0
				a.bind(okI);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_MATH_POW if (nargs == 2):
				// Fast inline exponentiation by squaring for small non-negative integer exponents (0..64)!
				var slow = a.newLabel(), done = a.newLabel(), isI = a.newLabel(), got = a.newLabel(), pLoop = a.newLabel(), pSkip = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase); loadV(1, argBase + 1);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.cmpI(false, 1, 64); a.bcond(Asm.HI, slow); // negative or > 64 -> slow
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.HS, isI);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 0); a.bLabel(got);
				a.bind(isI); a.scvtf(false, Asm.D0, 0);
				a.bind(got);
				movI64(2, Val.ofDbl(1.0));
				a.fmovFromGpr(Asm.D0 + 1, 2); // d1 = acc = 1.0
				a.movR(false, 2, 1); // w2 = exp
				a.cbz(false, 2, done);
				a.bind(pLoop);
				a.tbz(2, 0, pSkip);
				a.fop2(0, Asm.D0 + 1, Asm.D0 + 1, Asm.D0); // acc *= base
				a.bind(pSkip);
				a.lsrI(false, 2, 2, 1);
				a.cbz(false, 2, done);
				a.fop2(0, Asm.D0, Asm.D0, Asm.D0); // base *= base
				a.bLabel(pLoop);
				a.bind(done);
				a.fmovToGpr(0, Asm.D0 + 1);
				var afterStore = a.newLabel();
				a.bLabel(afterStore);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(afterStore); });
				a.bind(afterStore);
				storeV(ra, 0);
				setKnownInt(ra, false);
				return true;

			case Rt.B_MATH_MIN | Rt.B_MATH_MAX if (nargs == 2):
				var slow = a.newLabel(), notInt = a.newLabel(), done = a.newLabel();
				var isMin = bid == Rt.B_MATH_MIN;
				guardBuiltin(slow);
				loadV(0, argBase); loadV(1, argBase + 1);
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, notInt);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, notInt);
				a.cmpR(false, 0, 1);
				a.csel(true, 0, 0, 1, isMin ? Asm.LT : Asm.GT);
				a.bLabel(done);
				a.bind(notInt);
				a.cmpR(true, 0, R_TMIN); a.bcond(Asm.HS, slow);
				a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, slow);
				a.fmovFromGpr(Asm.D0, 0);
				a.fmovFromGpr(Asm.D0 + 1, 1);
				if (isMin) fmin(Asm.D0, Asm.D0, Asm.D0 + 1) else fmax(Asm.D0, Asm.D0, Asm.D0 + 1);
				a.fcmp(Asm.D0, Asm.D0); a.bcond(Asm.VS, slow);
				a.fmovToGpr(0, Asm.D0);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_ARR_PUSH if (isMethod && nargs == 1):
				var slow = a.newLabel(), tryDbl = a.newLabel(), tryVal = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb); // recv
				loadV(1, argBase); // val
				checkTag(0, 5); // T_ARR (-5)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF); // Arr*
				a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldst(true, 4, false, false, 3, 16, Val.ARR_CAP);
				a.cmpR(false, 2, 3); a.bcond(Asm.HS, slow);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
				ldr64(3, 16, Val.ARR_DATA);
				// ELEM_INT
				a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
				var transInt3 = a.newLabel();
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, transInt3);
				a.ldstR(false, 4, false, false, 1, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				a.bind(transInt3);
				a.cbz(false, 2, slow, true); // only len == 0
				a.ldst(true, 4, false, false, 4, 16, Val.ARR_CAP);
				a.cmpI(false, 4, 2); a.bcond(Asm.LO, slow);
				a.lsrI(false, 4, 4, 1);
				a.ldst(false, 4, false, false, 4, 16, Val.ARR_CAP);
				var trVal3 = a.newLabel(), trSt3 = a.newLabel();
				a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, trVal3);
				a.movI(false, 4, Val.ELEM_DBL, 0); a.bLabel(trSt3);
				a.bind(trVal3); a.movI(false, 4, Val.ELEM_VAL, 0);
				a.bind(trSt3);
				a.ldst(false, 4, false, false, 4, 16, Val.ARR_KIND);
				str64(1, 3, 0);
				a.movI(false, 2, 1, 0);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				// ELEM_DBL
				a.bind(tryDbl);
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, tryVal);
				var pInt = a.newLabel(), pSt = a.newLabel();
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.HS, pInt);
				a.cmpR(true, 1, R_TMIN); a.bcond(Asm.HS, slow);
				a.movR(true, 4, 1); a.bLabel(pSt);
				a.bind(pInt); a.scvtf(false, Asm.D0, 1); a.fmovToGpr(4, Asm.D0);
				a.bind(pSt);
				a.ldstR(false, 8, false, true, 4, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bLabel(done);
				// ELEM_VAL (or ELEM_HOLEY)
				a.bind(tryVal);
				var doPushVal = a.newLabel();
				a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.EQ, doPushVal);
				a.cmpI(false, 17, Val.ELEM_HOLEY); a.bcond(Asm.NE, slow);
				a.bind(doPushVal);
				a.ldstR(false, 8, false, true, 1, 3, 2, true, 6);
				a.addSubI(0, false, 2, 2, 1);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
				emitInvalidateHotArr();
				emitInvalidateRoArr();
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_ARR_POP if (isMethod && nargs == 0):
				var slow = a.newLabel(), tryDbl = a.newLabel(), tryVal = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb);
				checkTag(0, 5); // T_ARR (-5)
				a.bcond(Asm.NE, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 2, 16, Val.ARR_LEN);
				a.cbz(false, 2, slow);
				a.addSubI(2, false, 2, 2, 1); // w2 = len - 1
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
				ldr64(3, 16, Val.ARR_DATA);
				a.cmpI(false, 17, Val.ELEM_INT); a.bcond(Asm.NE, tryDbl);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldstR(true, 4, false, false, 0, 3, 2, true, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bLabel(done);
				a.bind(tryDbl);
				a.cmpI(false, 17, Val.ELEM_DBL); a.bcond(Asm.NE, tryVal);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
				a.bLabel(done);
				a.bind(tryVal);
				a.cmpI(false, 17, Val.ELEM_VAL); a.bcond(Asm.NE, slow);
				a.ldst(false, 4, false, false, 2, 16, Val.ARR_LEN);
				a.ldstR(true, 8, false, true, 0, 3, 2, true, 6);
				a.bind(done);
				emitInvalidateHotArr();
				emitInvalidateRoArr();
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_STR_CHARCODEAT if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb); loadV(1, argBase);
				checkTag(0, 3); // T_STR (-3)
				a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				a.tbz(17, 1, slow, true);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, 0, 16, 1, false, 6);
				a.logicR(1, true, 0, 0, R_TINT);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_STR_CHARAT if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb); loadV(1, argBase);
				checkTag(0, 3); // T_STR (-3)
				a.bcond(Asm.NE, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_FLAGS);
				a.tbz(17, 1, slow, true);
				a.ldst(true, 4, false, false, 17, 16, Val.STR_LEN);
				a.cmpR(false, 1, 17); a.bcond(Asm.HS, slow);
				a.addSubI(0, true, 16, 16, Val.STR_DATA);
				a.ldstR(true, 1, false, false, 0, 16, 1, false, 6);
				a.cmpI(false, 0, 128); a.bcond(Asm.HS, slow);
				ldr64(16, R_HELP, H_CONST_ASCII1 * 8);
				a.ldstR(true, 8, false, true, 0, 16, 0, true, 3);
				movI64(16, Val.TAG_STR());
				a.logicR(1, true, 0, 0, 16);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_NUM_TOSTRING if (isMethod && nargs == 1):
				// Fast path for single-digit hex/radix conversion (0..15 with radix 16, e.g. nib.toString(16)!)
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb); loadV(1, argBase);
				a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, slow);
				a.cmpR(true, 1, R_TINT); a.bcond(Asm.LO, slow);
				a.cmpI(false, 1, 16); a.bcond(Asm.NE, slow);
				a.cmpI(false, 0, 15); a.bcond(Asm.HI, slow); // unsigned > 15 -> slow
				a.addSubI(0, false, 2, 0, 48); // '0' + n
				a.addSubI(0, false, 3, 0, 87); // 'a' - 10 + n
				a.cmpI(false, 0, 10);
				a.csel(false, 0, 2, 3, Asm.LO);
				ldr64(16, R_HELP, H_CONST_ASCII1 * 8);
				a.ldstR(true, 8, false, true, 0, 16, 0, true, 3);
				movI64(16, Val.TAG_STR());
				a.logicR(1, true, 0, 0, 16);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_ARR_ISARRAY if (nargs == 1):
				var slow = a.newLabel(), done = a.newLabel(), noL = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase);
				checkTag(0, 5); // T_ARR (-5)
				a.bcond(Asm.NE, noL);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
				a.cmpI(false, 17, Val.ELEM_U8); a.bcond(Asm.HS, noL);
				movI64(0, Val.TRUE());
				a.bLabel(done);
				a.bind(noL);
				movI64(0, Val.FALSE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case _:
				return false;
		}
	}

	// ---- Shared IrOpt FastLoop Emitter (ARM64) ----
	// GPR pool: x1..x7 (7 regs, scratch: x0, x16, x17)
	// FPR pool: d0..d7 (32..39) + d16..d21 (48..53) (14 caller-saved regs, avoiding d8..d15 pins!)
	static var FL_GPR:Array<Int> = [1, 2, 3, 4, 5, 6, 7];
	static var FL_FPR:Array<Int> = [32, 33, 34, 35, 36, 37, 38, 39, 48, 49, 50, 51, 52, 53];

	function emitFastLoop(fl:FastLoop, slowHdr:Int) {
		inline function fg(i:Int):Int return FL_GPR[i];
		inline function ff(i:Int):Int return FL_FPR[i];
		var bodyL = a.newLabel();
		var bailL = fl.hasInLoopBail ? a.newLabel() : slowHdr;
		var locLabels = [for (_ in 0...fl.numLocalLabels) a.newLabel()];

		inline function emitLoadObjSlot(dst:Int, objR:Int, slot:Int) {
			if (slot < Val.OBJ_INLINE_N) {
				ldr64(dst, objR, Val.OBJ_INLINE + slot * 8);
			} else {
				ldr64(16, objR, Val.OBJ_OVERFLOW);
				ldr64(dst, 16, (slot - Val.OBJ_INLINE_N) * 8);
			}
		}
		inline function emitUnboxF64FromX0(fd:Int, failL:Int) {
			var isD = a.newLabel(), ok = a.newLabel();
			a.cmpR(true, 0, R_TMIN); a.bcond(Asm.LO, isD);
			a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, failL);
			a.scvtf(false, fd, 0);
			a.bLabel(ok);
			a.bind(isD);
			a.fmovFromGpr(fd, 0);
			a.bind(ok);
		}
		inline function emitFastOp(ins:FastIns, failL:Int) {
			switch ins.op {
				case FastOp.UNBOX_I32:
					loadVNoShadow(0, ins.b);
					a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, failL);
					a.movR(false, fg(ins.a), 0);

				case FastOp.UNBOX_F64:
					loadVNoShadow(0, ins.b);
					emitUnboxF64FromX0(ff(ins.a), failL);

				case FastOp.LOAD_I32_K:
					a.movI(false, fg(ins.a), ins.c, 0);

				case FastOp.LOAD_F64_K:
					var kv = Mem.getI64(p.consts, ins.c * 8);
					var bits = Val.isInt(kv) ? Mem.f64Bits((Val.asInt(kv) : Float)) : kv;
					movI64(0, bits);
					a.fmovFromGpr(ff(ins.a), 0);

				case FastOp.GUARD_LEN_I32:
					loadVNoShadow(0, ins.b);
					checkTag(0, 5); a.bcond(Asm.NE, failL);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, fg(ins.a), 0, Val.ARR_LEN);

				case FastOp.PRE_CMP_SKIP:
					var ivR = fg(ins.a), limR = fg(ins.b), ck = ins.c;
					// Prevent step overflow at INT_MAX / INT_MIN for inclusive loops
					if (ck == 1) {
						a.movI(false, 16, 2147483647, 0);
						a.cmpR(false, limR, 16); a.bcond(Asm.EQ, failL);
					} else if (ck == 3) {
						a.movI(false, 16, -2147483647 - 1, 0);
						a.cmpR(false, limR, 16); a.bcond(Asm.EQ, failL);
					}
					a.cmpR(false, ivR, limR);
					var skipCC = switch ck {
						case 0: Asm.GE; // !(iv < lim)
						case 1: Asm.GT; // !(iv <= lim)
						case 2: Asm.LE; // !(iv > lim)
						case _: Asm.LT; // !(iv >= lim)
					};
					a.bcond(skipCC, pcLabels[fl.exitPc]);

				case FastOp.GUARD_ARR:
					var arrV = ins.c & 0xFFFF;
					var mk = ins.c >>> 16;
					loadVNoShadow(0, arrV);
					checkTag(0, 5); a.bcond(Asm.NE, failL);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, 0, Val.ARR_KIND);
					a.cmpI(false, 16, mk); a.bcond(Asm.NE, failL);
					ldr64(fg(ins.a), 0, Val.ARR_DATA);
					if (ins.b >= 0) a.ldst(true, 4, false, false, fg(ins.b), 0, Val.ARR_LEN);

				case FastOp.GUARD_ARR_FROM_PTR:
					var lg = (ins.b & 0xFF) - 1;
					var parentArrV = ins.b >>> 8;
					var pParentR = fg(ins.c & 0xFF);
					var idxR = fg((ins.c >>> 8) & 0xFF);
					var mk = ins.c >>> 16;
					// Check 0 <= idxR < parentArr->len (unsigned compare)
					loadVNoShadow(0, parentArrV);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, 0, Val.ARR_LEN);
					a.cmpR(false, idxR, 16); a.bcond(Asm.HS, failL);
					// Load parentData[idxR * 8] -> check T_ARR & elemKind
					a.ldstR(true, 8, false, true, 0, pParentR, idxR, true, 6);
					checkTag(0, 5); a.bcond(Asm.NE, failL);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, 0, Val.ARR_KIND);
					a.cmpI(false, 16, mk); a.bcond(Asm.NE, failL);
					ldr64(fg(ins.a), 0, Val.ARR_DATA);
					if (lg >= 0) a.ldst(true, 4, false, false, fg(lg), 0, Val.ARR_LEN);

				case FastOp.GUARD_RANGE:
					var ivR = fg(ins.a & 0xFF);
					var limR = fg((ins.a >>> 8) & 0xFF);
					var incl = (ins.a >>> 16) & 1;
					var baseG = ins.b;
					var arrV = ins.c;
					// iv >= 0
					a.cmpI(false, ivR, 0); a.bcond(Asm.LT, failL);
					// x16 = (i64)lim + incl
					a.sxtw(16, limR);
					if (incl != 0) a.addSubI(0, true, 16, 16, 1);
					if (baseG >= 0) {
						var bR = fg(baseG);
						a.cmpI(false, bR, 0); a.bcond(Asm.LT, failL);
						a.sxtw(17, bR);
						a.addSubR(0, true, 16, 16, 17);
					}
					if (arrV < 0) {
						// Length is already in GPR fg(-(arrV + 1)) (zero-extended 32->64 via mov w0, wLen)
						a.movR(false, 0, fg(-(arrV + 1)));
					} else {
						// x0 = arr->len (unsigned 32->64)
						loadVNoShadow(0, arrV);
						a.logicI(0, true, 0, 0, -1, 0xFFFF);
						a.ldst(true, 4, false, false, 0, 0, Val.ARR_LEN);
					}
					a.cmpR(true, 16, 0); a.bcond(Asm.HI, failL);

				case FastOp.PTR_ADD_I32:
					var offR = fg(ins.c & 0xFF);
					var sh = ins.c >>> 8;
					a.sxtw(16, offR);
					a.addSubR(0, true, fg(ins.a), fg(ins.b), 16, 0, sh);

				case FastOp.GUARD_OBJ_SHAPE:
					loadVNoShadow(0, ins.b);
					checkTag(0, 4); a.bcond(Asm.NE, failL);
					a.logicI(0, true, fg(ins.a), 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, fg(ins.a), Val.OBJ_SHAPE_ID);
					if (ins.c < 4096) a.cmpI(false, 16, ins.c);
					else { a.movI(false, 17, ins.c, 0); a.cmpR(false, 16, 17); }
					a.bcond(Asm.NE, failL);

				case FastOp.GUARD_BUILTIN:
					var gslot = ins.a;
					var picIdx = ins.b;
					var expectPid = ins.c;
					var ic = p.propIcs.add(picIdx * Val.PIC_SIZE);
					var sid = Mem.getI32(ic, Val.PIC_WAYS);
					var sl = Mem.getI32(ic, Val.PIC_WAYS + 4);
					if (usesGlob) ldr64(0, R_GLOB, gslot * 8)
					else { ldr64(16, R_HELP, H_CONST_GLOBALS * 8); ldr64(0, 16, gslot * 8); }
					checkTag(0, 4); a.bcond(Asm.NE, failL);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, 0, Val.OBJ_SHAPE_ID);
					if (sid < 4096) a.cmpI(false, 16, sid);
					else { a.movI(false, 17, sid, 0); a.cmpR(false, 16, 17); }
					a.bcond(Asm.NE, failL);
					emitLoadObjSlot(0, 0, sl);
					checkTag(0, 6); a.bcond(Asm.NE, failL);
					a.logicI(0, true, 0, 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, 0, Val.FN_PROTO_ID);
					a.movI(false, 17, expectPid, 0);
					a.cmpR(false, 16, 17); a.bcond(Asm.NE, failL);

				case FastOp.F64_ADD: a.fop2(2, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_SUB: a.fop2(3, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_MUL: a.fop2(0, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_DIV: a.fop2(1, ff(ins.a), ff(ins.b), ff(ins.c));
				case FastOp.F64_SQRT: a.fop1(3, ff(ins.a), ff(ins.b));
				case FastOp.F64_ABS:  a.fop1(1, ff(ins.a), ff(ins.b));
				case FastOp.F64_NEG:  a.fop1(2, ff(ins.a), ff(ins.b));
				case FastOp.F64_MOV:  a.fmovR(ff(ins.a), ff(ins.b));
				case FastOp.I32_TO_F64: a.scvtf(false, ff(ins.a), fg(ins.b));

				case FastOp.I32_ADD: a.addSubR(0, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_ADD_OVF:
					a.addSubR(1, false, 0, fg(ins.b), fg(ins.c));
					a.bcond(Asm.VS, failL);
					a.movR(false, fg(ins.a), 0);
				case FastOp.I32_SUB: a.addSubR(2, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_SUB_OVF:
					a.addSubR(3, false, 0, fg(ins.b), fg(ins.c));
					a.bcond(Asm.VS, failL);
					a.movR(false, fg(ins.a), 0);
				case FastOp.I32_MUL: a.mul(false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_MUL_OVF:
					smull(16, fg(ins.b), fg(ins.c));
					a.sxtw(17, 16);
					a.cmpR(true, 16, 17); a.bcond(Asm.NE, failL);
					a.movR(false, fg(ins.a), 16);
				case FastOp.I32_ADDI:
					if (ins.c >= 0 && ins.c < 4096) {
						a.addSubI(1, false, 0, fg(ins.b), ins.c);
					} else if (ins.c < 0 && -ins.c < 4096) {
						a.addSubI(3, false, 0, fg(ins.b), -ins.c);
					} else {
						a.movI(false, 16, ins.c, 0);
						a.addSubR(1, false, 0, fg(ins.b), 16);
					}
					a.bcond(Asm.VS, failL);
					a.movR(false, fg(ins.a), 0);
				case FastOp.I32_BAND: a.logicR(0, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_BOR:  a.logicR(1, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_BXOR: a.logicR(2, false, fg(ins.a), fg(ins.b), fg(ins.c));
				case FastOp.I32_SHL:  a.dp2(2, false, fg(ins.a), fg(ins.b), fg(ins.c)); // lslv
				case FastOp.I32_SAR:  a.dp2(4, false, fg(ins.a), fg(ins.b), fg(ins.c)); // asrv
				case FastOp.I32_MOV:  a.movR(false, fg(ins.a), fg(ins.b));
				case FastOp.I32_MOD_POS:
					a.cmpI(false, fg(ins.b), 0); a.bcond(Asm.LT, failL);
					a.cmpI(false, fg(ins.c), 0); a.bcond(Asm.LE, failL);
					a.dp2(1, false, 0, fg(ins.b), fg(ins.c)); // sdiv
					a.msub(false, fg(ins.a), 0, fg(ins.c), fg(ins.b));

				case FastOp.GUARD_IDX:
					a.cmpR(false, fg(ins.a), fg(ins.b));
					a.bcond(Asm.HS, failL);

				case FastOp.ARR_LOAD_F64:
					var idxR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_HOLEY) {
						a.ldstR(true, 8, false, true, 0, fg(ins.b), idxR, true, 6);
						emitUnboxF64FromX0(ff(ins.a), failL);
					} else {
						a.ldstR(true, 8, false, true, ff(ins.a), fg(ins.b), idxR, true, 6);
					}

				case FastOp.ARR_STORE_F64:
					var faR = ff(ins.c & 0xFF);
					a.ldstR(false, 8, false, true, faR, fg(ins.a), fg(ins.b), true, 6);

				case FastOp.ARR_LOAD_I32:
					var idxR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_U8) {
						a.ldstR(true, 1, false, false, fg(ins.a), fg(ins.b), idxR, false, 6);
					} else if (mk == Val.ELEM_HOLEY) {
						a.ldstR(true, 8, false, true, 0, fg(ins.b), idxR, true, 6);
						a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, failL);
						a.movR(false, fg(ins.a), 0);
					} else {
						a.ldstR(true, 4, false, false, fg(ins.a), fg(ins.b), idxR, true, 6);
					}

				case FastOp.ARR_STORE_I32:
					var gaR = fg(ins.c & 0xFF);
					var mk = ins.c >>> 8;
					if (mk == Val.ELEM_U8) {
						a.ldstR(false, 1, false, false, gaR, fg(ins.a), fg(ins.b), false, 6);
					} else if (mk == Val.ELEM_HOLEY) {
						a.movR(false, 0, gaR);
						a.logicR(1, true, 0, 0, R_TINT);
						a.ldstR(false, 8, false, true, 0, fg(ins.a), fg(ins.b), true, 6);
					} else {
						a.ldstR(false, 4, false, false, gaR, fg(ins.a), fg(ins.b), true, 6);
					}

				case FastOp.ARR_LOAD_OBJ:
					var idxR = fg(ins.c & 0xFF);
					var sid = ins.c >>> 8;
					a.ldstR(true, 8, false, true, 0, fg(ins.b), idxR, true, 6);
					checkTag(0, 4); a.bcond(Asm.NE, failL);
					a.logicI(0, true, fg(ins.a), 0, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 16, fg(ins.a), Val.OBJ_SHAPE_ID);
					if (sid < 4096) a.cmpI(false, 16, sid);
					else { a.movI(false, 17, sid, 0); a.cmpR(false, 16, 17); }
					a.bcond(Asm.NE, failL);

				case FastOp.GUARD_PTR_NE:
					a.cmpR(true, fg(ins.a), fg(ins.b));
					a.bcond(Asm.EQ, failL);

				case FastOp.GUARD_OBJ_NUM:
					emitLoadObjSlot(0, fg(ins.a), ins.c);
					var okN = a.newLabel();
					a.cmpR(true, 0, R_TMIN); a.bcond(Asm.LO, okN);
					a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, failL);
					a.bind(okN);

				case FastOp.OBJ_LOAD_F64:
					emitLoadObjSlot(0, fg(ins.b), ins.c);
					emitUnboxF64FromX0(ff(ins.a), failL);

				case FastOp.OBJ_LOAD_F64_UC:
					emitLoadObjSlot(0, fg(ins.b), ins.c);
					var isD = a.newLabel(), ok = a.newLabel();
					a.cmpR(true, 0, R_TMIN); a.bcond(Asm.LO, isD);
					a.scvtf(false, ff(ins.a), 0);
					a.bLabel(ok);
					a.bind(isD);
					a.fmovFromGpr(ff(ins.a), 0);
					a.bind(ok);

				case FastOp.OBJ_LOAD_I32:
					emitLoadObjSlot(0, fg(ins.b), ins.c);
					a.cmpR(true, 0, R_TINT); a.bcond(Asm.LO, failL);
					a.movR(false, fg(ins.a), 0);

				case FastOp.OBJ_STORE_F64:
					if (ins.b < Val.OBJ_INLINE_N) {
						strD(ff(ins.c), fg(ins.a), Val.OBJ_INLINE + ins.b * 8);
					} else {
						ldr64(16, fg(ins.a), Val.OBJ_OVERFLOW);
						strD(ff(ins.c), 16, (ins.b - Val.OBJ_INLINE_N) * 8);
					}

				case FastOp.LOCAL_LABEL:
					a.bind(locLabels[ins.a]);

				case FastOp.F64_CMP_JMP:
					var lbl = locLabels[ins.c & 0xFFFF];
					var ck = ins.c >>> 16;
					a.fcmp(ff(ins.a), ff(ins.b));
					var cond = switch ck {
						case 0: Asm.MI; // lt (NaN->false)
						case 1: Asm.LS; // le (NaN->false)
						case 2: Asm.GT; // gt (NaN->false)
						case 3: Asm.GE; // ge (NaN->false)
						case 4: Asm.PL; // !(lt) (NaN->true)
						case 5: Asm.HI; // !(le) (NaN->true)
						case 6: Asm.LE; // !(gt) (NaN->true)
						case _: Asm.LT; // !(ge) (NaN->true)
					};
					a.bcond(cond, lbl);

				case FastOp.I32_CMP_JMP:
					var lbl = locLabels[ins.c & 0xFFFF];
					var ck = ins.c >>> 16;
					a.cmpR(false, fg(ins.a), fg(ins.b));
					var cond = switch ck {
						case 0: Asm.LT;
						case 1: Asm.LE;
						case 2: Asm.GT;
						case 3: Asm.GE;
						case 4: Asm.EQ;
						case _: Asm.NE;
					};
					a.bcond(cond, lbl);

				case _:
			}
		}

		// 1. Preheader guards (any failure -> slowHdr)
		for (ins in fl.preOps) emitFastOp(ins, slowHdr);

		// 2. Tight unboxed fast loop body
		a.bind(bodyL);
		for (ins in fl.bodyOps) emitFastOp(ins, bailL);

		// 3. Induction step + backedge compare
		var ivR = fg(fl.ivGpr);
		var limR = fg(fl.limGpr);
		if (fl.ivStep > 0) a.addSubI(0, false, ivR, ivR, fl.ivStep)
		else a.addSubI(2, false, ivR, ivR, -fl.ivStep);
		a.cmpR(false, ivR, limR);
		var backCC = switch fl.cmpKind {
			case 0: Asm.LT;
			case 1: Asm.LE;
			case 2: Asm.GT;
			case _: Asm.GE;
		};
		a.bcond(backCC, bodyL);

		// 4. Normal exit: re-box live modified JS vregs and jump to exitPc!
		inline function emitWriteBack(writes:Array<LiveOut>) {
			for (w in writes) {
				if (w.isF64) {
					var fR = ff(w.reg);
					a.fcmp(fR, fR);
					a.fmovToGpr(0, fR);
					movI64(16, Val.CANON_NAN());
					a.csel(true, 0, 16, 0, Asm.VS);
					storeV(w.jsVreg, 0);
				} else {
					a.logicR(1, true, 0, fg(w.reg), R_TINT);
					storeV(w.jsVreg, 0);
				}
			}
		}
		emitWriteBack(fl.exitWrites);
		a.bLabel(pcLabels[fl.exitPc]);

		// 5. Cold in-loop bailout stub (re-box pre-step live vars & resume at slowHdr!)
		if (fl.hasInLoopBail) {
			addCold(() -> {
				a.bind(bailL);
				emitWriteBack(fl.bailWrites);
				a.bLabel(slowHdr);
			});
		}
	}
}
