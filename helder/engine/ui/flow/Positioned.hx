package helder.engine.ui.flow;

import helder.engine.ui.box.Box;

// The absolutely positioned boxes waiting for their containing block
// (CSS 2.1 §10.1: the nearest positioned ancestor's padding box, else the
// initial containing block): each with its static position, in the
// fragment of the block it would have been in (§10.3.7's and §10.6.4's
// static position).
class Positioned {
	public final boxes:Array<Box> = [];
	public final fragments:Array<Int> = [];
	public final xs:Array<Float> = [];
	public final ys:Array<Float> = [];
	// (a static place aligned in an area: its left and top x and y, its size, the fractions of the room
	// left across and down: a flex container's child's, by justify-content and align-self; null: none)
	public final aligns:Array<Null<Array<Float>>> = [];

	static final pool:Array<Positioned> = [];

	public function new() {}

	public static inline function take():Positioned {
		var p = pool.pop();
		return p != null ? p : new Positioned();
	}

	public function give() {
		truncate(0);
		if (pool.length < 64) pool.push(this);
	}

	public function add(box:Box, fragment:Int, x:Float, y:Float, ?align:Array<Float>) {
		boxes.push(box);
		fragments.push(fragment);
		xs.push(x);
		ys.push(y);
		aligns.push(align);
	}

	public function truncate(length:Int) {
		boxes.resize(length);
		fragments.resize(length);
		xs.resize(length);
		ys.resize(length);
		aligns.resize(length);
	}
}
