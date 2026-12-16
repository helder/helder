package helder.js.jit;

import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Code dependencies: optimized code records what it assumed, and a change to one of those things invalidates
// exactly the code that relied on it. Language-neutral: the frontend names each thing code can depend on by a
// small kind (< 8, its own numbering) and an id (>= 0, < 2^28), and calls invalidate when it changes.
//
// Each compiled body has a cell: a word outside the code (code is never written after it is installed), 0
// while the body is valid and 1 once something it depends on has changed. The body checks its cell where its
// assumptions could have changed since its last check: on entry and after each call that can change them,
// and deopts if it is set (a lazy deopt: the body stays installed, and every activation leaves at its next
// check). Its frontend's tiering then replaces it as after any deopt.
@:hxmc.unsafe(gc)
class Deps {
	static var lists:Map<Int, Array<Ptr>> = new Map(); // key -> the cells of the bodies that depend on it
	static var nLists:Int = 0; // (keys in lists: invalidate costs nothing while no code depends on anything)
	static var cur:Ptr = Ptr.nil(); // the cell of the body being compiled
	static var curKeys:Map<Int, Bool> = new Map();
	static var outer:Array<{cell:Ptr, keys:Map<Int, Bool>}> = []; // (a compile can start inside another)
	static var chunk:Ptr = Ptr.nil();
	static var chunkLeft:Int = 0;

	static inline function key(kind:Int, id:Int):Int return (id << 3) | kind;

	// A new cell, for the body about to be compiled: what that compile assumes (depend) until end is recorded
	// against it
	public static function begin():Ptr {
		if (!cur.isNull()) outer.push({cell: cur, keys: curKeys});
		if (chunkLeft == 0) {
			// (cells are never freed: an invalidated body may still be running, and lists keep their address)
			chunk = LibC.malloc((4096 : I64));
			Mem.zero(chunk, (4096 : I64));
			chunkLeft = 4096 >> 2;
		}
		cur = chunk;
		chunk = chunk.add(4);
		chunkLeft--;
		curKeys = new Map();
		return cur;
	}

	public static function end() {
		var o = outer.pop();
		cur = o != null ? o.cell : Ptr.nil();
		curKeys = o != null ? o.keys : new Map();
	}

	// The body being compiled relies on (kind, id) staying as it is now
	public static function depend(kind:Int, id:Int) {
		if (cur.isNull()) return;
		var k = key(kind, id);
		if (curKeys.exists(k)) return;
		curKeys.set(k, true);
		var l = lists.get(k);
		if (l == null) { l = []; lists.set(k, l); nLists++; }
		l.push(cur);
	}

	// (kind, id) changed: every body that relied on it is invalid from now on
	public static inline function invalidate(kind:Int, id:Int) {
		if (nLists > 0) invalidateKey(key(kind, id));
	}
	static function invalidateKey(k:Int) {
		var l = lists.get(k);
		if (l == null) return;
		lists.remove(k);
		nLists--;
		for (c in l) Mem.setI32(c, 0, 1);
	}

	public static inline function isValid(cell:Ptr):Bool return Mem.getI32(cell, 0) == 0;

	// The cell of the latest body compiled for the frontend's code `code` (its own id), so that a frontend can
	// stop entering a body once it is invalid
	static var codeCells:Map<Int, Ptr> = new Map();
	public static function setCodeCell(code:Int, cell:Ptr) codeCells.set(code, cell);
	public static function codeValid(code:Int):Bool {
		var c = codeCells.get(code);
		return c == null || isValid(c);
	}
}

// The JS engine's kinds of dependency (the frontend's numbering; it stays with the engine when Deps moves
// to the library)
class JsDep {
	public static inline var GLOBAL = 0; // id: a global (Ir.assumeGlobal): its value
	public static inline var SHAPE = 1; // id: a stable shape (Heap.assumeShapeStable): no object leaves it
	public static inline var FIELD = 2; // id: a field's owner (Heap.assumeFieldType): its type
	public static inline var PROTOS = 3; // id 0: every prototype object (Heap.protoEpoch): no property changes
}
