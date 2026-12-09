package helder.js.eval;

import haxe.io.Bytes;
import helder.js.Seed;
import helder.js.eval.Def;
import helder.js.eval.Eval;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;
import helder.js.eval.Run;
import helder.tools.test.Test;

function tests() {
	describe("JS Bytecode & Shape Disk Cache", () -> {
		test("round-trip binary serialization of complex JS (closures, classes, regexes, BigInt, exceptions, templates, lazy functions, shape hints)", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			Eval.install();
			var src = "
				(function() {
					// Closures + loops + IEEE-754 edge cases (-0, NaN, Infinity)
					function makeCounter(start) {
						let n = start;
						return function(step) { n += step; return n; };
					}
					const c = makeCounter(10);
					const cRes = c(5) + c(3);

					// Classes + inheritance + methods
					class Base {
						constructor(x) { this.x = x; }
						calc(k) { return this.x * k; }
					}
					class Derived extends Base {
						constructor(x, y) { super(x); this.y = y; }
						calc(k) { return super.calc(k) + this.y; }
					}
					const d = new Derived(4, 7);
					const clsRes = d.calc(3);

					// RegExp
					const re = /([a-z]+)-(\\d+)/gi;
					const m = 'foo-42 bar-99'.match(re);
					const reRes = m.join(',');

					// BigInt
					const bi = BigInt('9007199254740993') + BigInt(7);
					const biRes = bi.toString();

					// Exceptions + try/catch/finally
					let fin = 0;
					let caught = '';
					try {
						throw new TypeError('boom');
					} catch (e) {
						caught = e.name + ':' + e.message;
					} finally {
						fin = 1;
					}

					// Tagged template literal
					function tag(strings, a, b) {
						return strings.raw.join('|') + '=' + (a + b);
					}
					const tplRes = tag`a\\nb${10}c${20}`;

					// Nested & lazy inner functions
					function outer(v) {
						function innerLazy(z) {
							let s = 0;
							for (let i = 0; i < z; i++) s += i;
							return s + v;
						}
						return innerLazy(6);
					}
					const lazyRes = outer(100);

					// Negative zero & NaN constants
					const nz = Object.is(-0, -0) && !Object.is(-0, 0);

					// Monomorphic object property access (populates Site shape hint)
					function readPt(o) { return o.px + o.py; }
					const pt = { px: 11, py: 22 };
					let ptSum = 0;
					for (let i = 0; i < 10; i++) ptSum += readPt(pt);

					return [cRes, clsRes, reRes, biRes, caught, fin, tplRes, lazyRes, nz, ptSum].join('#');
				})()
			";

			// Cold parse + compile + run (also warms Site shape hints inside Code)
			var fd = Parser.program(src, Parser.SCRIPT);
			fd.url = "https://example.test/complex.js";
			var origCode = Resolve.create(fd, src);
			var origFn = Run.make(origCode, Run.EMPTY_REFS);
			var expected = Std.string(Run.call(origFn, origFn.code, Run.currentGlobal(), [], helder.js.Lib.undef()));

			// Serialize -> Deserialize -> Run
			var bytes = BytecodeCache.serialize(origCode, Parser.SCRIPT);
			equals(bytes.length > 16, true);
			equals(bytes.get(0), 0x48); // 'H'
			equals(bytes.get(1), 0x4C); // 'L'
			equals(bytes.get(2), 0x42); // 'B'
			equals(bytes.get(3), 0x43); // 'C'

			var restored = BytecodeCache.deserialize(bytes, src, "https://example.test/complex.js", Parser.SCRIPT);
			equals(restored != null, true);
			var restoredFn = Run.make(restored, Run.EMPTY_REFS);
			var actual = Std.string(Run.call(restoredFn, restoredFn.code, Run.currentGlobal(), [], helder.js.Lib.undef()));
			equals(actual, expected);

			// Corruption checks: bad magic, bad version, bit-flip checksum, truncated, wrong kind
			var badMagic = bytes.sub(0, bytes.length);
			badMagic.set(0, 0x58);
			equals(BytecodeCache.deserialize(badMagic, src, null, Parser.SCRIPT) == null, true);

			var badVer = bytes.sub(0, bytes.length);
			badVer.setUInt16(4, 999);
			equals(BytecodeCache.deserialize(badVer, src, null, Parser.SCRIPT) == null, true);

			var flipped = bytes.sub(0, bytes.length);
			flipped.set(bytes.length - 1, flipped.get(bytes.length - 1) ^ 0xFF);
			equals(BytecodeCache.deserialize(flipped, src, null, Parser.SCRIPT) == null, true);

			var trunc = bytes.sub(0, 20);
			equals(BytecodeCache.deserialize(trunc, src, null, Parser.SCRIPT) == null, true);

			equals(BytecodeCache.deserialize(bytes, src, null, Parser.EVAL) == null, true);
		});

		#if sys
		test("disk cache hit/miss, ETag invalidation, corrupt-file recovery, bounded eviction, and memory-only mode", () -> {
			Eval.install();
			var prevDir = BytecodeCache.getDir();
			var prevMaxFiles = BytecodeCache.maxFiles;
			var tmpDir = "bin/test/helder-bc-cache-test-" + Std.int(Date.now().getTime());

			try {
				// Memory-only mode (setDir(null)) disables disk cache
				BytecodeCache.setDir(null);
				equals(BytecodeCache.isEnabled(), false);

				// Enable disk cache in temp dir
				BytecodeCache.setDir(tmpDir);
				BytecodeCache.clear();
				BytecodeCache.resetStats();
				equals(BytecodeCache.isEnabled(), true);

				var url = "https://cdn.example.test/app.js";
				var src1 = "(function(){ let s = 0; for (let i = 0; i < 100; i++) s += i; return s; })()";
				var src2 = "(function(){ let s = 0; for (let i = 0; i < 100; i++) s += i * 2; return s; })()";

				// 1. First load -> miss + store
				var r1 = Std.string(Eval.script(src1, url, "etag-v1"));
				equals(r1, "4950");
				equals(BytecodeCache.misses, 1);
				equals(BytecodeCache.hits, 0);
				equals(BytecodeCache.stores, 1);

				// 2. Second load with same URL + ETag -> hit!
				var r1b = Std.string(Eval.script(src1, url, "etag-v1"));
				equals(r1b, "4950");
				equals(BytecodeCache.hits, 1);
				equals(BytecodeCache.misses, 1);

				// 3. ETag change -> miss + store new version!
				var r2 = Std.string(Eval.script(src2, url, "etag-v2"));
				equals(r2, "9900");
				equals(BytecodeCache.misses, 2);
				equals(BytecodeCache.stores, 2);

				// 4. Corrupt a cached .hlbc file on disk -> cleanly detected, deleted, recompiled!
				var files = sys.FileSystem.readDirectory(tmpDir);
				equals(files.length >= 2, true);
				for (f in files) {
					if (StringTools.endsWith(f, ".hlbc")) {
						sys.io.File.saveBytes(tmpDir + "/" + f, Bytes.ofString("CORRUPT_DATA_BYTES_1234567890"));
					}
				}
				var beforeCorrupt = BytecodeCache.corruptCount;
				var r1c = Std.string(Eval.script(src1, url, "etag-v1"));
				equals(r1c, "4950");
				equals(BytecodeCache.corruptCount > beforeCorrupt, true);

				// 5. Bounded file-count eviction
				BytecodeCache.maxFiles = 4;
				for (i in 0...8) {
					Eval.script('(function(){ return ${i} + 1; })()', 'https://cdn.example.test/mod-${i}.js', 'v1');
				}
				var remaining = 0;
				for (f in sys.FileSystem.readDirectory(tmpDir)) {
					if (StringTools.endsWith(f, ".hlbc")) remaining++;
				}
				equals(remaining <= 4, true);

				BytecodeCache.clear();
				try sys.FileSystem.deleteDirectory(tmpDir) catch (_:Dynamic) {}
			} catch (e:Dynamic) {
				BytecodeCache.clear();
				try sys.FileSystem.deleteDirectory(tmpDir) catch (_:Dynamic) {}
				BytecodeCache.maxFiles = prevMaxFiles;
				BytecodeCache.setDir(prevDir);
				throw e;
			}
			BytecodeCache.maxFiles = prevMaxFiles;
			BytecodeCache.setDir(prevDir);
		});

		test("compile speedup benchmark: disk cache hit vs cold parse+compile", () -> {
			Eval.install();
			var prevDir = BytecodeCache.getDir();
			var tmpDir = "bin/test/helder-bc-bench-" + Std.int(Date.now().getTime());

			// Build a realistic eagerly-parsed ~35KB JS bundle (top-level expressions + objects + loops)
			var sb = new StringBuf();
			sb.add("(function() {\nlet total = 0;\n");
			for (i in 0...200) {
				sb.add('{\n');
				sb.add('  let a_${i} = ${i} * ${(i % 7) + 1} + ${(i % 13) + 3};\n');
				sb.add('  for (let k = 0; k < 3; k++) { a_${i} = (a_${i} + k * ${(i % 5) + 2}) ^ (a_${i} >> 1); }\n');
				sb.add('  const o_${i} = { x: a_${i}, y: ${i + 1}, tag: "item_${i}" };\n');
				sb.add('  total += o_${i}.x + o_${i}.y;\n');
				sb.add('}\n');
			}
			sb.add("return total;\n})()");
			var bigSrc = sb.toString();

			try {
				var url = "https://cdn.example.test/bundle.js";
				var etag = "W/\"bundle-40kb-v1\"";

				// Cold compile timing (disk cache disabled)
				BytecodeCache.setDir(null);
				var t0 = haxe.Timer.stamp();
				var coldOut = "";
				for (_ in 0...10) {
					var fn = Eval.compile(bigSrc, Parser.SCRIPT, url, etag);
					if (coldOut == "") coldOut = Std.string(Run.call(fn, fn.code, Run.currentGlobal(), [], helder.js.Lib.undef()));
				}
				var coldMs = (haxe.Timer.stamp() - t0) * 1000.0;

				// Prime disk cache
				BytecodeCache.setDir(tmpDir);
				BytecodeCache.clear();
				BytecodeCache.resetStats();
				Eval.compile(bigSrc, Parser.SCRIPT, url, etag);
				equals(BytecodeCache.stores, 1);

				// Warm disk-cache-hit timing
				var t1 = haxe.Timer.stamp();
				var warmOut = "";
				for (_ in 0...10) {
					var fn = Eval.compile(bigSrc, Parser.SCRIPT, url, etag);
					if (warmOut == "") warmOut = Std.string(Run.call(fn, fn.code, Run.currentGlobal(), [], helder.js.Lib.undef()));
				}
				var warmMs = (haxe.Timer.stamp() - t1) * 1000.0;

				equals(warmOut, coldOut);
				equals(BytecodeCache.hits, 10);
				var speedup = warmMs > 0.001 ? coldMs / warmMs : 999.0;
				Sys.println('  [BytecodeCache bench] 10x ${Std.int(bigSrc.length / 1024)}KB bundle: cold=${Math.round(coldMs * 10) / 10}ms, cacheHit=${Math.round(warmMs * 10) / 10}ms (${Math.round(speedup * 10) / 10}x faster)');
				equals(warmMs < coldMs, true);

				BytecodeCache.clear();
				try sys.FileSystem.deleteDirectory(tmpDir) catch (_:Dynamic) {}
			} catch (e:Dynamic) {
				BytecodeCache.clear();
				try sys.FileSystem.deleteDirectory(tmpDir) catch (_:Dynamic) {}
				BytecodeCache.setDir(prevDir);
				throw e;
			}
			BytecodeCache.setDir(prevDir);
		});
		#end
	});
}
