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
						// Warm up past JIT threshold
						for (let k = 0; k < 10; k++) {
							sum(10);
							arith(3, 4);
							bitops(1234, 567);
							cmp(1, 2);
							undefRet(5);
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
