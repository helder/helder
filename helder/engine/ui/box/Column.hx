package helder.engine.ui.box;

import haxe.ds.Vector;

// A column of Fragments in pages: the first doubles up to a page (a small
// document's few fragments in a small one), then a page more each time,
// nothing copied (a long document's million fragments grew its columns by
// copying them, 219 MB of the HTML Standard's 1.3 GB a layout).
abstract Column<T>(Vector<Vector<T>>) {
	public static inline var SHIFT = 14;
	public static inline var PAGE = 1 << SHIFT;
	static inline var MASK = PAGE - 1;

	public inline function new()
		this = new Vector(0);

	@:arrayAccess inline function get(id:Int):T
		return this[id >> SHIFT][id & MASK];

	@:arrayAccess inline function set(id:Int, v:T):T
		return this[id >> SHIFT][id & MASK] = v;

	// (room for capacity slots: the first page grown, or pages added, the
	// table of pages made again; inline, each column's own: a Vector made where
	// T is not known is not a Float column's)
	public inline function grow(capacity:Int):Column<T> {
		var pages = capacity <= PAGE ? 1 : (capacity + MASK) >> SHIFT, table = this;
		if (pages != table.length) {
			table = new Vector<Vector<T>>(pages);
			Vector.blit(this, 0, table, 0, this.length);
		}
		if (capacity <= PAGE) {
			var was = this.length == 0 ? null : this[0], w = new Vector<T>(capacity);
			if (was != null) Vector.blit(was, 0, w, 0, was.length);
			table[0] = w;
		} else
			for (k in this.length...pages) table[k] = new Vector<T>(PAGE);
		return cast table;
	}
}
