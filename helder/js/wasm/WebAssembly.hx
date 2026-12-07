package helder.js.wasm;

import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.js.Async;
import helder.js.BigInts;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Frames;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.Seed;
import helder.js.Symbols;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.wasm.WasmTypes;

class JsWasmModule extends JsObject {
	public final module:WasmModule;

	public function new(proto:JsObject, module:WasmModule) {
		super(proto);
		this.module = module;
	}

	override public function tag():String return "WebAssembly.Module";
}

class JsWasmInstance extends JsObject {
	public final instance:WasmInstance;
	public final exportsObj:JsObject;

	public function new(proto:JsObject, instance:WasmInstance, exportsObj:JsObject) {
		super(proto);
		this.instance = instance;
		this.exportsObj = exportsObj;
	}

	override public function tag():String return "WebAssembly.Instance";
}

class JsWasmMemory extends JsObject {
	public final memory:WasmMemory;

	public function new(proto:JsObject, memory:WasmMemory) {
		super(proto);
		this.memory = memory;
	}

	override public function tag():String return "WebAssembly.Memory";
}

class JsWasmTable extends JsObject {
	public final table:WasmTable;

	public function new(proto:JsObject, table:WasmTable) {
		super(proto);
		this.table = table;
	}

	override public function tag():String return "WebAssembly.Table";
}

class JsWasmGlobal extends JsObject {
	public final global:WasmGlobal;

	public function new(proto:JsObject, global:WasmGlobal) {
		super(proto);
		this.global = global;
	}

	override public function tag():String return "WebAssembly.Global";
}

class JsWasmFunc extends JsFunction {
	public final ref:WasmFuncRef;

	public function new(proto:JsObject, ref:WasmFuncRef, name:String) {
		super(proto, JsFunction.METHOD, name, ref.type.params.length);
		this.ref = ref;
		this.native = (_, a, _) -> {
			try {
				return WasmExec.callFunc(ref, a);
			} catch (e:WasmError) {
				return WebAssembly.throwJs(e);
			}
		};
	}
}

// JavaScript WebAssembly API (ECMA/W3C WebAssembly JS Interface).
@:access(helder.js.Builtins)
@:access(helder.js.Buffers)
class WebAssembly {
	public static var CompileErrorCtor:JsFunction;
	public static var LinkErrorCtor:JsFunction;
	public static var RuntimeErrorCtor:JsFunction;
	public static var ModuleProto:JsObject;
	public static var InstanceProto:JsObject;
	public static var MemoryProto:JsObject;
	public static var TableProto:JsObject;
	public static var GlobalProto:JsObject;

	static var wasmObj:Null<JsObject> = null;
	static final memWrappers = new ObjectMap<WasmMemory, JsWasmMemory>();
	static final tblWrappers = new ObjectMap<WasmTable, JsWasmTable>();
	static final globWrappers = new ObjectMap<WasmGlobal, JsWasmGlobal>();

	public static function makeJsError(e:WasmError):Dynamic {
		var ctor = switch e.kind {
			case "compile": CompileErrorCtor;
			case "link": LinkErrorCtor;
			case _: RuntimeErrorCtor;
		};
		if (ctor == null) return Builtins.makeError("Error", e.message);
		return construct(ctor, [e.message], ctor);
	}

	public static function throwJs(e:WasmError):Dynamic {
		throw makeJsError(e);
	}

	static function makeErrorCtor(name:String):JsFunction {
		var p = new JsObject(Builtins.ErrorProto);
		p.setOwn("name", name, Attr.HIDDEN);
		p.setOwn("message", "", Attr.HIDDEN);
		var c:JsFunction = null;
		c = Builtins.nativeFunction(name, 1, (_, a, nt) -> {
			var o = new JsError(protoFrom(same(nt, undef()) ? c : nt, p));
			o.frames = Frames.capture();
			o.script = Frames.script();
			o.site = Frames.site;
			o.awaits = Async.awaits();
			var message:Dynamic = arg(a, 0);
			if (!same(message, undef())) o.setOwn("message", Seed.text(message), Attr.HIDDEN);
			var options:Dynamic = arg(a, 1);
			if (isObject(options) && has(options, "cause")) o.setOwn("cause", get(options, "cause"), Attr.HIDDEN);
			return o;
		}, true);
		c.proto = Builtins.globals.get("Error");
		c.setOwn("prototype", p, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		p.setOwn("constructor", c, Attr.HIDDEN);
		return c;
	}

	static function extractBytes(src:Dynamic):Bytes {
		if (Std.isOfType(src, JsBuffer)) {
			var b:JsBuffer = cast src;
			return b.data != null ? b.data : Bytes.alloc(0);
		}
		var bytes = TypedArrays.bytesOf(src);
		if (bytes != null) return bytes;
		// Detached TypedArray has non-null JsTypedArray type but null buffer.data
		if (Std.isOfType(src, TypedArrays.JsTypedArray)) return Bytes.alloc(0);
		return error("TypeError", "Argument must be a BufferSource (ArrayBuffer or ArrayBufferView)");
	}

	static function toNonNegInt(v:Dynamic, label:String, maxVal:Float = 2147483647.0, is64:Bool = false):Int {
		if (is64) {
			Builtins.installBigInt();
			var bi = BigInts.toBigInt(v);
			if (bi.neg) error("TypeError", '$label must be a non-negative 64-bit integer');
			var f = BigInts.toFloat(bi);
			if (f >= 18446744073709551616.0) error("TypeError", '$label must be a non-negative 64-bit integer');
			if (f > maxVal) error("RangeError", '$label exceeds maximum allowed limit');
			return Std.int(f);
		}
		var n = Seed.numeric(v);
		if (Math.isNaN(n) || !Math.isFinite(n)) error("TypeError", '$label must be a finite non-negative integer');
		var t = n < 0 ? Math.fceil(n) : Math.ffloor(n);
		if (t < 0 || t > 4294967295.0) error("TypeError", '$label must be a non-negative 32-bit integer');
		if (t > maxVal) error("RangeError", '$label exceeds maximum allowed limit');
		return Std.int(t);
	}

	static function parseAddressType(desc:Dynamic):Bool {
		var addrVal:Dynamic = get(desc, "address");
		if (same(addrVal, undef())) return false;
		var s = Seed.text(addrVal);
		if (s == "i32") return false;
		if (s == "i64") return true;
		return error("TypeError", 'Invalid address type "$s"');
	}

	static function indexToJs(n:Int, is64:Bool):Dynamic {
		if (!is64) return (n : Float);
		Builtins.installBigInt();
		return BigInts.ofNumber((n : Float));
	}

	static function kindName(k:Int):String {
		return switch k {
			case 0: "function";
			case 1: "table";
			case 2: "memory";
			case 3: "global";
			case _: "unknown";
		};
	}

	public static function wrapFunc(ref:WasmFuncRef, name:String = ""):Dynamic {
		if (ref.jsWrapper != null) return ref.jsWrapper;
		if (ref.func == null && ref.hostFn != null) return ref.hostFn;
		var fn = new JsWasmFunc(Builtins.FunctionProto, ref, name);
		ref.jsWrapper = fn;
		return fn;
	}

	static function wrapMemory(mem:WasmMemory):JsWasmMemory {
		var w = memWrappers.get(mem);
		if (w == null) {
			w = new JsWasmMemory(MemoryProto, mem);
			memWrappers.set(mem, w);
		}
		return w;
	}

	static function wrapTable(tbl:WasmTable):JsWasmTable {
		var w = tblWrappers.get(tbl);
		if (w == null) {
			w = new JsWasmTable(TableProto, tbl);
			tblWrappers.set(tbl, w);
		}
		return w;
	}

	static function wrapGlobal(glob:WasmGlobal):JsWasmGlobal {
		var w = globWrappers.get(glob);
		if (w == null) {
			w = new JsWasmGlobal(GlobalProto, glob);
			globWrappers.set(glob, w);
		}
		return w;
	}

	static function buildExports(inst:WasmInstance):JsObject {
		var exportsObj = new JsObject(null);
		for (exp in inst.module.exports) {
			var val:Dynamic = switch exp.kind {
				case 0: wrapFunc(inst.funcs[exp.index], Std.string(exp.index));
				case 1: wrapTable(inst.tables[exp.index]);
				case 2: wrapMemory(inst.memories[exp.index]);
				case 3: wrapGlobal(inst.globals[exp.index]);
				case _: undef();
			};
			exportsObj.setOwn(exp.name, val, Attr.READONLY | Attr.LOCKED);
		}
		exportsObj.extensible = false;
		return exportsObj;
	}

	static function compileSync(bytesSrc:Dynamic, proto:Null<JsObject> = null):JsWasmModule {
		var bytes = extractBytes(bytesSrc);
		var mod:WasmModule;
		try {
			mod = WasmDecoder.decode(bytes);
		} catch (e:WasmError) {
			return throwJs(e);
		}
		return new JsWasmModule(proto != null ? proto : ModuleProto, mod);
	}

	static function instantiateSync(modVal:Dynamic, importObj:Dynamic, proto:Null<JsObject> = null):JsWasmInstance {
		if (!Std.isOfType(modVal, JsWasmModule)) {
			return error("TypeError", "First argument must be a WebAssembly.Module");
		}
		if (!same(importObj, undef()) && !isObject(importObj)) {
			return error("TypeError", "Second argument must be an object");
		}
		var mod:WasmModule = (cast modVal : JsWasmModule).module;
		var inst:WasmInstance;
		try {
			inst = WasmExec.instantiate(mod, importObj);
		} catch (e:WasmError) {
			return throwJs(e);
		}
		var exportsObj = buildExports(inst);
		return new JsWasmInstance(proto != null ? proto : InstanceProto, inst, exportsObj);
	}

	static function rejectedPromise(err:Dynamic):JsPromise {
		var p = new JsPromise(Promises.PromiseProto);
		Promises.reject(p, err);
		return p;
	}

	static function enumMethod(o:JsObject, name:String, len:Int, fn:(Dynamic, Array<Dynamic>, Dynamic) -> Dynamic):Void {
		o.setOwn(name, Builtins.nativeFunction(name, len, fn), 0);
	}

	static function enumGetter(o:JsObject, name:String, fn:Dynamic->Dynamic):Void {
		o.setOwn(name, new Accessor(Builtins.nativeFunction("get " + name, 0, (t, _, _) -> fn(t)), null), 0);
	}

	static function streamArrayBuffer(source:Dynamic):JsPromise {
		var p = Promises.resolved(source);
		var onResp = Builtins.nativeFunction("", 1, (_, a, _) -> {
			var resp:Dynamic = arg(a, 0);
			if (!isObject(resp) || !has(resp, "headers") || !has(resp, "ok") || !has(resp, "arrayBuffer")) {
				return error("TypeError", "WebAssembly streaming source must resolve to a Response");
			}
			var rtype:Dynamic = get(resp, "type");
			if (Std.isOfType(rtype, String)) {
				var ts:String = cast rtype;
				if (ts != "basic" && ts != "cors" && ts != "default") {
					return error("TypeError", 'WebAssembly streaming response has invalid type "$ts"');
				}
			}
			if (!Seed.truth(get(resp, "ok"))) {
				return error("TypeError", "WebAssembly streaming response has non-ok status");
			}
			var headers:Dynamic = get(resp, "headers");
			var ct:Dynamic = isObject(headers) ? callMethod(headers, "get", ["Content-Type"]) : null;
			if (!Std.isOfType(ct, String)) {
				return error("TypeError", "WebAssembly streaming response missing Content-Type header");
			}
			var ctNorm = StringTools.trim((cast ct : String)).toLowerCase();
			if (ctNorm != "application/wasm") {
				return error("TypeError", 'WebAssembly streaming response has invalid Content-Type "$ctNorm"');
			}
			return callMethod(resp, "arrayBuffer", []);
		});
		return cast callMethod(p, "then", [onResp]);
	}

	public static function install(g:JsObject):Void {
		if (wasmObj != null) {
			g.setOwn("WebAssembly", wasmObj, Attr.HIDDEN);
			return;
		}
		Builtins.installPromise();
		Builtins.installTypedArrays();

		// Wire WasmExec unwrap/wrap hooks
		WasmExec.unwrapFunc = (v:Dynamic) -> Std.isOfType(v, JsWasmFunc) ? (cast v : JsWasmFunc).ref : null;
		WasmExec.unwrapMemory = (v:Dynamic) -> Std.isOfType(v, JsWasmMemory) ? (cast v : JsWasmMemory).memory : null;
		WasmExec.unwrapTable = (v:Dynamic) -> Std.isOfType(v, JsWasmTable) ? (cast v : JsWasmTable).table : null;
		WasmExec.unwrapGlobal = (v:Dynamic) -> Std.isOfType(v, JsWasmGlobal) ? (cast v : JsWasmGlobal).global : null;
		WasmExec.wrapFunc = (ref:WasmFuncRef) -> wrapFunc(ref);

		wasmObj = new JsObject(Builtins.ObjectProto);
		wasmObj.setOwn(Symbols.toStringTag, "WebAssembly", Attr.HIDDEN | Attr.READONLY);

		// Error subclasses
		CompileErrorCtor = makeErrorCtor("CompileError");
		LinkErrorCtor = makeErrorCtor("LinkError");
		RuntimeErrorCtor = makeErrorCtor("RuntimeError");
		wasmObj.setOwn("CompileError", CompileErrorCtor, Attr.HIDDEN);
		wasmObj.setOwn("LinkError", LinkErrorCtor, Attr.HIDDEN);
		wasmObj.setOwn("RuntimeError", RuntimeErrorCtor, Attr.HIDDEN);

		// Prototypes
		ModuleProto = new JsObject(Builtins.ObjectProto);
		ModuleProto.setOwn(Symbols.toStringTag, "WebAssembly.Module", Attr.HIDDEN | Attr.READONLY);

		InstanceProto = new JsObject(Builtins.ObjectProto);
		InstanceProto.setOwn(Symbols.toStringTag, "WebAssembly.Instance", Attr.HIDDEN | Attr.READONLY);

		MemoryProto = new JsObject(Builtins.ObjectProto);
		MemoryProto.setOwn(Symbols.toStringTag, "WebAssembly.Memory", Attr.HIDDEN | Attr.READONLY);

		TableProto = new JsObject(Builtins.ObjectProto);
		TableProto.setOwn(Symbols.toStringTag, "WebAssembly.Table", Attr.HIDDEN | Attr.READONLY);

		GlobalProto = new JsObject(Builtins.ObjectProto);
		GlobalProto.setOwn(Symbols.toStringTag, "WebAssembly.Global", Attr.HIDDEN | Attr.READONLY);

		// ---- WebAssembly.validate(bytes)
		enumMethod(wasmObj, "validate", 1, (_, a, _) -> {
			var bytes = extractBytes(arg(a, 0));
			try {
				WasmDecoder.decode(bytes);
				return true;
			} catch (_:Dynamic) {
				return false;
			}
		});

		// ---- WebAssembly.Module
		var moduleCtor = Builtins.nativeFunction("Module", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Module must be invoked with 'new'");
			return compileSync(arg(a, 0), protoFrom(nt, ModuleProto));
		}, true);
		moduleCtor.setOwn("prototype", ModuleProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		ModuleProto.setOwn("constructor", moduleCtor, Attr.HIDDEN);

		enumMethod(moduleCtor, "exports", 1, (_, a, _) -> {
			var m:Dynamic = arg(a, 0);
			if (!Std.isOfType(m, JsWasmModule)) return error("TypeError", "Argument must be a WebAssembly.Module");
			var mod = (cast m : JsWasmModule).module;
			var out:Array<Dynamic> = [];
			for (exp in mod.exports) {
				out.push(object(["name", "kind"], [exp.name, kindName(exp.kind)]));
			}
			return array(out);
		});

		enumMethod(moduleCtor, "imports", 1, (_, a, _) -> {
			var m:Dynamic = arg(a, 0);
			if (!Std.isOfType(m, JsWasmModule)) return error("TypeError", "Argument must be a WebAssembly.Module");
			var mod = (cast m : JsWasmModule).module;
			var out:Array<Dynamic> = [];
			for (imp in mod.imports) {
				out.push(object(["module", "name", "kind"], [imp.module, imp.name, kindName(imp.kind)]));
			}
			return array(out);
		});

		enumMethod(moduleCtor, "customSections", 2, (_, a, _) -> {
			if (a.length < 2) return error("TypeError", "WebAssembly.Module.customSections requires 2 arguments");
			var m:Dynamic = arg(a, 0);
			if (!Std.isOfType(m, JsWasmModule)) return error("TypeError", "Argument must be a WebAssembly.Module");
			var sectionName = Seed.text(arg(a, 1));
			var mod = (cast m : JsWasmModule).module;
			var out:Array<Dynamic> = [];
			for (sec in mod.customs) {
				if (sec.name == sectionName) {
					var copy = Bytes.alloc(sec.bytes.length);
					if (sec.bytes.length > 0) copy.blit(0, sec.bytes, 0, sec.bytes.length);
					out.push(new JsBuffer(Buffers.BufferProto, copy, copy.length, false));
				}
			}
			return array(out);
		});
		wasmObj.setOwn("Module", moduleCtor, Attr.HIDDEN);

		// ---- WebAssembly.Instance
		var instanceCtor = Builtins.nativeFunction("Instance", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Instance must be invoked with 'new'");
			return instantiateSync(arg(a, 0), arg(a, 1), protoFrom(nt, InstanceProto));
		}, true);
		instanceCtor.setOwn("prototype", InstanceProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		InstanceProto.setOwn("constructor", instanceCtor, Attr.HIDDEN);
		enumGetter(InstanceProto, "exports", t -> {
			if (!Std.isOfType(t, JsWasmInstance)) return error("TypeError", "Incompatible WebAssembly.Instance receiver");
			return (cast t : JsWasmInstance).exportsObj;
		});
		wasmObj.setOwn("Instance", instanceCtor, Attr.HIDDEN);

		// ---- WebAssembly.Memory
		var memoryCtor = Builtins.nativeFunction("Memory", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Memory must be invoked with 'new'");
			var desc:Dynamic = arg(a, 0);
			if (!isObject(desc)) return error("TypeError", "Memory descriptor must be an object");
			var is64 = parseAddressType(desc);
			var initVal:Dynamic = get(desc, "initial");
			var minVal:Dynamic = get(desc, "minimum");
			var hasInit = !same(initVal, undef());
			var hasMin = !same(minVal, undef());
			if (hasInit && hasMin) return error("TypeError", "Memory descriptor cannot specify both 'initial' and 'minimum'");
			if (!hasInit && !hasMin) return error("TypeError", "Memory descriptor requires 'initial'");
			var initial = toNonNegInt(hasInit ? initVal : minVal, "initial", WasmTypes.MAX_MEM_PAGES, is64);
			var maxVal:Dynamic = get(desc, "maximum");
			var maximum:Null<Int> = null;
			if (!same(maxVal, undef())) {
				maximum = toNonNegInt(maxVal, "maximum", WasmTypes.MAX_MEM_PAGES, is64);
				if (maximum < initial) return error("RangeError", "Memory maximum must be >= initial");
			}
			var sharedVal:Dynamic = get(desc, "shared");
			var shared = !same(sharedVal, undef()) && Seed.truth(sharedVal);
			if (shared && maximum == null) return error("TypeError", "Shared memory requires 'maximum'");
			var mem:WasmMemory;
			try {
				mem = new WasmMemory(initial, maximum, is64);
			} catch (e:WasmError) {
				return error("RangeError", e.message);
			}
			var wrapper = new JsWasmMemory(protoFrom(nt, MemoryProto), mem);
			memWrappers.set(mem, wrapper);
			return wrapper;
		}, true);
		memoryCtor.setOwn("prototype", MemoryProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		MemoryProto.setOwn("constructor", memoryCtor, Attr.HIDDEN);
		enumGetter(MemoryProto, "buffer", t -> {
			if (!Std.isOfType(t, JsWasmMemory)) return error("TypeError", "Incompatible WebAssembly.Memory receiver");
			return (cast t : JsWasmMemory).memory.getBuffer();
		});
		enumMethod(MemoryProto, "grow", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmMemory)) return error("TypeError", "Incompatible WebAssembly.Memory receiver");
			var mem = (cast t : JsWasmMemory).memory;
			var delta = toNonNegInt(arg(a, 0), "delta", WasmTypes.MAX_MEM_PAGES, mem.is64);
			var old = mem.grow(delta);
			if (old < 0) return error("RangeError", "WebAssembly.Memory.grow(): Unable to grow instance memory");
			return indexToJs(old, mem.is64);
		});
		enumMethod(MemoryProto, "type", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmMemory)) return error("TypeError", "Incompatible WebAssembly.Memory receiver");
			var mem = (cast t : JsWasmMemory).memory;
			var keys = ["minimum", "shared"];
			var vals:Array<Dynamic> = [indexToJs(mem.pages, mem.is64), false];
			if (mem.maxPages != null) {
				keys.push("maximum");
				vals.push(indexToJs(mem.maxPages, mem.is64));
			}
			return object(keys, vals);
		});
		wasmObj.setOwn("Memory", memoryCtor, Attr.HIDDEN);

		// ---- WebAssembly.Table
		var tableCtor = Builtins.nativeFunction("Table", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Table must be invoked with 'new'");
			var desc:Dynamic = arg(a, 0);
			if (!isObject(desc)) return error("TypeError", "Table descriptor must be an object");
			var is64 = parseAddressType(desc);
			var elemStr = Seed.text(get(desc, "element"));
			var elemType = switch elemStr {
				case "anyfunc" | "funcref": WasmTypes.FUNCREF;
				case "externref": WasmTypes.EXTERNREF;
				case _: return error("TypeError", 'Invalid table element type "$elemStr"');
			};
			var initVal:Dynamic = get(desc, "initial");
			var minVal:Dynamic = get(desc, "minimum");
			var hasInit = !same(initVal, undef());
			var hasMin = !same(minVal, undef());
			if (hasInit && hasMin) return error("TypeError", "Table descriptor cannot specify both 'initial' and 'minimum'");
			if (!hasInit && !hasMin) return error("TypeError", "Table descriptor requires 'initial'");
			var initial = toNonNegInt(hasInit ? initVal : minVal, "initial", 10000000, is64);
			var maxVal:Dynamic = get(desc, "maximum");
			var maximum:Null<Int> = null;
			if (!same(maxVal, undef())) {
				maximum = toNonNegInt(maxVal, "maximum", 10000000, is64);
				if (maximum < initial) return error("RangeError", "Table maximum must be >= initial");
			}
			var fillVal:Dynamic = null;
			if (a.length > 1) {
				fillVal = validateTableVal(elemType, arg(a, 1));
			} else if (elemType == WasmTypes.EXTERNREF) {
				fillVal = undef();
			}
			var tbl = new WasmTable(elemType, initial, maximum, fillVal, is64);
			var wrapper = new JsWasmTable(protoFrom(nt, TableProto), tbl);
			tblWrappers.set(tbl, wrapper);
			return wrapper;
		}, true);
		tableCtor.setOwn("prototype", TableProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		TableProto.setOwn("constructor", tableCtor, Attr.HIDDEN);
		enumGetter(TableProto, "length", t -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			return indexToJs(tbl.size(), tbl.is64);
		});
		enumMethod(TableProto, "get", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var idx = toNonNegInt(arg(a, 0), "index", 2147483647.0, tbl.is64);
			if (idx >= tbl.size()) return error("RangeError", "WebAssembly.Table.get(): invalid index");
			var v:Dynamic = tbl.elems[idx];
			if (tbl.elemType == WasmTypes.FUNCREF) {
				return v == null ? null : wrapFunc(cast v);
			}
			return v;
		});
		enumMethod(TableProto, "set", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var idx = toNonNegInt(arg(a, 0), "index", 2147483647.0, tbl.is64);
			if (idx >= tbl.size()) return error("RangeError", "WebAssembly.Table.set(): invalid index");
			var rawVal:Dynamic = a.length > 1 ? arg(a, 1) : (tbl.elemType == WasmTypes.FUNCREF ? null : undef());
			tbl.elems[idx] = validateTableVal(tbl.elemType, rawVal);
			return undef();
		});
		enumMethod(TableProto, "grow", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var delta = toNonNegInt(arg(a, 0), "delta", 10000000, tbl.is64);
			var rawVal:Dynamic = a.length > 1 ? arg(a, 1) : (tbl.elemType == WasmTypes.FUNCREF ? null : undef());
			var fillVal:Dynamic = validateTableVal(tbl.elemType, rawVal);
			var old = tbl.grow(delta, fillVal);
			if (old < 0) return error("RangeError", "WebAssembly.Table.grow(): failed to grow table");
			return indexToJs(old, tbl.is64);
		});
		enumMethod(TableProto, "type", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var elemName = tbl.elemType == WasmTypes.FUNCREF ? "anyfunc" : WasmTypes.valTypeName(tbl.elemType);
			var keys = ["element", "minimum"];
			var vals:Array<Dynamic> = [elemName, indexToJs(tbl.size(), tbl.is64)];
			if (tbl.max != null) {
				keys.push("maximum");
				vals.push(indexToJs(tbl.max, tbl.is64));
			}
			return object(keys, vals);
		});
		wasmObj.setOwn("Table", tableCtor, Attr.HIDDEN);

		// ---- WebAssembly.Global
		var globalCtor = Builtins.nativeFunction("Global", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Global must be invoked with 'new'");
			var desc:Dynamic = arg(a, 0);
			if (!isObject(desc)) return error("TypeError", "Global descriptor must be an object");
			var mutable = Seed.truth(get(desc, "mutable"));
			var valStr = Seed.text(get(desc, "value"));
			var valType = WasmTypes.parseValType(valStr);
			if (valType < 0) return error("TypeError", 'Invalid global value type "$valStr"');
			var glob = new WasmGlobal(valType, mutable);
			var hasInit = a.length > 1 && !same(arg(a, 1), undef());
			if (hasInit) {
				WasmExec.jsToGlobal(glob, arg(a, 1));
			} else if (valType == WasmTypes.EXTERNREF) {
				glob.refVal = undef();
			}
			var wrapper = new JsWasmGlobal(protoFrom(nt, GlobalProto), glob);
			globWrappers.set(glob, wrapper);
			return wrapper;
		}, true);
		globalCtor.setOwn("prototype", GlobalProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		GlobalProto.setOwn("constructor", globalCtor, Attr.HIDDEN);
		GlobalProto.setOwn("value", new Accessor(
			Builtins.nativeFunction("get value", 0, (t, _, _) -> {
				if (!Std.isOfType(t, JsWasmGlobal)) return error("TypeError", "Incompatible WebAssembly.Global receiver");
				return WasmExec.globalToJs((cast t : JsWasmGlobal).global);
			}),
			Builtins.nativeFunction("set value", 1, (t, a, _) -> {
				if (!Std.isOfType(t, JsWasmGlobal)) return error("TypeError", "Incompatible WebAssembly.Global receiver");
				var glob = (cast t : JsWasmGlobal).global;
				if (!glob.mutable) return error("TypeError", "Cannot modify immutable WebAssembly.Global");
				WasmExec.jsToGlobal(glob, arg(a, 0));
				return undef();
			})
		), 0);
		enumMethod(GlobalProto, "valueOf", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmGlobal)) return error("TypeError", "Incompatible WebAssembly.Global receiver");
			return WasmExec.globalToJs((cast t : JsWasmGlobal).global);
		});
		enumMethod(GlobalProto, "type", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmGlobal)) return error("TypeError", "Incompatible WebAssembly.Global receiver");
			var glob = (cast t : JsWasmGlobal).global;
			var vName = glob.valType == WasmTypes.FUNCREF ? "anyfunc" : WasmTypes.valTypeName(glob.valType);
			return object(["value", "mutable"], [vName, glob.mutable]);
		});
		wasmObj.setOwn("Global", globalCtor, Attr.HIDDEN);

		// ---- Async APIs: compile, instantiate, compileStreaming, instantiateStreaming
		enumMethod(wasmObj, "compile", 1, (_, a, _) -> {
			try {
				return Promises.resolved(compileSync(arg(a, 0)));
			} catch (e:Dynamic) {
				return rejectedPromise(e);
			}
		});

		enumMethod(wasmObj, "instantiate", 1, (_, a, _) -> {
			var src:Dynamic = arg(a, 0);
			var imports:Dynamic = arg(a, 1);
			try {
				if (Std.isOfType(src, JsWasmModule)) {
					return Promises.resolved(instantiateSync(src, imports));
				}
				var mod = compileSync(src);
				var inst = instantiateSync(mod, imports);
				return Promises.resolved(object(["module", "instance"], [mod, inst]));
			} catch (e:Dynamic) {
				return rejectedPromise(e);
			}
		});

		enumMethod(wasmObj, "compileStreaming", 1, (_, a, _) -> {
			var bufPromise = streamArrayBuffer(arg(a, 0));
			var onBuf = Builtins.nativeFunction("", 1, (_, ba, _) -> compileSync(arg(ba, 0)));
			return callMethod(bufPromise, "then", [onBuf]);
		});

		enumMethod(wasmObj, "instantiateStreaming", 1, (_, a, _) -> {
			var imports:Dynamic = arg(a, 1);
			var bufPromise = streamArrayBuffer(arg(a, 0));
			var onBuf = Builtins.nativeFunction("", 1, (_, ba, _) -> {
				var mod = compileSync(arg(ba, 0));
				var inst = instantiateSync(mod, imports);
				return object(["module", "instance"], [mod, inst]);
			});
			return callMethod(bufPromise, "then", [onBuf]);
		});

		if (g != null) g.setOwn("WebAssembly", wasmObj, Attr.HIDDEN);
		if (Builtins.globals != null) Builtins.globals.set("WebAssembly", wasmObj);
	}

	public static function setup():Void {
		install(null);
	}

	static function validateTableVal(elemType:Int, v:Dynamic):Dynamic {
		if (elemType == WasmTypes.EXTERNREF) return v;
		if (v == null) return null;
		if (Std.isOfType(v, JsWasmFunc)) return (cast v : JsWasmFunc).ref;
		if (Std.isOfType(v, WasmFuncRef)) return v;
		return error("TypeError", "funcref table element must be null or an exported WebAssembly function");
	}
}
