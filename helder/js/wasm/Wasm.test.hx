package helder.js.wasm;

import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function evalJs(src:String):String {
	Seed.libInit();
	Seed.libInstallWebAssembly();
	Eval.install();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

private function uleb(n:Int):Array<Int> {
	var out:Array<Int> = [];
	var v = n;
	do {
		var b = v & 0x7F;
		v = v >>> 7;
		if (v != 0) b |= 0x80;
		out.push(b);
	} while (v != 0);
	return out;
}

private function sec(id:Int, payload:Array<Int>):Array<Int> {
	return [id].concat(uleb(payload.length)).concat(payload);
}

private function body(payload:Array<Int>):Array<Int> {
	return uleb(payload.length).concat(payload);
}

private function modBytes(sections:Array<Array<Int>>):String {
	var out = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];
	for (s in sections) out = out.concat(s);
	return "new Uint8Array([" + [for (b in out) Std.string(b & 0xFF)].join(",") + "])";
}

private function name(s:String):Array<Int>
	return [s.length].concat([for (i in 0...s.length) s.charCodeAt(i)]);

function tests() {
	describe("WebAssembly Stage 1 (Decoder, Validator, Interpreter & JS API)", () -> {
		test("WebAssembly global, Error types, and validate()", () -> {
			equals(evalJs("typeof WebAssembly"), "object");
			equals(evalJs("typeof WebAssembly.Module"), "function");
			equals(evalJs("typeof WebAssembly.Instance"), "function");
			equals(evalJs("typeof WebAssembly.Memory"), "function");
			equals(evalJs("typeof WebAssembly.Table"), "function");
			equals(evalJs("typeof WebAssembly.Global"), "function");
			equals(evalJs("new WebAssembly.CompileError('x') instanceof Error"), "true");
			equals(evalJs("new WebAssembly.LinkError('x') instanceof Error"), "true");
			equals(evalJs("new WebAssembly.RuntimeError('x') instanceof Error"), "true");
			equals(evalJs("WebAssembly.validate(new Uint8Array([0,97,115,109,1,0,0,0]))"), "true");
			equals(evalJs("WebAssembly.validate(new Uint8Array([0,97,115,108,1,0,0,0]))"), "false");
			equals(evalJs("WebAssembly.validate(new Uint8Array([0,97,115]))"), "false");
		});

		test("i32 arithmetic, loops, br_if, and locals (sum 1..n)", () -> {
			var wasm = modBytes([
				sec(1, [2, 0x60, 2, 0x7f, 0x7f, 1, 0x7f, 0x60, 1, 0x7f, 1, 0x7f]),
				sec(3, [2, 0, 1]),
				sec(7, [2, 3, 0x61, 0x64, 0x64, 0, 0, 3, 0x73, 0x75, 0x6d, 0, 1]),
				sec(10, [2]
					.concat(body([0, 0x20, 0, 0x20, 1, 0x6a, 0x0b]))
					.concat(body([
						1, 2, 0x7f,
						0x03, 0x40,
						0x20, 1, 0x20, 2, 0x6a, 0x21, 1,
						0x20, 2, 0x41, 1, 0x6a, 0x22, 2,
						0x20, 0, 0x4c, 0x0d, 0,
						0x0b,
						0x20, 1, 0x0b
					])))
			]);
			var res = evalJs('
				const m = new WebAssembly.Module(' + wasm + ');
				const i = new WebAssembly.Instance(m);
				[i.exports.add(19, 23), i.exports.sum(100), WebAssembly.Module.exports(m).length].join(",");
			');
			equals(res, "42,5050,2");
		});

		test("i64 BigInt interop and f64 arithmetic", () -> {
			var wasm = modBytes([
				sec(1, [2, 0x60, 2, 0x7e, 0x7e, 1, 0x7e, 0x60, 2, 0x7c, 0x7c, 1, 0x7c]),
				sec(3, [2, 0, 1]),
				sec(7, [2, 4, 0x6d, 0x75, 0x6c, 0x36, 0, 0, 4, 0x68, 0x79, 0x70, 0x74, 0, 1]),
				sec(10, [2]
					.concat(body([0, 0x20, 0, 0x20, 1, 0x7e, 0x0b]))
					.concat(body([0, 0x20, 0, 0x20, 0, 0xa2, 0x20, 1, 0x20, 1, 0xa2, 0xa0, 0x9f, 0x0b])))
			]);
			var res = evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				const big = inst.exports.mul6(1000000000n, 3000000000n);
				const h = inst.exports.hypt(3, 4);
				String(big) + "," + String(h);
			');
			equals(res, "3000000000000000000,5");
		});

		test("Memory, grow() buffer detachment, linear memory load/store, and host imports", () -> {
			var wasm = modBytes([
				sec(1, [2, 0x60, 1, 0x7f, 1, 0x7f, 0x60, 2, 0x7f, 0x7f, 1, 0x7f]),
				sec(2, [
					2,
					3, 0x65, 0x6e, 0x76, 2, 0x63, 0x62, 0, 0,
					3, 0x65, 0x6e, 0x76, 3, 0x6d, 0x65, 0x6d, 2, 0, 1
				]),
				sec(3, [1, 1]),
				sec(7, [1, 3, 0x72, 0x75, 0x6e, 0, 1]),
				sec(10, [1].concat(body([
					0,
					0x20, 0, 0x20, 1, 0x36, 2, 0,
					0x20, 0, 0x28, 2, 0,
					0x10, 0,
					0x0b
				])))
			]);
			var res = evalJs('
				const mem = new WebAssembly.Memory({ initial: 1, maximum: 4 });
				const oldBuf = mem.buffer;
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '), {
					env: { cb: x => x * 2 + 1, mem }
				});
				const r = inst.exports.run(16, 20);
				const readBack = new Int32Array(mem.buffer)[4];
				const prevPages = mem.grow(1);
				const detached = oldBuf.byteLength === 0;
				const newLen = mem.buffer.byteLength;
				[r, readBack, prevPages, detached, newLen].join(",");
			');
			equals(res, "41,20,1,true,131072");
		});

		test("Traps throw WebAssembly.RuntimeError (div by zero, OOB memory)", () -> {
			var wasm = modBytes([
				sec(1, [2, 0x60, 2, 0x7f, 0x7f, 1, 0x7f, 0x60, 1, 0x7f, 1, 0x7f]),
				sec(3, [2, 0, 1]),
				sec(5, [1, 0, 1]),
				sec(7, [2, 3, 0x64, 0x69, 0x76, 0, 0, 4, 0x6c, 0x6f, 0x61, 0x64, 0, 1]),
				sec(10, [2]
					.concat(body([0, 0x20, 0, 0x20, 1, 0x6d, 0x0b]))
					.concat(body([0, 0x20, 0, 0x28, 2, 0, 0x0b])))
			]);
			var res = evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				let divTrap = false, oobTrap = false;
				try { inst.exports.div(10, 0); } catch (e) { divTrap = e instanceof WebAssembly.RuntimeError; }
				try { inst.exports.load(65536); } catch (e) { oobTrap = e instanceof WebAssembly.RuntimeError; }
				String(divTrap) + "," + String(oobTrap);
			');
			equals(res, "true,true");
		});

		test("Global (mutable/immutable), Table, call_indirect, and br_table", () -> {
			// Global: 0=mut i32 init 10
			// Table: 0=funcref min 2, elem active [0, 1]
			// Func 0: ()->i32 = global.get 0 + 1 -> global.set 0; global.get 0
			// Func 1: ()->i32 = 99
			// Func 2: (i32)->i32 = call_indirect type 0 table 0
			// Func 3: (i32)->i32 = br_table [0, 1] default 2 -> returns 10, 20, or 30
			var wasm = modBytes([
				sec(1, [2, 0x60, 0, 1, 0x7f, 0x60, 1, 0x7f, 1, 0x7f]),
				sec(3, [4, 0, 0, 1, 1]),
				sec(4, [1, 0x70, 0, 2]),
				sec(6, [1, 0x7f, 1, 0x41, 10, 0x0b]),
				sec(7, [
					3,
					4, 0x63, 0x61, 0x6c, 0x6c, 0, 2,
					2, 0x62, 0x74, 0, 3,
					1, 0x67, 3, 0
				]),
				sec(9, [1, 0, 0x41, 0, 0x0b, 2, 0, 1]),
				sec(10, [4]
					.concat(body([0, 0x23, 0, 0x41, 1, 0x6a, 0x24, 0, 0x23, 0, 0x0b]))
					.concat(body([0, 0x41, 0xe3, 0x00, 0x0b]))
					.concat(body([0, 0x20, 0, 0x11, 0, 0, 0x0b]))
					.concat(body([
						0,
						0x02, 0x40,
						0x02, 0x40,
						0x02, 0x40,
						0x20, 0, 0x0e, 2, 0, 1, 2,
						0x0b, 0x41, 10, 0x0f,
						0x0b, 0x41, 20, 0x0f,
						0x0b, 0x41, 30, 0x0b
					])))
			]);
			var res = evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				const r0 = inst.exports.call(0);
				const r1 = inst.exports.call(0);
				const r2 = inst.exports.call(1);
				const g = inst.exports.g.value;
				const b0 = inst.exports.bt(0);
				const b1 = inst.exports.bt(1);
				const b2 = inst.exports.bt(5);
				[r0, r1, r2, g, b0, b1, b2].join(",");
			');
			equals(res, "11,12,99,12,10,20,30");
		});
	});

	describe("WebAssembly Stage 2 (ARM64 / x86_64 Baseline JIT Parity & Speedup)", () -> {
		test("Hot i32 loop + memory sum match interpreter bit-for-bit and run on native JIT", () -> {
			var wasm = modBytes([
				sec(1, [1, 0x60, 1, 0x7f, 1, 0x7f]),
				sec(3, [2, 0, 0]),
				sec(5, [1, 0, 1]),
				sec(7, [
					3,
					3, 0x6d, 0x65, 0x6d, 2, 0,
					4, 0x6c, 0x6f, 0x6f, 0x70, 0, 0,
					6, 0x6d, 0x65, 0x6d, 0x73, 0x75, 0x6d, 0, 1
				]),
				sec(10, [2]
					.concat(body([
						1, 2, 0x7f,
						0x03, 0x40,
						0x20, 1, 0x20, 2, 0x6a, 0x21, 1,
						0x20, 2, 0x41, 1, 0x6a, 0x22, 2,
						0x20, 0, 0x4c, 0x0d, 0,
						0x0b,
						0x20, 1, 0x0b
					]))
					.concat(body([
						1, 2, 0x7f,
						0x03, 0x40,
						0x20, 2, 0x20, 0, 0x48,
						0x04, 0x40,
						0x20, 1, 0x20, 2, 0x41, 2, 0x74, 0x28, 2, 0, 0x6a, 0x21, 1,
						0x20, 2, 0x41, 1, 0x6a, 0x21, 2,
						0x0c, 1,
						0x0b,
						0x0b,
						0x20, 1, 0x0b
					])))
			]);
			var beforeJit = WasmJit.compiledCount;
			WasmJit.enabled = false;
			var t0 = haxe.Timer.stamp();
			var interpRes = evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				const arr = new Int32Array(inst.exports.mem.buffer);
				for (let i = 0; i < 1000; i++) arr[i] = i + 1;
				const a = inst.exports.loop(500000);
				const b = inst.exports.memsum(1000);
				a + "," + b;
			');
			var interpMs = Math.round((haxe.Timer.stamp() - t0) * 1000);

			WasmJit.enabled = true;
			var jitRes = evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				const arr = new Int32Array(inst.exports.mem.buffer);
				for (let i = 0; i < 1000; i++) arr[i] = i + 1;
				let a = 0, b = 0;
				for (let k = 0; k < 6; k++) {
					a = inst.exports.loop(500000);
					b = inst.exports.memsum(1000);
				}
				a + "," + b;
			');
			var t1 = haxe.Timer.stamp();
			evalJs('
				const inst = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '));
				for (let k = 0; k < 4; k++) inst.exports.loop(10);
				inst.exports.loop(500000);
			');
			var jitMs = Math.round((haxe.Timer.stamp() - t1) * 1000);
			Sys.println('  [Wasm JIT bench] loop(500k): interp=${interpMs}ms, jit=${jitMs}ms, compiled=${WasmJit.compiledCount}');
			equals(jitRes, interpRes);
			#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
			equals(WasmJit.compiledCount >= beforeJit + 2, true);
			#end
		});
	});

	describe("WebAssembly 3.0 and its JS API", () -> {
		test("exceptions are caught by tag, thrown to scripts and back", () -> {
			var wasm = modBytes([
				sec(1, [3, 0x60, 1, 0x7f, 0, 0x60, 1, 0x7f, 1, 0x7f, 0x60, 0, 0]),
				sec(2, [2].concat(name("m")).concat(name("t")).concat([4, 0, 0]).concat(name("m")).concat(name("f")).concat([0, 2])),
				sec(3, [3, 1, 1, 0]),
				sec(7, [3].concat(name("old")).concat([0, 1]).concat(name("table")).concat([0, 2]).concat(name("raise")).concat([0, 3])),
				sec(10, [3]
					.concat(body([0, 0x06, 0x7f, 0x10, 0, 0x41, 0, 0x07, 0, 0x41, 1, 0x6a, 0x19, 0x41, 0x7f, 0x0b, 0x0b]))
					.concat(body([0, 0x02, 0x7f, 0x1f, 0x40, 1, 0, 0, 0, 0x20, 0, 0x08, 0, 0x0b, 0x41, 5, 0x0b, 0x0b]))
					.concat(body([0, 0x20, 0, 0x08, 0, 0x0b])))
			]);
			equals(evalJs('
				const t = new WebAssembly.Tag({parameters: ["i32"]});
				let thrown = new WebAssembly.Exception(t, [41]);
				const f = () => { throw thrown };
				const {old, table, raise} = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + '), {m: {t, f}}).exports;
				const out = [old(0)];
				thrown = "text";
				out.push(old(0), table(7));
				try { raise(9) } catch (e) { out.push(e instanceof WebAssembly.Exception, e.is(t), e.getArg(t, 0)) }
				out.join(",");
			'), "42,-1,7,true,true,9");
		});

		test("structs cross into scripts as opaque objects", () -> {
			var wasm = modBytes([
				sec(1, [3, 0x5f, 1, 0x7f, 1, 0x60, 1, 0x7f, 1, 0x64, 0, 0x60, 1, 0x63, 0, 1, 0x7f]),
				sec(3, [2, 1, 2]),
				sec(7, [2].concat(name("make")).concat([0, 0]).concat(name("read")).concat([0, 1])),
				sec(10, [2]
					.concat(body([0, 0x20, 0, 0xfb, 0, 0, 0x0b]))
					.concat(body([0, 0x20, 0, 0xfb, 2, 0, 0, 0x0b])))
			]);
			equals(evalJs('
				const {make, read} = new WebAssembly.Instance(new WebAssembly.Module(' + wasm + ')).exports;
				const name = f => { try { return f() } catch (e) { return e.name } };
				const o = make(5);
				[read(o), name(() => read({})), name(() => read(null)), name(() => o.x = 1), Object.getPrototypeOf(o)].join(",");
			'), "5,TypeError,RuntimeError,TypeError,");
		});

		test("js-string functions and WebAssembly.Function", () -> {
			var wasm = modBytes([
				sec(1, [1, 0x60, 1, 0x6f, 1, 0x7f]),
				sec(2, [1].concat(name("wasm:js-string")).concat(name("length")).concat([0, 0])),
				sec(7, [1].concat(name("length")).concat([0, 0]))
			]);
			equals(evalJs('
				const m = new WebAssembly.Module(' + wasm + ', {builtins: ["js-string"]});
				const {length} = new WebAssembly.Instance(m).exports;
				const add = new WebAssembly.Function({parameters: ["i32", "i32"], results: ["i32"]}, (a, b) => a + b + 0.5);
				let error; try { length(1) } catch (e) { error = e.name }
				[WebAssembly.Module.imports(m).length, length("four"), error, add(1, "2"), add.type().results, length instanceof WebAssembly.Function].join(",");
			'), "0,4,RuntimeError,3,i32,true");
		});

		test("a memory\'s resizable buffer grows with it", () -> {
			equals(evalJs('
				const m = new WebAssembly.Memory({initial: 1, maximum: 4}), fixed = m.buffer, b = m.toResizableBuffer();
				b.resize(131072);
				m.grow(1);
				const name = f => { try { f() } catch (e) { return e.name } };
				[fixed.byteLength, b.byteLength, b.maxByteLength, m.buffer === b, name(() => b.resize(65536)), name(() => b.transfer())].join(",");
			'), "0,196608,262144,true,RangeError,TypeError");
		});

		test("a truncated module is a CompileError", () -> {
			equals(evalJs('WebAssembly.validate(' + modBytes([[0]]) + ')'), "false");
		});
	});
}
