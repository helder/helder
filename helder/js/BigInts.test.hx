package helder.js;

import helder.js.eval.Eval;
import helder.tools.test.Test;

private function js(src:String):String {
	Seed.libInit();
	Seed.libInstallBigInt();
	Eval.install();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("BigInt", () -> {
		test("global registration, toStringTag, and Groups", () -> {
			equals(Groups.named("bigint")?.installer, "BigInt");
			equals(js("typeof BigInt"), "function");
			equals(js("globalThis.BigInt === BigInt"), "true");
			equals(js("BigInt.prototype[Symbol.toStringTag]"), "BigInt");
			equals(js("Object.prototype.toString.call(BigInt(1))"), "[object BigInt]");
		});

		test("BigInt() conversions and typeof", () -> {
			equals(js("BigInt(0).toString()"), "0");
			equals(js("BigInt(42).toString()"), "42");
			equals(js("BigInt(-42).toString()"), "-42");
			equals(js("BigInt(true).toString()"), "1");
			equals(js("BigInt(false).toString()"), "0");
			equals(js("BigInt('42').toString()"), "42");
			equals(js("BigInt('  -42  ').toString()"), "-42");
			equals(js("BigInt('+123').toString()"), "123");
			equals(js("BigInt('').toString()"), "0");
			equals(js("BigInt('0xff').toString()"), "255");
			equals(js("BigInt('0XFF').toString()"), "255");
			equals(js("BigInt('0b101').toString()"), "5");
			equals(js("BigInt('0o77').toString()"), "63");
			equals(js("BigInt(BigInt(99)).toString()"), "99");
			equals(js("typeof BigInt(0)"), "bigint");
			equals(js("Boolean(BigInt(0))"), "false");
			equals(js("Boolean(BigInt(1))"), "true");
			equals(js("BigInt(42) === BigInt(42)"), "true");
			equals(js("BigInt(42) === BigInt(43)"), "false");
			equals(js("BigInt(42) === 42"), "false");
			equals(js("BigInt(42) == 42"), "true");
			equals(js("String(BigInt(42))"), "42");
		});

		test("constructor and conversion errors", () -> {
			equals(js("try { new BigInt(1); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { BigInt(1.5); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt(NaN); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt(Infinity); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt('abc'); 'ok' } catch (e) { e instanceof SyntaxError }"), "true");
			equals(js("try { BigInt('0x'); 'ok' } catch (e) { e instanceof SyntaxError }"), "true");
			equals(js("try { BigInt('-0xff'); 'ok' } catch (e) { e instanceof SyntaxError }"), "true");
			equals(js("try { BigInt(undefined); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { BigInt(null); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { BigInt(Symbol()); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("BigInt.asIntN and BigInt.asUintN", () -> {
			equals(js("BigInt.asIntN(8, BigInt(255)).toString()"), "-1");
			equals(js("BigInt.asIntN(8, BigInt(127)).toString()"), "127");
			equals(js("BigInt.asIntN(8, BigInt(128)).toString()"), "-128");
			equals(js("BigInt.asIntN(0, BigInt(1)).toString()"), "0");
			equals(js("BigInt.asIntN(64, BigInt(-1)).toString()"), "-1");
			equals(js("BigInt.asUintN(8, BigInt(-1)).toString()"), "255");
			equals(js("BigInt.asUintN(8, BigInt(256)).toString()"), "0");
			equals(js("BigInt.asUintN(16, BigInt(-1)).toString()"), "65535");
			equals(js("BigInt.asUintN(0, BigInt(1)).toString()"), "0");
			equals(js("try { BigInt.asIntN(-1, BigInt(1)); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt.asIntN(8, 255); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("prototype toString and valueOf", () -> {
			equals(js("BigInt(255).toString()"), "255");
			equals(js("BigInt(255).toString(16)"), "ff");
			equals(js("BigInt(-255).toString(16)"), "-ff");
			equals(js("BigInt(5).toString(2)"), "101");
			equals(js("BigInt(63).toString(8)"), "77");
			equals(js("BigInt(0).toString(16)"), "0");
			equals(js("BigInt('-9223372036854775808').toString(16)"), "-8000000000000000");
			equals(js("BigInt(42).valueOf() === BigInt(42)"), "true");
			equals(js("try { BigInt(1).toString(1); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt(1).toString(37); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { BigInt.prototype.valueOf.call(1); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { BigInt.prototype.toString.call(1); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("BigInt literal lexing", () -> {
			equals(js("0n"), "0");
			equals(js("123n"), "123");
			equals(js("0xffn"), "255");
			equals(js("0b101n"), "5");
			equals(js("0o77n"), "63");
			equals(js("1_000n"), "1000");
			equals(js("try { eval('1.5n'); 'ok' } catch (e) { e instanceof SyntaxError }"), "true");
			equals(js("try { eval('1e2n'); 'ok' } catch (e) { e instanceof SyntaxError }"), "true");
		});

		test("BigInt64Array, BigUint64Array, and DataView BigInt64 methods", () -> {
			Seed.libInit();
			Seed.libInstallTypedArrays();
			Seed.libInstallBigInt();
			Eval.install();
			equals(js("BigInt64Array.BYTES_PER_ELEMENT + ':' + BigUint64Array.BYTES_PER_ELEMENT"), "8:8");
			equals(js("const a = new BigInt64Array([BigInt(1), BigInt(-2), BigInt(3)]); a.length + ':' + a[0] + ':' + a[1] + ':' + a.at(-1)"), "3:1:-2:3");
			equals(js("const a = new BigInt64Array(3); a.fill(BigInt(7)); a.join(',')"), "7,7,7");
			equals(js("const a = new BigInt64Array([BigInt(3), BigInt(-1), BigInt(2)]); a.sort(); a.join(',')"), "-1,2,3");
			equals(js("const a = new BigInt64Array([BigInt(10), BigInt(20), BigInt(30)]); a.indexOf(BigInt(20)) + ':' + a.includes(BigInt(30)) + ':' + a.includes(20)"), "1:true:false");
			equals(js("const a = new BigInt64Array([BigInt(1), BigInt(2), BigInt(3)]); a.map(x => BigInt(Number(x) * 2)).join(',')"), "2,4,6");
			equals(js("try { new BigInt64Array(1)[0] = 1; 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { new BigInt64Array(new Int32Array(2)); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("const ab = new ArrayBuffer(16); const dv = new DataView(ab); dv.setBigInt64(0, BigInt(-42), true); dv.setBigUint64(8, BigInt(123456789), false); dv.getBigInt64(0, true).toString() + ':' + dv.getBigUint64(8, false).toString()"), "-42:123456789");
		});
	});
}
