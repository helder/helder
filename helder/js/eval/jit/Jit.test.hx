package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.eval.Def;
import helder.js.eval.Eval;
import helder.js.eval.Op;
import helder.tools.test.Test;
#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import helder.js.eval.jit.JitMem.JitCallSafe;
import hxmc.I64;
import hxmc.unsafe.Callback;
import hxmc.unsafe.Ptr;
#end

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
@:hxmc.unsafe(gc)
private class JitGcCallbackFixture {
	public static var calls = 0;
	public static var retained:Array<String> = [];

	// Regular GC-allocating @:hxmc.callback (NOT @:hxmc.noGc): allocates Haxe objects
	// and forces a full GC collection while invoked from ARM64 JIT code via JitCallSafe.
	@:hxmc.callback public static function allocAndCollect(x:Float):Float {
		calls++;
		var tmp = [for (i in 0...32) 'jit-gc-${calls}-${i}'];
		if ((calls & 7) == 0) retained.push(tmp[0]);
		hxmc.NativeGc.collect(true);
		return x + 2.0;
	}

	public static function runSafeCallbackLoop():{ok:Bool, result:Float} {
		// Assemble JIT function:
		//   int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers)
		// Loops 50 times, calling helpers[0](acc) where helpers[0] is a GC-allocating @:hxmc.callback
		// that calls hxmc.NativeGc.collect(true) on every single call!
		var entry:Ptr = Ptr.nil();
		if (JitMem.isX64()) {
			var a = new X64();
			var win = hxmc.Platform.os() == 2;
			var stackSub = win ? 56 : 24;
			var accOff = win ? 32 : 0;
			a.push(X64.RBX);
			a.push(X64.RBP);
			a.push(X64.R12);
			a.push(X64.R13);
			a.push(X64.R14);
			a.push(X64.R15);
			a.subImm(X64.RSP, stackSub);

			if (win) {
				a.movRR(X64.R12, X64.RDX); // stack
				a.movLoad64(X64.RBP, X64.RSP, stackSub + 88); // helpers
			} else {
				a.movRR(X64.R12, X64.RSI); // stack
				a.movRR(X64.RBP, X64.R8);  // helpers
			}
			a.movImm32(X64.R15, 50); // loop counter = 50
			a.xorpd(X64.XMM0, X64.XMM0);
			a.movsdStore(X64.RSP, accOff, X64.XMM0); // acc = 0.0

			var loopLbl = a.newLabel();
			a.bind(loopLbl);
			a.movsdLoad(X64.XMM0, X64.RSP, accOff);
			a.movLoad64(X64.RAX, X64.RBP, 0);
			a.callReg(X64.RAX);
			a.movsdStore(X64.RSP, accOff, X64.XMM0);
			a.subImm(X64.R15, 1);
			a.test32RR(X64.R15, X64.R15);
			a.jcc(X64.CC_NE, loopLbl);

			a.movsdLoad(X64.XMM0, X64.RSP, accOff);
			a.movsdStore(X64.R12, 0, X64.XMM0);
			a.movImm32(X64.RAX, 0);

			a.addImm(X64.RSP, stackSub);
			a.pop(X64.R15);
			a.pop(X64.R14);
			a.pop(X64.R13);
			a.pop(X64.R12);
			a.pop(X64.RBP);
			a.pop(X64.RBX);
			a.ret();

			var bytes = a.finish();
			if (bytes == null) return {ok: false, result: 0.0};
			entry = JitMem.emitBytes(bytes);
		} else {
			var a = new Arm64();
			a.stpPre(Arm64.X29, Arm64.X30, -80);
			a.stpOff(Arm64.X19, Arm64.X20, 16);
			a.stpOff(Arm64.X21, Arm64.X22, 32);
			a.stpOff(Arm64.X23, Arm64.X24, 48);
			a.stpDOff(Arm64.D8, Arm64.D9, 64);

			a.movX(Arm64.X20, Arm64.X1); // stack
			a.movX(Arm64.X24, Arm64.X4); // helpers
			a.movzX(Arm64.X23, 50);      // loop counter = 50
			a.fmovZero(Arm64.D8);        // acc = 0.0

			var loopLbl = a.newLabel();
			a.bind(loopLbl);
			a.fmovD(Arm64.D0, Arm64.D8);
			a.ldrX(Arm64.X9, Arm64.X24, 0);
			a.blr(Arm64.X9);
			a.fmovD(Arm64.D8, Arm64.D0);
			a.subXImm(Arm64.X23, Arm64.X23, 1);
			a.cbnzW(Arm64.X23, loopLbl);

			a.strD(Arm64.D8, Arm64.X20, 0);
			a.movzX(Arm64.X0, 0);

			a.ldpDOff(Arm64.D8, Arm64.D9, 64);
			a.ldpOff(Arm64.X23, Arm64.X24, 48);
			a.ldpOff(Arm64.X21, Arm64.X22, 32);
			a.ldpOff(Arm64.X19, Arm64.X20, 16);
			a.ldpPost(Arm64.X29, Arm64.X30, 80);
			a.ret();

			var words = a.finish();
			if (words == null) return {ok: false, result: 0.0};
			entry = JitMem.emitWords(words);
		}
		if (entry.isNull()) return {ok: false, result: 0.0};

		var stackBuf = JitMem.allocOffHeap(8);
		var helperBuf = JitMem.allocOffHeap(8);
		var helperPtrs:Ptr<Ptr> = helperBuf.raw();
		helperPtrs[0] = Callback.addr(allocAndCollect);

		var status:I64 = JitCallSafe.call5(entry, Ptr.nil(), stackBuf, Ptr.nil(), Ptr.nil(), helperBuf);
		var stackF:Ptr<Float> = stackBuf.raw();
		var result = stackF[0];

		JitMem.freeOffHeap(stackBuf);
		JitMem.freeOffHeap(helperBuf);
		return {ok: status == (0 : I64), result: result};
	}
}
#end

// Differential & safety tests for the ARM64 Baseline JIT:
// verifies that JIT-compiled functions produce bit-for-bit identical results to
// the interpreter across IEEE-754 edge cases, NaN comparisons, bitwise ToInt32,
// loops, pow, stack ops, control flow, and clean deoptimization on non-numeric
// arguments or overflows.
function tests() {
	describe("JS Baseline JIT", () -> {
		Jit.enableTier1A = true;
		test("differential: arithmetic, loops, pow, switch, control flow, NaN, -0, Infinity, bitwise, and deopt match interpreter", () -> {
			Eval.install();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;

			function runSuite(jitOn:Bool):String {
				Jit.enabled = jitOn;
				Jit.threshold = 4;
				return Std.string(Eval.script("
					(function() {
						function sum(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += i;
							return s;
						}
						function arith(a, b) {
							let x = (a + b) * (a - b);
							return -x / 2 + 1;
						}
						function bitops(a, b) {
							let x = (a & b) | (a ^ b);
							let y = (~x) << 2;
							return (y >> 1) + (x >>> 3);
						}
						function cmp(a, b) {
							let r = 0;
							if (a < b) r += 1;
							if (a <= b) r += 2;
							if (a > b) r += 4;
							if (a >= b) r += 8;
							if (a == b) r += 16;
							if (a != b) r += 32;
							return r;
						}
						function undefRet(a) {
							let x = a + 1;
							if (x > 10) return x;
						}
						function modFn(a, b) {
							return a % b;
						}
						function nested(n, m) {
							let s = 0;
							for (let i = 0; i < n; i++) {
								for (let j = 0; j < m; j++) {
									s += i * 3 + j;
								}
							}
							return s;
						}
						function manyLocals(a, b) {
							let l0 = a + 1, l1 = b + 2, l2 = l0 + l1, l3 = l2 * 2;
							let l4 = l3 - a, l5 = l4 + b, l6 = l5 * 3, l7 = l6 - l1;
							let l8 = l7 + l0, l9 = l8 - l2, l10 = l9 + l3;
							let s = 0;
							for (let i = 0; i < 10; i++) {
								s += l0 + l1 + l2 + l3 + l4 + l5 + l6 + l7 + l8 + l9 + l10 + i;
							}
							return s;
						}
						function truthyLoop(n) {
							let s = 0;
							while (n) {
								s += n;
								n--;
							}
							return s;
						}
						function truthyCheck(x) {
							if (x) return 1;
							return 0;
						}
						function strictCmp(a, b) {
							let r = 0;
							if (a === b) r += 1;
							if (a !== b) r += 2;
							return r;
						}
						function isEven(n) {
							return n % 2 === 0;
						}
						function optArgs(a, b) {
							if (a > 0) return a * 2;
							return b + 1;
						}
						function powFn(a, b) {
							return a ** b;
						}
						function gcd(a, b) {
							while (b !== 0) {
								let t = b;
								b = a % b;
								a = t;
							}
							return a;
						}
						function countPrimes(limit) {
							let count = 0;
							for (let n = 2; n <= limit; n++) {
								let prime = 1;
								for (let d = 2; d * d <= n; d++) {
									if (n % d === 0) {
										prime = 0;
										break;
									}
								}
								if (prime) count++;
							}
							return count;
						}
						function mandelbrot(cr, ci, maxIter) {
							let zr = 0, zi = 0, iter = 0;
							while (iter < maxIter) {
								let zr2 = zr * zr, zi2 = zi * zi;
								if (zr2 + zi2 > 4) break;
								zi = 2 * zr * zi + ci;
								zr = zr2 - zi2 + cr;
								iter++;
							}
							return iter;
						}
						function collatz(n) {
							let steps = 0;
							while (n > 1) {
								n = (n % 2 === 0) ? (n / 2) : (3 * n + 1);
								steps++;
							}
							return steps;
						}
						function poly(x) {
							return 3 * (x ** 3) - 2 * (x ** 2) + 5 * x - 7;
						}
						function switchNum(k) {
							switch (k) {
								case 0: return 10;
								case 1: return 20;
								case 2:
								case 3: return 35;
								default: return k * 100;
							}
						}
						function whileTrueBreak(n) {
							let i = 0, s = 0;
							while (true) {
								i++;
								if (i > n) break;
								if (i % 3 === 0) continue;
								s += i;
							}
							return s;
						}
						function lnotAndNullish(x, y) {
							let r = 0;
							if (!x) r += 1;
							if (!!x) r += 2;
							if (!(x < y)) r += 4;
							if (x == null) r += 8;
							if (x != null) r += 16;
							if (x === undefined) r += 32;
							if (x === null) r += 64;
							return r;
						}
						function retNot(x) {
							return !x;
						}
						function retTrue(x) {
							return x > 0 ? true : false;
						}
						// Warm up past JIT threshold
						for (let k = 0; k < 10; k++) {
							sum(10);
							arith(3, 4);
							bitops(1234, 567);
							cmp(1, 2);
							undefRet(5);
							modFn(17, 5);
							nested(4, 4);
							manyLocals(1, 2);
							truthyLoop(5);
							truthyCheck(1);
							strictCmp(1, 2);
							isEven(4);
							optArgs(3, 4);
							powFn(2, 3);
							gcd(48, 18);
							countPrimes(30);
							mandelbrot(-0.5, 0.25, 20);
							collatz(7);
							poly(2);
							switchNum(k % 5);
							whileTrueBreak(10);
							lnotAndNullish(1, 2);
							retNot(1);
							retTrue(1);
						}
						let out = [];
						out.push(sum(1000));
						out.push(sum(0));
						out.push(arith(10, 3));
						out.push(arith(NaN, 1));
						out.push(arith(Infinity, 1));
						out.push(1 / arith(0, 0));
						out.push(bitops(0x12345, -77));
						// ToInt32 overflow (> 2^31) and NaN must deopt cleanly and match JS spec!
						out.push(bitops(3000000000, 255));
						out.push(bitops(NaN, 5));
						out.push(bitops(Infinity, 7));
						// NaN comparisons must follow IEEE-754 / JS semantics
						out.push(cmp(NaN, 1));
						out.push(cmp(1, NaN));
						out.push(cmp(NaN, NaN));
						out.push(cmp(5, 5));
						out.push(cmp(3, 5));
						out.push(cmp(5, 3));
						out.push(strictCmp(0, -0));
						out.push(strictCmp(NaN, NaN));
						out.push(strictCmp(5, 5));
						out.push(strictCmp(5, 6));
						// Mod (integers, negatives, -0, floats, 0/NaN/Infinity/huge deopts)
						out.push(modFn(17, 5));
						out.push(modFn(-7, 3));
						out.push(modFn(7, -3));
						out.push(modFn(-7, -3));
						out.push(1 / modFn(-6, 3));
						out.push(1 / modFn(6, -3));
						out.push(1 / modFn(-0, 3));
						out.push(modFn(5.5, 2.0));
						out.push(modFn(0.3, 0.1));
						out.push(modFn(100.0, 0.3));
						out.push(modFn(10, 0));
						out.push(modFn(0, 0));
						out.push(modFn(NaN, 3));
						out.push(modFn(3, NaN));
						out.push(modFn(Infinity, 3));
						out.push(modFn(3, Infinity));
						out.push(modFn(1e20, 3));
						// Nested loops & >8 locals (register-allocated + spilled)
						out.push(nested(20, 15));
						out.push(manyLocals(3, 7));
						// if_false / if_true on numeric truthiness (0, -0, NaN, non-zero)
						out.push(truthyLoop(10));
						out.push(truthyCheck(0));
						out.push(truthyCheck(-0));
						out.push(truthyCheck(NaN));
						out.push(truthyCheck(42));
						out.push(truthyCheck(-0.5));
						// Boolean-returning function must return JS Bool, never 1.0/0.0
						out.push(typeof isEven(4) + ':' + isEven(4) + ':' + isEven(3));
						// Missing optional arguments must match JS semantics
						out.push(optArgs(5));
						out.push(optArgs(-1));
						out.push(optArgs(-1, 7));
						// Undefined return + non-numeric argument deopt
						out.push(String(undefRet(5)));
						out.push(String(undefRet(20)));
						out.push(arith('10', '3'));
						// Exponentiation (**) including IEEE-754 / JS edge cases
						out.push(powFn(2, 10));
						out.push(powFn(3, 0));
						out.push(powFn(NaN, 0));
						out.push(powFn(Infinity, 0));
						out.push(powFn(0, 0));
						out.push(powFn(-1, Infinity));
						out.push(powFn(1, -Infinity));
						out.push(powFn(-2, 3));
						out.push(powFn(-2, 0.5));
						out.push(1 / powFn(-0, -1));
						out.push(powFn(2, -3));
						out.push(powFn(9, 0.5));
						// Numeric kernels: GCD, primes, Mandelbrot, Collatz, polynomial
						out.push(gcd(1071, 462));
						out.push(gcd(1000000007, 999999937));
						out.push(countPrimes(200));
						out.push(mandelbrot(-0.75, 0.1, 100));
						out.push(mandelbrot(0.5, 0.5, 100));
						out.push(collatz(27));
						out.push(poly(3.5));
						// Control flow: switch, while(true)+break/continue, lnot, nullish
						out.push(switchNum(0) + ',' + switchNum(1) + ',' + switchNum(2) + ',' + switchNum(3) + ',' + switchNum(9));
						out.push(whileTrueBreak(20));
						out.push(lnotAndNullish(0, 5));
						out.push(lnotAndNullish(-0, 5));
						out.push(lnotAndNullish(NaN, 5));
						out.push(lnotAndNullish(10, 5));
						out.push(lnotAndNullish(3, 5));
						out.push(lnotAndNullish(null, 5));
						out.push(lnotAndNullish(undefined, 5));
						// Boolean-returning functions must never return numbers
						out.push(typeof retNot(0) + ':' + retNot(0) + ':' + retNot(5));
						out.push(typeof retTrue(1) + ':' + retTrue(1) + ':' + retTrue(-1));
						return out.join('|');
					})()
				"));
			}

			try {
				var interpRes = runSuite(false);
				// (Tier 1A's, or MirJit's where it runs alone (x86-64))
				var beforeTier1A = Jit.compiledCount, beforeCompiled = Jit.compiledCount + MirJit.compiledCount;
				var jitRes = runSuite(true);
				MirTier.landAll();
				equals(jitRes, interpRes);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
				if (JitMem.isAvailable()) {
					equals(Jit.compiledCount + MirJit.compiledCount > beforeCompiled, true);
					// (Tier 1A's int32 guesses: overflow/NaN bitwise must have triggered clean deopt; MirJit's are doubles)
					if (Jit.compiledCount > beforeTier1A) equals(Jit.bailoutCount > 0, true);
				}
				#end
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			equals(true, true);
		});

		test("stack permutations (nip, nip1, dup1, dup2, rot3l, rot3r) & tryRunArgs", () -> {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
			if (!JitMem.isAvailable()) return;
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			try {
				Jit.enabled = true;
				Jit.threshold = 1;

				function makeCode(argCount:Int, numConsts:Array<Float>, bc:Array<Int>):Code {
					var c = new Code();
					c.argCount = argCount;
					c.localCount = argCount;
					c.maxStack = 16;
					c.numConsts = Vector.fromArrayCopy(numConsts);
					c.code = Vector.fromArrayCopy(bc);
					return c;
				}

				// nip: [a, b] -> [b] => returns b (20)
				var cNip = makeCode(2, [], [Op.get_loc, 0, Op.get_loc, 1, Op.nip, Op.return_]);
				equals(Jit.tryRunArgs(cNip, [10.0, 20.0]), true);
				equals(Jit.outUndef, false);
				equals(Jit.outNum, 20.0);

				// nip1: [a, b, c] -> [b, c] -> sub => b - c (20 - 7 = 13)
				var cNip1 = makeCode(3, [], [Op.get_loc, 0, Op.get_loc, 1, Op.get_loc, 2, Op.nip1, Op.sub, Op.return_]);
				equals(Jit.tryRunArgs(cNip1, [100.0, 20.0, 7.0]), true);
				equals(Jit.outNum, 13.0);

				// dup1: [a, b] -> [a, a, b] -> sub -> add => a + (a - b) = 10 + (10 - 3) = 17
				var cDup1 = makeCode(2, [], [Op.get_loc, 0, Op.get_loc, 1, Op.dup1, Op.sub, Op.add, Op.return_]);
				equals(Jit.tryRunArgs(cDup1, [10.0, 3.0]), true);
				equals(Jit.outNum, 17.0);

				// dup2: [a, b] -> [a, b, a, b] -> sub -> mul -> add => a + b * (a - b) = 10 + 3 * 7 = 31
				var cDup2 = makeCode(2, [], [Op.get_loc, 0, Op.get_loc, 1, Op.dup2, Op.sub, Op.mul, Op.add, Op.return_]);
				equals(Jit.tryRunArgs(cDup2, [10.0, 3.0]), true);
				equals(Jit.outNum, 31.0);

				// rot3l: [x, a, b] -> [a, b, x] -> sub -> mul => a * (b - x) = 5 * (9 - 2) = 35
				var cRot3l = makeCode(3, [], [Op.get_loc, 0, Op.get_loc, 1, Op.get_loc, 2, Op.rot3l, Op.sub, Op.mul, Op.return_]);
				equals(Jit.tryRunArgs(cRot3l, [2.0, 5.0, 9.0]), true);
				equals(Jit.outNum, 35.0);

				// rot3r: [a, b, x] -> [x, a, b] -> sub -> mul => x * (a - b) = 9 * (2 - 5) = -27
				var cRot3r = makeCode(3, [], [Op.get_loc, 0, Op.get_loc, 1, Op.get_loc, 2, Op.rot3r, Op.sub, Op.mul, Op.return_]);
				equals(Jit.tryRunArgs(cRot3r, [2.0, 5.0, 9.0]), true);
				equals(Jit.outNum, -27.0);

				// tryRunArgs must reject non-numeric args cleanly and bail on missing required arg
				equals(Jit.tryRunArgs(cNip, ["str", 20.0]), false);
				equals(Jit.tryRunArgs(cNip, [10.0]), false);
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			#end
		});

		test("GC-safe @:hxmc.callback via JitCallSafe survives forced NativeGc.collect", () -> {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
			if (!JitMem.isAvailable()) return;
			JitGcCallbackFixture.calls = 0;
			JitGcCallbackFixture.retained = [];
			var anchor = [for (i in 0...64) 'anchor-${i}'];

			var res = JitGcCallbackFixture.runSafeCallbackLoop();

			equals(res.ok, true);
			equals(res.result, 100.0);
			equals(JitGcCallbackFixture.calls, 50);
			equals(JitGcCallbackFixture.retained.length, 6);
			equals(anchor[0], "anchor-0");
			equals(anchor[63], "anchor-63");
			#end
		});

		test("hot loop speedup vs interpreter", () -> {
			Eval.install();
			Builtins.installDate();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			try {
				var script = "
					(function() {
						function hotSum(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += i;
							return s;
						}
						function countPrimes(limit) {
							let count = 0;
							for (let n = 2; n <= limit; n++) {
								let prime = 1;
								for (let d = 2; d * d <= n; d++) {
									if (n % d === 0) { prime = 0; break; }
								}
								if (prime) count++;
							}
							return count;
						}
						function mandelbrotSum(size, maxIter) {
							let total = 0;
							for (let py = 0; py < size; py++) {
								let ci = (py / size) * 2.4 - 1.2;
								for (let px = 0; px < size; px++) {
									let cr = (px / size) * 3.0 - 2.0;
									let zr = 0, zi = 0, iter = 0;
									while (iter < maxIter) {
										let zr2 = zr * zr, zi2 = zi * zi;
										if (zr2 + zi2 > 4) break;
										zi = 2 * zr * zi + ci;
										zr = zr2 - zi2 + cr;
										iter++;
									}
									total += iter;
								}
							}
							return total;
						}
						function gcdSum(n) {
							let s = 0;
							for (let i = 1; i <= n; i++) {
								let a = i * 7919, b = 104729;
								while (b !== 0) {
									let t = b;
									b = a % b;
									a = t;
								}
								s += a;
							}
							return s;
						}
						for (let k = 0; k < 20; k++) {
							hotSum(10);
							countPrimes(20);
							mandelbrotSum(4, 10);
							gcdSum(10);
						}
						const t0 = Date.now();
						const r0 = hotSum(5000000);
						const d0 = Date.now() - t0;

						const t1 = Date.now();
						const r1 = countPrimes(50000);
						const d1 = Date.now() - t1;

						const t2 = Date.now();
						const r2 = mandelbrotSum(160, 100);
						const d2 = Date.now() - t2;

						const t3 = Date.now();
						const r3 = gcdSum(100000);
						const d3 = Date.now() - t3;

						return [r0, d0, r1, d1, r2, d2, r3, d3].join('|');
					})()
				";
				Jit.enabled = false;
				var rInterp:String = Std.string(Eval.script(script));

				Jit.enabled = true;
				Jit.threshold = 16;
				var rJit:String = Std.string(Eval.script(script));

				var pI = rInterp.split("|"), pJ = rJit.split("|");
				equals(pJ[0], pI[0]);
				equals(pJ[0], "12499997500000");
				equals(pJ[2], pI[2]);
				equals(pJ[2], "5133");
				equals(pJ[4], pI[4]);
				equals(pJ[6], pI[6]);
				Sys.println('  [JIT bench] hotSum(5M): interp=${pI[1]}ms, jit=${pJ[1]}ms | primes(50k): interp=${pI[3]}ms, jit=${pJ[3]}ms | mandelbrot(160x160): interp=${pI[5]}ms, jit=${pJ[5]}ms | gcd(100k): interp=${pI[7]}ms, jit=${pJ[7]}ms (avail=${JitMem.isAvailable()}, compiled=${Jit.compiledCount}, bytes=${JitMem.bytesUsed})');
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			equals(true, true);
		});

		test("Tier 1A Phase 5: direct native self-recursion (fib) & helper call loops with callee-rebind guard", () -> {
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			try {
				var script = "
					(function() {
						function fib(n) {
							if (n <= 1) return n;
							return fib(n - 1) + fib(n - 2);
						}
						function add1(x) {
							return x + 1;
						}
						function callLoop(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s = add1(s);
							return s;
						}
						// Warm up both functions past JIT threshold
						for (let i = 0; i < 6; i++) {
							fib(6);
							callLoop(5);
						}
						const t0 = Date.now();
						const f28 = fib(28);
						const d0 = Date.now() - t0;

						const t1 = Date.now();
						const c200 = callLoop(200000);
						const d1 = Date.now() - t1;

						// Deep recursion > MAX_NATIVE_DEPTH (96) must bail out cleanly to interpreter
						function countDown(n) {
							if (n <= 0) return 0;
							return 1 + countDown(n - 1);
						}
						for (let i = 0; i < 6; i++) countDown(10);
						const deep = countDown(150);

						// Rebinding a callee closure variable must invalidate the native call guard
						let helper = function(x) { return x * 2; };
						function useHelper(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += helper(i);
							return s;
						}
						for (let i = 0; i < 6; i++) useHelper(5);
						const beforeRebind = useHelper(10);
						helper = function(x) { return x * 3; };
						const afterRebind = useHelper(10);

						return [f28, d0, c200, d1, deep, beforeRebind, afterRebind].join('|');
					})()
				";
				Jit.enabled = false;
				var rInterp = Std.string(Eval.script(script));

				Jit.enabled = true;
				Jit.threshold = 4;
				var rJit = Std.string(Eval.script(script));

				var pI = rInterp.split("|"), pJ = rJit.split("|");
				equals(pJ[0], pI[0]); // fib(28) == 317811
				equals(pJ[2], pI[2]); // callLoop(200000) == 200000
				equals(pJ[4], pI[4]); // countDown(150) == 150
				equals(pJ[5], pI[5]); // beforeRebind == 90
				equals(pJ[6], pI[6]); // afterRebind == 135
				Sys.println('  [Phase 5 bench] fib(28): interp=${pI[1]}ms, jit=${pJ[1]}ms | callLoop(200k): interp=${pI[3]}ms, jit=${pJ[3]}ms');
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			equals(true, true);
		});

		test("OSR Tier 1A: single-invocation numeric loops, nested loops, break/continue, clean deopt, try/catch, and bailout rollback", () -> {
			Eval.install();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			var prevOsrThreshold = Jit.osrThreshold;

			function runOsr1A(jitOn:Bool):String {
				Jit.enabled = jitOn;
				// High function-entry threshold so ONLY OSR can compile/enter these single-call functions
				Jit.threshold = 10000;
				Jit.osrThreshold = 32;
				return Std.string(Eval.script("
					(function() {
						let out = [];
						// 1. Single-invocation tight numeric accumulation (never called twice)
						function singleSum(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += i;
							return s;
						}
						out.push(singleSum(5000));

						// 2. Single-invocation nested loop
						function singleNested(a, b) {
							let s = 0;
							for (let i = 0; i < a; i++) {
								for (let j = 0; j < b; j++) {
									s += i * 3 + j;
								}
							}
							return s;
						}
						out.push(singleNested(60, 50));

						// 3. Single-invocation break / continue
						function singleBreakCont(n) {
							let i = 0, s = 0;
							while (true) {
								i++;
								if (i > n) break;
								if (i % 3 === 0) continue;
								s += i;
							}
							return s;
						}
						out.push(singleBreakCont(1000));

						// 4. Object setup before loop + pure numeric loop + object read after loop (clean deopt)
						function setupAndDeopt(n) {
							let cfg = { mult: 3, bias: 7 };
							let s = 0;
							for (let i = 0; i < n; i++) s += i;
							return s * cfg.mult + cfg.bias;
						}
						out.push(setupAndDeopt(2000));

						// 5. try/catch around OSR loop with exception thrown mid-loop (CatchMark + clean deopt)
						function tryCatchOsr(n) {
							let s = 0;
							try {
								for (let i = 0; i < n; i++) {
									if (i === 500) throw new Error('osr-boom');
									s += i;
								}
							} catch (e) {
								return s + ':' + e.message;
							}
							return 'no-throw';
						}
						out.push(tryCatchOsr(2000));

						// 6. Speculative bailout mid-loop (ToInt32 overflow > 2^31) -> atomic rollback to interpreter
						function bailoutMidLoop(n) {
							let s = 0;
							let x = 2147483500;
							for (let i = 0; i < n; i++) {
								x += 1;
								s += (x | 0);
							}
							return s;
						}
						out.push(bailoutMidLoop(300));

						// 7. In-place callee frame (f != root) returning via OSR
						function outerCaller() {
							function innerCallee(n) {
								let s = 0;
								for (let i = 0; i < n; i++) s += i * 2;
								return s;
							}
							return innerCallee(1000) + 42;
						}
						out.push(outerCaller());

						return out.join('|');
					})()
				"));
			}

			try {
				var interpRes = runOsr1A(false);
				var beforeComp = Jit.osrCompiledCount;
				var beforeEntries = Jit.osrEntryCount;
				var jitRes = runOsr1A(true);
				equals(jitRes, interpRes);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
				if (JitMem.isAvailable()) {
					equals(Jit.osrCompiledCount > beforeComp, true);
					equals(Jit.osrEntryCount > beforeEntries, true);
				}
				#end
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				Jit.osrThreshold = prevOsrThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			Jit.osrThreshold = prevOsrThreshold;
		});

		test("OSR speedup on single-invocation 200k-iteration loop", () -> {
			Eval.install();
			Builtins.installDate();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			var prevOsrThreshold = Jit.osrThreshold;
			try {
				var script = "
					(function() {
						function singleHot200k(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += (i * 3 + 1) % 97;
							return s;
						}
						function singleHot2M(n) {
							let s = 0;
							for (let i = 0; i < n; i++) s += i;
							return s;
						}
						const t0 = Date.now();
						const r0 = singleHot200k(200000);
						const d0 = Date.now() - t0;

						const t1 = Date.now();
						const r1 = singleHot2M(2000000);
						const d1 = Date.now() - t1;
						return [r0, d0, r1, d1].join('|');
					})()
				";
				Jit.enabled = false;
				var rInterp = Std.string(Eval.script(script));

				var beforeEntries = Jit.osrEntryCount;
				Jit.enabled = true;
				Jit.threshold = 10000;
				Jit.osrThreshold = 64;
				var rOsr = Std.string(Eval.script(script));

				var pI = rInterp.split("|"), pO = rOsr.split("|");
				equals(pO[0], pI[0]);
				equals(pO[2], pI[2]);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
				if (JitMem.isAvailable()) {
					equals(Jit.osrEntryCount >= beforeEntries + 2, true);
				}
				#end
				Sys.println('  [OSR bench] singleHot200k: interp=${pI[1]}ms, osr=${pO[1]}ms | singleHot2M: interp=${pI[3]}ms, osr=${pO[3]}ms (osrCompiled=${Jit.osrCompiledCount}, osrEntries=${Jit.osrEntryCount})');
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				Jit.osrThreshold = prevOsrThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			Jit.osrThreshold = prevOsrThreshold;
		});

		test("Tier 1A numeric closure upvalues & OSR TypedArray loops match interpreter", () -> {
			Eval.install();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			var prevOsr = Jit.osrThreshold;

			var script = "
				(function() {
					// 1. Shared mutable numeric upvalues + non-numeric bailout + TDZ
					let seed = 1234567;
					function nextRand() {
						seed = ((seed + 0x7ed55d16) + (seed << 12)) & 0xffffffff;
						seed = ((seed ^ 0xc761c23c) ^ (seed >>> 19)) & 0xffffffff;
						return (seed >>> 0);
					}
					let acc = 0;
					const add = (x) => { acc += x; return acc; };
					for (let i = 0; i < 60; i++) add(nextRand() & 1023);
					// Non-numeric upvalue bailout must preserve exact JS semantics
					let dyn = 10;
					const bump = (k) => { dyn = dyn + k; return dyn; };
					let bSum = 0;
					for (let i = 0; i < 40; i++) bSum += bump(i);
					dyn = 'hi';
					const strRes = bump('!');

					// 2. OSR TypedArray loops: Uint32Array, Int32Array, Uint8Array, Float32Array, Float64Array + OOB deopt
					const u32 = new Uint32Array(64);
					const i32 = new Int32Array(64);
					const u8 = new Uint8Array(64);
					const f32 = new Float32Array(64);
					const f64 = new Float64Array(64);
					for (let round = 0; round < 10; round++) {
						for (let i = 0; i < 64; i++) {
							u32[i] = ((round * 64 + i) * 2654435761) >>> 0;
							i32[i] = (u32[i] | 0) - 1000;
							u8[i] = (u32[i] >>> 24) & 255;
							f32[i] = (i - 32) * 0.25;
							f64[i] = (i + round) * 1.125;
						}
					}
					let taSum = 0;
					for (let i = 0; i < 64; i++) {
						taSum = (taSum + (u32[i] ^ (i32[i] >>> 1)) + u8[i]) >>> 0;
					}
					// Clean OOB deopt after writes: writes 0..63 must NOT be lost or doubled!
					const oob = new Uint32Array(64);
					let oobWrites = 0;
					for (let i = 0; i <= 65; i++) {
						oob[i] = (i * 7 + 1) >>> 0;
						oobWrites++;
					}
					let oobSum = 0;
					for (let i = 0; i < 64; i++) oobSum += oob[i];

					return [acc, bSum, strRes, taSum, Math.round((f32[17] + f64[17]) * 1000), oobWrites, oobSum].join('|');
				})()
			";

			helder.js.TypedArrays.install();
			try {
				Jit.enabled = false;
				var expected = Std.string(Eval.script(script));

				var beforeComp = Jit.compiledCount;
				var beforeOsr = Jit.osrCompiledCount;
				Jit.enabled = true;
				Jit.threshold = 8;
				Jit.osrThreshold = 16;
				var actual = Std.string(Eval.script(script));

				equals(actual, expected);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (JitMem.isAvailable() && JitMem.isArm64()) {
					equals(Jit.compiledCount > beforeComp, true);
					equals(Jit.osrCompiledCount > beforeOsr, true);
				}
				#end
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				Jit.osrThreshold = prevOsr;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			Jit.osrThreshold = prevOsr;
		});

		test("a function of captured numbers called by a compiled one", () -> {
			var script = "(function() {
				let k = 3, b = 1
				const scale = x => b + x * k
				const both = x => scale(x) + scale(x + 1)
				let sum = 0
				for (let i = 0; i < 200; i++) {
					k = i % 5
					sum += both(i)
				}
				return sum
			})()";
			var enabled = Jit.enabled;
			Jit.enabled = false;
			var expected = Std.string(Eval.script(script));
			Jit.enabled = enabled;
			equals(Std.string(Eval.script(script)), expected);
		});

		test("SlotsJit differential parity: objects, overflow, poly ICs, proto methods, direct calls, OSR, TypedArrays, class ctors, exceptions", () -> {
			Eval.install();
			helder.js.TypedArrays.install();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			var prevSlotsThreshold = SlotsJit.threshold;
			var prevOsr = Jit.osrThreshold;
			var script = "
				(function() {
					const GLOBAL_BIAS = 17;
					class Box {
						constructor(a, b, c, d, e, f) {
							this.a = a; this.b = b; this.c = c;
							this.d = d; this.e = e; this.f = f;
						}
						sum() { return this.a + this.b + this.c + this.d + this.e + this.f; }
						bump(dx) {
							this.a = this.a + dx;
							this.e = this.e + 0.5;
							this.f = (this.f + 1) % 7;
							return this.sum();
						}
					}
					function polyReadWrite(o, v) {
						let r = o.x + (o.y === undefined ? 0 : o.y);
						o.x = v;
						return r + o.x;
					}
					function nestedCall(n, box) {
						if (n <= 0) return box.sum() + GLOBAL_BIAS;
						return nestedCall(n - 1, box) + (n % 3);
					}
					function checkBool(a, b) {
						let ok = a !== b;
						return ok && !(!a) ? 1 : 0;
					}
					function maybeThrow(depth) {
						if (depth <= 0) throw new RangeError('sj-boom');
						return maybeThrow(depth - 1) + 1;
					}
					// Single-call OSR loop with objects, TypedArrays, Uint32 bitwise, and -0.0
					let bx = new Box(1, 2, 3, 4, 5.25, 6);
					let u32 = new Uint32Array(16);
					let f64 = new Float64Array(16);
					let objs = [];
					let total = 0;
					for (let i = 0; i < 80; i++) {
						total += bx.bump(i & 3);
						let s1 = { x: i, y: 2 };
						let s2 = { z: 9, x: i + 1, y: 3 };
						let s3 = { w: 1, z: 2, x: i + 2 };
						total += polyReadWrite(s1, i * 0.5) + polyReadWrite(s2, -0.0) + polyReadWrite(s3, i);
						u32[i & 15] = ((i * 2654435761) ^ 0xbb67ae85) >>> 0;
						f64[i & 15] = i * 1.125;
						objs[i & 7] = s1;
						total += checkBool(i, 50);
					}
					let negZeroOk = Object.is((function(o) { o.x = -0.0; return o.x; })({ x: 1 }), -0.0);
					let ctorErr = '';
					try { Box(1, 2, 3, 4, 5, 6); } catch (e) { ctorErr = e.name; }
					let throwErr = '';
					try { maybeThrow(8); } catch (e) { throwErr = e.name + ':' + e.message; }
					let u32Sum = 0;
					for (let i = 0; i < 16; i++) u32Sum = (u32Sum + u32[i]) >>> 0;
					return [
						Math.round(total * 100),
						Math.round(nestedCall(10, bx) * 100),
						u32Sum,
						Math.round(f64[11] * 1000),
						objs[3].x,
						negZeroOk,
						ctorErr,
						throwErr
					].join('|');
				})()
			";
			try {
				Jit.enabled = false;
				var expected = Std.string(Eval.script(script));

				Jit.enabled = true;
				Jit.threshold = 4;
				SlotsJit.threshold = 6;
				Jit.osrThreshold = 16;
				var beforeSj = SlotsJit.compiledCount;
				var actual = Std.string(Eval.script(script));

				equals(actual, expected);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (JitMem.isAvailable() && JitMem.isArm64()) {
					equals(SlotsJit.compiledCount > beforeSj, true);
				}
				#end
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				SlotsJit.threshold = prevSlotsThreshold;
				Jit.osrThreshold = prevOsr;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			SlotsJit.threshold = prevSlotsThreshold;
			Jit.osrThreshold = prevOsr;
		});

		test("SlotsJit GC safety: forced NativeGc.collect during nested direct calls and old->young field/array writes", () -> {
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!JitMem.isAvailable() || !JitMem.isArm64()) return;
			Eval.install();
			var prevEnabled = Jit.enabled;
			var prevThreshold = Jit.threshold;
			var prevSlotsThreshold = SlotsJit.threshold;
			try {
				var gcCalls = 0;
				var forceGcFn = Builtins.nativeFunction("__sjForceGc", 1, (_, args, _) -> {
					gcCalls++;
					var junk = [for (i in 0...32) 'sj-junk-${gcCalls}-${i}'];
					hxmc.NativeGc.collect(true);
					return ((args.length > 0 && Std.isOfType(args[0], Float)) ? (args[0] : Float) + 1.0 : 1.0 : Dynamic);
				});
				helder.js.eval.Run.currentGlobal().setOwn("__sjForceGc", forceGcFn, 0);

				Jit.enabled = true;
				Jit.threshold = 4;
				SlotsJit.threshold = 4;
				var beforeSj = SlotsJit.compiledCount;
				var res = Std.string(Eval.script("
					(function() {
						let oldHolder = { a: 0, b: 0, c: 0, d: 0, ovf: null, numOvf: 0 };
						let oldArr = [null, null, null, null];
						function leaf(holder, arr, tag, i) {
							let v = __sjForceGc(i);
							// Old->young ref writes + boxed float writes to inline & overflow slots
							let fresh = { v: v, label: tag };
							holder.a = fresh;
							holder.ovf = fresh;
							holder.numOvf = holder.numOvf + v + 0.25;
							arr[i & 3] = fresh;
							return fresh.label + ':' + fresh.v;
						}
						function driver(holder, arr, n) {
							let last = '';
							for (let i = 0; i < n; i++) {
								last = leaf(holder, arr, 'k' + i, i);
							}
							return last + '|' + holder.ovf.v + '|' + arr[0].v + '|' + holder.numOvf;
						}
						let r = '';
						for (let k = 0; k < 10; k++) r = driver(oldHolder, oldArr, 5);
						return r;
					})()
				"));
				equals(SlotsJit.compiledCount > beforeSj, true);
				equals(gcCalls, 50);
				// sum(1..5) = 15 per driver * 10 = 150; + 50 * 0.25 = 12.5 => 162.5
				equals(res, "k4:5|5|5|162.5");
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				SlotsJit.threshold = prevSlotsThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
			SlotsJit.threshold = prevSlotsThreshold;
			#end
		});

		test("SlotsJit feedback-baked specialization: 2-4 shape poly-IC, inline + overflow slots, miss fallback", () -> {
			Eval.install();
			var prevSpec = SlotsJit.specializeEnabled;
			SlotsJit.specializeEnabled = true;
			var beforeSpec = SlotsJit.specializedCount;
			var beforePoly = SlotsJit.polyIcCount;
			try {
				slotsParity("(function() {
					function readX(o) { return o.x; }
					function bumpX(o, d) { o.x = o.x + d; return o.x; }
					const a = { x: 1, a: 0 };
					const b = { b: 0, x: 2 };
					const c = { c1: 0, c2: 0, c3: 0, c4: 0, x: 3 };
					const d = { d1: 0, d2: 0, d3: 0, x: 4 };
					const e = { e1: 0, e2: 0, e3: 0, e4: 0, e5: 0, x: 5 };
					const objs = [a, b, c, d];
					let sum = 0;
					for (let i = 0; i < 200; i++) {
						const o = objs[i & 3];
						sum += readX(o) + bumpX(o, 1);
					}
					// 5th shape misses the 4-entry inline poly-IC and falls back cleanly
					sum += readX(e) + bumpX(e, 10);
					// String value in previously numeric slot
					a.x = 'hi';
					return sum + '|' + readX(a) + '|' + e.x;
				})()");
			} catch (e:Dynamic) {
				SlotsJit.specializeEnabled = prevSpec;
				throw e;
			}
			SlotsJit.specializeEnabled = prevSpec;
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (JitMem.isAvailable() && JitMem.isArm64()) {
				equals(SlotsJit.specializedCount > beforeSpec, true);
				equals(SlotsJit.polyIcCount > beforePoly, true);
			}
			#end
		});

		test("SlotsJit: try, catch, finally and for-of, their functions going on in the interpreter", () -> slotsParity("(function() {
			const log = [];
			function thrower(n) { if (n % 3 == 0) throw n; return n; }
			function caught(n) { let r = 'a'; try { r += thrower(n); } catch (e) { r += 'c' + e; } return r + n; }
			function viaCaught(n) { return [caught(n), caught(n + 1), n].join(); }
			function fin(n) { let r = 0; try { if (n & 1) return 'odd' + r; r = n; } finally { log.push(n); } return 'even' + r; }
			function finThrow(n) { try { try { thrower(n); return 'ok'; } finally { log.push('f' + n); } } catch (e) { return 'c' + e; } }
			function override(n) { for (const x of [1, 2, 3]) { try { continue; } finally { if (x == n) return 'x' + x; } } return 'none'; }
			function nested(n) { try { try { throw n; } catch (e) { return thrower(e) + 1; } finally { log.push('n'); } } catch (e) { return 'outer' + e; } }
			function brk(n) { let s = 0; outer: for (const a of [1, 2, 3]) for (const b of [a, n]) { try { if (b > 2) break outer; if (b == 2) continue outer; s += b; } finally { s += 10; } } return s; }
			function closing(n) {
				let closed = 0;
				const it = {[Symbol.iterator]() { let i = 0; return {next() { return {value: i++, done: i > 5}; }, return() { closed++; return {}; }}; }};
				let s = 0;
				for (const v of it) { if (v == n) break; s += v; }
				try { for (const v of it) if (v == n) thrower(3); } catch (e) { s += e * 100; }
				const [p, q] = it;
				return s + ':' + closed + ':' + p + q;
			}
			function cmp(a, b) { try { return a < b ? 1 : a == b ? 2 : 3; } catch (e) { return 'cmp' + e; } }
			function loc(a) { try { a++; let b = a + 1; for (let i = 0; i < a; i++) b += i; return b; } catch (e) { return 'loc' + e; } }
			const bad = {valueOf() { throw 'v'; }};
			function inLoop() { let s = 0; for (let i = 0; i < 60; i++) { try { s += thrower(i); } catch (e) { s += 1000; } } return s; }
			function ofLoop(list) { let s = ''; for (const [k, v] of list) { s += k; if (v) s += v; } return s; }
			class P { constructor(n) { if (n % 5 == 0) throw n; this.n = n; } }
			function make(n) { try { return new P(n).n; } catch (e) { return 'new' + e; } }
			const out = [];
			for (let i = 0; i < 40; i++) out.push(caught(i), viaCaught(i), fin(i), finThrow(i), override(i % 5), nested(i), brk(i % 4), closing(i % 6),
				cmp(i, 20), cmp(i, bad), cmp(bad, i), loc(i), loc(bad), make(i), ofLoop(new Map([['k' + i, i % 2], ['z', 0]])));
			return out.concat(inLoop(), log).join();
		})()"));

		test("SlotsJit: class constructors, super, private members, accessors", () -> slotsParity("(function() {
			class A { #x = 1; static made = 0; constructor(a) { this.a = a; A.made++; } get x() { return this.#x; } set x(v) { this.#x = v; } #m(n) { return n + this.#x; } call(n) { return this.#m(n); } who() { return 'A' + this.a; } }
			class B extends A { #y = 2; constructor(a, b) { super(a); this.b = b; this.#y += b; } who() { return 'B' + super.who() + this.#y; } get z() { return super.x + 1; } }
			class C extends B {}
			class D extends A { constructor(r) { if (r === 1) return {who: () => 'other'}; super(r); if (r === 2) return undefined; } }
			class E extends A { constructor() {} }
			const out = [];
			for (let i = 0; i < 40; i++) {
				const b = new B(i, i * 2), c = new C(i, 1), d = new D(i % 4);
				b.x += i;
				out.push(b.who(), c.who(), d.who(), b.x, c.z, b.call(i), b instanceof A, c.constructor.name);
				try { new E(); } catch (e) { out.push(e.name); }
				try { B(1); } catch (e) { out.push(e.name); }
				try { A.prototype.call.call({}, 1); } catch (e) { out.push(e.name); }
			}
			return out.concat(A.made).join();
		})()"));

		test("SlotsJit: equality, typeof, getters and setters, strings' methods, fn.call, captured variables, literals", () -> slotsParity("(function() {
			const sym = Symbol('s'), fn = () => 1, ob = {}, big = 10n;
			const vals = [undefined, null, 0, -0, NaN, 1, '', '1', 'ab', 'a' + 'b', 'abc'.slice(0, 2), 'ba', true, false, sym, fn, ob, [], [1], big, 5n + 5n, {valueOf: () => 1}, new String('ab')];
			function eqs(a, b) { return (a === b ? 1 : 0) + (a !== b ? 2 : 0) + (a == b ? 4 : 0) + (a != b ? 8 : 0); }
			function eqv(a, b) { const p = a === b, q = a !== b, r = a == b, s = a != b; return '' + p + q + r + s; }
			function nullish(a) { return (a == null ? 1 : 0) + (a != undefined ? 2 : 0) + (null === a ? 4 : 0) + (void 0 !== a ? 8 : 0); }
			function types(a) {
				let r = '';
				if (typeof a === 'number') r += 'n'; if (typeof a == 'string') r += 's'; if (typeof a !== 'undefined') r += 'u'; if (typeof a != 'boolean') r += 'b';
				if (typeof a === 'function') r += 'f'; if (typeof a === 'object') r += 'o'; if (typeof a === 'symbol') r += 'y'; if (typeof a === 'bigint') r += 'i'; if (typeof a === 'nope') r += '?';
				const k = typeof a === 'object', l = typeof a !== 'string', m = typeof a == 'object' && a;
				return r + k + l + !!m + (typeof a == 'undefined' || typeof a == 'number' ? 'x' : 'z')
					+ ('string' == typeof a ? 1 : 2) + ('object' !== typeof a) + ('function' == typeof a && 'x' < 'y') + ('ab' + typeof a) + ('number' == typeof a.length ? 'l' : 'm');
			}
			class G { constructor(n) { this.n = n; } get twice() { return this.n * 2; } get deep() { return this.twice + this.same(1); } same(x) { return x; } set n2(v) { this.n = v + 1; this.last = v; } get boom() { if (this.n % 4 == 0) throw 'g' + this.n; return this.n; } get self() { return this; } }
			class H extends G { get twice() { return super.twice + 1; } get none() {} }
			function reads(g) { let r; try { r = g.boom; } catch (e) { r = e; } g.n2 = g.n; g.n2 += 1; return [g.twice, g.deep, g.self.self === g, g.none, r, g.n, g.last].join('/'); }
			function strs(s, i) { return s.charCodeAt(i) + s.charAt(i) + s.toUpperCase() + s.indexOf('b') + s[i] + s.length + s.nope + s.slice(1).charCodeAt(0.5) + s.charCodeAt(-1) + s.charCodeAt(99); }
			function sum(a, b) { 'use strict'; return [this === undefined ? 'u' : this && this.k, a, b, arguments.length].join(); }
			function calls(o, i) { return sum.call(o, i, 2) + sum.call() + sum.call(null) + sum.call(5, i) + Object.prototype.toString.call(o) + sum.call.call(sum, o, 1) + [].slice.call([1, 2, 3], i % 3) + Math.max.call(null, i, 3); }
			function cells(v) { let a = v, b; const set = x => { b = a; a = x; return b; }; set(a); set([v]); const c = set({v}); set(v); a = a === v ? [a] : a; return [c, b && b.v, a].join('|'); }
			function lits(i, v) { const o = {a: i, b: v, c: {d: i}, e: [v], f: null, g: 'x', a: v, 1: i, ['k' + i % 3]: i}; return Object.keys(o).map(k => k + o[k]).join() + o.c.d; }
			function perms(o, i) { const r = o.x = o.y = i; o[i & 1] = o.z = r + 1; o.x++; const p = o.y++; const q = o[i & 1]--; return [r, p, q, o.x, o.y, o.z, ++o[i & 1], o.w = o.x += 2].join(); }
			function locals(arr, i) { try { arr[i] = 7; } catch (e) { return e.name; } return arr[i]; }
			const out = [];
			for (let i = 0; i < 30; i++) {
				for (const a of vals) { out.push(a == null ? 0 : types(a), types([a]), nullish(a)); if (i % 10 == 0) for (const b of vals) out.push(eqs(a, b), eqv(a, b)); }
				for (let j = 0; j < 3; j++) for (const b of vals) eqs(vals[i % vals.length], b);
				out.push(reads(new G(i)), reads(new H(i)), strs('abcdef', i % 7), strs('h\u20acllo', i % 7), calls({k: i}, i), cells(i), cells('s' + i), lits(i, 'v'), lits(i, 1.5), perms({x: 1}, i), locals([1, 2], i % 4), locals(Object.freeze([1]), 0), locals(null, 0));
			}
			return out.join();
		})()"));

		test("SlotsJit: typed arrays, and the same functions made again", () -> {
			helder.js.TypedArrays.install();
			var script = "(function() {
				function kinds(T, n) { const a = new T(8); let s = 0; for (let i = 0; i < 10; i++) a[i] = (i - 3) * n; for (let i = 0; i < 10; i++) s += i + ':' + a[i] + ','; return s; }
				function named(v) { return 'string' == typeof v ? {a: v, b: 1.5} : {c: v}; }
				let out = '';
				for (let i = 0; i < 12; i++) for (const T of [Float32Array, Float64Array, Uint16Array, Int16Array, Uint8Array, Int8Array, Uint8ClampedArray, Int32Array, Uint32Array]) out += kinds(T, i * 1.3) + Object.keys(named(i % 2 ? i : 'i'));
				return out;
			})()";
			slotsParity(script);
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!JitMem.isAvailable() || !JitMem.isArm64()) return;
			// (the worker's MIR of the first run lands first)
			SlotsJit.landMirs(true);
			var bytes = JitMem.bytesUsed, answer = Std.string(Eval.script(script));
			equals(JitMem.bytesUsed, bytes);
			equals(Std.string(Eval.script(StringTools.replace(script, "'string' ==", "'number' =="))) == answer, false);
			#end
		});

		test("SlotsJit: an operation it does not have, and a function longer than TBZ reaches", () -> {
			slotsParity("(function() {
				function tagged(n) { let s = 0; for (let i = 0; i < 100; i++) { s += i; if (i % 10 == n) s += ((t, v) => t.length + v)`a${i}b`; } return s; }
				function evals(n) { try { if (n % 3) return eval('n + 1'); eval('throw n'); } catch (e) { return 'e' + e; } }
				const out = [];
				function classes(n) { class A { #p = n; get p() { return this.#p; } } const k = 'm' + n, B = class extends A { [k]() { return super.p + 1; } static s = k; }; let s = 0; for (let i = 0; i < 30; i++) { const b = new B(); s += b[k]() + b.p; } return s + B.s + B.name + A.name; }
				function late(n) { const t = (x => x)`a${n}b`; let s = t.length; for (let i = 0; i < 100; i++) s += i & n; return s + t.raw[0]; }
				for (let i = 0; i < 40; i++) out.push(tagged(i % 10), evals(i), classes(i), late(i));
				return out.join();
			})()");
			slotsParity("(function(o) { function long(a) { let s = 0; " + [for (i in 0...300) 'if (o.p$i) s += o.q; else if (a === "$i") s = -s; else s += a.length;'].join(" ") + " return s; }
				const out = []; for (let i = 0; i < 40; i++) out.push(long('' + i)); return out.join(); })({q: 1, p5: true})");
		});

		test("SlotsJit: ropes, TDZ elimination, string-keyed ICs, overflow define_field, fn.apply, array push/pop", () -> {
			slotsParity("(function() {
				function ropeLoop(n, wide) {
					let s = '';
					const unit = wide ? 'héllo-' : 'abcdef-';
					for (let i = 0; i < n; i++) s += unit + i + ';';
					const o = { a: s, b: 1, c: 2, d: 3, e: s.length, f: typeof s, g: !!s };
					const arr = [];
					arr.push(s);
					const popped = arr.pop();
					return [o.e, o.f, o.g, popped === s, popped.slice(0, 12), popped.slice(-8)].join('|');
				}
				function tdzCheck(k) {
					let r = '';
					try {
						switch (k) {
							case 0: r += x; break;
							case 1: let x = 42; r += x; break;
						}
					} catch (e) { r += e.name; }
					let a = 1, b = 2;
					for (let i = 0; i < 10; i++) { const c = a + b; a = b; b = c; }
					return r + ':' + b;
				}
				function keyedObj(o, keys) {
					let s = 0;
					for (let i = 0; i < keys.length; i++) {
						const k = keys[i];
						const v = o[k];
						if (v !== undefined) { o[k] = v + 1; s += o[k]; }
					}
					return s;
				}
				function applyTarget(a, b, c) { 'use strict'; return (this ? this.k : 0) + (a || 0) * 10 + (b || 0) * 100 + (c || 0) * 1000; }
				function applySloppy(a) { return (this === globalThis ? 7 : this.k) + (a || 0); }
				function testApply(i) {
					const o = { k: i };
					const nums = [1, 2, 3];
					const mixed = [i, 'x'.length, 2];
					const sparse = [1, , 3];
					return [
						applyTarget.apply(o, nums),
						applyTarget.apply(o, mixed),
						applyTarget.apply(o, sparse),
						applyTarget.apply(o, null),
						applyTarget.apply(o, undefined),
						applyTarget.call(),
						applySloppy.call(),
						applySloppy.apply(null, [i])
					].join(',');
				}
				function testPushPop(n) {
					const ns = [1, 2];
					const os = ['a', { x: 1 }];
					for (let i = 0; i < n; i++) { ns.push(i); os.push(i % 2 ? 's' + i : i); }
					let acc = '' + ns.length + ':' + os.length;
					for (let i = 0; i < 4; i++) acc += '/' + ns.pop() + ':' + os.pop();
					const empty = [];
					return acc + '/' + empty.pop() + '/' + [1, 2, 3].map(x => x * 2).filter(x => x > 2).join('-');
				}
				const out = [];
				const dict = Object.create(null);
				dict.alpha = 1; dict.beta = 2; dict.gamma = 3; dict.delta = 4; dict.eps = 5; dict.zeta = 6;
				const ks = ['alpha', 'beta', 'gamma', 'delta', 'eps', 'zeta', 'missing'];
				for (let i = 0; i < 20; i++) {
					out.push(ropeLoop(20, i % 2 === 1), tdzCheck(i % 2), keyedObj(dict, ks), testApply(i), testPushPop(12));
				}
				return out.join('#');
			})()");
		});

		test("slots jit: built-ins that only compute, own and inherited keys", () -> {
			slotsParity("(() => {
				const show = v => Object.is(v, -0) ? '-0' : String(v);
				const ns = [0, -0, 0.5, -0.5, 1.5, 2.5, -2.5, 0.49999999999999994, 4503599627370497, 1e300, NaN, Infinity, -Infinity, 7];
				const vs = [...ns, null, undefined, true, false, 'a', 'b', 'a' + '', {}, Symbol.iterator, 1n];
				function one(n) {
					return [Math.sqrt(n), Math.abs(n), Math.floor(n), Math.ceil(n), Math.round(n), isNaN(n), isFinite(n)].map(show).join();
				}
				function two(a, b) { return [Math.max(a, b), Math.min(a, b)].map(show).join(); }
				function is(a, b) { return Object.is(a, b) ? 1 : 0; }
				const has = Object.prototype.hasOwnProperty;
				class P { get up() { return 'up' + this.one; } say() {} }
				class Q extends P { constructor() { super(); this.one = 1; } }
				const os = [{}, {one: 1}, {one: 1, two: 2}, new Q(), Object.create({one: 5, up: 6}), Object.create(null), [1], function one() {}, new Proxy({one: 1}, {has() { return true; }})];
				const ks = ['one', 'two', 'up', 'say', 'length', 'name', 'toString', 'tw' + 'o', 'o' + String('ne'), '0'];
				function own(o, k) { return (has.call(o, k) ? 1 : 0) + (o.hasOwnProperty ? o.hasOwnProperty(k) ? 2 : 0 : 4); }
				function read(o, k) { const v = o[k]; return typeof v === 'function' ? 'f' : show(v); }
				const out = [];
				for (let i = 0; i < 12; i++) {
					for (const n of ns) { out.push(one(n)); for (const m of ns) out.push(two(n, m)); }
					for (const a of vs) for (const b of vs) out.push(is(a, b));
					for (const o of os) for (const k of ks) out.push(own(o, k), read(o, k));
					os[0]['k' + i] = i;
					if (i == 6) P.prototype.two = 'late';
					if (i == 9) delete os[2].one;
				}
				return out.join('#');
			})()");
		});

		test("slots jit: tests of tests, their values kept or not", () -> {
			slotsParity("(() => {
				const vs = [0, -0, NaN, 1, 0.5, 2000, '', 'a', 'long text ' + 'and ' + 'a rope', null, undefined, true, false, {}, [], 0n, 1n, Symbol.iterator, () => 1];
				const show = v => typeof v === 'object' ? v ? 'o' : 'null' : typeof v === 'function' ? 'f' : Object.is(v, -0) ? '-0' : String(v);
				function locals(a, b, c) {
					return [a && b, a || b, a && b && c, a || b || c, (a && b) || c, (a || b) && c, !a && b, !a || b, !(a && b), a ?? b, a ? b : c];
				}
				function fields(o, p) {
					const r = [o.a && o.b, o.a || o.b, (o.a && o.b) || o.c, (o.a || o.b) && o.c, !o.a && o.b, o.a == null || o.b, o.five && o.a, o.five || o.b, p.a || o.a];
					if (o.a) r.push(1);
					if (!o.five) r.push(2);
					if (o.a && o.b) r.push(3);
					if (o.a || o.b) r.push(4); else r.push(5);
					if ((o.a && o.b) || o.c) r.push(6);
					if (p.a) r.push(7);
					return r;
				}
				function compared(a, b) {
					const r = [a === b && b, a !== b || b, typeof a === 'number' && a > 0 && b, typeof a !== 'string' || b, typeof a == 'object' && a === null, a === null || a === undefined || b, a === undefined && b];
					if (a === b && typeof a === 'object') r.push(1);
					if (typeof a === 'function' || a === b) r.push(2);
					let n = 0;
					while (n < 5 && (a || n < 3)) n++;
					do n++; while (n < 9 && b);
					return r.concat(n);
				}
				const out = [];
				for (let i = 0; i < 8; i++) for (const a of vs) for (const b of vs) {
					const c = vs[(i * 7 + out.length) % vs.length], o = {a, b, c, d: 1, five: b};
					out.push(locals(a, b, c).map(show), fields(o, i % 2 ? o : {z: 1, a}).map(show), compared(a, b).map(show));
				}
				return out.join('#');
			})()");
		});

		test("slots jit: strings by their units, a number and null, for-in of a changing object", () -> {
			slotsParity("(() => {
				const base = 'abcdefghijklmnopqrstuvwxyz';
				const ss = ['', 'a', '\u0142', 'a\u0142'];
				for (let n = 1; n < 22; n++) ss.push(base.slice(0, n), base.slice(0, n - 1) + '!', '!' + base.slice(1, n), [...base.slice(0, n)].join(''));
				function same(a, b) { return (a === b ? 1 : 0) + (a != b ? 2 : 0) + (a == 'abcdefgh' ? 4 : 0); }
				function nullish(a, b) { return (a == b ? 1 : 0) + (b != a ? 2 : 0) + (a === b ? 4 : 0) + (a == null ? 8 : 0); }
				function keys(o, i) {
					let r = '';
					for (const k in o) {
						r += k + o[k] + ',';
						if (i % 4 == 1 && k == 'b') delete o.c;
						if (i % 4 == 2 && k == 'b') o.z = 9;
					}
					return r;
				}
				function pick({a, ...rest}, k) { const {[k]: v} = rest; return a + v; }
				const ns = [0, 1, NaN, null, undefined, '', '1', true, false, {}];
				const out = [];
				for (let i = 0; i < 12; i++) {
					for (const a of ss) for (const b of ss) out.push(same(a, b));
					for (const a of ns) for (const b of ns) out.push(nullish(a, b));
					out.push(keys({a: 1, b: 2, c: 3, d: 4}, i), keys([5, 6], i), keys(Object.create({b: 1, c: 2}), i), keys(null, i), keys('xy', i));
					out.push(pick({a: 1, b: 2, 3: 4}, i % 2 ? 'b' : 3), Object.entries({a: i, b: 1, c: 2, d: 3, e: 4, f: i / 2, g: 5, h: 6, i: 7, j: 8}).join('-'));
				}
				return out.join('#');
			})()");
		});

		test("a loop left with a typed array on the stack that it never read", () -> {
			Eval.install();
			equals(Std.string(Eval.script("(function (w) { const d = new Uint8Array(50); for (let j = 0; j < 3; j++) for (let i = 0; i < 50; i++) { const y = i % w; d[i] += y } return d[9] + d[48] })(7)")), "24");
		});
		test("SlotsJit: a throw is caught by the function a native's callback called", () -> {
			slotsParity("(() => {
				const out = [];
				const fail = i => { if (i % 3) throw new Error('e' + i); return i; };
				const step = i => { try { return fail(i); } catch (e) { return e.message; } };
				const each = i => { out.push(step(i)); };
				for (let i = 0; i < 20; i++) [i, i + 1].forEach(each);
				return out.join();
			})()");
		});
		test("SlotsJit: a throw deep in calls made without frames, caught by a caller: its stack and where the callers go on", () -> {
			slotsParity("(() => {
				const out = [];
				function d(i) { if (i % 5 == 0) throw new Error('d' + i); return i * 2; }
				function c(i) { return d(i) + 1; }
				const bound = c.bind(null);
				function b(i) {
					try { return c(i); } catch (e) { return e.stack; }
				}
				function a(i) {
					let r = b(i);
					try { r += ',' + bound(i + 1) + ',' + c.call(null, i + 2) + ',' + c.apply(null, [i + 3]); } catch (e) { r += ',' + e.message; }
					return r + ',' + c(i * 5 + 1);
				}
				for (let i = 0; i < 40; i++) out.push(a(i));
				return out.join('|');
			})()");
		});
		test("SlotsJit: a collection in a call deep in calls made without frames keeps their this, functions and closures", () -> {
			Eval.install();
			Run.currentGlobal().setOwn("__gc", Builtins.nativeFunction("__gc", 0, (_, _, _) -> {
				hxmc.NativeGc.collect(true);
				return null;
			}), 0);
			slotsParity("(() => {
				class P {
					constructor(x) { this.x = x; this.tag = 'p' + x; }
					leaf(k) { if (k % 7 == 0) __gc(); return { v: this.x + k, s: this.tag + k }; }
					mid(k) { const f = () => this.leaf(k); const r = f(); return r.v + r.s.length; }
					top(k) { const keep = [this.tag, { k }]; return this.mid(k) + keep[1].k + keep[0].length; }
				}
				let s = 0;
				for (let i = 0; i < 60; i++) s += new P(i).top(i);
				return s;
			})()");
		});
		test("SlotsJit: calls deeper than the frames pooled for compiled code, a throw from the bottom and too deep a stack", () -> {
			slotsParity("(() => {
				function sum(n) { return n == 0 ? 0 : n + sum(n - 1); }
				function down(n) { if (n == 0) throw new Error('bottom'); return down(n - 1) + 1; }
				function inf(n) { return inf(n + 1) + 1; }
				const out = [];
				for (let i = 0; i < 3; i++) out.push(sum(300), sum(1000));
				for (let i = 0; i < 3; i++) try { down(600); } catch (e) { out.push(e.message); }
				try { inf(0); } catch (e) { out.push(e instanceof RangeError); }
				out.push(sum(20));
				return out.join();
			})()");
		});
		test("SlotsJit: built-ins, closures, for-of and keyed reads without a frame, and their ways that run code or throw", () -> {
			Builtins.installRegExp();
			Builtins.installJson();
			slotsParity("(() => {
				const m = new Map([['a', 1], [2, 'two']]), key = {}, re = /b+/g, set = new Set([1, 2]);
				m.set(key, 'obj');
				const getter = Object.create(Array.prototype, { 5: { get() { return 'proto' + this.length; } } });
				const tagged = { get boom() { throw new Error('getter'); }, set put(v) { this.seen = v * 2; } };
				const own = [1, 2, 3];
				own[Symbol.iterator] = function* () { yield 'own'; };
				function leaf(i, s) {
					const name = () => i, arr = [i, s, name.name];
					let r = s.slice(1, 3) + s.indexOf('c') + Math.log10(100) + m.get('a') + m.get(2) + m.get(key) + re.test(s) + typeof s;
					r += Object.keys({ x: 1, y: 2 }).join('') + JSON.stringify(Object.assign({}, { a: i }, null));
					arr.push(i * 2);
					for (const v of [1, , 3]) r += v;
					for (const v of set) r += v;
					for (const [k, v] of m) r += typeof k + v;
					for (const v of own) r += v;
					const holes = Object.setPrototypeOf(new Array(6), getter);
					holes[0] = 1;
					for (const v of holes) if (v !== undefined) r += v;
					const acc = [1, 2, 3];
					Object.defineProperty(acc, 1, { get() { throw new Error('element' + i); } });
					try { for (const v of acc) r += v; } catch (e) { r += e.message + e.stack.split('\\n').length; }
					try { s.slice({ valueOf() { throw new Error('valueOf' + i); } }); } catch (e) { r += e.message + e.stack.split('\\n').length; }
					try { r += tagged['bo' + 'om']; } catch (e) { r += e.message + e.stack.split('\\n').length; }
					tagged['p' + 'ut'] = i;
					r += tagged.seen + ('a' + i) + (i + { valueOf() { return 1; } }) + -'3' + typeof i;
					try { Object.assign(Object.freeze({}), { a: 1 }); } catch (e) { r += e.constructor.name; }
					try { null + Symbol(); } catch (e) { r += e.constructor.name + e.stack.split('\\n').length; }
					return r + arr.length + name.name;
				}
				function mid(i) { return leaf(i, 'abcbb' + i); }
				let out = '';
				for (let i = 0; i < 30; i++) out += mid(i) + '|';
				return out;
			})()");
		});
		test("SlotsJit: a collection while built-ins and closures without a frame make what they keep", () -> {
			Eval.install();
			Run.currentGlobal().setOwn("__gc", Builtins.nativeFunction("__gc", 0, (_, _, _) -> {
				hxmc.NativeGc.collect(true);
				return null;
			}), 0);
			slotsParity("(() => {
				const m = new Map();
				function make(i) {
					const f = () => i, g = function named() { return f() + 1; };
					const arr = [f, g, i, 'x' + i, { i }];
					m.set('k' + (i % 50), arr);
					return Object.keys({ a: arr, b: g }).length + arr.length + m.get('k' + (i % 50))[1]();
				}
				function loop(n) {
					let s = 0;
					for (let i = 0; i < n; i++) {
						s += make(i);
						if (i % 97 == 0) __gc();
					}
					return s;
				}
				let s = 0;
				for (let j = 0; j < 4; j++) s += loop(500);
				let t = 0;
				for (const [k, v] of m) t += v[0]() + v[1]() + v[4].i;
				return s + ',' + t;
			})()");
		});
		test("SlotsJit: strings added (empty, short, wide, ropes, numbers), typeof of each kind and to_string, through collections", () -> {
			Eval.install();
			Run.currentGlobal().setOwn("__gc", Builtins.nativeFunction("__gc", 0, (_, _, _) -> {
				hxmc.NativeGc.collect(true);
				return null;
			}), 0);
			slotsParity("(() => {
				const parts = ['', 'a', 'bc', 'defghijklmnopqrstuvwxyz0123', '\u00e9\u20ac', 'x'.repeat(30), '\u00e9t\u00e9'];
				const vals = [1, -0, NaN, 'a', '', null, undefined, true, false, {}, [], () => 1, function f() {}, Symbol('s'), new Map(), 'a' + 'b'.repeat(40)];
				function add(a, b) { return a + b; }
				function addLoc(a, b) { let c = a; return b + c; }
				function kind(v) { return typeof v; }
				function isObj(v) { return typeof v === 'object'; }
				function isStr(v) { return typeof v == 'string'; }
				function str(v) { return `${v}`; }
				function build(n) { let s = ''; for (let i = 0; i < n; i++) s += parts[i % parts.length]; return s; }
				const keep = [], out = [];
				for (let i = 0; i < 400; i++) {
					const a = parts[i % parts.length], b = parts[(i * 5) % parts.length];
					const r = add(a, b), r2 = add(add(a, b), add(b, a));
					keep.push(r2, addLoc(r, a));
					out.push(r.length, r2.length, r === a + b, r2.charCodeAt(r2.length - 1) || 0, addLoc(a, b), add(a, i), add(i, b), add(a, null));
					const v = vals[i % vals.length];
					out.push(kind(v), isObj(v), isStr(v), kind(r2), isObj(r2), isStr(addLoc(a, b)));
					if (typeof v !== 'symbol') out.push(str(add(a, b)) + str(v) + str(r2).length);
					out.push(kind(Object.create(null)), isObj(Object.create(null)));
					if (i % 70 == 0) __gc();
				}
				const big = build(6000);
				out.push(big.length, big.slice(-12), build(37), keep.map(s => s.length).join(':'), keep[123] + keep[7]);
				return out.join(',');
			})()");
		});
		test("SlotsJit: keyed puts of new keys, of keys a prototype has, on objects that take none, and pushes, through collections", () -> {
			Eval.install();
			Run.currentGlobal().setOwn("__gc", Builtins.nativeFunction("__gc", 0, (_, _, _) -> {
				hxmc.NativeGc.collect(true);
				return null;
			}), 0);
			slotsParity("(() => {
				const keys = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'toString', 'h' + 1, 'constructor'];
				function put(o, k, v) { o[k] = v; return o; }
				function fill(n, seed) {
					const o = {};
					for (let i = 0; i < n; i++) put(o, keys[(i + seed) % keys.length] + (i > 9 ? 'k' + i : ''), i % 3 ? i * 1.5 : { i });
					return o;
				}
				function push(a, v) { a[a.length] = v; return a.length; }
				const frozen = Object.freeze({}), sealed = Object.preventExtensions({ x: 1 });
				const proto = { p: 1 };
				Object.defineProperty(proto, 'ro', { value: 1, writable: false });
				const setters = { set s(v) { this._s = v * 2; } };
				const keep = [], out = [];
				for (let i = 0; i < 400; i++) {
					const o = fill(i % 15, i);
					keep.push(o);
					out.push(Object.keys(o).join('') + Object.values(o).map(v => typeof v == 'object' ? v.i : v).join('/'));
					const c = put(put(Object.create(proto), 'ro', 5), 'q' + (i % 3), i);
					out.push(c.ro, Object.keys(c).join(''));
					const d = put(Object.create(setters), 's', i);
					out.push(d._s, Object.keys(d).join(''));
					put(frozen, 'z', i);
					put(sealed, 'y', i);
					out.push(frozen.z, sealed.y, Object.keys(sealed).join(''));
					const n = put(Object.create(null), 'toString', i);
					out.push(n.toString, put({}, 'toString', 'own').toString);
					const arr = [];
					for (let j = 0; j < i % 20; j++) push(arr, j % 2 ? 'v' + j : j * 0.5 + i);
					const nums = [1, 2];
					for (let j = 0; j < i % 9; j++) push(nums, j + 0.25);
					const holes = [1, , 3];
					push(holes, 4);
					out.push(arr.length, arr.join('|'), nums.join(), holes.length, 1 in holes);
					if (i % 90 == 0) __gc();
				}
				out.push(keep.map(o => Object.keys(o).length).join(''));
				Object.defineProperty(Array.prototype, 3, { set(v) { out.push('setter' + v); }, configurable: true });
				const via = [1, 2, 3];
				push(via, 'x');
				out.push(via.length);
				delete Array.prototype[3];
				function at(o, i) { return o[i]; }
				function args() {
					let r = '';
					for (let i = -1; i <= arguments.length; i++) r += String(at(arguments, i)) + at(arguments, i + 0.5);
					return r;
				}
				function strict(a, b) { 'use strict'; a = 'changed'; return at(arguments, 0) + at(arguments, 1); }
				function mapped(a) { arguments[0] = 'set'; return at(arguments, 0) + a; }
				function shaped() { arguments.extra = 1; delete arguments[1]; return at(arguments, 0) + at(arguments, 1); }
				const chars = [];
				for (let i = 0; i < 300; i++) {
					const s = 'abc' + i, w = 'ŵide' + i;
					for (let j = -1; j <= s.length; j++) chars.push(at(s, j), at(w, j));
					chars.push(at(s, 1.5), at(s, NaN), at(s, -0));
					out.push(args(i, 'x', { i }, i * 0.5), strict(i, 'y'), mapped(i), shaped(i, 2));
					if (i % 100 == 0) __gc();
				}
				out.push(chars.join(','));
				return out.join(';');
			})()");
		});
		test("SlotsJit: closures of slots and of a closure's variables, named ones, array literals and for-of over arrays, through collections", () -> {
			Eval.install();
			Run.currentGlobal().setOwn("__gc", Builtins.nativeFunction("__gc", 0, (_, _, _) -> {
				hxmc.NativeGc.collect(true);
				return null;
			}), 0);
			slotsParity("(() => {
				function outer(a, b) {
					let x = a * 2, y = 'y' + b;
					const f0 = () => 1;
					const f1 = () => x + a;
					const f2 = function named() { return y + b + x; };
					const g = () => { const h = () => x + y + a; return h; };
					x++;
					return [f0(), f1(), f2(), g()(), f2.name, f1.name, g.name, f1.length, typeof f2.prototype, typeof f1.prototype];
				}
				function lit(a, b) { return [[], [a], [a, b], [a, b, a], [1.5, 2], [a, 'x'], ['', null, undefined], [b + b]]; }
				function sum(arr) { let s = 0; for (const v of arr) s += v; return s; }
				function cat(arr) { let s = ''; for (const v of arr) s += v + ','; return s; }
				const keep = [], fns = [], out = [];
				for (let i = 0; i < 400; i++) {
					out.push(outer(i, 'b' + i).join());
					const l = lit(i, 's' + i);
					keep.push(l);
					fns.push(outer.bind(null, i));
					out.push(l.map(x => x.length).join(), l[3].join('/'), l[0].push(i), l[4].push(i), cat(l[6]));
					out.push(cat([1, 2, , 4, 'x', { k: i }]), sum([i, 1, 2.5]), sum([]), cat(new Array(3)));
					const grow = [1, 2, 3];
					let n = 0;
					for (const v of grow) { if (grow.length < 7) grow.push(v); n++; }
					const shrink = [1, 2, 3, 4];
					for (const v of shrink) { shrink.length = 2; out.push(v); }
					out.push(n, cat(shrink));
					if (i % 80 == 0) __gc();
				}
				out.push(keep.map(l => l[2][1] + l[7][0]).join(''), fns.map(f => f()[2]).join(''));
				return out.join(';');
			})()");
		});
		test("SlotsJit: the interpreter goes on in a function called without a frame", () -> {
			slotsParity("(() => {
				const o = { k: 2 };
				function inner(x) { with (o) { if (x == 33) throw new Error('w' + k); return x * k; } }
				function outer(i) { try { return inner(i) + 1; } catch (e) { return e.message; } }
				function count() { return arguments.length; }
				let s = '';
				for (let i = 0; i < 50; i++) s += outer(i) + count(i, i) + ';';
				return s;
			})()");
		});
		test("MirJit (hxmc MIR Tier-2): numeric loops, poly-IC object loads, dense arrays, and @cold guard bailout", () -> {
			#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
			if (!JitMem.isAvailable()) return;
			Eval.install();
			Builtins.installDate();
			var beforeComp = MirJit.compiledCount;
			var beforeRuns = MirJit.runCount;
			var beforeBails = MirJit.bailoutCount + SlotsJit.mirLeafBails();
			// Expose a tiny test helper to explicitly tier up a JS function to MirJit after warming its ICs
			var tierFn = Builtins.nativeFunction("__mirTierUp", 1, (_, args, _) -> {
				if (args.length > 0 && Std.isOfType(args[0], helder.js.Values.JsFunction)) {
					var jf:helder.js.Values.JsFunction = cast args[0];
					if (jf.code != null) {
						var cb:helder.js.eval.Def.Code = jf.code.code;
						if (!JitMem.isArm64()) return MirTier.tierUp(cb);
						if (cb.jitState != 5) {
							var sj = SlotsJit.compile(cb);
							if (sj != null) { cb.jitEntry = sj; cb.jitState = 5; }
						}
						SlotsJit.tryTierUpMir(cb);
						SlotsJit.landMirs(true);
						return SlotsJit.tryTierUpMir(cb);
					}
				}
				return false;
			});
			helder.js.eval.Run.currentGlobal().setOwn("__mirTierUp", tierFn, 0);
			var res = Std.string(Eval.script("
				(function() {
					function sumLoop(n) {
						let s = 0;
						for (let i = 0; i < n; i++) s += (i * 3 + 1) | 0;
						return s;
					}
					function propDot(o, n) {
						let s = 0;
						for (let i = 0; i < n; i++) s += o.x + o.y * 2;
						return s;
					}
					function arrSum(a) {
						let s = 0;
						for (let i = 0; i < a.length; i++) s += a[i];
						return s;
					}
					const p1 = { x: 3, y: 4 };
					const p2 = { z: 0, x: 5, y: 6 };
					const arr = [];
					for (let i = 0; i < 1000; i++) arr.push(i * 0.5);

					// Warm ICs + benchmark SlotsJit baseline
					const e1 = sumLoop(100);
					const e2 = propDot(p1, 10) + propDot(p2, 10);
					const e3 = arrSum(arr);
					const ts0 = Date.now();
					sumLoop(1000000); propDot(p1, 1000000); for (let k = 0; k < 1000; k++) arrSum(arr);
					const sjMs = Date.now() - ts0;

					const ok1 = __mirTierUp(sumLoop);
					const ok2 = __mirTierUp(propDot);
					const ok3 = __mirTierUp(arrSum);

					const r1 = sumLoop(100);
					const r2 = propDot(p1, 10) + propDot(p2, 10);
					const r3 = arrSum(arr);
					const tm0 = Date.now();
					sumLoop(1000000); propDot(p1, 1000000); for (let k = 0; k < 1000; k++) arrSum(arr);
					const mirMs = Date.now() - tm0;
					// @cold guard bailout: string arg & unseen 3rd shape
					const b1 = sumLoop('5');
					const b2 = propDot({ a: 1, b: 2, x: 7, y: 8 }, 2);
					return [ok1, ok2, ok3, r1 === e1, r2 === e2, r3 === e3, b1, b2, sjMs, mirMs].join('|');
				})()
			"));
			var parts = res.split("|");
			equals(parts.slice(0, 8).join("|"), "true|true|true|true|true|true|35|46");
			equals(MirJit.compiledCount >= beforeComp + 3, true);
			// Leaf calls from compiled callers enter the MIR directly and skip runCount
			equals(MirJit.bailoutCount + SlotsJit.mirLeafBails() >= beforeBails + 2, true);
			Sys.println('  [MirJit] compiled=+${MirJit.compiledCount - beforeComp} (${MirJit.totalBytes} bytes), runs=+${MirJit.runCount - beforeRuns}, bails=+${MirJit.bailoutCount + SlotsJit.mirLeafBails() - beforeBails} | SlotsJit=${parts[8]}ms vs MirJit=${parts[9]}ms');
			#end
		});

		test("MirJit: compiled callers enter leaves directly, numbers, refs, undefined, null and boxed floats, and leave after 8 bails; alike functions keep their own keys and numbers", () -> {
			#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!JitMem.isAvailable() || !JitMem.isArm64() || !MirJit.enabled) return;
			Eval.install();
			var leaves = new Map<String, String>();
			var tier = Builtins.nativeFunction("__leaf", 2, (_, args, _) -> {
				if (!Jit.enabled) return helder.js.Lib.undef();
				var jf:helder.js.Values.JsFunction = cast args[0];
				var cb:helder.js.eval.Def.Code = jf.code.code;
				if (cb.jitState != 5) {
					var sj = SlotsJit.compile(cb);
					if (sj != null) {
						cb.jitEntry = sj;
						cb.jitState = 5;
					}
				}
				SlotsJit.tryTierUpMir(cb);
				SlotsJit.landMirs(true);
				var mir = SlotsJit.tryTierUpMir(cb);
				leaves.set(Std.string(args[1]), mir + '/' + SlotsJit.isMirLeaf(cb));
				return helder.js.Lib.undef();
			});
			helder.js.eval.Run.currentGlobal().setOwn("__leaf", tier, 0);
			var beforeBails = SlotsJit.mirLeafBails();
			var beforeRuns = MirJit.runCount;
			slotsParity("(function() {
				function num(a, b) { return a * b + 5; }
				function ref(o) { return o.p; }
				function undef(a) { if (a > 2) return; return a; }
				function nul(a) { return a > 2 ? null : a; }
				function boxed(o) { return o.f; }
				function bail(a) { return a + 1; }
				// (the same bytecode as num and ref: MIR bakes slots and numbers)
				function num2(a, b) { return a * b + 7; }
				function ref2(o) { return o.f; }
				// (no loop and a write: a body, not a leaf)
				function fx(o) { o.k = 1; return o.k; }
				const inner = { k: 1 };
				const o = { p: inner, f: 1.25 };
				function drive(i) {
					return [num(i, 2), ref(o) === inner, undef(i & 3), nul(i & 3), boxed(o), bail(i), num2(i, 3), ref2(o), fx(inner)].join();
				}
				const out = [];
				for (let i = 0; i < 40; i++) drive(i);
				__leaf(num, 'num'); __leaf(ref, 'ref'); __leaf(undef, 'undef');
				__leaf(nul, 'nul'); __leaf(boxed, 'boxed'); __leaf(bail, 'bail');
				__leaf(num2, 'num2'); __leaf(ref2, 'ref2'); __leaf(fx, 'fx');
				for (let i = 0; i < 400; i++) {
					const r = drive(i);
					if (i % 50 == 0) out.push(r);
				}
				// strings miss the leaves' number guards, bail back into SlotsJit
				for (let i = 0; i < 12; i++) out.push(bail('s' + i));
				o.f = 2.5;
				out.push(drive(7));
				return out.join('|');
			})()");
			for (name in ['num', 'ref', 'undef', 'nul', 'boxed', 'bail', 'num2', 'ref2']) equals(name + '=' + leaves.get(name), name + '=true/true');
			equals(leaves.get('fx'), MirJit.bodies ? 'true/false' : 'false/false');
			equals(SlotsJit.mirLeafBails() >= beforeBails + 8, true);
			equals(MirJit.runCount - beforeRuns < 100, true);
			#end
		});

		test("MirJit waits for a loop function's budget: a few short runs stay in SlotsJit, many reach MirJit", () -> {
			#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!JitMem.isAvailable() || !JitMem.isArm64() || !MirJit.enabled || !Jit.enabled) return;
			Eval.install();
			var mir = Builtins.nativeFunction("__mir", 1, (_, args, _) -> {
				var jf:helder.js.Values.JsFunction = cast args[0];
				return SlotsJit.hasMir(jf.code.code);
			});
			helder.js.eval.Run.currentGlobal().setOwn("__mir", mir, 0);
			var async = MirJit.async;
			MirJit.async = false;
			try {
				equals(Std.string(Eval.script("(function() {
					const a = [];
					for (let i = 0; i < 64; i++) a.push(i);
					function short(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 3; return s; }
					function hot(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 5; return s; }
					for (let k = 0; k < 4; k++) short(a);
					for (let k = 0; k < 400; k++) hot(a);
					return [__mir(short), __mir(hot)].join();
				})()")), "false,true");
			} catch (e:Dynamic) {
				MirJit.async = async;
				throw e;
			}
			MirJit.async = async;
			#end
		});

		test("MirJit: hot loops compile on the worker and land while the script runs", () -> {
			#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
			if (!JitMem.isAvailable() || !MirJit.enabled || !MirJit.async) return;
			var before = MirJit.installed;
			var script = "(function() {
				const fs = [];
				for (let k = 0; k < 24; k++) fs.push(new Function('n', 'let s = ' + k + '; for (let i = 0; i < n; i++) s += (i * ' + (k + 1) + ') % 7; return s'));
				let out = 0;
				for (let r = 0; r < 400; r++) for (const f of fs) out = (out + f(50)) % 1000003;
				return out;
			})()";
			slotsParity(script);
			SlotsJit.landMirs(true);
			equals(MirJit.installed > before, true);
			equals(MirJit.finished, MirJit.installed);
			#end
		});

		test("MirJit: 6-shape poly-IC inlining with put_field, Uint32Array bitwise chaining, Math.sqrt/abs, and float overflow puts", () -> {
			#if (helder.mir_jit && target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
			if (!JitMem.isAvailable() || !JitMem.isArm64() || !MirJit.enabled) return;
			Eval.install();
			helder.js.TypedArrays.install();
			var beforeInl = MirJit.inlinedCount;
			var script = "(function() {
				function polyWork() {
					const nodes = [
						{ x: 1, y: 2, w: 3, h: 4, tag: 1 },
						{ a: 1, x: 2, y: 3, w: 4, h: 5, tag: 2 },
						{ tag: 3, h: 6, w: 5, y: 4, x: 3 },
						{ b: 1, c: 2, x: 4, w: 6, y: 5, h: 7, tag: 4 },
						{ y: 6, x: 5, tag: 5, d: 1, w: 7, h: 8 },
						{ e: 1, f: 2, g: 3, x: 6, y: 7, w: 8, h: 9, tag: 6 }
					];
					function measure(n) { return n.x + n.y * 2 + n.w * n.h + n.tag; }
					function translate(n, dx, dy) { n.x = n.x + dx; n.y = n.y + dy; }
					let sum = 0;
					for (let it = 0; it < 10; it++) {
						for (let i = 0; i < nodes.length; i++) {
							const n = nodes[i];
							sum += measure(n);
							translate(n, 1, -1);
						}
					}
					return sum;
				}
				function mathAndBits(n) {
					const W = new Uint32Array(16);
					for (let i = 0; i < 16; i++) W[i] = ((i + n) * 2654435761) >>> 0;
					let acc = 0, fsum = 0;
					for (let i = 0; i < 16; i++) {
						const x = W[i];
						acc = (acc ^ ((x >>> 7) | (x << 25))) >>> 0;
						fsum += Math.sqrt(Math.abs(i - 7.5)) + 0.25;
					}
					return acc + '|' + Math.round(fsum * 1000);
				}
				function floatOvf(h) {
					for (let i = 0; i < 8; i++) h.ovf = h.ovf + 0.375;
					return h.ovf;
				}
				const h = { a: 0, b: 0, c: 0, d: 0, ovf: 1.5 };
				let p = 0, m = '', f = 0;
				for (let k = 0; k < 40; k++) { p = polyWork(); m = mathAndBits(k); f = floatOvf(h); }
				return p + '|' + m + '|' + f;
			})()";
			slotsParity(script);
			equals(MirJit.inlinedCount > beforeInl, true);
			#end
		});
	});
}

// (the script's answer, and that of the interpreter alone; compiled after a few calls)
private function slotsParity(script:String):Void {
	Eval.install();
	var was = [Jit.threshold, SlotsJit.threshold, Jit.osrThreshold], tier1A = Jit.enableTier1A, enabled = Jit.enabled;
	function reset() {
		Jit.threshold = was[0];
		SlotsJit.threshold = was[1];
		Jit.osrThreshold = was[2];
		Jit.enableTier1A = tier1A;
		Jit.enabled = enabled;
	}
	try {
		Jit.enabled = false;
		var expected = Std.string(Eval.script(script));
		Jit.enabled = true;
		Jit.enableTier1A = false;
		Jit.threshold = 2;
		SlotsJit.threshold = 4;
		Jit.osrThreshold = 8;
		var compiled = SlotsJit.compiledCount;
		equals(Std.string(Eval.script(script)), expected);
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		if (JitMem.isAvailable() && JitMem.isArm64()) equals(SlotsJit.compiledCount > compiled, true);
		#end
	} catch (e:Dynamic) {
		reset();
		throw e;
	}
	reset();
}
