package helder.js;

import helder.js.Val;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Host event loop interface (mirrors helder/js/Promises.EventHost: 3 hooks + optional exception reporter).
typedef VmEventHost = {
	var checkpoint:Void->Void;
	var timer:(Int, Void->Void)->Void;
	var run:Void->Void;
	@:optional var report:I64->Void;
}

class TimerEntry {
	public var id:Int;
	public var fn:I64;
	public var argsArr:I64; // ELEM_VAL Arr or UNDEF
	public var delayMs:Int;
	public var repeat:Bool;
	public var cancelled:Bool = false;
	public var dueMs:Float;
	public function new(id:Int, fn:I64, argsArr:I64, delayMs:Int, repeat:Bool, dueMs:Float) {
		this.id = id;
		this.fn = fn;
		this.argsArr = argsArr;
		this.delayMs = delayMs;
		this.repeat = repeat;
		this.dueMs = dueMs;
	}
}

// Per-VM/engine-instance microtask ring buffer + timer table + host hook.
@:hxmc.unsafe(gc)
class EventLoop {
	// Flat GC-traced Val ring buffer (ELEM_VAL Arr): 4 slots per job [kindFlag, fn, arg, child].
	// Capacity is always a power of 2 jobs (capJobs * 4 Val slots).
	public var ring:Ptr = Ptr.nil();
	public var capJobs:Int = 0;
	public var head:Int = 0;
	public var count:Int = 0;

	public var host:VmEventHost = null;
	public var checkpointPending:Bool = false;

	// Timers (O(1) lazy cancel via Map<Int, TimerEntry>)
	public var nextTimerId:Int = 1;
	public var timers:Map<Int, TimerEntry> = new Map();
	public var timerOrder:Array<TimerEntry> = [];

	// Pending unhandled rejections (O(1) flag check via st[3] == 0 at end of checkpoint)
	public var unhandled:Array<I64> = [];

	public function new(?host:VmEventHost) {
		this.host = host;
		ensureRing(64);
	}

	function ensureRing(minJobs:Int) {
		if (capJobs >= minJobs && !ring.isNull()) return;
		var newCap = capJobs == 0 ? 64 : capJobs * 2;
		while (newCap < minJobs) newCap <<= 1;
		var newRing = Heap.newArr(newCap * 4, newCap * 4, Val.ELEM_VAL, Rt.arrProto);
		var nd = Mem.getPtr(newRing, Val.ARR_DATA);
		if (count > 0 && !ring.isNull()) {
			var od = Mem.getPtr(ring, Val.ARR_DATA);
			var mask = capJobs - 1;
			for (i in 0...count) {
				var src = ((head + i) & mask) * 4;
				var dst = i * 4;
				Mem.setI64(nd, dst * 8, Mem.getI64(od, src * 8));
				Mem.setI64(nd, (dst + 1) * 8, Mem.getI64(od, (src + 1) * 8));
				Mem.setI64(nd, (dst + 2) * 8, Mem.getI64(od, (src + 2) * 8));
				Mem.setI64(nd, (dst + 3) * 8, Mem.getI64(od, (src + 3) * 8));
			}
		}
		ring = newRing;
		capJobs = newCap;
		head = 0;
	}

	public inline function enqueue(kind:Int, flag:Int, fn:I64, arg:I64, child:I64) {
		if (count >= capJobs) ensureRing(count + 1);
		var slot = ((head + count) & (capJobs - 1)) * 4;
		var d = Mem.getPtr(ring, Val.ARR_DATA);
		Mem.setI64(d, slot * 8, Val.ofInt((kind & 0xFF) | (flag << 8)));
		Mem.setI64(d, (slot + 1) * 8, fn);
		Mem.setI64(d, (slot + 2) * 8, arg);
		Mem.setI64(d, (slot + 3) * 8, child);
		Heap.writeBarrier(ring);
		count++;
		if (host != null && !checkpointPending) {
			checkpointPending = true;
			host.checkpoint();
		}
	}

	public function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		if (!ring.isNull()) markPtr(ring);
		for (t in timers) {
			if (!t.cancelled) {
				markVal(t.fn);
				markVal(t.argsArr);
			}
		}
		for (p in unhandled) markVal(p);
	}

	public function scheduleTimer(fn:I64, argsArr:I64, delayMs:Int, repeat:Bool):Int {
		var id = nextTimerId++;
		var now = haxe.Timer.stamp() * 1000.0;
		var entry = new TimerEntry(id, fn, argsArr, delayMs, repeat, now + delayMs);
		timers.set(id, entry);
		if (host != null) {
			var self = this;
			function arm() {
				host.timer(entry.delayMs, () -> {
					if (entry.cancelled) return;
					if (entry.repeat) {
						arm();
					} else {
						self.timers.remove(entry.id);
					}
					self.fireTimer(entry);
				});
			}
			arm();
		} else {
			timerOrder.push(entry);
		}
		return id;
	}

	public function cancelTimer(id:Int) {
		var entry = timers.get(id);
		if (entry != null) {
			entry.cancelled = true;
			timers.remove(id);
		}
	}

	public function clear() {
		for (t in timers) t.cancelled = true;
		timers = new Map();
		timerOrder = [];
		unhandled = [];
		head = 0;
		count = 0;
		checkpointPending = false;
	}

	public function fireTimer(entry:TimerEntry) {
		var argc = 0;
		var abuf = Ptr.nil();
		if (Val.isArr(entry.argsArr)) {
			var aa = Val.asPtr(entry.argsArr);
			argc = Mem.getI32(aa, Val.ARR_LEN);
			abuf = Mem.getPtr(aa, Val.ARR_DATA);
		}
		Rt.callJsFn(entry.fn, Val.UNDEF(), abuf, argc);
		if (Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			if (host != null && host.report != null) host.report(err);
		}
		PromiseRt.drainMicrotasks();
	}

	public function drainStandaloneTimers() {
		// Standalone CLI fallback when no EventHost is attached
		while (timerOrder.length > 0) {
			// Pick earliest non-cancelled timer
			var bestIdx = -1;
			var bestDue = 1e30;
			var i = 0;
			while (i < timerOrder.length) {
				var e = timerOrder[i];
				if (e.cancelled) {
					timerOrder.splice(i, 1);
					continue;
				}
				if (e.dueMs < bestDue) {
					bestDue = e.dueMs;
					bestIdx = i;
				}
				i++;
			}
			if (bestIdx < 0) break;
			var entry = timerOrder[bestIdx];
			timerOrder.splice(bestIdx, 1);
			var waitSec = (entry.dueMs - haxe.Timer.stamp() * 1000.0) / 1000.0;
			if (waitSec > 0.0) Sys.sleep(waitSec);
			if (entry.cancelled) continue;
			if (entry.repeat) {
				entry.dueMs = haxe.Timer.stamp() * 1000.0 + entry.delayMs;
				timerOrder.push(entry);
			} else {
				timers.remove(entry.id);
			}
			fireTimer(entry);
		}
	}
}

// ES6+ Promise, Generator, and Timer runtime backed by per-instance EventLoop.
@:hxmc.unsafe(gc)
class PromiseRt {
	public static var loop:EventLoop = null;
	public static var promiseProto:I64 = (0 : I64);
	public static var genProto:I64 = (0 : I64);
	public static var symPromState:Ptr = Ptr.nil();
	public static var symGenState:Ptr = Ptr.nil();
	static var sThen:Ptr = Ptr.nil();
	static var sStatus:Ptr = Ptr.nil();
	static var sReason:Ptr = Ptr.nil();
	static var sFulfilled:Ptr = Ptr.nil();
	static var sRejected:Ptr = Ptr.nil();
	static var sPromise:Ptr = Ptr.nil();
	static var sResolve:Ptr = Ptr.nil();
	static var sReject:Ptr = Ptr.nil();

	// Hooks for async/await & generator resume (wired by Vm.init)
	public static var onAsyncResume:(I64, I64, Int) -> Void = null;
	// AsyncGeneratorEnqueue (Vm's: it runs the body): (state, mode 0 next/1 return/2 throw, value) -> promise
	public static var onAsyncGenEnqueue:(I64, Int, I64) -> I64 = null;
	public static var onGenResume:(I64, I64, Int) -> I64 = null;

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
	public static inline var B_PROM_DO_RES    = 211;
	public static inline var B_PROM_DO_REJ    = 212;
	public static inline var B_PROM_FIN_FUL   = 213;
	public static inline var B_PROM_FIN_REJ   = 214;
	public static inline var B_PROM_FIN_RET   = 215;
	public static inline var B_PROM_ALL_FUL   = 216;
	public static inline var B_PROM_ALL_REJ   = 217;
	public static inline var B_QUEUE_MICRO    = 218;
	public static inline var B_GEN_NEXT       = 220;
	public static inline var B_GEN_RETURN     = 221;
	public static inline var B_GEN_THROW      = 222;
	public static inline var B_SET_TIMEOUT    = 223;
	public static inline var B_SET_INTERVAL   = 224;
	public static inline var B_SET_IMMEDIATE  = 225;
	public static inline var B_CLEAR_TIMER    = 226;

	public static function init(?host:VmEventHost) {
		loop = new EventLoop(host);
		symPromState = Heap.newSym(Heap.internHx("#promise"), Ptr.nil());
		symGenState  = Heap.newSym(Heap.internHx("#gen"), Ptr.nil());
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
			Rt.objSetOwn(Val.asPtr(promiseProto), ks, Rt.nativeFn(name, bid, arity));
			Rt.markNonEnum(promiseProto, ks);
		}
		defM("then", B_PROM_THEN, 2);
		defM("catch", B_PROM_CATCH, 1);
		defM("finally", B_PROM_FINALLY, 1);
		Rt.objSetOwn(Val.asPtr(promiseProto), Rt.symToStringTag, Val.ofStr(Heap.internHx("Promise")));
		Heap.markProto(promiseProto);

		var ctor = Rt.makeNativeFn(B_PROM_CTOR, 1);
		Rt.defineCtorProto(ctor, promiseProto);
		Rt.defineSpecies(ctor);
		Rt.objSetOwn(Val.asPtr(promiseProto), Rt.sConstructor, ctor);
		Rt.markNonEnum(promiseProto, Rt.sConstructor);
		Rt.defBuiltin(ctor, sResolve, Rt.nativeFn("resolve", B_PROM_RESOLVE, 1));
		Rt.defBuiltin(ctor, sReject, Rt.nativeFn("reject", B_PROM_REJECT, 1));
		Rt.defBuiltin(ctor, Heap.internHx("all"), Rt.nativeFn("all", B_PROM_ALL, 1));
		Rt.defBuiltin(ctor, Heap.internHx("race"), Rt.nativeFn("race", B_PROM_RACE, 1));
		Rt.defBuiltin(ctor, Heap.internHx("allSettled"), Rt.nativeFn("allSettled", B_PROM_ALLSETTL, 1));
		Rt.defBuiltin(ctor, Heap.internHx("any"), Rt.nativeFn("any", B_PROM_ANY, 1));
		Rt.defBuiltin(ctor, Heap.internHx("withResolvers"), Rt.nativeFn("withResolvers", B_PROM_WITHRES, 0));
		Ir.setGlobal("Promise", ctor);
		Ir.setGlobal("queueMicrotask", Rt.nativeFn("queueMicrotask", B_QUEUE_MICRO, 1));
		Ir.setGlobal("setTimeout", Rt.nativeFn("setTimeout", B_SET_TIMEOUT, 2));
		Ir.setGlobal("clearTimeout", Rt.nativeFn("clearTimeout", B_CLEAR_TIMER, 1));
		Ir.setGlobal("setInterval", Rt.nativeFn("setInterval", B_SET_INTERVAL, 2));
		Ir.setGlobal("clearInterval", Rt.nativeFn("clearInterval", B_CLEAR_TIMER, 1));
		Ir.setGlobal("setImmediate", Rt.nativeFn("setImmediate", B_SET_IMMEDIATE, 1));
		Ir.setGlobal("clearImmediate", Rt.nativeFn("clearImmediate", B_CLEAR_TIMER, 1));

		initAsyncIteration();

		// Generator.prototype (inherits from IteratorPrototype so [Symbol.iterator]() returns this)
		genProto = Val.ofObj(Heap.newObj(Rt.iterProto));
		inline function defG(name:String, bid:Int, arity:Int) {
			var ks = Heap.internHx(name);
			Rt.objSetOwn(Val.asPtr(genProto), ks, Rt.nativeFn(name, bid, arity));
			Rt.markNonEnum(genProto, ks);
		}
		defG("next", B_GEN_NEXT, 1);
		defG("return", B_GEN_RETURN, 1);
		defG("throw", B_GEN_THROW, 1);
		Rt.objSetOwn(Val.asPtr(genProto), Rt.symToStringTag, Val.ofStr(Heap.internHx("Generator")));
		Heap.markProto(genProto);
	}

	// a generator object for a generator function's call: inheriting its prototype property where that is an
	// object, else %GeneratorPrototype% (OrdinaryCreateFromConstructor)
	// ---- Async iteration: %AsyncIteratorPrototype% (27.1.3), AsyncGenerator objects (27.6), and
	// %AsyncFromSyncIteratorPrototype% (27.1.6), what for await and yield* make of a sync iterator ----
	public static inline var B_ASYNC_ITER_SELF = 291;
	public static inline var B_AGEN_NEXT       = 292;
	public static inline var B_AGEN_RETURN     = 293;
	public static inline var B_AGEN_THROW      = 294;
	public static inline var B_AFS_NEXT        = 295;
	public static inline var B_AFS_RETURN      = 296;
	public static inline var B_AFS_THROW       = 297;
	public static inline var B_AFS_UNWRAP      = 298; // (bound to done: a value as an iterator result)
	public static inline var B_AFS_CLOSE       = 299; // (bound to the sync iterator: closes it, then rethrows)

	public static var asyncIterProto:I64 = (0 : I64);
	public static var asyncGenProto:I64 = (0 : I64);
	static var afsProto:I64 = (0 : I64);
	static var symAsyncGenState:Ptr = Ptr.nil();
	static var symAfsState:Ptr = Ptr.nil();

	static function initAsyncIteration() {
		symAsyncGenState = Heap.newSym(Heap.internHx("#asyncgen"), Ptr.nil(), true);
		symAfsState = Heap.newSym(Heap.internHx("#asyncfromsync"), Ptr.nil(), true);
		asyncIterProto = Val.ofObj(Heap.newObj(Rt.objProto));
		var self = Rt.makeNativeFn(B_ASYNC_ITER_SELF, 0);
		Rt.setNativeName(self, "[Symbol.asyncIterator]");
		Rt.defBuiltin(asyncIterProto, Rt.symAsyncIterator, self);
		Heap.markProto(asyncIterProto);

		asyncGenProto = Val.ofObj(Heap.newObj(asyncIterProto));
		Rt.defBuiltin(asyncGenProto, Heap.internHx("next"), Rt.nativeFn("next", B_AGEN_NEXT, 1));
		Rt.defBuiltin(asyncGenProto, Rt.sReturn, Rt.nativeFn("return", B_AGEN_RETURN, 1));
		Rt.defBuiltin(asyncGenProto, Heap.internHx("throw"), Rt.nativeFn("throw", B_AGEN_THROW, 1));
		Rt.defToStringTag(asyncGenProto, "AsyncGenerator");
		Heap.markProto(asyncGenProto);

		afsProto = Val.ofObj(Heap.newObj(asyncIterProto));
		Rt.defBuiltin(afsProto, Heap.internHx("next"), Rt.nativeFn("next", B_AFS_NEXT, 1));
		Rt.defBuiltin(afsProto, Rt.sReturn, Rt.nativeFn("return", B_AFS_RETURN, 1));
		Rt.defBuiltin(afsProto, Heap.internHx("throw"), Rt.nativeFn("throw", B_AFS_THROW, 1));
		Heap.markProto(afsProto);
	}

	// an async generator object for an async generator function's call (its prototype property's object, else
	// %AsyncGeneratorPrototype%)
	public static function makeAsyncGenObj(stateVal:I64, fnVal:I64):I64 {
		var pv = Rt.getProp(fnVal, Rt.sPrototype);
		if (Rt.hasExc) return Val.EXC();
		var o = Heap.newObj(Val.isObj(pv) || Val.isArr(pv) || Val.isFn(pv) ? pv : asyncGenProto);
		Rt.objSetOwn(o, symAsyncGenState, stateVal);
		return Val.ofObj(o);
	}

	// CreateAsyncFromSyncIterator: the async iterator over a sync one (its object and next method)
	public static function makeAsyncFromSyncIterator(syncIter:I64, syncNext:I64):I64 {
		var o = Heap.newObj(afsProto);
		var st = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
		Heap.arrSet(st, 0, syncIter);
		Heap.arrSet(st, 1, syncNext);
		Rt.objSetOwn(o, symAfsState, Val.ofArr(st));
		return Val.ofObj(o);
	}

	static function rejected(reason:I64):I64 {
		var p = makePromise();
		rejectPromise(p, reason);
		return p;
	}

	static inline function takeExc():I64 {
		var e = Rt.excVal;
		Rt.hasExc = false;
		Rt.excVal = Val.UNDEF();
		return e;
	}

	static inline function isObjLike(v:I64):Bool return Val.isObj(v) || Val.isArr(v) || Val.isFn(v);

	// GetMethod: undefined or null is none (undefined), anything else must be callable
	static function getMethod(o:I64, key:Ptr):I64 {
		var m = Rt.getProp(o, key);
		if (Rt.hasExc) return Val.EXC();
		if (m == Val.UNDEF() || m == Val.NULL()) return Val.UNDEF();
		if (!Val.isFn(m)) return Rt.throwError("TypeError", Heap.toHx(key) + " is not a function");
		return m;
	}

	// AsyncFromSyncIteratorContinuation: the result's value awaited, then as an iterator result with its done;
	// a rejected value closes the sync iterator where closeOnRejection and not done
	static function afsContinuation(result:I64, syncIter:I64, closeOnRejection:Bool):I64 {
		var done = Rt.truthy(Rt.getProp(result, Rt.sDone));
		if (Rt.hasExc) return rejected(takeExc());
		var value = Rt.getProp(result, Rt.sValue);
		if (Rt.hasExc) return rejected(takeExc());
		var wrapper = promResolveVal(value);
		if (Rt.hasExc) {
			var e = takeExc();
			if (!done && closeOnRejection) {
				Rt.iteratorCloseObj(syncIter);
				if (Rt.hasExc) takeExc();
			}
			return rejected(e);
		}
		var onFul = Rt.makeBoundNative(B_AFS_UNWRAP, 1, Val.ofBool(done));
		var onRej = !done && closeOnRejection ? Rt.makeBoundNative(B_AFS_CLOSE, 1, syncIter) : Val.UNDEF();
		return promiseThen(wrapper, onFul, onRej);
	}

	public static function callAsyncIterBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		switch bid {
			case B_ASYNC_ITER_SELF:
				return self;
			case B_AGEN_NEXT | B_AGEN_RETURN | B_AGEN_THROW:
				// (AsyncGeneratorValidate: a rejected promise, not a throw, for another receiver)
				var st = Val.isObj(self) ? Rt.objGetOwn(Val.asPtr(self), symAsyncGenState) : Val.HOLE();
				if (!Val.isArr(st)) {
					Rt.throwError("TypeError", "AsyncGenerator method called on incompatible receiver");
					return rejected(takeExc());
				}
				return onAsyncGenEnqueue(st, bid == B_AGEN_NEXT ? 0 : bid == B_AGEN_RETURN ? 1 : 2, argAt(0));
			case B_AFS_NEXT | B_AFS_RETURN | B_AFS_THROW:
				var stv = Val.isObj(self) ? Rt.objGetOwn(Val.asPtr(self), symAfsState) : Val.HOLE();
				if (!Val.isArr(stv)) {
					Rt.throwError("TypeError", "not an async-from-sync iterator");
					return rejected(takeExc());
				}
				var syncIter = Heap.arrGet(Val.asPtr(stv), 0);
				var result:I64;
				var a1 = Mem.stack(8);
				Mem.setI64(a1, 0, argAt(0));
				if (bid == B_AFS_NEXT) {
					result = Rt.callJsFn(Heap.arrGet(Val.asPtr(stv), 1), syncIter, a1, argc > 0 ? 1 : 0);
					if (result == Val.EXC() || Rt.hasExc) return rejected(takeExc());
					if (!isObjLike(result)) {
						Rt.throwError("TypeError", "Iterator result " + Rt.describeFn(result) + " is not an object");
						return rejected(takeExc());
					}
					return afsContinuation(result, syncIter, true);
				}
				var m = getMethod(syncIter, bid == B_AFS_RETURN ? Rt.sReturn : Heap.internHx("throw"));
				if (m == Val.EXC() || Rt.hasExc) return rejected(takeExc());
				if (m == Val.UNDEF()) {
					if (bid == B_AFS_RETURN) {
						var p = makePromise();
						resolvePromise(p, iterResult(argAt(0), true));
						return p;
					}
					// (no throw method: the sync iterator is closed, and the protocol was broken)
					Rt.iteratorCloseObj(syncIter);
					if (Rt.hasExc) return rejected(takeExc());
					Rt.throwError("TypeError", "The iterator does not provide a 'throw' method");
					return rejected(takeExc());
				}
				result = Rt.callJsFn(m, syncIter, a1, argc > 0 ? 1 : 0);
				if (result == Val.EXC() || Rt.hasExc) return rejected(takeExc());
				if (!isObjLike(result)) {
					Rt.throwError("TypeError", "Iterator result is not an object");
					return rejected(takeExc());
				}
				return afsContinuation(result, syncIter, bid == B_AFS_THROW);
			case B_AFS_UNWRAP:
				return iterResult(argAt(0), Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME) == Val.TRUE());
			case B_AFS_CLOSE:
				Rt.iteratorCloseObj(Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME));
				if (Rt.hasExc) return Val.EXC();
				return Rt.throwExc(argAt(0));
			case _:
				return Rt.throwError("Error", "unknown builtin " + bid);
		}
	}

	public static function iterResult(val:I64, done:Bool):I64 {
		var o = Heap.newObj(Rt.objProto);
		Rt.objSetOwn(o, Rt.sValue, val);
		Rt.objSetOwn(o, Rt.sDone, Val.ofBool(done));
		return Val.ofObj(o);
	}

	public static function makeGenObj(stateVal:I64, fnVal:I64):I64 {
		var pv = Rt.getProp(fnVal, Rt.sPrototype);
		if (Rt.hasExc) return Val.EXC();
		var o = Heap.newObj(Val.isObj(pv) || Val.isArr(pv) || Val.isFn(pv) ? pv : genProto);
		Rt.objSetOwn(o, symGenState, stateVal);
		return Val.ofObj(o);
	}

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		markVal(promiseProto);
		markVal(genProto);
		markVal(asyncIterProto); markVal(asyncGenProto); markVal(afsProto);
		markPtr(symAsyncGenState); markPtr(symAfsState);
		markPtr(symPromState);
		markPtr(symGenState);
		markPtr(sThen); markPtr(sStatus); markPtr(sReason);
		markPtr(sFulfilled); markPtr(sRejected);
		markPtr(sPromise); markPtr(sResolve); markPtr(sReject);
		if (loop != null) loop.traceRoots(markVal, markPtr);
	}

	public static inline function isPromise(v:I64):Bool {
		return Val.isObj(v) && Rt.objGetOwn(Val.asPtr(v), symPromState) != Val.HOLE();
	}

	public static inline function getState(pVal:I64):Int {
		var st = getStateArr(pVal);
		return st.isNull() ? -1 : Val.asInt(Heap.arrGet(st, 0));
	}

	public static inline function getResult(pVal:I64):I64 {
		var st = getStateArr(pVal);
		return st.isNull() ? Val.UNDEF() : Heap.arrGet(st, 1);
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
				loop.enqueue(2, 0, thenVal, val, pVal);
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
					loop.enqueue(3, newState, Val.UNDEF(), val, child);
				} else {
					var cb = newState == STATE_FULFILLED ? onFul : onRej;
					loop.enqueue(1, newState, cb, val, child);
				}
				i += 4;
			}
		} else if (newState == STATE_REJECTED && Val.asInt(Heap.arrGet(st, 3)) == 0) {
			loop.unhandled.push(pVal);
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
			loop.enqueue(3, state, Val.UNDEF(), Heap.arrGet(st, 1), asyncState);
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
			loop.enqueue(1, state, cb, Heap.arrGet(st, 1), child);
		}
		return child;
	}

	static function makeTypeErrorVal(msg:String):I64 {
		var o = Heap.newObj(Rt.typeErrProto);
		Rt.defineOwnRaw(o, Rt.sMessage, Val.ofStr(Heap.fromHx(msg)), Val.A_HIDDEN);
		return Val.ofObj(o);
	}

	public static function hasMicrotasks():Bool {
		return loop != null && loop.count > 0;
	}

	public static function drainMicrotasks():Void {
		if (loop == null) return;
		var l = loop;
		l.checkpointPending = false;
		while (l.count > 0) {
			var slot = l.head * 4;
			var d = Mem.getPtr(l.ring, Val.ARR_DATA);
			var kf = Val.asInt(Mem.getI64(d, slot * 8));
			var fn = Mem.getI64(d, (slot + 1) * 8);
			var arg = Mem.getI64(d, (slot + 2) * 8);
			var child = Mem.getI64(d, (slot + 3) * 8);
			// Clear ring slots so dead values can be collected promptly
			Mem.setI64(d, (slot + 1) * 8, Val.UNDEF());
			Mem.setI64(d, (slot + 2) * 8, Val.UNDEF());
			Mem.setI64(d, (slot + 3) * 8, Val.UNDEF());
			l.head = (l.head + 1) & (l.capJobs - 1);
			l.count--;
			var kind = kf & 0xFF;
			var flag = kf >>> 8;
			switch kind {
				case 0: // queueMicrotask(fn)
					if (Val.isFn(fn)) {
						Rt.callJsFn(fn, Val.UNDEF(), Ptr.nil(), 0);
						if (Rt.hasExc) {
							var err = Rt.excVal;
							Rt.hasExc = false;
							if (l.host != null && l.host.report != null) l.host.report(err);
						}
					}
				case 1: // Promise reaction
					if (Val.isFn(fn)) {
						var a1 = Mem.stack(8);
						Mem.setI64(a1, 0, arg);
						var res = Rt.callJsFn(fn, Val.UNDEF(), a1, 1);
						if (res == Val.EXC() || Rt.hasExc) {
							var err = Rt.excVal;
							Rt.hasExc = false;
							rejectPromise(child, err);
						} else {
							resolvePromise(child, res);
						}
					} else {
						if (flag == STATE_FULFILLED) resolvePromise(child, arg);
						else rejectPromise(child, arg);
					}
				case 2: // Thenable unwrap
					var pair = makeResolveRejectPair(child);
					var a2 = Mem.stack(16);
					Mem.setI64(a2, 0, pair.res);
					Mem.setI64(a2, 8, pair.rej);
					var res = Rt.callJsFn(fn, arg, a2, 2);
					if (res == Val.EXC() || Rt.hasExc) {
						var err = Rt.excVal;
						Rt.hasExc = false;
						var a1 = Mem.stack(8);
						Mem.setI64(a1, 0, err);
						Rt.callJsFn(pair.rej, Val.UNDEF(), a1, 1);
					}
				case 3: // Async function resume
					if (onAsyncResume != null) onAsyncResume(child, arg, flag);
				case _:
			}
		}
		// Report any still-unhandled rejections at end of microtask checkpoint (O(1) flag check)
		if (l.unhandled.length > 0) {
			var list = l.unhandled;
			l.unhandled = [];
			if (l.host != null && l.host.report != null) {
				for (p in list) {
					var st = getStateArr(p);
					if (!st.isNull() && Val.asInt(Heap.arrGet(st, 3)) == 0) {
						Heap.arrSet(st, 3, Val.ofInt(1));
						l.host.report(Heap.arrGet(st, 1));
					}
				}
			}
		}
	}

	public static function drainAll():Void {
		drainMicrotasks();
		if (loop != null && loop.host == null) loop.drainStandaloneTimers();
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
				loop.enqueue(0, 0, fn, Val.UNDEF(), Val.UNDEF());
				return Val.UNDEF();

			case B_SET_TIMEOUT | B_SET_INTERVAL | B_SET_IMMEDIATE:
				var fn = argAt(0);
				if (!Val.isFn(fn)) return Rt.throwError("TypeError", "Timer callback must be a function");
				var isImm = bid == B_SET_IMMEDIATE;
				var delayMs = isImm ? 0 : (argc > 1 && argAt(1) != Val.UNDEF() ? Rt.toInt32(argAt(1)) : 0);
				if (delayMs < 0) delayMs = 0;
				var extraStart = isImm ? 1 : 2;
				var extraArr = Val.UNDEF();
				if (argc > extraStart) {
					var n = argc - extraStart;
					var a = Heap.newArr(n, n, Val.ELEM_VAL, Rt.arrProto);
					for (i in 0...n) Heap.arrSet(a, i, argAt(extraStart + i));
					extraArr = Val.ofArr(a);
				}
				return Val.ofInt(loop.scheduleTimer(fn, extraArr, delayMs, bid == B_SET_INTERVAL));

			case B_CLEAR_TIMER:
				if (argc > 0) loop.cancelTimer(Rt.toInt32(argAt(0)));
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

			case B_GEN_NEXT | B_GEN_RETURN | B_GEN_THROW:
				if (!Val.isObj(self)) return Rt.throwError("TypeError", "Generator method called on non-Generator");
				var st = Rt.objGetOwn(Val.asPtr(self), symGenState);
				if (!Val.isArr(st)) return Rt.throwError("TypeError", "Generator method called on incompatible receiver");
				var mode = bid == B_GEN_NEXT ? 0 : (bid == B_GEN_RETURN ? 1 : 2);
				return onGenResume != null ? onGenResume(st, argAt(0), mode) : Val.UNDEF();

			case _:
				return Val.UNDEF();
		}
	}
}
