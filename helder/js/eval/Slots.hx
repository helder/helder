package helder.js.eval;

// The interpreter's stack of values: one index for all frames, a number in
// Nums (Tags true), anything else in Refs.
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// References on hxmc's shadow stack, which each collection scans: a store is
// a store, where one into a heap array (old after the first collection) goes
// through the write barrier. Segments hold them (Slots.with): the outermost
// call's, and more as calls get deep. Dead slots hold null or a valid
// reference, as the shadow stack's own.
abstract Refs(Ptr) {
	@:hxmc.unsafe public inline function new(p:Ptr) this = p;

	@:hxmc.unsafe public inline function ptr(i:Int):Ptr
		return this.add(i << 3);

	@:hxmc.unsafe @:arrayAccess inline function get(i:Int):Dynamic
		return Mem.getRefAt(this, 0, i);

	@:hxmc.unsafe @:arrayAccess inline function set(i:Int, v:Dynamic):Dynamic {
		Mem.setRef(this, i << 3, v);
		return v;
	}
}

abstract Nums(Ptr) {
	@:hxmc.unsafe public inline function new(p:Ptr) this = p;

	@:hxmc.unsafe public inline function ptr(i:Int):Ptr
		return this.add(i << 3);

	@:hxmc.unsafe @:arrayAccess inline function get(i:Int):Float
		return Mem.getF64At(this, 0, i);

	@:hxmc.unsafe @:arrayAccess inline function set(i:Int, v:Float):Float {
		Mem.setF64At(this, 0, i, v);
		return v;
	}
}

abstract Tags(Ptr) {
	@:hxmc.unsafe public inline function new(p:Ptr) this = p;

	@:hxmc.unsafe public inline function ptr(i:Int):Ptr
		return this.add(i);

	@:hxmc.unsafe @:arrayAccess inline function get(i:Int):Bool
		return Mem.getU8At(this, 0, i) != 0;

	@:hxmc.unsafe @:arrayAccess inline function set(i:Int, v:Bool):Bool {
		Mem.setU8At(this, 0, i, v ? 1 : 0);
		return v;
	}
}

@:hxmc.unsafe(gc)
class Slots {
	static inline var FIRST = 2048;
	static inline var NEXT = 8192;
	// (all segments': memory is only used where it is reached)
	static inline var MAX = 1 << 20;
	// (the slots past any frame's: compiled code's own windows end before it)
	public static inline var LIMIT = MAX;

	public static var refs:Refs = new Refs(Ptr.nil());
	public static final nums:Nums = new Nums(LibC.malloc(MAX * 8));
	public static final tags:Tags = new Tags(LibC.malloc(MAX));
	// (the index the segment ends before: 0 where no code runs)
	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.export("helder_slots_end")
	#end
	public static var end = 0;

	// Runs f with room for n slots from `top` on. The shadow stack's top is
	// moved past them for the call; leaving, returned or thrown, moves it back.
	public static function with(top:Int, n:Int, f:() -> Dynamic):Dynamic {
		var size = end == 0 ? FIRST : NEXT;
		if (size < n) size = n;
		if (top + size > MAX) Lib.error("RangeError", "Maximum call stack size exceeded");
		var wasRefs = refs, wasEnd = end;
		var at = Mem.tlsGet("rt_sp"), next = at.add(size * 8);
		Mem.tlsSet("rt_sp", next);
		if (Mem.tlsGet("rt_sp_hw").ult(next)) Mem.tlsSet("rt_sp_hw", next);
		refs = new Refs(at.add(-top * 8));
		end = top + size;
		var r:Dynamic = null, error:Dynamic = null, thrown = false;
		try r = f() catch (e:Dynamic) {
			error = e;
			thrown = true;
		}
		Mem.tlsSet("rt_sp", at);
		refs = wasRefs;
		end = wasEnd;
		if (thrown) throw error;
		return r;
	}

	// (a frame's slots when no code runs: nothing here, where they are the shadow stack's again)
	public static inline function clear(from:Int, n:Int):Void {}
}
#else
import haxe.ds.Vector;

typedef Refs = Vector<Dynamic>;
typedef Nums = Vector<Float>;
typedef Tags = Vector<Bool>;

class Slots {
	static inline var MAX = 1 << 17;
	public static inline var LIMIT = MAX;

	public static final refs:Refs = new Vector<Dynamic>(MAX);
	public static final nums:Nums = new Vector<Float>(MAX);
	public static final tags:Tags = new Vector<Bool>(MAX);
	public static var end = 0;

	public static function with(top:Int, n:Int, f:() -> Dynamic):Dynamic {
		if (top + n > MAX) Lib.error("RangeError", "Maximum call stack size exceeded");
		var was = end;
		end = MAX;
		var r:Dynamic = try f() catch (e:Dynamic) {
			end = was;
			throw e;
		}
		end = was;
		return r;
	}

	public static function clear(from:Int, n:Int):Void
		for (i in from...from + n) refs[i] = null;
}
#end
