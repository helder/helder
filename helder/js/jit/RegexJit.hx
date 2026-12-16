package helder.js.jit;

import helder.js.Val;
import haxe.ds.Vector;
import helder.js.RegexMatcher;
import helder.js.jit.JitMem;
import hxmc.I64;
import hxmc.a64.Asm as A64;
import hxmc.x64.Asm as X64;
import hxmc.x64.Asm.CC;
import hxmc.x64.Asm.Mem as M;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Native ARM64 + x86-64 JIT compiler for RegexMatcher bytecode (Latin-1 strings).
// Compiles RegexMatcher's 15 core opcodes directly to machine code with zero
// bytecode dispatch overhead, zero bounds checks, and 256-byte Latin-1 LUTs.
// Signature: rxMatch(strBytes:Ptr, len:Int, startK:Int, caps:Ptr) -> I64 (1=match, 0=fail, -1=bailout)
// The compiled matcher calls nothing back (no helpers): a plain @:hxmc.fast call, no GC point of
// its callers (JitCallNative, the JS JIT's entry, is @:hxmc.fast(gc): its helpers allocate).
@:hxmc.c @:hxmc.fast extern class RegexJitCall {
	@:hxmc.indirect static function run(entry:Ptr, data:Ptr, len:Ptr, startK:Ptr, caps:Ptr):I64;
}

@:hxmc.unsafe(gc)
@:access(helder.js.RegexMatcher)
class RegexJit {
	static inline var MAX_BT = 4096;
	static inline var BT_FRAME = 32; // [0]=resumeAddr(8), [8]=k(4), [12]=limit(4), [16]=logTop(4), [20]=kind(4), [24]=extra(8)
	static inline var MAX_LOG = 8192;
	static inline var MAX_STEPS = 1000000;

	// Shared non-reentrant scratch buffers (allocated lazily once)
	static var btBuf:Ptr = Ptr.nil();
	static var logBuf:Ptr = Ptr.nil();
	public static var capsBuf:Ptr = Ptr.nil();

	public static function ensureBufs() {
		if (btBuf.isNull()) {
			btBuf = Heap.rawCalloc(MAX_BT * BT_FRAME);
			logBuf = Heap.rawCalloc(MAX_LOG * 8);
			capsBuf = Heap.rawCalloc(64 * 4);
		}
	}

	public static inline function run(entry:Ptr, data:Ptr, len:Int, startK:Int, sticky:Bool = false):Int {
		var sk = sticky ? -(startK + 1) : startK;
		return RegexJitCall.run(entry, data, Ptr.ofI64((len : I64)), Ptr.ofI64((sk : I64)), capsBuf).toInt();
	}

	public static inline function capAt(i:Int):Int {
		return Mem.getI32(capsBuf, i * 4);
	}

	public static function canCompile(m:RegexMatcher):Bool {
		if (!JitMem.isAvailable() || m == null || m.unicode) return false;
		if (m.registers > 64 || m.codeVec.length > 2048) return false;
		var code = m.codeVec;
		var pc = 0;
		var len = code.length;
		while (pc < len) {
			var op = code[pc];
			switch op {
				case RegexMatcher.CHAR | RegexMatcher.SET | RegexMatcher.SPLIT | RegexMatcher.JUMP
					| RegexMatcher.SAVE | RegexMatcher.START | RegexMatcher.END | RegexMatcher.ZERO:
					pc += 2;
				case RegexMatcher.RESET | RegexMatcher.WORD | RegexMatcher.PROGRESS:
					pc += 3;
				case RegexMatcher.MATCH:
					pc += 1;
				case RegexMatcher.NEXT:
					pc += 5;
				case RegexMatcher.LOOP:
					pc += 6;
				case RegexMatcher.RUN:
					if (code[pc + 4] != 0) return false; // back == 1 (lookbehind)
					pc += 6;
				case _:
					return false; // CHAR_BACK, SET_BACK, BACKREF, LOOK
			}
		}
		return true;
	}

	public static function compile(m:RegexMatcher, anchor:Int = 0, firstByte:Int = -1, firstLut:Ptr = null):Ptr {
		if (!canCompile(m)) return Ptr.nil();
		ensureBufs();
		var fl = firstLut == null ? Ptr.nil() : firstLut;
		// Build 256-byte Latin-1 lookup tables for each CharSet
		var luts:Array<Ptr> = [];
		for (cs in m.sets) {
			var lut = Heap.rawCalloc(256);
			for (c in 0...256) {
				if (cs.has(c)) Mem.setI8(lut, c, 1);
			}
			luts.push(lut);
		}
		#if (hxmc.arch != "x86_64")
		if (JitMem.isArm64()) return compileA64(m, luts, anchor, firstByte, fl);
		#end
		#if (hxmc.arch != "arm64")
		if (JitMem.isX64()) return compileX64(m, luts, anchor, firstByte, fl);
		#end
		return Ptr.nil();
	}

	// ---- ARM64 backend ----
	// Callee-saved:
	//   x19 = strBytes, w20 = len, w21 = k, x22 = caps
	//   x23 = btBase, x24 = btTop, x25 = logBase, w26 = logTop, w27 = steps (bit 31 = sticky), x28 = btEnd
	static function compileA64(m:RegexMatcher, luts:Array<Ptr>, anchor:Int, firstByte:Int, firstLut:Ptr):Ptr {
		var a = new A64();
		var code = m.codeVec;
		var len = code.length;
		var pcLbl = [for (_ in 0...len) -1];
		var pc = 0;
		while (pc < len) {
			pcLbl[pc] = a.newLabel();
			pc += opLen(code[pc]);
		}
		var failL = a.newLabel();
		var bailL = a.newLabel();
		var epiL = a.newLabel();
		var failRetL = a.newLabel();

		inline function movImm64(rd:Int, v:I64) {
			var lo = (v & (0xFFFF : I64)).toInt();
			var m1 = ((v >>> 16) & (0xFFFF : I64)).toInt();
			var m2 = ((v >>> 32) & (0xFFFF : I64)).toInt();
			var hi = ((v >>> 48) & (0xFFFF : I64)).toInt();
			a.movz(true, rd, lo, 0);
			if (m1 != 0) a.movk(true, rd, m1, 1);
			if (m2 != 0) a.movk(true, rd, m2, 2);
			if (hi != 0) a.movk(true, rd, hi, 3);
		}
		inline function movPtr(rd:Int, p:Ptr) movImm64(rd, p.toI64());
		inline function movImm32(rd:Int, v:Int) {
			if (v >= 0 && v < 65536) a.movz(false, rd, v, 0);
			else {
				a.movz(false, rd, v & 0xFFFF, 0);
				if ((v >>> 16) != 0) a.movk(false, rd, (v >>> 16) & 0xFFFF, 1);
			}
		}
		// Write caps[reg] = srcW (w0..w7) with undo log
		inline function emitWrite(reg:Int, srcW:Int) {
			a.movz(false, 16, MAX_LOG, 0);
			a.cmpR(false, 26, 16);
			a.bcond(A64.HS, bailL);
			a.ldst(true, 4, false, false, 17, 22, reg * 4); // old = caps[reg]
			a.addSubR(0, true, 16, 25, 26, 0, 3); // x16 = logBase + logTop * 8
			a.movz(false, 5, reg, 0);
			a.ldst(false, 4, false, false, 5, 16, 0);
			a.ldst(false, 4, false, false, 17, 16, 4);
			a.addSubI(0, false, 26, 26, 1);
			a.ldst(false, 4, false, false, srcW, 22, reg * 4);
		}
		// Push backtrack frame (resumeLbl, kReg=21, limReg, kind, extraReg)
		inline function emitPushChoice(resumeLbl:Int) {
			a.cmpR(true, 24, 28);
			a.bcond(A64.HS, bailL);
			a.adrLabel(16, resumeLbl);
			a.ldst(false, 8, false, false, 16, 24, 0);
			a.ldst(false, 4, false, false, 21, 24, 8);
			a.ldst(false, 4, false, false, 26, 24, 16);
			a.ldst(false, 4, false, false, A64.ZR, 24, 20); // kind = 0 (CHOICE)
			a.addSubI(0, true, 24, 24, BT_FRAME);
		}

		// Prologue: save x29,x30,x19..x28 + 16B local [sp, #96] = isSticky(4) (112B total, 16-aligned)
		a.pair(false, 29, 30, A64.SP, -112, 1);
		a.movSp(29, A64.SP);
		a.pair(false, 19, 20, A64.SP, 16, 0);
		a.pair(false, 21, 22, A64.SP, 32, 0);
		a.pair(false, 23, 24, A64.SP, 48, 0);
		a.pair(false, 25, 26, A64.SP, 64, 0);
		a.pair(false, 27, 28, A64.SP, 80, 0);

		a.movR(true, 19, 0);  // str
		a.movR(false, 20, 1); // len
		a.movR(false, 21, 2); // startK (if < 0: sticky at -(startK + 1))
		a.movR(true, 22, 3);  // caps
		movPtr(23, btBuf);
		a.movR(true, 24, 23);
		movPtr(28, btBuf.add(MAX_BT * BT_FRAME));
		movPtr(25, logBuf);
		a.movz(false, 26, 0, 0);
		a.movz(false, 27, 0, 0);

		// Decode sticky flag from startK < 0
		var notStickyInit = a.newLabel(), stickyDone = a.newLabel();
		a.tbz(21, 31, notStickyInit);
		a.movn(false, 0, 0, 0); // -1
		a.addSubR(2, false, 21, 0, 21); // k = -1 - startK = -(startK + 1)
		a.movz(false, 0, 1, 0);
		a.ldst(false, 4, false, false, 0, 29, 96); // isSticky = 1
		a.bLabel(stickyDone);
		a.bind(notStickyInit);
		a.ldst(false, 4, false, false, A64.ZR, 29, 96); // isSticky = 0
		if (anchor == 1) {
			a.cbz(false, 21, stickyDone);
			a.bLabel(failRetL); // ^ non-multiline cannot match at k > 0
		}
		a.bind(stickyDone);

		var searchLoopL = a.newLabel();
		a.bind(searchLoopL);
		// Fast Latin-1 first-byte / first-LUT pre-scan when not sticky
		if (firstByte >= 0 || !firstLut.isNull()) {
			var skipScan = a.newLabel();
			a.ldst(true, 4, false, false, 0, 29, 96);
			a.cbz(false, 0, skipScan, true); // sticky -> don't advance k!
			if (firstByte >= 0) {
				var swarLoop = a.newLabel(), swarHit = a.newLabel(), fbLoop = a.newLabel();
				// 8-byte SWAR scan for firstByte!
				var ones:I64 = (0x01010101 : I64) | ((0x01010101 : I64) << 32);
				var highs:I64 = (0x80808080 : I64) | ((0x80808080 : I64) << 32);
				var fb = (firstByte & 0xFF : I64);
				var pat:I64 = fb | (fb << 8) | (fb << 16) | (fb << 24) | (fb << 32) | (fb << 40) | (fb << 48) | (fb << 56);
				a.movI(true, 1, pat.toInt(), (pat >>> 32).toInt());
				a.movI(true, 2, ones.toInt(), (ones >>> 32).toInt());
				a.movI(true, 3, highs.toInt(), (highs >>> 32).toInt());
				a.bind(swarLoop);
				a.addSubI(0, false, 4, 21, 8);
				a.cmpR(false, 4, 20);
				a.bcond(A64.GT, fbLoop);
				a.ldstR(true, 8, false, true, 0, 19, 21, false, 2); // ldr x0, [x19, w21, uxtw]
				a.logicR(2, true, 0, 0, 1); // eor x0, x0, x1
				a.addSubR(2, true, 4, 0, 2); // sub x4, x0, x2
				a.b.u32(0x8A200084); // bic x4, x4, x0
				a.b.u32(0xEA030084); // ands x4, x4, x3
				a.bcond(A64.NE, swarHit);
				a.addSubI(0, false, 21, 21, 8);
				a.bLabel(swarLoop);
				a.bind(swarHit);
				a.b.u32(0xDAC00084); // rbit x4, x4
				a.b.u32(0xDAC01084); // clz x4, x4
				a.lsrI(false, 4, 4, 3);
				a.addSubR(0, false, 21, 21, 4);
				a.bLabel(skipScan);
				a.bind(fbLoop);
				a.cmpR(false, 21, 20);
				a.bcond(A64.GE, failRetL);
				a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
				a.cmpI(false, 0, firstByte);
				a.bcond(A64.EQ, skipScan);
				a.addSubI(0, false, 21, 21, 1);
				a.bLabel(fbLoop);
			} else {
				movPtr(1, firstLut);
				var flLoop = a.newLabel();
				a.bind(flLoop);
				a.cmpR(false, 21, 20);
				a.bcond(A64.GE, failRetL);
				a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
				a.ldstR(true, 1, false, false, 0, 1, 0, false, 2);
				a.cbz(false, 0, skipScan, true);
				a.addSubI(0, false, 21, 21, 1);
				a.bLabel(flLoop);
			}
			a.bind(skipScan);
		}

		// Init caps[0] = k, caps[1..registers-1] = -1, logTop = 0
		a.movz(false, 26, 0, 0);
		a.ldst(false, 4, false, false, 21, 22, 0);
		if (m.registers > 1) {
			a.movn(false, 0, 0, 0); // w0 = -1
			for (r in 1...m.registers) a.ldst(false, 4, false, false, 0, 22, r * 4);
		}

		// Emit instructions
		pc = 0;
		while (pc < len) {
			a.bind(pcLbl[pc]);
			var op = code[pc];
			switch op {
				case RegexMatcher.CHAR:
					var expected = code[pc + 1];
					if (expected < 0 || expected >= 256) {
						a.bLabel(failL);
					} else {
						a.cmpR(false, 21, 20);
						a.bcond(A64.GE, failL);
						a.ldstR(true, 1, false, false, 0, 19, 21, false, 2); // ldrb w0, [x19, w21, uxtw]
						a.cmpI(false, 0, expected);
						a.bcond(A64.NE, failL);
						a.addSubI(0, false, 21, 21, 1);
					}
					pc += 2;

				case RegexMatcher.SET:
					var lut = luts[code[pc + 1]];
					a.cmpR(false, 21, 20);
					a.bcond(A64.GE, failL);
					a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
					movPtr(1, lut);
					a.ldstR(true, 1, false, false, 0, 1, 0, false, 2);
					a.cbz(false, 0, failL);
					a.addSubI(0, false, 21, 21, 1);
					pc += 2;

				case RegexMatcher.SPLIT:
					emitPushChoice(pcLbl[code[pc + 1]]);
					pc += 2;

				case RegexMatcher.JUMP:
					a.bLabel(pcLbl[code[pc + 1]]);
					pc += 2;

				case RegexMatcher.SAVE:
					emitWrite(code[pc + 1], 21);
					pc += 2;

				case RegexMatcher.RESET:
					var first = code[pc + 1], last = code[pc + 2];
					a.movn(false, 4, 0, 0); // w4 = -1
					for (r in first...(last + 1)) {
						var skipL = a.newLabel();
						a.ldst(true, 4, false, false, 0, 22, r * 4);
						a.cmpR(false, 0, 4);
						a.bcond(A64.EQ, skipL);
						emitWrite(r, 4);
						a.bind(skipL);
					}
					pc += 3;

				case RegexMatcher.START:
					var ml = code[pc + 1] != 0;
					if (!ml) {
						a.cbz(false, 21, failL, true); // k != 0 -> fail
					} else {
						var okL = a.newLabel();
						a.cbz(false, 21, okL);
						a.addSubI(2, false, 0, 21, 1);
						a.ldstR(true, 1, false, false, 0, 19, 0, false, 2);
						a.cmpI(false, 0, 10); a.bcond(A64.EQ, okL);
						a.cmpI(false, 0, 13); a.bcond(A64.NE, failL);
						a.bind(okL);
					}
					pc += 2;

				case RegexMatcher.END:
					var ml = code[pc + 1] != 0;
					if (!ml) {
						a.cmpR(false, 21, 20);
						a.bcond(A64.NE, failL);
					} else {
						var okL = a.newLabel();
						a.cmpR(false, 21, 20); a.bcond(A64.EQ, okL);
						a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
						a.cmpI(false, 0, 10); a.bcond(A64.EQ, okL);
						a.cmpI(false, 0, 13); a.bcond(A64.NE, failL);
						a.bind(okL);
					}
					pc += 2;

				case RegexMatcher.WORD:
					var neg = code[pc + 1] != 0;
					var lut = luts[code[pc + 2]];
					movPtr(1, lut);
					// w2 = before (k > 0 && lut[str[k-1]] != 0)
					var noBef = a.newLabel(), befDone = a.newLabel();
					a.cbz(false, 21, noBef);
					a.addSubI(2, false, 0, 21, 1);
					a.ldstR(true, 1, false, false, 0, 19, 0, false, 2);
					a.ldstR(true, 1, false, false, 2, 1, 0, false, 2);
					a.bLabel(befDone);
					a.bind(noBef);
					a.movz(false, 2, 0, 0);
					a.bind(befDone);
					// w3 = after (k < len && lut[str[k]] != 0)
					var noAft = a.newLabel(), aftDone = a.newLabel();
					a.cmpR(false, 21, 20);
					a.bcond(A64.GE, noAft);
					a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
					a.ldstR(true, 1, false, false, 3, 1, 0, false, 2);
					a.bLabel(aftDone);
					a.bind(noAft);
					a.movz(false, 3, 0, 0);
					a.bind(aftDone);
					a.cmpR(false, 2, 3);
					a.bcond(neg ? A64.NE : A64.EQ, failL);
					pc += 3;

				case RegexMatcher.MATCH:
					a.movz(true, 0, 1, 0);
					a.bLabel(epiL);
					pc += 1;

				case RegexMatcher.ZERO:
					a.movz(false, 0, 0, 0);
					emitWrite(code[pc + 1], 0);
					pc += 2;

				case RegexMatcher.LOOP:
					var reg = code[pc + 1], min = code[pc + 2], max = code[pc + 3], greedy = code[pc + 4] != 0, outPc = code[pc + 5];
					var bodyL = a.newLabel();
					a.ldst(true, 4, false, false, 0, 22, reg * 4);
					if (min > 0) {
						movImm32(1, min);
						a.cmpR(false, 0, 1);
						a.bcond(A64.LT, bodyL);
					}
					if (max >= 0) {
						movImm32(1, max);
						a.cmpR(false, 0, 1);
						a.bcond(A64.EQ, pcLbl[outPc]);
					}
					if (greedy) {
						emitPushChoice(pcLbl[outPc]);
					} else {
						emitPushChoice(bodyL);
						a.bLabel(pcLbl[outPc]);
					}
					a.bind(bodyL);
					pc += 6;

				case RegexMatcher.NEXT:
					var cntReg = code[pc + 1], min = code[pc + 2], posReg = code[pc + 3], loopPc = code[pc + 4];
					var notEmpty = a.newLabel(), writeCnt = a.newLabel();
					a.ldst(true, 4, false, false, 0, 22, cntReg * 4); // count
					a.ldst(true, 4, false, false, 1, 22, posReg * 4); // prevPos
					a.cmpR(false, 21, 1);
					a.bcond(A64.NE, notEmpty);
					// k == prevPos
					movImm32(2, min);
					a.cmpR(false, 0, 2);
					a.bcond(A64.GE, failL);
					a.movR(false, 0, 2); // newCount = min
					a.bLabel(writeCnt);
					a.bind(notEmpty);
					a.addSubI(0, false, 0, 0, 1); // count + 1
					a.bind(writeCnt);
					emitWrite(cntReg, 0);
					a.bLabel(pcLbl[loopPc]);
					pc += 5;

				case RegexMatcher.PROGRESS:
					var posReg = code[pc + 1], loopPc = code[pc + 2];
					a.ldst(true, 4, false, false, 0, 22, posReg * 4);
					a.cmpR(false, 21, 0);
					a.bcond(A64.EQ, failL);
					a.bLabel(pcLbl[loopPc]);
					pc += 3;

				case RegexMatcher.RUN:
					var min = code[pc + 1], max = code[pc + 2], greedy = code[pc + 3] != 0, lut = luts[code[pc + 5]];
					var nextPc = pc + 6;
					var most = greedy ? max : min;
					movPtr(1, lut);
					a.movR(false, 3, 21); // w3 = k0
					if (most == 0) {
						// Lazy with min == 0: 0 chars consumed immediately
					} else {
						// w2 = endLim
						if (most < 0) {
							a.movR(false, 2, 20);
						} else {
							movImm32(2, most);
							a.addSubR(0, false, 2, 21, 2);
							a.cmpR(false, 2, 20);
							var noClamp = a.newLabel();
							a.bcond(A64.LE, noClamp);
							a.movR(false, 2, 20);
							a.bind(noClamp);
						}
						var rLoop = a.newLabel(), rEnd = a.newLabel();
						a.bind(rLoop);
						a.cmpR(false, 21, 2);
						a.bcond(A64.GE, rEnd);
						a.ldstR(true, 1, false, false, 0, 19, 21, false, 2);
						a.ldstR(true, 1, false, false, 0, 1, 0, false, 2);
						a.cbz(false, 0, rEnd);
						a.addSubI(0, false, 21, 21, 1);
						a.bLabel(rLoop);
						a.bind(rEnd);
					}
					// count = k - k0; if (count < min) fail
					if (min > 0) {
						movImm32(4, min);
						a.addSubR(0, false, 4, 3, 4); // w4 = least = k0 + min
						a.cmpR(false, 21, 4);
						a.bcond(A64.LT, failL);
					} else {
						a.movR(false, 4, 3); // w4 = least = k0
					}
					if (greedy) {
						var skipPush = a.newLabel();
						a.cmpR(false, 21, 4);
						a.bcond(A64.EQ, skipPush);
						a.cmpR(true, 24, 28);
						a.bcond(A64.HS, bailL);
						a.adrLabel(16, pcLbl[nextPc]);
						a.ldst(false, 8, false, false, 16, 24, 0);
						a.ldst(false, 4, false, false, 21, 24, 8);
						a.ldst(false, 4, false, false, 4, 24, 12); // limit = least
						a.ldst(false, 4, false, false, 26, 24, 16);
						a.movz(false, 16, 1, 0); // kind = 1 (GREEDY)
						a.ldst(false, 4, false, false, 16, 24, 20);
						var hint = (nextPc < len && code[nextPc] == RegexMatcher.CHAR && code[nextPc + 1] >= 0 && code[nextPc + 1] < 256) ? code[nextPc + 1] : -1;
						if (hint >= 0) a.movz(true, 16, hint, 0) else a.movn(true, 16, 0, 0);
						a.ldst(false, 8, false, false, 16, 24, 24);
						a.addSubI(0, true, 24, 24, BT_FRAME);
						a.bind(skipPush);
					} else if (max < 0 || min < max) {
						a.cmpR(true, 24, 28);
						a.bcond(A64.HS, bailL);
						a.adrLabel(16, pcLbl[nextPc]);
						a.ldst(false, 8, false, false, 16, 24, 0);
						a.ldst(false, 4, false, false, 21, 24, 8);
						if (max < 0) a.movn(false, 16, 0, 0) else movImm32(16, max - min);
						a.ldst(false, 4, false, false, 16, 24, 12);
						a.ldst(false, 4, false, false, 26, 24, 16);
						a.movz(false, 16, 2, 0); // kind = 2 (LAZY)
						a.ldst(false, 4, false, false, 16, 24, 20);
						a.ldst(false, 8, false, false, 1, 24, 24); // extra = lutPtr
						a.addSubI(0, true, 24, 24, BT_FRAME);
					}
					pc += 6;

				case _:
					return Ptr.nil();
			}
		}

		// ---- Shared backtrack handler ----
		var noMoreBtL = a.newLabel();
		a.bind(failL);
		a.cmpR(true, 24, 23);
		a.bcond(A64.EQ, noMoreBtL);
		a.addSubI(0, false, 27, 27, 1);
		movImm32(16, MAX_STEPS);
		a.cmpR(false, 27, 16);
		a.bcond(A64.GE, bailL);
		a.addSubI(2, true, 24, 24, BT_FRAME);
		// Undo log down to savedLogTop (w0)
		a.ldst(true, 4, false, false, 0, 24, 16);
		var undoLoop = a.newLabel(), undoDone = a.newLabel();
		a.bind(undoLoop);
		a.cmpR(false, 26, 0);
		a.bcond(A64.LE, undoDone);
		a.addSubI(2, false, 26, 26, 1);
		a.addSubR(0, true, 1, 25, 26, 0, 3);
		a.ldst(true, 4, false, false, 2, 1, 0); // reg
		a.ldst(true, 4, false, false, 3, 1, 4); // oldVal
		a.ldstR(false, 4, false, true, 3, 22, 2, true, 2); // str w3, [x22, w2, uxtw #2]
		a.bLabel(undoLoop);
		a.bind(undoDone);

		a.ldst(true, 8, false, false, 0, 24, 0);  // x0 = resumeAddr
		a.ldst(true, 4, false, false, 21, 24, 8); // w21 = k
		a.ldst(true, 4, false, false, 1, 24, 20); // w1 = kind
		var notChoice = a.newLabel(), isLazy = a.newLabel();
		a.cbz(false, 1, notChoice, true);
		a.br(0);

		a.bind(notChoice);
		a.ldst(true, 4, false, false, 2, 24, 12); // w2 = limit
		a.ldst(true, 8, false, false, 3, 24, 24); // x3 = extra
		a.cmpI(false, 1, 1);
		a.bcond(A64.NE, isLazy);

		// GREEDY backtrack
		a.addSubI(2, false, 21, 21, 1);
		var gSkipDone = a.newLabel(), gSkipLoop = a.newLabel();
		a.tbz(3, 63, gSkipDone, true); // extra < 0 -> no nextChar hint
		a.bind(gSkipLoop);
		a.cmpR(false, 21, 2);
		a.bcond(A64.LE, gSkipDone);
		a.ldstR(true, 1, false, false, 4, 19, 21, false, 2);
		a.cmpR(false, 4, 3);
		a.bcond(A64.EQ, gSkipDone);
		a.addSubI(2, false, 21, 21, 1);
		a.bLabel(gSkipLoop);
		a.bind(gSkipDone);
		var gPop = a.newLabel();
		a.cmpR(false, 21, 2);
		a.bcond(A64.LE, gPop);
		a.ldst(false, 4, false, false, 21, 24, 8);
		a.addSubI(0, true, 24, 24, BT_FRAME);
		a.bind(gPop);
		a.br(0);

		// LAZY backtrack
		a.bind(isLazy);
		a.cmpR(false, 21, 20);
		a.bcond(A64.GE, failL);
		a.ldstR(true, 1, false, false, 4, 19, 21, false, 2);
		a.ldstR(true, 1, false, false, 4, 3, 4, false, 2);
		a.cbz(false, 4, failL);
		a.addSubI(0, false, 21, 21, 1);
		var lPop = a.newLabel(), lKeep = a.newLabel();
		a.cmpI(false, 2, 1);
		a.bcond(A64.EQ, lPop);
		a.cmpI(false, 2, 0);
		a.bcond(A64.LE, lKeep);
		a.addSubI(2, false, 2, 2, 1);
		a.ldst(false, 4, false, false, 2, 24, 12);
		a.bind(lKeep);
		a.ldst(false, 4, false, false, 21, 24, 8);
		a.addSubI(0, true, 24, 24, BT_FRAME);
		a.bind(lPop);
		a.br(0);

		a.bind(noMoreBtL);
		if (anchor != 1) {
			a.ldst(true, 4, false, false, 0, 29, 96);
			a.cbz(false, 0, failRetL, true); // sticky -> done!
			a.ldst(true, 4, false, false, 21, 22, 0); // k = prev startK
			a.addSubI(0, false, 21, 21, 1);
			a.cmpR(false, 21, 20);
			a.bcond(A64.LE, searchLoopL);
		}

		a.bind(failRetL);
		a.movz(true, 0, 0, 0);
		a.bLabel(epiL);

		a.bind(bailL);
		a.movn(true, 0, 0, 0); // -1

		a.bind(epiL);
		a.pair(true, 19, 20, A64.SP, 16, 0);
		a.pair(true, 21, 22, A64.SP, 32, 0);
		a.pair(true, 23, 24, A64.SP, 48, 0);
		a.pair(true, 25, 26, A64.SP, 64, 0);
		a.pair(true, 27, 28, A64.SP, 80, 0);
		a.pair(true, 29, 30, A64.SP, 112, 2);
		a.ret();

		a.finish(0, "rx");
		return JitMem.emitRawBytes(a.b.b, a.b.len);
	}

	// ---- x86-64 backend (SysV & Win64) ----
	// Callee-saved:
	//   RBX = strBytes, R12 = len, R13 = k, R14 = caps, R15 = btTop
	//   Saved regs occupy [RBP-8 .. RBP-40] (SysV) or [RBP-8 .. RBP-56] (Win64).
	//   Locals start at [RBP + loc0]: btBase(0), btEnd(-8), logBase(-16), logTop(-24,4B), steps(-28,4B), isSticky(-32,4B)
	static function compileX64(m:RegexMatcher, luts:Array<Ptr>, anchor:Int, firstByte:Int, firstLut:Ptr):Ptr {
		var a = new X64();
		var win = Sys.systemName() == "Windows";
		var locBtBase   = win ? -64 : -48;
		var locBtEnd    = locBtBase - 8;
		var locLogBase  = locBtBase - 16;
		var locLogTop   = locBtBase - 24;
		var locSteps    = locBtBase - 28;
		var locIsSticky = locBtBase - 32;
		var code = m.codeVec;
		var len = code.length;
		var pcLbl = [for (_ in 0...len) -1];
		var pc = 0;
		while (pc < len) {
			pcLbl[pc] = a.newLabel();
			pc += opLen(code[pc]);
		}
		var failL = a.newLabel();
		var bailL = a.newLabel();
		var epiL = a.newLabel();
		var failRetL = a.newLabel();

		inline function movI64(rd:Int, v:I64) a.movRI64(rd, v.toInt(), (v >>> 32).toInt());
		inline function movPtr(rd:Int, p:Ptr) movI64(rd, p.toI64());
		inline function emitWrite(reg:Int, srcR:Int) {
			a.load(4, X64.R10, new M(X64.RBP, locLogTop)); // logTop
			a.aluRI(X64.CMP, 4, X64.R10, MAX_LOG);
			a.jcc(CC.AE, bailL);
			a.load(4, X64.R11, new M(X64.R14, reg * 4)); // old
			a.load(8, X64.R9, new M(X64.RBP, locLogBase)); // logBase
			a.movRR(4, X64.R10, X64.R10); // zero-ext
			a.movImm32(X64.R8, reg);
			a.store(4, new M(X64.R9, 0, X64.R10, 8), X64.R8);
			a.store(4, new M(X64.R9, 4, X64.R10, 8), X64.R11);
			a.aluRI(X64.ADD, 4, X64.R10, 1);
			a.store(4, new M(X64.RBP, locLogTop), X64.R10);
			a.store(4, new M(X64.R14, reg * 4), srcR);
		}
		inline function emitPushChoice(resumeLbl:Int) {
			a.aluRM(X64.CMP, 8, X64.R15, new M(X64.RBP, locBtEnd));
			a.jcc(CC.AE, bailL);
			a.leaLabel(X64.R11, resumeLbl);
			a.store(8, new M(X64.R15, 0), X64.R11);
			a.store(4, new M(X64.R15, 8), X64.R13);
			a.load(4, X64.R11, new M(X64.RBP, locLogTop));
			a.store(4, new M(X64.R15, 16), X64.R11);
			a.movImm32(X64.R11, 0);
			a.store(4, new M(X64.R15, 20), X64.R11);
			a.aluRI(X64.ADD, 8, X64.R15, BT_FRAME);
		}

		// Prologue
		a.push(X64.RBP);
		a.movRR(8, X64.RBP, X64.RSP);
		a.push(X64.RBX);
		a.push(X64.R12);
		a.push(X64.R13);
		a.push(X64.R14);
		a.push(X64.R15);
		if (win) { a.push(X64.RDI); a.push(X64.RSI); }
		a.aluRI(X64.SUB, 8, X64.RSP, 56); // 40B locals + alignment (16-byte aligned!)

		if (win) {
			a.movRR(8, X64.RBX, X64.RCX);
			a.movRR(4, X64.R12, X64.RDX);
			a.movRR(4, X64.R13, X64.R8);
			a.movRR(8, X64.R14, X64.R9);
		} else {
			a.movRR(8, X64.RBX, X64.RDI);
			a.movRR(4, X64.R12, X64.RSI);
			a.movRR(4, X64.R13, X64.RDX);
			a.movRR(8, X64.R14, X64.RCX);
		}
		movPtr(X64.R15, btBuf);
		a.store(8, new M(X64.RBP, locBtBase), X64.R15);
		movPtr(X64.RAX, btBuf.add(MAX_BT * BT_FRAME));
		a.store(8, new M(X64.RBP, locBtEnd), X64.RAX);
		movPtr(X64.RAX, logBuf);
		a.store(8, new M(X64.RBP, locLogBase), X64.RAX);
		a.movImm32(X64.RAX, 0);
		a.store(4, new M(X64.RBP, locLogTop), X64.RAX);
		a.store(4, new M(X64.RBP, locSteps), X64.RAX);

		// Decode sticky flag from startK < 0
		var notStickyInit = a.newLabel(), stickyDone = a.newLabel();
		a.testRR(4, X64.R13, X64.R13);
		a.jcc(CC.GE, notStickyInit);
		a.movImm32(X64.RAX, -1);
		a.aluRR(X64.SUB, 4, X64.RAX, X64.R13);
		a.movRR(4, X64.R13, X64.RAX);
		a.movImm32(X64.RAX, 1);
		a.store(4, new M(X64.RBP, locIsSticky), X64.RAX);
		a.jmp(stickyDone);
		a.bind(notStickyInit);
		a.movImm32(X64.RAX, 0);
		a.store(4, new M(X64.RBP, locIsSticky), X64.RAX);
		if (anchor == 1) {
			a.testRR(4, X64.R13, X64.R13);
			a.jcc(CC.NE, failRetL);
		}
		a.bind(stickyDone);

		var searchLoopL = a.newLabel();
		a.bind(searchLoopL);
		if (firstByte >= 0 || !firstLut.isNull()) {
			var skipScan = a.newLabel();
			a.load(4, X64.RAX, new M(X64.RBP, locIsSticky));
			a.testRR(4, X64.RAX, X64.RAX);
			a.jcc(CC.NE, skipScan);
			if (firstByte >= 0) {
				var swarLoop = a.newLabel(), swarHit = a.newLabel(), fbLoop = a.newLabel();
				var ones:I64 = (0x01010101 : I64) | ((0x01010101 : I64) << 32);
				var highs:I64 = (0x80808080 : I64) | ((0x80808080 : I64) << 32);
				var fb = (firstByte & 0xFF : I64);
				var pat:I64 = fb | (fb << 8) | (fb << 16) | (fb << 24) | (fb << 32) | (fb << 40) | (fb << 48) | (fb << 56);
				a.movRI64(X64.R8, pat.toInt(), (pat >>> 32).toInt());
				a.movRI64(X64.R9, ones.toInt(), (ones >>> 32).toInt());
				a.movRI64(X64.R10, highs.toInt(), (highs >>> 32).toInt());
				a.bind(swarLoop);
				a.movRR(4, X64.RCX, X64.R13);
				a.aluRI(X64.ADD, 4, X64.RCX, 8);
				a.aluRR(X64.CMP, 4, X64.RCX, X64.R12);
				a.jcc(CC.G, fbLoop);
				a.movRR(4, X64.RCX, X64.R13);
				a.load(8, X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
				a.aluRR(X64.XOR, 8, X64.RAX, X64.R8);
				a.movRR(8, X64.RDX, X64.RAX);
				a.aluRR(X64.SUB, 8, X64.RDX, X64.R9);
				a.not(8, X64.RAX);
				a.aluRR(X64.AND, 8, X64.RAX, X64.RDX);
				a.aluRR(X64.AND, 8, X64.RAX, X64.R10);
				a.jcc(CC.NE, swarHit);
				a.aluRI(X64.ADD, 4, X64.R13, 8);
				a.jmp(swarLoop);
				a.bind(swarHit);
				a.b.u8(0x48); a.b.u8(0x0F); a.b.u8(0xBC); a.b.u8(0xC0); // bsf rax, rax
				a.shiftI(X64.SHR, 4, X64.RAX, 3);
				a.aluRR(X64.ADD, 4, X64.R13, X64.RAX);
				a.jmp(skipScan);
				a.bind(fbLoop);
				a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
				a.jcc(CC.GE, failRetL);
				a.movRR(4, X64.RCX, X64.R13);
				a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
				a.aluRI(X64.CMP, 4, X64.RAX, firstByte);
				a.jcc(CC.E, skipScan);
				a.aluRI(X64.ADD, 4, X64.R13, 1);
				a.jmp(fbLoop);
			} else {
				movPtr(X64.RDX, firstLut);
				var flLoop = a.newLabel();
				a.bind(flLoop);
				a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
				a.jcc(CC.GE, failRetL);
				a.movRR(4, X64.RCX, X64.R13);
				a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
				a.movzx8(X64.RAX, new M(X64.RDX, 0, X64.RAX, 1));
				a.testRR(4, X64.RAX, X64.RAX);
				a.jcc(CC.NE, skipScan);
				a.aluRI(X64.ADD, 4, X64.R13, 1);
				a.jmp(flLoop);
			}
			a.bind(skipScan);
		}

		a.movImm32(X64.RAX, 0);
		a.store(4, new M(X64.RBP, locLogTop), X64.RAX);
		a.store(4, new M(X64.R14, 0), X64.R13);
		if (m.registers > 1) {
			a.movImm32(X64.RAX, -1);
			for (r in 1...m.registers) a.store(4, new M(X64.R14, r * 4), X64.RAX);
		}

		pc = 0;
		while (pc < len) {
			a.bind(pcLbl[pc]);
			var op = code[pc];
			switch op {
				case RegexMatcher.CHAR:
					var expected = code[pc + 1];
					if (expected < 0 || expected >= 256) {
						a.jmp(failL);
					} else {
						a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
						a.jcc(CC.GE, failL);
						a.movRR(4, X64.RCX, X64.R13);
						a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
						a.aluRI(X64.CMP, 4, X64.RAX, expected);
						a.jcc(CC.NE, failL);
						a.aluRI(X64.ADD, 4, X64.R13, 1);
					}
					pc += 2;

				case RegexMatcher.SET:
					var lut = luts[code[pc + 1]];
					a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
					a.jcc(CC.GE, failL);
					a.movRR(4, X64.RCX, X64.R13);
					a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
					movPtr(X64.RDX, lut);
					a.movzx8(X64.RAX, new M(X64.RDX, 0, X64.RAX, 1));
					a.testRR(4, X64.RAX, X64.RAX);
					a.jcc(CC.E, failL);
					a.aluRI(X64.ADD, 4, X64.R13, 1);
					pc += 2;

				case RegexMatcher.SPLIT:
					emitPushChoice(pcLbl[code[pc + 1]]);
					pc += 2;

				case RegexMatcher.JUMP:
					a.jmp(pcLbl[code[pc + 1]]);
					pc += 2;

				case RegexMatcher.SAVE:
					emitWrite(code[pc + 1], X64.R13);
					pc += 2;

				case RegexMatcher.RESET:
					var first = code[pc + 1], last = code[pc + 2];
					a.movImm32(X64.RAX, -1);
					for (r in first...(last + 1)) {
						var skipL = a.newLabel();
						a.aluRM(X64.CMP, 4, X64.RAX, new M(X64.R14, r * 4));
						a.jcc(CC.E, skipL);
						emitWrite(r, X64.RAX);
						a.bind(skipL);
					}
					pc += 3;

				case RegexMatcher.START:
					var ml = code[pc + 1] != 0;
					if (!ml) {
						a.testRR(4, X64.R13, X64.R13);
						a.jcc(CC.NE, failL);
					} else {
						var okL = a.newLabel();
						a.testRR(4, X64.R13, X64.R13);
						a.jcc(CC.E, okL);
						a.movRR(4, X64.RCX, X64.R13);
						a.aluRI(X64.SUB, 4, X64.RCX, 1);
						a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
						a.aluRI(X64.CMP, 4, X64.RAX, 10); a.jcc(CC.E, okL);
						a.aluRI(X64.CMP, 4, X64.RAX, 13); a.jcc(CC.NE, failL);
						a.bind(okL);
					}
					pc += 2;

				case RegexMatcher.END:
					var ml = code[pc + 1] != 0;
					if (!ml) {
						a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
						a.jcc(CC.NE, failL);
					} else {
						var okL = a.newLabel();
						a.aluRR(X64.CMP, 4, X64.R13, X64.R12); a.jcc(CC.E, okL);
						a.movRR(4, X64.RCX, X64.R13);
						a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
						a.aluRI(X64.CMP, 4, X64.RAX, 10); a.jcc(CC.E, okL);
						a.aluRI(X64.CMP, 4, X64.RAX, 13); a.jcc(CC.NE, failL);
						a.bind(okL);
					}
					pc += 2;

				case RegexMatcher.WORD:
					var neg = code[pc + 1] != 0;
					var lut = luts[code[pc + 2]];
					movPtr(X64.RDX, lut);
					var noBef = a.newLabel(), befDone = a.newLabel();
					a.testRR(4, X64.R13, X64.R13); a.jcc(CC.E, noBef);
					a.movRR(4, X64.RCX, X64.R13);
					a.aluRI(X64.SUB, 4, X64.RCX, 1);
					a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
					a.movzx8(X64.R8, new M(X64.RDX, 0, X64.RAX, 1));
					a.jmp(befDone);
					a.bind(noBef);
					a.movImm32(X64.R8, 0);
					a.bind(befDone);
					var noAft = a.newLabel(), aftDone = a.newLabel();
					a.aluRR(X64.CMP, 4, X64.R13, X64.R12); a.jcc(CC.GE, noAft);
					a.movRR(4, X64.RCX, X64.R13);
					a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
					a.movzx8(X64.R9, new M(X64.RDX, 0, X64.RAX, 1));
					a.jmp(aftDone);
					a.bind(noAft);
					a.movImm32(X64.R9, 0);
					a.bind(aftDone);
					a.aluRR(X64.CMP, 4, X64.R8, X64.R9);
					a.jcc(neg ? CC.NE : CC.E, failL);
					pc += 3;

				case RegexMatcher.MATCH:
					a.movImm32(X64.RAX, 1);
					a.jmp(epiL);
					pc += 1;

				case RegexMatcher.ZERO:
					a.movImm32(X64.RAX, 0);
					emitWrite(code[pc + 1], X64.RAX);
					pc += 2;

				case RegexMatcher.LOOP:
					var reg = code[pc + 1], min = code[pc + 2], max = code[pc + 3], greedy = code[pc + 4] != 0, outPc = code[pc + 5];
					var bodyL = a.newLabel();
					a.load(4, X64.RAX, new M(X64.R14, reg * 4));
					if (min > 0) {
						a.aluRI(X64.CMP, 4, X64.RAX, min);
						a.jcc(CC.L, bodyL);
					}
					if (max >= 0) {
						a.aluRI(X64.CMP, 4, X64.RAX, max);
						a.jcc(CC.E, pcLbl[outPc]);
					}
					if (greedy) {
						emitPushChoice(pcLbl[outPc]);
					} else {
						emitPushChoice(bodyL);
						a.jmp(pcLbl[outPc]);
					}
					a.bind(bodyL);
					pc += 6;

				case RegexMatcher.NEXT:
					var cntReg = code[pc + 1], min = code[pc + 2], posReg = code[pc + 3], loopPc = code[pc + 4];
					var notEmpty = a.newLabel(), writeCnt = a.newLabel();
					a.load(4, X64.RAX, new M(X64.R14, cntReg * 4));
					a.aluRM(X64.CMP, 4, X64.R13, new M(X64.R14, posReg * 4));
					a.jcc(CC.NE, notEmpty);
					a.aluRI(X64.CMP, 4, X64.RAX, min);
					a.jcc(CC.GE, failL);
					a.movImm32(X64.RAX, min);
					a.jmp(writeCnt);
					a.bind(notEmpty);
					a.aluRI(X64.ADD, 4, X64.RAX, 1);
					a.bind(writeCnt);
					emitWrite(cntReg, X64.RAX);
					a.jmp(pcLbl[loopPc]);
					pc += 5;

				case RegexMatcher.PROGRESS:
					var posReg = code[pc + 1], loopPc = code[pc + 2];
					a.aluRM(X64.CMP, 4, X64.R13, new M(X64.R14, posReg * 4));
					a.jcc(CC.E, failL);
					a.jmp(pcLbl[loopPc]);
					pc += 3;

				case RegexMatcher.RUN:
					var min = code[pc + 1], max = code[pc + 2], greedy = code[pc + 3] != 0, lut = luts[code[pc + 5]];
					var nextPc = pc + 6;
					var most = greedy ? max : min;
					movPtr(X64.RDX, lut);
					a.movRR(4, X64.R8, X64.R13); // R8 = k0
					if (most != 0) {
						if (most < 0) {
							a.movRR(4, X64.R9, X64.R12);
						} else {
							a.movRR(4, X64.R9, X64.R13);
							a.aluRI(X64.ADD, 4, X64.R9, most);
							a.aluRR(X64.CMP, 4, X64.R9, X64.R12);
							var noClamp = a.newLabel();
							a.jcc(CC.LE, noClamp);
							a.movRR(4, X64.R9, X64.R12);
							a.bind(noClamp);
						}
						var rLoop = a.newLabel(), rEnd = a.newLabel();
						a.bind(rLoop);
						a.aluRR(X64.CMP, 4, X64.R13, X64.R9);
						a.jcc(CC.GE, rEnd);
						a.movRR(4, X64.RCX, X64.R13);
						a.movzx8(X64.RAX, new M(X64.RBX, 0, X64.RCX, 1));
						a.movzx8(X64.RAX, new M(X64.RDX, 0, X64.RAX, 1));
						a.testRR(4, X64.RAX, X64.RAX);
						a.jcc(CC.E, rEnd);
						a.aluRI(X64.ADD, 4, X64.R13, 1);
						a.jmp(rLoop);
						a.bind(rEnd);
					}
					if (min > 0) {
						a.aluRI(X64.ADD, 4, X64.R8, min); // R8 = least = k0 + min
						a.aluRR(X64.CMP, 4, X64.R13, X64.R8);
						a.jcc(CC.L, failL);
					}
					if (greedy) {
						var skipPush = a.newLabel();
						a.aluRR(X64.CMP, 4, X64.R13, X64.R8);
						a.jcc(CC.E, skipPush);
						a.aluRM(X64.CMP, 8, X64.R15, new M(X64.RBP, locBtEnd));
						a.jcc(CC.AE, bailL);
						a.leaLabel(X64.R11, pcLbl[nextPc]);
						a.store(8, new M(X64.R15, 0), X64.R11);
						a.store(4, new M(X64.R15, 8), X64.R13);
						a.store(4, new M(X64.R15, 12), X64.R8);
						a.load(4, X64.R11, new M(X64.RBP, locLogTop));
						a.store(4, new M(X64.R15, 16), X64.R11);
						a.movImm32(X64.R11, 1);
						a.store(4, new M(X64.R15, 20), X64.R11);
						var hint = (nextPc < len && code[nextPc] == RegexMatcher.CHAR && code[nextPc + 1] >= 0 && code[nextPc + 1] < 256) ? code[nextPc + 1] : -1;
						movI64(X64.R11, (hint : I64));
						a.store(8, new M(X64.R15, 24), X64.R11);
						a.aluRI(X64.ADD, 8, X64.R15, BT_FRAME);
						a.bind(skipPush);
					} else if (max < 0 || min < max) {
						a.aluRM(X64.CMP, 8, X64.R15, new M(X64.RBP, locBtEnd));
						a.jcc(CC.AE, bailL);
						a.leaLabel(X64.R11, pcLbl[nextPc]);
						a.store(8, new M(X64.R15, 0), X64.R11);
						a.store(4, new M(X64.R15, 8), X64.R13);
						a.movImm32(X64.R11, max < 0 ? -1 : (max - min));
						a.store(4, new M(X64.R15, 12), X64.R11);
						a.load(4, X64.R11, new M(X64.RBP, locLogTop));
						a.store(4, new M(X64.R15, 16), X64.R11);
						a.movImm32(X64.R11, 2);
						a.store(4, new M(X64.R15, 20), X64.R11);
						a.store(8, new M(X64.R15, 24), X64.RDX);
						a.aluRI(X64.ADD, 8, X64.R15, BT_FRAME);
					}
					pc += 6;

				case _:
					return Ptr.nil();
			}
		}

		// ---- Shared backtrack handler ----
		var noMoreBtL = a.newLabel();
		a.bind(failL);
		a.aluRM(X64.CMP, 8, X64.R15, new M(X64.RBP, locBtBase));
		a.jcc(CC.E, noMoreBtL);
		a.load(4, X64.RAX, new M(X64.RBP, locSteps));
		a.aluRI(X64.ADD, 4, X64.RAX, 1);
		a.aluRI(X64.CMP, 4, X64.RAX, MAX_STEPS);
		a.jcc(CC.GE, bailL);
		a.store(4, new M(X64.RBP, locSteps), X64.RAX);
		a.aluRI(X64.SUB, 8, X64.R15, BT_FRAME);

		// Undo log
		a.load(4, X64.R8, new M(X64.R15, 16)); // savedLogTop
		a.load(4, X64.RCX, new M(X64.RBP, locLogTop)); // logTop
		a.load(8, X64.R9, new M(X64.RBP, locLogBase)); // logBase
		var undoLoop = a.newLabel(), undoDone = a.newLabel();
		a.bind(undoLoop);
		a.aluRR(X64.CMP, 4, X64.RCX, X64.R8);
		a.jcc(CC.LE, undoDone);
		a.aluRI(X64.SUB, 4, X64.RCX, 1);
		a.movRR(4, X64.RCX, X64.RCX);
		a.load(4, X64.R10, new M(X64.R9, 0, X64.RCX, 8)); // reg
		a.load(4, X64.R11, new M(X64.R9, 4, X64.RCX, 8)); // oldVal
		a.movRR(4, X64.R10, X64.R10);
		a.store(4, new M(X64.R14, 0, X64.R10, 4), X64.R11);
		a.jmp(undoLoop);
		a.bind(undoDone);
		a.store(4, new M(X64.RBP, locLogTop), X64.RCX);

		a.load(8, X64.RAX, new M(X64.R15, 0));  // resumeAddr
		a.load(4, X64.R13, new M(X64.R15, 8));  // k
		a.load(4, X64.RCX, new M(X64.R15, 20)); // kind
		var notChoice = a.newLabel(), isLazy = a.newLabel();
		a.testRR(4, X64.RCX, X64.RCX);
		a.jcc(CC.NE, notChoice);
		a.jmpR(X64.RAX);

		a.bind(notChoice);
		a.load(4, X64.R8, new M(X64.R15, 12));  // limit
		a.load(8, X64.RDX, new M(X64.R15, 24)); // extra
		a.aluRI(X64.CMP, 4, X64.RCX, 1);
		a.jcc(CC.NE, isLazy);

		// GREEDY backtrack
		a.aluRI(X64.SUB, 4, X64.R13, 1);
		var gSkipDone = a.newLabel(), gSkipLoop = a.newLabel();
		a.aluRI(X64.CMP, 8, X64.RDX, 0);
		a.jcc(CC.L, gSkipDone);
		a.bind(gSkipLoop);
		a.aluRR(X64.CMP, 4, X64.R13, X64.R8);
		a.jcc(CC.LE, gSkipDone);
		a.movRR(4, X64.RCX, X64.R13);
		a.movzx8(X64.R9, new M(X64.RBX, 0, X64.RCX, 1));
		a.aluRR(X64.CMP, 4, X64.R9, X64.RDX);
		a.jcc(CC.E, gSkipDone);
		a.aluRI(X64.SUB, 4, X64.R13, 1);
		a.jmp(gSkipLoop);
		a.bind(gSkipDone);
		var gPop = a.newLabel();
		a.aluRR(X64.CMP, 4, X64.R13, X64.R8);
		a.jcc(CC.LE, gPop);
		a.store(4, new M(X64.R15, 8), X64.R13);
		a.aluRI(X64.ADD, 8, X64.R15, BT_FRAME);
		a.bind(gPop);
		a.jmpR(X64.RAX);

		// LAZY backtrack
		a.bind(isLazy);
		a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
		a.jcc(CC.GE, failL);
		a.movRR(4, X64.RCX, X64.R13);
		a.movzx8(X64.R9, new M(X64.RBX, 0, X64.RCX, 1));
		a.movzx8(X64.R9, new M(X64.RDX, 0, X64.R9, 1));
		a.testRR(4, X64.R9, X64.R9);
		a.jcc(CC.E, failL);
		a.aluRI(X64.ADD, 4, X64.R13, 1);
		var lPop = a.newLabel(), lKeep = a.newLabel();
		a.aluRI(X64.CMP, 4, X64.R8, 1);
		a.jcc(CC.E, lPop);
		a.aluRI(X64.CMP, 4, X64.R8, 0);
		a.jcc(CC.LE, lKeep);
		a.aluRI(X64.SUB, 4, X64.R8, 1);
		a.store(4, new M(X64.R15, 12), X64.R8);
		a.bind(lKeep);
		a.store(4, new M(X64.R15, 8), X64.R13);
		a.aluRI(X64.ADD, 8, X64.R15, BT_FRAME);
		a.bind(lPop);
		a.jmpR(X64.RAX);

		a.bind(noMoreBtL);
		if (anchor != 1) {
			a.load(4, X64.RAX, new M(X64.RBP, locIsSticky));
			a.testRR(4, X64.RAX, X64.RAX);
			a.jcc(CC.NE, failRetL);
			a.load(4, X64.R13, new M(X64.R14, 0));
			a.aluRI(X64.ADD, 4, X64.R13, 1);
			a.aluRR(X64.CMP, 4, X64.R13, X64.R12);
			a.jcc(CC.LE, searchLoopL);
		}

		a.bind(failRetL);
		a.movImm32(X64.RAX, 0);
		a.jmp(epiL);

		a.bind(bailL);
		movI64(X64.RAX, (-1 : I64));

		a.bind(epiL);
		a.aluRI(X64.ADD, 8, X64.RSP, 56);
		if (win) { a.pop(X64.RSI); a.pop(X64.RDI); }
		a.pop(X64.R15);
		a.pop(X64.R14);
		a.pop(X64.R13);
		a.pop(X64.R12);
		a.pop(X64.RBX);
		a.pop(X64.RBP);
		a.ret();

		a.finish(0);
		a.patchLabelRefs();
		return JitMem.emitRawBytes(a.b.b, a.b.len);
	}

	static inline function opLen(op:Int):Int return switch op {
		case RegexMatcher.MATCH: 1;
		case RegexMatcher.RESET | RegexMatcher.WORD | RegexMatcher.PROGRESS: 3;
		case RegexMatcher.NEXT: 5;
		case RegexMatcher.LOOP | RegexMatcher.RUN: 6;
		case _: 2;
	}
}
