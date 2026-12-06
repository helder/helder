package helder.engine.ui.box;

import helder.tools.test.Test;

// Fragments: a layout cached at one width keeps its children's places when
// a later layout at another width takes one of them, given back on reuse
function tests() {
	describe("Fragments", () -> {
		function children(f:Fragments, id:Int):Array<String> {
			var out = [], k = f.first(id);
			while (k >= 0) {
				out.push('$k@${f.x(k)},${f.y(k)}');
				k = f.next(k);
			}
			return out;
		}
		test("released: emptied, its columns let go, filled again from nothing", () -> {
			var f = new Fragments(), b = new Box(Block, null);
			for (k in 0...100) f.add(Fragments.BOX, b, k, 1);
			f.release();
			var id = f.add(Fragments.BOX, b, 7, 3);
			equals([f.count, id, Std.int(f.width(id)), Std.int(f.height(id)), @:privateAccess f.capacity], [1, 0, 7, 3, 64]);
		});
		test("a child taken by a later layout: the earlier one stale, given back whole", () -> {
			var f = new Fragments();
			var a = f.add(Fragments.BOX, null, 10, 10), b = f.add(Fragments.BOX, null, 10, 10);
			var narrow = f.add(Fragments.BOX, null, 100, 40);
			f.adopt(narrow, a, 0, 0);
			f.adopt(narrow, b, 0, 20);
			var wide = f.add(Fragments.BOX, null, 200, 20);
			f.adopt(wide, a, 0, 0);
			f.adopt(wide, b, 100, 0);
			equals(f.stale(narrow), true);
			equals(f.stale(wide), false);
			f.restore(narrow);
			equals(children(f, narrow), ['$a@0,0', '$b@0,20']);
			equals(f.parent(b), narrow);
			// (the later one now the one whose children were taken)
			equals(f.stale(wide), true);
			f.restore(wide);
			equals(children(f, wide), ['$a@0,0', '$b@100,0']);
		});
		test("a child placed in its parent again, or back from another: in its list once", () -> {
			var f = new Fragments();
			var a = f.add(Fragments.BOX, null, 10, 10), b = f.add(Fragments.BOX, null, 10, 10);
			var p = f.add(Fragments.BOX, null, 100, 40), q = f.add(Fragments.BOX, null, 100, 40);
			f.adopt(p, a, 0, 0);
			f.adopt(p, b, 0, 10);
			f.adopt(p, b, 0, 20);
			equals(children(f, p), ['$a@0,0', '$b@0,20']);
			f.adopt(q, b, 5, 5);
			f.adopt(p, b, 0, 30);
			equals(children(f, p), ['$a@0,0', '$b@0,30']);
			// (the one it was taken from stale, given back on reuse)
			equals(f.stale(q), true);
		});
		test("a stale fragment under a cached one: given back with it", () -> {
			var f = new Fragments();
			var c = f.add(Fragments.BOX, null, 10, 10);
			var row = f.add(Fragments.BOX, null, 100, 10), page = f.add(Fragments.BOX, null, 100, 10);
			f.adopt(row, c, 5, 0);
			f.adopt(page, row, 8, 8);
			var other = f.add(Fragments.BOX, null, 200, 10);
			f.adopt(other, c, 50, 0);
			equals(f.stale(page), true);
			f.restore(page);
			equals(children(f, row), ['$c@5,0']);
			equals(f.stale(row), false);
		});
	});
}
