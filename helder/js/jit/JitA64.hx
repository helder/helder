package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.RegExpRt;
import helder.js.Rt;
import helder.js.Val;
import helder.js.Vm;
#if (hxmc.arch != "x86_64")
import helder.js.jit.SsaA64;
#end
import helder.js.jit.SsaIr;
import helder.js.jit.JitMem;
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
			var fl = Mem.getI32(sa, Val.STR_FLAGS) | Mem.getI32(sb, Val.STR_FLAGS);
			if ((fl & Val.STR_FLAG_ROPE) != 0) {
				// a leaf: no flattening (it allocates); canonical encodings, so differing ones mean differing content
				if (((Mem.getI32(sa, Val.STR_FLAGS) ^ Mem.getI32(sb, Val.STR_FLAGS)) & Val.STR_FLAG_UTF16) != 0) return 0;
				return Heap.ropeEqNoGc(sa, sb) ? 1 : 0;
			}
			var u16a = (Mem.getI32(sa, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) != 0;
			var u16b = (Mem.getI32(sb, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) != 0;
			var da = sa.add(Val.STR_DATA), db = sb.add(Val.STR_DATA);
			if (u16a == u16b) {
				// same encoding: compare the bytes, 8 at a time
				var n = u16a ? la * 2 : la, i = 0;
				while (i + 8 <= n) {
					if (Mem.getI64(da, i) != Mem.getI64(db, i)) return 0;
					i += 8;
				}
				while (i < n) {
					if (Mem.getU8(da, i) != Mem.getU8(db, i)) return 0;
					i++;
				}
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

	@:hxmc.callback @:hxmc.unsafe
	public static function hPowF64(a:Float, b:Float):Float {
		if ((a == 1.0 || a == -1.0) && !Math.isFinite(b) && b == b) return Math.NaN;
		return Math.pow(a, b);
	}

	@:hxmc.callback @:hxmc.unsafe
	public static function hModF64(a:Float, b:Float):Float return Rt.numMod(a, b);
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
	public static inline var H_GLOB_GET   = 32; // (slot, forTypeof) a global binding whose slot is HOLE: Rt.globalGetSlow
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
	public static inline var H_DEOPT_EXIT          = 67; // (save area, table) a Tier-2 deopt exit: see Deopt.exit
	public static inline var H_REGEXP              = 70;
	public static inline var H_RX_EXEC             = 71;
	public static inline var H_STR_REPLACE         = 72;
	public static inline var H_WB_STUB             = 73;
	public static inline var H_POW_F64             = 74;
	public static inline var H_MOD_F64             = 75;
	public static inline var H_STR_ADD             = 76;
	public static inline var H_NEW_OBJ_N           = 77;
	public static inline var H_STR_ADD3            = 78;
	public static inline var H_NEW_ARR_LEN         = 79;
	public static inline var H_STR_SPLIT           = 80;
	public static inline var H_STR_MATCH           = 81;
	public static inline var H_ARR_GROW            = 82;
	public static inline var H_STR_ADD_INT         = 83;
	public static inline var H_STR_ADD_STR         = 84;
	public static inline var H_TO_PROPKEY          = 85;
	public static inline var H_DEF_METH_COMP       = 86;
	public static inline var H_ITER_CLOSE          = 87;
	public static inline var H_TIER_UP             = 88; // (pid) from a Tier-1 prologue every 1024 calls
	public static inline var H_NEW_CLOSURE         = 89; // (childPid) -> Fn with an empty upvals array, for Tier 2 to fill
	public static inline var H_OSR_T2              = 90; // (regs, fn, pid, loopPc) from a Tier-1 loop header: see hOsrT2
	public static inline var H_TO_INT32_VAL        = 92; // (v) ToInt32(v) as a value (H_TO_INT32 returns a raw int, for Tier 1)
	public static inline var H_GUARD_SLOT          = 93; // (obj*, PropIC, slot | mode << 24) -> 1/0: see hGuardSlot
	public static inline var H_NEW_CTOR_OBJ        = 94; // (newTarget fn) the object `new` makes for it, its prototype made first if need be
	public static inline var H_STR_FLAT            = 95; // stub: rope in R11 (x64) / x16 (ARM64) -> its flat copy there (Heap.ropeFlat); keeps every other register
	public static inline var H_GLOB_SET            = 96; // (slot, val, strict) a store to a global not in GLOB_MANY (or an accessor or read-only one): see hGlobSet
	public static inline var H_DEF_ELEM            = 97; // (obj, key, val) a computed key of an object literal: Rt.defineElem
	public static inline var H_TOTAL               = 98;

	// Tier 1 enters Tier 2 at a loop header once the loop has run this many times in one call
	public static inline var OSR_T2_ITERS = 2000;
	// ... and the interpreter, in a function with a try (which Tier 1 does not compile), after this many
	public static inline var OSR_CATCH_ITERS = 1000;
	// hOsrT2's result when it ran nothing (not a value JS code produces)
	public static inline function OSR_NONE():I64 return Val.TAG_SPEC() | (0x4F5352 : I64);

	public static var helpersTable:Ptr = Ptr.nil();
	// Fast entry of a function whose code has none of its own (Tier 1, or Tier 2 without one): builds
	// the register file the standard entry takes and calls FM_ENTRY (x64 SysV and ARM64; nil on Win64)
	public static var fastAdapter:Ptr = Ptr.nil();

	// FM_FAST_ENTRY after FM_ENTRY changed: the fast entry of that code, else the adapter when FM_ENTRY
	// is set and the function takes this, at most 4 arguments and no `arguments`, else nil
	public static function syncFastEntry(p:Proto) {
		var e = Mem.getPtr(p.meta, Val.FM_ENTRY);
		var f = Ptr.nil();
		if (!e.isNull()) {
			if (e == p.t2Code) f = p.t2Fast;
			if (f.isNull() && !fastAdapter.isNull() && p.argCount <= 4 && !p.virtualArgs && p.funcKind == 0) f = fastAdapter;
		}
		Mem.setPtr(p.meta, Val.FM_FAST_ENTRY, f);
	}
	public static var compileCount:Int = 0;
	public static var compileMs:Float = 0.0;
	public static var totalCodeBytes:Int = 0;
	// Tier-2 code (--stats): bodies installed, their bytes, the bytes after the epilogue (the cold tail),
	// those of the deopt exits in it, the deopts with an exit, and the bytes of deopt tables (outside the code)
	public static var t2Count:Int = 0;
	public static var t2Bytes:Int = 0;
	public static var t2ColdBytes:Int = 0;
	public static var t2DeoptBytes:Int = 0;
	public static var t2Deopts:Int = 0;
	public static var t2TableBytes:Int = 0;
	public static function noteT2Code(bytes:Int, cold:Int, deopt:Int, deopts:Int, table:Int) {
		t2Count++;
		t2Bytes += bytes;
		t2ColdBytes += cold;
		t2DeoptBytes += deopt;
		t2Deopts += deopts;
		t2TableBytes += table;
	}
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
		Mem.setPtr(helpersTable, H_GLOB_GET * 8, Callback.addr(hGlobGet));
		Mem.setPtr(helpersTable, H_ARR_PUSH * 8, Callback.addr(hArrPush));
		Mem.setPtr(helpersTable, H_ARR_POP * 8, Callback.addr(hArrPop));
		Mem.setPtr(helpersTable, H_HEAP_ALLOC * 8, Callback.addr(hHeapAlloc));
		Mem.setPtr(helpersTable, H_COMPILE_FN * 8, Callback.addr(hCompileFn));
		Mem.setPtr(helpersTable, H_NEW_CELL * 8, Callback.addr(hNewCell));
		Mem.setPtr(helpersTable, H_CLOSE_LOC * 8, Callback.addr(hCloseLoc));
		Mem.setPtr(helpersTable, H_GLOB_DECL * 8, Callback.addr(hGlobDecl));
		Mem.setPtr(helpersTable, H_GLOB_SET * 8, Callback.addr(hGlobSet));
		Mem.setPtr(helpersTable, H_DEF_ELEM * 8, Callback.addr(hDefElem));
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
		Mem.setPtr(helpersTable, H_TIER_UP * 8, Callback.addr(hTierUp));
		Mem.setPtr(helpersTable, H_CHECK_CTOR * 8, Callback.addr(hCheckCtor));
		Mem.setPtr(helpersTable, H_THROW_CTOR_RET * 8, Callback.addr(hThrowCtorRet));
		Mem.setPtr(helpersTable, H_GET_SUPER_VAL * 8, Callback.addr(hGetSuperVal));
		Mem.setPtr(helpersTable, H_MATH_SIN * 8, Callback.addr(JitLeaf.hMathSin));
		Mem.setPtr(helpersTable, H_MATH_COS * 8, Callback.addr(JitLeaf.hMathCos));
		Mem.setPtr(helpersTable, H_REGEXP * 8, Callback.addr(hRegExp));
		Mem.setPtr(helpersTable, H_RX_EXEC * 8, Callback.addr(hRxExec));
		Mem.setPtr(helpersTable, H_STR_REPLACE * 8, Callback.addr(hStrReplace));
		Mem.setPtr(helpersTable, H_POW_F64 * 8, Callback.addr(JitLeaf.hPowF64));
		Mem.setPtr(helpersTable, H_MOD_F64 * 8, Callback.addr(JitLeaf.hModF64));
		Mem.setPtr(helpersTable, H_STR_ADD * 8, Callback.addr(hStrAdd));
		Mem.setPtr(helpersTable, H_NEW_OBJ_N * 8, Callback.addr(hNewObjN));
		Mem.setPtr(helpersTable, H_STR_ADD3 * 8, Callback.addr(hStrAdd3));
		Mem.setPtr(helpersTable, H_NEW_ARR_LEN * 8, Callback.addr(hNewArrLen));
		Mem.setPtr(helpersTable, H_STR_SPLIT * 8, Callback.addr(hStrSplit));
		Mem.setPtr(helpersTable, H_STR_MATCH * 8, Callback.addr(hStrMatch));
		Mem.setPtr(helpersTable, H_ARR_GROW * 8, Callback.addr(hArrGrow));
		Mem.setPtr(helpersTable, H_STR_ADD_INT * 8, Callback.addr(hStrAddInt));
		Mem.setPtr(helpersTable, H_STR_ADD_STR * 8, Callback.addr(hStrAddStr));
		Mem.setPtr(helpersTable, H_TO_PROPKEY * 8, Callback.addr(hToPropKey));
		Mem.setPtr(helpersTable, H_DEF_METH_COMP * 8, Callback.addr(hDefMethComp));
		Mem.setPtr(helpersTable, H_ITER_CLOSE * 8, Callback.addr(hIterClose));
		Mem.setPtr(helpersTable, H_NEW_CLOSURE * 8, Callback.addr(hNewClosure));
		Mem.setPtr(helpersTable, H_OSR_T2 * 8, Callback.addr(hOsrT2));
		Mem.setPtr(helpersTable, H_TO_INT32_VAL * 8, Callback.addr(hToInt32Val));
		Mem.setPtr(helpersTable, H_GUARD_SLOT * 8, Callback.addr(hGuardSlot));
		Mem.setPtr(helpersTable, H_NEW_CTOR_OBJ * 8, Callback.addr(hNewCtorObj));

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
		Mem.setPtr(helpersTable, H_DEOPT_EXIT * 8, Callback.addr(Deopt.exit));
		Mem.setPtr(helpersTable, H_WB_STUB * 8, Gc.wbStub);
		if (strFlatStub.isNull()) strFlatStub = emitStrFlatStub();
		Mem.setPtr(helpersTable, H_STR_FLAT * 8, strFlatStub);
	}

	static var strFlatStub:Ptr = Ptr.nil();

	// H_STR_FLAT: flattens the rope in R11 (x64) / x16 (ARM64) and leaves its flat copy there, keeping every
	// other register (all GPRs, the low halves of the FP registers), so that string fast paths can call it from
	// their cold code like the write-barrier stub.
	static function emitStrFlatStub():Ptr {
		if (!JitMem.isAvailable()) return Ptr.nil();
		var cb = JitMem.codeAddr(Callback.addr(hStrFlat).toI64());
		#if (hxmc.arch != "x86_64")
		if (JitMem.isArm64()) {
			var a = new hxmc.a64.Asm();
			var SP = hxmc.a64.Asm.SP;
			// x0..x15, x17, x30 (144 bytes) + d0..d7, d16..d31 (192 bytes)
			a.pair(false, 0, 1, SP, -336, 1);
			var r = 2;
			while (r < 16) { a.pair(false, r, r + 1, SP, r * 8, 0); r += 2; }
			a.pair(false, 17, 30, SP, 128, 0);
			for (i in 0...8) a.b.u32(0xFD000000 | ((((144 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | i); // str d(i)
			for (i in 0...16) a.b.u32(0xFD000000 | ((((208 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (16 + i)); // str d(16+i)
			a.movR(true, 0, 16);
			a.movz(true, 17, (cb & (0xFFFF : I64)).toInt(), 0);
			a.movk(true, 17, ((cb >>> 16) & (0xFFFF : I64)).toInt(), 1);
			a.movk(true, 17, ((cb >>> 32) & (0xFFFF : I64)).toInt(), 2);
			a.movk(true, 17, ((cb >>> 48) & (0xFFFF : I64)).toInt(), 3);
			a.blr(17);
			a.movR(true, 16, 0);
			for (i in 0...16) a.b.u32(0xFD400000 | ((((208 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | (16 + i)); // ldr d(16+i)
			for (i in 0...8) a.b.u32(0xFD400000 | ((((144 + i * 8) >>> 3) & 0xFFF) << 10) | (31 << 5) | i); // ldr d(i)
			a.pair(true, 17, 30, SP, 128, 0);
			r = 14;
			while (r >= 2) { a.pair(true, r, r + 1, SP, r * 8, 0); r -= 2; }
			a.pair(true, 0, 1, SP, 336, 2);
			a.ret();
			a.finish(0, "strFlatStub");
			return JitMem.emitRawBytes(a.b.b, a.b.len);
		}
		#end
		#if (hxmc.arch != "arm64")
		if (JitMem.isX64()) {
			var a = new hxmc.x64.Asm();
			var isWin = hxmc.Platform.os() == 2;
			var gprs = [hxmc.x64.Asm.RAX, hxmc.x64.Asm.RCX, hxmc.x64.Asm.RDX, hxmc.x64.Asm.RSI, hxmc.x64.Asm.RDI, hxmc.x64.Asm.R8, hxmc.x64.Asm.R9, hxmc.x64.Asm.R10];
			for (g in gprs) a.push(g);
			// entered with RSP = 8 mod 16; 8 pushes keep that: 8 more bytes, XMM0..XMM15, Win64 shadow space
			var xmmOff = isWin ? 32 : 0;
			var spSub = 8 + 128 + xmmOff;
			a.aluRI(hxmc.x64.Asm.SUB, 8, hxmc.x64.Asm.RSP, spSub);
			for (i in 0...16) a.movsdMR(new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RSP, xmmOff + i * 8), i);
			a.movRR(8, isWin ? hxmc.x64.Asm.RCX : hxmc.x64.Asm.RDI, hxmc.x64.Asm.R11);
			a.movRI64(hxmc.x64.Asm.RAX, cb.toInt(), (cb >>> 32).toInt());
			a.callR(hxmc.x64.Asm.RAX);
			a.movRR(8, hxmc.x64.Asm.R11, hxmc.x64.Asm.RAX);
			for (i in 0...16) a.movsdRM(i, new hxmc.x64.Asm.Mem(hxmc.x64.Asm.RSP, xmmOff + i * 8));
			a.aluRI(hxmc.x64.Asm.ADD, 8, hxmc.x64.Asm.RSP, spSub);
			var i = gprs.length - 1;
			while (i >= 0) { a.pop(gprs[i]); i--; }
			a.ret();
			a.finish(0);
			return JitMem.emitRawBytes(a.b.b, a.b.len);
		}
		#end
		return Ptr.nil();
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

	// fastAdapter (ARM64): entered like a Tier-2 fast entry (x0 = 0, x1 = Fn*, x2 = this, x3..x6 = arguments
	// 0..3, as many as the function takes), it builds the register file of the standard entry on its own
	// frame (locals undefined, room for 4 arguments) and calls FM_ENTRY with x0 = that file.
	static function emitFastAdapter():Ptr {
		var a = new Asm();
		a.pair(false, 29, 30, Asm.SP, -16, 1);
		a.movSp(29, Asm.SP);
		a.ldst(true, 8, false, true, 16, 1, Val.FN_META);
		a.ldst(true, 4, false, false, 17, 16, Val.FM_FRAME_BYTES); // 16-aligned
		a.movSp(9, Asm.SP);
		a.addSubR(2, true, 9, 9, 17);
		a.addSubI(2, true, 9, 9, 32);
		a.movSp(Asm.SP, 9);
		a.pair(false, 3, 4, Asm.SP, 0, 0);
		a.pair(false, 5, 6, Asm.SP, 16, 0);
		a.ldst(true, 4, false, false, 10, 16, Val.FM_ARG_COUNT);
		a.ldst(true, 4, false, false, 11, 16, Val.FM_LOCAL_CNT);
		var u = Val.UNDEF();
		a.movI(true, 12, u.toInt(), (u >>> 32).toInt());
		var loop = a.newLabel(), done = a.newLabel();
		a.bind(loop);
		a.cmpR(false, 10, 11);
		a.bcond(Asm.HS, done);
		a.ldstR(false, 8, false, true, 12, Asm.SP, 10, true, 3);
		a.addSubI(0, false, 10, 10, 1);
		a.bLabel(loop);
		a.bind(done);
		a.ldst(true, 4, false, false, 10, 16, Val.FM_THIS_REG);
		a.ldstR(false, 8, false, true, 2, Asm.SP, 10, true, 3);
		a.movSp(0, Asm.SP);
		a.ldst(true, 8, false, true, 17, 16, Val.FM_ENTRY);
		a.blr(17);
		a.movSp(Asm.SP, 29);
		a.pair(true, 29, 30, Asm.SP, 16, 2);
		a.ret();
		a.finish(0, "fastAdapter");
		return JitMem.emitRawBytes(a.b.b, a.b.len);
	}

	public static var recompileOneFn:(Proto, Bool) -> Void = null;

	public static function init() {
		if (!JitMem.isAvailable() || !JitMem.isArm64()) return;
		initHelpers();
		Vm.jitHelpers = helpersTable;
		Vm.jitEntryTramp = emitEntryTramp();
		fastAdapter = emitFastAdapter();
		Vm.jitCompileFn = compileFn;
		Vm.jitCompileOsr = compileOsr;
		Vm.jitMaybeRecompile = maybeRecompile;
		recompileOneFn = maybeRecompileOne;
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
			s = s * 31 + Mem.getI32(p.callIcs, i * Val.CIC_SIZE + Val.CIC_SHAPE);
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
					var sh = Mem.getI32(cic, Val.CIC_SHAPE);
					if (sh > 0) tryCallee(sh - 1);
				} else if (cpid == -2) {
					var pn = Mem.getI32(cic, Val.CIC_POLY_N);
					if (pn > 4) pn = 4;
					for (k in 0...pn) tryCallee(Mem.getI32(cic, Val.CIC_POLY_PIDS + k * 4));
				}
			}
		}
		maybeRecompileOne(p);
	}

	static function maybeRecompileOne(p:Proto, force:Bool = false) {
		if (p.recompileCount >= 6 || Mem.getI32(p.meta, Val.FM_JIT_STATE) != 1) return;
		var cs = computeIcChecksum(p);
		var trySsa = SsaBuilder.enabled && p.deoptCount < 10 && SsaBuilder.canCompile(p);
		if (!force && cs == p.icChecksum && (p.isTier2 || !trySsa)) return;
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
		if (ptr.isNull() && !p.virtualArgs && !p.hasCatch) {
			var c = new JitA64(p, -1);
			ptr = c.build();
			if (!ptr.isNull()) {
				p.tier1Entry = ptr;
			}
		}
		compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
		if (!ptr.isNull()) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, ptr);
			syncFastEntry(p);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
			compileCount++;
		} else {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
		}
	}

	// ---- @:hxmc.callback C-ABI slow-path helpers ----

	@:hxmc.callback static function hAdd(a:I64, b:I64):I64 { prof(0); return Rt.addVals(a, b); }
	@:hxmc.callback static function hNewArrLen(nVal:I64):I64 {
		if (Val.isInt(nVal)) {
			var len = Val.asInt(nVal);
			if (len > 0) return Val.ofArr(Heap.newArrHoley(len, Rt.arrProto));
			if (len == 0) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, Rt.arrProto));
			return Rt.throwError("RangeError", "Invalid array length");
		}
		if (Val.isDbl(nVal)) {
			var len = Rt.toInt32(nVal);
			if (len < 0) return Rt.throwError("RangeError", "Invalid array length");
			if (len == 0) return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, Rt.arrProto));
			return Val.ofArr(Heap.newArrHoley(len, Rt.arrProto));
		}
		var a = Heap.newArr(0, 1, Val.ELEM_INT, Rt.arrProto);
		Heap.arrPush(a, nVal);
		return Val.ofArr(a);
	}
	@:hxmc.callback static function hStrAdd3(a:I64, b:I64, c:I64):I64 {
		prof(0);
		var s = Heap.concatStr3(a, b, c);
		if (!s.isNull()) return Val.ofStr(s);
		var ab = Rt.addVals(a, b);
		if (ab == Val.EXC()) return Val.EXC();
		return Rt.addVals(ab, c);
	}
	@:hxmc.callback static function hStrAdd(a:I64, b:I64):I64 {
		prof(0);
		if (Val.isStr(a)) {
			if (Val.isStr(b)) return Val.ofStr(Heap.concatStr(Val.asPtr(a), Val.asPtr(b)));
			if (Val.isInt(b)) {
				var r = Heap.concatStrInt(Val.asPtr(a), Val.asInt(b));
				return Val.ofStr(!r.isNull() ? r : Heap.concatStr(Val.asPtr(a), Rt.intToStrPtr(Val.asInt(b))));
			}
			if (Val.isDbl(b)) {
				var f = Val.asDbl(b);
				if (f >= -2147483648.0 && f <= 2147483647.0) {
					var iv = Std.int(f);
					if ((iv : Float) == f) {
						var r = Heap.concatStrInt(Val.asPtr(a), iv);
						if (!r.isNull()) return Val.ofStr(r);
					}
				}
			}
		} else if (Val.isStr(b) && Val.isInt(a)) {
			var r = Heap.concatIntStr(Val.asInt(a), Val.asPtr(b));
			return Val.ofStr(!r.isNull() ? r : Heap.concatStr(Rt.intToStrPtr(Val.asInt(a)), Val.asPtr(b)));
		}
		return Rt.addSlow(a, b);
	}
	@:hxmc.callback static function hSub(a:I64, b:I64):I64 { prof(1); return Rt.subVals(a, b); }
	@:hxmc.callback static function hMul(a:I64, b:I64):I64 { prof(2); return Rt.mulVals(a, b); }
	@:hxmc.callback static function hDiv(a:I64, b:I64):I64 { prof(3); return Rt.divVals(a, b); }
	@:hxmc.callback static function hMod(a:I64, b:I64):I64 { prof(4); return Rt.modVals(a, b); }
	@:hxmc.callback static function hPow(a:I64, b:I64):I64 { prof(5); return Val.ofNum(Math.pow(Rt.toNum(a), Rt.toNum(b))); }
	@:hxmc.callback static function hToInt32(v:I64):Int { prof(6); return Rt.toInt32(v); }
	@:hxmc.callback static function hStrFlat(s:Ptr):Ptr return Heap.ropeFlat(s);
	@:hxmc.callback static function hToInt32Val(v:I64):I64 {
		var r = Rt.toInt32(v);
		return Rt.hasExc ? Val.EXC() : Val.ofInt(r);
	}
	@:hxmc.callback static function hToNum(v:I64):I64 {
		prof(7);
		if (Val.isNum(v)) return v;
		var f = Rt.toNum(v);
		return Rt.hasExc ? Val.EXC() : Val.ofNum(f);
	}
	@:hxmc.callback static function hTruthy(v:I64):Int { prof(8); return Rt.truthy(v) ? 1 : 0; }
	@:hxmc.callback static function hStrictEq(a:I64, b:I64):Int { prof(9); return Rt.strictEq(a, b) ? 1 : 0; }
	@:hxmc.callback static function hLooseEq(a:I64, b:I64):Int { prof(10); var r = Rt.looseEq(a, b); return Rt.hasExc ? -1 : (r ? 1 : 0); }
	@:hxmc.callback static function hRelCmp(a:I64, b:I64, op:Int):Int { prof(11); if (Val.isStr(a) && Val.isStr(b)) return Rt.strRel(a, b, op) ? 1 : 0; var r = Rt.relCmp(a, b, op); return Rt.hasExc ? -1 : (r ? 1 : 0); }
	static function triggerIcReopt(op:Proto) {
		op.icDirty = false;
		op.icDirtyHits = 0;
		if (recompileOneFn == null) return;
		if (op.isTier2 && op.icReoptCount < 3) {
			op.icReoptCount++;
			if (SsaBuilder.trace) Sys.stderr().writeString('[ic-reopt] ${op.name}#${op.id}\n');
			recompileOneFn(op, true);
		}
		if (op.inlinedInto != null) {
			for (cid in op.inlinedInto) {
				if (cid >= 0 && cid < Ir.protos.length) {
					var cp = Ir.protos[cid];
					if (cp.isTier2 && cp.icReoptCount < 3) {
						cp.icReoptCount++;
						if (SsaBuilder.trace) Sys.stderr().writeString('[ic-reopt-caller] ${cp.name}#${cp.id} (from ${op.name}#${op.id})\n');
						recompileOneFn(cp, true);
					}
				}
			}
		}
	}

	static function noteIcHit(ownerPid:Int, changed:Bool) {
		if (ownerPid >= 0 && ownerPid < Ir.protos.length) {
			var op = Ir.protos[ownerPid];
			if (changed) {
				if ((op.isTier2 && op.icReoptCount < 3) || op.inlinedInto != null) {
					op.icDirty = true;
					op.icDirtyHits = 0;
				}
			} else if (op.icDirty) {
				op.icDirtyHits++;
				if (op.icDirtyHits == 32) triggerIcReopt(op);
			} else if (!op.isTier2 && op.deoptCount < 10 && op.recompileCount < 6 && SsaBuilder.enabled) {
				op.icDirtyHits++;
				if (op.icDirtyHits == 64 && Mem.getI32(op.meta, Val.FM_JIT_STATE) == 1) {
					op.icDirtyHits = 0;
					recompileOneFn(op, true);
				}
			}
		}
	}

	@:hxmc.callback static function hGetProp(v:I64, ic:Ptr):I64 {
		prof(12);
		if (profile) {
			var k = Heap.toHx(Mem.getPtr(ic, Val.PIC_NAME)) + "(t=" + Val.tagOf(v) + ",cnt=" + Mem.getI32(ic, Val.PIC_COUNT) + ")";
			var prev = profProps.get(k);
			profProps.set(k, prev == null ? 1 : prev + 1);
		}
		var oldCnt = Mem.getI32(ic, Val.PIC_COUNT);
		var r = Rt.getPropIC(v, ic);
		noteIcHit(Mem.getI32(ic, Val.PIC_OWNER), Mem.getI32(ic, Val.PIC_COUNT) != oldCnt);
		return r;
	}
	@:hxmc.callback static function hSetProp(v:I64, ic:Ptr, val:I64):I64 {
		prof(13);
		if (profile) {
			var k = "SP:" + Heap.toHx(Mem.getPtr(ic, Val.PIC_NAME)) + "(t=" + Val.tagOf(v) + ",cnt=" + Mem.getI32(ic, Val.PIC_COUNT) + ",ow=" + Mem.getI32(ic, Val.PIC_OWNER) + ")";
			var prev = profProps.get(k);
			profProps.set(k, prev == null ? 1 : prev + 1);
		}
		var oldCnt = Mem.getI32(ic, Val.PIC_COUNT);
		var r = Rt.setPropIC(v, ic, val);
		noteIcHit(Mem.getI32(ic, Val.PIC_OWNER), Mem.getI32(ic, Val.PIC_COUNT) != oldCnt);
		return r;
	}
	@:hxmc.callback static function hGetElem(o:I64, k:I64, eic:Ptr):I64 {
		prof(14);
		var oldK = eic.isNull() ? 0 : Mem.getI32(eic, Val.EIC_KINDS);
		if (profile) {
			var ak = Val.isArr(o) ? Mem.getI32(Val.asPtr(o), Val.ARR_KIND) : -1;
			var ow = eic.isNull() ? -1 : Mem.getI32(eic, Val.EIC_OWNER);
			var key = "GE:" + ow + "(t=" + Val.tagOf(o) + ",ak=" + ak + ",kt=" + Val.tagOf(k) + ",e=" + oldK + ")";
			var prev = profProps.get(key);
			profProps.set(key, prev == null ? 1 : prev + 1);
		}
		var r = Rt.getElemIC(o, k, eic);
		if (!eic.isNull()) noteIcHit(Mem.getI32(eic, Val.EIC_OWNER), Mem.getI32(eic, Val.EIC_KINDS) != oldK);
		return r;
	}
	@:hxmc.callback static function hSetElem(o:I64, k:I64, v:I64, eic:Ptr):I64 {
		prof(15);
		var oldK = eic.isNull() ? 0 : Mem.getI32(eic, Val.EIC_KINDS);
		if (profile) {
			var ak = Val.isArr(o) ? Mem.getI32(Val.asPtr(o), Val.ARR_KIND) : -1;
			var ow = eic.isNull() ? -1 : Mem.getI32(eic, Val.EIC_OWNER);
			var key = "SE:" + ow + "(t=" + Val.tagOf(o) + ",ak=" + ak + ",kt=" + Val.tagOf(k) + ",vt=" + Val.tagOf(v) + ",e=" + oldK + ")";
			var prev = profProps.get(key);
			profProps.set(key, prev == null ? 1 : prev + 1);
		}
		var r = Rt.setElemIC(o, k, v, eic);
		if (!eic.isNull()) noteIcHit(Mem.getI32(eic, Val.EIC_OWNER), Mem.getI32(eic, Val.EIC_KINDS) != oldK);
		return r;
	}
	@:hxmc.callback static function hGetLen(v:I64):I64 {
		prof(16);
		if (Val.isArr(v)) return Val.ofInt(Mem.getI32(Val.asPtr(v), Val.ARR_LEN));
		if (Val.isStr(v)) return Val.ofInt(Heap.strLen(Val.asPtr(v)));
		return Rt.getProp(v, Rt.sLength);
	}
	@:hxmc.callback static function hNewObj(proto:I64):I64 { prof(17); return Val.ofObj(Heap.newObj(proto)); }
	// ALLOC_CTOR_OBJ when new.target's prototype is not an object yet: a function made (or given its prototype)
	// since, which `new` gives one now (as Vm.construct does)
	@:hxmc.callback static function hNewCtorObj(nt:I64):I64 {
		prof(17);
		var cp = Rt.fnGetCtorProto(Val.asPtr(nt));
		if (!Val.isObj(cp) && !Val.isArr(cp) && !Val.isFn(cp)) cp = Rt.objProto;
		return Val.ofObj(Heap.newObj(cp));
	}
	@:hxmc.callback static function hNewObjN(proto:I64, inlN:Int):I64 { prof(17); return Val.ofObj(Heap.newObjN(proto, inlN)); }
	@:hxmc.callback static function hNewArr(base:Ptr, n:Int):I64 {
		prof(18);
		var a = Heap.newArr(0, n > 0 ? n : 4, Val.ELEM_INT, Rt.arrProto);
		for (i in 0...n) Heap.arrPush(a, Mem.getI64(base, i * 8));
		return Val.ofArr(a);
	}
	@:hxmc.callback static function hCall(callee:I64, args:Ptr, argc:Int, cic:Ptr):I64 {
		prof(19);
		if (profile && Val.isFn(callee)) {
			var cpid = Mem.getI32(Val.asPtr(callee), Val.FN_PROTO_ID);
			var k = "C:" + (cpid >= 0 ? Ir.protos[cpid].name + "#" + cpid : "B#" + (-(cpid + 1))) + "(argc=" + argc + ",cic=" + (cic.isNull() ? -9 : Mem.getI32(cic, Val.CIC_PID)) + ")";
			var prev = profCalls.get(k);
			profCalls.set(k, prev == null ? 1 : prev + 1);
		}
		if (!cic.isNull() && Val.isFn(callee)) {
			var oldPid = Mem.getI32(cic, Val.CIC_PID);
			var oldPn = Mem.getI32(cic, Val.CIC_POLY_N);
			var cf = Val.asPtr(callee);
			Val.recordCic(cic, cf, Mem.getI32(cf, Val.FN_PROTO_ID));
			var changed = Mem.getI32(cic, Val.CIC_PID) != oldPid || Mem.getI32(cic, Val.CIC_POLY_N) != oldPn;
			noteIcHit(Mem.getI32(cic, Val.CIC_OWNER), changed);
		}
		return Vm.callValue(callee, Val.UNDEF(), args, argc);
	}
	@:hxmc.callback static function hCallMethod(recv:I64, callee:I64, args:Ptr, argc:Int, cic:Ptr):I64 {
		prof(20);
		if (profile && Val.isFn(callee)) {
			var cpid = Mem.getI32(Val.asPtr(callee), Val.FN_PROTO_ID);
			var k = (cpid >= 0 ? Ir.protos[cpid].name + "#" + cpid : "B#" + (-(cpid + 1))) + "(argc=" + argc + ",cic=" + (cic.isNull() ? -9 : Mem.getI32(cic, Val.CIC_PID)) + ",sh=" + (cic.isNull() ? -9 : Mem.getI32(cic, Val.CIC_SHAPE)) + ",ow=" + (cic.isNull() ? -9 : Mem.getI32(cic, Val.CIC_OWNER)) + ")";
			var prev = profCalls.get(k);
			profCalls.set(k, prev == null ? 1 : prev + 1);
		}
		if (!cic.isNull() && Val.isFn(callee)) {
			var oldPid = Mem.getI32(cic, Val.CIC_PID);
			var oldPn = Mem.getI32(cic, Val.CIC_POLY_N);
			var oldSh = Mem.getI32(cic, Val.CIC_SHAPE);
			var cf = Val.asPtr(callee);
			var cpid = Mem.getI32(cf, Val.FN_PROTO_ID);
			Val.recordCic(cic, cf, cpid);
			if (cpid == -(Rt.B_FN_CALL + 1) && Val.isFn(recv)) {
				var rpid = Mem.getI32(Val.asPtr(recv), Val.FN_PROTO_ID);
				if (rpid >= 0) Val.recordCallTarget(cic, rpid);
			}
			var changed = Mem.getI32(cic, Val.CIC_PID) != oldPid || Mem.getI32(cic, Val.CIC_POLY_N) != oldPn || Mem.getI32(cic, Val.CIC_SHAPE) != oldSh;
			noteIcHit(Mem.getI32(cic, Val.CIC_OWNER), changed);
		}
		return Vm.callValue(callee, recv, args, argc);
	}
	@:hxmc.callback static function hCallNew(baseRegs:Ptr, argc:Int, cic:Ptr):I64 {
		prof(21);
		var callee = Mem.getI64(baseRegs, 0);
		var nt = Mem.getI64(baseRegs, 8);
		if (!cic.isNull() && Val.isFn(callee)) {
			var oldPid = Mem.getI32(cic, Val.CIC_PID);
			var oldSh = Mem.getI32(cic, Val.CIC_SHAPE);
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
			var changed = Mem.getI32(cic, Val.CIC_PID) != oldPid || Mem.getI32(cic, Val.CIC_SHAPE) != oldSh;
			noteIcHit(Mem.getI32(cic, Val.CIC_OWNER), changed);
		}
		return Vm.callNewWithTarget(callee, baseRegs.add(16), argc, Val.isFn(nt) ? nt : callee);
	}
	@:hxmc.callback static function hClosure(childPid:Int, parentPid:Int, regs:Ptr, fn:Ptr):I64 {
		prof(22);
		return Vm.makeClosure(childPid, Ir.protos[parentPid], regs, Mem.getPtr(fn, Val.FN_UPVALS));
	}
	// Vm.makeClosure's function before its upvals are set: the caller stores every one of them
	// (the cells it captures, its own upvals) before anything can run or collect.
	@:hxmc.callback static function hNewClosure(childPid:Int):I64 {
		prof(22);
		var p = Ir.protos[childPid];
		var nup = p.closureVars.length;
		return Val.ofFn(Heap.newFn(childPid, p.argCount, p.meta, nup > 0 ? Heap.newUpvals(nup) : Ptr.nil(), Val.NULL()));
	}
	@:hxmc.callback static function hTypeof(v:I64):I64 return Rt.typeofVal(v);
	@:hxmc.callback static function hInOp(k:I64, o:I64):I64 {
		var r = Rt.inOp(k, o);
		return Rt.hasExc ? Val.EXC() : Val.ofBool(r);
	}
	@:hxmc.callback static function hInstOf(v:I64, c:I64):I64 {
		var r = Rt.instanceofOp(v, c);
		return Rt.hasExc ? Val.EXC() : Val.ofBool(r);
	}
	@:hxmc.callback static function hDelElem(o:I64, k:I64):I64 return Rt.delElem(o, k);
	@:hxmc.callback static function hStrSplit(s:I64, sep:I64):I64 return Rt.strSplit1(s, sep);
	@:hxmc.callback static function hStrMatch(s:I64, pat:I64):I64 return Rt.strMatch1(s, pat);
	@:hxmc.callback static function hArrGrow(a:Ptr, needCap:Int):Void {
		Heap.arrGrow(a, needCap);
		Mem.setI32(a, Val.ARR_LEN, needCap);
	}
	@:hxmc.callback static function hStrAddInt(s:I64, n:Int, rev:Int):I64 {
		return Val.ofStr(rev == 0 ? Heap.concatStrInt(Val.asPtr(s), n) : Heap.concatIntStr(n, Val.asPtr(s)));
	}
	@:hxmc.callback static function hStrAddStr(a:I64, b:I64):I64 {
		return Val.ofStr(Heap.concatStr(Val.asPtr(a), Val.asPtr(b)));
	}
	@:hxmc.callback static function hToStr(v:I64):I64 {
		if (Val.isStr(v)) return v;
		if (Val.isInt(v)) return Val.ofStr(Rt.intToStrPtr(Val.asInt(v)));
		var s = Rt.toStrPtr(v);
		return Rt.hasExc ? Val.EXC() : Val.ofStr(s);
	}
	@:hxmc.callback static function hToPropKey(v:I64):I64 {
		if (Val.isSym(v) || Val.isStr(v)) return v;
		if (Val.isInt(v)) return Val.ofStr(Rt.intToStrPtr(Val.asInt(v)));
		var s = Rt.toStrPtr(v);
		return Rt.hasExc ? Val.EXC() : Val.ofStr(s);
	}
	@:hxmc.callback static function hToObj(v:I64):I64 {
		if (v == Val.UNDEF() || v == Val.NULL()) return Rt.throwError("TypeError", "Cannot convert null/undefined to object");
		return v;
	}
	@:hxmc.callback static function hForInStart(v:I64):I64 return Rt.forInStart(v);
	@:hxmc.callback static function hForInNext(it:I64):I64 return Rt.forInNext(it);
	@:hxmc.callback static function hThrow(v:I64):I64 return Rt.throwExc(v);
	@:hxmc.callback static function hGlobGet(slot:Int, forTypeof:Int):I64 return Rt.globalGetSlow(slot, forTypeof != 0);
	// What Vm's SET_GLOB does: an accessor's setter or a read-only global (Rt.globalSetSlow), else the store, its
	// write state stepped (compiled code stores inline only where the state byte is GLOB_MANY). EXC or UNDEF.
	@:hxmc.callback static function hGlobSet(slot:Int, val:I64, strict:Int):I64 {
		if ((Ir.globalSpecial[slot] & (Ir.GLOB_ACCESSOR | Ir.GLOB_READONLY)) != 0) return Rt.globalSetSlow(slot, val, strict != 0);
		Ir.setGlobalSlot(slot, val);
		return Val.UNDEF();
	}
	@:hxmc.callback static function hDefElem(obj:I64, key:I64, val:I64):I64 return Rt.defineElem(obj, key, val);
	@:hxmc.callback static function hArrPush(arrVal:I64, val:I64):I64 {
		if (!Val.isArr(arrVal)) return Val.ofInt(0);
		return Val.ofInt(Heap.arrPush(Val.asPtr(arrVal), val));
	}
	@:hxmc.callback static function hArrPop(arrVal:I64):I64 {
		if (!Val.isArr(arrVal)) return Val.UNDEF();
		return Heap.arrPop(Val.asPtr(arrVal));
	}
	@:hxmc.callback static function hHeapAlloc(bytes:Int):Ptr return Heap.allocGc(bytes, Val.GC_OBJ);
	@:hxmc.callback static function hCompileFn(pid:Int):Ptr return Vm.jitCompileFn != null ? Vm.jitCompileFn(Ir.protos[pid]) : Ptr.nil();
	@:hxmc.callback static function hNewCell(v:I64):I64 return Val.ofCell(Heap.newCell(v));
	@:hxmc.callback static function hCloseLoc(v:I64):I64 {
		return Val.isCell(v) ? Val.ofCell(Heap.newCell(Mem.getI64(Val.asPtr(v), 0))) : v;
	}
	@:hxmc.callback static function hGlobDecl(pid:Int, declIdx:Int, regs:Ptr, fn:Ptr):I64 {
		return Vm.globalDecl(Ir.protos[pid], declIdx, regs, Mem.getPtr(fn, Val.FN_UPVALS));
	}
	@:hxmc.callback static function hDefClass(superVal:I64, ctorVal:I64):I64 {
		var parentProto = Val.isFn(superVal) ? Rt.fnGetCtorProto(Val.asPtr(superVal)) : Rt.objProto;
		var protoObj = Heap.newObj(parentProto);
		Rt.objSetOwn(protoObj, Rt.sConstructor, ctorVal);
		var pv = Val.ofObj(protoObj);
		if (Val.isFn(ctorVal)) {
			Mem.setI64(Val.asPtr(ctorVal), Val.FN_CTOR_PROTO, pv);
		}
		return pv;
	}
	@:hxmc.callback static function hDefMeth(objVal:I64, fnVal:I64, namePtr:Ptr, flags:Int):Void {
		Rt.defineMethod(objVal, namePtr, fnVal, flags);
	}
	@:hxmc.callback static function hDefMethComp(objVal:I64, keyVal:I64, fnVal:I64, flags:Int):I64 {
		return Rt.defineMethodComp(objVal, keyVal, fnVal, flags);
	}
	@:hxmc.callback static function hAppendArr(dst:I64, src:I64):I64 {
		return Rt.appendArr(dst, src);
	}
	@:hxmc.callback static function hCopyProps(dst:I64, src:I64):Void {
		if (Val.isObj(dst) && Val.isObj(src)) {
			var ks = Rt.getOwnKeysArr(src);
			var n = Mem.getI32(ks, Val.ARR_LEN);
			var kd = Mem.getPtr(ks, Val.ARR_DATA);
			for (i in 0...n) {
				var kp = Val.asPtr(Mem.getI64(kd, i * 8));
				var pv = Rt.getProp(src, kp);
				if (Rt.hasExc) return;
				Rt.objSetOwn(Val.asPtr(dst), kp, pv);
			}
			var syms = Rt.getOwnSymsArr(src);
			var sn = Mem.getI32(syms, Val.ARR_LEN);
			var sd = Mem.getPtr(syms, Val.ARR_DATA);
			for (i in 0...sn) {
				var kp = Val.asPtr(Mem.getI64(sd, i * 8));
				if (!Rt.isNonEnum(Val.asPtr(src), kp)) {
					var pv = Rt.getProp(src, kp);
					if (Rt.hasExc) return;
					Rt.objSetOwn(Val.asPtr(dst), kp, pv);
				}
			}
		}
	}
	@:hxmc.callback static function hApplyCall(callee:I64, recv:I64, arrArg:I64, magic:Int):I64 {
		if (!Val.isArr(arrArg)) return magic != 0 ? Vm.callNewWithTarget(callee, Ptr.nil(), 0, recv) : Vm.callValue(callee, recv, Ptr.nil(), 0);
		var aa = Val.asPtr(arrArg);
		var n = Mem.getI32(aa, Val.ARR_LEN);
		var abuf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
		for (i in 0...n) Mem.setI64(abuf, i * 8, Heap.arrGet(aa, i));
		var r = magic != 0 ? Vm.callNewWithTarget(callee, abuf, n, recv) : Vm.callValue(callee, recv, abuf, n);
		if (n > 16) LibC.free(abuf);
		return r;
	}
	@:hxmc.callback static function hSetProto(o:I64, pr:I64):Void {
		Rt.setPrototypeOf(o, pr, false);
	}
	@:hxmc.callback static function hCharAt(sVal:I64, idxVal:I64):I64 {
		var s = Rt.toStrPtr(sVal);
		var i = Rt.toInt32(idxVal);
		if (i < 0 || i >= Heap.strLen(s)) return Val.ofStr(Heap.emptyStr);
		return Val.ofStr(Heap.strCharStr(s, i));
	}
	@:hxmc.callback static function hCharCode(sVal:I64, idxVal:I64):I64 {
		var s = Rt.toStrPtr(sVal);
		var i = Rt.toInt32(idxVal);
		if (i < 0 || i >= Heap.strLen(s)) return Val.CANON_NAN();
		return Val.ofInt(Heap.strCodeAt(s, i));
	}
	@:hxmc.callback static function hForOfStart(src:I64):I64 {
		return Rt.forOfStart(src);
	}
	@:hxmc.callback static function hForOfNext(itVal:I64):I64 {
		return Rt.forOfNext(itVal);
	}
	@:hxmc.callback static function hIterClose(itVal:I64):I64 {
		return Rt.iteratorClose(itVal);
	}
	@:hxmc.callback static function hRestArgs():I64 return Val.ofArr(Heap.newArr(0, 0, Val.ELEM_INT, Rt.arrProto));
	// A Tier-1 function called often from JIT code, which never passes Vm.execJs's counter and may
	// have no IC misses to report: try Tier 2 (twice at most).
	@:hxmc.callback static function hTierUp(pid:Int):I64 {
		if (pid < 0 || pid >= Ir.protos.length || recompileOneFn == null) return Val.UNDEF();
		var p = Ir.protos[pid];
		if (p.isTier2 || p.tierUpTries >= 2 || !SsaBuilder.enabled || p.deoptCount >= 10 || p.recompileCount >= 6) return Val.UNDEF();
		p.tierUpTries++;
		if (Mem.getI32(p.meta, Val.FM_JIT_STATE) != 1 || !SsaBuilder.canCompile(p)) { p.tierUpTries = 2; return Val.UNDEF(); }
		recompileOneFn(p, true);
		return Val.UNDEF();
	}
	// A Tier-1 loop at loopPc has run OSR_T2_ITERS times in this call: compile (or reuse) a Tier-2 body
	// entered at that loop header and run the rest of the call in it, reading every live register from
	// regs (Tier 1 stored them there). Returns the call's result, or OSR_NONE when Tier 2 cannot run it.
	// A GUARD_SLOT (see SsaOp) missed: object `o` (an Obj*) is not in the shape of its PropIC's way 0. When `o`
	// has the IC's key as an own data property at `slot` (and, for a store, its field has the type the code
	// checks: mode 1 generic, 2 int32), its shape becomes way 0 (tagged as setPropICSlow tags ways to tracked
	// fields) and the code goes on: 1. Else 0, and the code deopts. Changes nothing else.
	@:hxmc.callback static function hGuardSlot(o:Ptr, ic:Ptr, slotMode:Int):Int {
		var slot = slotMode & 0xFFFFFF, mode = slotMode >>> 24;
		var sid = Mem.getI32(o, Val.OBJ_SHAPE_ID);
		if (sid <= 0) return 0;
		var sh = Mem.getPtr(o, Val.OBJ_SHAPE);
		if (Heap.shapeFind(sh, Mem.getPtr(ic, Val.PIC_NAME)) != slot) return 0;
		var wsid = sid;
		if (mode != 0) {
			var ft = Heap.slotTypeOf(sh, slot);
			if (ft != (mode == 2 ? Heap.FT_INT : Heap.FT_GENERIC)) return 0;
			if (ft != Heap.FT_GENERIC) wsid = sid | Heap.FT_WAY_BIT;
		}
		Mem.setI32(ic, Val.PIC_WAYS, wsid);
		Mem.setI32(ic, Val.PIC_WAYS + 4, slot);
		Mem.setI64(ic, Val.PIC_WAYS + 8, (0 : I64));
		if (Mem.getI32(ic, Val.PIC_COUNT) == 0) Mem.setI32(ic, Val.PIC_COUNT, 1);
		return 1;
	}

	@:hxmc.callback static function hOsrT2(regs:Ptr, fn:Ptr, pid:Int, loopPc:Int):I64 {
		if (pid < 0 || pid >= Ir.protos.length) return OSR_NONE();
		var p = Ir.protos[pid];
		var e = ssaOsrBody(p, loopPc);
		if (e.isNull()) return OSR_NONE();
		// A call that runs this long is worth a Tier-2 entry too: the next call's Tier-1 prologue asks
		// for it (hTierUp), rather than after 1024 calls (calls from Tier-2 code are not counted elsewhere)
		if (!p.isTier2) Mem.setI32(p.meta, Val.FM_JIT_CALLS, Mem.getI32(p.meta, Val.FM_JIT_CALLS) | 1023);
		return Vm.enterJit(e, regs, fn, Ir.globals, helpersTable);
	}

	// The Tier-2 body of p entered at the loop header at loopPc (compiled on first use), or nil
	static function ssaOsrBody(p:Proto, loopPc:Int):Ptr {
		if (!SsaBuilder.enabled || p.deoptCount >= 10 || p.ssaOsrFails >= 2 || p.virtualArgs) return Ptr.nil();
		var e = p.ssaOsrEntries != null ? p.ssaOsrEntries.get(loopPc) : null;
		if (e == null) {
			var t0 = haxe.Timer.stamp();
			var np = Ptr.nil();
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) np = SsaX64.compileOsr(p, loopPc);
			#end
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) np = SsaA64.compileOsr(p, loopPc);
			#end
			compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
			if (np.isNull()) {
				p.ssaOsrFails++;
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-osr-fail] ${p.name}#${p.id} pc=${loopPc}\n');
				return Ptr.nil();
			}
			compileCount++;
			if (p.ssaOsrEntries == null) p.ssaOsrEntries = new Map();
			p.ssaOsrEntries.set(loopPc, np);
			e = np;
			if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-osr] ${p.name}#${p.id} pc=${loopPc}\n');
		}
		return e;
	}

	// The interpreter's loop of a function with a try (which Tier 1 does not compile): its Tier-2 body
	// (the interpreter enters it with no handler active). Not from code an exception resumed in
	// (deoptCatch) more than a few deep: each such entry nests its native frames inside the last.
	public static function osrCatchFn(p:Proto, loopPc:Int):Ptr {
		// (the interpreter counts its jumps back in FM_HOT, and asks from Vm.JIT_OSR_THRESH on: wait
		// for feedback on more of the function, as Tier 1 does with OSR_T2_ITERS)
		if (Mem.getI32(p.meta, Val.FM_HOT) < OSR_CATCH_ITERS) return Ptr.nil();
		if (excResumeDepth >= 4 || catchesAt(p, loopPc) != null) return Ptr.nil();
		return ssaOsrBody(p, loopPc);
	}

	static var excResumeDepth:Int = 0;

	// The try handlers around pc, for Vm.interpLoop to resume at pc with: null when none
	static function catchesAt(p:Proto, pc:Int):Array<Int> {
		var cst = SsaBuilder.catchStacks(p);
		return cst != null && pc >= 0 && pc < cst.length ? cst[pc] : null;
	}

	static function interpAt(p:Proto, fn:Ptr, regs:Ptr, rawArgs:Ptr, rawArgc:Int, pc:Int, reenterPc:Int = -1):I64 {
		var cs = catchesAt(p, pc);
		if (cs == null) return Vm.interpLoop(p, fn, regs, rawArgs, rawArgc, pc, null, null, null, 0, reenterPc);
		var cpcs = [for (k in 0...(cs.length >> 1)) cs[k * 2]];
		var cregs = [for (k in 0...(cs.length >> 1)) cs[k * 2 + 1]];
		return Vm.interpLoop(p, fn, regs, rawArgs, rawArgc, pc, null, cpcs, cregs, cpcs.length, reenterPc);
	}

	// An exception thrown inside a try in Tier-2 code: regs holds the state at the try's handler, which
	// gets the exception in its catch register (as Vm.interpLoop's THROW does), and the interpreter
	// runs the function on from there. Not a deopt: the code stays. From an OSR body (pidOsr: the
	// function's id, then from bit 20 the body's loop-header pc + 1), the interpreter stops when it
	// jumps back to that loop header, and the body goes on there (Vm.REENTER) rather than nest.
	public static function deoptCatch(regs:Ptr, fn:Ptr, handlerPc:Int, pidOsr:Int):I64 {
		var p = Ir.protos[pidOsr & 0xFFFFF];
		var osrPc = (pidOsr >>> 20) - 1;
		var creg = -1;
		for (pc in 0...p.insLen) {
			var w0 = Mem.getI32(p.ins, pc * 8);
			if ((w0 & 0xFF) == IrOp.PUSH_CATCH && Mem.getI32(p.ins, pc * 8 + 4) == handlerPc) { creg = (w0 >>> 8) & 0xFFF; break; }
		}
		if (SsaBuilder.trace || SsaBuilder.traceDeopt) Sys.stderr().writeString('[ssa-catch] ${p.name}#${p.id} handler=${handlerPc} reg=${creg}\n');
		if (creg >= 0) Mem.setI64(regs, creg * 8, Rt.excVal);
		Rt.hasExc = false;
		excResumeDepth++;
		var res = interpAt(p, fn, regs, Ptr.nil(), 0, handlerPc, osrPc);
		excResumeDepth--;
		return res;
	}
	@:hxmc.callback static function hStackOvf():I64 return Rt.throwError("RangeError", "Maximum call stack size exceeded");
	@:hxmc.callback static function hCheckCtor():I64 {
		if (Vm.getNewTarget() == Val.UNDEF()) return Rt.throwError("TypeError", "Class constructor cannot be invoked without 'new'");
		return Val.UNDEF();
	}
	@:hxmc.callback static function hThrowCtorRet():I64 {
		return Rt.throwError("TypeError", "Derived constructors may only return object or undefined");
	}
	@:hxmc.callback static function hGetSuperVal(pr:I64, kv:I64):I64 {
		return (pr == Val.NULL() || pr == Val.UNDEF()) ? Val.UNDEF() : Rt.getElemIC(pr, kv, Ptr.nil());
	}
	@:hxmc.callback static function hMathSin(v:I64):I64 return Val.ofDbl(Math.sin(Val.toNumFast(v)));
	@:hxmc.callback static function hMathCos(v:I64):I64 return Val.ofDbl(Math.cos(Val.toNumFast(v)));
	@:hxmc.callback static function hRegExp(pat:I64, flags:I64):I64 return RegExpRt.makeFromVals(pat, flags);
	@:hxmc.callback static function hRxExec(self:I64, arg0:I64):I64 return RegExpRt.exec(self, arg0);
	@:hxmc.callback static function hStrReplace(self:I64, a0:I64, a1:I64):I64 {
		var sPtr = Rt.toStrPtr(self);
		if (Rt.hasExc) return Val.EXC();
		if (RegExpRt.isRegExp(a0)) return RegExpRt.strReplace(sPtr, a0, a1);
		var args = Mem.stack(16);
		Mem.setI64(args, 0, a0);
		Mem.setI64(args, 8, a1);
		return Rt.callBuiltin(Rt.B_STR_REPLACE, self, args, 2);
	}
	// p's Tier-2 code was invalidated (Deps): calls made while the interpreter finishes a deopted activation
	// (recursion) go to Tier 1 rather than each deopt again on entering it, until it is recompiled
	static function unlinkInvalid(p:Proto) {
		if (p.isTier2 && !p.tier1Entry.isNull() && !Deps.codeValid(p.id)) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, p.tier1Entry);
			syncFastEntry(p);
			p.isTier2 = false;
		}
	}

	// A deopt (Deopt.exit): regs holds the state at startPc, where the interpreter runs the function on;
	// then the function is compiled again (its feedback since) or, deopted too often, left to Tier 1
	public static function deoptResume(regs:Ptr, fn:Ptr, startPc:Int, pid:Int):I64 {
		var p = Ir.protos[pid];
		unlinkInvalid(p);
		p.deoptCount++;
		p.ssaOsrEntries = null;
		p.markDeoptPc(startPc);
		if (SsaBuilder.trace || SsaBuilder.traceDeopt) {
			var dop = startPc >= 0 && startPc < p.insLen ? (Mem.getI32(p.ins, startPc * 8) & 0xFF) : -1;
			Sys.stderr().writeString('[ssa-deopt] ${p.name}#${p.id} pc=${startPc} op=${dop} cnt=${p.deoptCount}${p.deoptCount >= 10 ? " [BANNED]" : ""}\n');
		}
		var rawArgs = Ptr.nil();
		var rawArgc = 0;
		if (p.virtualArgs) {
			rawArgs = regs.add(p.vaBaseReg * 8);
			rawArgc = Val.asInt(Mem.getI64(regs, p.vaLenReg * 8));
			if (p.vaArgVregs != null && p.vaArgVregs.length > 0) {
				var arr = Heap.newArr(0, rawArgc, Val.ELEM_INT, Rt.arrProto);
				for (i in 0...rawArgc) Heap.arrPush(arr, Mem.getI64(rawArgs, i * 8));
				var av = Val.ofArr(arr);
				for (vr in p.vaArgVregs) Mem.setI64(regs, vr * 8, av);
			}
		}
		var res = interpAt(p, fn, regs, rawArgs, rawArgc, startPc);
		if (p.hasCatch && Mem.getI32(p.meta, Val.FM_JIT_STATE) != 1) {
			// (a function with a try that has no Tier-2 entry of its own: what deopted is an OSR body,
			// the interpreter has run the rest of that call, and the next call starts interpreted)
		} else if (p.deoptCount <= 9) {
			// Recompile Tier-2 SSA with the newly recorded sawDbl & IC feedback from interpLoop!
			var np = Ptr.nil();
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) np = SsaX64.compile(p);
			#end
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) np = SsaA64.compile(p);
			#end
			if (!np.isNull()) {
				Mem.setPtr(p.meta, Val.FM_ENTRY, np);
				p.isTier2 = true;
				syncFastEntry(p);
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-reopt] ${p.name}#${p.id}\n');
			} else if (!p.tier1Entry.isNull()) {
				Mem.setPtr(p.meta, Val.FM_ENTRY, p.tier1Entry);
				syncFastEntry(p);
				p.isTier2 = false;
			} else if (p.virtualArgs || p.hasCatch) {
				Mem.setPtr(p.meta, Val.FM_ENTRY, Ptr.nil());
				syncFastEntry(p);
				Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
				p.isTier2 = false;
			}
		} else if (!p.tier1Entry.isNull()) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, p.tier1Entry);
			syncFastEntry(p);
			p.isTier2 = false;
		} else if (p.virtualArgs || p.hasCatch) {
			Mem.setPtr(p.meta, Val.FM_ENTRY, Ptr.nil());
			syncFastEntry(p);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
			p.isTier2 = false;
		}
		return res;
	}

	// An object SsaSra removed, made again on deopt: new.target's prototype (isCtor) or Object.prototype's, the
	// shape it had, its fields
	public static function matObj(protoOrNt:I64, isCtor:Int, shapePtr:Ptr, shapeId:Int, fieldsBuf:Ptr, nFields:Int):I64 {
		var protoVal = isCtor != 0 ? Mem.getI64(Val.asPtr(protoOrNt), Val.FN_CTOR_PROTO) : Rt.objProto;
		var obj = (!shapePtr.isNull() && shapeId > 0) ? Heap.newObjWithShape(protoVal, shapePtr, shapeId) : Heap.newObj(protoVal);
		var shaped = Mem.getI32(obj, Val.OBJ_SHAPE_ID) != 0;
		for (i in 0...nFields) {
			var fv = Mem.getI64(fieldsBuf, i * 8);
			Mem.setI64(obj, Val.OBJ_INLINE + i * 8, fv);
			if (shaped) Heap.fieldStoreAt(obj, i, fv); // (see Heap.fieldTypes)
		}
		return Val.ofObj(obj);
	}

	// A deopt inside frames inlined into this code (Deopt.exit): each frame (innermost first; its values at
	// valsBuf) runs in the interpreter to its return, which goes to the frame around it, then the root
	// (rootFn's, its state in regs) runs on from rootPc
	public static function deoptInline(regs:Ptr, rootFn:Ptr, rootPid:Int, rootPc:Int, valsBuf:Ptr, frames:Array<SsaIr.SsaDeoptFrameDesc>):I64 {
		var rootP = Ir.protos[rootPid];
		unlinkInvalid(rootP);
		rootP.deoptCount++;
		rootP.ssaOsrEntries = null;
		if (SsaBuilder.trace || SsaBuilder.traceDeopt) {
			var l0 = frames.length > 0 ? Ir.protos[frames[0].protoId] : null;
			var linfo = l0 != null ? ' leaf=${l0.name}#${l0.id}@${frames[0].pc}' : '';
			Sys.stderr().writeString('[ssa-deopt-inline] root=${rootP.name}#${rootP.id} frames=${frames.length}${linfo} cnt=${rootP.deoptCount}${rootP.deoptCount >= 10 ? " [BANNED]" : ""}\n');
		}
		var prevRes:I64 = Val.UNDEF();
		var prevRetVreg = -1;
		for (i in 0...frames.length) {
			var fd = frames[i];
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
			finalRes = interpAt(rootP, rootFn, regs, Ptr.nil(), 0, rootPc);
		}
		if (rootP.deoptCount <= 9) {
			var np = Ptr.nil();
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) np = SsaX64.compile(rootP);
			#end
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) np = SsaA64.compile(rootP);
			#end
			if (!np.isNull()) {
				Mem.setPtr(rootP.meta, Val.FM_ENTRY, np);
				rootP.isTier2 = true;
				syncFastEntry(rootP);
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-reopt] ${rootP.name}#${rootP.id}\n');
			} else if (!rootP.tier1Entry.isNull()) {
				Mem.setPtr(rootP.meta, Val.FM_ENTRY, rootP.tier1Entry);
				syncFastEntry(rootP);
				rootP.isTier2 = false;
			}
		} else if (!rootP.tier1Entry.isNull()) {
			Mem.setPtr(rootP.meta, Val.FM_ENTRY, rootP.tier1Entry);
			syncFastEntry(rootP);
			rootP.isTier2 = false;
		}
		return finalRes;
	}

	// ---- Public Compilation Entry Points ----

	public static function compileFn(p:Proto):Ptr {
		var existing = Mem.getPtr(p.meta, Val.FM_ENTRY);
		if (!existing.isNull()) return existing;
		if (Mem.getI32(p.meta, Val.FM_JIT_STATE) != 0) return Ptr.nil();
		if ((p.virtualArgs || p.hasCatch) && SsaBuilder.enabled && SsaBuilder.canCompile(p)) {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 2);
			p.icChecksum = computeIcChecksum(p);
			var t0 = haxe.Timer.stamp();
			var ptr = SsaA64.compile(p);
			compileMs += (haxe.Timer.stamp() - t0) * 1000.0;
			if (!ptr.isNull()) {
				p.isTier2 = true;
				Mem.setPtr(p.meta, Val.FM_ENTRY, ptr);
				syncFastEntry(p);
				Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
				compileCount++;
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa] compiled ${p.name}#${p.id} (ARM64, virtualArgs or try)\n');
				return ptr;
			}
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
			return Ptr.nil();
		}
		// Don't JIT functions with try/catch/finally or `arguments` yet — stay in fast interpreter
		if (!isEligible(p)) {
			if (!p.virtualArgs) Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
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
			syncFastEntry(p);
			Mem.setI32(p.meta, Val.FM_JIT_STATE, 1);
			compileCount++;
		} else {
			Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
		}
		return ptr;
	}

	public static function compileOsr(p:Proto, loopPc:Int):Ptr {
		if (p.hasPriv || p.funcKind != 0) return Ptr.nil();
		if (p.hasCatch) return osrCatchFn(p, loopPc);
		var ex = p.osrEntries.get(loopPc);
		if (ex != null) return ex;
		if (!isEligible(p)) {
			if (!p.virtualArgs) Mem.setI32(p.meta, Val.FM_JIT_STATE, -1);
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
		if (p.hasCatch || p.hasPriv || p.funcKind != 0) return false;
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

	// Pinned hot vregs: pinReg[vreg] = 0..31 (GPR) or 32..39 (d8..d15 FPR) or -1
	var pinReg:Array<Int>;
	var pinVregs:Array<Int>;
	var pinHwRegs:Array<Int>;
	var fprPinCount:Int = 0;
	var usesFn:Bool = false;
	var usesGlob:Bool = false;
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
	static inline var inlineFpOff = 0;
	static inline var inlineBytes = 0;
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
		this.pinReg = [];
		this.pinVregs = [];
		this.pinHwRegs = [];
		this.skipProp = [];
		this.fusedCallBid = new Map();
		this.fusedCallPic = new Map();
		this.fusedCallRecv = new Map();
		this.deadCallDst = new Map();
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

	function clearFprShadow() {
		fprShadowVreg[0] = -1; fprShadowVreg[1] = -1; fprShadowVreg[2] = -1;
		fprShadowVreg[3] = -1; fprShadowVreg[4] = -1; fprShadowVreg[5] = -1;
	}
	function invalidateFprShadow(vreg:Int) {
		if (!inCold) {
			for (k in 0...6) if (fprShadowVreg[k] == vreg) fprShadowVreg[k] = -1;
		}
	}
	function invalidateGprShadow(vreg:Int) {
		if (!inCold) {
			for (k in 0...4) if (shadowVreg[k] == vreg) shadowVreg[k] = -1;
		}
	}
	function findFprShadow(vreg:Int):Int {
		if (inCold) return -1;
		if (fprShadowVreg[0] == vreg) return 2;
		if (fprShadowVreg[1] == vreg) return 3;
		if (fprShadowVreg[2] == vreg) return 4;
		if (fprShadowVreg[3] == vreg) return 5;
		if (fprShadowVreg[4] == vreg) return 6;
		if (fprShadowVreg[5] == vreg) return 7;
		return -1;
	}
	function clearShadow() {
		shadowVreg[0] = -1; shadowVreg[1] = -1; shadowVreg[2] = -1; shadowVreg[3] = -1;
		clearFprShadow();
	}
	function clearBbState(pc:Int = 0) {
		clearKnownInt();
		clearKnownF64();
		if (inlineFpOff == 0) {
			for (r in 0...alwaysInt.length) {
				if (alwaysInt[r] && firstWritePc[r] >= 0 && firstWritePc[r] < pc) knownInt[r] = true;
			}
		}
		clearShadow();
		epochChecked = false;
	}
	function findShadow(vreg:Int):Int {
		if (inCold) return -1;
		if (shadowVreg[0] == vreg) return 10;
		if (shadowVreg[1] == vreg) return 11;
		if (shadowVreg[2] == vreg) return 12;
		if (shadowVreg[3] == vreg) return 13;
		return -1;
	}
	function restoreColdShadow() {
		// Reload live x10..x13 + d2..d7 after cold C/JS call!
		for (k in 0...4) {
			var v = coldShadowSnap[k];
			if (v >= 0) loadVNoShadow(10 + k, v);
		}
		for (k in 0...6) {
			var v = coldFprSnap[k];
			if (v >= 0) loadF64NoShadow(2 + k, v);
		}
	}

	var osrSlot:Int = 0;
	var osrT2:Bool = false;

	// At a loop header: count a pass, and after OSR_T2_ITERS in this call ask hOsrT2 to run the rest of
	// the call in Tier 2 (every register is in regs here but the pinned ones). Its result is the call's.
	function emitOsrT2Check(pc:Int) {
		var cold = a.newLabel(), back = a.newLabel();
		a.ldst(true, 4, false, false, 16, 29, osrSlot);
		a.addSubI(2, false, 16, 16, 1);
		a.ldst(false, 4, false, false, 16, 29, osrSlot);
		a.tbz(16, 31, cold, true);
		a.bind(back);
		addCold(() -> {
			a.bind(cold);
			flushPins();
			a.movR(true, 0, R_REGS);
			a.ldst(true, 8, false, true, 1, 29, osrSlot + 8);
			a.movI(false, 2, p.id, 0);
			a.movI(false, 3, pc, 0);
			callHelper(H_OSR_T2);
			var none = OSR_NONE();
			movI64(16, none);
			a.cmpR(true, 0, 16);
			a.bcond(Asm.NE, epiLabel);
			a.movI(false, 16, 0x7FFFFFFF, 0);
			a.ldst(false, 4, false, false, 16, 29, osrSlot);
			a.bLabel(back);
		});
	}

	// x16 = a Str*, w17 = its STR_FLAGS: continues with x16 a flat Latin-1 string (for a rope, its flat copy,
	// made by the H_STR_FLAT stub the first time), else (UTF-16) jumps to slow. Clobbers x17 and x30.
	function emitStrLatin1(slow:Int) {
		var ropeL = a.newLabel(), back = a.newLabel();
		a.tbz(17, 4, ropeL, true); // STR_FLAG_ROPE
		a.tbz(17, 1, slow, true); // STR_FLAG_UTF16
		a.bind(back);
		addCold(() -> {
			var flatL = a.newLabel();
			a.bind(ropeL);
			a.tbz(17, 1, slow, true);
			ldr64(17, 16, Val.STR_ROPE_R);
			a.cbz(true, 17, flatL);
			ldr64(17, R_HELP, H_STR_FLAT * 8);
			a.blr(17);
			a.bLabel(back);
			a.bind(flatL);
			ldr64(16, 16, Val.STR_ROPE_L);
			a.bLabel(back);
		});
	}

	function addCold(fn:Void -> Void) {
		var capP = p;
		var capPin = pinReg;
		var capGlob = usesGlob;
		var capSnap = [shadowVreg[0], shadowVreg[1], shadowVreg[2], shadowVreg[3]];
		var capFprSnap = [fprShadowVreg[0], fprShadowVreg[1], fprShadowVreg[2], fprShadowVreg[3], fprShadowVreg[4], fprShadowVreg[5]];
		cold.push(() -> {
			var prevP = p, prevPin = pinReg, prevGlob = usesGlob, prevCold = inCold, prevSnap = coldShadowSnap, prevFprSnap = coldFprSnap;
			p = capP; pinReg = capPin; usesGlob = capGlob; inCold = true; coldShadowSnap = capSnap; coldFprSnap = capFprSnap;
			fn();
			p = prevP; pinReg = prevPin; usesGlob = prevGlob; inCold = prevCold; coldShadowSnap = prevSnap; coldFprSnap = prevFprSnap;
		});
	}

	function emitWb(objReg:Int) {
		var wbL = a.newLabel(), wbDone = a.newLabel();
		a.b.u32(0x385FD000 | ((objReg & 31) << 5) | 17); // ldurb w17, [objReg, #-3]
		if (inCold) {
			a.tbz(17, 1, wbDone, false); // tbz w17, #1, wbDone
			if (objReg != 16) a.movR(true, 16, objReg);
			ldr64(17, R_HELP, JitA64.H_WB_STUB * 8);
			a.blr(17);
			a.bind(wbDone);
		} else {
			a.tbz(17, 1, wbL, true); // tbnz w17, #1, wbL
			a.bind(wbDone);
			addCold(() -> {
				a.bind(wbL);
				if (objReg != 16) a.movR(true, 16, objReg);
				ldr64(17, R_HELP, JitA64.H_WB_STUB * 8);
				a.blr(17);
				a.bLabel(wbDone);
			});
		}
	}

	function resetKnownInt(n:Int) {
		knownInt = new Array<Bool>();
		knownInt.resize(n);
		for (i in 0...n) knownInt[i] = false;
	}
	function clearKnownInt() {
		for (i in 0...knownInt.length) knownInt[i] = false;
	}
	function isKnownInt(vreg:Int):Bool {
		return vreg >= 0 && vreg < knownInt.length && knownInt[vreg];
	}
	function setKnownInt(vreg:Int, v:Bool) {
		if (vreg >= 0 && vreg < knownInt.length) knownInt[vreg] = v;
	}
	function resetKnownF64(n:Int) {
		knownF64 = new Array<Bool>();
		knownF64.resize(n);
		for (i in 0...n) knownF64[i] = false;
	}
	function clearKnownF64() {
		for (i in 0...knownF64.length) knownF64[i] = false;
	}
	function isKnownF64(vreg:Int):Bool {
		return vreg >= 0 && vreg < knownF64.length && knownF64[vreg];
	}
	function setKnownF64(vreg:Int, v:Bool) {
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
	function checkTag(r:Int, negTag:Int) {
		a.asrI(true, 16, r, 48);
		a.cmnI(true, 16, negTag); // STR=3, OBJ=4, ARR=5, FN=6, CELL=7
	}
	function checkTagIn(r:Int, tmp:Int, negTag:Int) {
		a.asrI(true, tmp, r, 48);
		a.cmnI(true, tmp, negTag);
	}
	function subSp(bytes:Int) {
		if (bytes < 4096) a.addSubI(2, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(2, true, Asm.SP, Asm.SP, 16); }
	}
	function addSp(bytes:Int) {
		if (bytes < 4096) a.addSubI(0, true, Asm.SP, Asm.SP, bytes);
		else { a.movI(true, 16, bytes, 0); a.addSubR(0, true, Asm.SP, Asm.SP, 16); }
	}
	function movI64(d:Int, v:I64) a.movI(true, d, v.toInt(), (v >>> 32).toInt());

	// x17 = &write-state byte of global c (Ir.globalState) from the globals base in `base`
	public static function globStateAddr(a:Asm, base:Int, c:Int) {
		var k = c - Ir.GLOB_STATE_OFF;
		if (k < 4096) a.addSubI(2, true, 17, base, k);
		else { a.movI(true, 17, k, 0); a.addSubR(2, true, 17, base, 17); }
	}

	function movPtr(d:Int, ptr:Ptr) movI64(d, ptr.toI64());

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

	function loadVNoShadow(rt:Int, vreg:Int) {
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

	function loadV(rt:Int, vreg:Int) {
		var sr = findShadow(vreg);
		if (sr >= 0) {
			if (rt != sr) a.movR(true, rt, sr);
		} else {
			loadVNoShadow(rt, vreg);
		}
	}

	function regOf(vreg:Int, scratch:Int):Int {
		var sr = findShadow(vreg);
		if (sr >= 0) return sr;
		var pr = (inlineFpOff == 0 && vreg < pinReg.length) ? pinReg[vreg] : -1;
		if (pr >= 32) { a.fmovToGpr(scratch, pr - 32 + 8); return scratch; }
		if (pr >= 0) return pr;
		if (inlineFpOff == 0) ldr64(scratch, R_REGS, vreg * 8);
		else ldr64(scratch, 29, inlineFpOff + vreg * 8);
		return scratch;
	}

	function storeV(vreg:Int, rs:Int) {
		if (!inCold) {
			setKnownF64(vreg, false);
			invalidateFprShadow(vreg);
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

	function loadGlobalsReg(rt:Int) {
		if (usesGlob) {
			if (rt != R_GLOB) a.movR(true, rt, R_GLOB);
		} else {
			ldr64(rt, R_HELP, H_CONST_GLOBALS * 8);
		}
	}

	function callHelper(hid:Int) {
		ldr64(16, R_HELP, hid * 8);
		a.blr(16);
		if (inCold) {
			restoreColdShadow();
		} else {
			clearShadow();
		}
	}

	// Check if return value in x0 is Val.EXC() -> jump to excLabel
	function checkExc() {
		movI64(16, Val.EXC());
		a.cmpR(true, 0, 16);
		a.bcond(Asm.EQ, excLabel);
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
					if (bid > 0 && !Rt.fusedBuiltinIntact(bid, pname)) bid = 0;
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
				|| op == IrOp.DEF_METHOD || op == IrOp.DEF_METHOD_COMP || op == IrOp.COPY_PROPS || op == IrOp.ITER_CLOSE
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
				|| op == IrOp.COPY_PROPS || op == IrOp.ITER_CLOSE || (op >= IrOp.JMP && op <= IrOp.LOOP)) continue;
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
					if (!isCellLoc[r] && pinReg[r] < 0 && score[r] > bestS) {
						bestS = score[r];
						bestR = r;
					}
				}
			}
			if (bestR < 0) {
				for (r in 0...nreg) {
					if (!isCellLoc[r] && pinReg[r] < 0 && score[r] > bestS) {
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
		if (trace && p.insLen >= 40) {
			var ps = [for (i in 0...pinVregs.length) '${pinVregs[i]}->${pinHwRegs[i] >= 32 ? "d" + (pinHwRegs[i] - 32 + 8) : "x" + pinHwRegs[i]}'].join(",");
			var ais = [for (r in 0...alwaysInt.length) if (alwaysInt[r]) Std.string(r)].join(",");
			Sys.stderr().writeString('[jit]   fn=${p.name} sw=${p.switches.length} nloc=${p.localCount} pins=[${ps}] ai=[${ais}]\n');
		}
		var n = p.insLen;
		pcLabels = [for (_ in 0...(n + 1)) a.newLabel()];
		epiLabel = a.newLabel();
		excLabel = a.newLabel();
		resetKnownInt(p.numRegs);
		resetKnownF64(p.numRegs);
		clearShadow();
		epochChecked = false;

		// ---- Prologue (save fp, lr, x19, x20, x23..x28 = 80B, + exact fprPinCount FPRs aligned to 16B; x21/x22 pinned by outer trampoline!) ----
		var fprBytes = ((fprPinCount * 8) + 15) & ~15;
		// (then 16B: the loop-header pass counter for osrT2 at [x29 + osrSlot], fn at [x29 + osrSlot + 8])
		osrSlot = 80 + fprBytes;
		var frameSz = 80 + fprBytes + 16;
		var localRegsBytes = (osrPc < 0 && p.numRegs > origP.numRegs) ? ((p.numRegs * 8 + 15) & ~15) : 0;
		a.pair(false, 29, 30, Asm.SP, -frameSz, 1); // stp x29, x30, [sp, #-frameSz]!
		a.movSp(29, Asm.SP);
		a.pair(false, 19, 20, Asm.SP, 16, 0);
		a.pair(false, 23, 24, Asm.SP, 32, 0);
		a.pair(false, 25, 26, Asm.SP, 48, 0);
		a.pair(false, 27, 28, Asm.SP, 64, 0);
		for (d in 0...fprPinCount) strD(8 + d, Asm.SP, 80 + d * 8);
		if (inlineBytes + localRegsBytes > 0) subSp(inlineBytes + localRegsBytes);
		a.movI(true, R_TINT, 0, 0xFFFF0000);
		a.movI(true, R_TMIN, 0, 0xFFF90000);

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
		// Loops that run long in this call move to Tier 2 at their header (hOsrT2), when regs is the
		// frame's own register array (not a copy made for an inlined callee).
		osrT2 = origP == p && localRegsBytes == 0 && SsaBuilder.enabled && !p.virtualArgs;
		if (osrT2) {
			a.movI(false, 16, JitA64.OSR_T2_ITERS, 0);
			a.ldst(false, 4, false, false, 16, 29, osrSlot);
			a.ldst(false, 8, false, true, 1, 29, osrSlot + 8);
		}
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
		// Call counter: JIT-to-JIT calls never pass Vm.execJs's (FM_HOT), so count here and ask for Tier 2.
		if (osrPc < 0 && origP == p && SsaBuilder.enabled) {
			var tierUp = a.newLabel(), counted = a.newLabel();
			movPtr(16, p.meta);
			a.ldst(true, 4, false, false, 17, 16, Val.FM_JIT_CALLS);
			a.addSubI(0, false, 17, 17, 1);
			a.ldst(false, 4, false, false, 17, 16, Val.FM_JIT_CALLS);
			a.logicI(0, false, 17, 17, 1023, 0);
			a.cbz(false, 17, tierUp);
			a.bind(counted);
			addCold(() -> {
				a.bind(tierUp);
				a.movI(false, 0, p.id, 0);
				callHelper(H_TIER_UP);
				a.bLabel(counted);
			});
		}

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
				clearBbState(pc);
			}
			a.bind(pcLabels[pc]);
			if (osrT2 && pc < p.loopHeaders.length && p.loopHeaders[pc]) emitOsrT2Check(pc);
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
		var epiTail = a.newLabel();
		a.bind(excLabel);
		movI64(0, Val.EXC());
		a.bLabel(epiTail);

		// ---- Epilogue ----
		a.bind(epiLabel);
		if (osrT2 && osrPc < 0 && p.loopHeaders.indexOf(true) >= 0) {
			// Count this call and its loop-header passes (OSR_T2_ITERS once it asked hOsrT2, which leaves
			// the count negative), for SsaInline's loop passes per call
			a.ldst(true, 4, false, false, 16, 29, osrSlot);
			a.movI(false, 17, OSR_T2_ITERS, 0);
			a.addSubR(3, false, 16, 17, 16);
			a.csel(false, 16, 17, 16, Asm.MI);
			movPtr(17, p.meta);
			ldr64(15, 17, Val.FM_LOOP_PASSES);
			a.addSubR(0, true, 15, 15, 16);
			str64(15, 17, Val.FM_LOOP_PASSES);
			ldr64(15, 17, Val.FM_LOOP_CALLS);
			a.addSubI(0, true, 15, 15, 1);
			str64(15, 17, Val.FM_LOOP_CALLS);
		}
		a.bind(epiTail);
		if (inlineBytes + localRegsBytes > 0) a.movSp(Asm.SP, 29);
		for (d in 0...fprPinCount) ldrD(8 + d, Asm.SP, 80 + d * 8);
		a.pair(true, 27, 28, Asm.SP, 64, 0);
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
			SsaBuilder.dumpOptCode(p, "T1", "arm64", ptr, a.b.b, a.b.len, 0, -1, null);
			SsaBuilder.recordJitMap(p, "T1", ptr, a.b.len);
		}
		if (!ptr.isNull()) {
			origP.jitCodeBytes += a.b.len;
			totalCodeBytes += a.b.len;
		}
		return ptr;
	}

	function emitOp(pc:Int, op:Int, ra:Int, rb:Int, c:Int) {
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
					checkExc();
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
						// -x is ToNumber(x) with the sign flipped (0 - x would give +0 for a zero)
						a.bind(slow);
						loadV(0, rb);
						callHelper(H_TO_NUM);
						checkExc();
						var sDbl = a.newLabel();
						a.cmpR(true, 0, R_TINT);
						a.bcond(Asm.LO, sDbl);
						a.scvtf(false, Asm.D0, 0);
						a.fmovToGpr(0, Asm.D0);
						a.bind(sDbl);
						a.logicI(2, true, 0, 0, 0, 0x80000000);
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
				// 1) Spec (UNDEF=0, NULL=1, FALSE=2 -> TRUE; TRUE=3 / Symbol -> FALSE!)
				a.asrI(true, 16, r1, 48);
				a.cmnI(true, 16, 2); // T_SPEC (-2)
				a.bcond(Asm.NE, notSpec);
				a.logicI(0, true, 16, r1, -1, 0xFFFF);
				a.cmpI(true, 16, 3);
				movI64(2, Val.FALSE()); movI64(3, Val.TRUE());
				a.csel(true, 0, 2, 3, Asm.HS);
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
				loadV(0, rb); loadV(1, c); callHelper(H_IN_OP); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);
			case IrOp.INSTANCEOF:
				loadV(0, rb); loadV(1, c); callHelper(H_INSTOF); checkExc(); storeV(ra, 0);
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
				a.bLabel(pcLabels[c]);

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
				emitInlineNewObj(ra, Val.NULL(), true, c);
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

			case IrOp.GET_LEN:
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

			case IrOp.GET_ELEM:
				emitGetElemIC(ra, rb, c & 0xFFF, c >>> 12);

			case IrOp.SET_ELEM:
				emitSetElemIC(ra, rb, c & 0xFFF, c >>> 12);

			case IrOp.DEF_ARR_EL:
				loadV(0, ra); loadV(1, rb); loadV(2, c);
				callHelper(H_DEF_ELEM); checkExc();

			case IrOp.APPEND_ARR:
				loadV(0, ra); loadV(1, rb); callHelper(H_APPEND_ARR); checkExc();
				storeV(c, 0); setKnownInt(c, false);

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
				loadV(0, rb); callHelper(c == 1 ? H_TO_PROPKEY : H_TO_STR); checkExc(); storeV(ra, 0);
				setKnownInt(ra, false);

			// ---- Globals, Cells, Upvalues ----
			case IrOp.GET_GLOB | IrOp.GET_GLOB_UNDEF:
				if (usesGlob) ldr64(0, R_GLOB, c * 8)
				else { ldr64(16, R_HELP, H_CONST_GLOBALS * 8); ldr64(0, 16, c * 8); }
				movI64(16, Val.HOLE());
				var slow = a.newLabel(), done = a.newLabel();
				a.cmpR(true, 0, 16);
				a.bcond(Asm.EQ, slow);
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				var forTypeof = op == IrOp.GET_GLOB_UNDEF ? 1 : 0;
				addCold(() -> {
					// (an accessor of the global object: its getter; else a ReferenceError, or undefined for typeof)
					a.bind(slow);
					a.movI(false, 0, c, 0);
					a.movI(false, 1, forTypeof, 0);
					callHelper(H_GLOB_GET); checkExc();
					a.bLabel(done);
				});

			case IrOp.SET_GLOB:
				// inline only where the write state is GLOB_MANY (no attribute bits): else hGlobSet
				var r1 = regOf(ra, 0);
				var base = usesGlob ? R_GLOB : 16;
				if (!usesGlob) ldr64(16, R_HELP, H_CONST_GLOBALS * 8);
				var slow = a.newLabel(), done = a.newLabel();
				globStateAddr(a, base, c);
				a.ldst(true, 1, false, false, 17, 17, 0);
				a.cmpI(false, 17, Ir.GLOB_MANY);
				a.bcond(Asm.NE, slow);
				str64(r1, base, c * 8);
				a.bind(done);
				var strict = p.strict ? 1 : 0;
				addCold(() -> {
					a.bind(slow);
					if (r1 != 1) a.movR(true, 1, r1);
					a.movI(false, 0, c, 0);
					a.movI(false, 2, strict, 0);
					callHelper(H_GLOB_SET); checkExc();
					a.bLabel(done);
				});

			case IrOp.GLOBAL_DECL:
				flushPins();
				a.movI(false, 0, p.id, 0);
				a.movI(false, 1, c, 0);
				a.movR(true, 2, R_REGS);
				a.movR(true, 3, R_FN);
				callHelper(H_GLOB_DECL); checkExc();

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
				if (!isKnownInt(rb)) emitWb(16);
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
				if (!isKnownInt(ra)) emitWb(16);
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
					emitWb(16);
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
				loadV(0, rb); loadV(1, rb + 1); loadV(2, rb + 2); a.movI(false, 3, c, 0);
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
				loadV(0, ra); loadV(1, rb); loadV(2, c & 0xFFFF);
				a.movI(false, 3, (c >>> 16) & 0xFF, 0);
				callHelper(H_DEF_METH_COMP); checkExc();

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
				loadV(0, ra); callHelper(H_FOROF_ST); checkExc(); storeV(ra, 0);
				movI64(0, Val.UNDEF()); storeV(rb, 0); storeV(c, 0);
				setKnownInt(ra, false);
				setKnownInt(rb, false);
				setKnownInt(c, false);

			case IrOp.FOR_OF_NEXT:
				loadV(0, c);
				callHelper(H_FOROF_NX); checkExc();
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

			case IrOp.ITER_CLOSE:
				loadV(0, ra); callHelper(H_ITER_CLOSE); checkExc();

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
			checkExc();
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
			// ToNumber(x), then negated at gotA (0 - x would give +0 for a zero)
			a.bind(slow);
			loadV(0, rb);
			callHelper(H_TO_NUM);
			checkExc();
			var sIsInt = a.newLabel();
			a.cmpR(true, 0, R_TINT);
			a.bcond(Asm.HS, sIsInt);
			a.fmovFromGpr(Asm.D0, 0);
			a.bLabel(gotA);
			a.bind(sIsInt);
			a.scvtf(false, Asm.D0, 0);
			a.bLabel(gotA);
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
		a.tbz(2, 4, slow, true); // STR_FLAG_ROPE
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
		// 2) Spec (UNDEF=0, NULL=1, FALSE=2 -> falsy; TRUE=3 / Symbol -> truthy!)
		a.bind(notInt);
		a.asrI(true, 16, r1, 48);
		a.cmnI(true, 16, 2); // T_SPEC (-2)
		a.bcond(Asm.NE, notSpec);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.cmpI(true, 16, 3); // TRUE == 3 or Symbol (> 5)
		a.bcond(Asm.HS, trueL);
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
					a.tbz(2, 4, slow, true); // STR_FLAG_ROPE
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
	function emitInlineNewObj(ra:Int, fixedProto:I64, useDefaultProto:Bool, inlineN:Int = 4) {
		var inlN = inlineN == 2 || inlineN == 8 ? inlineN : 4;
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
		if (useDefaultProto) {
			var allocSz = Val.objAllocSize(inlN);
			var rsh = inlN == 2 ? Heap.rootShape2 : (inlN == 8 ? Heap.rootShape8 : Heap.rootShape);
			var rsid = Mem.getI32(rsh, Val.SH_ID);
			a.addSubI(0, true, 1, 0, allocSz);
			a.cmpR(true, 1, 17);
			a.bcond(Asm.HI, slow);
			str64(1, 16, Val.HCTL_BUMP);
			a.movI(true, 17, allocSz, Val.GC_OBJ);
			str64(17, 0, 0);
			a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = payload Obj*
			a.movI(false, 16, rsid, 0);
			a.ldst(false, 4, false, false, 16, 0, Val.OBJ_SHAPE_ID);
			a.ldst(false, 4, false, false, Asm.ZR, 0, Val.OBJ_CAP);
			movPtr(16, rsh);
			str64(16, 0, Val.OBJ_SHAPE);
			str64(Asm.ZR, 0, Val.OBJ_OVERFLOW);
			ldr64(16, R_HELP, H_CONST_OBJ_PROTO * 8);
			str64(16, 0, Val.OBJ_PROTO);
		} else {
			a.ldst(true, 4, false, false, 5, 4, Val.SH_ALLOC_SZ);
			a.addSubR(0, true, 1, 0, 5);
			a.cmpR(true, 1, 17);
			a.bcond(Asm.HI, slow);
			str64(1, 16, Val.HCTL_BUMP);
			a.ldst(false, 4, false, false, 5, 0, 0);
			a.movI(false, 17, Val.GC_OBJ, 0);
			a.ldst(false, 4, false, false, 17, 0, 4);
			a.addSubI(0, true, 0, 0, Val.GC_HDR); // x0 = payload Obj*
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
			if (useDefaultProto) {
				ldr64(0, R_HELP, H_CONST_OBJ_PROTO * 8);
				a.movI(false, 1, inlN, 0);
				callHelper(H_NEW_OBJ_N);
			} else {
				a.movR(true, 0, 2);
				callHelper(H_NEW_OBJ);
			}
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
		var wbHit = a.newLabel();
		a.cbz(true, 6, wbHit);
		str64(6, 16, Val.OBJ_SHAPE);
		a.ldst(true, 4, false, false, 7, 6, Val.SH_ID);
		a.ldst(false, 4, false, false, 7, 16, Val.OBJ_SHAPE_ID);
		a.bind(wbHit);
		emitWb(16);
		a.bLabel(done);
		a.bind(ovfWrite);
		// Overflow overwrite only (transition needs overflow growth -> slow)
		a.cbz(true, 6, slow, true);
		ldr64(7, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 5, 5, Val.OBJ_INLINE_N);
		a.ldstR(false, 8, false, true, rVal, 7, 5, true, 6);
		emitWb(16);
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
				// a way to a tracked field (Heap.fieldTypes): store only a value of its type, else the helper
				var ft = sid > 0 && (sid & Val.Heap.FT_WAY_BIT) != 0 ? Val.Heap.wayFieldType(sid, sl, dstSh) : Val.Heap.FT_GENERIC;
				if (ft == Val.Heap.FT_NONE) continue;
				if (sid > 0) sid &= ~Val.Heap.FT_WAY_BIT;
				var nextWay = a.newLabel();
				if (sid < 4096) a.cmpI(false, 17, sid);
				else { a.movI(false, 2, sid, 0); a.cmpR(false, 17, 2); }
				a.bcond(Asm.NE, nextWay);
				if (ft == Val.Heap.FT_INT) {
					a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow);
				} else if (ft > 0) {
					checkTagIn(rVal, 2, 4); a.bcond(Asm.NE, slow);
					a.logicI(0, true, 2, rVal, -1, 0xFFFF);
					a.ldst(true, 4, false, false, 17, 2, Val.OBJ_SHAPE_ID);
					if (ft < 4096) a.cmpI(false, 17, ft);
					else { a.movI(false, 2, ft, 0); a.cmpR(false, 17, 2); }
					a.bcond(Asm.NE, slow);
				}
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
				if (!isKnownInt(rb)) emitWb(16);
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

	// x0 = a Float64Array element as a Val: its bits can be any NaN, and a NaN goes the slow way (which
	// canonicalizes it), since a NaN with tag bits would read as a tagged value.
	function emitLoadF64Canon(rData:Int, rIdx:Int, slow:Int) {
		a.ldstR(true, 8, false, true, 0, rData, rIdx, true, 6);
		a.fmovFromGpr(Asm.D0, 0);
		a.fcmp(Asm.D0, Asm.D0);
		a.bcond(Asm.VS, slow);
	}

	// ---- Inline Packed-Array GET_ELEM ----
	function emitGetElemIC(ra:Int, rb:Int, rk:Int, eicIdx:Int) {
		var eic = p.elemIcs.add(eicIdx * Val.EIC_SIZE);
		var kinds = Mem.getI32(eic, Val.EIC_KINDS);
		var kIdx = isKnownInt(rk);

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
			emitStrLatin1(slow);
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
			} else if (kinds == (1 << Val.ELEM_HOLEY_INT)) {
				a.cmpI(false, 17, Val.ELEM_HOLEY_INT); a.bcond(Asm.NE, slow);
				a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6);
				a.movI(false, 17, 0x80000000, 0);
				a.cmpR(false, 0, 17); a.bcond(Asm.EQ, slow); // a hole
				a.logicR(1, true, 0, 0, R_TINT);
			} else if (kinds == (1 << Val.ELEM_F64) || kinds == (1 << Val.ELEM_I32) || kinds == (1 << Val.ELEM_U8)) {
				var preferKind = kinds == (1 << Val.ELEM_F64) ? Val.ELEM_F64 : (kinds == (1 << Val.ELEM_I32) ? Val.ELEM_I32 : Val.ELEM_U8);
				a.cmpI(false, 17, preferKind); a.bcond(Asm.NE, slow);
				if (preferKind == Val.ELEM_F64) emitLoadF64Canon(16, rIdx, slow);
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
					case _:              [Val.ELEM_INT, Val.ELEM_DBL, Val.ELEM_HOLEY_DBL, Val.ELEM_F64, Val.ELEM_VAL, Val.ELEM_HOLEY, Val.ELEM_HOLEY_INT];
				};
				for (ki in 0...order.length) {
					var k = order[ki];
					var nxt = ki + 1 < order.length ? a.newLabel() : slow;
					a.cmpI(false, 17, k); a.bcond(Asm.NE, nxt);
					if (k == Val.ELEM_INT) {
						a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6);
						a.logicR(1, true, 0, 0, R_TINT);
					} else if (k == Val.ELEM_F64) {
						emitLoadF64Canon(16, rIdx, slow);
					} else if (k == Val.ELEM_HOLEY_INT) {
						a.ldstR(true, 4, false, false, 0, 16, rIdx, true, 6);
						a.movI(false, 17, 0x80000000, 0);
						a.cmpR(false, 0, 17); a.bcond(Asm.EQ, slow); // a hole
						a.logicR(1, true, 0, 0, R_TINT);
					} else if (k == Val.ELEM_DBL || k == Val.ELEM_VAL) {
						a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
					} else {
						a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
						movI64(17, Val.HOLE());
						a.cmpR(true, 0, 17); a.bcond(Asm.EQ, slow); // a hole reads the prototype chain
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

		// Dense integer-indexed Obj fast path (`obj[intIdx]` when EIC_BIT_OBJ_INT seen!)
		if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
			var rObj = regOf(rb, 0), rIdx = regOf(rk, 1);
			var slow2 = a.newLabel(), done2 = a.newLabel();
			checkTag(rObj, 4); a.bcond(Asm.NE, slow2);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow2); }
			a.logicI(0, true, 16, rObj, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
			a.cbz(false, 17, slow2, true);
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_CAP);
			a.tbz(17, 30, slow2, true);
			a.cmpR(false, rIdx, 17); a.bcond(Asm.HS, slow2);
			ldr64(16, 16, Val.OBJ_OVERFLOW);
			a.ldstR(true, 8, false, true, 0, 16, rIdx, true, 6);
			movI64(17, Val.HOLE());
			a.cmpR(true, 0, 17); a.bcond(Asm.EQ, slow2);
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
		// Skip fast path if object has accessors / host / proxy flag (hdr[-2] & 1)
		a.addSubI(2, true, 17, 16, 2);
		a.ldst(true, 1, false, false, 17, 17, 0);
		a.tbz(17, 0, slow, true);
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
		a.tbz(4, 4, slow, true); // rope (never hashed in place) -> slow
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
		// Skip fast path if object has accessors / host / proxy flag (hdr[-2] & 1)
		a.addSubI(2, true, 17, 16, 2);
		a.ldst(true, 1, false, false, 17, 17, 0);
		a.tbz(17, 0, slow, true);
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
		var wbObjE = a.newLabel();
		a.cbz(true, 15, wbObjE);
		str64(15, 16, Val.OBJ_SHAPE);
		a.ldst(true, 4, false, false, 4, 15, Val.SH_ID);
		a.ldst(false, 4, false, false, 4, 16, Val.OBJ_SHAPE_ID);
		a.bind(wbObjE);
		emitWb(16);
		a.bLabel(done);
		a.bind(ovfWrite);
		a.cbz(true, 15, slow, true);
		ldr64(4, 16, Val.OBJ_OVERFLOW);
		a.addSubI(2, false, 7, 7, Val.OBJ_INLINE_N);
		a.ldstR(false, 8, false, true, rVal, 4, 7, true, 6);
		emitWb(16);
		a.bLabel(done);
		// Inline Dict-mode overwrite fast path (x16=Obj*, x3=Str*, rVal untouched!)
		a.bind(dictPath);
		a.ldst(true, 4, false, false, 4, 16, Val.OBJ_CAP);
		a.tbz(4, 30, slow, true); // proto object -> slow (needs Heap.bumpEpoch)
		a.ldst(true, 4, false, false, 4, 3, Val.STR_HASH);
		a.cbz(false, 4, slow);
		a.ldst(true, 4, false, false, 5, 3, Val.STR_FLAGS);
		a.tbz(5, 1, slow, true); // UTF-16 -> slow
		a.tbz(5, 4, slow, true); // rope (never hashed in place) -> slow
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
		loadV(16, ra);
		a.logicI(0, true, 16, 16, -1, 0xFFFF);
		ldr64(16, 16, Val.OBJ_SHAPE);
		emitWb(16);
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
				else if (kinds == (1 << Val.ELEM_HOLEY_INT)) Val.ELEM_HOLEY_INT
				else -1;

			if (preferKind == Val.ELEM_F64 || preferKind == Val.ELEM_HOLEY_DBL || preferKind == Val.ELEM_I32 || preferKind == Val.ELEM_U8
				|| preferKind == Val.ELEM_HOLEY_INT) {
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
				} else if (preferKind == Val.ELEM_I32 || preferKind == Val.ELEM_HOLEY_INT) {
					if (!kVal) { a.cmpR(true, rVal, R_TINT); a.bcond(Asm.LO, slow); }
					if (preferKind == Val.ELEM_HOLEY_INT) {
						// the int HOLE_I32 is the hole: storing it goes the slow way (a transition)
						a.movI(false, 3, 0x80000000, 0);
						a.cmpR(false, rVal, 3); a.bcond(Asm.EQ, slow);
					}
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
						if (!kVal) {
							a.logicI(0, true, 16, rArr, -1, 0xFFFF);
							emitWb(16);
						}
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

		// Dense integer-indexed Obj SET_ELEM fast path (`obj[intIdx] = val` when EIC_BIT_OBJ_INT seen!)
		if ((kinds & Val.EIC_BIT_OBJ_INT) != 0) {
			var kIdx = isKnownInt(rb), kVal = isKnownInt(rv);
			var rObj = regOf(ra, 0), rIdx = regOf(rb, 1), rVal = regOf(rv, 2);
			var slow2 = a.newLabel(), done2 = a.newLabel();
			checkTag(rObj, 4); a.bcond(Asm.NE, slow2);
			if (!kIdx) { a.cmpR(true, rIdx, R_TINT); a.bcond(Asm.LO, slow2); }
			a.logicI(0, true, 16, rObj, -1, 0xFFFF);
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_SHAPE_ID);
			a.cbz(false, 17, slow2, true);
			a.ldst(true, 4, false, false, 17, 16, Val.OBJ_CAP);
			a.tbz(17, 30, slow2, true);
			a.cmpR(false, rIdx, 17); a.bcond(Asm.HS, slow2);
			ldr64(3, 16, Val.OBJ_OVERFLOW);
			a.ldstR(false, 8, false, true, rVal, 3, rIdx, true, 6);
			if (!kVal) emitWb(16);
			a.bind(done2);
			addCold(() -> {
				a.bind(slow2);
				loadV(0, ra); loadV(1, rb); loadV(2, rv); movPtr(3, eic);
				callHelper(H_SET_ELEM); checkExc();
				a.bLabel(done2);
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
		if (inCold) restoreColdShadow() else clearShadow();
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
			if ((isEligible(cp) || (cp.virtualArgs && nargs <= 8)) && !cp.needsNewTarget && !cp.hasCheckCtor && !cp.isClassCtor) {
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
				if (cp.virtualArgs) {
					for (i in 0...nargs) {
						loadV(2, argBase + i);
						str64(2, 0, (cp.vaBaseReg + i) * 8);
					}
					movI64(2, Val.ofInt(nargs));
					str64(2, 0, cp.vaLenReg * 8);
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
		if (inCold) restoreColdShadow() else clearShadow();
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
		// (every time: the slow path rejoins after the call, having run it generically, so a check made
		// for an earlier fused call says nothing about the epoch here)
		function guardEpoch() {
			ldr64(16, R_HELP, H_CONST_EPOCH_PTR * 8);
			a.ldst(true, 4, false, false, 17, 16, 0);
			if (curEpoch < 4096) a.cmpI(false, 17, curEpoch);
			else { a.movI(false, 16, curEpoch, 0); a.cmpR(false, 17, 16); }
			a.bcond(Asm.NE, slow);
		}
		switch bid {
			case Rt.B_ARR_PUSH if (nargs == 1):
				var growSlow = a.newLabel();
				var kVal = isKnownInt(argBase);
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
				if (!kVal) emitWb(16);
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
					emitWb(16);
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
				emitStrLatin1(slow);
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
				emitStrLatin1(slow);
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
				var notArr = a.newLabel(), retFalse = a.newLabel();
				checkTag(rArg, 5); a.bcond(Asm.NE, notArr); // T_ARR (-5)
				a.logicI(0, true, 16, rArg, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
				a.cmpI(false, 17, Val.ELEM_U8); a.bcond(Asm.HS, retFalse);
				movI64(0, Val.TRUE()); a.bLabel(done);
				a.bind(notArr);
				checkTag(rArg, 4); a.bcond(Asm.NE, retFalse); // T_OBJ (-4): Proxy may wrap an Array!
				a.logicI(0, true, 16, rArg, -1, 0xFFFF);
				a.addSubI(2, true, 17, 16, 2);
				a.ldst(true, 1, false, false, 17, 17, 0);
				a.tbz(17, 0, slow, true);
				a.bind(retFalse);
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
		function guardBuiltin(slow:Int) {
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
				emitWb(16);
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
				emitWb(16);
				a.logicR(1, true, 0, 2, R_TINT);
				a.bind(done);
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
				emitStrLatin1(slow);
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
				emitStrLatin1(slow);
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
				var slow = a.newLabel(), done = a.newLabel(), noL = a.newLabel(), notArr = a.newLabel();
				guardBuiltin(slow);
				loadV(0, argBase);
				checkTag(0, 5); // T_ARR (-5)
				a.bcond(Asm.NE, notArr);
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.ldst(true, 4, false, false, 17, 16, Val.ARR_KIND);
				a.cmpI(false, 17, Val.ELEM_U8); a.bcond(Asm.HS, noL);
				movI64(0, Val.TRUE());
				a.bLabel(done);
				a.bind(notArr);
				checkTag(0, 4); a.bcond(Asm.NE, noL); // T_OBJ (-4): Proxy may wrap an Array!
				a.logicI(0, true, 16, 0, -1, 0xFFFF);
				a.addSubI(2, true, 17, 16, 2);
				a.ldst(true, 1, false, false, 17, 17, 0);
				a.tbz(17, 0, slow, true);
				a.bind(noL);
				movI64(0, Val.FALSE());
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_RX_EXEC if (isMethod && nargs == 1):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb);
				loadV(1, argBase);
				callHelper(H_RX_EXEC);
				checkExc();
				clearShadow();
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case Rt.B_STR_REPLACE if (isMethod && nargs == 2):
				var slow = a.newLabel(), done = a.newLabel();
				guardBuiltin(slow);
				loadV(0, rb);
				loadV(1, argBase);
				loadV(2, argBase + 1);
				callHelper(H_STR_REPLACE);
				checkExc();
				clearShadow();
				a.bind(done);
				storeV(ra, 0);
				setKnownInt(ra, false);
				addCold(() -> { a.bind(slow); emitCallSlow(rb, fnReg, argBase, nargs, isMethod, cic); a.bLabel(done); });
				return true;

			case _:
				return false;
		}
	}
}
