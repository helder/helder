package helder.js.wasm;

import haxe.ds.Vector;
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
import helder.js.wasm.WasmGc;
import helder.js.wasm.WasmTypes;
import hxmc.I64;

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

class JsWasmTag extends JsObject {
	public final of:WasmTag;

	public function new(proto:JsObject, of:WasmTag) {
		super(proto);
		this.of = of;
	}

	override public function tag():String return "WebAssembly.Tag";
}

class JsWasmFunc extends JsFunction {
	public final ref:WasmFuncRef;

	public function new(proto:JsObject, ref:WasmFuncRef) {
		super(proto, JsFunction.METHOD, Std.string(ref.index), ref.type.params.length);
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
	static var FunctionProto:JsObject;
	static var TagProto:JsObject;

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
			case 4: "tag";
			case _: "unknown";
		};
	}

	public static function wrapFunc(ref:WasmFuncRef):Dynamic
		return ref.jsWrapper ??= new JsWasmFunc(FunctionProto, ref);

	static function wrapMemory(mem:WasmMemory):Dynamic
		return mem.js ??= new JsWasmMemory(MemoryProto, mem);

	static function wrapTable(tbl:WasmTable):Dynamic
		return tbl.js ??= new JsWasmTable(TableProto, tbl);

	static function wrapGlobal(glob:WasmGlobal):Dynamic
		return glob.js ??= new JsWasmGlobal(GlobalProto, glob);

	static function wrapTag(tag:WasmTag):Dynamic
		return tag.js ??= new JsWasmTag(TagProto, tag);

	static function buildExports(inst:WasmInstance):JsObject {
		var exportsObj = new JsObject(null);
		for (exp in inst.module.exports) {
			var val:Dynamic = switch exp.kind {
				case 0: wrapFunc(inst.funcs[exp.index]);
				case 1: wrapTable(inst.tables[exp.index]);
				case 2: wrapMemory(inst.memories[exp.index]);
				case 3: wrapGlobal(inst.globals[exp.index]);
				case 4: wrapTag(inst.tags[exp.index]);
				case _: undef();
			};
			exportsObj.setOwn(exp.name, val, Attr.READONLY | Attr.LOCKED);
		}
		exportsObj.extensible = false;
		return exportsObj;
	}

	// (HostEnsureCanCompileWasmBytes: CSP's EnsureCSPDoesNotBlockWasmByteCompilation where a host has policies, Scripts.policies)
	public static var allowed:() -> Bool = () -> true;

	static function compileSync(bytesSrc:Dynamic, options:Dynamic, proto:Null<JsObject> = null):JsWasmModule {
		var bytes = extractBytes(bytesSrc);
		if (!allowed())
			return throwJs(new WasmError("compile", "Refused to compile or instantiate WebAssembly module because neither 'wasm-unsafe-eval' nor 'unsafe-eval' is an allowed source of script in the Content Security Policy."));
		var builtins = false, constants:Null<String> = null;
		if (options != null && !same(options, undef())) {
			if (!isObject(options)) return error("TypeError", "Compile options must be an object");
			var sets:Dynamic = get(options, "builtins"), name:Dynamic = get(options, "importedStringConstants");
			if (!same(sets, undef())) for (set in toList(sets)) if (Seed.text(set) == "js-string") builtins = true;
			if (name != null && !same(name, undef())) constants = Seed.text(name);
		}
		try {
			var mod = WasmDecoder.decode(bytes);
			if (builtins || constants != null) for (imp in mod.imports) {
				if (imp.module == constants) {
					var g = imp.globalType;
					if (g == null || g.mutable || g.valType & ~WasmTypes.NONNULL != WasmTypes.EXTERNREF)
						throw new WasmError("compile", "a string constant is an immutable externref global");
					imp.builtin = imp.name;
				} else if (builtins && imp.module == "wasm:js-string") {
					var type = WasmStrings.type(imp.name);
					if (type == null) continue;
					if (imp.kind != 0 || mod.types[imp.typeIdx] != type) throw new WasmError("compile", 'js-string ${imp.name} has another type');
					imp.builtin = new WasmFuncRef(type, null, null, Builtins.nativeFunction(imp.name, 0, (_, a, _) -> WasmStrings.call(imp.name, a)));
				}
			}
			return new JsWasmModule(proto != null ? proto : ModuleProto, mod);
		} catch (e:WasmError) {
			return throwJs(e);
		}
	}

	// (a descriptor's list of value types)
	static function types(desc:Dynamic, key:String):Array<Int> {
		var list:Dynamic = get(desc, key);
		if (!isObject(list)) return error("TypeError", 'Descriptor requires "$key"');
		return [for (v in toList(list)) {
			var t = WasmTypes.parseValType(Seed.text(v));
			t < 0 ? error("TypeError", 'Invalid value type in "$key"') : t;
		}];
	}

	static function typeNames(types:Array<Int>):Dynamic
		return array([for (t in types) (WasmTypes.valTypeName(t) : Dynamic)]);

	static function scratch(n:Int):WasmFrame
		return new WasmFrame(new Vector<I64>(n), new Vector<Dynamic>(n), new Vector<I64>(n));

	static function tagOf(v:Dynamic):WasmTag
		return Std.isOfType(v, JsWasmTag) ? (cast v : JsWasmTag).of : error("TypeError", "Argument must be a WebAssembly.Tag");

	static function exceptionOf(v:Dynamic):WasmException
		return Std.isOfType(v, WasmException) ? cast v : error("TypeError", "Incompatible WebAssembly.Exception receiver");

	// (an interface: its constructor only with `new`, its prototype's tag)
	static function define(name:String, arity:Int, proto:JsObject, make:(Array<Dynamic>, JsObject) -> Dynamic):JsFunction {
		var c = Builtins.nativeFunction(name, arity, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", 'WebAssembly.$name must be invoked with \'new\'');
			if (a.length < arity) return error("TypeError", 'WebAssembly.$name requires $arity argument(s)');
			return make(a, protoFrom(nt, proto));
		}, true);
		proto.setOwn(Symbols.toStringTag, "WebAssembly." + name, Attr.HIDDEN | Attr.READONLY);
		c.setOwn("prototype", proto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		proto.setOwn("constructor", c, Attr.HIDDEN);
		wasmObj.setOwn(name, c, Attr.HIDDEN);
		return c;
	}

	// WebAssembly.Tag, Exception and Function
	static function installTags():Void {
		define("Tag", 1, TagProto, (a, proto) -> {
			if (!isObject(a[0])) return error("TypeError", "Tag descriptor must be an object");
			var tag = new WasmTag(WasmGc.func(types(a[0], "parameters"), []));
			return tag.js = new JsWasmTag(proto, tag);
		});
		enumMethod(TagProto, "type", 0, (t, _, _) -> object(["parameters"], [typeNames(tagOf(t).type.params)]));
		enumGetter(wasmObj, "JSTag", _ -> wrapTag(WasmGc.jsTag));

		var proto = WasmGc.exceptions = new JsObject(Builtins.ObjectProto);
		define("Exception", 2, proto, (a, proto) -> {
			var tag = tagOf(a[0]), params = tag.type.params;
			if (tag == WasmGc.jsTag) return error("TypeError", "WebAssembly.JSTag cannot be thrown with an Exception");
			var list = isObject(a[1]) ? toList(a[1]) : error("TypeError", "Exception payload must be a sequence");
			if (list.length != params.length) return error("TypeError", "Exception payload does not match its tag");
			var options:Dynamic = arg(a, 2);
			if (options != null && !same(options, undef()) && !isObject(options)) return error("TypeError", "Exception options must be an object");
			var trace = isObject(options) && Seed.truth(get(options, "traceStack"));
			var frame = scratch(1), args = new WasmObject(null, params.length, params);
			for (i in 0...params.length) {
				WasmExec.jsToSlot(params[i], list[i], frame.slots, frame.refs, 0);
				args.put(i, params[i], frame, 0);
			}
			var e = new WasmException(proto, tag, args);
			if (trace) e.stack = get(Builtins.makeError("Error", ""), "stack");
			return e;
		});
		enumMethod(proto, "is", 1, (t, a, _) -> exceptionOf(t).of == tagOf(arg(a, 0)));
		enumMethod(proto, "getArg", 2, (t, a, _) -> {
			var e = exceptionOf(t), tag = tagOf(arg(a, 0));
			if (a.length < 2) return error("TypeError", "getArg requires 2 arguments");
			var i = Seed.numeric(a[1]);
			if (e.of != tag) return error("TypeError", "The exception has another tag");
			if (!(i > -1 && i < tag.type.params.length)) return error("RangeError", "Exception argument index out of range");
			var at = Std.int(i), type = tag.type.params[at], frame = scratch(1);
			e.args.take(at, type, false, frame, 0);
			return WasmExec.slotToJs(type, frame.slots, frame.refs, 0);
		});
		enumGetter(proto, "stack", t -> exceptionOf(t).stack);

		var ctor = define("Function", 2, FunctionProto, (a, proto) -> {
			if (!isObject(a[0])) return error("TypeError", "Function descriptor must be an object");
			var params = types(a[0], "parameters"), results = types(a[0], "results");
			if (!isCallable(a[1])) return error("TypeError", "WebAssembly.Function requires a function");
			var ref = new WasmFuncRef(WasmGc.func(params, results), null, null, a[1]);
			return ref.jsWrapper = new JsWasmFunc(proto, ref);
		});
		ctor.proto = Builtins.globals.get("Function");
		enumMethod(FunctionProto, "type", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmFunc)) return error("TypeError", "Incompatible WebAssembly.Function receiver");
			var type = (cast t : JsWasmFunc).ref.type;
			return object(["parameters", "results"], [typeNames(type.params), typeNames(type.results)]);
		});
	}

	// (a memory's buffer grows with it, by whole pages, and stays attached)
	static function guardBuffers():Void {
		function wrap(name:String, then:(MemoryBuffer, Array<Dynamic>) -> Dynamic):Void {
			var f:Dynamic = get(Buffers.BufferProto, name);
			if (!isCallable(f)) return;
			var fn:JsFunction = cast f, native = fn.native;
			fn.native = (t, a, nt) -> Std.isOfType(t, MemoryBuffer) ? then(cast t, a) : native(t, a, nt);
		}
		wrap("resize", (b, a) -> {
			if (!b.resizable) return error("TypeError", "ArrayBuffer is not resizable");
			var n = Buffers.toIndex(arg(a, 0));
			if (b.data == null) return error("TypeError", "ArrayBuffer is detached");
			var delta = (n - b.data.length) / WasmTypes.PAGE_SIZE;
			if (delta < 0 || delta != Math.ffloor(delta) || n > b.maximum || b.memory.grow(Std.int(delta)) < 0)
				return error("RangeError", "A WebAssembly memory grows by whole pages up to its maximum");
			return undef();
		});
		for (name in ["transfer", "transferToFixedLength"]) wrap(name, (_, _) -> error("TypeError", "A WebAssembly memory's buffer cannot be detached"));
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
		Builtins.installProxy();

		// Wire WasmExec unwrap/wrap hooks
		WasmExec.unwrapFunc = (v:Dynamic) -> Std.isOfType(v, JsWasmFunc) ? (cast v : JsWasmFunc).ref : null;
		WasmExec.unwrapMemory = (v:Dynamic) -> Std.isOfType(v, JsWasmMemory) ? (cast v : JsWasmMemory).memory : null;
		WasmExec.unwrapTable = (v:Dynamic) -> Std.isOfType(v, JsWasmTable) ? (cast v : JsWasmTable).table : null;
		WasmExec.unwrapGlobal = (v:Dynamic) -> Std.isOfType(v, JsWasmGlobal) ? (cast v : JsWasmGlobal).global : null;
		WasmExec.unwrapTag = (v:Dynamic) -> Std.isOfType(v, JsWasmTag) ? (cast v : JsWasmTag).of : null;
		WasmExec.wrapFunc = wrapFunc;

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
		TagProto = new JsObject(Builtins.ObjectProto);
		FunctionProto = new JsObject(Builtins.FunctionProto);
		var source = Builtins.nativeFunction("AbstractModuleSource", 0, (_, _, _) -> error("TypeError", "AbstractModuleSource is abstract"), true);
		var sourceProto = new JsObject(Builtins.ObjectProto);
		source.setOwn("prototype", sourceProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		sourceProto.setOwn("constructor", source, Attr.HIDDEN);
		sourceProto.setOwn(Symbols.toStringTag, new Accessor(Builtins.nativeFunction("get [Symbol.toStringTag]", 0,
			(t, _, _) -> Std.isOfType(t, JsWasmModule) ? "WebAssembly.Module" : undef()), null), Attr.HIDDEN);
		ModuleProto = new JsObject(sourceProto);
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
			extractBytes(arg(a, 0));
			try {
				compileSync(arg(a, 0), arg(a, 1));
				return true;
			} catch (e:Dynamic) {
				return isObject(e) && same(get(e, "constructor"), CompileErrorCtor) ? false : throw e;
			}
		});

		// ---- WebAssembly.Module
		var moduleCtor = Builtins.nativeFunction("Module", 1, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "WebAssembly.Module must be invoked with 'new'");
			return compileSync(arg(a, 0), arg(a, 1), protoFrom(nt, ModuleProto));
		}, true);
		moduleCtor.proto = source;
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
			for (imp in mod.imports) if (imp.builtin == null) {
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
			mem.js = wrapper;
			return wrapper;
		}, true);
		memoryCtor.setOwn("prototype", MemoryProto, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		MemoryProto.setOwn("constructor", memoryCtor, Attr.HIDDEN);
		enumGetter(MemoryProto, "buffer", t -> {
			if (!Std.isOfType(t, JsWasmMemory)) return error("TypeError", "Incompatible WebAssembly.Memory receiver");
			return (cast t : JsWasmMemory).memory.getBuffer();
		});
		for (resizable in [false, true]) enumMethod(MemoryProto, resizable ? "toResizableBuffer" : "toFixedLengthBuffer", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmMemory)) return error("TypeError", "Incompatible WebAssembly.Memory receiver");
			return (cast t : JsWasmMemory).memory.buffer(resizable);
		});
		guardBuffers();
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
				fillVal = WasmGc.fromJs(elemType, arg(a, 1));
			} else if (elemType == WasmTypes.EXTERNREF) {
				fillVal = undef();
			}
			var tbl = new WasmTable(elemType, initial, maximum, fillVal, is64);
			var wrapper = new JsWasmTable(protoFrom(nt, TableProto), tbl);
			tbl.js = wrapper;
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
			return WasmGc.toJs(tbl.elemType, tbl.elems[idx]);
		});
		enumMethod(TableProto, "set", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var idx = toNonNegInt(arg(a, 0), "index", 2147483647.0, tbl.is64);
			if (idx >= tbl.size()) return error("RangeError", "WebAssembly.Table.set(): invalid index");
			var rawVal:Dynamic = a.length > 1 ? arg(a, 1) : (tbl.elemType & ~WasmTypes.NONNULL == WasmTypes.EXTERNREF ? undef() : null);
			tbl.elems[idx] = WasmGc.fromJs(tbl.elemType, rawVal);
			return undef();
		});
		enumMethod(TableProto, "grow", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var delta = toNonNegInt(arg(a, 0), "delta", 10000000, tbl.is64);
			var rawVal:Dynamic = a.length > 1 ? arg(a, 1) : (tbl.elemType & ~WasmTypes.NONNULL == WasmTypes.EXTERNREF ? undef() : null);
			var fillVal:Dynamic = WasmGc.fromJs(tbl.elemType, rawVal);
			var old = tbl.grow(delta, fillVal);
			if (old < 0) return error("RangeError", "WebAssembly.Table.grow(): failed to grow table");
			return indexToJs(old, tbl.is64);
		});
		enumMethod(TableProto, "type", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWasmTable)) return error("TypeError", "Incompatible WebAssembly.Table receiver");
			var tbl = (cast t : JsWasmTable).table;
			var elemName = WasmTypes.valTypeName(tbl.elemType);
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
			glob.js = wrapper;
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
			return object(["mutable", "value"], [glob.mutable, WasmTypes.valTypeName(glob.valType)]);
		});
		wasmObj.setOwn("Global", globalCtor, Attr.HIDDEN);

		installTags();

		// ---- Async APIs: compile, instantiate, compileStreaming, instantiateStreaming
		enumMethod(wasmObj, "compile", 1, (_, a, _) -> {
			try {
				return Promises.resolved(compileSync(arg(a, 0), arg(a, 1)));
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
				// (the imports are read once the module is there)
				var mod = compileSync(src, arg(a, 2));
				return callMethod(Promises.resolved(undef()), "then", [Builtins.nativeFunction("", 0, (_, _, _) ->
					object(["module", "instance"], [mod, instantiateSync(mod, imports)]))]);
			} catch (e:Dynamic) {
				return rejectedPromise(e);
			}
		});

		enumMethod(wasmObj, "compileStreaming", 1, (_, a, _) -> {
			var bufPromise = streamArrayBuffer(arg(a, 0));
			var onBuf = Builtins.nativeFunction("", 1, (_, ba, _) -> compileSync(arg(ba, 0), arg(a, 1)));
			return callMethod(bufPromise, "then", [onBuf]);
		});

		enumMethod(wasmObj, "instantiateStreaming", 1, (_, a, _) -> {
			var imports:Dynamic = arg(a, 1);
			var bufPromise = streamArrayBuffer(arg(a, 0));
			var onBuf = Builtins.nativeFunction("", 1, (_, ba, _) -> {
				var mod = compileSync(arg(ba, 0), arg(a, 2));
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

}
