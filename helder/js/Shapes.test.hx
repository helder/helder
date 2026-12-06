package helder.js;

import helder.js.Shapes;
import helder.js.Values;
import helder.js.Sites;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function evalText(src:String):String {
	Seed.libInit();
	Seed.libInstallAll();
	Eval.install();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("Shapes and inline slots", () -> {
		test("shape sharing and transition tree reuse (inline, flat array, and map)", () -> {
			Seed.libInit();
			var root = Shapes.root();

			// Single linear chain: identical property sequences share the exact same Shape
			var a1 = new JsObject(Builtins.ObjectProto);
			a1.shape = root;
			a1.setOwn("x", 1);
			a1.setOwn("y", 2);
			a1.setOwn("z", 3);

			var a2 = new JsObject(Builtins.ObjectProto);
			a2.shape = root;
			a2.setOwn("x", 10);
			a2.setOwn("y", 20);
			a2.setOwn("z", 30);

			equals(a1.shape == a2.shape, true);
			equals(a1.slots == null, true);
			equals(a2.slots == null, true);
			equals(a1.getOwn("x"), 1);
			equals(a1.getOwn("y"), 2);
			equals(a1.getOwn("z"), 3);
			equals(a2.getOwn("x"), 10);
			equals(a2.getOwn("y"), 20);
			equals(a2.getOwn("z"), 30);

			// Branching transitions: 1st inline, 2nd..7th flat array, 8th+ promoted to Map
			var branches:Array<Shape> = [];
			for (i in 0...12) {
				var k = "k" + i;
				var s = root.with(k, 0, Shapes.KEYS, false);
				equals(s != null, true);
				branches.push(s);
			}
			// Re-querying every branch returns the exact same Shape instance
			for (i in 0...12) {
				var s2 = root.with("k" + i, 0, Shapes.KEYS, false);
				equals(s2 == branches[i], true);
			}
			// Same key with different attributes gets a distinct shape and is also reused
			var ro = root.with("k0", Attr.READONLY, Shapes.KEYS, false);
			equals(ro != null, true);
			equals(ro != branches[0], true);
			equals(root.with("k0", Attr.READONLY, Shapes.KEYS, false) == ro, true);
		});

		test("inline slots up to capacity and overflow to backing array", () -> {
			Seed.libInit();
			var o = new JsObject(Builtins.ObjectProto);
			equals(o.slots == null, true);

			// Fill inline slots 0..3: slots array stays null
			o.setOwn("a", 10);
			o.setOwn("b", 20);
			o.setOwn("c", 30);
			o.setOwn("d", 40);
			equals(o.slots == null, true);
			equals(o.s0, 10);
			equals(o.s1, 20);
			equals(o.s2, 30);
			equals(o.s3, 40);

			// 5th property overflows into slots[0]
			o.setOwn("e", 50);
			equals(o.slots != null, true);
			equals(o.slots.length, 1);
			equals(o.getOwn("e"), 50);

			// More overflow properties
			o.setOwn("f", 60);
			o.setOwn("g", 70);
			equals(o.slots.length, 3);
			equals(o.getOwn("a"), 10);
			equals(o.getOwn("d"), 40);
			equals(o.getOwn("e"), 50);
			equals(o.getOwn("f"), 60);
			equals(o.getOwn("g"), 70);

			// Overwriting inline and overflow slots preserves shape and values
			var sBefore = o.shape;
			o.writeOwn("b", 200);
			o.writeOwn("f", 600);
			equals(o.shape == sBefore, true);
			equals(o.getOwn("b"), 200);
			equals(o.getOwn("f"), 600);
		});

		test("deletion rollback, dictionary compaction, and re-addition", () -> {
			Seed.libInit();
			var o = new JsObject(Builtins.ObjectProto);
			o.setOwn("a", 1);
			o.setOwn("b", 2);
			o.setOwn("c", 3);
			o.setOwn("d", 4);
			var s4 = o.shape;
			o.setOwn("e", 5);
			equals(o.slots != null, true);

			// Deleting last property rolls back to parent shape and frees overflow slots
			o.removeOwn("e");
			equals(o.shape == s4, true);
			equals(o.slots == null, true);
			equals(o.hasOwn("e"), false);

			// Deleting last inline property clears its inline slot and rolls back
			o.removeOwn("d");
			equals(o.s3 == null, true);
			equals(o.hasOwn("d"), false);

			// Re-adding restores the shared shape
			o.setOwn("d", 44);
			equals(o.shape == s4, true);
			equals(o.getOwn("d"), 44);

			// Non-last deletion enters dictionary mode and compacts across inline + overflow slots
			var d = new JsObject(Builtins.ObjectProto);
			for (i in 0...11) d.setOwn("p" + i, i * 10);
			equals(d.slots != null, true);
			equals(d.slots.length, 7);

			// Delete 8 properties (triggers compaction at deleted == 8, leaving 3 surviving -> inline only!)
			for (i in 0...8) d.removeOwn("p" + i);
			equals(d.shape.dict, true);
			equals(d.slots == null, true);
			equals(d.s3 == null, true);
			equals(d.getOwn("p8"), 80);
			equals(d.getOwn("p9"), 90);
			equals(d.getOwn("p10"), 100);

			// Re-add previously deleted properties after compaction (4th stays inline, 5th overflows)
			d.setOwn("p0", 999);
			equals(d.getOwn("p0"), 999);
			equals(d.slots == null, true);
			d.setOwn("p1", 1000);
			equals(d.slots != null, true);
			equals(d.slots.length, 1);
			equals(d.getOwn("p1"), 1000);
		});

		test("defineProperty attributes, accessors, non-extensible, and key order in JS", () -> {
			// Inline + overflow defineProperty, readonly, accessor, non-extensible
			equals(evalText("
				var o = {a: 1, b: 2, c: 3, d: 4, e: 5};
				Object.defineProperty(o, 'b', { value: 22, writable: false });
				Object.defineProperty(o, 'f', { get() { return this.a + this.e }, enumerable: true, configurable: true });
				var err = false;
				try { (function() { 'use strict'; o.b = 99; })(); } catch (e) { err = e instanceof TypeError; }
				[o.a, o.b, o.e, o.f, err, Object.keys(o).join(',')].join('|');
			"), "1|22|5|6|true|a,b,c,d,e,f");

			// for..in, Object.keys, spread, JSON.stringify with inline, overflow, and deleted properties
			equals(evalText("
				var o = {a: 1, b: 2, c: 3};
				var copy = {...o};
				delete o.b;
				o.d = 4;
				o.e = 5;
				o.f = 6;
				var ks = [];
				for (var k in o) ks.push(k);
				[ks.join(','), Object.keys(copy).join(','), JSON.stringify(copy), JSON.stringify(o)].join('|');
			"), 'a,c,d,e,f|a,b,c|{"a":1,"b":2,"c":3}|{"a":1,"c":3,"d":4,"e":5,"f":6}');

			// Object.preventExtensions / seal / freeze with inline and overflow slots
			equals(evalText("
				var o = {x: 1, y: 2};
				Object.preventExtensions(o);
				var added = false;
				try { (function() { 'use strict'; o.z = 3; })(); } catch (e) { added = true; }
				o.x = 10;
				var f = Object.freeze({a: 1, b: 2, c: 3, d: 4, e: 5});
				var froze = false;
				try { (function() { 'use strict'; f.e = 99; })(); } catch (e) { froze = true; }
				[o.x, o.z === undefined, added, f.e, froze].join('|');
			"), "10|true|true|5|true");
		});

		test("monomorphic and polymorphic inline caches across inline and overflow slots", () -> {
			// Repeated object literal creation + monomorphic reads/writes + polymorphic reads/writes + ADD transitions
			equals(evalText("
				function makeFiber(tag, key, stateNode, child, sibling, returnFiber) {
					var f = {};
					f.tag = tag;
					f.key = key;
					f.stateNode = stateNode;
					f.child = child;
					f.sibling = sibling;
					f.returnFiber = returnFiber;
					return f;
				}
				function readAll(o) {
					return o.tag + o.key + o.stateNode + o.child + o.sibling + o.returnFiber;
				}
				var sum = 0;
				for (var i = 0; i < 200; i++) {
					var f = makeFiber(i, 1, 2, 3, 4, 5);
					f.tag += 1;
					f.returnFiber += 2;
					sum += readAll(f);
				}
				// Polymorphic site across 3 shapes (inline slot 0, inline slot 2, overflow slot 5)
				function getX(o) { return o.x; }
				function setX(o, v) { o.x = v; }
				var s1 = {x: 1, y: 2};
				var s2 = {a: 1, b: 2, x: 3};
				var s3 = {a: 1, b: 2, c: 3, d: 4, e: 5, x: 6};
				var psum = 0;
				for (var j = 0; j < 50; j++) {
					setX(s1, getX(s1) + 1);
					setX(s2, getX(s2) + 1);
					setX(s3, getX(s3) + 1);
					psum += getX(s1) + getX(s2) + getX(s3);
				}
				sum + '|' + s1.x + '|' + s2.x + '|' + s3.x + '|' + psum;
			"), "23500|51|53|56|4325");
		});
	});
}
