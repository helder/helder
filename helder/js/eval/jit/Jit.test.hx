package helder.js.eval.jit;

import helder.js.eval.Eval;
import helder.tools.test.Test;

// Differential & safety tests for the ARM64 Baseline JIT:
// verifies that JIT-compiled functions produce bit-for-bit identical results to
// the interpreter across IEEE-754 edge cases, NaN comparisons, bitwise ToInt32,
// loops, and clean deoptimization on non-numeric arguments or overflows.
function tests() {
	describe("JS Baseline JIT", () -> {
		test("differential: arithmetic, loops, NaN, -0, Infinity, bitwise, and deopt match interpreter", () -> {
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
						return out.join('|');
					})()
				"));
			}

			try {
				var interpRes = runSuite(false);
				var beforeCompiled = Jit.compiledCount;
				var jitRes = runSuite(true);
				equals(jitRes, interpRes);
				#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
				if (JitMem.isAvailable()) {
					equals(Jit.compiledCount > beforeCompiled, true);
					equals(Jit.bailoutCount > 0, true); // overflow/NaN bitwise must have triggered clean deopt
				}
				#end
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
		});

		test("hot loop speedup vs interpreter", () -> {
			Eval.install();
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
						for (let k = 0; k < 40; k++) hotSum(10);
						const t0 = Date.now();
						const r = hotSum(5000000);
						return r + '|' + (Date.now() - t0);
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
				Sys.println('  [JIT bench] hotSum(5M): interp=${pI[1]}ms, jit=${pJ[1]}ms (avail=${JitMem.isAvailable()}, compiled=${Jit.compiledCount}, bytes=${JitMem.bytesUsed})');
			} catch (e:Dynamic) {
				Jit.enabled = prevEnabled;
				Jit.threshold = prevThreshold;
				throw e;
			}
			Jit.enabled = prevEnabled;
			Jit.threshold = prevThreshold;
		});
	});
}
