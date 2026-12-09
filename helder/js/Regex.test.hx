package helder.js;

import helder.js.eval.Eval;
import helder.tools.test.Test;

private function js(src:String):String {
	Seed.libInit();
	Seed.libInstallRegExpProperties();
	Seed.libInstallJson();
	Eval.install();
	return try Seed.text(Eval.run("JSON.stringify(" + src + ")")) catch (e:Dynamic) "threw " + Seed.text(Lib.get(e, "name"));
}

function tests() {
	describe("RegExp", () -> {
		test("captures restart with each iteration", () -> {
			equals(js("/(z)((a+)?(b+)?(c))*/.exec('zaacbbbcac')"), '["zaacbbbcac","z","ac","a",null,"c"]');
			equals(js("/(?:a*?)*?b/.exec('aab')"), '["aab"]');
			equals(js("/(?:a?){3}b/.exec('aab')"), '["aab"]');
		});
		test("lookbehind reads backwards", () -> {
			equals(js("/(?<=(\\d+)(\\d+))$/.exec('1053')"), '["","1","053"]');
			equals(js("/(?<!a)b/.exec('ab cb').index"), "4");
		});
		test("a long subject takes no stack", () -> equals(js("/^(?:a|b)*$/.test('ab'.repeat(200000))"), "true"));
		test("named groups, one name in two alternatives", () -> {
			equals(js("/(?<y>\\d+)-x|(?<y>z)/.exec('z').groups"), '{"y":"z"}');
			equals(js("/(?<a>.)(?<a>.)/"), "threw SyntaxError");
		});
		test("modifiers and case", () -> {
			equals(js("['Ab', 'AB'].map(s => /(?i:a)b/.test(s))"), "[true,false]");
			equals(js("[/[^x]/iu.test('X'), /\\u212a/i.test('k'), /\\u212a/iu.test('k')]"), "[false,false,true]");
		});
		test("v: set operations and strings", () -> {
			equals(js("/[\\p{L}--[a-z]]/v.exec('aB')"), '["B"]');
			equals(js("/^[\\q{abc|d}&&\\q{abc}]$/v.exec('abc')"), '["abc"]');
		});
		test("places passed over by what follows a match's first", () -> {
			equals(js("[/<script|<style|<link/i.test('<li><label><LINK>'), /<script|<style|<link/i.test('<li><label><lin')]"), "[true,false]");
			equals(js("['<lab', 'x<la', '<a'].map(s => s.search(/<(?:la|b)b/))"), "[0,-1,-1]");
			equals(js("'ab aab abb'.replace(/a{2}b|ab(?=b)/g, '-')"), '"ab - -b"');
			equals(js("'xay ab'.match(/a(?:b|)/g)"), '["a","ab"]');
		});
		test("a replaced exec is called, where built-ins can be", () ->
			equals(js("(() => { const r = /a/, e = RegExp.prototype.exec; RegExp.prototype.exec = () => null; try { return r.test('a') } catch (x) { return x.name } finally { RegExp.prototype.exec = e } })()"), Builtins.freezeBuiltins ? "true" : "false"));
	});
}
