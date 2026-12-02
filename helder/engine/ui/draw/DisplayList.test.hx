package helder.engine.ui.draw;

import helder.tools.test.Test;
import helder.engine.ui.Canvas;

// A list holding a layer split (DisplayList.split): what is drawn after the
// layer where it can be, and what overlaps that, over it; the rest below
// it, kept in the list's tiles
function tests() {
	describe("DisplayList", () -> {
		test("split: over a layer where it reaches it, below elsewhere", () -> {
			var list = new DisplayList(), l = new Layer(null, false);
			l.reach = [0, 0, 50, 50];
			list.begin();
			list.rect(0, 0, 200, 200, 0, 0xFFFFFFFF, 0, 0);
			list.layer(l, false);
			// (in its reach; beside it, over what is; apart)
			list.rect(40, 40, 20, 20, 0, 0xFF0000FF, 0, 0);
			list.rect(55, 55, 10, 10, 0, 0xFF00FF00, 0, 0);
			list.rect(100, 100, 20, 20, 0, 0xFFFF0000, 0, 0);
			list.done();
			list.split();
			equals([drawn(list, 0), drawn(list, 1), drawn(list, -1)], [[2, 0], [2, 1], [4, 1]]);
		});
		test("split: a clip keeps what it cuts away below", () -> {
			var list = new DisplayList(), l = new Layer(null, false);
			l.reach = [0, 0, 50, 50];
			list.begin();
			list.layer(l, false);
			list.pushClip(60, 0, 100, 100, 0);
			list.rect(0, 0, 200, 20, 0, 0xFF0000FF, 0, 0);
			list.popClip();
			list.done();
			list.split();
			// (its clip's two calls each way, its rectangle below)
			equals([drawn(list, 0), drawn(list, 1)], [[3, 0], [2, 1]]);
		});
	});
}

// (the calls a replay of what place draws makes, and the layers it meets)
private function drawn(list:DisplayList, place:Int):Array<Int> {
	var host = new Host(), into = new DisplayList(), w = new Walk();
	into.begin();
	w.all();
	w.host = host;
	w.place = place;
	list.replay(into, w);
	return [into.length, host.layers];
}

private class Host implements Walk.WalkHost {
	public var layers = 0;

	public function new() {}

	public function layer(l:Layer, c:Canvas, w:Walk)
		layers++;

	public function bars(n:Drawn, nw:Float, nh:Float, c:Canvas, w:Walk) {}

	public function first(n:Drawn, entering:Bool) {}

	public function flight(n:Drawn, x:Float, y:Float) {}

	public function flights(c:Canvas, w:Walk) {}
}
