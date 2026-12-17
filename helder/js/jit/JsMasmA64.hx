package helder.js.jit;

import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.Masm;
import hxmc.I64;
import hxmc.a64.Asm;

// The JS engine's operations over the ARM64 masm (see Masm, JsMasm): NaN-boxed values (Val: a value's
// top 16 bits are its tag; ints, doubles, pointers), the runtime's helpers table (JitA64.H_*, its
// address pinned in R_HELP by JitA64.entryTramp), the write barrier, strings.
@:hxmc.unsafe(gc)
@:allow(helder.js.jit)
class JsMasmA64 extends MasmA64 {
	static inline var R_HELP = 22; // x22: the helpers table (JitA64.R_HELP)
	// Single-instruction ARM64 logical-immediate OR: ORR Xd, Xn, #0xFFFF000000000000 (N=1, immr=16, imms=15)
	inline function boxIntTag(xd:Int, xn:Int) a.b.u32(0xB2400000 | (1 << 22) | (16 << 16) | (15 << 10) | ((xn & 31) << 5) | (xd & 31));
	// 3-ins ARM64 T_OBJ tag check + untag: EOR dst, s, #0xFFFC000000000000; TST dst, #0xFFFF000000000000; B.NE deopt
	function checkUntagObj(d:Int, s:Int, deopt:Int) {
		var dst = (d == s) ? 16 : d;
		a.b.u32(0xD2400000 | (1 << 22) | (14 << 16) | (13 << 10) | ((s & 31) << 5) | (dst & 31));
		a.b.u32(0xF240001F | (1 << 22) | (16 << 16) | (15 << 10) | ((dst & 31) << 5));
		a.bcond(Asm.NE, deopt);
		if (dst != d) a.movR(true, d, dst);
	}
	// Registers a tier keeps TAG_INT and TAG_MIN in (Tier 1: x27, x28), else -1: built in x16 or x17
	var tagIntReg = -1;
	var tagMinReg = -1;
	// Flags of r - TAG_INT (unsigned: HS = an int; through x17, or x16 when r is x17)
	function cmpTint(r:Int) {
		if (tagIntReg >= 0) { a.cmpR(true, r, tagIntReg); return; }
		var sc = r == 17 ? 16 : 17;
		a.movI(true, sc, 0, 0xFFFF0000);
		a.cmpR(true, r, sc);
	}
	// Flags of r - TAG_MIN (unsigned: HS = not a double; through x17, or x16 when r is x17)
	function cmpTmin(r:Int) {
		if (tagMinReg >= 0) { a.cmpR(true, r, tagMinReg); return; }
		var sc = r == 17 ? 16 : 17;
		a.movI(true, sc, 0, 0xFFF90000);
		a.cmpR(true, r, sc);
	}
	// Boxed value in s -> its i32 in d, as UNBOX_I32 does: ints inline, integral doubles (not -0) in
	// cold code that branches back to `got`, anything else to `deopt`. Falls through on the int path.
	// s must not be x16/x17.
	function unboxI32(s:Int, d:Int, deopt:Int, got:Int) {
		var tryDbl = a.newLabel();
		cmpTint(s);
		a.bcond(Asm.LO, tryDbl);
		a.movR(false, d, s);
		outOfLine(() -> {
			a.bind(tryDbl);
			cmpTmin(s);
			a.bcond(Asm.HS, deopt);
			a.fmovFromGpr(0, s);
			a.fcvtzs(false, 16, 0);
			a.scvtf(false, 1, 16);
			a.fcmp(0, 1);
			a.bcond(Asm.NE, deopt);
			var ok = a.newLabel();
			a.cbz(false, 16, ok, true);
			a.tbz(s, 63, deopt, true);
			a.bind(ok);
			a.movR(false, d, 16);
			a.bLabel(got);
		});
	}
	// Boxed value in s -> ToInt32 in d, as TO_I32_TRUNC does: ints inline, doubles in cold code that
	// branches back to `got` (below 2^52 unless FJCVTZS converts any), anything else to `deopt`.
	// s must not be x16/x17.
	function truncI32(s:Int, d:Int, deopt:Int, got:Int) {
		var notInt = a.newLabel();
		cmpTint(s);
		a.bcond(Asm.LO, notInt);
		if (d != s) a.movR(false, d, s);
		outOfLine(() -> {
			a.bind(notInt);
			cmpTmin(s);
			a.bcond(Asm.HS, deopt);
			#if (helder.os == "macos")
			a.fmovFromGpr(Asm.D0, s);
			fjcvtzs(d, Asm.D0);
			#else
			a.lsrI(true, 16, s, 52);
			a.movI(false, 17, 0x7FF, 0);
			a.logicR(0, false, 16, 16, 17);
			a.cmpI(false, 16, 1075);
			a.bcond(Asm.HS, deopt);
			a.fmovFromGpr(Asm.D0, s);
			a.fcvtzs(true, d, Asm.D0);
			#end
			a.bLabel(got);
		});
	}
	// Flags of r's tag (sign-extended, through x16) against -negTag
	function checkTag(r:Int, negTag:Int) {
		a.asrI(true, 16, r, 48);
		a.cmnI(true, 16, negTag);
	}
	// d = the pointer in s, whose tag is known (the low 48 bits)
	inline function untagKnown(d:Int, s:Int, negTag:Int) {
		a.logicI(0, true, d, s, -1, 0xFFFF);
	}
	// d = the pointer in s, which must carry tag 0x10000 - negTag, else to fail (s is not x16 unless
	// negTag is 4)
	function untagChecked(d:Int, s:Int, negTag:Int, fail:Int) {
		if (negTag == 4) {
			checkUntagObj(d, s, fail);
		} else {
			checkTag(s, negTag);
			a.bcond(Asm.NE, fail);
			a.logicI(0, true, d, s, -1, 0xFFFF);
		}
	}
	// to l if r's tag compares c with 0x10000 - negTag
	function branchTag(c:Cond, r:Int, negTag:Int, l:Int) {
		checkTag(r, negTag);
		a.bcond(MasmA64.cc(c), l);
	}
	// d = the helper table's entry hid (H_CONST_EPOCH_PTR, ...)
	inline function loadHelperSlot(d:Int, hid:Int) ldr64(d, R_HELP, hid * 8);
	// Helper hid of two doubles x, y (in d0, d1; y is not d0), its result in d0 (scratchF0)
	function callHelperF64(hid:Int, x:Int, y:Int) {
		if (x != 0) fmovD(0, x);
		if (y != 1) fmovD(1, y);
		callHelper(hid);
	}
	// d = ToInt32 of the boxed value s: an int inline, a double out of line (below 2^52 unless FJCVTZS
	// converts any; continuing at then, else after); else to fail (s is not x16, x17)
	function truncValueToInt32(d:Int, s:Int, fail:Int, then:Int = -1) {
		var got = then >= 0 ? then : a.newLabel();
		truncI32(s, d, fail, got);
		if (then < 0) a.bind(got);
	}
	// fd = the number in the boxed value s (an int converted out of line), else to fail
	function unboxDouble(fd:Int, s:Int, fail:Int) {
		var isInt = a.newLabel(), got = a.newLabel();
		cmpTmin(s);
		a.bcond(Asm.HS, isInt);
		a.fmovFromGpr(fd, s);
		a.bind(got);
		outOfLine(() -> {
			a.bind(isInt);
			cmpTint(s);
			a.bcond(Asm.LO, fail);
			a.scvtf(false, fd, s);
			a.bLabel(got);
		});
	}
	// fd = the number in the boxed value s, an int converted inline (for code already out of line),
	// else to fail
	function unboxNumber(fd:Int, s:Int, fail:Int) {
		var isDbl = a.newLabel(), got = a.newLabel();
		cmpTmin(s);
		a.bcond(Asm.LO, isDbl);
		cmpTint(s);
		a.bcond(Asm.LO, fail);
		a.scvtf(false, fd, s);
		a.bLabel(got);
		a.bind(isDbl);
		a.fmovFromGpr(fd, s);
		a.bind(got);
	}
	// d = the boxed double fs (a double's bits are its Val)
	inline function boxDouble(d:Int, fs:Int) a.fmovToGpr(d, fs);
	// d = true if the low 32 bits of s are not 0, else false (through x16, x17)
	function boxBool(d:Int, s:Int) {
		a.cmpI(false, s, 0);
		movI64(16, Val.TRUE());
		movI64(17, Val.FALSE());
		a.csel(true, d, 16, 17, Asm.NE);
	}
	// d = true if the flags say c, else false (through x16, x17)
	function boxBoolIf(c:Cond, d:Int) {
		movI64(16, Val.TRUE());
		movI64(17, Val.FALSE());
		a.csel(true, d, 16, 17, MasmA64.cc(c));
	}
	// d = true if the doubles x and y compare c (a double condition, see Cond), else false (through x16,
	// x17)
	function boxCmpF64(c:Cond, d:Int, x:Int, y:Int) {
		a.fcmp(x, y);
		boxBoolIf(c, d);
	}
	// d = 1 if s is (isNullish) or is not undefined or null, else 0: s - undefined <= 1 unsigned (null
	// is undefined + 1; through x16)
	function nullishSet(isNullish:Bool, d:Int, s:Int) {
		movI64(16, Val.UNDEF());
		a.addSubR(2, true, 16, s, 16);
		a.cmpI(true, 16, 1);
		a.cset(false, d, isNullish ? Asm.LS : Asm.HI);
	}
	// to l if the value s is (isInt) or is not a boxed int (through x17, or x16 when s is x17)
	function branchInt(isInt:Bool, s:Int, l:Int) {
		cmpTint(s);
		a.bcond(isInt ? Asm.HS : Asm.LO, l);
	}
	// to l if the value s is (isDbl) or is not a double (through x17, or x16 when s is x17)
	function branchDouble(isDbl:Bool, s:Int, l:Int) {
		cmpTmin(s);
		a.bcond(isDbl ? Asm.LO : Asm.HS, l);
	}
	// to l if the double in the value s is 0, -0 or NaN (through d0)
	function branchFalsyDouble(s:Int, l:Int) {
		a.fmovFromGpr(0, s);
		a.fcmpZero(0);
		a.bcond(Asm.EQ, l);
		a.bcond(Asm.VS, l);
	}
	// t = the tag of the value s (sign-extended), for branchTagIn
	inline function loadTag(t:Int, s:Int) a.asrI(true, t, s, 48);
	// to l if the tag t (loadTag) compares c with 0x10000 - negTag
	function branchTagIn(c:Cond, t:Int, negTag:Int, l:Int) {
		a.cmnI(true, t, negTag);
		a.bcond(MasmA64.cc(c), l);
	}
	// to l if the value s is (isObj) or is not a function, an array or an object (through x16)
	function branchObject(isObj:Bool, s:Int, l:Int) {
		a.asrI(true, 16, s, 48);
		a.addSubI(0, true, 16, 16, 0x10000 - Val.T_FN);
		a.cmpI(true, 16, Val.T_OBJ - Val.T_FN);
		a.bcond(isObj ? Asm.LS : Asm.HI, l);
	}
	// to l if the value s is (isNullish) or is not undefined or null: s - undefined <= 1 unsigned
	// (through x16, x17)
	function branchNullish(isNullish:Bool, s:Int, l:Int) {
		movI64(17, Val.UNDEF());
		a.addSubR(2, true, 16, s, 17);
		a.cmpI(true, 16, 1);
		a.bcond(isNullish ? Asm.LS : Asm.HI, l);
	}
	// d = the value s as an index: an int's low 32 bits, or an integral double's (-0: 0; FJCVTZS where
	// it converts any); else to fail. d's upper half may keep an int's tag: the accesses and 32-bit
	// compares read the low half (through x16 or x17, d0, d1)
	function unboxIndex(d:Int, s:Int, fail:Int) {
		var ok = a.newLabel();
		if (d != s) a.movR(true, d, s);
		cmpTint(d);
		a.bcond(Asm.HS, ok);
		cmpTmin(d);
		a.bcond(Asm.HS, fail);
		a.fmovFromGpr(Asm.D0, d);
		#if (helder.os == "macos")
		fjcvtzs(d, Asm.D0);
		a.bcond(Asm.NE, fail);
		#else
		a.fcvtzs(false, d, Asm.D0);
		a.scvtf(false, 1, d);
		a.fcmp(Asm.D0, 1);
		a.bcond(Asm.NE, fail);
		#end
		a.bind(ok);
	}
	// d = the boxed int of s, whose upper half is zero (a 32-bit load's)
	inline function boxInt32Zx(d:Int, s:Int) boxIntTag(d, s);
	// The write barrier (SsaLower.writeBarrier): to l if the object at obj is old and not remembered
	// (its GC header byte, at -3, is 2; through w17, obj is not x17)
	function branchUnremembered(obj:Int, l:Int) {
		a.b.u32(0x385FD000 | ((obj & 31) << 5) | 17); // ldurb w17, [obj, #-3]
		a.tbz(17, 1, l, true); // tbnz w17, #1
	}
	// to l unless the value s is a young heap reference (its header byte 0; through x16, x17). A heap
	// reference as Val.isPtr has it: T_CELL..T_STR, or T_SPEC above 5 (a symbol, a BigInt)
	function branchNotYoungRef(s:Int, l:Int) {
		a.asrI(true, 16, s, 48);
		a.addSubI(0, true, 16, 16, 7);
		a.cmpI(true, 16, 5);
		a.bcond(Asm.HI, l); // a number
		a.logicI(0, true, 16, s, -1, 0xFFFF);
		a.cmpI(true, 16, 5);
		a.bcond(Asm.LS, l); // undefined, null, a boolean, the hole (no pointer has these low bits)
		a.b.u32(0x385FD000 | (16 << 5) | 17); // ldurb w17, [x16, #-3]
		a.cbz(false, 17, l, true); // cbnz: old or remembered
	}
	// H_WB_STUB remembers the object at obj (every register kept; it takes obj in x16)
	function callBarrierStub(obj:Int) {
		if (obj != 16) a.movR(true, 16, obj);
		ldr64(17, R_HELP, JitA64.H_WB_STUB * 8);
		a.blr(17);
	}
	// branchNotYoungRef can test val after branchUnremembered on obj (neither is x16 or x17)
	inline function barrierCanFilter(obj:Int, val:Int):Bool return val != 16 && val != 17 && obj != 16 && obj != 17;
	// d = the pointer s (its top 16 bits 0) with the tag 0x10000 - negTag (through x16; s is not x16)
	function tagPtr(d:Int, s:Int, negTag:Int) {
		movI64(16, (0x10000 - negTag : I64) << 48);
		a.logicR(1, true, d, s, 16);
	}
	// the flags of s's top 16 bits (sign-extended) + k against n, all 64 bits (through x16)
	function cmpTagOffset(s:Int, k:Int, n:Int) {
		a.asrI(true, 16, s, 48);
		a.addSubI(0, true, 16, 16, k);
		a.cmpI(true, 16, n);
	}
	// Calls the stub hid, which takes r's value in x16 and leaves its result there, keeping every other
	// register but x17 and x30: the result into r
	function callStub(hid:Int, r:Int) {
		if (r != 16) a.movR(true, 16, r);
		ldr64(17, R_HELP, hid * 8);
		a.blr(17);
		if (r != 16) a.movR(true, r, 16);
	}
	// Calls the runtime helper hid through the helpers table (through x16); a tier that caches values in
	// registers overrides it to forget them
	function callHelper(hid:Int) {
		ldr64(16, R_HELP, hid * 8);
		a.blr(16);
	}
	// to l if the stack pointer is below (unsigned) the helper table's entry hid (through x16, x17)
	function branchStackBelow(hid:Int, l:Int) {
		a.movSp(16, Asm.SP);
		ldr64(17, R_HELP, hid * 8);
		a.cmpR(true, 16, 17);
		a.bcond(Asm.LO, l);
	}
	// The flags of comparing the strings in the values x and y, by their code units and then their lengths,
	// for an unsigned condition (LO <, LS <=, HI >, HS >=); to slow unless both are flat one-byte strings.
	// Through x2-x7, x16 and x17 (for Tier 1, which keeps nothing there).
	function compareFlatStrings(x:Int, y:Int, slow:Int) {
		var cmpLen = a.newLabel(), loop = a.newLabel(), done = a.newLabel();
		checkTag(x, 3); a.bcond(Asm.NE, slow);
		checkTag(y, 3); a.bcond(Asm.NE, slow);
		a.logicI(0, true, 16, x, -1, 0xFFFF);
		a.logicI(0, true, 17, y, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 2, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 3, 17, Val.STR_FLAGS);
		a.logicR(1, false, 2, 2, 3);
		a.tbz(2, 1, slow, true); // STR_FLAG_UTF16
		a.tbz(2, 4, slow, true); // STR_FLAG_ROPE
		a.ldst(true, 4, false, false, 4, 16, Val.STR_LEN);
		a.ldst(true, 4, false, false, 5, 17, Val.STR_LEN);
		a.cmpR(false, 4, 5);
		a.csel(false, 6, 4, 5, Asm.LO); // w6 = the shorter length
		a.cbz(false, 6, cmpLen);
		a.addSubI(0, true, 16, 16, Val.STR_DATA);
		a.addSubI(0, true, 17, 17, Val.STR_DATA);
		a.movI(true, 7, 0, 0);
		a.bind(loop);
		a.ldstR(true, 1, false, false, 2, 16, 7, false, 3);
		a.ldstR(true, 1, false, false, 3, 17, 7, false, 3);
		a.cmpR(false, 2, 3);
		a.bcond(Asm.NE, done);
		a.addSubI(0, true, 7, 7, 1);
		a.cmpR(false, 7, 6);
		a.bcond(Asm.LO, loop);
		a.bind(cmpLen);
		a.cmpR(false, 4, 5);
		a.bind(done);
	}
	// r1, r2: two strings, not the same one. Branches to `equal` or `differ` when that is quick to tell: lengths
	// differ, both are interned (the intern table holds one string per content), or one code unit each in the
	// same encoding. Else to `slow` (the helper compares them). Clobbers x2, x16 and x17.
	function emitStrPairEq(r1:Int, r2:Int, equal:Int, differ:Int, slow:Int) {
		var notOne = a.newLabel(), u16 = a.newLabel(), cmpOne = a.newLabel();
		a.logicI(0, true, 16, r1, -1, 0xFFFF); // x16 = string a
		a.logicI(0, true, 17, r2, -1, 0xFFFF); // x17 = string b
		a.ldst(true, 4, false, false, 16, 16, Val.STR_LEN);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_LEN);
		a.cmpR(false, 16, 2);
		a.bcond(Asm.NE, differ);
		a.cmpI(false, 16, 1); a.bcond(Asm.NE, notOne);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 16, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_FLAGS);
		a.logicR(2, false, 16, 16, 2);
		a.tbz(16, 1, slow, true); // encodings differ (STR_FLAG_UTF16)
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.tbz(2, 1, u16, true);
		a.ldst(true, 1, false, false, 16, 16, Val.STR_DATA);
		a.ldst(true, 1, false, false, 2, 17, Val.STR_DATA);
		a.bLabel(cmpOne);
		a.bind(u16);
		a.ldst(true, 2, false, false, 16, 16, Val.STR_DATA);
		a.ldst(true, 2, false, false, 2, 17, Val.STR_DATA);
		a.bind(cmpOne);
		a.cmpR(false, 16, 2);
		a.bcond(Asm.EQ, equal);
		a.bLabel(differ);
		a.bind(notOne);
		a.logicI(0, true, 16, r1, -1, 0xFFFF);
		a.ldst(true, 4, false, false, 16, 16, Val.STR_FLAGS);
		a.ldst(true, 4, false, false, 2, 17, Val.STR_FLAGS);
		a.logicR(0, false, 16, 16, 2);
		a.tbz(16, 0, differ, true); // both interned
		a.bLabel(slow);
	}
}
