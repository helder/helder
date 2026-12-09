package helder.js;

import helder.js.Shapes;
import helder.js.Values;
import helder.js.eval.Eval;
import helder.tools.test.Test;

// (in a function: the program's globals are every test's)
private function js(src:String):String {
	Seed.libInit();
	Seed.libInstallJson();
	Eval.install();
	return try Seed.consoleText(Eval.run("(() => {" + src + "})()")) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("Object.assign", () -> {
		test("a frozen source's copy is writable", () -> {
			equals(js('var f = Object.freeze({a: 1, b: 2, c: 3, d: 4, e: 5}), o = Object.assign({}, f);
				o.a = 9; delete o.b; o.z = 0; return JSON.stringify([o, f, Object.isFrozen(f), Object.keys(f), Object.entries(f)[4]])'),
				'[{"a":9,"c":3,"d":4,"e":5,"z":0},{"a":1,"b":2,"c":3,"d":4,"e":5},true,["a","b","c","d","e"],["e",5]]');
		});

		test("a frozen source whose shape is a dictionary", () -> {
			js("");
			var o:JsObject = Eval.run("({a: 1, b: 2})");
			o.shape = o.shape.dictionary();
			var copy:Dynamic = Eval.run("(o => { Object.freeze(o); Object.assign({}, o); var c = Object.assign({}, o); c.a = 3; return JSON.stringify([c, o, Object.keys(o)]) })");
			equals(Lib.call(copy, Lib.undef(), [o]), '[{"a":3,"b":2},{"a":1,"b":2},["a","b"]]');
			o.add("c", 4, Attr.READONLY | Attr.LOCKED, Shapes.KEYS, false);
			equals(Lib.call(copy, Lib.undef(), [o]), '[{"a":3,"b":2,"c":4},{"a":1,"b":2,"c":4},["a","b","c"]]');
		});

		test("an object below another, an instance", () -> {
			equals(js('var up = {a: 1}, o = Object.assign(Object.create(up), {a: 2, b: 3});
				class A { x = 0; m() {} }
				var i = Object.assign(new A, {x: 5, m: 7, y: 6});
				return JSON.stringify([o, up, i, typeof A.prototype.m])'), '[{"a":2,"b":3},{"a":1},{"x":5,"m":7,"y":6},"function"]');
		});

		test("setters and read-only properties above the target", () -> {
			equals(js('var log = [];
				class A { set x(v) { log.push(v) } }
				var a = Object.assign(new A, {x: 1, y: 2});
				var ro = Object.create(Object.freeze({z: 1})), threw = "";
				try { Object.assign(ro, {z: 2}) } catch (e) { threw = e.name }
				Object.defineProperty(A.prototype, "y", {set(v) { log.push("y" + v) }});
				Object.assign(new A, {y: 3});
				return JSON.stringify([log, Object.keys(a), threw])'), '[[1,"y3"],["y"],"TypeError"]');
		});

		test("a setter that changes the source", () -> {
			equals(js('var s = {a: 1, b: 2, c: 3}, t = {set a(v) { delete s.b; s.c = 4 }};
				Object.assign(t, s); return JSON.stringify([Object.keys(t), t.c])'), '[["a","c"],4]');
		});

		test("accessors, symbols and hidden keys of a source", () -> {
			equals(js('var k = Symbol(), s = {get a() { return 1 }, [k]: 2};
				Object.defineProperty(s, "h", {value: 3});
				var o = Object.assign({}, Object.freeze(s)); return JSON.stringify([o, o[k], "h" in o])'), '[{"a":1},2,false]');
		});

		test("__proto__ as a key sets the prototype", () -> {
			equals(js('var p = {q: 1}, o = Object.assign({}, JSON.parse(\'{"__proto__": {"q": 1}, "r": 2}\')); return JSON.stringify([Object.keys(o), o.q])'), '[["r"],1]');
		});
	});

	describe("JSON.parse", () -> {
		test("objects of shared, shorter, longer and other keys", () -> {
			var text = '[{"a":1,"b":{"a":2,"b":3}},{"a":4},{"a":5,"b":6,"c":7,"d":8,"e":9},{"a":0,"b":0,"c":0,"d":0,"e":1},{"a":1,"x":[{"a":2,"b":3}],"b":4},{"b":1,"a":2},{}]';
			equals(js('return JSON.stringify(JSON.parse(\'$text\'))'), text);
		});

		test("a key twice, an index, an escaped key", () -> {
			equals(js('return JSON.stringify(JSON.parse(\'[{"a":1,"b":2},{"a":1,"b":2,"a":3},{"a":1,"0":2},{"\\\\u0061":1,"b":5}]\'))'), '[{"a":1,"b":2},{"a":3,"b":2},{"0":2,"a":1},{"a":1,"b":5}]');
		});

		test("a reviver's sources", () -> {
			equals(js('var r = []; JSON.parse(\'[{"a":1,"b":2.0},{"a":3,"b":4.0}]\', (k, v, c) => { if (c.source) r.push(k + c.source); return v }); return r.join()'), 'a1,b2.0,a3,b4.0');
		});
	});

	describe("Proxy", () -> {
		test("a trap's result checked only against a fixed target property", () -> {
			Seed.libInstallProxy();
			equals(js('var t = {a: 1}; Object.defineProperty(t, "b", {value: 2}); var p = new Proxy(t, {get: (o, k) => 9, set: () => true});
				var r = [p.a, p.z]; try { p.b } catch (e) { r.push(e.name) } p.a = 3; try { p.b = 3; r.push("set") } catch (e) { r.push(e.name) } return r.join()'), '9,9,TypeError,TypeError');
			equals(js('var p = new Proxy([1], {get: () => 7}); return [p[0], p.length].join()'), '7,7');
		});
	});
}
