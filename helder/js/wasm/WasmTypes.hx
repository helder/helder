package helder.js.wasm;

import haxe.ds.Vector;
import haxe.io.Bytes;
import helder.js.Buffers;
import helder.js.Buffers.JsBuffer;
import hxmc.I64;

// Core WebAssembly value types, module IR structures, and runtime store objects.
// Pure-Haxe, zero-dependency, tree-shaken under Groups "wasm".
class WasmTypes {
	// ValType encodings (match Wasm binary spec)
	public static inline var I32 = 0x7F;
	public static inline var I64 = 0x7E;
	public static inline var F32 = 0x7D;
	public static inline var F64 = 0x7C;
	public static inline var V128 = 0x7B;
	public static inline var FUNCREF = 0x70;
	public static inline var EXTERNREF = 0x6F;
	public static inline var ANYREF = 0x6E;
	public static inline var EQREF = 0x6D;
	public static inline var VOID = 0x40;
	public static inline var I8 = 0x78;
	public static inline var I16 = 0x77;
	public static inline var NOEXN = 0x74;
	public static inline var NOFUNC = 0x73;
	public static inline var NOEXTERN = 0x72;
	public static inline var NONE = 0x71;
	public static inline var I31 = 0x6C;
	public static inline var STRUCT = 0x6B;
	public static inline var ARRAYREF = 0x6A;
	public static inline var EXN = 0x69;

	// A reference type: an abstract heap type's byte, or CONCRETE and a defined
	// type's number (FuncType.id) from bit 10 on; NONNULL where null is not one.
	// OWN: a type of the group being decoded, its number its place in it.
	public static inline var NONNULL = 0x100;
	public static inline var CONCRETE = 0x200;
	public static inline var OWN = 1;

	// (FuncType.kind)
	public static inline var FUNC = 0;
	public static inline var STRUCTURE = 1;
	public static inline var ARRAY = 2;

	// (WasmGc.exec's, beside 0xFB's own)
	public static inline var REF_EQ = 31;
	public static inline var REF_AS_NON_NULL = 32;

	public static inline var PAGE_SIZE = 65536;
	public static inline var MAX_MEM_PAGES = 65536; // 4 GiB

	public static inline function isValType(b:Int):Bool
		return b >= V128 && b <= I32 || isRefType(b);

	public static inline function isRefType(b:Int):Bool
		return b >= EXN && b <= NOEXN || b >= NONNULL;

	public static inline function isNumType(b:Int):Bool {
		return b == I32 || b == I64 || b == F32 || b == F64;
	}

	public static function valTypeName(t:Int):String {
		return switch t {
			case I32: "i32";
			case I64: "i64";
			case F32: "f32";
			case F64: "f64";
			case V128: "v128";
			case FUNCREF: "funcref";
			case EXTERNREF: "externref";
			case ANYREF: "anyref";
			case EQREF: "eqref";
			case I31: "i31ref";
			case STRUCT: "structref";
			case ARRAYREF: "arrayref";
			case EXN: "exnref";
			case NONE: "nullref";
			case NOFUNC: "nullfuncref";
			case NOEXTERN: "nullexternref";
			case NOEXN: "nullexnref";
			case _: t < NONNULL ? "unknown" : t & NONNULL != 0 ? '(ref ${valTypeName(t & ~NONNULL)})' : 'type ${t >> 10}';
		};
	}

	public static function parseValType(name:String):Int {
		return switch name {
			case "i32": I32;
			case "i64": I64;
			case "f32": F32;
			case "f64": F64;
			case "anyfunc" | "funcref": FUNCREF;
			case "externref": EXTERNREF;
			case _: -1;
		};
	}
}

class WasmError {
	public final kind:String; // "compile" | "link" | "runtime"
	public final message:String;

	public function new(kind:String, message:String) {
		this.kind = kind;
		this.message = message;
	}

	public function toString():String
		return 'WasmError($kind): $message';
}

// A defined type: a function's, a struct's or an array's (its one field)
@:structInit
class FuncType {
	public var params:Array<Int>;
	public var results:Array<Int>;
	public var kind:Int = WasmTypes.FUNC;
	public var fields:Array<Int> = [];
	public var muts:Array<Bool> = [];
	// its supertype as a reference type (-1: none), and whether it may be one itself
	public var sup:Int = -1;
	public var open:Bool = false;
	public var id:Int = -1;

	public function ref():Int
		return id << 10 | WasmTypes.CONCRETE | WasmTypes.NONNULL;
}

// A function's registers as WasmGc reads them
class WasmFrame {
	public final slots:Vector<I64>;
	public final refs:Null<Vector<Dynamic>>;
	public final his:Null<Vector<I64>>;

	public function new(slots:Vector<I64>, refs:Null<Vector<Dynamic>>, his:Null<Vector<I64>>) {
		this.slots = slots;
		this.refs = refs;
		this.his = his;
	}
}

class WasmTag {
	public final type:FuncType;
	public var js:Dynamic = null;

	public function new(type:FuncType)
		this.type = type;
}

@:structInit
class Limits {
	public var min:Int;
	public var max:Null<Int>;
	public var is64:Null<Bool> = null;
}

@:structInit
class TableType {
	public var elemType:Int;
	public var limits:Limits;
	public var init:Null<ConstExpr> = null;
}

@:structInit
class GlobalType {
	public var valType:Int;
	public var mutable:Bool;
}

@:structInit
class ImportDesc {
	public var module:String;
	public var name:String;
	public var kind:Int; // 0=func, 1=table, 2=mem, 3=global, 4=tag
	public var typeIdx:Int;
	public var tableType:Null<TableType> = null;
	public var memLimits:Null<Limits> = null;
	public var globalType:Null<GlobalType> = null;
	// (a string constant or a js-string function: the engine's, not the imports object's)
	public var builtin:Dynamic = null;
}

@:structInit
class ExportDesc {
	public var name:String;
	public var kind:Int; // 0=func, 1=table, 2=mem, 3=global, 4=tag
	public var index:Int;
}

@:structInit
class ConstExpr {
	public var op:Int; // 0=i32, 1=i64, 2=f32, 3=f64, 4=global.get, 5=ref.null, 6=ref.func, 7=v128.const, 8=code
	public var i64Val:I64;
	public var f64Val:Float;
	public var index:Int;
	public var refType:Int;
	public var v128Hi:Null<I64> = null;
	public var code:Null<WasmFunc> = null;
}

@:structInit
class GlobalDef {
	public var type:GlobalType;
	public var init:ConstExpr;
}

@:structInit
class ElemSeg {
	public var mode:Int; // 0=active, 1=passive, 2=declarative
	public var tableIdx:Int;
	public var elemType:Int;
	public var offset:Null<ConstExpr> = null;
	public var init:Array<ConstExpr>;
}

@:structInit
class DataSeg {
	public var mode:Int; // 0=active, 1=passive
	public var memIdx:Int;
	public var offset:Null<ConstExpr> = null;
	public var bytes:Bytes;
}

typedef CustomSection = {
	name:String,
	bytes:Bytes
}

class WasmFunc {
	public final type:FuncType;
	public final locals:Array<Int>; // non-param local types
	public final paramCount:Int;
	public final resultCount:Int;
	public final localCount:Int; // paramCount + locals.length
	public final bodyBytes:Bytes;
	public final bodyOff:Int;
	public final bodyLen:Int;

	// Lowered flat-slot IR (populated lazily or during validation)
	public var ir:Null<WasmIr> = null;
	public var callCount:Int = 0;
	public var jitCode:Null<Dynamic> = null;
	public var jitFailed:Bool = false;

	public function new(type:FuncType, locals:Array<Int>, bodyBytes:Bytes, bodyOff:Int, bodyLen:Int) {
		this.type = type;
		this.paramCount = type.params.length;
		this.resultCount = type.results.length;
		this.locals = locals;
		this.localCount = paramCount + locals.length;
		this.bodyBytes = bodyBytes;
		this.bodyOff = bodyOff;
		this.bodyLen = bodyLen;
	}
}

class WasmModule {
	public final types:Array<FuncType> = [];
	public final imports:Array<ImportDesc> = [];
	public final funcTypeIdxs:Array<Int> = []; // defined functions only
	public final funcs:Array<WasmFunc> = []; // defined functions only
	public final tables:Array<TableType> = []; // defined tables only
	public final memories:Array<Limits> = []; // defined memories only
	public final globals:Array<GlobalDef> = []; // defined globals only
	public final exports:Array<ExportDesc> = [];
	public var startFunc:Int = -1;
	public final elems:Array<ElemSeg> = [];
	public final datas:Array<DataSeg> = [];
	public final customs:Array<CustomSection> = [];
	public var dataCount:Int = -1;
	public final tags:Array<FuncType> = []; // imported ones first

	public var numImportedFuncs:Int = 0;
	public var numImportedTables:Int = 0;
	public var numImportedMems:Int = 0;
	public var numImportedGlobals:Int = 0;
	public final funcRefDeclared = new Map<Int, Bool>();

	public function new() {}

	public function funcTypeOf(funcIdx:Int):Null<FuncType> {
		if (funcIdx < 0) return null;
		if (funcIdx < numImportedFuncs) {
			var k = 0;
			for (imp in imports) {
				if (imp.kind == 0) {
					if (k == funcIdx) return types[imp.typeIdx];
					k++;
				}
			}
			return null;
		}
		var di = funcIdx - numImportedFuncs;
		if (di < 0 || di >= funcTypeIdxs.length) return null;
		return types[funcTypeIdxs[di]];
	}

	public function tableTypeOf(tableIdx:Int):Null<TableType> {
		if (tableIdx < 0) return null;
		if (tableIdx < numImportedTables) {
			var k = 0;
			for (imp in imports) {
				if (imp.kind == 1) {
					if (k == tableIdx) return imp.tableType;
					k++;
				}
			}
			return null;
		}
		var di = tableIdx - numImportedTables;
		return (di >= 0 && di < tables.length) ? tables[di] : null;
	}

	public function memLimitsOf(memIdx:Int):Null<Limits> {
		if (memIdx < 0) return null;
		if (memIdx < numImportedMems) {
			var k = 0;
			for (imp in imports) {
				if (imp.kind == 2) {
					if (k == memIdx) return imp.memLimits;
					k++;
				}
			}
			return null;
		}
		var di = memIdx - numImportedMems;
		return (di >= 0 && di < memories.length) ? memories[di] : null;
	}

	public function globalTypeOf(globIdx:Int):Null<GlobalType> {
		if (globIdx < 0) return null;
		if (globIdx < numImportedGlobals) {
			var k = 0;
			for (imp in imports) {
				if (imp.kind == 3) {
					if (k == globIdx) return imp.globalType;
					k++;
				}
			}
			return null;
		}
		var di = globIdx - numImportedGlobals;
		return (di >= 0 && di < globals.length) ? globals[di].type : null;
	}

	public function totalFuncs():Int
		return numImportedFuncs + funcTypeIdxs.length;

	public function totalTables():Int
		return numImportedTables + tables.length;

	public function totalMems():Int
		return numImportedMems + memories.length;

	public function totalGlobals():Int
		return numImportedGlobals + globals.length;
}

class WasmMemory {
	// (its WebAssembly.Memory)
	public var js:Dynamic = null;
	public final minPages:Int;
	public final maxPages:Null<Int>;
	public final is64:Bool;
	public var pages:Int;
	public var data:Bytes;
	public var jsBuffer:Null<JsBuffer> = null;

	public function new(minPages:Int, maxPages:Null<Int>, is64:Bool = false) {
		if (minPages < 0 || minPages > WasmTypes.MAX_MEM_PAGES) throw new WasmError("runtime", "memory size exceeds limit");
		if (maxPages != null && (maxPages < minPages || maxPages > WasmTypes.MAX_MEM_PAGES)) {
			throw new WasmError("runtime", "invalid memory max");
		}
		this.minPages = minPages;
		this.maxPages = maxPages;
		this.is64 = is64;
		this.pages = minPages;
		this.data = Bytes.alloc(minPages * WasmTypes.PAGE_SIZE);
	}

	public function getBuffer():JsBuffer
		return jsBuffer == null || jsBuffer.data == null ? buffer(false) : jsBuffer;

	// (a new buffer detaches the last)
	public function buffer(resizable:Bool):JsBuffer {
		if (jsBuffer != null) {
			if (jsBuffer.data != null && jsBuffer.resizable == resizable) return jsBuffer;
			jsBuffer.data = null;
		}
		return jsBuffer = new MemoryBuffer(this, resizable);
	}

	public function grow(delta:Int):Int {
		if (delta < 0) return -1;
		var oldPages = pages;
		var nextPages = oldPages + delta;
		var limit = maxPages != null ? maxPages : WasmTypes.MAX_MEM_PAGES;
		if (nextPages < oldPages || nextPages > limit) return -1;
		var nextBytes = Bytes.alloc(nextPages * WasmTypes.PAGE_SIZE);
		if (data.length > 0) nextBytes.blit(0, data, 0, data.length);
		data = nextBytes;
		pages = nextPages;
		if (jsBuffer != null && jsBuffer.data != null && jsBuffer.resizable) jsBuffer.data = data;
		else if (jsBuffer != null) {
			jsBuffer.data = null;
			jsBuffer = null;
		}
		return oldPages;
	}
}

class MemoryBuffer extends JsBuffer {
	public final memory:WasmMemory;

	public function new(memory:WasmMemory, resizable:Bool) {
		var most = (memory.maxPages ?? WasmTypes.MAX_MEM_PAGES : Float) * WasmTypes.PAGE_SIZE;
		super(Buffers.BufferProto, memory.data, resizable ? Std.int(Math.min(most, Buffers.MAX_BYTES)) : memory.data.length, resizable);
		this.memory = memory;
	}
}

class WasmTable {
	// (its WebAssembly.Table)
	public var js:Dynamic = null;
	public final elemType:Int;
	public final min:Int;
	public final max:Null<Int>;
	public final is64:Bool;
	public var elems:Array<Dynamic>;

	public function new(elemType:Int, min:Int, max:Null<Int>, initVal:Dynamic = null, is64:Bool = false) {
		this.elemType = elemType;
		this.min = min;
		this.max = max;
		this.is64 = is64;
		this.elems = [for (_ in 0...min) initVal];
	}

	public inline function size():Int
		return elems.length;

	public function grow(delta:Int, initVal:Dynamic):Int {
		if (delta < 0) return -1;
		var old = elems.length;
		var next = old + delta;
		if (next < old || next > 10000000) return -1;
		if (max != null && next > max) return -1;
		for (_ in 0...delta) elems.push(initVal);
		return old;
	}
}

class WasmGlobal {
	// (its WebAssembly.Global)
	public var js:Dynamic = null;
	public final valType:Int;
	public final mutable:Bool;
	public var i64Val:I64 = (0 : I64);
	public var v128Hi:I64 = (0 : I64);
	public var f64Val:Float = 0.0;
	public var refVal:Dynamic = null;

	public function new(valType:Int, mutable:Bool) {
		this.valType = valType;
		this.mutable = mutable;
	}
}

// Runtime callable entry in an instance's function space (either Wasm or host JS)
class WasmFuncRef {
	public final type:FuncType;
	public final instance:Null<WasmInstance>;
	public final func:Null<WasmFunc>; // non-null for defined Wasm functions
	public final hostFn:Dynamic; // non-null for imported JS functions
	public final index:Int; // its exported function's name
	public var jsWrapper:Dynamic = null;

	public function new(type:FuncType, instance:Null<WasmInstance>, func:Null<WasmFunc>, hostFn:Dynamic, index = 0) {
		this.index = index;
		this.type = type;
		this.instance = instance;
		this.func = func;
		this.hostFn = hostFn;
	}
}

class WasmInstance {
	public final module:WasmModule;
	public final funcs:Array<WasmFuncRef> = [];
	public final tables:Array<WasmTable> = [];
	public final memories:Array<WasmMemory> = [];
	public final globals:Array<WasmGlobal> = [];
	public final tags:Array<WasmTag> = [];
	public final elems:Array<Array<Dynamic>> = []; // (a dropped segment's: none)
	public final droppedDatas:Array<Bool> = [];

	public function new(module:WasmModule) {
		this.module = module;
		for (_ in 0...module.datas.length) droppedDatas.push(false);
	}
}
