package helder.js.eval.jit;

// Strongly-typed ARM64 (AArch64) machine code assembler for the baseline JIT.
// Every encoding validates operand bit-widths; any out-of-range operand sets
// `failed = true` so invalid instructions can never be committed to executable memory.
class Arm64 {
	// General-purpose registers
	public static inline var X0 = 0;
	public static inline var X1 = 1;
	public static inline var X2 = 2;
	public static inline var X3 = 3;
	public static inline var X4 = 4;
	public static inline var X5 = 5;
	public static inline var X6 = 6;
	public static inline var X7 = 7;
	public static inline var X8 = 8;
	public static inline var X9 = 9;
	public static inline var X10 = 10;
	public static inline var X11 = 11;
	public static inline var X12 = 12;
	public static inline var X13 = 13;
	public static inline var X14 = 14;
	public static inline var X15 = 15;
	public static inline var X16 = 16;
	public static inline var X17 = 17;
	public static inline var X19 = 19;
	public static inline var X20 = 20;
	public static inline var X21 = 21;
	public static inline var X22 = 22;
	public static inline var X23 = 23;
	public static inline var X24 = 24;
	public static inline var X25 = 25;
	public static inline var X26 = 26;
	public static inline var X27 = 27;
	public static inline var X28 = 28;
	public static inline var X29 = 29;
	public static inline var X30 = 30;
	public static inline var SP = 31;
	public static inline var XZR = 31;

	// SIMD/FP double registers (D0..D7 caller-saved, D8..D15 callee-saved per AAPCS64)
	public static inline var D0 = 0;
	public static inline var D1 = 1;
	public static inline var D2 = 2;
	public static inline var D3 = 3;
	public static inline var D4 = 4;
	public static inline var D5 = 5;
	public static inline var D6 = 6;
	public static inline var D7 = 7;
	public static inline var D8 = 8;
	public static inline var D9 = 9;
	public static inline var D10 = 10;
	public static inline var D11 = 11;
	public static inline var D12 = 12;
	public static inline var D13 = 13;
	public static inline var D14 = 14;
	public static inline var D15 = 15;

	// ARM64 condition codes (for IEEE-754 fcmp, MI=<, LS=<=, GT=>, GE=>=, EQ===, NE=!= are NaN-exact!)
	public static inline var COND_EQ = 0x0;
	public static inline var COND_NE = 0x1;
	public static inline var COND_CS = 0x2;
	public static inline var COND_CC = 0x3;
	public static inline var COND_MI = 0x4;
	public static inline var COND_PL = 0x5;
	public static inline var COND_VS = 0x6;
	public static inline var COND_VC = 0x7;
	public static inline var COND_HI = 0x8;
	public static inline var COND_LS = 0x9;
	public static inline var COND_GE = 0xA;
	public static inline var COND_LT = 0xB;
	public static inline var COND_GT = 0xC;
	public static inline var COND_LE = 0xD;
	public static inline var COND_AL = 0xE;

	public final code:Array<Int> = [];
	public var failed = false;
	// (a function whose slow paths may be more than 8191 instructions away: TBZ's reach)
	public var far = false;

	final labelPos:Array<Int> = [];
	final fixups:Array<Int> = []; // (at, then label * 4 + kind) kind: 0 = B (imm26), 1 = B.cond/CBZ/CBNZ (imm19), 2 = TBZ/TBNZ (imm14)

	public function new() {}

	public inline function emit(word:Int):Void {
		code.push(word);
	}

	function fix(label:Int, kind:Int):Void {
		fixups.push(code.length);
		fixups.push(label << 2 | kind);
	}

	public function newLabel():Int {
		var id = labelPos.length;
		labelPos.push(-1);
		return id;
	}

	public function bind(label:Int):Void {
		labelPos[label] = code.length;
	}

	public function finish():Null<Array<Int>> {
		if (failed) return null;
		var i = 0, n = fixups.length;
		while (i < n) {
			var at = fixups[i++], ref = fixups[i++], kind = ref & 3;
			var target = labelPos[ref >> 2];
			if (target < 0) {
				failed = true;
				return null;
			}
			var delta = target - at;
			if (kind == 0) {
				// B imm26: signed 26-bit instruction offset
				if (delta < -(1 << 25) || delta >= (1 << 25)) {
					failed = true;
					return null;
				}
				code[at] = (code[at] & 0xFC000000) | (delta & 0x03FFFFFF);
			} else if (kind == 1) {
				// B.cond / CBZ / CBNZ imm19: signed 19-bit instruction offset at bits [23:5]
				if (delta < -(1 << 18) || delta >= (1 << 18)) {
					failed = true;
					return null;
				}
				code[at] = (code[at] & 0xFF00001F) | ((delta & 0x7FFFF) << 5);
			} else {
				// TBZ / TBNZ imm14: signed 14-bit instruction offset at bits [18:5]
				if (delta < -(1 << 13) || delta >= (1 << 13)) {
					failed = true;
					return null;
				}
				code[at] = (code[at] & 0xFFF8001F) | ((delta & 0x3FFF) << 5);
			}
		}
		return failed ? null : code;
	}

	// ---- Frame prologue / epilogue ----

	// STP Xt1, Xt2, [SP, #imm]! (pre-index, imm must be multiple of 8 in [-512, 504])
	public function stpPre(rt1:Int, rt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA9800000 | (imm7 << 15) | ((rt2 & 31) << 10) | (SP << 5) | (rt1 & 31));
	}

	// STP Xt1, Xt2, [SP, #imm] (signed offset)
	public function stpOff(rt1:Int, rt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA9000000 | (imm7 << 15) | ((rt2 & 31) << 10) | (SP << 5) | (rt1 & 31));
	}

	// LDP Xt1, Xt2, [SP, #imm] (signed offset)
	public function ldpOff(rt1:Int, rt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA9400000 | (imm7 << 15) | ((rt2 & 31) << 10) | (SP << 5) | (rt1 & 31));
	}

	// STP Xt1, Xt2, [Xn, #imm] (signed offset)
	public function stpX(rt1:Int, rt2:Int, rn:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA9000000 | (imm7 << 15) | ((rt2 & 31) << 10) | ((rn & 31) << 5) | (rt1 & 31));
	}

	// LDP Xt1, Xt2, [Xn, #imm] (signed offset)
	public function ldpX(rt1:Int, rt2:Int, rn:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA9400000 | (imm7 << 15) | ((rt2 & 31) << 10) | ((rn & 31) << 5) | (rt1 & 31));
	}

	// LDP Xt1, Xt2, [SP], #imm (post-index)
	public function ldpPost(rt1:Int, rt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0xA8C00000 | (imm7 << 15) | ((rt2 & 31) << 10) | (SP << 5) | (rt1 & 31));
	}

	// STP Dt1, Dt2, [SP, #imm] (64-bit FP pair signed offset)
	public function stpDOff(dt1:Int, dt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0x6D000000 | (imm7 << 15) | ((dt2 & 31) << 10) | (SP << 5) | (dt1 & 31));
	}

	// LDP Dt1, Dt2, [SP, #imm] (64-bit FP pair signed offset)
	public function ldpDOff(dt1:Int, dt2:Int, imm:Int):Void {
		if ((imm & 7) != 0 || imm < -512 || imm > 504) {
			failed = true;
			return;
		}
		var imm7 = (imm >> 3) & 0x7F;
		emit(0x6D400000 | (imm7 << 15) | ((dt2 & 31) << 10) | (SP << 5) | (dt1 & 31));
	}

	// RET (x30)
	public function ret():Void {
		emit(0xD65F03C0);
	}

	// BLR Xn (branch with link to register)
	public function blr(rn:Int):Void {
		emit(0xD63F0000 | ((rn & 31) << 5));
	}

	// BR Xn (branch to register, for tail calls)
	public function br(rn:Int):Void {
		emit(0xD61F0000 | ((rn & 31) << 5));
	}

	// ---- Integer moves & ALU ----

	// MOV Xd, Xm  (ORR Xd, XZR, Xm)
	public function movX(rd:Int, rm:Int):Void {
		emit(0xAA0003E0 | ((rm & 31) << 16) | (rd & 31));
	}

	// MOV Wd, Wm (zero-extends 32-bit Wm to 64-bit Xd)
	public function movW(rd:Int, rm:Int):Void {
		emit(0x2A0003E0 | ((rm & 31) << 16) | (rd & 31));
	}

	// SXTW Xd, Wn (sign-extend 32-bit Wn to 64-bit Xd)
	public function sxtw(rd:Int, rn:Int):Void {
		emit(0x93407C00 | ((rn & 31) << 5) | (rd & 31));
	}

	// SUB Xd, Xn, Xm (64-bit register subtract)
	public function subX(rd:Int, rn:Int, rm:Int):Void {
		emit(0xCB000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// LSL Xd, Xn, #shift (1..63)
	public function lslXImm(rd:Int, rn:Int, shift:Int):Void {
		if (shift <= 0 || shift > 63) {
			failed = true;
			return;
		}
		var immr = (64 - shift) & 63;
		var imms = 63 - shift;
		emit(0xD3400000 | (immr << 16) | (imms << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// LSR Wd, Wn, #shift (1..31) (UBFM Wd, Wn, #shift, #31)
	public function lsrWImm(rd:Int, rn:Int, shift:Int):Void {
		if (shift <= 0 || shift > 31) {
			failed = true;
			return;
		}
		emit(0x53007C00 | ((shift & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ASR Xd, Xn, #shift (1..63) (SBFM Xd, Xn, #shift, #63)
	public function asrXImm(rd:Int, rn:Int, shift:Int):Void {
		if (shift <= 0 || shift > 63) {
			failed = true;
			return;
		}
		emit(0x9340FC00 | ((shift & 63) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ADD Wd, Wn, Wm
	public function addW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x0B000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// SUBS Wd, Wn, #imm12
	public function subsWImm(rd:Int, rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0x71000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// CSINC Wd, Wn, Wm, cond (Wd = cond ? Wn : Wm + 1)
	public function csincW(rd:Int, rn:Int, rm:Int, cond:Int):Void emit(0x1A800400 | ((rm & 31) << 16) | (cond << 12) | ((rn & 31) << 5) | (rd & 31));

	// ADD Wd, Wn, #imm12
	public function addWImm(rd:Int, rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0x11000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// MOVZ Xd, #imm16, LSL #(shift16 * 16)
	public function movzX(rd:Int, imm16:Int, shift16 = 0):Void {
		emit(0xD2800000 | ((shift16 & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31));
	}

	// MOVN Xd, #imm16, LSL #(shift16 * 16)
	public function movnX(rd:Int, imm16:Int, shift16 = 0):Void {
		emit(0x92800000 | ((shift16 & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31));
	}

	// MOVK Xd, #imm16, LSL #(shift16 * 16)
	public function movkX(rd:Int, imm16:Int, shift16 = 0):Void {
		emit(0xF2800000 | ((shift16 & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31));
	}

	// Load signed 32-bit integer into Xd (sign-extended to 64-bit)
	public function movImm32(rd:Int, v:Int):Void {
		if (v >= 0 && v <= 0xFFFF) {
			movzX(rd, v, 0);
		} else if (v < 0 && v >= -0x10000) {
			movnX(rd, (~v) & 0xFFFF, 0);
		} else if (v >= 0) {
			movzX(rd, v & 0xFFFF, 0);
			var hi = (v >>> 16) & 0xFFFF;
			if (hi != 0) movkX(rd, hi, 1);
		} else {
			movnX(rd, (~v) & 0xFFFF, 0);
			var hi = (v >>> 16) & 0xFFFF;
			if (hi != 0xFFFF) movkX(rd, hi, 1);
		}
	}

	// ADD Xd, Xn, #imm12
	public function addXImm(rd:Int, rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0x91000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// SUB Xd, Xn, #imm12
	public function subXImm(rd:Int, rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0xD1000000 | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// CMP Xn, #imm12 (SUBS XZR, Xn, #imm12)
	public function cmpXImm(rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0xF100001F | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5));
	}

	// CMP Wn, #imm12 (SUBS WZR, Wn, #imm12)
	public function cmpWImm(rn:Int, imm12:Int):Void {
		if (imm12 < 0 || imm12 > 4095) {
			failed = true;
			return;
		}
		emit(0x7100001F | ((imm12 & 0xFFF) << 10) | ((rn & 31) << 5));
	}

	// CMP Xn, Xm (SUBS XZR, Xn, Xm)
	public function cmpX(rn:Int, rm:Int):Void {
		emit(0xEB00001F | ((rm & 31) << 16) | ((rn & 31) << 5));
	}

	// CMP Wn, Wm (SUBS WZR, Wn, Wm)
	public function cmpW(rn:Int, rm:Int):Void {
		emit(0x6B00001F | ((rm & 31) << 16) | ((rn & 31) << 5));
	}

	// ADD Xd, Xn, Xm (64-bit register add)
	public function addX(rd:Int, rn:Int, rm:Int):Void {
		emit(0x8B000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ADD Xd, Xn, Xm, LSL #lsl (64-bit shifted register add)
	public function addXShift(rd:Int, rn:Int, rm:Int, lsl:Int):Void {
		if (lsl < 0 || lsl > 63) {
			failed = true;
			return;
		}
		emit(0x8B000000 | ((rm & 31) << 16) | ((lsl & 63) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// EOR Xd, Xn, Xm (64-bit bitwise XOR)
	public function eorX(rd:Int, rn:Int, rm:Int):Void {
		emit(0xCA000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ORR Xd, Xn, Xm, LSL #lsl (64-bit bitwise OR with shifted register)
	public function orrXShift(rd:Int, rn:Int, rm:Int, lsl:Int):Void {
		if (lsl < 0 || lsl > 63) {
			failed = true;
			return;
		}
		emit(0xAA000000 | ((rm & 31) << 16) | ((lsl & 63) << 10) | ((rn & 31) << 5) | (rd & 31));
	}

	// ORR Xd, Xn, #(1 << bit) (64-bit logical immediate setting a single bit)
	public function orrXBit(rd:Int, rn:Int, bit:Int):Void {
		if (bit < 0 || bit > 63) {
			failed = true;
			return;
		}
		var immr = (64 - bit) & 63;
		emit(0xB2400000 | (immr << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// AND Xd, Xn, #~(1 << bit) (64-bit logical immediate clearing a single bit)
	public function andXClearBit(rd:Int, rn:Int, bit:Int):Void {
		if (bit < 0 || bit > 63) {
			failed = true;
			return;
		}
		var immr = 63 - bit;
		emit(0x9240F800 | (immr << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// 32-bit bitwise ops on W registers (for JS ToInt32 / ToUint32!)
	// AND Wd, Wn, Wm
	public function andW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x0A000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// BIC Wd, Wn, Wm: Wn & ~Wm
	public function bicW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x0A200000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ORR Wd, Wn, Wm
	public function orrW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x2A000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// EOR Wd, Wn, Wm
	public function eorW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x4A000000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// MVN Wd, Wm (ORN Wd, WZR, Wm)
	public function mvnW(rd:Int, rm:Int):Void {
		emit(0x2A2003E0 | ((rm & 31) << 16) | (rd & 31));
	}

	// LSLV Wd, Wn, Wm (ARM64 W-register shifts naturally mask shift count by 31, matching JS!)
	public function lslvW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x1AC02000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// LSLV Xd, Xn, Xm
	public function lslvX(rd:Int, rn:Int, rm:Int):Void emit(0x9AC02000 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));

	// CSEL Xd, Xn, Xm, cond
	public function cselX(rd:Int, rn:Int, rm:Int, cond:Int):Void emit(0x9A800000 | ((rm & 31) << 16) | (cond << 12) | ((rn & 31) << 5) | (rd & 31));

	// ASRV Wd, Wn, Wm
	public function asrvW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x1AC02800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// LSRV Wd, Wn, Wm
	public function lsrvW(rd:Int, rn:Int, rm:Int):Void {
		emit(0x1AC02400 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31));
	}

	// ---- Memory loads / stores ----

	// LDR Xt, [Xn, #uimm12 * 8] (64-bit unsigned scaled offset, index in 8-byte slots)
	public function ldrX(rt:Int, rn:Int, slotIndex:Int):Void {
		if (slotIndex < 0 || slotIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xF9400000 | ((slotIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// STR Xt, [Xn, #uimm12 * 8] (64-bit unsigned scaled offset, index in 8-byte slots)
	public function strX(rt:Int, rn:Int, slotIndex:Int):Void {
		if (slotIndex < 0 || slotIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xF9000000 | ((slotIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDR Xt, [Xn, Xm, LSL #3]
	public function ldrXIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0xF8607800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// STR Xt, [Xn, Xm, LSL #3]
	public function strXIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0xF8207800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDR Wt, [Xn, Xm, LSL #2]
	public function ldrWIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0xB8607800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// STR Wt, [Xn, Xm, LSL #2]
	public function strWIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0xB8207800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDR St, [Xn, Xm, LSL #2]
	public function ldrSIdx(st:Int, rn:Int, rm:Int):Void {
		emit(0xBC607800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (st & 31));
	}

	// STR St, [Xn, Xm, LSL #2]
	public function strSIdx(st:Int, rn:Int, rm:Int):Void {
		emit(0xBC207800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (st & 31));
	}

	// LDR Dt, [Xn, #uimm12 * 8] (unsigned scaled offset, index in slots)
	public function ldrD(dt:Int, rn:Int, slotIndex:Int):Void {
		if (slotIndex < 0 || slotIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xFD400000 | ((slotIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	}

	// STR Dt, [Xn, #uimm12 * 8]
	public function strD(dt:Int, rn:Int, slotIndex:Int):Void {
		if (slotIndex < 0 || slotIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xFD000000 | ((slotIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (dt & 31));
	}

	// LDR Dt, [Xn, Xm, LSL #3]
	public function ldrDIdx(dt:Int, rn:Int, rm:Int):Void {
		emit(0xFC607800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (dt & 31));
	}

	// STR Dt, [Xn, Xm, LSL #3]
	public function strDIdx(dt:Int, rn:Int, rm:Int):Void {
		emit(0xFC207800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (dt & 31));
	}

	// LDR Wt, [Xn, #uimm12 * 4] (32-bit unsigned scaled offset, index in 4-byte words)
	public function ldrW(rt:Int, rn:Int, wordIndex:Int):Void {
		if (wordIndex < 0 || wordIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xB9400000 | ((wordIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// STR Wt, [Xn, #uimm12 * 4] (32-bit unsigned scaled offset, index in 4-byte words)
	public function strW(rt:Int, rn:Int, wordIndex:Int):Void {
		if (wordIndex < 0 || wordIndex > 4095) {
			failed = true;
			return;
		}
		emit(0xB9000000 | ((wordIndex & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDURH Wt, [Xn, #simm9] (unsigned 16-bit load with signed 9-bit byte offset, e.g. -8 for hxmc typeIndex)
	public function ldurH(rt:Int, rn:Int, simm9:Int):Void {
		if (simm9 < -256 || simm9 > 255) {
			failed = true;
			return;
		}
		emit(0x78400000 | ((simm9 & 0x1FF) << 12) | ((rn & 31) << 5) | (rt & 31));
	}

	public function sturW(rt:Int, rn:Int, simm9:Int):Void {
		if (simm9 < -256 || simm9 > 255) {
			failed = true;
			return;
		}
		emit(0xB8000000 | ((simm9 & 0x1FF) << 12) | ((rn & 31) << 5) | (rt & 31));
	}

	public function ldurW(rt:Int, rn:Int, simm9:Int):Void {
		if (simm9 < -256 || simm9 > 255) {
			failed = true;
			return;
		}
		emit(0xB8400000 | ((simm9 & 0x1FF) << 12) | ((rn & 31) << 5) | (rt & 31));
	}

	public inline function ldrXByte(rt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 7) != 0) {
			failed = true;
			return;
		}
		ldrX(rt, rn, byteOff >> 3);
	}

	public inline function strXByte(rt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 7) != 0) {
			failed = true;
			return;
		}
		strX(rt, rn, byteOff >> 3);
	}

	public inline function ldrDByte(dt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 7) != 0) {
			failed = true;
			return;
		}
		ldrD(dt, rn, byteOff >> 3);
	}

	public inline function strDByte(dt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 7) != 0) {
			failed = true;
			return;
		}
		strD(dt, rn, byteOff >> 3);
	}

	public inline function ldrWByte(rt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 3) != 0) {
			failed = true;
			return;
		}
		ldrW(rt, rn, byteOff >> 2);
	}

	public inline function strWByte(rt:Int, rn:Int, byteOff:Int):Void {
		if ((byteOff & 3) != 0) {
			failed = true;
			return;
		}
		strW(rt, rn, byteOff >> 2);
	}

	// LDRB Wt, [Xn, #uimm12]
	public function ldrb(rt:Int, rn:Int, byteOff:Int):Void {
		if (byteOff < 0 || byteOff > 4095) {
			failed = true;
			return;
		}
		emit(0x39400000 | ((byteOff & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// STRB Wt, [Xn, #uimm12]
	public function strb(rt:Int, rn:Int, byteOff:Int):Void {
		if (byteOff < 0 || byteOff > 4095) {
			failed = true;
			return;
		}
		emit(0x39000000 | ((byteOff & 0xFFF) << 10) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDRH Wt, [Xn, Xm, LSL #1]
	public function ldrhIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0x78607800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// LDRB Wt, [Xn, Xm] (register-indexed byte load)
	public function ldrbIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0x38606800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// STRB Wt, [Xn, Xm] (register-indexed byte store)
	public function strbIdx(rt:Int, rn:Int, rm:Int):Void {
		emit(0x38206800 | ((rm & 31) << 16) | ((rn & 31) << 5) | (rt & 31));
	}

	// ---- IEEE-754 Double-Precision Floating Point ----

	// FADD Dd, Dn, Dm
	public function fadd(dd:Int, dn:Int, dm:Int):Void {
		emit(0x1E602800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));
	}

	// FSUB Dd, Dn, Dm
	public function fsub(dd:Int, dn:Int, dm:Int):Void {
		emit(0x1E603800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));
	}

	// FMUL Dd, Dn, Dm
	public function fmul(dd:Int, dn:Int, dm:Int):Void {
		emit(0x1E600800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));
	}

	// FDIV Dd, Dn, Dm
	public function fdiv(dd:Int, dn:Int, dm:Int):Void {
		emit(0x1E601800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));
	}

	// FNEG Dd, Dn
	public function fneg(dd:Int, dn:Int):Void {
		emit(0x1E614000 | ((dn & 31) << 5) | (dd & 31));
	}

	// FABS Dd, Dn
	public function fabs(dd:Int, dn:Int):Void {
		emit(0x1E60C000 | ((dn & 31) << 5) | (dd & 31));
	}

	// FSQRT Dd, Dn
	public function fsqrt(dd:Int, dn:Int):Void {
		emit(0x1E61C000 | ((dn & 31) << 5) | (dd & 31));
	}

	// FMOV Dd, Dn
	public function fmovD(dd:Int, dn:Int):Void {
		emit(0x1E604000 | ((dn & 31) << 5) | (dd & 31));
	}

	// FMOV Xd, Dn (copy raw 64-bit IEEE-754 bits to GP register)
	public function fmovXFromD(rd:Int, dn:Int):Void {
		emit(0x9E660000 | ((dn & 31) << 5) | (rd & 31));
	}

	// FRINTZ Dd, Dn (round toward zero)
	public function frintz(dd:Int, dn:Int):Void {
		emit(0x1E65C000 | ((dn & 31) << 5) | (dd & 31));
	}

	// FRINTM (down), FRINTP (up), FRINTA (to nearest, halves away from zero) Dd, Dn
	public function frintm(dd:Int, dn:Int):Void emit(0x1E654000 | ((dn & 31) << 5) | (dd & 31));

	public function frintp(dd:Int, dn:Int):Void emit(0x1E64C000 | ((dn & 31) << 5) | (dd & 31));

	public function frinta(dd:Int, dn:Int):Void emit(0x1E664000 | ((dn & 31) << 5) | (dd & 31));

	// FMAX, FMIN Dd, Dn, Dm (NaN where one is, 0 more than -0: Math.max's)
	public function fmax(dd:Int, dn:Int, dm:Int):Void emit(0x1E604800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));

	public function fmin(dd:Int, dn:Int, dm:Int):Void emit(0x1E605800 | ((dm & 31) << 16) | ((dn & 31) << 5) | (dd & 31));

	// FMSUB Dd, Dn, Dm, Da (Dd = Da - Dn * Dm, single rounding)
	public function fmsub(dd:Int, dn:Int, dm:Int, da:Int):Void {
		emit(0x1F408000 | ((dm & 31) << 16) | ((da & 31) << 10) | ((dn & 31) << 5) | (dd & 31));
	}

	// FCMP Dn, Dm
	public function fcmp(dn:Int, dm:Int):Void {
		emit(0x1E602000 | ((dm & 31) << 16) | ((dn & 31) << 5));
	}

	// FCMP Dn, #0.0
	public function fcmpZero(dn:Int):Void {
		emit(0x1E602008 | ((dn & 31) << 5));
	}

	// FMOV Dd, #1.0 (8-bit FP immediate 0x70 = +1.0)
	public function fmovOne(dd:Int):Void {
		emit(0x1E6E1000 | (dd & 31));
	}

	// FMOV Dd, XZR (+0.0)
	public function fmovZero(dd:Int):Void {
		emit(0x9E6703E0 | (dd & 31));
	}

	// FCVTZS Wd, Dn (truncate double to signed 32-bit int; saturates on overflow)
	public function fcvtzsW(rd:Int, dn:Int):Void {
		emit(0x1E780000 | ((dn & 31) << 5) | (rd & 31));
	}

	// FJCVTZS Wd, Dn (ARMv8.3 JSCVT, every Apple core: JavaScript's ToInt32 of any double)
	public function fjcvtzs(rd:Int, dn:Int):Void {
		emit(0x1E7E0000 | ((dn & 31) << 5) | (rd & 31));
	}

	// FCVTZS Xd, Dn (truncate double to signed 64-bit int; low 32 bits are exact ToInt32 for |d| < 2^53)
	public function fcvtzsX(rd:Int, dn:Int):Void {
		emit(0x9E780000 | ((dn & 31) << 5) | (rd & 31));
	}

	// SCVTF Dd, Wn (signed 32-bit int -> double)
	public function scvtfW(dd:Int, rn:Int):Void {
		emit(0x1E620000 | ((rn & 31) << 5) | (dd & 31));
	}

	// UCVTF Dd, Wn (unsigned 32-bit int -> double, for >>>)
	public function ucvtfW(dd:Int, rn:Int):Void {
		emit(0x1E630000 | ((rn & 31) << 5) | (dd & 31));
	}

	// FCVT Dd, Sn (single-precision float -> double)
	public function fcvtDFromS(dd:Int, sn:Int):Void {
		emit(0x1E22C000 | ((sn & 31) << 5) | (dd & 31));
	}

	// FCVT Sd, Dn (double -> single-precision float)
	public function fcvtSFromD(sd:Int, dn:Int):Void {
		emit(0x1E624000 | ((dn & 31) << 5) | (sd & 31));
	}

	// CSET Wd, cond (CSINC Wd, WZR, WZR, invert(cond))
	public function csetW(rd:Int, cond:Int):Void {
		var inv = cond ^ 1;
		emit(0x1A9F07E0 | ((inv & 15) << 12) | (rd & 31));
	}

	// ---- Branches ----

	public function b(label:Int):Void {
		fix(label, 0);
		emit(0x14000000);
	}

	public function bl(label:Int):Void {
		fix(label, 0);
		emit(0x94000000);
	}

	public function bCond(cond:Int, label:Int):Void {
		fix(label, 1);
		emit(0x54000000 | (cond & 15));
	}

	// CBZ Wt, label
	public function cbzW(rt:Int, label:Int):Void {
		fix(label, 1);
		emit(0x34000000 | (rt & 31));
	}

	// CBNZ Wt, label
	public function cbnzW(rt:Int, label:Int):Void {
		fix(label, 1);
		emit(0x35000000 | (rt & 31));
	}

	// CBZ Xt, label
	public function cbzX(rt:Int, label:Int):Void {
		fix(label, 1);
		emit(0xB4000000 | (rt & 31));
	}

	// CBNZ Xt, label
	public function cbnzX(rt:Int, label:Int):Void {
		fix(label, 1);
		emit(0xB5000000 | (rt & 31));
	}

	// TBZ Xt, #bit, label
	public function tbzX(rt:Int, bit:Int, label:Int):Void {
		if (bit < 0 || bit > 63) {
			failed = true;
			return;
		}
		if (far) {
			emit(0x37000040 | (((bit >> 5) & 1) << 31) | ((bit & 31) << 19) | (rt & 31));
			b(label);
			return;
		}
		fix(label, 2);
		emit(0x36000000 | (((bit >> 5) & 1) << 31) | ((bit & 31) << 19) | (rt & 31));
	}

	// TBNZ Xt, #bit, label
	public function tbnzX(rt:Int, bit:Int, label:Int):Void {
		if (bit < 0 || bit > 63) {
			failed = true;
			return;
		}
		if (far) {
			emit(0x36000040 | (((bit >> 5) & 1) << 31) | ((bit & 31) << 19) | (rt & 31));
			b(label);
			return;
		}
		fix(label, 2);
		emit(0x37000000 | (((bit >> 5) & 1) << 31) | ((bit & 31) << 19) | (rt & 31));
	}
}
