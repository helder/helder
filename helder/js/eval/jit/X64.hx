package helder.js.eval.jit;

// Strongly-typed x86_64 machine-code assembler for the JS Baseline JIT.
// Emits standard baseline x86_64 + SSE2 instructions (no AVX/FMA/SSE4.1 required),
// with forward/backward rel32 label fixups and ABI-agnostic register encodings.
class X64 {
	// 64-bit general-purpose registers (0..15)
	public static inline var RAX = 0;
	public static inline var RCX = 1;
	public static inline var RDX = 2;
	public static inline var RBX = 3;
	public static inline var RSP = 4;
	public static inline var RBP = 5;
	public static inline var RSI = 6;
	public static inline var RDI = 7;
	public static inline var R8 = 8;
	public static inline var R9 = 9;
	public static inline var R10 = 10;
	public static inline var R11 = 11;
	public static inline var R12 = 12;
	public static inline var R13 = 13;
	public static inline var R14 = 14;
	public static inline var R15 = 15;

	// SSE2 XMM registers (0..15)
	public static inline var XMM0 = 0;
	public static inline var XMM1 = 1;
	public static inline var XMM2 = 2;
	public static inline var XMM3 = 3;
	public static inline var XMM4 = 4;
	public static inline var XMM5 = 5;
	public static inline var XMM6 = 6;
	public static inline var XMM7 = 7;
	public static inline var XMM8 = 8;
	public static inline var XMM9 = 9;
	public static inline var XMM10 = 10;
	public static inline var XMM11 = 11;
	public static inline var XMM12 = 12;
	public static inline var XMM13 = 13;
	public static inline var XMM14 = 14;
	public static inline var XMM15 = 15;

	// Jcc condition codes (lower 4 bits of 0F 8x)
	public static inline var CC_B = 0x2;  // CF=1 (below / carry)
	public static inline var CC_AE = 0x3; // CF=0 (above-or-equal / no carry)
	public static inline var CC_E = 0x4;  // ZF=1 (equal / zero)
	public static inline var CC_NE = 0x5; // ZF=0 (not-equal / non-zero)
	public static inline var CC_BE = 0x6; // CF=1 or ZF=1 (below-or-equal)
	public static inline var CC_A = 0x7;  // CF=0 and ZF=0 (above)
	public static inline var CC_S = 0x8;  // SF=1 (sign / negative)
	public static inline var CC_NS = 0x9; // SF=0 (not sign / non-negative)
	public static inline var CC_P = 0xA;  // PF=1 (parity / unordered NaN)
	public static inline var CC_NP = 0xB; // PF=0 (not parity / ordered)

	public var bytes:Array<Int> = [];
	public var failed = false;

	var labelOffsets:Array<Int> = [];
	var fixupPos:Array<Int> = [];
	var fixupLabel:Array<Int> = [];

	public function new() {}

	public inline function pos():Int
		return bytes.length;

	public function newLabel():Int {
		var id = labelOffsets.length;
		labelOffsets.push(-1);
		return id;
	}

	public function bind(label:Int):Void {
		labelOffsets[label] = bytes.length;
	}

	inline function b(v:Int):Void {
		bytes.push(v & 0xFF);
	}

	inline function i32(v:Int):Void {
		bytes.push(v & 0xFF);
		bytes.push((v >>> 8) & 0xFF);
		bytes.push((v >>> 16) & 0xFF);
		bytes.push((v >>> 24) & 0xFF);
	}

	inline function rex(w:Bool, r:Int, x:Int, rm:Int):Void {
		var v = 0x40 | (w ? 8 : 0) | ((r & 8) >> 1) | ((x & 8) >> 2) | ((rm & 8) >> 3);
		if (v != 0x40) b(v);
	}

	// Emits REX when accessing 8-bit registers SPL/BPL/SIL/DIL (4..7) or extended regs (8..15).
	inline function rexByte(r:Int, x:Int, rm:Int):Void {
		var v = 0x40 | ((r & 8) >> 1) | ((x & 8) >> 2) | ((rm & 8) >> 3);
		if (v != 0x40 || r >= 4) b(v);
	}

	inline function modrm(mod:Int, reg:Int, rm:Int):Void {
		b(((mod & 3) << 6) | ((reg & 7) << 3) | (rm & 7));
	}

	// Memory operand [base + disp]
	function modrmMem(reg:Int, base:Int, disp:Int):Void {
		var b3 = base & 7;
		var mod:Int;
		if (disp == 0 && b3 != 5) {
			mod = 0;
		} else if (disp >= -128 && disp <= 127) {
			mod = 1;
		} else {
			mod = 2;
		}
		modrm(mod, reg, b3);
		if (b3 == 4) b(0x24); // SIB for RSP / R12 base with no index
		if (mod == 1) {
			b(disp);
		} else if (mod == 2) {
			i32(disp);
		}
	}

	// Memory operand [base + index * (1 << scaleShift) + disp]
	function modrmSib(reg:Int, base:Int, index:Int, scaleShift:Int, disp:Int):Void {
		if (index == RSP) {
			failed = true;
			return;
		}
		var b3 = base & 7;
		var mod:Int;
		if (disp == 0 && b3 != 5) {
			mod = 0;
		} else if (disp >= -128 && disp <= 127) {
			mod = 1;
		} else {
			mod = 2;
		}
		modrm(mod, reg, 4); // rm=4 signals SIB byte
		b(((scaleShift & 3) << 6) | ((index & 7) << 3) | b3);
		if (mod == 1) {
			b(disp);
		} else if (mod == 2) {
			i32(disp);
		}
	}

	// ---- Stack / prologue / epilogue ----

	public function push(r:Int):Void {
		if (r >= 8) b(0x41);
		b(0x50 + (r & 7));
	}

	public function pop(r:Int):Void {
		if (r >= 8) b(0x41);
		b(0x58 + (r & 7));
	}

	public function ret():Void {
		b(0xC3);
	}

	// ---- 64-bit / 32-bit GPR moves & arithmetic ----

	public function movRR(dst:Int, src:Int):Void {
		if (dst == src) return;
		rex(true, src, 0, dst);
		b(0x89);
		modrm(3, src, dst);
	}

	public function movImm32(dst:Int, imm:Int):Void {
		if (imm == 0) {
			xor32(dst, dst);
		} else if (imm > 0) {
			// mov r32, imm32 (zero-extends to 64-bit)
			if (dst >= 8) b(0x41);
			b(0xB8 + (dst & 7));
			i32(imm);
		} else {
			// mov r/m64, sign-extended imm32
			rex(true, 0, 0, dst);
			b(0xC7);
			modrm(3, 0, dst);
			i32(imm);
		}
	}

	public function addImm(dst:Int, imm:Int):Void {
		if (imm == 0) return;
		rex(true, 0, 0, dst);
		if (imm >= -128 && imm <= 127) {
			b(0x83);
			modrm(3, 0, dst);
			b(imm);
		} else {
			b(0x81);
			modrm(3, 0, dst);
			i32(imm);
		}
	}

	public function subImm(dst:Int, imm:Int):Void {
		if (imm == 0) return;
		rex(true, 0, 0, dst);
		if (imm >= -128 && imm <= 127) {
			b(0x83);
			modrm(3, 5, dst);
			b(imm);
		} else {
			b(0x81);
			modrm(3, 5, dst);
			i32(imm);
		}
	}

	public function leaDisp(dst:Int, base:Int, disp:Int):Void {
		if (disp == 0) {
			movRR(dst, base);
			return;
		}
		rex(true, dst, 0, base);
		b(0x8D);
		modrmMem(dst, base, disp);
	}

	public function orRR(dst:Int, src:Int):Void {
		rex(true, src, 0, dst);
		b(0x09);
		modrm(3, src, dst);
	}

	public function xorRR(dst:Int, src:Int):Void {
		rex(true, src, 0, dst);
		b(0x31);
		modrm(3, src, dst);
	}

	public function and32(dst:Int, src:Int):Void {
		rex(false, src, 0, dst);
		b(0x21);
		modrm(3, src, dst);
	}

	public function or32(dst:Int, src:Int):Void {
		rex(false, src, 0, dst);
		b(0x09);
		modrm(3, src, dst);
	}

	public function xor32(dst:Int, src:Int):Void {
		rex(false, src, 0, dst);
		b(0x31);
		modrm(3, src, dst);
	}

	public function not32(dst:Int):Void {
		rex(false, 0, 0, dst);
		b(0xF7);
		modrm(3, 2, dst);
	}

	public function shl32Cl(dst:Int):Void {
		rex(false, 0, 0, dst);
		b(0xD3);
		modrm(3, 4, dst);
	}

	public function sar32Cl(dst:Int):Void {
		rex(false, 0, 0, dst);
		b(0xD3);
		modrm(3, 7, dst);
	}

	public function shr32Cl(dst:Int):Void {
		rex(false, 0, 0, dst);
		b(0xD3);
		modrm(3, 5, dst);
	}

	public function shl64Imm(dst:Int, imm:Int):Void {
		if ((imm & 63) == 0) return;
		rex(true, 0, 0, dst);
		b(0xC1);
		modrm(3, 4, dst);
		b(imm & 63);
	}

	public function bt64Imm(r:Int, bit:Int):Void {
		rex(true, 0, 0, r);
		b(0x0F);
		b(0xBA);
		modrm(3, 4, r);
		b(bit & 63);
	}

	public function bts64Imm(r:Int, bit:Int):Void {
		rex(true, 0, 0, r);
		b(0x0F);
		b(0xBA);
		modrm(3, 5, r);
		b(bit & 63);
	}

	public function btr64Imm(r:Int, bit:Int):Void {
		rex(true, 0, 0, r);
		b(0x0F);
		b(0xBA);
		modrm(3, 6, r);
		b(bit & 63);
	}

	public function btc64Imm(r:Int, bit:Int):Void {
		rex(true, 0, 0, r);
		b(0x0F);
		b(0xBA);
		modrm(3, 7, r);
		b(bit & 63);
	}

	public function test32RR(a:Int, bReg:Int):Void {
		rex(false, bReg, 0, a);
		b(0x85);
		modrm(3, bReg, a);
	}

	public function cmp32Imm(r:Int, imm:Int):Void {
		rex(false, 0, 0, r);
		if (imm >= -128 && imm <= 127) {
			b(0x83);
			modrm(3, 7, r);
			b(imm);
		} else {
			b(0x81);
			modrm(3, 7, r);
			i32(imm);
		}
	}

	// ---- GPR memory loads / stores ----

	public function movLoad64(dst:Int, base:Int, disp:Int):Void {
		rex(true, dst, 0, base);
		b(0x8B);
		modrmMem(dst, base, disp);
	}

	public function movStore64(base:Int, disp:Int, src:Int):Void {
		rex(true, src, 0, base);
		b(0x89);
		modrmMem(src, base, disp);
	}

	public function movzx8(dst:Int, base:Int, disp:Int):Void {
		rex(false, dst, 0, base);
		b(0x0F);
		b(0xB6);
		modrmMem(dst, base, disp);
	}

	public function movzx8Sib(dst:Int, base:Int, idx:Int, disp:Int = 0):Void {
		rex(false, dst, idx, base);
		b(0x0F);
		b(0xB6);
		modrmSib(dst, base, idx, 0, disp);
	}

	public function movStore8(base:Int, disp:Int, src:Int):Void {
		rexByte(src, 0, base);
		b(0x88);
		modrmMem(src, base, disp);
	}

	public function movStore8Imm(base:Int, disp:Int, imm8:Int):Void {
		rex(false, 0, 0, base);
		b(0xC6);
		modrmMem(0, base, disp);
		b(imm8 & 0xFF);
	}

	public function movStore8Sib(base:Int, idx:Int, disp:Int, src:Int):Void {
		rexByte(src, idx, base);
		b(0x88);
		modrmSib(src, base, idx, 0, disp);
	}

	public function movStore8SibImm(base:Int, idx:Int, disp:Int, imm8:Int):Void {
		rex(false, 0, idx, base);
		b(0xC6);
		modrmSib(0, base, idx, 0, disp);
		b(imm8 & 0xFF);
	}

	// ---- SSE2 double-precision floating-point ----

	public function movsdRR(dst:Int, src:Int):Void {
		if (dst == src) return;
		b(0xF2);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x10);
		modrm(3, dst, src);
	}

	public function movsdLoad(dst:Int, base:Int, disp:Int):Void {
		b(0xF2);
		rex(false, dst, 0, base);
		b(0x0F);
		b(0x10);
		modrmMem(dst, base, disp);
	}

	public function movsdStore(base:Int, disp:Int, src:Int):Void {
		b(0xF2);
		rex(false, src, 0, base);
		b(0x0F);
		b(0x11);
		modrmMem(src, base, disp);
	}

	// [base + idx*8 + disp]
	public function movsdLoadIdx(dst:Int, base:Int, idx:Int, disp:Int = 0):Void {
		b(0xF2);
		rex(false, dst, idx, base);
		b(0x0F);
		b(0x10);
		modrmSib(dst, base, idx, 3, disp);
	}

	public function movsdStoreIdx(base:Int, idx:Int, src:Int, disp:Int = 0):Void {
		b(0xF2);
		rex(false, src, idx, base);
		b(0x0F);
		b(0x11);
		modrmSib(src, base, idx, 3, disp);
	}

	public function movapsLoad(dst:Int, base:Int, disp:Int):Void {
		rex(false, dst, 0, base);
		b(0x0F);
		b(0x28);
		modrmMem(dst, base, disp);
	}

	public function movapsStore(base:Int, disp:Int, src:Int):Void {
		rex(false, src, 0, base);
		b(0x0F);
		b(0x29);
		modrmMem(src, base, disp);
	}

	public function addsd(dst:Int, src:Int):Void {
		b(0xF2);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x58);
		modrm(3, dst, src);
	}

	public function subsd(dst:Int, src:Int):Void {
		b(0xF2);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x5C);
		modrm(3, dst, src);
	}

	public function mulsd(dst:Int, src:Int):Void {
		b(0xF2);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x59);
		modrm(3, dst, src);
	}

	public function divsd(dst:Int, src:Int):Void {
		b(0xF2);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x5E);
		modrm(3, dst, src);
	}

	public function xorpd(dst:Int, src:Int):Void {
		b(0x66);
		rex(false, dst, 0, src);
		b(0x0F);
		b(0x57);
		modrm(3, dst, src);
	}

	public function ucomisd(a:Int, bReg:Int):Void {
		b(0x66);
		rex(false, a, 0, bReg);
		b(0x0F);
		b(0x2E);
		modrm(3, a, bReg);
	}

	public function movqGprFromXmm(gpr:Int, xmm:Int):Void {
		b(0x66);
		rex(true, xmm, 0, gpr);
		b(0x0F);
		b(0x7E);
		modrm(3, xmm, gpr);
	}

	public function movqXmmFromGpr(xmm:Int, gpr:Int):Void {
		b(0x66);
		rex(true, xmm, 0, gpr);
		b(0x0F);
		b(0x6E);
		modrm(3, xmm, gpr);
	}

	public function cvttsd2si32(gpr:Int, xmm:Int):Void {
		b(0xF2);
		rex(false, gpr, 0, xmm);
		b(0x0F);
		b(0x2C);
		modrm(3, gpr, xmm);
	}

	public function cvttsd2si64(gpr:Int, xmm:Int):Void {
		b(0xF2);
		rex(true, gpr, 0, xmm);
		b(0x0F);
		b(0x2C);
		modrm(3, gpr, xmm);
	}

	public function cvtsi2sd32(xmm:Int, gpr:Int):Void {
		b(0xF2);
		rex(false, xmm, 0, gpr);
		b(0x0F);
		b(0x2A);
		modrm(3, xmm, gpr);
	}

	public function cvtsi2sd64(xmm:Int, gpr:Int):Void {
		b(0xF2);
		rex(true, xmm, 0, gpr);
		b(0x0F);
		b(0x2A);
		modrm(3, xmm, gpr);
	}

	// ---- Branches & calls ----

	public function jmp(label:Int):Void {
		b(0xE9);
		fixupPos.push(bytes.length);
		fixupLabel.push(label);
		i32(0);
	}

	public function jcc(cc:Int, label:Int):Void {
		b(0x0F);
		b(0x80 | (cc & 0xF));
		fixupPos.push(bytes.length);
		fixupLabel.push(label);
		i32(0);
	}

	public function callRel(label:Int):Void {
		b(0xE8);
		fixupPos.push(bytes.length);
		fixupLabel.push(label);
		i32(0);
	}

	public function callReg(r:Int):Void {
		rex(false, 0, 0, r);
		b(0xFF);
		modrm(3, 2, r);
	}

	// Resolve all rel32 branch/call fixups and return the final byte array (or null on failure).
	public function finish():Null<Array<Int>> {
		if (failed) return null;
		for (i in 0...fixupPos.length) {
			var p = fixupPos[i];
			var tgt = labelOffsets[fixupLabel[i]];
			if (tgt < 0) return null;
			var rel = tgt - (p + 4);
			bytes[p] = rel & 0xFF;
			bytes[p + 1] = (rel >>> 8) & 0xFF;
			bytes[p + 2] = (rel >>> 16) & 0xFF;
			bytes[p + 3] = (rel >>> 24) & 0xFF;
		}
		return bytes;
	}
}
