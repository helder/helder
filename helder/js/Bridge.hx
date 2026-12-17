package helder.js;

import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Dates;
import helder.js.dom.Bind;
import helder.js.dom.Dom;
import helder.js.eval.Def.FuncKind;
import helder.js.eval.Modules.Module;
import helder.js.eval.Run;
import helder.js.eval.Run.Ref;
import helder.js.Host;
import helder.js.Ir;
import helder.js.Lib;
import helder.js.PromiseRt;
import helder.js.Promises;
import helder.js.Proxies;
import helder.js.ProxyRt;
import helder.js.Rt;
import helder.js.Seed;
import helder.js.TypedArrays;
import helder.js.Val;
import helder.js.Values;
import helder.js.Vm;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Bidirectional bridge between Haxe DOM bindings (helder/js/dom/* using Values.JsObject/JsDom/JsFunction)
// and the native 64-bit NaN-boxed helder.js VM + JIT engine.
@:hxmc.unsafe(gc)
@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.PromiseRt)
@:access(helder.js.ProxyRt)
@:access(helder.js.TypedArrays)
@:access(helder.js.Rt)
@:access(helder.js.Ir)
class Bridge {
	public static var booted:Bool = false;
	static var baseGlobalCount:Int = 0;

	// Identity-preserving map: Haxe JsObject/JsFunction -> VM I64 Val (pinned as GC roots while alive)
	static var haxeToVm:haxe.ds.ObjectMap<JsObject, I64> = null;
	static var refToVmCell:haxe.ds.ObjectMap<Ref, I64> = null;
	static var modFns:haxe.ds.ObjectMap<Module, I64> = null;
	static var vmRoots:Array<I64> = [];

	// Core ES globals owned natively by our fast VM (do NOT overwrite with legacy Builtins)
	static final NATIVE_ES:Map<String, Bool> = [
		"Object" => true, "Array" => true, "Function" => true, "String" => true,
		"Number" => true, "Boolean" => true, "Symbol" => true, "Math" => true,
		"JSON" => true, "RegExp" => true, "Date" => true, "Map" => true, "Set" => true,
		"WeakMap" => true, "WeakSet" => true, "Promise" => true, "Proxy" => true,
		"Reflect" => true, "Error" => true, "TypeError" => true, "RangeError" => true,
		"ReferenceError" => true, "SyntaxError" => true, "EvalError" => true, "URIError" => true,
		"AggregateError" => true, "ArrayBuffer" => true,
		"DataView" => true, "Int8Array" => true, "Uint8Array" => true,
		"Uint8ClampedArray" => true, "Int16Array" => true, "Uint16Array" => true,
		"Int32Array" => true, "Uint32Array" => true, "Float32Array" => true,
		"Float64Array" => true, "eval" => true, "parseInt" => true, "parseFloat" => true,
		"isNaN" => true, "isFinite" => true, "Infinity" => true, "NaN" => true,
		"undefined" => true, "queueMicrotask" => true, "setTimeout" => true,
		"clearTimeout" => true, "setInterval" => true, "clearInterval" => true,
		"setImmediate" => true, "clearImmediate" => true
	];

	public static function boot(?mainStackPtr:Ptr, jit:Bool = true) {
		if (booted) return;
		booted = true;
		haxeToVm = new haxe.ds.ObjectMap();
		refToVmCell = new haxe.ds.ObjectMap();
		modFns = new haxe.ds.ObjectMap();
		vmRoots = [];
		Host.init(null, jit, mainStackPtr);
		// (eval and the Function constructor ask CSP as main's runtime does: Eval.allows)
		Vm.canCompileStrings = helder.js.eval.Eval.allows;
		baseGlobalCount = Ir.globalNames.length;
		Host.onTraceRoots = traceRoots;
		Host.onIndexedGet = indexedGet;
		Host.onIndexedSet = indexedSet;
		Host.onNamedGet = namedGet;
		Host.onDynamicImport = (specVal, refUrl) -> {
			if (Run.dynamicImport != null) {
				try {
					return toVal(Run.dynamicImport(toHaxe(specVal), refUrl));
				} catch (e:Dynamic) {
					var p = PromiseRt.makePromise();
					PromiseRt.rejectPromise(p, toVal(e));
					return p;
				}
			}
			var p = PromiseRt.makePromise();
			var err = Heap.newObj(Rt.errProto);
			Rt.objSetOwn(err, Rt.sName, Val.ofStr(Heap.internHx("TypeError")));
			Rt.objSetOwn(err, Rt.sMessage, Val.ofStr(Heap.fromHx("import() is not supported here")));
			PromiseRt.rejectPromise(p, Val.ofObj(err));
			return p;
		};
		// Wire Promises.eventHost into PromiseRt.loop if present
		syncEventHost();
		// Sync any already-installed DOM globals (e.g. during Realm.boot -> WindowScript.install before Dom.adopt)
		syncDomGlobals(helder.js.dom.Dom.global);
	}

	public static function reset() {
		if (!booted) return;
		if (PromiseRt.loop != null) PromiseRt.loop.clear();
		// Release old document reference on cached window object so major GC can sweep it
		if (Dom.global != null && haxeToVm.exists(Dom.global)) {
			var gv = haxeToVm.get(Dom.global);
			if (Val.isObj(gv)) {
				Rt.objSetOwn(Val.asPtr(gv), Heap.internHx("document"), Val.UNDEF());
			}
		}
		// Evict only per-document JsDom instances & proxies; keep permanent DOM prototypes/ctors/native fns!
		var nextMap = new haxe.ds.ObjectMap<JsObject, I64>();
		var nextRoots:Array<I64> = [];
		for (k => v in haxeToVm) {
			if (Std.isOfType(k, JsDom) || Std.isOfType(k, JsProxy) || Std.isOfType(k, JsPromise)) continue;
			nextMap.set(k, v);
			nextRoots.push(v);
		}
		haxeToVm = nextMap;
		refToVmCell = new haxe.ds.ObjectMap();
		modFns = new haxe.ds.ObjectMap();
		vmRoots = nextRoots;
		// Clear user-added globals & lexical declarations from previous document
		for (i in baseGlobalCount...Ir.globalNames.length) {
			Rt.clearGlobalProperty(i);
			Ir.globalDeclared[i] = -1;
		}
		// Immediately sweep unreachable DOM host wrappers so previous Document/Elements can be freed
		Gc.collectMajor();
		hxmc.NativeGc.collect(true);
	}

	public static function syncEventHost() {
		if (PromiseRt.loop == null) return;
		var eh = Promises.eventHost;
		if (eh != null) {
			PromiseRt.loop.host = {
				checkpoint: eh.checkpoint,
				timer: eh.timer,
				run: eh.run,
				report: (errVal:I64) -> {
					var hErr = toHaxe(errVal);
					if (Inspect.thrown != null) Inspect.thrown(hErr, true);
				}
			};
		}
	}

	static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		for (v in vmRoots) markVal(v);
	}

	static function indexedGet(hostObj:Dynamic, idx:Int):I64 {
		if (!Std.isOfType(hostObj, JsObject)) return Val.HOLE();
		var o:JsObject = hostObj;
		if (o.form != Form.INDEXED || Indexed.length == null || Indexed.item == null) return Val.HOLE();
		if (idx < 0 || idx >= Indexed.length(o)) return Val.UNDEF();
		return toVal(Indexed.item(o, idx));
	}

	static function indexedSet(hostObj:Dynamic, idx:Int, val:I64):Bool {
		if (!Std.isOfType(hostObj, JsObject)) return false;
		var o:JsObject = hostObj;
		if (o.form != Form.INDEXED) return false;
		return Indexed.put(o, idx, toHaxe(val));
	}

	static function namedGet(hostObj:Dynamic, name:String):I64 {
		if (!Std.isOfType(hostObj, JsObject)) return Val.HOLE();
		var o:JsObject = hostObj;
		if (o.form == Form.INDEXED) {
			var v = Indexed.named(o, name);
			if (v != null) return toVal(v);
		}
		if (o.hasOwn(name)) {
			var raw = o.getOwn(name);
			if (Std.isOfType(raw, Accessor)) {
				var acc:Accessor = raw;
				if (acc.getter != null) return toVal(Lib.call(acc.getter, o, []));
				return Val.UNDEF();
			}
			return toVal(raw);
		}
		return Val.HOLE();
	}

	static function mapWellKnownProto(o:JsObject):I64 {
		if (o == null) return Val.NULL();
		if (o == Builtins.ObjectProto) return Rt.objProto;
		if (o == Builtins.ArrayProto) return Rt.arrProto;
		if (o == Builtins.FunctionProto) return Rt.fnProto;
		if (o == Builtins.StringProto) return Rt.strProto;
		if (o == Builtins.NumberProto) return Rt.numProto;
		if (o == Builtins.ErrorProto) return Rt.errProto;
		return (0 : I64);
	}

	// Wrap a Haxe JsFunction (DOM method, getter, setter, constructor) as a VM native Fn
	static function wrapHaxeFn(f:JsFunction):I64 {
		if (haxeToVm.exists(f)) return haxeToVm.get(f);
		var fnVal = Host.newNativeFn(f.name != null ? f.name : "", f.arity, (selfVal, argVals, ntVal) -> {
			var hSelf = toHaxe(selfVal);
			var hArgs:Array<Dynamic> = [for (a in argVals) toHaxe(a)];
			var hNt:Dynamic = (Rt.isCtorCall || ntVal != Val.UNDEF()) ? toHaxe(ntVal != Val.UNDEF() ? ntVal : Val.ofFn(Rt.curBuiltinFn)) : Seed.undefinedValue;
			try {
				var res:Dynamic = if (f.native != null) {
					f.native(hSelf, hArgs, hNt);
				} else if (f.fixed != null) {
					var a0 = hArgs.length > 0 ? hArgs[0] : Seed.undefinedValue;
					var a1 = hArgs.length > 1 ? hArgs[1] : Seed.undefinedValue;
					var a2 = hArgs.length > 2 ? hArgs[2] : Seed.undefinedValue;
					f.fixed(hSelf, a0, a1, a2);
				} else {
					Lib.call(f, hSelf, hArgs);
				};
				return toVal(res);
			} catch (e:Dynamic) {
				return Rt.throwExc(toVal(e));
			}
		});
		haxeToVm.set(f, fnVal);
		vmRoots.push(fnVal);
		// Mirror own properties on constructor functions (prototype, static methods, constants)
		syncOwnProps(f, fnVal);
		return fnVal;
	}

	static function syncOwnProps(src:JsObject, dstVal:I64) {
		var names = src.ownNames();
		if (names == null) return;
		for (k in names) {
			if (k == null || k.length == 0) continue;
			var kp:Ptr;
			if (k.charCodeAt(0) == 0 && k == Symbols.toStringTag) {
				kp = Rt.symToStringTag;
			} else if (k.charCodeAt(0) == 0 && k == Symbols.iterator) {
				kp = Rt.symIterator;
			} else if (k.charCodeAt(0) == 0) {
				continue; // skip internal symbol keys
			} else {
				kp = Heap.internHx(k);
			}
			var attr = src.attr(k);
			var raw = src.getOwn(k);
			var en = (attr & Attr.HIDDEN) == 0;
			var wr = (attr & Attr.READONLY) == 0;
			var cf = (attr & Attr.LOCKED) == 0;
			if (k == "document" && !Std.isOfType(raw, Accessor)) {
				var gFn = Host.newNativeFn("get document", 0, (_, _, _) -> toVal(src.getOwn("document")));
				Rt.defineAccessorFast(dstVal, kp, gFn, Val.UNDEF(), en, cf);
			} else if (Std.isOfType(raw, Accessor)) {
				var acc:Accessor = raw;
				var gVal = acc.getter != null ? toVal(acc.getter) : Val.UNDEF();
				var sVal = acc.setter != null ? toVal(acc.setter) : Val.UNDEF();
				Rt.defineAccessorFast(dstVal, kp, gVal, sVal, en, cf);
			} else {
				var v = toVal(raw);
				if (k == "prototype" && Val.isFn(dstVal)) {
					Rt.fnSetProp(Val.asPtr(dstVal), Rt.sPrototype, v);
				} else if (Val.isObj(dstVal)) {
					Rt.objSetOwn(Val.asPtr(dstVal), kp, v);
					if (!en) Rt.markNonEnum(dstVal, kp);
				} else {
					Rt.setProp(dstVal, kp, v);
					if (!en) Rt.markNonEnum(dstVal, kp);
				}
			}
		}
	}

	static function hxTaKindToVm(kind:Int):Int {
		return switch (kind) {
			case TypedArrays.INT8: Val.ELEM_I8;
			case TypedArrays.UINT8: Val.ELEM_U8;
			case TypedArrays.UINT8C: Val.ELEM_U8C;
			case TypedArrays.INT16: Val.ELEM_I16;
			case TypedArrays.UINT16: Val.ELEM_U16;
			case TypedArrays.INT32: Val.ELEM_I32;
			case TypedArrays.UINT32: Val.ELEM_U32;
			case TypedArrays.FLOAT32: Val.ELEM_F32;
			case TypedArrays.FLOAT64: Val.ELEM_F64;
			case TypedArrays.BIGINT64: Val.ELEM_I64;
			case TypedArrays.BIGUINT64: Val.ELEM_U64;
			default: Val.ELEM_U8;
		};
	}

	static function vmTaKindToHx(kind:Int):Int {
		return switch (kind) {
			case Val.ELEM_I8: TypedArrays.INT8;
			case Val.ELEM_U8: TypedArrays.UINT8;
			case Val.ELEM_U8C: TypedArrays.UINT8C;
			case Val.ELEM_I16: TypedArrays.INT16;
			case Val.ELEM_U16: TypedArrays.UINT16;
			case Val.ELEM_I32: TypedArrays.INT32;
			case Val.ELEM_U32: TypedArrays.UINT32;
			case Val.ELEM_F32: TypedArrays.FLOAT32;
			case Val.ELEM_F64: TypedArrays.FLOAT64;
			case Val.ELEM_I64: TypedArrays.BIGINT64;
			case Val.ELEM_U64: TypedArrays.BIGUINT64;
			default: TypedArrays.UINT8;
		};
	}

	public static function toVal(v:Dynamic):I64 {
		if (v == null) return Val.NULL();
		if (v == Seed.undefinedValue) return Val.UNDEF();
		if (Std.isOfType(v, Bool)) return Val.ofBool((v : Bool));
		if (Std.isOfType(v, Int)) return Val.ofInt((v : Int));
		if (Std.isOfType(v, Float)) return Val.ofNum((v : Float));
		if (Std.isOfType(v, String)) return Val.ofStr(Heap.fromHx((v : String)));
		if (Std.isOfType(v, helder.js.BigInts.JsBigInt)) {
			var jb:helder.js.BigInts.JsBigInt = v;
			return BigIntRt.make(new BigNum(jb.neg, jb.mag.copy()));
		}
		if (Std.isOfType(v, JsFunction)) {
			var jf:JsFunction = v;
			// If this JsFunction is a wrapper around a VM Fn, unwrap it directly!
			if (jf.haxe != null && Std.isOfType(jf.haxe, VmValBox)) {
				return (jf.haxe : VmValBox).v;
			}
			return wrapHaxeFn(jf);
		}
		if (Std.isOfType(v, JsProxy)) {
			var jpx:JsProxy = v;
			if (haxeToVm.exists(jpx)) return haxeToVm.get(jpx);
			var tgt = jpx.parts != null && jpx.parts.target != null ? toVal(jpx.parts.target) : Val.UNDEF();
			var hdl = jpx.parts != null && jpx.parts.handler != null ? toVal(jpx.parts.handler) : Val.UNDEF();
			var pv = ProxyRt.makeProxy(tgt, hdl).proxy;
			haxeToVm.set(jpx, pv);
			vmRoots.push(pv);
			return pv;
		}
		if (Std.isOfType(v, JsPromise)) {
			var jp:JsPromise = v;
			if (haxeToVm.exists(jp)) return haxeToVm.get(jp);
			var vp = PromiseRt.makePromise();
			haxeToVm.set(jp, vp);
			vmRoots.push(vp);
			if (jp.state == 1) {
				PromiseRt.resolvePromise(vp, toVal(jp.value));
			} else if (jp.state == 2) {
				PromiseRt.rejectPromise(vp, toVal(jp.value));
			} else {
				Promises.observe(jp,
					val -> { PromiseRt.resolvePromise(vp, toVal(val)); PromiseRt.drainMicrotasks(); },
					err -> { PromiseRt.rejectPromise(vp, toVal(err)); PromiseRt.drainMicrotasks(); }
				);
			}
			return vp;
		}
		if (Std.isOfType(v, JsDate)) {
			var jd:JsDate = v;
			return Rt.makeDateObj(jd.time);
		}
		if (Std.isOfType(v, JsBuffer)) {
			var jb:JsBuffer = v;
			var len = jb.length();
			var abVal = Rt.makeArrayBuffer(len);
			if (len > 0 && jb.data != null) {
				var backing = Rt.abBackingArr(abVal);
				var dst = Mem.getPtr(backing, Val.ARR_DATA);
				for (i in 0...len) Mem.setI8(dst, i, jb.data.get(i));
			}
			return abVal;
		}
		if (Std.isOfType(v, JsTypedArray)) {
			var jta:JsTypedArray = v;
			var vk = hxTaKindToVm(jta.kind);
			var len = jta.length();
			// (its kind's prototype: a Uint8Array from the DOM is a Uint8Array, as on main's runtime)
			var a = Heap.newArr(len, len, vk, Rt.typedProtoFor(vk));
			var byteLen = len * Heap.elemSize(vk);
			if (byteLen > 0 && jta.buffer != null && jta.buffer.data != null) {
				var dst = Mem.getPtr(a, Val.ARR_DATA);
				var src = jta.buffer.data;
				var off = jta.offset;
				for (i in 0...byteLen) Mem.setI8(dst, i, src.get(off + i));
			}
			return Val.ofArr(a);
		}
		if (Std.isOfType(v, JsArray)) {
			var ja:JsArray = v;
			if (haxeToVm.exists(ja)) return haxeToVm.get(ja);
			var n = ja.items.length;
			var arr = Heap.newArr(n, n, Val.ELEM_VAL, Rt.arrProto);
			var av = Val.ofArr(arr);
			haxeToVm.set(ja, av);
			vmRoots.push(av);
			for (i in 0...n) Heap.arrSet(arr, i, toVal(ja.items[i]));
			return av;
		}
		if (Std.isOfType(v, JsObject)) {
			var jo:JsObject = v;
			var wk = mapWellKnownProto(jo);
			if (wk != (0 : I64)) return wk;
			if (haxeToVm.exists(jo)) return haxeToVm.get(jo);
			var protoVal = jo.proto != null ? toVal(jo.proto) : Val.NULL();
			var objVal = Host.newHostObj(protoVal, jo);
			if (jo.form == Form.INDEXED) {
				Heap.objToDict(Val.asPtr(objVal));
			}
			haxeToVm.set(jo, objVal);
			vmRoots.push(objVal);
			syncOwnProps(jo, objVal);
			return objVal;
		}
		return Val.UNDEF();
	}

	public static function toHaxe(v:I64):Dynamic {
		if (v == Val.UNDEF()) return Seed.undefinedValue;
		if (v == Val.NULL()) return null;
		if (v == Val.TRUE()) return true;
		if (v == Val.FALSE()) return false;
		if (Val.isInt(v)) return Val.asInt(v);
		if (Val.isDbl(v)) return Val.asDbl(v);
		if (Val.isStr(v)) return Heap.toHx(Val.asPtr(v));
		if (Val.isBigInt(v)) {
			var n = BigIntRt.num(v);
			return new helder.js.BigInts.JsBigInt(n.neg, n.mag);
		}
		if (Val.isObj(v)) {
			var h = Host.getHostObj(v);
			if (h != null) return h;
			if (ProxyRt.hasAnyProxy && ProxyRt.isProxy(v)) {
				var pst = ProxyRt.getState(v);
				if (!pst.isNull()) return toHaxe(Heap.arrGet(pst, 0));
			}
			if (PromiseRt.isPromise(v)) {
				var jp = new JsPromise(Promises.PromiseProto);
				var st = PromiseRt.getState(v);
				if (st == PromiseRt.STATE_FULFILLED) {
					Promises.resolve(jp, toHaxe(PromiseRt.getResult(v)));
				} else if (st == PromiseRt.STATE_REJECTED) {
					Promises.reject(jp, toHaxe(PromiseRt.getResult(v)));
				} else {
					var onOk = Host.newNativeFn("", 1, (_, args, _) -> {
						Promises.resolve(jp, args.length > 0 ? toHaxe(args[0]) : Seed.undefinedValue);
						return Val.UNDEF();
					});
					var onErr = Host.newNativeFn("", 1, (_, args, _) -> {
						Promises.reject(jp, args.length > 0 ? toHaxe(args[0]) : Seed.undefinedValue);
						return Val.UNDEF();
					});
					var thenFn = Rt.getProp(v, PromiseRt.sThen);
					if (Val.isFn(thenFn)) Host.call(thenFn, v, [onOk, onErr]);
				}
				return jp;
			}
			if ((Mem.getU16(Val.asPtr(v), -2) & RegExpRt.OBJ_FLAG_DATE) != 0) {
				var jd = new JsDate(Dates.DateProto);
				jd.time = Rt.getDateMs(v);
				return jd;
			}
			var backing = Rt.abBackingArr(v);
			if (!backing.isNull()) {
				var blen = Mem.getI32(backing, Val.ARR_LEN);
				var bytes = haxe.io.Bytes.alloc(blen);
				var src = Mem.getPtr(backing, Val.ARR_DATA);
				for (i in 0...blen) bytes.set(i, Mem.getU8(src, i));
				return new JsBuffer(Buffers.BufferProto, bytes, blen, false);
			}
			// Plain VM object (e.g. options bag `{ bubbles: true }` or Error passed to host)
			var o = new JsObject(Builtins.ObjectProto);
			var vp = Val.asPtr(v);
			var ks = Rt.getOwnKeysArr(v);
			var n = Mem.getI32(ks, Val.ARR_LEN);
			var kd = Mem.getPtr(ks, Val.ARR_DATA);
			for (i in 0...n) {
				var kp = Val.asPtr(Mem.getI64(kd, i * 8));
				o.setOwn(Heap.toHx(kp), toHaxe(Rt.getProp(v, kp)), 0);
			}
			// Preserve non-enumerable Error name/message for readable host error reporting
			var msgV = Rt.objGetOwn(vp, Rt.sMessage);
			if (msgV != Val.HOLE() && !o.hasOwn("message")) {
				o.setOwn("message", toHaxe(msgV), 0);
				var nameV = Rt.getProp(v, Rt.sName);
				if (nameV != Val.UNDEF() && !o.hasOwn("name")) o.setOwn("name", toHaxe(nameV), 0);
			}
			return o;
		}
		if (Val.isArr(v)) {
			var a = Val.asPtr(v);
			var kind = Mem.getI32(a, Val.ARR_KIND);
			var n = Mem.getI32(a, Val.ARR_LEN);
			if (kind >= Val.ELEM_U8) {
				var byteLen = n * Heap.elemSize(kind);
				var bytes = haxe.io.Bytes.alloc(byteLen);
				var src = Mem.getPtr(a, Val.ARR_DATA);
				for (i in 0...byteLen) bytes.set(i, Mem.getU8(src, i));
				var hk = vmTaKindToHx(kind);
				var buf = new JsBuffer(Buffers.BufferProto, bytes, byteLen, false);
				return new JsTypedArray(TypedArrays.protos[hk], hk, buf, 0, n);
			}
			var items:Array<Dynamic> = [];
			items.resize(n);
			for (i in 0...n) items[i] = toHaxe(Heap.arrGet(a, i));
			var ja = new JsArray(Builtins.ArrayProto, items);
			ja.length = n;
			return ja;
		}
		if (Val.isFn(v)) {
			// Wrap VM JS function so DOM listeners (addEventListener, rAF, MutationObserver) can invoke it!
			var box = new VmValBox(v);
			vmRoots.push(v);
			var jf = new JsFunction(Builtins.FunctionProto, JsFunction.PLAIN, "", Mem.getI32(Val.asPtr(v), Val.FN_ARITY));
			jf.haxe = box;
			jf.native = (self, args, _) -> {
				var aVals = [for (a in args) toVal(a)];
				var res = Host.call(v, toVal(self), aVals);
				if (res == Val.EXC() || Rt.hasExc) {
					var err = Rt.excVal;
					Rt.hasExc = false;
					throw toHaxe(err);
				}
				PromiseRt.drainMicrotasks();
				return toHaxe(res);
			};
			return jf;
		}
		return Seed.undefinedValue;
	}

	// Mirror all DOM / host globals from Builtins.globals & Dom.global into the new VM's global scope
	public static function syncDomGlobals(globalObj:JsObject) {
		if (!booted) boot();
		syncEventHost();
		for (name => val in Builtins.globals) {
			if (NATIVE_ES.exists(name)) continue;
			Ir.setGlobal(name, toVal(val));
		}
		if (globalObj != null) {
			var gv = toVal(globalObj);
			Ir.setGlobal("window", gv);
			Ir.setGlobal("self", gv);
			Ir.setGlobal("globalThis", gv);
			// (`this` of scripts and of sloppy functions called without one: the window, as globalThis is)
			Rt.globalThisVal = gv;
			var names = globalObj.ownNames();
			if (names != null) {
				for (k in names) {
					if (k == null || k.length == 0 || k.charCodeAt(0) == 0 || NATIVE_ES.exists(k)) continue;
					var raw = globalObj.getOwn(k);
					if (Std.isOfType(raw, Accessor)) {
						var acc:Accessor = raw;
						if (acc.getter != null) {
							try {
								var val = Lib.call(acc.getter, globalObj, []);
								Ir.setGlobal(k, toVal(val));
							} catch (_:Dynamic) {}
						}
						continue;
					}
					Ir.setGlobal(k, toVal(raw));
				}
			}
		}
	}

	// Run a JS script on the new VM + JIT engine and return the result as a Haxe Dynamic value
	public static function evalScript(src:String, ?url:String):Dynamic {
		if (!booted) boot();
		var res = Host.eval(src, url);
		if (res == Val.EXC() || Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			throw toHaxe(err);
		}
		return toHaxe(res);
	}

	// Link an ES module graph's Ref cells onto native VM upval cells and hoist exported functions
	public static function linkModuleGraph(graph:Array<Module>):Void {
		if (!booted) boot();
		// Pass 1: map every module Ref cell to a single shared native VM Cell
		for (g in graph) {
			if (g.status != 0 || g.refs == null) continue;
			for (i in 0...g.refs.length) {
				var r = g.refs[i];
				if (r == null || refToVmCell.exists(r)) continue;
				var initV:I64 = (!r.isNum && Lib.same(r.v, Run.UNINIT)) ? Val.HOLE() : toVal(r.box());
				var cv = Val.ofCell(Heap.newCell(initV));
				refToVmCell.set(r, cv);
				vmRoots.push(cv);
			}
		}
		// Pass 2: compile each module into VM Proto, bind upvals, and hoist module function declarations
		for (g in graph) {
			if (g.status != 0 || g.code == null) continue;
			var proto = Ir.compile(g.code, false);
			var nup = g.refs != null ? g.refs.length : 0;
			var upvals = nup > 0 ? Heap.newUpvals(nup) : Ptr.nil();
			for (i in 0...nup) {
				var cv = refToVmCell.get(g.refs[i]);
				Mem.setPtr(upvals, i * 8, Val.asPtr(cv));
			}
			var fnPtr = Heap.newFn(proto.id, 0, proto.meta, upvals, Val.NULL());
			var fnVal = Val.ofFn(fnPtr);
			modFns.set(g, fnVal);
			vmRoots.push(fnVal);
			// Hoist module-level function declarations before any module executes (supports circular imports)
			var cvs = g.code.closureVars;
			var impN = g.def != null && g.def.imports != null ? g.def.imports.length : 0;
			if (cvs != null && g.code.functions != null) {
				for (i in impN...cvs.length - 1) {
					var pool:Null<Int> = g.code.functions.get(cvs[i].name);
					if (pool != null && proto.childProtoIds != null) {
						var childPid = proto.childProtoIds.get(pool);
						if (childPid != null) {
							var hoistedFn = Vm.makeClosure(childPid, proto, Ptr.nil(), upvals);
							var cellPtr = Val.asPtr(refToVmCell.get(g.refs[i]));
							Mem.setI64(cellPtr, 0, hoistedFn);
							Heap.writeBarrierVal(cellPtr, hoistedFn);
						}
					}
				}
			}
		}
	}

	// Read a live ES module export binding from its native VM Cell (for `import * as ns`)
	public static function readModuleCell(cell:Ref, name:String):Dynamic {
		if (refToVmCell != null && refToVmCell.exists(cell)) {
			var v = Mem.getI64(Val.asPtr(refToVmCell.get(cell)), 0);
			if (v == Val.HOLE()) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
			return toHaxe(v);
		}
		if (!cell.isNum && Lib.same(cell.v, Run.UNINIT)) Lib.error("ReferenceError", "Cannot access '" + name + "' before initialization");
		return cell.box();
	}

	// Evaluate a linked ES module body on the new VM + JIT engine
	public static function evalModule(m:Module):Dynamic {
		if (!booted) boot();
		if (modFns == null || !modFns.exists(m)) return null;
		var fnVal = modFns.get(m);
		var fnPtr = Val.asPtr(fnVal);
		var pid = Mem.getI32(fnPtr, Val.FN_PROTO_ID);
		var res = Vm.execJs(fnPtr, pid, Val.UNDEF(), Ptr.nil(), 0, false);
		if (res == Val.EXC() || Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			throw toHaxe(err);
		}
		PromiseRt.drainMicrotasks();
		return m.code.funcKind == FuncKind.NORMAL ? null : toHaxe(res);
	}
}

class VmValBox {
	public var v:I64;
	public function new(v:I64) this.v = v;
}
