package helder.js;

import helder.js.Val;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// ES6 Proxy and Reflect runtime (zero overhead when no Proxy exists).
@:hxmc.unsafe(gc)
class ProxyRt {
	public static var hasAnyProxy:Bool = false;
	public static var symProxyState:Ptr = Ptr.nil();

	// WeakMap & WeakSet (ephemeron-safe, O(1) lookup, O(1) sweep cleanup, zero overhead when unused)
	public static var hasWeak:Bool = false;
	public static var wmProto:I64 = (0 : I64);
	public static var wsProto:I64 = (0 : I64);
	public static var symWmId:Ptr = Ptr.nil();
	static var nextWmId:Int = 1;
	// keyAddr -> { ptr:Ptr, entries:Map<Int, I64> }
	static var weakTable:Map<String, {ptr:Ptr, entries:Map<Int, I64>}> = new Map();

	static var sGet:Ptr = Ptr.nil();
	static var sSet:Ptr = Ptr.nil();
	static var sHas:Ptr = Ptr.nil();
	static var sDelProp:Ptr = Ptr.nil();
	static var sOwnKeys:Ptr = Ptr.nil();
	static var sGetProto:Ptr = Ptr.nil();
	static var sSetProto:Ptr = Ptr.nil();
	static var sDefProp:Ptr = Ptr.nil();
	static var sGetDesc:Ptr = Ptr.nil();
	static var sApply:Ptr = Ptr.nil();
	static var sConstruct:Ptr = Ptr.nil();
	static var sIsExt:Ptr = Ptr.nil();
	static var sPrevExt:Ptr = Ptr.nil();

	public static inline var B_PROXY_CTOR     = 231;
	public static inline var B_PROXY_REVOC    = 232;
	public static inline var B_PROXY_REVOKE   = 233;
	public static inline var B_PROXY_CALL     = 234;
	public static inline var B_REF_GET        = 235;
	public static inline var B_REF_SET        = 236;
	public static inline var B_REF_HAS        = 237;
	public static inline var B_REF_DEL        = 238;
	public static inline var B_REF_OWNKEYS    = 239;
	public static inline var B_REF_GETPROTO   = 240;
	public static inline var B_REF_SETPROTO   = 241;
	public static inline var B_REF_DEFPROP    = 242;
	public static inline var B_REF_GETDESC    = 243;
	public static inline var B_REF_ISEXT      = 244;
	public static inline var B_REF_PREVEXT    = 245;
	public static inline var B_REF_APPLY      = 246;
	public static inline var B_REF_CONSTRUCT  = 247;
	public static inline var B_WM_CTOR        = 248;
	public static inline var B_WM_GET         = 249;
	public static inline var B_WM_SET         = 250;
	public static inline var B_WM_HAS         = 251;
	public static inline var B_WM_DEL         = 252;
	public static inline var B_WS_CTOR        = 253;
	public static inline var B_WS_ADD         = 254;
	public static inline var B_WS_HAS         = 255;
	public static inline var B_WS_DEL         = 256;

	public static function init() {
		hasAnyProxy = false;
		hasWeak = false;
		nextWmId = 1;
		weakTable = new Map();
		symProxyState = Heap.newSym(Heap.internHx("#proxy"), Ptr.nil());
		symWmId = Heap.newSym(Heap.internHx("#wm"), Ptr.nil());
		sGet       = Heap.internHx("get");
		sSet       = Heap.internHx("set");
		sHas       = Heap.internHx("has");
		sDelProp   = Heap.internHx("deleteProperty");
		sOwnKeys   = Heap.internHx("ownKeys");
		sGetProto  = Heap.internHx("getPrototypeOf");
		sSetProto  = Heap.internHx("setPrototypeOf");
		sDefProp   = Heap.internHx("defineProperty");
		sGetDesc   = Heap.internHx("getOwnPropertyDescriptor");
		sApply     = Heap.internHx("apply");
		sConstruct = Heap.internHx("construct");
		sIsExt     = Heap.internHx("isExtensible");
		sPrevExt   = Heap.internHx("preventExtensions");

		// Global Proxy
		var pCtor = Rt.makeNativeFn(B_PROXY_CTOR, 2);
		Rt.markCtor(pCtor);
		Rt.defBuiltin(pCtor, Heap.internHx("revocable"), Rt.nativeFn("revocable", B_PROXY_REVOC, 2));
		Ir.setGlobal("Proxy", pCtor);

		// Global Reflect
		var refl = Heap.newObj(Rt.objProto);
		inline function defR(name:String, bid:Int, arity:Int) {
			var k = Heap.internHx(name);
			Rt.defBuiltin(Val.ofObj(refl), k, Rt.nativeFn(name, bid, arity));
			Rt.markNonEnum(Val.ofObj(refl), k);
		}
		defR("get", B_REF_GET, 2);
		defR("set", B_REF_SET, 3);
		defR("has", B_REF_HAS, 2);
		defR("deleteProperty", B_REF_DEL, 2);
		defR("ownKeys", B_REF_OWNKEYS, 1);
		defR("getPrototypeOf", B_REF_GETPROTO, 1);
		defR("setPrototypeOf", B_REF_SETPROTO, 2);
		defR("defineProperty", B_REF_DEFPROP, 3);
		defR("getOwnPropertyDescriptor", B_REF_GETDESC, 2);
		defR("isExtensible", B_REF_ISEXT, 1);
		defR("preventExtensions", B_REF_PREVEXT, 1);
		defR("apply", B_REF_APPLY, 3);
		defR("construct", B_REF_CONSTRUCT, 2);
		Rt.defineOwnRaw(refl, Rt.symToStringTag, Val.ofStr(Heap.internHx("Reflect")), Val.A_HIDDEN | Val.A_READONLY);
		Ir.setGlobal("Reflect", Val.ofObj(refl));

		// Global WeakMap & WeakSet
		wmProto = Val.ofObj(Heap.newObj(Rt.objProto));
		wsProto = Val.ofObj(Heap.newObj(Rt.objProto));
		inline function defW(proto:I64, name:String, bid:Int, arity:Int) {
			var k = Heap.internHx(name);
			Rt.objSetOwn(Val.asPtr(proto), k, Rt.nativeFn(name, bid, arity));
			Rt.markNonEnum(proto, k);
		}
		defW(wmProto, "get", B_WM_GET, 1);
		defW(wmProto, "set", B_WM_SET, 2);
		defW(wmProto, "has", B_WM_HAS, 1);
		defW(wmProto, "delete", B_WM_DEL, 1);
		Rt.objSetOwn(Val.asPtr(wmProto), Rt.symToStringTag, Val.ofStr(Heap.internHx("WeakMap")));
		Heap.markProto(wmProto);
		var wmCtor = Rt.makeNativeFn(B_WM_CTOR, 0);
		Rt.defineCtorProto(wmCtor, wmProto);
		Ir.setGlobal("WeakMap", wmCtor);

		defW(wsProto, "add", B_WS_ADD, 1);
		defW(wsProto, "has", B_WS_HAS, 1);
		defW(wsProto, "delete", B_WS_DEL, 1);
		Rt.objSetOwn(Val.asPtr(wsProto), Rt.symToStringTag, Val.ofStr(Heap.internHx("WeakSet")));
		Heap.markProto(wsProto);
		var wsCtor = Rt.makeNativeFn(B_WS_CTOR, 0);
		Rt.defineCtorProto(wsCtor, wsProto);
		Ir.setGlobal("WeakSet", wsCtor);
	}

	public static function onSweepDeadKey(p:Ptr) {
		if (!hasWeak) return;
		weakTable.remove(Std.string(p.toI64()));
	}

	// Ephemeron marking: for every live key in weakTable, mark its associated values.
	// Returns true if any new value was marked (requiring another mark-stack drain).
	public static function markWeakValues(markVal:I64->Void, isMinor:Bool):Bool {
		if (!hasWeak) return false;
		var markedAny = false;
		for (rec in weakTable) {
			var m = Mem.getU8(rec.ptr, -3);
			var keyAlive = isMinor ? (m != 0) : ((m & 1) != 0);
			if (keyAlive) {
				for (v in rec.entries) {
					if (Val.isPtr(v)) {
						var vp = Val.asPtr(v);
						var vm = Mem.getU8(vp, -3);
						var need = isMinor ? (vm == 0) : ((vm & 1) == 0);
						if (need) {
							markVal(v);
							markedAny = true;
						}
					}
				}
			}
		}
		return markedAny;
	}

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		markVal(wmProto);
		markVal(wsProto);
		markPtr(symProxyState);
		markPtr(symWmId);
		markPtr(sGet); markPtr(sSet); markPtr(sHas); markPtr(sDelProp);
		markPtr(sOwnKeys); markPtr(sGetProto); markPtr(sSetProto);
		markPtr(sDefProp); markPtr(sGetDesc); markPtr(sApply);
		markPtr(sConstruct); markPtr(sIsExt); markPtr(sPrevExt);
	}

	public static inline function isProxy(v:I64):Bool {
		if (!hasAnyProxy) return false;
		return getState(v) != Ptr.nil();
	}

	public static function getState(v:I64):Ptr {
		if (!hasAnyProxy) return Ptr.nil();
		if (Val.isObj(v)) {
			var o = Val.asPtr(v);
			if ((Mem.getU16(o, -2) & 1) == 0) return Ptr.nil();
			var st = Rt.objGetOwn(o, symProxyState);
			return Val.isArr(st) ? Val.asPtr(st) : Ptr.nil();
		}
		if (Val.isFn(v)) {
			var f = Val.asPtr(v);
			if (Mem.getI32(f, Val.FN_PROTO_ID) == -(B_PROXY_CALL + 1)) {
				var st = Mem.getI64(f, Val.FN_HOME);
				return Val.isArr(st) ? Val.asPtr(st) : Ptr.nil();
			}
		}
		return Ptr.nil();
	}

	static inline function keyToVal(key:Ptr):I64 {
		return Heap.isSymPtr(key) ? Val.ofSym(key) : Val.ofStr(key);
	}

	public static function makeProxy(target:I64, handler:I64):{proxy:I64, state:I64} {
		// [0]=target, [1]=handler, [2]=revoked(0/1)
		var st = Heap.newArr(3, 3, Val.ELEM_VAL, Rt.arrProto);
		Heap.arrSet(st, 0, target);
		Heap.arrSet(st, 1, handler);
		Heap.arrSet(st, 2, Val.ofInt(0));
		var stVal = Val.ofArr(st);
		hasAnyProxy = true;
		if (Val.isFn(target)) {
			var arity = Mem.getI32(Val.asPtr(target), Val.FN_ARITY);
			return { proxy: Rt.makeBoundNative(B_PROXY_CALL, arity, stVal), state: stVal };
		}
		var o = Heap.newObj(Rt.objProto);
		Heap.objToDict(o);
		Mem.setI16(o, -2, Mem.getU16(o, -2) | 1);
		Heap.markSlabHasExt(o);
		Rt.objSetOwn(o, symProxyState, stVal);
		return { proxy: Val.ofObj(o), state: stVal };
	}

	static function checkRevoked(st:Ptr):Bool {
		if (Val.asInt(Heap.arrGet(st, 2)) != 0) {
			Rt.throwError("TypeError", "Cannot perform operation on a proxy that has been revoked");
			return true;
		}
		return false;
	}

	public static function trapGet(proxy:I64, key:Ptr, recv:I64):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sGet);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.getPropWithRecv(target, recv, key);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'get' on proxy: trap is not a function");
		var a3 = Mem.stack(24);
		Mem.setI64(a3, 0, target);
		Mem.setI64(a3, 8, keyToVal(key));
		Mem.setI64(a3, 16, recv);
		return Rt.callJsFn(trap, handler, a3, 3);
	}

	public static function trapSet(proxy:I64, key:Ptr, val:I64, recv:I64):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sSet);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.setProp(target, key, val);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'set' on proxy: trap is not a function");
		var a4 = Mem.stack(32);
		Mem.setI64(a4, 0, target);
		Mem.setI64(a4, 8, keyToVal(key));
		Mem.setI64(a4, 16, val);
		Mem.setI64(a4, 24, recv);
		// (the trap's own code starts from sloppy writes; a falsy result is a refused write)
		var owner = Rt.writeOwner;
		Rt.writeOwner = -1;
		var r = Rt.callJsFn(trap, handler, a4, 4);
		Rt.writeOwner = owner;
		if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
		return Rt.truthy(r) ? val : Rt.refusedWrite(proxy, key, val);
	}

	public static function trapHas(proxy:I64, key:I64):Bool {
		var st = getState(proxy);
		if (checkRevoked(st)) return false;
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sHas);
		if (Rt.hasExc) return false;
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.inOp(key, target);
		if (!Val.isFn(trap)) { Rt.throwError("TypeError", "'has' on proxy: trap is not a function"); return false; }
		var kp = Rt.toPropKey(key);
		if (Rt.hasExc) return false;
		var a2 = Mem.stack(16);
		Mem.setI64(a2, 0, target);
		Mem.setI64(a2, 8, keyToVal(kp));
		var r = Rt.callJsFn(trap, handler, a2, 2);
		return r == Val.EXC() ? false : Rt.truthy(r);
	}

	public static function trapDelete(proxy:I64, key:I64):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sDelProp);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.delElem(target, key);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'deleteProperty' on proxy: trap is not a function");
		var kp = Rt.toPropKey(key);
		if (Rt.hasExc) return Val.EXC();
		var a2 = Mem.stack(16);
		Mem.setI64(a2, 0, target);
		Mem.setI64(a2, 8, keyToVal(kp));
		var r = Rt.callJsFn(trap, handler, a2, 2);
		return r == Val.EXC() ? Val.EXC() : Val.ofBool(Rt.truthy(r));
	}

	public static function trapGetOwnPropDesc(proxy:I64, key:Ptr):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sGetDesc);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.getOwnDescObj(target, key);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'getOwnPropertyDescriptor' on proxy: trap is not a function");
		var a2 = Mem.stack(16);
		Mem.setI64(a2, 0, target);
		Mem.setI64(a2, 8, keyToVal(key));
		return Rt.callJsFn(trap, handler, a2, 2);
	}

	public static function trapOwnKeys(proxy:I64):Ptr {
		var st = getState(proxy);
		if (checkRevoked(st)) return Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto);
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sOwnKeys);
		if (Rt.hasExc) return Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto);
		if (trap == Val.UNDEF() || trap == Val.NULL()) return ownKeysAll(target);
		if (!Val.isFn(trap)) { Rt.throwError("TypeError", "'ownKeys' on proxy: trap is not a function"); return Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto); }
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, target);
		var r = Rt.callJsFn(trap, handler, a1, 1);
		if (r == Val.EXC() || Rt.hasExc) return Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto);
		if (Val.isArr(r)) return Val.asPtr(r);
		return Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto);
	}

	// [[IsExtensible]] (10.5.3 for a proxy: its trap's answer must be its target's): a boolean, or EXC
	public static function isExtensible(v:I64):I64 {
		if (hasAnyProxy && isProxy(v)) {
			var st = getState(v);
			if (checkRevoked(st)) return Val.EXC();
			var target = Heap.arrGet(st, 0);
			var handler = Heap.arrGet(st, 1);
			var trap = Rt.getProp(handler, sIsExt);
			if (Rt.hasExc) return Val.EXC();
			if (trap == Val.UNDEF() || trap == Val.NULL()) return isExtensible(target);
			if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'isExtensible' on proxy: trap is not a function");
			var a1 = Mem.stack(8);
			Mem.setI64(a1, 0, target);
			var r = Rt.callJsFn(trap, handler, a1, 1);
			if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
			var t = isExtensible(target);
			if (t == Val.EXC()) return t;
			if (Rt.truthy(r) != (t == Val.TRUE())) return Rt.throwError("TypeError", "'isExtensible' on proxy: trap result does not reflect extensibility of proxy target");
			return t;
		}
		if (Val.isArr(v)) return Val.ofBool(Rt.arrayIsExtensible(Val.asPtr(v)));
		if (Val.isFn(v)) {
			var pr = Mem.getPtr(Val.asPtr(v), Val.FN_PROPS);
			return Val.ofBool(pr.isNull() || (Rt.getObjFlags(pr) & 1) == 0);
		}
		return Val.ofBool(!Val.isObj(v) || (Rt.getObjFlags(Val.asPtr(v)) & 1) == 0);
	}

	// [[PreventExtensions]] (10.5.4 for a proxy: true only where its target is then not extensible): a boolean, or EXC
	public static function preventExtensions(v:I64):I64 {
		if (hasAnyProxy && isProxy(v)) {
			var st = getState(v);
			if (checkRevoked(st)) return Val.EXC();
			var target = Heap.arrGet(st, 0);
			var handler = Heap.arrGet(st, 1);
			var trap = Rt.getProp(handler, sPrevExt);
			if (Rt.hasExc) return Val.EXC();
			if (trap == Val.UNDEF() || trap == Val.NULL()) return preventExtensions(target);
			if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'preventExtensions' on proxy: trap is not a function");
			var a1 = Mem.stack(8);
			Mem.setI64(a1, 0, target);
			var r = Rt.callJsFn(trap, handler, a1, 1);
			if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
			if (Rt.truthy(r)) {
				var t = isExtensible(target);
				if (t == Val.EXC()) return t;
				if (t == Val.TRUE()) return Rt.throwError("TypeError", "'preventExtensions' on proxy: trap returned truish but the proxy target is extensible");
				return Val.TRUE();
			}
			return Val.FALSE();
		}
		if (Val.isObj(v)) Rt.setObjFlags(Val.asPtr(v), Rt.getObjFlags(Val.asPtr(v)) | 1);
		else if (Val.isArr(v)) Rt.arrayPreventExtensions(Val.asPtr(v));
		else if (Val.isFn(v)) {
			var pr = Rt.fnEnsureProps(Val.asPtr(v));
			Rt.setObjFlags(pr, Rt.getObjFlags(pr) | 1);
		}
		return Val.TRUE();
	}

	public static function trapGetProto(proxy:I64):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sGetProto);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.getPrototypeOf(target);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'getPrototypeOf' on proxy: trap is not a function");
		var a1 = Mem.stack(8);
		Mem.setI64(a1, 0, target);
		return Rt.callJsFn(trap, handler, a1, 1);
	}

	public static function trapSetProto(proxy:I64, proto:I64):I64 {
		var st = getState(proxy);
		if (checkRevoked(st)) return Val.EXC();
		var target = Heap.arrGet(st, 0);
		var handler = Heap.arrGet(st, 1);
		var trap = Rt.getProp(handler, sSetProto);
		if (Rt.hasExc) return Val.EXC();
		if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.setPrototypeOf(target, proto, true);
		if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'setPrototypeOf' on proxy: trap is not a function");
		var a2 = Mem.stack(16);
		Mem.setI64(a2, 0, target);
		Mem.setI64(a2, 8, proto);
		var r = Rt.callJsFn(trap, handler, a2, 2);
		if (r == Val.EXC()) return Val.EXC();
		if (!Rt.truthy(r)) return Rt.throwError("TypeError", "'setPrototypeOf' on proxy: trap returned falsish");
		return proxy;
	}

	public static function ownKeysAll(target:I64):Ptr {
		var ks = Rt.getOwnKeysArr(target, true);
		var syms = Rt.getOwnSymsArr(target);
		var nk = Mem.getI32(ks, Val.ARR_LEN);
		var ns = Mem.getI32(syms, Val.ARR_LEN);
		var out = Heap.newArr(nk + ns, nk + ns, Val.ELEM_VAL, Rt.arrProto);
		var dd = Mem.getPtr(out, Val.ARR_DATA);
		var kd = Mem.getPtr(ks, Val.ARR_DATA);
		var sd = Mem.getPtr(syms, Val.ARR_DATA);
		for (i in 0...nk) Mem.setI64(dd, i * 8, Mem.getI64(kd, i * 8));
		for (i in 0...ns) Mem.setI64(dd, (nk + i) * 8, Mem.getI64(sd, i * 8));
		return out;
	}

	static function isObjLike(v:I64):Bool return Val.isObj(v) || Val.isArr(v) || Val.isFn(v);

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		switch bid {
			case B_PROXY_CTOR:
				if (!Rt.isCtorCall) return Rt.throwError("TypeError", "Constructor Proxy requires 'new'");
				var target = argAt(0), handler = argAt(1);
				if (!isObjLike(target) || !isObjLike(handler)) return Rt.throwError("TypeError", "Cannot create proxy with a non-object as target or handler");
				return makeProxy(target, handler).proxy;

			case B_PROXY_REVOC:
				var target = argAt(0), handler = argAt(1);
				if (!isObjLike(target) || !isObjLike(handler)) return Rt.throwError("TypeError", "Cannot create proxy with a non-object as target or handler");
				var p = makeProxy(target, handler);
				var rev = Rt.makeBoundNative(B_PROXY_REVOKE, 0, p.state);
				var o = Heap.newObj(Rt.objProto);
				Rt.objSetOwn(o, Heap.internHx("proxy"), p.proxy);
				Rt.objSetOwn(o, Heap.internHx("revoke"), rev);
				return Val.ofObj(o);

			case B_PROXY_REVOKE:
				var stVal = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				if (Val.isArr(stVal)) {
					var st = Val.asPtr(stVal);
					Heap.arrSet(st, 2, Val.ofInt(1));
					Heap.arrSet(st, 0, Val.NULL());
					Heap.arrSet(st, 1, Val.NULL());
				}
				return Val.UNDEF();

			case B_PROXY_CALL:
				var stVal = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				if (!Val.isArr(stVal)) return Rt.throwError("TypeError", "Invalid proxy");
				var st = Val.asPtr(stVal);
				if (checkRevoked(st)) return Val.EXC();
				var target = Heap.arrGet(st, 0);
				var handler = Heap.arrGet(st, 1);
				var argArr = Heap.newArr(argc, argc, Val.ELEM_VAL, Rt.arrProto);
				for (i in 0...argc) Heap.arrSet(argArr, i, Mem.getI64(args, i * 8));
				if (Rt.isCtorCall) {
					var trap = Rt.getProp(handler, sConstruct);
					if (Rt.hasExc) return Val.EXC();
					if (trap == Val.UNDEF() || trap == Val.NULL()) return Vm.callNew(target, args, argc);
					if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'construct' on proxy: trap is not a function");
					var a3 = Mem.stack(24);
					Mem.setI64(a3, 0, target);
					Mem.setI64(a3, 8, Val.ofArr(argArr));
					Mem.setI64(a3, 16, Val.ofFn(Rt.curBuiltinFn));
					var prevC = Rt.isCtorCall;
					Rt.isCtorCall = false;
					var r = Rt.callJsFn(trap, handler, a3, 3);
					Rt.isCtorCall = prevC;
					if (r == Val.EXC()) return Val.EXC();
					if (!isObjLike(r)) return Rt.throwError("TypeError", "'construct' on proxy: trap returned non-object");
					return r;
				} else {
					var trap = Rt.getProp(handler, sApply);
					if (Rt.hasExc) return Val.EXC();
					if (trap == Val.UNDEF() || trap == Val.NULL()) return Rt.callJsFn(target, self, args, argc);
					if (!Val.isFn(trap)) return Rt.throwError("TypeError", "'apply' on proxy: trap is not a function");
					var a3 = Mem.stack(24);
					Mem.setI64(a3, 0, target);
					Mem.setI64(a3, 8, self);
					Mem.setI64(a3, 16, Val.ofArr(argArr));
					return Rt.callJsFn(trap, handler, a3, 3);
				}

			// ---- Reflect ----
			case B_REF_GET:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.get called on non-object");
				var kp = Rt.toPropKey(argAt(1)); if (Rt.hasExc) return Val.EXC();
				var recv = argc > 2 ? argAt(2) : t;
				return Rt.getPropWithRecv(t, recv, kp);

			case B_REF_SET:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.set called on non-object");
				var kp = Rt.toPropKey(argAt(1)); if (Rt.hasExc) return Val.EXC();
				var val = argAt(2);
				var recv = argc > 3 ? argAt(3) : t;
				if (isProxy(t)) {
					var st = getState(t);
					if (checkRevoked(st)) return Val.EXC();
					var handler = Heap.arrGet(st, 1);
					var trap = Rt.getProp(handler, sSet);
					if (Rt.hasExc) return Val.EXC();
					if (Val.isFn(trap)) {
						var a4 = Mem.stack(32);
						Mem.setI64(a4, 0, Heap.arrGet(st, 0));
						Mem.setI64(a4, 8, keyToVal(kp));
						Mem.setI64(a4, 16, val);
						Mem.setI64(a4, 24, recv);
						var r = Rt.callJsFn(trap, handler, a4, 4);
						return r == Val.EXC() ? Val.EXC() : Val.ofBool(Rt.truthy(r));
					}
					t = Heap.arrGet(st, 0);
				}
				// (a typed array's [[Set]] for another receiver: an index outside it is true, nothing converted)
				if (recv != t && ArrayRt.isTyped(t)) {
					var idx = Rt.parseArrayIdx(kp);
					if (idx >= 0 && idx >= Mem.getI32(Val.asPtr(t), Val.ARR_LEN)) return Val.TRUE();
				}
				// ([[Set]]'s result: false where the write was refused, never a throw for it)
				var owner = Rt.writeOwner;
				Rt.writeOwner = -1;
				Rt.writeRefused = false;
				var r = Rt.setProp(t, kp, val);
				Rt.writeOwner = owner;
				return r == Val.EXC() ? Val.EXC() : Val.ofBool(!Rt.writeRefused);

			case B_REF_HAS:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.has called on non-object");
				return Val.ofBool(Rt.inOp(argAt(1), t));

			case B_REF_DEL:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.deleteProperty called on non-object");
				return Rt.delElem(t, argAt(1));

			case B_REF_OWNKEYS:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.ownKeys called on non-object");
				return Val.ofArr(isProxy(t) ? trapOwnKeys(t) : ownKeysAll(t));

			case B_REF_GETPROTO:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.getPrototypeOf called on non-object");
				return Rt.getPrototypeOf(t);

			case B_REF_SETPROTO:
				var t = argAt(0), p = argAt(1);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.setPrototypeOf called on non-object");
				var r = Rt.setPrototypeOf(t, p, false);
				if (r == Val.EXC()) { Rt.hasExc = false; return Val.FALSE(); }
				return Val.TRUE();

			case B_REF_DEFPROP:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.defineProperty called on non-object");
				var kp = Rt.toPropKey(argAt(1)); if (Rt.hasExc) return Val.EXC();
				var r = Rt.defineOwnProp(t, kp, argAt(2));
				if (r == Val.EXC()) { Rt.hasExc = false; return Val.FALSE(); }
				return Val.TRUE();

			case B_REF_GETDESC:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.getOwnPropertyDescriptor called on non-object");
				var kp = Rt.toPropKey(argAt(1)); if (Rt.hasExc) return Val.EXC();
				return Rt.getOwnDescObj(t, kp);

			case B_REF_ISEXT:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.isExtensible called on non-object");
				return isExtensible(t);

			case B_REF_PREVEXT:
				var t = argAt(0);
				if (!isObjLike(t)) return Rt.throwError("TypeError", "Reflect.preventExtensions called on non-object");
				return preventExtensions(t);

			case B_REF_APPLY:
				var fn = argAt(0), thisArg = argAt(1), list = argAt(2);
				if (!Val.isFn(fn)) return Rt.throwError("TypeError", "Reflect.apply target is not a function");
				if (!isObjLike(list)) return Rt.throwError("TypeError", "CreateListFromArrayLike called on non-object");
				var len = Val.isArr(list) ? Mem.getI32(Val.asPtr(list), Val.ARR_LEN) : Rt.toInt32(Rt.getProp(list, Rt.sLength));
				if (Rt.hasExc) return Val.EXC();
				var buf = len <= 16 ? Mem.stack(128) : LibC.malloc((len * 8 : I64));
				for (i in 0...len) {
					var el = Val.isArr(list) ? Heap.arrGet(Val.asPtr(list), i) : Rt.getElemIC(list, Val.ofInt(i), Ptr.nil());
					if (Rt.hasExc) { if (len > 16) LibC.free(buf); return Val.EXC(); }
					Mem.setI64(buf, i * 8, el);
				}
				var r = Rt.callJsFn(fn, thisArg, buf, len);
				if (len > 16) LibC.free(buf);
				return r;

			case B_REF_CONSTRUCT:
				var fn = argAt(0), list = argAt(1);
				var nt = argc > 2 ? argAt(2) : fn;
				if (!Rt.isConstructor(fn)) return Rt.throwError("TypeError", "Reflect.construct target is not a constructor");
				if (!Rt.isConstructor(nt)) return Rt.throwError("TypeError", "Reflect.construct newTarget is not a constructor");
				if (!isObjLike(list)) return Rt.throwError("TypeError", "CreateListFromArrayLike called on non-object");
				var len = Val.isArr(list) ? Mem.getI32(Val.asPtr(list), Val.ARR_LEN) : Rt.toInt32(Rt.getProp(list, Rt.sLength));
				if (Rt.hasExc) return Val.EXC();
				var buf = len <= 16 ? Mem.stack(128) : LibC.malloc((len * 8 : I64));
				for (i in 0...len) {
					var el = Val.isArr(list) ? Heap.arrGet(Val.asPtr(list), i) : Rt.getElemIC(list, Val.ofInt(i), Ptr.nil());
					if (Rt.hasExc) { if (len > 16) LibC.free(buf); return Val.EXC(); }
					Mem.setI64(buf, i * 8, el);
				}
				var r = Vm.callNewWithTarget(fn, buf, len, nt);
				if (len > 16) LibC.free(buf);
				return r;

			// ---- WeakMap & WeakSet ----
			case B_WM_CTOR:
				var o = Heap.newObj(wmProto);
				var id = nextWmId++;
				Rt.objSetOwn(o, symWmId, Val.ofInt(id));
				var mv = Val.ofObj(o);
				if (argc > 0) {
					var init = Mem.getI64(args, 0);
					if (init != Val.UNDEF() && init != Val.NULL()) {
						var itVal = Rt.forOfStart(init);
						if (itVal == Val.EXC() || Rt.hasExc) return Val.EXC();
						while (true) {
							var pair = Rt.forOfNext(itVal);
							if (pair == Val.EXC() || Rt.hasExc) return Val.EXC();
							if (pair == Val.HOLE()) break;
							var k = Rt.getElemIC(pair, Val.ofInt(0), Ptr.nil()); if (Rt.hasExc) return Val.EXC();
							var v = Rt.getElemIC(pair, Val.ofInt(1), Ptr.nil()); if (Rt.hasExc) return Val.EXC();
							if (!isObjLike(k)) return Rt.throwError("TypeError", "Invalid value used as weak map key");
							weakSet(id, Val.asPtr(k), v);
						}
					}
				}
				return mv;
			case B_WM_GET:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakMap.prototype.get called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Val.UNDEF();
				var rec = weakTable.get(Std.string(Val.asPtr(k).toI64()));
				if (rec == null || !rec.entries.exists(id)) return Val.UNDEF();
				return rec.entries.get(id);
			case B_WM_SET:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakMap.prototype.set called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Rt.throwError("TypeError", "Invalid value used as weak map key");
				weakSet(id, Val.asPtr(k), argAt(1));
				return self;
			case B_WM_HAS:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakMap.prototype.has called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Val.FALSE();
				var rec = weakTable.get(Std.string(Val.asPtr(k).toI64()));
				return Val.ofBool(rec != null && rec.entries.exists(id));
			case B_WM_DEL:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakMap.prototype.delete called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Val.FALSE();
				var rec = weakTable.get(Std.string(Val.asPtr(k).toI64()));
				return Val.ofBool(rec != null && rec.entries.remove(id));

			case B_WS_CTOR:
				var o = Heap.newObj(wsProto);
				var id = nextWmId++;
				Rt.objSetOwn(o, symWmId, Val.ofInt(id));
				var sv = Val.ofObj(o);
				if (argc > 0) {
					var init = Mem.getI64(args, 0);
					if (init != Val.UNDEF() && init != Val.NULL()) {
						var itVal = Rt.forOfStart(init);
						if (itVal == Val.EXC() || Rt.hasExc) return Val.EXC();
						while (true) {
							var k = Rt.forOfNext(itVal);
							if (k == Val.EXC() || Rt.hasExc) return Val.EXC();
							if (k == Val.HOLE()) break;
							if (!isObjLike(k)) return Rt.throwError("TypeError", "Invalid value used in weak set");
							weakSet(id, Val.asPtr(k), Val.TRUE());
						}
					}
				}
				return sv;
			case B_WS_ADD:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakSet.prototype.add called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Rt.throwError("TypeError", "Invalid value used in weak set");
				weakSet(id, Val.asPtr(k), Val.TRUE());
				return self;
			case B_WS_HAS:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakSet.prototype.has called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Val.FALSE();
				var rec = weakTable.get(Std.string(Val.asPtr(k).toI64()));
				return Val.ofBool(rec != null && rec.entries.exists(id));
			case B_WS_DEL:
				var id = getWmId(self);
				if (id < 0) return Rt.throwError("TypeError", "Method WeakSet.prototype.delete called on incompatible receiver");
				var k = argAt(0);
				if (!isObjLike(k)) return Val.FALSE();
				var rec = weakTable.get(Std.string(Val.asPtr(k).toI64()));
				return Val.ofBool(rec != null && rec.entries.remove(id));

			case _:
				return Val.UNDEF();
		}
	}

	static inline function getWmId(v:I64):Int {
		if (!Val.isObj(v)) return -1;
		var idv = Rt.objGetOwn(Val.asPtr(v), symWmId);
		return Val.isInt(idv) ? Val.asInt(idv) : -1;
	}

	static function weakSet(id:Int, keyPtr:Ptr, val:I64) {
		hasWeak = true;
		Mem.setI16(keyPtr, -2, Mem.getU16(keyPtr, -2) | 1);
		Heap.markSlabHasExt(keyPtr);
		var addr = Std.string(keyPtr.toI64());
		var rec = weakTable.get(addr);
		if (rec == null) {
			rec = { ptr: keyPtr, entries: new Map() };
			weakTable.set(addr, rec);
		}
		rec.entries.set(id, val);
	}
}
