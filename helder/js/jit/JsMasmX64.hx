package helder.js.jit;

import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.jit.Masm;
import helder.js.jit.MasmX64.mem;
import hxmc.I64;
import hxmc.x64.Asm;
import hxmc.x64.Asm.CC;

// The JS engine's operations over the x86-64 masm (see Masm, JsMasm): NaN-boxed values (Val: a value's
// top 16 bits are its tag; ints, doubles, pointers), the runtime's helpers table (JitA64.H_*), the
// write barrier, strings.
@:hxmc.unsafe(gc)
@:allow(helder.js.jit)
class JsMasmX64 extends MasmX64 {
	// Registers a tier keeps TAG_INT and TAG_MIN in (Tier 1: R13, R14), else -1: from the constant pool
	var tagIntReg = -1;
	var tagMinReg = -1;
	// r |= an int's tag (its low half an int32, upper half zero)
	function boxIntTag(r:Int) {
		if (tagIntReg >= 0) a.aluRR(Asm.OR, 8, r, tagIntReg) else aluRipConst(Asm.OR, r, Val.TAG_INT());
	}
	// Flags of r - TAG_MIN (unsigned: AE = not a double)
	function cmpTmin(r:Int) {
		if (tagMinReg >= 0) a.aluRR(Asm.CMP, 8, r, tagMinReg) else aluRipConst(Asm.CMP, r, Val.TAG_MIN());
	}
	// Flags of r - TAG_INT (unsigned: AE = an int)
	function cmpTint(r:Int) {
		if (tagIntReg >= 0) a.aluRR(Asm.CMP, 8, r, tagIntReg) else aluRipConst(Asm.CMP, r, Val.TAG_INT());
	}
	// Boxed value in d -> its i32 in d, as UNBOX_I32 does: ints inline, integral doubles (not -0) in
	// cold code that jumps back to `got`, anything else to `deopt`. Falls through on the int path.
	// With src (the boxed value's own register) the value is checked there and copied to d once.
	// zx false: the int path may leave the tag in d's upper half (when src is d).
	function unboxI32(d:Int, deopt:Int, got:Int, src:Int = -1, zx:Bool = true) {
		if (src < 0) src = d;
		var tryDbl = a.newLabel();
		cmpTint(src);
		a.jcc(CC.B, tryDbl);
		if (src != d || zx) a.movRR(4, d, src);
		outOfLine(() -> {
			a.bind(tryDbl);
			if (src != d) a.movRR(8, d, src);
			cmpTmin(d);
			a.jcc(CC.AE, deopt);
			a.movqXR(Asm.XMM0, d);
			a.cvttsd2si(4, Asm.RCX, Asm.XMM0);
			a.cvtsi2sd(4, Asm.XMM0 + 1, Asm.RCX);
			a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
			a.jcc(CC.P, deopt);
			a.jcc(CC.NE, deopt);
			var ok = a.newLabel();
			a.testRR(4, Asm.RCX, Asm.RCX);
			a.jcc(CC.NE, ok);
			a.testRR(8, d, d);
			a.jcc(CC.S, deopt);
			a.bind(ok);
			a.movRR(4, d, Asm.RCX);
			a.jmp(got);
		});
	}
	// Boxed value in d -> ToInt32 in d's low half, as TO_I32_TRUNC does: ints inline (the tag stays in
	// the high half), doubles below 2^52 in cold code that jumps back to `got`, anything else to `deopt`.
	function truncI32(d:Int, deopt:Int, got:Int) {
		var notInt = a.newLabel();
		cmpTint(d);
		a.jcc(CC.B, notInt);
		outOfLine(() -> {
			a.bind(notInt);
			cmpTmin(d);
			a.jcc(CC.AE, deopt);
			a.movRR(8, Asm.RCX, d);
			a.shiftI(Asm.SHR, 8, Asm.RCX, 52);
			a.aluRI(Asm.AND, 4, Asm.RCX, 0x7FF);
			a.aluRI(Asm.CMP, 4, Asm.RCX, 1075);
			a.jcc(CC.AE, deopt);
			a.movqXR(Asm.XMM0, d);
			a.cvttsd2si(8, d, Asm.XMM0);
			a.jmp(got);
		});
	}
	// Flags of r's tag (sign-extended, through R11) against -negTag
	function checkTag(r:Int, negTag:Int) {
		a.movRR(8, Asm.R11, r);
		a.shiftI(Asm.SAR, 8, Asm.R11, 48);
		a.aluRI(Asm.CMP, 8, Asm.R11, -negTag);
	}
	// dst = the pointer in src: its low 48 bits
	function untagPtr(dst:Int, src:Int) {
		if (dst != src) a.movRR(8, dst, src);
		a.shiftI(Asm.SHL, 8, dst, 16);
		a.shiftI(Asm.SHR, 8, dst, 16);
	}
	// r = the helpers table: one table for the process (JitA64.initHelpers), so a constant, not a frame
	// slot (callers do not pass it to a fast entry; the standard entry's RCX/R9 is ignored)
	@:access(hxmc.x64.Asm)
	function loadHelpers(r:Int) {
		a.ripPlaceholder = true;
		a.load(8, r, mem(-1, 0));
		a.ripPlaceholder = false;
		a.b.len -= 4;
		a.labelRefs.push({at: a.b.len, label: poolLabel(JitA64.helpersTable.toI64())});
		a.b.u32(0);
	}
	// d = the pointer in src, which must carry tag 0x10000 - negTag (4: object, 5: array, 6: function),
	// else jump to fail. Same as checkTag + untagPtr in 4 instructions instead of 7, but d is written
	// before the jump: only for a fail path that reads neither d nor (when d == src) src.
	// v - (tag << 48) is below 2^48 exactly when v's top 16 bits are the tag, and is then the pointer.
	function untagChecked(d:Int, src:Int, negTag:Int, fail:Int) {
		if (d != src) a.movRR(8, d, src);
		aluRipConst(Asm.SUB, d, (0x10000 - negTag : I64) << 48);
		aluRipConst(Asm.CMP, d, (1 : I64) << 48);
		a.jcc(CC.AE, fail);
	}
	// d = the pointer in s, whose tag is known to be 0x10000 - negTag
	function untagKnown(d:Int, s:Int, negTag:Int) {
		if (d != s) a.movRR(8, d, s);
		aluRipConst(Asm.SUB, d, (0x10000 - negTag : I64) << 48);
	}
	// to l if r's tag compares c with 0x10000 - negTag
	function branchTag(c:Cond, r:Int, negTag:Int, l:Int) {
		checkTag(r, negTag);
		a.jcc(MasmX64.cc(c), l);
	}
	// d = the helper table's entry hid (H_CONST_EPOCH_PTR, ...)
	function loadHelperSlot(d:Int, hid:Int) {
		loadHelpers(Asm.R11);
		a.load(8, d, mem(Asm.R11, hid * 8));
	}
	// Helper hid of two doubles x, y (in XMM0, XMM1), its result in XMM0 (scratchF0)
	function callHelperF64(hid:Int, x:Int, y:Int) {
		a.movsdRR(Asm.XMM0, x);
		a.movsdRR(Asm.XMM0 + 1, y);
		callHelper(hid);
	}
	// d = ToInt32 of the boxed value s: an int inline, a double below 2^52 out of line (continuing at
	// then, else after; through RCX, XMM0: d is not RCX); else to fail
	function truncValueToInt32(d:Int, s:Int, fail:Int, then:Int = -1) {
		if (d != s) a.movRR(8, d, s);
		var got = then >= 0 ? then : a.newLabel();
		truncI32(d, fail, got);
		if (then < 0) a.bind(got);
	}
	// fd = the number in the boxed value s (an int converted out of line), else to fail
	function unboxDouble(fd:Int, s:Int, fail:Int) {
		var isInt = a.newLabel(), got = a.newLabel();
		cmpTmin(s);
		a.jcc(CC.AE, isInt);
		a.movqXR(fd, s);
		a.bind(got);
		outOfLine(() -> {
			a.bind(isInt);
			cmpTint(s);
			a.jcc(CC.B, fail);
			a.cvtsi2sd(4, fd, s);
			a.jmp(got);
		});
	}
	// fd = the number in the boxed value s, an int converted inline (for code already out of line),
	// else to fail
	function unboxNumber(fd:Int, s:Int, fail:Int) {
		var isDbl = a.newLabel(), got = a.newLabel();
		cmpTmin(s);
		a.jcc(CC.B, isDbl);
		cmpTint(s);
		a.jcc(CC.B, fail);
		a.cvtsi2sd(4, fd, s);
		a.jmp(got);
		a.bind(isDbl);
		a.movqXR(fd, s);
		a.bind(got);
	}
	// d = the boxed double fs (a double's bits are its Val)
	inline function boxDouble(d:Int, fs:Int) a.movqRX(d, fs);
	// d = true if the low 32 bits of s are not 0, else false (d is not RDX)
	function boxBool(d:Int, s:Int) {
		a.testRR(4, s, s);
		movI64(d, Val.FALSE());
		movI64(Asm.RDX, Val.TRUE());
		a.cmovRR(CC.NE, 8, d, Asm.RDX);
	}
	// d = true if the flags (of an integer compare) say c, else false (through R11)
	function boxBoolIf(c:Cond, d:Int) {
		movI64(d, Val.FALSE());
		movI64(Asm.R11, Val.TRUE());
		a.cmovRR(MasmX64.cc(c), 8, d, Asm.R11);
	}
	// d = true if the doubles x and y compare c (a double condition, see Cond), else false (through R11)
	function boxCmpF64(c:Cond, d:Int, x:Int, y:Int) {
		a.ucomisdRR(x, y);
		movI64(d, Val.FALSE());
		movI64(Asm.R11, Val.TRUE());
		if (MasmX64.fltTrueOnNaN(c)) {
			a.cmovRR(CC.P, 8, d, Asm.R11);
			a.cmovRR(MasmX64.fcc(c), 8, d, Asm.R11);
		} else {
			var skip = a.newLabel();
			a.jcc(CC.P, skip);
			a.cmovRR(MasmX64.fcc(c), 8, d, Asm.R11);
			a.bind(skip);
		}
	}
	// d = 1 if s is (isNullish) or is not undefined or null, else 0: undefined | 1 == null (through RCX;
	// d is not RCX)
	function nullishSet(isNullish:Bool, d:Int, s:Int) {
		if (s != Asm.RCX) a.movRR(8, Asm.RCX, s);
		a.aluRI(Asm.OR, 8, Asm.RCX, 1);
		a.aluRR(Asm.XOR, 4, d, d);
		aluRipConst(Asm.CMP, Asm.RCX, Val.NULL());
		a.setcc(isNullish ? CC.E : CC.NE, d);
	}
	// to l if the value s is (isInt) or is not a boxed int
	function branchInt(isInt:Bool, s:Int, l:Int) {
		cmpTint(s);
		a.jcc(isInt ? CC.AE : CC.B, l);
	}
	// to l if the value s is (isDbl) or is not a double
	function branchDouble(isDbl:Bool, s:Int, l:Int) {
		cmpTmin(s);
		a.jcc(isDbl ? CC.B : CC.AE, l);
	}
	// to l if the double in the value s is 0, -0 or NaN (through XMM0, XMM1)
	function branchFalsyDouble(s:Int, l:Int) {
		a.movqXR(Asm.XMM0, s);
		a.xorpd(Asm.XMM0 + 1, Asm.XMM0 + 1);
		a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
		a.jcc(CC.P, l);
		a.jcc(CC.E, l);
	}
	// t = the tag of the value s, for branchTagIn
	function loadTag(t:Int, s:Int) {
		if (t != s) a.movRR(8, t, s);
		a.shiftI(Asm.SHR, 8, t, 48);
	}
	// to l if the tag t (loadTag) compares c with 0x10000 - negTag
	function branchTagIn(c:Cond, t:Int, negTag:Int, l:Int) {
		a.aluRI(Asm.CMP, 4, t, 0x10000 - negTag);
		a.jcc(MasmX64.cc(c), l);
	}
	// to l if the value s is (isObj) or is not a function, an array or an object (through R11)
	function branchObject(isObj:Bool, s:Int, l:Int) {
		a.movRR(8, Asm.R11, s);
		a.shiftI(Asm.SHR, 8, Asm.R11, 48);
		a.aluRI(Asm.SUB, 4, Asm.R11, Val.T_FN);
		a.aluRI(Asm.CMP, 4, Asm.R11, Val.T_OBJ - Val.T_FN);
		a.jcc(isObj ? CC.BE : CC.A, l);
	}
	// to l if the value s is (isNullish) or is not undefined or null: undefined | 1 == null (through R11)
	function branchNullish(isNullish:Bool, s:Int, l:Int) {
		a.movRR(8, Asm.R11, s);
		a.aluRI(Asm.OR, 8, Asm.R11, 1);
		aluRipConst(Asm.CMP, Asm.R11, Val.NULL());
		a.jcc(isNullish ? CC.E : CC.NE, l);
	}
	// d = the value s as an index: an int's low 32 bits, or an integral double's (-0: 0), zero-extended;
	// else to fail (through XMM0, XMM1)
	function unboxIndex(d:Int, s:Int, fail:Int) {
		var ok = a.newLabel();
		if (d != s) a.movRR(8, d, s);
		cmpTint(d);
		a.jcc(CC.AE, ok);
		cmpTmin(d);
		a.jcc(CC.AE, fail);
		a.movqXR(Asm.XMM0, d);
		a.cvttsd2si(4, d, Asm.XMM0);
		a.cvtsi2sd(4, Asm.XMM0 + 1, d);
		a.ucomisdRR(Asm.XMM0, Asm.XMM0 + 1);
		a.jcc(CC.P, fail);
		a.jcc(CC.NE, fail);
		a.bind(ok);
		a.movRR(4, d, d);
	}
	// d = the boxed int of s, whose upper half is zero (a 32-bit load's)
	function boxInt32Zx(d:Int, s:Int) {
		if (d != s) a.movRR(8, d, s);
		boxIntTag(d);
	}
	// The write barrier (SsaLower.writeBarrier): to l if the object at obj is old and not remembered
	// (its GC header byte, at -3, is 2; through R11)
	function branchUnremembered(obj:Int, l:Int) {
		a.movzx8(Asm.R11, mem(obj, -3));
		a.testRI(4, Asm.R11, 2);
		a.jcc(CC.NE, l);
	}
	// to l unless the value s is a young heap reference (its header byte 0; through R11). A heap
	// reference as Val.isPtr has it: T_CELL..T_STR, or T_SPEC above 5 (a symbol, a BigInt)
	function branchNotYoungRef(s:Int, l:Int) {
		a.movRR(8, Asm.R11, s);
		a.shiftI(Asm.SAR, 8, Asm.R11, 48);
		a.aluRI(Asm.ADD, 8, Asm.R11, 7);
		a.aluRI(Asm.CMP, 8, Asm.R11, 5);
		a.jcc(CC.A, l); // a number
		untagPtr(Asm.R11, s);
		a.aluRI(Asm.CMP, 8, Asm.R11, 5);
		a.jcc(CC.BE, l); // undefined, null, a boolean, the hole (no pointer has these low bits)
		a.movzx8(Asm.R11, mem(Asm.R11, -3));
		a.testRR(4, Asm.R11, Asm.R11);
		a.jcc(CC.NE, l); // old or remembered
	}
	// H_WB_STUB remembers the object at obj (every register kept; it takes obj in R11)
	function callBarrierStub(obj:Int) {
		a.push(Asm.R10);
		a.push(Asm.R10);
		if (obj != Asm.R11) a.movRR(8, Asm.R11, obj);
		loadHelpers(Asm.R10);
		a.callM(mem(Asm.R10, JitA64.H_WB_STUB * 8));
		a.pop(Asm.R10);
		a.pop(Asm.R10);
	}
	// branchNotYoungRef can test val after branchUnremembered on obj (neither is R11)
	inline function barrierCanFilter(obj:Int, val:Int):Bool return val != Asm.R11 && obj != Asm.R11;
	// d = the pointer s (its top 16 bits 0) with the tag 0x10000 - negTag (from the constant pool)
	function tagPtr(d:Int, s:Int, negTag:Int) {
		if (d != s) a.movRR(8, d, s);
		aluRipConst(Asm.OR, d, (0x10000 - negTag : I64) << 48);
	}
	// the flags of s's top 16 bits (sign-extended) + k against n, all 64 bits (through R11; s is not R11)
	function cmpTagOffset(s:Int, k:Int, n:Int) {
		a.movRR(8, Asm.R11, s);
		a.shiftI(Asm.SAR, 8, Asm.R11, 48);
		a.aluRI(Asm.ADD, 8, Asm.R11, k);
		a.aluRI(Asm.CMP, 8, Asm.R11, n);
	}
	// Calls the stub hid, which takes r's value in R11 and leaves its result there, keeping every other
	// register: the result into r (through RAX)
	function callStub(hid:Int, r:Int) {
		if (r != Asm.R11) a.movRR(8, Asm.R11, r);
		loadHelpers(Asm.RAX);
		a.callM(mem(Asm.RAX, hid * 8));
		if (r != Asm.R11) a.movRR(8, r, Asm.R11);
	}
	// Calls the runtime helper hid through the helpers table (through R11); a tier that caches values in
	// registers overrides it to forget them
	function callHelper(hid:Int) {
		loadHelpers(Asm.R11);
		a.callM(mem(Asm.R11, hid * 8));
	}
	// to l if the stack pointer is below (unsigned) the helper table's entry hid (through R11)
	function branchStackBelow(hid:Int, l:Int) {
		loadHelpers(Asm.R11);
		a.aluRM(Asm.CMP, 8, Asm.RSP, mem(Asm.R11, hid * 8));
		a.jcc(CC.B, l);
	}
	// r1, r2: two strings, not the same one. Jumps to `equal` or `differ` when that is quick to tell: lengths
	// differ, both are interned (the intern table holds one string per content), or one code unit each in the
	// same encoding. Else to `slow` (the helper compares them). Clobbers R11 and RDX.
	function emitStrPairEq(r1:Int, r2:Int, equal:Int, differ:Int, slow:Int) {
		var notOne = a.newLabel(), u16 = a.newLabel(), cmpOne = a.newLabel();
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, mem(Asm.R11, Val.STR_LEN));
		untagPtr(Asm.RDX, r2);
		a.aluRM(Asm.CMP, 4, Asm.R11, mem(Asm.RDX, Val.STR_LEN));
		a.jcc(CC.NE, differ);
		a.aluRI(Asm.CMP, 4, Asm.R11, 1); a.jcc(CC.NE, notOne);
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, mem(Asm.R11, Val.STR_FLAGS));
		a.aluRM(Asm.XOR, 4, Asm.R11, mem(Asm.RDX, Val.STR_FLAGS));
		a.testRI(4, Asm.R11, Val.STR_FLAG_UTF16); a.jcc(CC.NE, slow);
		untagPtr(Asm.R11, r1);
		a.testMI(4, mem(Asm.RDX, Val.STR_FLAGS), Val.STR_FLAG_UTF16); a.jcc(CC.NE, u16);
		a.movzx8(Asm.R11, mem(Asm.R11, Val.STR_DATA));
		a.movzx8(Asm.RDX, mem(Asm.RDX, Val.STR_DATA));
		a.jmp(cmpOne);
		a.bind(u16);
		a.movzx16(Asm.R11, mem(Asm.R11, Val.STR_DATA));
		a.movzx16(Asm.RDX, mem(Asm.RDX, Val.STR_DATA));
		a.bind(cmpOne);
		a.aluRR(Asm.CMP, 4, Asm.R11, Asm.RDX);
		a.jcc(CC.E, equal);
		a.jmp(differ);
		a.bind(notOne);
		untagPtr(Asm.R11, r1);
		a.load(4, Asm.R11, mem(Asm.R11, Val.STR_FLAGS));
		a.aluRM(Asm.AND, 4, Asm.R11, mem(Asm.RDX, Val.STR_FLAGS));
		a.testRI(4, Asm.R11, Val.STR_FLAG_INTERN);
		a.jcc(CC.NE, differ);
		a.jmp(slow);
	}
}
