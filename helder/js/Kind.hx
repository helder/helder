package helder.js;

// What a value is by its header, where Std.isOfType with a basic type is a call of the runtime's.
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.rt.Types;
import hxmc.unsafe.Mem;

class Kind {
	@:hxmc.unsafe static inline function of(v:Dynamic):Int
		return Mem.getU16(Mem.addr(v), -8);

	public static inline function number(v:Dynamic):Bool
		return !Lib.same(v, null) && of(v) & ~1 == Types.T_BOXINT;

	public static inline function bool(v:Dynamic):Bool
		return !Lib.same(v, null) && of(v) == Types.T_BOXBOOL;

	public static inline function string(v:Dynamic):Bool
		return !Lib.same(v, null) && of(v) & ~1 == Types.T_STRING;

	// (v a number: a JS one is a Float, a built-in may give an Int)
	@:hxmc.unsafe public static inline function float(v:Dynamic):Float
		return of(v) == Types.T_BOXFLOAT ? Mem.getF64(Mem.addr(v), 0) : Mem.getI32(Mem.addr(v), 0);
}
#else
class Kind {
	public static inline function number(v:Dynamic):Bool return Std.isOfType(v, Float);

	public static inline function bool(v:Dynamic):Bool return Std.isOfType(v, Bool);

	public static inline function string(v:Dynamic):Bool return Std.isOfType(v, String);

	public static inline function float(v:Dynamic):Float return v;
}
#end
