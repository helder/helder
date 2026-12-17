package helder.js;

import helder.js.Ir;
import helder.js.PromiseRt;
import helder.js.Rt;
import helder.js.Val;
import helder.js.Vm;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;
import helder.js.jit.JitMem;
import helder.js.jit.JitA64;
#if (hxmc.arch != "arm64")
import helder.js.jit.JitX64;
#end
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Per-engine-instance Haxe <-> JS host binding state (zero global leaks, GC-safe slot table).
class HostState {
	public var nativeFns:Array<(I64, Array<I64>, I64) -> I64> = [];
	public var nativeNames:Array<String> = []; // each host function's name (Rt.fnVirtualValue)
	public var hostObjs:Array<Dynamic> = [];
	public var freeSlots:Array<Int> = [];
	public var hasHostObjs:Bool = false;

	public function new() {}

	public function allocSlot(target:Dynamic):Int {
		hasHostObjs = true;
		if (freeSlots.length > 0) {
			var s = freeSlots.pop();
			hostObjs[s] = target;
			return s;
		}
		var s = hostObjs.length;
		hostObjs.push(target);
		return s;
	}

	public function freeSlot(slot:Int) {
		if (slot >= 0 && slot < hostObjs.length) {
			hostObjs[slot] = null;
			freeSlots.push(slot);
		}
	}
}

// High-level Haxe embedding & WebIDL binding API for the helder.js engine.
@:hxmc.unsafe(gc)
class Host {
	public static var state:HostState = null;
	public static var symHostSlot:Ptr = Ptr.nil();
	public static var onTraceRoots:(I64->Void, Ptr->Void) -> Void = null;
	public static var onIndexedGet:(Dynamic, Int) -> I64 = null;
	public static var onIndexedSet:(Dynamic, Int, I64) -> Bool = null;
	public static var onNamedGet:(Dynamic, String) -> I64 = null;
	public static var onDynamicImport:(I64, String) -> I64 = null;
	public static inline var B_HOST_CALL = 261;
	public static inline var B_DYN_IMPORT = 262;

	public static function init(?eventHost:VmEventHost, jit:Bool = true, ?mainStackPtr:Ptr) {
		state = new HostState();
		var sp = mainStackPtr != null ? mainStackPtr : Mem.stack(8);
		Vm.init();
		Gc.init(sp);
		if (eventHost != null && PromiseRt.loop != null) PromiseRt.loop.host = eventHost;
		symHostSlot = Heap.newSym(Heap.internHx("#host"), Ptr.nil(), true);
		Vm.jitEnabled = jit;
		if (jit) {
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) JitA64.init();
			#end
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) JitX64.init();
			#end
		}
	}

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		if (!symHostSlot.isNull()) markPtr(symHostSlot);
		if (onTraceRoots != null) onTraceRoots(markVal, markPtr);
	}

	public static function onSweepDeadObj(objPtr:Ptr) {
		if (state == null || !state.hasHostObjs || symHostSlot.isNull()) return;
		var sv = Rt.objGetOwn(objPtr, symHostSlot);
		if (Val.isInt(sv)) state.freeSlot(Val.asInt(sv));
	}

	public static function eval(source:String, ?url:String):I64 {
		var fd = Parser.program(source, Parser.SCRIPT);
		// (its URL: the referrer of an import() in it)
		if (url != null) fd.url = url;
		var c = Resolve.create(fd, source);
		var proto = Ir.compile(c, true);
		var fn = Heap.newFn(proto.id, 0, proto.meta, Ptr.nil(), Val.NULL());
		var r = Vm.execJs(fn, proto.id, Rt.globalThisVal, Ptr.nil(), 0, false);
		if (r != Val.EXC() && !Rt.hasExc) PromiseRt.drainMicrotasks();
		return r;
	}

	public static function call(fnVal:I64, thisVal:I64, args:Array<I64>):I64 {
		var n = args.length;
		var buf = n == 0 ? Ptr.nil() : (n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64)));
		for (i in 0...n) Mem.setI64(buf, i * 8, args[i]);
		var r = Vm.callValue(fnVal, thisVal, buf, n);
		if (n > 16) LibC.free(buf);
		return r;
	}

	public static function defineGlobal(name:String, val:I64) {
		Ir.setGlobal(name, val);
	}

	public static function getGlobal(name:String):I64 {
		var slot = Ir.internGlobal(name);
		var v = Mem.getI64(Ir.globals, slot * 8);
		return v == Val.HOLE() ? Val.UNDEF() : v;
	}

	public static function newHostObj(proto:I64, target:Dynamic):I64 {
		var o = Heap.newObj(proto);
		var slot = state.allocSlot(target);
		Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
		Heap.markSlabHasExt(o);
		Rt.objSetOwn(o, symHostSlot, Val.ofInt(slot));
		return Val.ofObj(o);
	}

	// a host function's name (its id is its FN_HOME), or set it: false where the function is no host function
	public static function nativeName(f:Ptr):String {
		var idv = Mem.getI64(f, Val.FN_HOME);
		if (state == null || !Val.isInt(idv)) return "";
		var id = Val.asInt(idv);
		return id >= 0 && id < state.nativeNames.length && state.nativeNames[id] != null ? state.nativeNames[id] : "";
	}

	public static function setNativeName(f:Ptr, name:String):Bool {
		var idv = Mem.getI64(f, Val.FN_HOME);
		if (state == null || !Val.isInt(idv)) return false;
		state.nativeNames[Val.asInt(idv)] = name;
		return true;
	}

	public static function getHostObj(v:I64):Dynamic {
		if (!Val.isObj(v) || state == null || symHostSlot.isNull()) return null;
		var o = Val.asPtr(v);
		if ((Mem.getU16(o, -2) & 1) == 0) return null;
		var sv = Rt.objGetOwn(o, symHostSlot);
		if (!Val.isInt(sv)) return null;
		var slot = Val.asInt(sv);
		return slot >= 0 && slot < state.hostObjs.length ? state.hostObjs[slot] : null;
	}

	public static function newNativeFn(name:String, arity:Int, cb:(I64, Array<I64>, I64) -> I64):I64 {
		var id = state.nativeFns.length;
		state.nativeFns.push(cb);
		var fn = Rt.makeBoundNative(B_HOST_CALL, arity, Val.ofInt(id));
		state.nativeNames[id] = name == null ? "" : name;
		return fn;
	}

	// Create a WebIDL-style interface: prototype inheriting from parentProto + global constructor
	public static function newInterface(name:String, parentProto:I64, arity:Int = 0, ?ctor:(Array<I64>, I64) -> I64):I64 {
		var proto = Val.ofObj(Heap.newObj(parentProto != (0 : I64) ? parentProto : Rt.objProto));
		Rt.objSetOwn(Val.asPtr(proto), Rt.symToStringTag, Val.ofStr(Heap.internHx(name)));
		var ctorFn = newNativeFn(name, arity, (self, args, nt) -> {
			if (ctor == null) return Rt.throwError("TypeError", "Illegal constructor");
			if (!Rt.isCtorCall && nt == Val.UNDEF()) return Rt.throwError("TypeError", "Failed to construct '" + name + "': Please use the 'new' operator");
			return ctor(args, nt);
		});
		Rt.fnSetProp(Val.asPtr(ctorFn), Rt.sPrototype, proto);
		Rt.objSetOwn(Val.asPtr(proto), Rt.sConstructor, ctorFn);
		Rt.markNonEnum(proto, Rt.sConstructor);
		Heap.markProto(proto);
		Ir.setGlobal(name, ctorFn);
		return proto;
	}

	public static function defineMethod(proto:I64, name:String, arity:Int, cb:(I64, Array<I64>, I64) -> I64) {
		var k = Heap.internHx(name);
		var fn = newNativeFn(name, arity, cb);
		Rt.setProp(proto, k, fn);
		Rt.markNonEnum(proto, k);
	}

	public static function defineAccessor(proto:I64, name:String, get:I64 -> I64, ?set:(I64, I64) -> Void) {
		var k = Heap.internHx(name);
		var gFn = get != null ? newNativeFn("get " + name, 0, (t, _, _) -> get(t)) : Val.UNDEF();
		var sFn = set != null ? newNativeFn("set " + name, 1, (t, a, _) -> { set(t, a.length > 0 ? a[0] : Val.UNDEF()); return Val.UNDEF(); }) : Val.UNDEF();
		var desc = Heap.newObj(Rt.objProto);
		Rt.objSetOwn(desc, Heap.internHx("get"), gFn);
		Rt.objSetOwn(desc, Heap.internHx("set"), sFn);
		Rt.objSetOwn(desc, Heap.internHx("enumerable"), Val.TRUE());
		Rt.objSetOwn(desc, Heap.internHx("configurable"), Val.TRUE());
		Rt.defineOwnProp(proto, k, Val.ofObj(desc));
	}

	public static function fromHaxe(v:Dynamic):I64 {
		if (v == null) return Val.NULL();
		if (Std.isOfType(v, Bool)) return Val.ofBool((v : Bool));
		if (Std.isOfType(v, Int)) return Val.ofInt((v : Int));
		if (Std.isOfType(v, Float)) return Val.ofNum((v : Float));
		if (Std.isOfType(v, String)) return Val.ofStr(Heap.fromHx((v : String)));
		return Val.UNDEF();
	}

	public static function toHaxe(v:I64):Dynamic {
		if (v == Val.UNDEF() || v == Val.NULL()) return null;
		if (v == Val.TRUE()) return true;
		if (v == Val.FALSE()) return false;
		if (Val.isInt(v)) return Val.asInt(v);
		if (Val.isDbl(v)) return Val.asDbl(v);
		if (Val.isStr(v)) return Heap.toHx(Val.asPtr(v));
		var h = getHostObj(v);
		if (h != null) return h;
		return null;
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		if (bid == B_DYN_IMPORT) {
			var spec = argc > 0 ? Mem.getI64(args, 0) : Val.UNDEF();
			var ref = argc > 1 && Val.isStr(Mem.getI64(args, 8)) ? Heap.toHx(Val.asPtr(Mem.getI64(args, 8))) : "";
			if (onDynamicImport != null) return onDynamicImport(spec, ref);
			if (ModuleRt.host != null) return ModuleRt.dynamicImport(spec, ref);
			var p = PromiseRt.makePromise();
			var err = Heap.newObj(Rt.errProto);
			Rt.objSetOwn(err, Rt.sName, Val.ofStr(Heap.internHx("TypeError")));
			Rt.objSetOwn(err, Rt.sMessage, Val.ofStr(Heap.fromHx("import() is not supported here")));
			PromiseRt.rejectPromise(p, Val.ofObj(err));
			return p;
		}
		if (bid != B_HOST_CALL || state == null) return Val.UNDEF();
		var idVal = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
		if (!Val.isInt(idVal)) return Val.UNDEF();
		var id = Val.asInt(idVal);
		if (id < 0 || id >= state.nativeFns.length) return Val.UNDEF();
		var a = new Array<I64>();
		a.resize(argc);
		for (i in 0...argc) a[i] = Mem.getI64(args, i * 8);
		return state.nativeFns[id](self, a, Vm.getNewTarget());
	}
}
