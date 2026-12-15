package helder.js;

import helder.js.Val;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// ES6+ Promise runtime and FIFO microtask queue (100% GC-managed state, zero off-heap leaks).
class Microtask {
	public var kind:Int; // 0=user callback, 1=promise reaction, 2=thenable unwrap, 3=async resume
	public var fn:I64;
	public var arg:I64;
	public var child:I64;
	public var flag:Int;
	public function new(kind:Int, fn:I64, arg:I64, child:I64, flag:Int) {
		this.kind = kind;
		this.fn = fn;
		this.arg = arg;
		this.child = child;
		this.flag = flag;
	}
}

@:hxmc.unsafe(gc)
class PromiseRt {
	public static var promiseProto:I64 = (0 : I64);
	public static var symPromState:Ptr = Ptr.nil();
	static var sThen:Ptr = Ptr.nil();
	static var sStatus:Ptr = Ptr.nil();
	static var sReason:Ptr = Ptr.nil();
	static var sFulfilled:Ptr = Ptr.nil();
	static var sRejected:Ptr = Ptr.nil();
	static var sPromise:Ptr = Ptr.nil();
	static var sResolve:Ptr = Ptr.nil();
	static var sReject:Ptr = Ptr.nil();

	// Microtask queue (FIFO)
	static var queue:Array<Microtask> = [];
	static var qHead:Int = 0;

	// Hook for async/await resume (wired by AsyncRt/Vm)
	public static var onAsyncResume:(I64, I64, Int) -> Void = null;

	public static inline var STATE_PENDING   = 0;
	public static inline var STATE_FULFILLED = 1;
	public static inline var STATE_REJECTED  = 2;

	public static inline var B_PROM_CTOR      = 200;
	public static inline var B_PROM_THEN      = 201;
	public static inline var B_PROM_CATCH     = 202;
	public static inline var B_PROM_FINALLY   = 203;
	public static inline var B_PROM_RESOLVE   = 204;
	public static inline var B_PROM_REJECT    = 205;
	public static inline var B_PROM_ALL       = 206;
	public static inline var B_PROM_RACE      = 207;
	public static inline var B_PROM_ALLSETTL  = 208;
	public static inline var B_PROM_ANY       = 209;
	public static inline var B_PROM_WITHRES   = 210;
	public static inline var B_PROM_DO_RES    = 211; // bound resolve(v)
	public static inline var B_PROM_DO_REJ    = 212; // bound reject(r)
	public static inline var B_PROM_FIN_FUL   = 213; // finally fulfilled wrapper
	public static inline var B_PROM_FIN_REJ   = 214; // finally rejected wrapper
	public static inline var B_PROM_FIN_RET   = 215; // () => savedVal / throw savedReason
	public static inline var B_PROM_ALL_FUL   = 216; // Promise.all/allSettled/any element callback
	public static inline var B_PROM_ALL_REJ   = 217;
	public static inline var B_QUEUE_MICRO    = 218;

	public static function init() {
		queue = [];
		qHead = 0;
		symPromState = Heap.newSym(Heap.internHx("#promise"), Ptr.nil());
		sThen      = Heap.internHx("then");
		sStatus    = Heap.internHx("status");
		sReason    = Heap.internHx("reason");
		sFulfilled = Heap.internHx("fulfilled");
		sRejected  = Heap.internHx("rejected");
		sPromise   = Heap.internHx("promise");
		sResolve   = Heap.internHx("resolve");
		sReject    = Heap.internHx("reject");

		promiseProto = Val.ofObj(Heap.newObj(Rt.objProto));
		inline function defM(name:String, bid:Int, arity:Int) {
			var ks = Heap.internHx(name);
			Rt.objSetOwn(Val.asPtr(promiseProto), ks, Rt.makeNativeFn(bid, arity));
			Rt.markNonEnum(promiseProto, ks);
		}
		defM("then", B_PROM_THEN, 2);
		defM("catch", B_PROM_CATCH, 1);
		defM("finally", B_PROM_FINALLY, 1);
		Rt.objSetOwn(Val.asPtr(promiseProto), Rt.symToStringTag, Val.ofStr(Heap.internHx("Promise")));
		Heap.markProto(promiseProto);

		var ctor = Rt.makeNativeFn(B_PROM_CTOR, 1);
		Rt.fnSetProp(Val.asPtr(ctor), Rt.sPrototype, promiseProto);
		Rt.objSetOwn(Val.asPtr(promiseProto), Rt.sConstructor, ctor);
		Rt.markNonEnum(promiseProto, Rt.sConstructor);
		Rt.fnSetProp(Val.asPtr(ctor), sResolve, Rt.makeNativeFn(B_PROM_RESOLVE, 1));
		Rt.fnSetProp(Val.asPtr(ctor), sReject, Rt.makeNativeFn(B_PROM_REJECT, 1));
		Rt.fnSetProp(Val.asPtr(ctor), Heap.internHx("all"), Rt.makeNativeFn(B_PROM_ALL, 1));
		Rt.fnSetProp(Val.asPtr(ctor), Heap.internHx("race"), Rt.makeNativeFn(B_PROM_RACE, 1));
		Rt.fnSetProp(Val.asPtr(ctor), Heap.internHx("allSettled"), Rt.makeNativeFn(B_PROM_ALLSETTL, 1));
		Rt.fnSetProp(Val.asPtr(ctor), Heap.internHx("any"), Rt.makeNativeFn(B_PROM_ANY, 1));
		Rt.fnSetProp(Val.asPtr(ctor), Heap.internHx("withResolvers"), Rt.makeNativeFn(B_PROM_WITHRES, 0));
		Ir.setGlobal("Promise", ctor);
		Ir.setGlobal("queueMicrotask", Rt.makeNativeFn(B_QUEUE_MICRO, 1));
	}

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		markVal(promiseProto);
		markPtr(symPromState);
		markPtr(sThen); markPtr(sStatus); markPtr(sReason);
		markPtr(sFulfilled); markPtr(sRejected);
		markPtr(sPromise); markPtr(sResolve); markPtr(sReject);
		for (i in qHead...queue.length) {
			var m = queue[i];
			markVal(m.fn);
			markVal(m.arg);
			markVal(m.child);
		}
	}

	public static inline function isPromise(v:I64):Bool {
		return Val.isObj(v) && Rt.objGetOwn(Val.asPtr(v), symPromState) != Val.HOLE();
	}

	static inline function getStateArr(pVal:I64):Ptr {
		if (!Val.isObj(pVal)) return Ptr.nil();
		var st = Rt.objGetOwn(Val.asPtr(pVal), symPromState);
		return Val.isArr(st) ? Val.asPtr(st) : Ptr.nil();
	}

	public static function makePromise():I64 {
		var o = Heap.newObj(promiseProto);
		// [0]=state(0/1/2), [1]=result, [2]=reactions Arr or UNDEF, [3]=handled(0/1)
		var st = Heap.newArr(4, 4, Val.ELEM_VAL, Rt.arrProto);
		var sd = Mem.getPtr(st, Val.ARR_DATA);
		Mem.setI64(sd, 0, Val.ofInt(STATE_PENDING));
		Mem.setI64(sd, 8, Val.UNDEF());
		Mem.setI64(sd, 16, Val.UNDEF());
		Mem.setI64(sd, 24, Val.ofInt(0));
		Rt.objSetOwn(o, symPromState, Val.ofArr(st));
		return Val.ofObj(o);
	}

	static function makeResolveRejectPair(pVal:I64):{res:I64, rej:I64} {
		// Shared state [0]=promise, [1]=alreadyResolved(int 0/1)
		var pair = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
		var d = Mem.getPtr(pair, Val.ARR_DATA);
		Mem.setI64(d, 0, pVal);
		Mem.setI64(d, 8, Val.ofInt(0));
		var pv = Val.ofArr(pair);
		return {
			res: Rt.makeBoundNative(B_PROM_DO_RES, 1, pv),
			rej: Rt.makeBoundNative(B_PROM_DO_REJ, 1, pv)
		};
	}

	public static function resolvePromise(pVal:I64, val:I64):Void {
		var st = getStateArr(pVal);
		if (st.isNull()) return;
		if (Val.asInt(Heap.arrGet(st, 0)) != STATE_PENDING) return;
		if (val == pVal) {
			rejectPromise(pVal, makeTypeErrorVal("Chaining cycle detected for promise"));
			return;
		}
		if (Val.isObj(val) || Val.isFn(val)) {
			var thenVal = Rt.getProp(val, sThen);
			if (Rt.hasExc) {
				var err = Rt.excVal;
				Rt.hasExc = false;
				rejectPromise(pVal, err);
				return;
			}
			if (Val.isFn(thenVal)) {
				queue.push(new Microtask(2, thenVal, val, pVal, 0));
				return;
			}
		}
		settlePromise(pVal, st, STATE_FULFILLED, val);
	}

	public static function rejectPromise(pVal:I64, reason:I64):Void {
		var st = getStateArr(pVal);
		if (st.isNull()) return;
		if (Val.asInt(Heap.arrGet(st, 0)) != STATE_PENDING) return;
		settlePromise(pVal, st, STATE_REJECTED, reason);
	}

	static function settlePromise(pVal:I64, st:Ptr, newState:Int, val:I64):Void {
		Heap.arrSet(st, 0, Val.ofInt(newState));
		Heap.arrSet(st, 1, val);
		var rx = Heap.arrGet(st, 2);
		Heap.arrSet(st, 2, Val.UNDEF());
		if (Val.isArr(rx)) {
			var ra = Val.asPtr(rx);
			var n = Mem.getI32(ra, Val.ARR_LEN);
			var i = 0;
			while (i + 3 < n) {
				var onFul = Heap.arrGet(ra, i);
				var onRej = Heap.arrGet(ra, i + 1);
				var child = Heap.arrGet(ra, i + 2);
				var mode = Val.asInt(Heap.arrGet(ra, i + 3));
				if (mode == 1) {
					// Async function resume reaction: child = asyncState, flag = newState
					queue.push(new Microtask(3, Val.UNDEF(), val, child, newState));
				} else {
					var cb = newState == STATE_FULFILLED ? onFul : onRej;
					queue.push(new Microtask(1, cb, val, child, newState));
				}
				i += 4;
			}
		}
	}

	public static function attachAsyncResume(pVal:I64, asyncState:I64):Void {
		var pv = isPromise(pVal) ? pVal : {
			var p = makePromise();
			resolvePromise(p, pVal);
			p;
		};
		var st = getStateArr(pv);
		var state = Val.asInt(Heap.arrGet(st, 0));
		Heap.arrSet(st, 3, Val.ofInt(1));
		if (state == STATE_PENDING) {
			var rx = Heap.arrGet(st, 2);
			var ra:Ptr;
			if (Val.isArr(rx)) ra = Val.asPtr(rx);
			else {
				ra = Heap.newArr(0, 4, Val.ELEM_VAL, Rt.arrProto);
				Heap.arrSet(st, 2, Val.ofArr(ra));
			}
			Heap.arrPush(ra, Val.UNDEF());
			Heap.arrPush(ra, Val.UNDEF());
			Heap.arrPush(ra, asyncState);
			Heap.arrPush(ra, Val.ofInt(1));
		} else {
			queue.push(new Microtask(3, Val.UNDEF(), Heap.arrGet(st, 1), asyncState, state));
		}
	}

	public static function promiseThen(pVal:I64, onFul:I64, onRej:I64):I64 {
		var st = getStateArr(pVal);
		if (st.isNull()) return Rt.throwError("TypeError", "Promise.prototype.then called on non-Promise");
		var child = makePromise();
		var fulCb = Val.isFn(onFul) ? onFul : Val.UNDEF();
		var rejCb = Val.isFn(onRej) ? onRej : Val.UNDEF();
		var state = Val.asInt(Heap.arrGet(st, 0));
		Heap.arrSet(st, 3, Val.ofInt(1));
		if (state == STATE_PENDING) {
			var rx = Heap.arrGet(st, 2);
			var ra:Ptr;
			if (Val.isArr(rx)) ra = Val.asPtr(rx);
			else {
				ra = Heap.newArr(0, 4, Val.ELEM_VAL, Rt.arrProto);
				Heap.arrSet(st, 2, Val.ofArr(ra));
			}
			Heap.arrPush(ra, fulCb);
			Heap.arrPush(ra, rejCb);
			Heap.arrPush(ra, child);
			Heap.arrPush(ra, Val.ofInt(0));
		} else {
			var cb = state == STATE_FULFILLED ? fulCb : rejCb;
			queue.push(new Microtask(1, cb, Heap.arrGet(st, 1), child, state));
		}
		return child;
	}

	static function makeTypeErrorVal(msg:String):I64 {
		var o = Heap.newObj(Rt.typeErrProto);
		Rt.objSetOwn(o, Rt.sName, Val.ofStr(Heap.internHx("TypeError")));
		Rt.objSetOwn(o, Rt.sMessage, Val.ofStr(Heap.fromHx(msg)));
		Rt.markNonEnum(Val.ofObj(o), Rt.sName);
		Rt.markNonEnum(Val.ofObj(o), Rt.sMessage);
		return Val.ofObj(o);
	}

	public static function hasMicrotasks():Bool {
		return qHead < queue.length;
	}

	public static function drainMicrotasks():Void {
		while (qHead < queue.length) {
			var m = queue[qHead++];
			if (qHead == queue.length) {
				queue.resize(0);
				qHead = 0;
			}
			switch m.kind {
				case 0: // queueMicrotask(fn)
					if (Val.isFn(m.fn)) {
						Rt.callJsFn(m.fn, Val.UNDEF(), Ptr.nil(), 0);
						if (Rt.hasExc) {
							Rt.hasExc = false;
						}
					}
				case 1: // Promise reaction
					if (Val.isFn(m.fn)) {
						var a1 = Mem.stack(8);
						Mem.setI64(a1, 0, m.arg);
						var res = Rt.callJsFn(m.fn, Val.UNDEF(), a1, 1);
						if (res == Val.EXC() || Rt.hasExc) {
							var err = Rt.excVal;
							Rt.hasExc = false;
							rejectPromise(m.child, err);
						} else {
							resolvePromise(m.child, res);
						}
					} else {
						if (m.flag == STATE_FULFILLED) resolvePromise(m.child, m.arg);
						else rejectPromise(m.child, m.arg);
					}
				case 2: // Thenable unwrap: m.fn = then, m.arg = thenable, m.child = promise
					var pair = makeResolveRejectPair(m.child);
					var a2 = Mem.stack(16);
					Mem.setI64(a2, 0, pair.res);
					Mem.setI64(a2, 8, pair.rej);
					var res = Rt.callJsFn(m.fn, m.arg, a2, 2);
					if (res == Val.EXC() || Rt.hasExc) {
						var err = Rt.excVal;
						Rt.hasExc = false;
						// Call reject through pair.rej so alreadyResolved is respected!
						var a1 = Mem.stack(8);
						Mem.setI64(a1, 0, err);
						Rt.callJsFn(pair.rej, Val.UNDEF(), a1, 1);
					}
				case 3: // Async function resume
					if (onAsyncResume != null) onAsyncResume(m.child, m.arg, m.flag);
				case _:
			}
		}
	}

	static function promResolveVal(v:I64):I64 {
		if (isPromise(v)) return v;
		var p = makePromise();
		resolvePromise(p, v);
		return p;
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		switch bid {
			case B_QUEUE_MICRO:
				var fn = argAt(0);
				if (!Val.isFn(fn)) return Rt.throwError("TypeError", "queueMicrotask requires a function");
				queue.push(new Microtask(0, fn, Val.UNDEF(), Val.UNDEF(), 0));
				return Val.UNDEF();

			case B_PROM_CTOR:
				var exec = argAt(0);
				if (!Val.isFn(exec)) return Rt.throwError("TypeError", "Promise resolver is not a function");
				var p = makePromise();
				var pair = makeResolveRejectPair(p);
				var a2 = Mem.stack(16);
				Mem.setI64(a2, 0, pair.res);
				Mem.setI64(a2, 8, pair.rej);
				var r = Rt.callJsFn(exec, Val.UNDEF(), a2, 2);
				if (r == Val.EXC() || Rt.hasExc) {
					var err = Rt.excVal;
					Rt.hasExc = false;
					var a1 = Mem.stack(8);
					Mem.setI64(a1, 0, err);
					Rt.callJsFn(pair.rej, Val.UNDEF(), a1, 1);
				}
				return p;

			case B_PROM_DO_RES | B_PROM_DO_REJ:
				var stVal = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				if (!Val.isArr(stVal)) return Val.UNDEF();
				var pair = Val.asPtr(stVal);
				if (Val.asInt(Heap.arrGet(pair, 1)) != 0) return Val.UNDEF();
				Heap.arrSet(pair, 1, Val.ofInt(1));
				var p = Heap.arrGet(pair, 0);
				if (bid == B_PROM_DO_RES) resolvePromise(p, argAt(0));
				else rejectPromise(p, argAt(0));
				return Val.UNDEF();

			case B_PROM_THEN:
				return promiseThen(self, argAt(0), argAt(1));

			case B_PROM_CATCH:
				return promiseThen(self, Val.UNDEF(), argAt(0));

			case B_PROM_FINALLY:
				var cb = argAt(0);
				if (!Val.isFn(cb)) return promiseThen(self, cb, cb);
				var onFul = Rt.makeBoundNative(B_PROM_FIN_FUL, 1, cb);
				var onRej = Rt.makeBoundNative(B_PROM_FIN_REJ, 1, cb);
				return promiseThen(self, onFul, onRej);

			case B_PROM_FIN_FUL | B_PROM_FIN_REJ:
				var cb = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				var saved = argAt(0);
				var r = Rt.callJsFn(cb, Val.UNDEF(), Ptr.nil(), 0);
				if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
				var p = promResolveVal(r);
				var box = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
				Heap.arrSet(box, 0, saved);
				Heap.arrSet(box, 1, Val.ofInt(bid == B_PROM_FIN_REJ ? 1 : 0));
				var cont = Rt.makeBoundNative(B_PROM_FIN_RET, 0, Val.ofArr(box));
				return promiseThen(p, cont, Val.UNDEF());

			case B_PROM_FIN_RET:
				var bv = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				if (!Val.isArr(bv)) return Val.UNDEF();
				var box = Val.asPtr(bv);
				var saved = Heap.arrGet(box, 0);
				if (Val.asInt(Heap.arrGet(box, 1)) != 0) return Rt.throwExc(saved);
				return saved;

			case B_PROM_RESOLVE:
				return promResolveVal(argAt(0));

			case B_PROM_REJECT:
				var p = makePromise();
				rejectPromise(p, argAt(0));
				return p;

			case B_PROM_WITHRES:
				var p = makePromise();
				var pair = makeResolveRejectPair(p);
				var out = Heap.newObj(Rt.objProto);
				Rt.objSetOwn(out, sPromise, p);
				Rt.objSetOwn(out, sResolve, pair.res);
				Rt.objSetOwn(out, sReject, pair.rej);
				return Val.ofObj(out);

			case B_PROM_RACE:
				var p = makePromise();
				var iter = argAt(0);
				var itVal = Rt.forOfStart(iter);
				if (itVal == Val.EXC() || Rt.hasExc) {
					var err = Rt.excVal; Rt.hasExc = false;
					rejectPromise(p, err);
					return p;
				}
				var pair = makeResolveRejectPair(p);
				while (true) {
					var el = Rt.forOfNext(itVal);
					if (el == Val.EXC() || Rt.hasExc) {
						var err = Rt.excVal; Rt.hasExc = false;
						rejectPromise(p, err);
						return p;
					}
					if (el == Val.HOLE()) break;
					promiseThen(promResolveVal(el), pair.res, pair.rej);
				}
				return p;

			case B_PROM_ALL | B_PROM_ALLSETTL | B_PROM_ANY:
				var mode = bid == B_PROM_ALL ? 0 : (bid == B_PROM_ALLSETTL ? 1 : 2);
				var p = makePromise();
				var iter = argAt(0);
				var itVal = Rt.forOfStart(iter);
				if (itVal == Val.EXC() || Rt.hasExc) {
					var err = Rt.excVal; Rt.hasExc = false;
					rejectPromise(p, err);
					return p;
				}
				var items = Heap.newArr(0, 8, Val.ELEM_VAL, Rt.arrProto);
				while (true) {
					var el = Rt.forOfNext(itVal);
					if (el == Val.EXC() || Rt.hasExc) {
						var err = Rt.excVal; Rt.hasExc = false;
						rejectPromise(p, err);
						return p;
					}
					if (el == Val.HOLE()) break;
					Heap.arrPush(items, el);
				}
				var n = Mem.getI32(items, Val.ARR_LEN);
				if (n == 0) {
					if (mode == 2) rejectPromise(p, makeTypeErrorVal("All promises were rejected"));
					else resolvePromise(p, Val.ofArr(Heap.newArr(0, 0, Val.ELEM_VAL, Rt.arrProto)));
					return p;
				}
				var resArr = Heap.newArr(n, n, Val.ELEM_VAL, Rt.arrProto);
				// Shared state: [0]=outPromise, [1]=resArr, [2]=remaining(int), [3]=mode(int), [4]=settled(int)
				var shared = Heap.newArr(5, 5, Val.ELEM_VAL, Rt.arrProto);
				Heap.arrSet(shared, 0, p);
				Heap.arrSet(shared, 1, Val.ofArr(resArr));
				Heap.arrSet(shared, 2, Val.ofInt(n));
				Heap.arrSet(shared, 3, Val.ofInt(mode));
				Heap.arrSet(shared, 4, Val.ofInt(0));
				var shVal = Val.ofArr(shared);
				for (i in 0...n) {
					var per = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
					Heap.arrSet(per, 0, shVal);
					Heap.arrSet(per, 1, Val.ofInt(i));
					var pv = Val.ofArr(per);
					var onF = Rt.makeBoundNative(B_PROM_ALL_FUL, 1, pv);
					var onR = Rt.makeBoundNative(B_PROM_ALL_REJ, 1, pv);
					promiseThen(promResolveVal(Heap.arrGet(items, i)), onF, onR);
				}
				return p;

			case B_PROM_ALL_FUL | B_PROM_ALL_REJ:
				var pv = !Rt.curBuiltinFn.isNull() ? Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) : Val.UNDEF();
				if (!Val.isArr(pv)) return Val.UNDEF();
				var per = Val.asPtr(pv);
				var shared = Val.asPtr(Heap.arrGet(per, 0));
				var idx = Val.asInt(Heap.arrGet(per, 1));
				if (Val.asInt(Heap.arrGet(shared, 4)) != 0) return Val.UNDEF();
				var outP = Heap.arrGet(shared, 0);
				var resArr = Val.asPtr(Heap.arrGet(shared, 1));
				var mode = Val.asInt(Heap.arrGet(shared, 3));
				var val = argAt(0);
				if (bid == B_PROM_ALL_FUL) {
					if (mode == 2) {
						Heap.arrSet(shared, 4, Val.ofInt(1));
						resolvePromise(outP, val);
						return Val.UNDEF();
					}
					if (mode == 1) {
						var o = Heap.newObj(Rt.objProto);
						Rt.objSetOwn(o, sStatus, Val.ofStr(sFulfilled));
						Rt.objSetOwn(o, Rt.sValue, val);
						Heap.arrSet(resArr, idx, Val.ofObj(o));
					} else {
						Heap.arrSet(resArr, idx, val);
					}
				} else {
					if (mode == 0) {
						Heap.arrSet(shared, 4, Val.ofInt(1));
						rejectPromise(outP, val);
						return Val.UNDEF();
					}
					if (mode == 1) {
						var o = Heap.newObj(Rt.objProto);
						Rt.objSetOwn(o, sStatus, Val.ofStr(sRejected));
						Rt.objSetOwn(o, sReason, val);
						Heap.arrSet(resArr, idx, Val.ofObj(o));
					} else {
						Heap.arrSet(resArr, idx, val);
					}
				}
				var rem = Val.asInt(Heap.arrGet(shared, 2)) - 1;
				Heap.arrSet(shared, 2, Val.ofInt(rem));
				if (rem == 0) {
					Heap.arrSet(shared, 4, Val.ofInt(1));
					if (mode == 2) {
						var err = makeTypeErrorVal("All promises were rejected");
						Rt.objSetOwn(Val.asPtr(err), Heap.internHx("errors"), Val.ofArr(resArr));
						rejectPromise(outP, err);
					} else {
						resolvePromise(outP, Val.ofArr(resArr));
					}
				}
				return Val.UNDEF();

			case _:
				return Val.UNDEF();
		}
	}
}
