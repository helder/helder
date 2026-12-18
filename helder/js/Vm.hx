package helder.js;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.JitA64;
#if (hxmc.arch != "arm64")
import helder.js.jit.JitX64;
#end
import helder.js.jit.SsaIr;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

#if helder_jit3
@:hxmc.c @:hxmc.fast(gc) extern class JitCallNative {
#else
@:hxmc.c extern class JitCallNative {
#end
	// Native JIT function entry / OSR entry:
	// int64_t entry(Val* regs, Fn* fn, Val* globals, Ptr helpers)
	@:hxmc.indirect static function run(entry:Ptr, regs:Ptr, fn:Ptr, globals:Ptr, helpers:Ptr):I64;
	// Outer JIT entry trampoline (pins VM-constant regs once across all JIT-to-JIT calls):
	// int64_t tramp(Ptr target, Val* regs, Fn* fn, Val* globals, Ptr helpers)
	@:hxmc.indirect static function runTramp(tramp:Ptr, target:Ptr, regs:Ptr, fn:Ptr, globals:Ptr, helpers:Ptr):I64;
}

// Fast register-VM interpreter with flat off-heap register stack, inline ICs,
// O(1) SWITCH_INT, exception handling, and JIT/OSR hooks.
@:hxmc.unsafe(gc)
class Vm {
	static inline var REG_STACK_CAP = 131072; // 1 MB flat register stack
	public static var regStack:Ptr = Ptr.nil();
	public static var regTop:Int = 0;
	public static var curNewTargetPtr:Ptr = Ptr.nil();

	public static inline function getNewTarget():I64 {
		return curNewTargetPtr.isNull() ? Val.UNDEF() : Mem.getI64(curNewTargetPtr, 0);
	}

	public static inline function setNewTarget(v:I64) {
		if (!curNewTargetPtr.isNull()) Mem.setI64(curNewTargetPtr, 0, v);
	}

	// JIT control & hooks (wired by JitA64.init)
	public static var jitEnabled:Bool = true;
	public static var jitCompileFn:(Proto) -> Ptr = null;
	public static var jitCompileOsr:(Proto, Int) -> Ptr = null;
	public static var jitMaybeRecompile:(Proto) -> Void = null;
	public static var jitHelpers:Ptr = Ptr.nil();
	public static var jitEntryTramp:Ptr = Ptr.nil();
	public static var JIT_CALL_THRESH = 10;
	public static var JIT_OSR_THRESH  = 50;
	// where jumps back are counted toward OSR: FM_HOT, with the calls, or (a JIT that compiles a
	// function only once its calls have warmed its inline caches) FM_LOOP_HOT
	public static var loopHotSlot = Val.FM_HOT;
	// interpLoop's result when it stopped at a jump back to reenterPc, for the code that called it to go
	// on from there with regs (not a value JS code produces)
	public static inline function REENTER():I64 return Val.TAG_SPEC() | (0x52454E : I64);

	// The JIT entry. JitCallNative is @:hxmc.fast(gc): the thread stays RUNNING (no safe region to
	// enter and leave), and the call is a GC point of its callers, so their references are in their
	// shadow-stack slots while the helpers it calls back (@:hxmc.callback, wrapped) allocate.
	@:noInline
	public static function enterJit(entry:Ptr, regs:Ptr, fn:Ptr, globals:Ptr, helpers:Ptr):I64 {
		if (!jitEntryTramp.isNull()) return JitCallNative.runTramp(jitEntryTramp, entry, regs, fn, globals, helpers);
		return JitCallNative.run(entry, regs, fn, globals, helpers);
	}

	public static function init() {
		Rt.init();
		if (regStack.isNull()) regStack = LibC.malloc((REG_STACK_CAP * 8 : I64));
		if (curNewTargetPtr.isNull()) {
			curNewTargetPtr = LibC.malloc((8 : I64));
			Mem.setI64(curNewTargetPtr, 0, Val.UNDEF());
		}
		regTop = 0;
		Rt.callJsFn = callValue;
		Rt.evalJsCode = src -> evalCode(src);
		PromiseRt.onAsyncResume = onAsyncResume;
		PromiseRt.onGenResume = onGenResume;
		PromiseRt.onAsyncGenEnqueue = asyncGenEnqueue;
	}

	public static function makeClosure(protoId:Int, parentProto:Proto, parentRegs:Ptr, parentUpvals:Ptr):I64 {
		var p = Ir.protos[protoId];
		var nup = p.closureVars.length;
		var upvals = nup > 0 ? Heap.newUpvals(nup) : Ptr.nil();
		for (i in 0...nup) {
			var cv = p.closureVars[i];
			if (cv.isLocal) {
				var slot = cv.isArg ? cv.varIdx : (parentProto.argCount + cv.varIdx);
				var v = Mem.getI64(parentRegs, slot * 8);
				if (Val.isCell(v)) {
					Mem.setPtr(upvals, i * 8, Val.asPtr(v));
				} else {
					var cell = Heap.newCell(v);
					Mem.setI64(parentRegs, slot * 8, Val.ofCell(cell));
					Mem.setPtr(upvals, i * 8, cell);
				}
			} else {
				Mem.setPtr(upvals, i * 8, Mem.getPtr(parentUpvals, cv.varIdx * 8));
			}
		}
		return Val.ofFn(Heap.newFn(protoId, p.argCount, p.meta, upvals, Val.NULL()));
	}

	public static function callValue(fnVal:I64, self:I64, args:Ptr, argc:Int):I64 {
		if (!Val.isFn(fnVal)) {
			return Rt.throwError("TypeError", "Value is not a function");
		}
		var fn = Val.asPtr(fnVal);
		var pid = Mem.getI32(fn, Val.FN_PROTO_ID);
		if (pid < 0) {
			var prevFn = Rt.curBuiltinFn;
			Rt.curBuiltinFn = fn;
			var br = Rt.callBuiltin(-(pid + 1), self, args, argc);
			Rt.curBuiltinFn = prevFn;
			return br;
		}
		var prevNt = getNewTarget();
		setNewTarget(Val.UNDEF());
		var r = execJs(fn, pid, self, args, argc, false);
		setNewTarget(prevNt);
		return r;
	}

	public static function callNew(fnVal:I64, args:Ptr, argc:Int):I64 {
		return callNewWithTarget(fnVal, args, argc, fnVal);
	}

	public static function callNewWithTarget(fnVal:I64, args:Ptr, argc:Int, newTarget:I64):I64 {
		if (!Val.isFn(fnVal)) {
			return Rt.throwError("TypeError", "Constructor is not a function");
		}
		if (!Rt.isConstructor(fnVal)) return Rt.throwError("TypeError", Rt.describeFn(fnVal) + " is not a constructor");
		var fn = Val.asPtr(fnVal);
		var pid = Mem.getI32(fn, Val.FN_PROTO_ID);
		if (pid < 0) {
			var prevCtor = Rt.isCtorCall;
			var prevFn = Rt.curBuiltinFn;
			var prevNt = getNewTarget();
			setNewTarget(newTarget);
			Rt.isCtorCall = true;
			Rt.curBuiltinFn = fn;
			var br = Rt.callBuiltin(-(pid + 1), Val.UNDEF(), args, argc);
			setNewTarget(prevNt);
			Rt.curBuiltinFn = prevFn;
			Rt.isCtorCall = prevCtor;
			return br;
		}
		var p = Ir.protos[pid];
		var prevNt = getNewTarget();
		setNewTarget(newTarget);
		var inst:I64;
		if (p.isDerivedCtor) {
			inst = Val.UNDEF();
		} else {
			var ntFn = Val.isFn(newTarget) ? Val.asPtr(newTarget) : fn;
			var ctorProto = Rt.fnGetCtorProto(ntFn);
			if (!Val.isObj(ctorProto) && !Val.isArr(ctorProto) && !Val.isFn(ctorProto)) ctorProto = Rt.objProto;
			inst = Val.ofObj(Heap.newObj(ctorProto));
		}
		var res = execJs(fn, pid, inst, args, argc, true);
		setNewTarget(prevNt);
		if (res == Val.EXC()) return res;
		if (Val.isObj(res) || Val.isArr(res) || Val.isFn(res)) return res;
		return inst;
	}

	// (HostEnsureCanCompileStrings: CSP's 'unsafe-eval' where a host has policies; the host sets it, as Eval.allows is on
	// main's runtime. eval asks here; the Function constructor asks in Rt with its own source text, then passes checked)
	public static var canCompileStrings:(source:String) -> Bool = null;

	public static function refuseEval():I64
		return Rt.throwError("EvalError", "Refused to evaluate a string as JavaScript because 'unsafe-eval' is not an allowed source of script in the Content Security Policy.");

	// A script's or global eval code's declarations, before it runs (GlobalDeclarationInstantiation,
	// EvalDeclarationInstantiation): what may not be declared throws first, then each var and function is a
	// property of the global object (a script's not configurable, eval's configurable), each lexical name a
	// binding of its own. The JIT's GLOBAL_DECL is to call this too.
	public static function globalDecl(p:Proto, declIdx:Int, regs:Ptr, upvals:Ptr):I64 {
		var entries = p.globalDecls[declIdx];
		var bad = Rt.checkGlobalDecls([for (e in entries) e.slot], [for (e in entries) e.kind], p.isEvalCode);
		if (bad != null) return Val.EXC();
		var globals = Ir.globals;
		for (e in entries) {
			// (eval's vars and functions are not a script's: a later let of the name is allowed)
			if (!p.isEvalCode || e.kind != 0 && e.kind != 1) Ir.globalDeclared[e.slot] = e.kind;
			if (e.kind == 0 || e.kind == 1) Rt.declareGlobalVar(e.slot, e.kind == 1, p.isEvalCode);
			if (e.kind == 1 && e.childProtoId >= 0) {
				Ir.noteGlobalWrite(e.slot);
				Mem.setI64(globals, e.slot * 8, makeClosure(e.childProtoId, p, regs, upvals));
			} else if (Mem.getI64(globals, e.slot * 8) == Val.HOLE()) {
				// (let/const at top-level: initialized to undefined so put_var works)
				Mem.setI64(globals, e.slot * 8, Val.UNDEF());
			}
		}
		return Val.UNDEF();
	}

	// eval's code (PerformEval): indirect, global code with the global `this`; direct, with its caller's `this`
	// and strict where its caller is. Eval code is strict by its caller or its own directive, and strict eval
	// code's vars are its own, not the global object's. (A direct eval does not yet see its caller's scope.)
	public static function evalCode(srcVal:I64, checked:Bool = false, direct:Bool = false, thisVal:I64 = (0 : I64), strictCaller:Bool = false):I64 {
		if (!Val.isStr(srcVal)) return srcVal;
		var src = Heap.toHx(Val.asPtr(srcVal));
		if (!checked && canCompileStrings != null && !canCompileStrings(src)) return refuseEval();
		var kind = strictCaller ? helder.js.eval.Parser.STRICT_EVAL : helder.js.eval.Parser.EVAL;
		var c = try helder.js.eval.Resolve.create(helder.js.eval.Parser.program(src, kind), src) catch (e:Dynamic) {
			return Rt.throwError("SyntaxError", Std.string(e));
		};
		var ep = Ir.compile(c, true);
		ep.isEvalCode = true;
		var efn = Heap.newFn(ep.id, 0, ep.meta, Ptr.nil(), Val.NULL());
		return execJs(efn, ep.id, direct ? thisVal : Rt.globalThisVal, Ptr.nil(), 0, false);
	}

	public static function execJs(fn:Ptr, pid:Int, self:I64, args:Ptr, argc:Int, isNew:Bool):I64 {
		var p = Ir.protos[pid];
		if (p.funcKind != 0) return startResumable(p, fn, self, args, argc);
		var meta = p.meta;
		var nregs = p.numRegs;
		if (regTop + nregs > REG_STACK_CAP) {
			return Rt.throwError("RangeError", "Maximum call stack size exceeded");
		}
		var base = regTop;
		var regs = regStack.add(base * 8);
		regTop = base + nregs;

		// Populate formal parameters & undefined locals & this
		var narg = p.argCount;
		var copy = argc < narg ? argc : narg;
		for (i in 0...copy) Mem.setI64(regs, i * 8, Mem.getI64(args, i * 8));
		// Compiled code, as a JIT-to-JIT call (FM_LOCAL_CNT), needs only the locals undefined: it writes
		// a temporary before reading it (the GC scans the register stack conservatively).
		var jitEntry = Mem.getPtr(meta, Val.FM_ENTRY);
		var toJit = !jitEntry.isNull() && (!p.virtualArgs || argc <= 8);
		var fillEnd = toJit && p.localCount < nregs ? p.localCount : nregs;
		for (i in copy...fillEnd) Mem.setI64(regs, i * 8, Val.UNDEF());
		// Sloppy-mode `this` coercion: undefined/null -> globalThis (required by UMD/webpack bundles)
		if (!isNew && !p.strict && !p.isArrow && (self == Val.UNDEF() || self == Val.NULL())) self = Rt.globalThisVal;
		Mem.setI64(regs, p.thisReg * 8, self);
		if (p.virtualArgs && argc <= 8) {
			for (i in 0...argc) Mem.setI64(regs, (p.vaBaseReg + i) * 8, Mem.getI64(args, i * 8));
			Mem.setI64(regs, p.vaLenReg * 8, Val.ofInt(argc));
		}

		// Check if JIT compiled (and re-tier when cold ICs warm up!)
		if (toJit) {
			if (p.recompileCount < 3 && jitMaybeRecompile != null) {
				var hc = Mem.getI32(meta, Val.FM_HOT) + 1;
				Mem.setI32(meta, Val.FM_HOT, hc);
				if (hc == 4 || hc == 16 || hc == 64 || (hc & 255) == 0 || (hc == 2 && p.osrEntries.keys().hasNext())) {
					jitMaybeRecompile(p);
					jitEntry = Mem.getPtr(meta, Val.FM_ENTRY);
				}
			}
			var r = enterJit(jitEntry, regs, fn, Ir.globals, jitHelpers);
			regTop = base;
			return r;
		}

		// Hotness check for call-entry JIT compilation (compile on call #2 if function already OSR'd!)
		if (jitEnabled && jitCompileFn != null && Mem.getI32(meta, Val.FM_JIT_STATE) == 0 && (!p.virtualArgs || argc <= 8)) {
			var hc = Mem.getI32(meta, Val.FM_HOT) + 1;
			Mem.setI32(meta, Val.FM_HOT, hc);
			var hasOsr = p.osrEntries.keys().hasNext();
			if ((hc >= JIT_CALL_THRESH || (hasOsr && hc >= 2)) && !p.isScript) {
				var ent = jitCompileFn(p);
				if (!ent.isNull()) {
					Mem.setI32(meta, Val.FM_HOT, 0);
					var r = enterJit(ent, regs, fn, Ir.globals, jitHelpers);
					regTop = base;
					return r;
				}
			}
		}

		// (the interpreter's frame is large and most of its slots go unwritten in a given call: for the
		// conservative stack scan they would hold whatever deeper calls left there before, e.g. object
		// pointers from compiled code's frames, keeping dead objects - and what they reach - alive for
		// as long as the frame runs; set by a JIT that keeps raw pointers in its frames)
		if (scrubEntryBytes > 0) scrubStackBelow(scrubEntryBytes);
		var res = interpLoop(p, fn, regs, args, argc, 0);
		regTop = base;
		return res;
	}

	public static var scrubEntryBytes:Int = 0;

	@:noInline
	static function scrubStackBelow(bytes:Int) {
		var sp = Mem.stack(8).toI64();
		var a = sp - (bytes : I64);
		var end = sp - (512 : I64);
		while (Mem.ult(a, end)) {
			Mem.setI64(Ptr.ofI64(a), 0, (0 : I64));
			a += (8 : I64);
		}
	}

	// ---- Resumable Frames for Generators & Async Functions ----
	// stateArr (ELEM_VAL Arr of length 11):
	// [0]=status (0=start, 1=yield, 2=running, 3=done, 4=yieldStar, 5=await)
	// [1]=fnVal, [2]=protoId, [3]=pc, [4]=savedRegs(ELEM_VAL Arr),
	// [5]=catchPcs(ELEM_INT Arr), [6]=catchRegs(ELEM_INT Arr),
	// [7]=regA, [8]=regB, [9]=outPromise, [10]=yieldedVal
	static function makeIterResult(val:I64, done:Bool):I64 {
		var o = Heap.newObj(Rt.objProto);
		Rt.objSetOwn(o, Rt.sValue, val);
		Rt.objSetOwn(o, Rt.sDone, Val.ofBool(done));
		return Val.ofObj(o);
	}

	static function startResumable(p:Proto, fn:Ptr, self:I64, args:Ptr, argc:Int):I64 {
		var nregs = p.numRegs;
		var savedRegs = Heap.newArr(nregs, nregs, Val.ELEM_VAL, Rt.arrProto);
		var sd = Mem.getPtr(savedRegs, Val.ARR_DATA);
		var copy = argc < p.argCount ? argc : p.argCount;
		for (i in 0...copy) Mem.setI64(sd, i * 8, Mem.getI64(args, i * 8));
		for (i in copy...nregs) Mem.setI64(sd, i * 8, Val.UNDEF());
		if (!p.strict && !p.isArrow && (self == Val.UNDEF() || self == Val.NULL())) self = Rt.globalThisVal;
		Mem.setI64(sd, p.thisReg * 8, self);

		var st = Heap.newArr(11, 11, Val.ELEM_VAL, Rt.arrProto);
		Heap.arrSet(st, 0, Val.ofInt(0));
		Heap.arrSet(st, 1, Val.ofFn(fn));
		Heap.arrSet(st, 2, Val.ofInt(p.id));
		Heap.arrSet(st, 3, Val.ofInt(0));
		Heap.arrSet(st, 4, Val.ofArr(savedRegs));
		Heap.arrSet(st, 5, Val.ofArr(Heap.newArr(0, 4, Val.ELEM_INT, Rt.arrProto)));
		Heap.arrSet(st, 6, Val.ofArr(Heap.newArr(0, 4, Val.ELEM_INT, Rt.arrProto)));
		Heap.arrSet(st, 7, Val.ofInt(0));
		Heap.arrSet(st, 8, Val.ofInt(0));
		Heap.arrSet(st, 10, Val.UNDEF());

		if (p.funcKind == 2) {
			// Async function: create output Promise and run synchronously until first await/return/throw
			var outP = PromiseRt.makePromise();
			Heap.arrSet(st, 9, outP);
			onAsyncResume(Val.ofArr(st), Val.UNDEF(), 0);
			return outP;
		}
		// Generator: run parameter init up to INITIAL_YIELD, then return Generator object (an async
		// generator's with its queue of requests in [9])
		Heap.arrSet(st, 9, p.funcKind == 3 ? Val.ofArr(Heap.newArr(0, 6, Val.ELEM_VAL, Rt.arrProto)) : Val.UNDEF());
		var stVal = Val.ofArr(st);
		var r0 = runResumable(st, Val.UNDEF(), 0, true);
		if (r0 == Val.EXC() || Rt.hasExc) return Val.EXC();
		return p.funcKind == 3 ? PromiseRt.makeAsyncGenObj(stVal, Val.ofFn(fn)) : PromiseRt.makeGenObj(stVal, Val.ofFn(fn));
	}

	static function saveSuspendState(st:Ptr, status:Int, pc:Int, regs:Ptr, nregs:Int, catchPcs:Array<Int>, catchRegs:Array<Int>, catchTop:Int, regA:Int, regB:Int, yieldedVal:I64):Void {
		Heap.arrSet(st, 0, Val.ofInt(status));
		Heap.arrSet(st, 3, Val.ofInt(pc));
		var savedRegs = Val.asPtr(Heap.arrGet(st, 4));
		var sd = Mem.getPtr(savedRegs, Val.ARR_DATA);
		for (i in 0...nregs) Mem.setI64(sd, i * 8, Mem.getI64(regs, i * 8));
		var cpArr = Val.asPtr(Heap.arrGet(st, 5));
		var crArr = Val.asPtr(Heap.arrGet(st, 6));
		Mem.setI32(cpArr, Val.ARR_LEN, 0);
		Mem.setI32(crArr, Val.ARR_LEN, 0);
		if (catchTop > 0 && catchPcs != null) {
			for (i in 0...catchTop) {
				Heap.arrPush(cpArr, Val.ofInt(catchPcs[i]));
				Heap.arrPush(crArr, Val.ofInt(catchRegs[i]));
			}
		}
		Heap.arrSet(st, 7, Val.ofInt(regA));
		Heap.arrSet(st, 8, Val.ofInt(regB));
		Heap.arrSet(st, 10, yieldedVal);
	}

	static function runResumable(st:Ptr, arg:I64, mode:Int, isInit:Bool):I64 {
		var status = Val.asInt(Heap.arrGet(st, 0));
		var fn = Val.asPtr(Heap.arrGet(st, 1));
		var pid = Val.asInt(Heap.arrGet(st, 2));
		var startPc = Val.asInt(Heap.arrGet(st, 3));
		var p = Ir.protos[pid];
		var nregs = p.numRegs;
		if (regTop + nregs > REG_STACK_CAP) return Rt.throwError("RangeError", "Maximum call stack size exceeded");
		var base = regTop;
		var regs = regStack.add(base * 8);
		regTop = base + nregs;

		var savedRegs = Val.asPtr(Heap.arrGet(st, 4));
		var sd = Mem.getPtr(savedRegs, Val.ARR_DATA);
		for (i in 0...nregs) Mem.setI64(regs, i * 8, Mem.getI64(sd, i * 8));

		var cpArr = Val.asPtr(Heap.arrGet(st, 5));
		var crArr = Val.asPtr(Heap.arrGet(st, 6));
		var ct = Mem.getI32(cpArr, Val.ARR_LEN);
		var catchPcs:Array<Int> = null;
		var catchRegs:Array<Int> = null;
		if (ct > 0) {
			catchPcs = [for (_ in 0...16) 0];
			catchRegs = [for (_ in 0...16) 0];
			for (i in 0...ct) {
				catchPcs[i] = Val.asInt(Heap.arrGet(cpArr, i));
				catchRegs[i] = Val.asInt(Heap.arrGet(crArr, i));
			}
		}

		var regA = Val.asInt(Heap.arrGet(st, 7));
		var regB = Val.asInt(Heap.arrGet(st, 8));
		var throwOnResume = false;
		if (!isInit) {
			if (status == 1) { // YIELD
				if (mode == 2) throwOnResume = true;
				else {
					Mem.setI64(regs, regA * 8, arg);
					Mem.setI64(regs, regB * 8, Val.ofBool(mode == 1));
				}
			} else if (status == 4) { // YIELD_STAR
				Mem.setI64(regs, regA * 8, arg);
				Mem.setI64(regs, regB * 8, Val.ofInt(mode));
			} else if (status == 5) { // AWAIT
				if (mode == 2) throwOnResume = true;
				else Mem.setI64(regs, regA * 8, arg);
			}
		}

		Heap.arrSet(st, 0, Val.ofInt(2)); // running
		if (throwOnResume) {
			if (ct > 0) {
				ct--;
				Mem.setI64(regs, catchRegs[ct] * 8, arg);
				startPc = catchPcs[ct];
			} else {
				regTop = base;
				Heap.arrSet(st, 0, Val.ofInt(3));
				return Rt.throwExc(arg);
			}
		}

		var res = interpLoop(p, fn, regs, Ptr.nil(), 0, startPc, st, catchPcs, catchRegs, ct);
		regTop = base;
		return res;
	}

	public static function onGenResume(stVal:I64, arg:I64, mode:Int):I64 {
		var st = Val.asPtr(stVal);
		var status = Val.asInt(Heap.arrGet(st, 0));
		if (status == 2) return Rt.throwError("TypeError", "Generator is already running");
		if (status == 3) {
			if (mode == 2) return Rt.throwExc(arg);
			return makeIterResult(mode == 1 ? arg : Val.UNDEF(), true);
		}
		if (status == 0 && mode != 0) {
			Heap.arrSet(st, 0, Val.ofInt(3));
			if (mode == 2) return Rt.throwExc(arg);
			return makeIterResult(arg, true);
		}
		var res = runResumable(st, arg, mode, false);
		if (res == Val.HOLE()) {
			// Suspended at YIELD or YIELD_STAR
			return makeIterResult(Heap.arrGet(st, 10), false);
		}
		Heap.arrSet(st, 0, Val.ofInt(3)); // completed
		if (res == Val.EXC()) return Val.EXC();
		return makeIterResult(res, true);
	}

	// ---- Async generators (ECMA-262 27.6.3): requests queue in [9] as (mode, value, promise) triples; the
	// body runs while the generator is not executing or awaiting. Status 6: awaiting a return's value once the
	// generator is done (AsyncGeneratorAwaitReturn).

	// GetIterator(obj, async) for for await and yield*: its @@asyncIterator, else an async-from-sync iterator
	static function forAwaitStart(regs:Ptr, a:Int, b:Int, c:Int):Bool {
		var obj = Mem.getI64(regs, a * 8);
		var m = Rt.getProp(obj, Rt.symAsyncIterator);
		if (Rt.hasExc) return false;
		var iter:I64;
		if (m == Val.UNDEF() || m == Val.NULL()) {
			var sm = Rt.getProp(obj, Rt.symIterator);
			if (Rt.hasExc) return false;
			if (!Val.isFn(sm)) { Rt.throwError("TypeError", "object is not async iterable"); return false; }
			var syncIter = callValue(sm, obj, Ptr.nil(), 0);
			if (syncIter == Val.EXC() || Rt.hasExc) return false;
			if (!Val.isObj(syncIter) && !Val.isArr(syncIter) && !Val.isFn(syncIter)) { Rt.throwError("TypeError", "Result of the Symbol.iterator method is not an object"); return false; }
			var syncNext = Rt.getProp(syncIter, Rt.sNext);
			if (Rt.hasExc) return false;
			iter = PromiseRt.makeAsyncFromSyncIterator(syncIter, syncNext);
		} else {
			if (!Val.isFn(m)) { Rt.throwError("TypeError", "Symbol.asyncIterator is not a function"); return false; }
			iter = callValue(m, obj, Ptr.nil(), 0);
			if (iter == Val.EXC() || Rt.hasExc) return false;
			if (!Val.isObj(iter) && !Val.isArr(iter) && !Val.isFn(iter)) { Rt.throwError("TypeError", "Result of the Symbol.asyncIterator method is not an object"); return false; }
		}
		var next = Rt.getProp(iter, Rt.sNext);
		if (Rt.hasExc) return false;
		Mem.setI64(regs, a * 8, iter);
		Mem.setI64(regs, b * 8, next);
		Mem.setI64(regs, c * 8, Val.UNDEF());
		return true;
	}

	// AsyncGeneratorEnqueue: the request's promise; the generator resumed where it is not running
	public static function asyncGenEnqueue(stVal:I64, mode:Int, val:I64):I64 {
		var st = Val.asPtr(stVal);
		var prom = PromiseRt.makePromise();
		var q = Val.asPtr(Heap.arrGet(st, 9));
		Heap.arrPush(q, Val.ofInt(mode));
		Heap.arrPush(q, val);
		Heap.arrPush(q, prom);
		asyncGenDrain(stVal);
		return prom;
	}

	static inline function asyncGenBusy(status:Int):Bool return status == 2 || status == 5 || status == 6;

	// the head request settled (AsyncGeneratorCompleteStep), and removed
	static function asyncGenSettle(st:Ptr, isReject:Bool, v:I64) {
		var q = Val.asPtr(Heap.arrGet(st, 9));
		var prom = Heap.arrGet(q, 2);
		var n = Mem.getI32(q, Val.ARR_LEN);
		var d = Mem.getPtr(q, Val.ARR_DATA);
		for (i in 3...n) Mem.setI64(d, (i - 3) * 8, Mem.getI64(d, i * 8));
		Mem.setI32(q, Val.ARR_LEN, n - 3);
		if (isReject) PromiseRt.rejectPromise(prom, v);
		else PromiseRt.resolvePromise(prom, v);
	}

	// AsyncGeneratorResumeNext / AsyncGeneratorDrainQueue: requests served until the queue is empty or the
	// generator runs or awaits
	static function asyncGenDrain(stVal:I64) {
		var st = Val.asPtr(stVal);
		while (true) {
			var q = Val.asPtr(Heap.arrGet(st, 9));
			if (Mem.getI32(q, Val.ARR_LEN) == 0) return;
			var status = Val.asInt(Heap.arrGet(st, 0));
			if (asyncGenBusy(status)) return;
			var mode = Val.asInt(Heap.arrGet(q, 0));
			var val = Heap.arrGet(q, 1);
			if (mode != 0 && status == 0) {
				// (return or throw before it started: it is done)
				Heap.arrSet(st, 0, Val.ofInt(3));
				status = 3;
			}
			if (status == 3) {
				if (mode == 0) asyncGenSettle(st, false, makeIterResult(Val.UNDEF(), true));
				else if (mode == 2) asyncGenSettle(st, true, val);
				else {
					Heap.arrSet(st, 0, Val.ofInt(6));
					PromiseRt.attachAsyncResume(val, stVal);
					if (Rt.hasExc) {
						// (PromiseResolve threw: the request is rejected with it)
						var e = Rt.excVal;
						Rt.hasExc = false;
						Heap.arrSet(st, 0, Val.ofInt(3));
						asyncGenSettle(st, true, e);
						continue;
					}
					return;
				}
				continue;
			}
			asyncGenStep(stVal, runResumable(st, val, mode, false));
		}
	}

	// what the body did when it stopped: awaited (resumed by onAsyncResume), yielded, returned or threw
	static function asyncGenStep(stVal:I64, res:I64) {
		var st = Val.asPtr(stVal);
		if (res == Val.HOLE()) {
			if (Val.asInt(Heap.arrGet(st, 0)) == 5) {
				PromiseRt.attachAsyncResume(Heap.arrGet(st, 10), stVal);
				return;
			}
			asyncGenSettle(st, false, makeIterResult(Heap.arrGet(st, 10), false));
			return;
		}
		Heap.arrSet(st, 0, Val.ofInt(3));
		if (res == Val.EXC() || Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			asyncGenSettle(st, true, err);
		} else asyncGenSettle(st, false, makeIterResult(res, true));
	}

	public static function onAsyncResume(stVal:I64, val:I64, mode:Int):Void {
		var st = Val.asPtr(stVal);
		if (Ir.protos[Val.asInt(Heap.arrGet(st, 2))].funcKind == 3) {
			if (Val.asInt(Heap.arrGet(st, 0)) == 6) {
				// (a done generator's return: the awaited value, or its rejection)
				Heap.arrSet(st, 0, Val.ofInt(3));
				asyncGenSettle(st, mode == 2, mode == 2 ? val : makeIterResult(val, true));
			} else asyncGenStep(stVal, runResumable(st, val, mode, false));
			asyncGenDrain(stVal);
			return;
		}
		var outP = Heap.arrGet(st, 9);
		var res = runResumable(st, val, mode, mode == 0);
		if (res == Val.HOLE()) {
			// Suspended at AWAIT: attach resume reaction to awaited value!
			PromiseRt.attachAsyncResume(Heap.arrGet(st, 10), stVal);
			return;
		}
		Heap.arrSet(st, 0, Val.ofInt(3));
		if (res == Val.EXC() || Rt.hasExc) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			PromiseRt.rejectPromise(outP, err);
		} else {
			PromiseRt.resolvePromise(outP, res);
		}
	}

	public static function interpLoop(p:Proto, fn:Ptr, regs:Ptr, rawArgs:Ptr, rawArgc:Int, startPc:Int, suspendState:Ptr = null, initCatchPcs:Array<Int> = null, initCatchRegs:Array<Int> = null, initCatchTop:Int = 0, reenterPc:Int = -1):I64 {
		var ins = p.ins;
		var consts = p.consts;
		var propIcs = p.propIcs;
		var callIcs = p.callIcs;
		var elemIcs = p.elemIcs;
		var upvals = Mem.getPtr(fn, Val.FN_UPVALS);
		var globals = Ir.globals;
		var meta = p.meta;

		// Local catch stack (up to 16 nested try blocks per frame)
		var catchPcs:Array<Int> = initCatchPcs;
		var catchRegs:Array<Int> = initCatchRegs;
		var catchTop = initCatchTop;

		var pc = startPc;

		while (true) {
			var w0 = Mem.getI32(ins, pc * 8);
			var c  = Mem.getI32(ins, pc * 8 + 4);
			var op = w0 & 0xFF;
			var a  = (w0 >>> 8) & 0xFFF;
			var b  = (w0 >>> 20) & 0xFFF;
			pc++;

			switch op {
				case IrOp.NOP:

				case IrOp.MOV:
					Mem.setI64(regs, a * 8, Mem.getI64(regs, b * 8));

				case IrOp.LOAD_K:
					Mem.setI64(regs, a * 8, Mem.getI64(consts, c * 8));

				case IrOp.LOAD_INT:
					Mem.setI64(regs, a * 8, Val.ofInt(c));

				case IrOp.LOAD_SPEC:
					Mem.setI64(regs, a * 8, Val.TAG_SPEC() | (c : I64));

				case IrOp.LOAD_THIS:
					Mem.setI64(regs, a * 8, Mem.getI64(regs, p.thisReg * 8));

				// ---- Arithmetic ----
				case IrOp.ADD:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(regs, c * 8);
					var r = Rt.addVals(va, vb);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.ADD_I32:
					var r = Rt.addVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, Val.ofInt(Rt.toInt32(r)));
				case IrOp.SUB_I32:
					var r = Rt.subVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					Mem.setI64(regs, a * 8, Val.ofInt(Rt.toInt32(r)));
				case IrOp.DIV_I32:
					var r = Rt.divVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					Mem.setI64(regs, a * 8, Val.ofInt(Rt.toInt32(r)));
				case IrOp.POST_INC | IrOp.POST_DEC:
					var rawV = Mem.getI64(regs, b * 8);
					var oldV = Val.isNum(rawV) ? rawV : Rt.numericUnary(IrOp.TO_NUM, rawV);
					Mem.setI64(regs, a * 8, oldV);
					var delta = op == IrOp.POST_INC ? 1 : -1;
					if (Val.isNum(oldV)) Mem.setI64(regs, b * 8, Val.isInt(oldV) ? Rt.addVals(oldV, Val.ofInt(delta)) : Val.ofDbl(Val.asDbl(oldV) + delta));
					else if (oldV != Val.EXC()) Mem.setI64(regs, b * 8, Rt.numericUnary(delta > 0 ? IrOp.INC : IrOp.DEC, oldV));

				case IrOp.ADD_INT:
					var va = Mem.getI64(regs, b * 8);
					if (Val.isInt(va)) {
						var sum:I64 = (Val.asInt(va) : I64) + (c : I64);
						var s32 = sum.toInt();
						Mem.setI64(regs, a * 8, (s32 : I64) == sum ? Val.ofInt(s32) : Val.ofDbl((Val.asInt(va) : Float) + (c : Float)));
					} else {
						var r = Rt.addVals(va, Val.ofInt(c));
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, r);
					}

				case IrOp.ADD_K:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(consts, c * 8);
					var r = Rt.addVals(va, vb);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.SUB:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(regs, c * 8);
					var r = Rt.subVals(va, vb);
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.SUB_K:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(consts, c * 8);
					var r = Rt.subVals(va, vb);
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.MUL:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(regs, c * 8);
					var r = Rt.mulVals(va, vb);
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.MUL_K:
					var va = Mem.getI64(regs, b * 8);
					var vb = Mem.getI64(consts, c * 8);
					var r = Rt.mulVals(va, vb);
					if (Val.isDbl(r) || Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, r);

				case IrOp.DIV:
					Mem.setI64(regs, a * 8, Rt.divVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8)));

				case IrOp.MOD:
					Mem.setI64(regs, a * 8, Rt.modVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8)));

				case IrOp.POW:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isNum(va) && Val.isNum(vb) ? Val.ofNum(Rt.numberPow(Val.toNumFast(va), Val.toNumFast(vb))) : Rt.numericBinary(op, va, vb));

				// (an operand that is not a number: Rt.numericBinary, BigInts included)
				case IrOp.BAND:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isInt(va) && Val.isInt(vb) ? Val.ofInt(Val.asInt(va) & Val.asInt(vb)) : Rt.numericBinary(op, va, vb));

				case IrOp.BOR:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isInt(va) && Val.isInt(vb) ? Val.ofInt(Val.asInt(va) | Val.asInt(vb)) : Rt.numericBinary(op, va, vb));

				case IrOp.BXOR:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isInt(va) && Val.isInt(vb) ? Val.ofInt(Val.asInt(va) ^ Val.asInt(vb)) : Rt.numericBinary(op, va, vb));

				case IrOp.SHL:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isInt(va) && Val.isInt(vb) ? Val.ofInt(Val.asInt(va) << (Val.asInt(vb) & 31)) : Rt.numericBinary(op, va, vb));

				case IrOp.SAR:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					Mem.setI64(regs, a * 8, Val.isInt(va) && Val.isInt(vb) ? Val.ofInt(Val.asInt(va) >> (Val.asInt(vb) & 31)) : Rt.numericBinary(op, va, vb));

				case IrOp.SHR:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					if (Val.isInt(va) && Val.isInt(vb)) {
						var u = ((Val.asInt(va) : I64) & Val.LOW32()) >>> (Val.asInt(vb) & 31);
						Mem.setI64(regs, a * 8, u <= (0x7FFFFFFF : I64) ? Val.ofInt(u.toInt()) : Val.ofDbl((u.toInt() : Float) + 4294967296.0));
					} else Mem.setI64(regs, a * 8, Rt.numericBinary(op, va, vb));

				case IrOp.NEG:
					var v = Mem.getI64(regs, b * 8);
					if (Val.isInt(v)) {
						var iv = Val.asInt(v);
						if (iv == 0) Mem.setI64(regs, a * 8, Val.ofDbl(-0.0));
						else if (iv == -2147483647 - 1) Mem.setI64(regs, a * 8, Val.ofDbl(2147483648.0));
						else Mem.setI64(regs, a * 8, Val.ofInt(-iv));
					} else if (Val.isDbl(v)) {
						p.markDbl(pc - 1);
						Mem.setI64(regs, a * 8, Val.ofDbl(-Val.asDbl(v)));
					} else Mem.setI64(regs, a * 8, Rt.numericUnary(IrOp.NEG, v));

				// (unary +, ToNumber: a BigInt is a TypeError; TO_NUM, a postfix ++'s ToNumeric: a BigInt stays one)
				case IrOp.POS | IrOp.TO_NUM:
					var v = Mem.getI64(regs, b * 8);
					Mem.setI64(regs, a * 8, Val.isNum(v) ? v : Rt.numericUnary(op, v));

				case IrOp.BNOT:
					var v = Mem.getI64(regs, b * 8);
					Mem.setI64(regs, a * 8, Val.isInt(v) ? Val.ofInt(~Val.asInt(v)) : Rt.numericUnary(IrOp.BNOT, v));

				case IrOp.LNOT:
					Mem.setI64(regs, a * 8, Val.ofBool(!Rt.truthy(Mem.getI64(regs, b * 8))));

				case IrOp.TYPEOF:
					Mem.setI64(regs, a * 8, Rt.typeofVal(Mem.getI64(regs, b * 8)));

				case IrOp.INC:
					var v = Mem.getI64(regs, a * 8);
					if (Val.isInt(v)) {
						var iv = Val.asInt(v);
						Mem.setI64(regs, a * 8, iv != 0x7FFFFFFF ? Val.ofInt(iv + 1) : Val.ofDbl(2147483648.0));
					} else {
						Mem.setI64(regs, a * 8, Rt.numericUnary(IrOp.INC, v));
					}

				case IrOp.DEC:
					var v = Mem.getI64(regs, a * 8);
					if (Val.isInt(v)) {
						var iv = Val.asInt(v);
						Mem.setI64(regs, a * 8, iv != -2147483647 - 1 ? Val.ofInt(iv - 1) : Val.ofDbl(-2147483649.0));
					} else {
						Mem.setI64(regs, a * 8, Rt.numericUnary(IrOp.DEC, v));
					}

				// ---- Comparisons ----
				case IrOp.LT | IrOp.LTE | IrOp.GT | IrOp.GTE:
					var va = Mem.getI64(regs, b * 8), vb = Mem.getI64(regs, c * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					Mem.setI64(regs, a * 8, Val.ofBool(Rt.relCmp(va, vb, op - IrOp.LT)));
				case IrOp.EQ:   Mem.setI64(regs, a * 8, Val.ofBool(Rt.looseEq(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))));
				case IrOp.NEQ:  Mem.setI64(regs, a * 8, Val.ofBool(!Rt.looseEq(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))));
				case IrOp.SEQ:  Mem.setI64(regs, a * 8, Val.ofBool(Rt.strictEq(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))));
				case IrOp.SNEQ: Mem.setI64(regs, a * 8, Val.ofBool(!Rt.strictEq(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))));
				case IrOp.IN_OP: Mem.setI64(regs, a * 8, Val.ofBool(Rt.inOp(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))));
				case IrOp.INSTANCEOF:
					if (Rt.instanceofOp(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8))) Mem.setI64(regs, a * 8, Val.TRUE());
					else if (!Rt.hasExc) Mem.setI64(regs, a * 8, Val.FALSE());
					else if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
					else return Val.EXC();
				case IrOp.IS_NULLISH: Mem.setI64(regs, a * 8, Val.ofBool(Val.isNullish(Mem.getI64(regs, b * 8))));
				case IrOp.IS_UNDEF:   Mem.setI64(regs, a * 8, Val.ofBool(Mem.getI64(regs, b * 8) == Val.UNDEF()));
				case IrOp.IS_NULL:    Mem.setI64(regs, a * 8, Val.ofBool(Mem.getI64(regs, b * 8) == Val.NULL()));

				// ---- Jumps + Back-Edge OSR Trigger ----
				case IrOp.JMP:
					if (c < pc && jitEnabled && jitCompileOsr != null && catchTop == 0) {
						if (c == reenterPc) return REENTER();
						var hc = Mem.getI32(meta, loopHotSlot) + 1;
						Mem.setI32(meta, loopHotSlot, hc);
						if (hc >= JIT_OSR_THRESH) {
							var osr = jitCompileOsr(p, c);
							if (!osr.isNull()) {
								return enterJit(osr, regs, fn, globals, jitHelpers);
							}
						}
					}
					pc = c;

				case IrOp.JMP_T:
					if (Rt.truthy(Mem.getI64(regs, a * 8))) {
						if (c < pc && jitEnabled && jitCompileOsr != null && catchTop == 0) {
							if (c == reenterPc) return REENTER();
							var hc = Mem.getI32(meta, loopHotSlot) + 1;
							Mem.setI32(meta, loopHotSlot, hc);
							if (hc >= JIT_OSR_THRESH) {
								var osr = jitCompileOsr(p, c);
								if (!osr.isNull()) return enterJit(osr, regs, fn, globals, jitHelpers);
							}
						}
						pc = c;
					}

				case IrOp.JMP_F:
					if (!Rt.truthy(Mem.getI64(regs, a * 8))) {
						if (c < pc && jitEnabled && jitCompileOsr != null && catchTop == 0) {
							if (c == reenterPc) return REENTER();
							var hc = Mem.getI32(meta, loopHotSlot) + 1;
							Mem.setI32(meta, loopHotSlot, hc);
							if (hc >= JIT_OSR_THRESH) {
								var osr = jitCompileOsr(p, c);
								if (!osr.isNull()) return enterJit(osr, regs, fn, globals, jitHelpers);
							}
						}
						pc = c;
					}

				case IrOp.LT_JMP:
					var va = Mem.getI64(regs, a * 8), vb = Mem.getI64(regs, b * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					if (Rt.relCmp(va, vb, 0)) {
						if (c < pc && jitEnabled && jitCompileOsr != null && catchTop == 0) {
							if (c == reenterPc) return REENTER();
							var hc = Mem.getI32(meta, loopHotSlot) + 1;
							Mem.setI32(meta, loopHotSlot, hc);
							if (hc >= JIT_OSR_THRESH) {
								var osr = jitCompileOsr(p, c);
								if (!osr.isNull()) return enterJit(osr, regs, fn, globals, jitHelpers);
							}
						}
						pc = c;
					}
				case IrOp.LTE_JMP | IrOp.GT_JMP | IrOp.GTE_JMP:
					var va = Mem.getI64(regs, a * 8), vb = Mem.getI64(regs, b * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					if (Rt.relCmp(va, vb, op - IrOp.LT_JMP)) pc = c;
				case IrOp.SEQ_JMP:
					if (Rt.strictEq(Mem.getI64(regs, a * 8), Mem.getI64(regs, b * 8))) pc = c;
				case IrOp.SNEQ_JMP:
					if (!Rt.strictEq(Mem.getI64(regs, a * 8), Mem.getI64(regs, b * 8))) pc = c;
				case IrOp.NLT_JMP | IrOp.NLTE_JMP | IrOp.NGT_JMP | IrOp.NGTE_JMP:
					var va = Mem.getI64(regs, a * 8), vb = Mem.getI64(regs, b * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					if (!Rt.relCmp(va, vb, op - IrOp.NLT_JMP)) pc = c;

				case IrOp.LT_K_JMP | IrOp.LTE_K_JMP | IrOp.GT_K_JMP | IrOp.GTE_K_JMP:
					var va = Mem.getI64(regs, a * 8), vb = Mem.getI64(consts, b * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					if (Rt.relCmp(va, vb, op - IrOp.LT_K_JMP)) pc = c;
				case IrOp.SEQ_K_JMP:
					if (Rt.strictEq(Mem.getI64(regs, a * 8), Mem.getI64(consts, b * 8))) pc = c;
				case IrOp.SNEQ_K_JMP:
					if (!Rt.strictEq(Mem.getI64(regs, a * 8), Mem.getI64(consts, b * 8))) pc = c;
				case IrOp.NLT_K_JMP | IrOp.NLTE_K_JMP | IrOp.NGT_K_JMP | IrOp.NGTE_K_JMP:
					var va = Mem.getI64(regs, a * 8), vb = Mem.getI64(consts, b * 8);
					if (Val.isDbl(va) || Val.isDbl(vb)) p.markDbl(pc - 1);
					if (!Rt.relCmp(va, vb, op - IrOp.NLT_K_JMP)) pc = c;

				case IrOp.SWITCH_INT:
					var tbl = p.switches[c];
					var sv = Mem.getI64(regs, a * 8);
					if (Val.isInt(sv)) {
						var idx = Val.asInt(sv) - tbl.minVal;
						if (idx >= 0 && idx < tbl.targets.length) pc = tbl.targets[idx];
						else pc = tbl.defaultPc;
					} else if (Val.isDbl(sv)) {
						var f = Val.asDbl(sv);
						var iv = Std.int(f);
						if ((iv : Float) == f) {
							var idx = iv - tbl.minVal;
							if (idx >= 0 && idx < tbl.targets.length) pc = tbl.targets[idx];
							else pc = tbl.defaultPc;
						} else pc = tbl.defaultPc;
					} else {
						pc = tbl.defaultPc;
					}

				// ---- Objects, Arrays, Properties ----
				case IrOp.NEW_OBJ:
					Mem.setI64(regs, a * 8, Val.ofObj(c == 2 || c == 8 ? Heap.newObjN(Rt.objProto, c) : Heap.newObj(Rt.objProto)));

				case IrOp.NEW_ARR:
					var arr = Heap.newArr(0, c > 0 ? c : 4, Val.ELEM_INT, Rt.arrProto);
					for (i in 0...c) Heap.arrPush(arr, Mem.getI64(regs, (b + i) * 8));
					Mem.setI64(regs, a * 8, Val.ofArr(arr));

				case IrOp.GET_PROP:
					var r = Rt.getPropIC(Mem.getI64(regs, b * 8), propIcs.add(c * Val.PIC_SIZE));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.SET_PROP | IrOp.DEF_PROP:
					var r = Rt.setPropIC(Mem.getI64(regs, a * 8), propIcs.add(c * Val.PIC_SIZE), Mem.getI64(regs, b * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.GET_LEN:
					var v = Mem.getI64(regs, b * 8);
					if (Val.isArr(v)) Mem.setI64(regs, a * 8, Val.ofInt(Mem.getI32(Val.asPtr(v), Val.ARR_LEN)));
					else if (Val.isStr(v)) Mem.setI64(regs, a * 8, Val.ofInt(Heap.strLen(Val.asPtr(v))));
					else {
						var r = Rt.getProp(v, Rt.sLength);
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, r);
					}

				case IrOp.GET_ELEM:
					var kreg = c & 0xFFF;
					var eic = elemIcs.add((c >>> 12) * Val.EIC_SIZE);
					var r = Rt.getElemIC(Mem.getI64(regs, b * 8), Mem.getI64(regs, kreg * 8), eic);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.SET_ELEM:
					var vreg = c & 0xFFF;
					var eic = elemIcs.add((c >>> 12) * Val.EIC_SIZE);
					var r = Rt.setElemIC(Mem.getI64(regs, a * 8), Mem.getI64(regs, b * 8), Mem.getI64(regs, vreg * 8), eic);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.DEF_ARR_EL:
					var r = Rt.defineElem(Mem.getI64(regs, a * 8), Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.APPEND_ARR:
					var dst = Mem.getI64(regs, a * 8);
					var src = Mem.getI64(regs, b * 8);
					var ar = Rt.appendArr(dst, src);
					if (ar == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, c * 8, ar);

				case IrOp.DEL_ELEM:
					var r = Rt.delElem(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.SET_PROTO:
					var o = Mem.getI64(regs, a * 8), pr = Mem.getI64(regs, b * 8);
					var sr = Rt.setPrototypeOf(o, pr, false);
					if (sr == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.TO_OBJ:
					var v = Mem.getI64(regs, b * 8);
					if (v == Val.UNDEF() || v == Val.NULL()) {
						Rt.throwError("TypeError", "Cannot convert undefined or null to object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, v);

				case IrOp.TO_STR:
					var v = Mem.getI64(regs, b * 8);
					if (c == 1 && Val.isSym(v)) {
						Mem.setI64(regs, a * 8, v);
					} else {
						var s = Rt.toStrPtr(v);
						if (Rt.hasExc) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, Val.ofStr(s));
					}

				// ---- Globals, Cells, Upvalues ----
				case IrOp.GET_GLOB:
					var v = Mem.getI64(globals, c * 8);
					if (v == Val.HOLE()) {
						// (an accessor property of the global object, else a ReferenceError)
						v = Rt.globalGetSlow(c, false);
						if (v == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
					}
					Mem.setI64(regs, a * 8, v);

				case IrOp.GET_GLOB_UNDEF:
					var v = Mem.getI64(globals, c * 8);
					if (v == Val.HOLE()) {
						v = Rt.globalGetSlow(c, true);
						if (v == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
					}
					Mem.setI64(regs, a * 8, v);

				case IrOp.SET_GLOB:
					if ((Ir.globalSpecial[c] & (Ir.GLOB_ACCESSOR | Ir.GLOB_READONLY)) != 0) {
						// (an accessor or read-only property of the global object)
						if (Rt.globalSetSlow(c, Mem.getI64(regs, a * 8), p.strict) == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
					} else {
						Ir.noteGlobalWrite(c);
						Mem.setI64(globals, c * 8, Mem.getI64(regs, a * 8));
					}

				case IrOp.GLOBAL_DECL:
					if (globalDecl(p, c, regs, upvals) == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.NEW_CELL:
					Mem.setI64(regs, a * 8, Val.ofCell(Heap.newCell(Mem.getI64(regs, a * 8))));

				case IrOp.NEW_CELL_UNINIT:
					Mem.setI64(regs, a * 8, Val.ofCell(Heap.newCell(Val.UNDEF())));

				case IrOp.CLOSE_LOC:
					var cv = Mem.getI64(regs, a * 8);
					if (Val.isCell(cv)) Mem.setI64(regs, a * 8, Val.ofCell(Heap.newCell(Mem.getI64(Val.asPtr(cv), 0))));

				case IrOp.GET_CELL:
					var cv = Mem.getI64(regs, b * 8);
					Mem.setI64(regs, a * 8, Val.isCell(cv) ? Mem.getI64(Val.asPtr(cv), 0) : cv);

				case IrOp.SET_CELL:
					var cv = Mem.getI64(regs, a * 8);
					var nv = Mem.getI64(regs, b * 8);
					if (Val.isCell(cv)) { var cp = Val.asPtr(cv); Mem.setI64(cp, 0, nv); Heap.writeBarrierVal(cp, nv); }
					else Mem.setI64(regs, a * 8, nv);

				case IrOp.GET_UPVAL:
					Mem.setI64(regs, a * 8, Mem.getI64(Mem.getPtr(upvals, c * 8), 0));

				case IrOp.SET_UPVAL:
					var cp = Mem.getPtr(upvals, c * 8);
					var nv = Mem.getI64(regs, a * 8);
					Mem.setI64(cp, 0, nv);
					Heap.writeBarrierVal(cp, nv);

				case IrOp.INC_UPVAL:
					var cell = Mem.getPtr(upvals, c * 8);
					var v = Mem.getI64(cell, 0);
					var nv = Val.isInt(v) && Val.asInt(v) != 0x7FFFFFFF ? Val.ofInt(Val.asInt(v) + 1) : Rt.numericUnary(IrOp.INC, v);
					if (nv != Val.EXC()) { Mem.setI64(cell, 0, nv); Heap.writeBarrierVal(cell, nv); }

				case IrOp.CLOSURE:
					Mem.setI64(regs, a * 8, makeClosure(c, p, regs, upvals));

				// ---- Calls & Returns ----
				case IrOp.CALL:
					var nargs = c & 0xFF;
					var cic = callIcs.add((c >>> 8) * Val.CIC_SIZE);
					var callee = Mem.getI64(regs, b * 8);
					// Record CallIC monomorphic/polymorphic targets
					if (Val.isFn(callee)) {
						var cf = Val.asPtr(callee);
						Val.recordCic(cic, cf, Mem.getI32(cf, Val.FN_PROTO_ID));
					}
					var r = callValue(callee, Val.UNDEF(), regs.add((b + 1) * 8), nargs);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.CALL_METHOD:
					var nargs = c & 0xFF;
					var cic = callIcs.add((c >>> 8) * Val.CIC_SIZE);
					var recv = Mem.getI64(regs, b * 8);
					var callee = Mem.getI64(regs, (b + 1) * 8);
					if (Val.isFn(callee)) {
						var cf = Val.asPtr(callee);
						var cpid = Mem.getI32(cf, Val.FN_PROTO_ID);
						Val.recordCic(cic, cf, cpid);
						if (cpid == -(Rt.B_FN_CALL + 1) && Val.isFn(recv)) {
							var rpid = Mem.getI32(Val.asPtr(recv), Val.FN_PROTO_ID);
							if (rpid >= 0) Val.recordCallTarget(cic, rpid);
						}
					}
					var r = callValue(callee, recv, regs.add((b + 2) * 8), nargs);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.CALL_NEW:
					var nargs = c & 0xFF;
					var cic = callIcs.add((c >>> 8) * Val.CIC_SIZE);
					var callee = Mem.getI64(regs, b * 8);
					if (Val.isFn(callee)) {
						var cf = Val.asPtr(callee);
						var cpid = Mem.getI32(cf, Val.FN_PROTO_ID);
						// (what is not a constructor throws: the JIT is not to call it as one)
						if (Rt.isConstructor(callee)) Val.recordCic(cic, cf, cpid);
						if (cpid >= 0 && !Ir.protos[cpid].forwardInitKey.isNull()) {
							var cproto = Rt.fnGetCtorProto(cf);
							var initFn = Rt.getProp(cproto, Ir.protos[cpid].forwardInitKey);
							if (Val.isFn(initFn)) {
								var ipid = Mem.getI32(Val.asPtr(initFn), Val.FN_PROTO_ID);
								if (ipid >= 0) Val.recordForwardCtor(cic, cproto, ipid);
							}
						}
					}
					var nt = Mem.getI64(regs, (b + 1) * 8);
					var r = callNewWithTarget(callee, regs.add((b + 2) * 8), nargs, Val.isFn(nt) ? nt : callee);
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.APPLY_CALL:
					var callee = Mem.getI64(regs, b * 8);
					var recv = Mem.getI64(regs, (b + 1) * 8);
					var arrArg = Mem.getI64(regs, (b + 2) * 8);
					var r:I64;
					if (Val.isArr(arrArg)) {
						var aa = Val.asPtr(arrArg);
						var n = Mem.getI32(aa, Val.ARR_LEN);
						var abuf = n <= 16 ? Mem.stack(128) : LibC.malloc((n * 8 : I64));
						for (i in 0...n) Mem.setI64(abuf, i * 8, Heap.arrGet(aa, i));
						r = c != 0 ? callNewWithTarget(callee, abuf, n, recv) : callValue(callee, recv, abuf, n);
						if (n > 16) LibC.free(abuf);
					} else {
						r = c != 0 ? callNewWithTarget(callee, Ptr.nil(), 0, recv) : callValue(callee, recv, Ptr.nil(), 0);
					}
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.RET:
					return Mem.getI64(regs, a * 8);

				case IrOp.RET_UNDEF:
					return Val.UNDEF();

				case IrOp.CHECK_CTOR_RET:
					var v = Mem.getI64(regs, b * 8);
					if (Val.isObj(v) || Val.isArr(v) || Val.isFn(v)) {
						Mem.setI64(regs, a * 8, Val.FALSE());
					} else if (v == Val.UNDEF()) {
						Mem.setI64(regs, a * 8, Val.TRUE());
					} else {
						Rt.throwError("TypeError", "Derived constructors may only return object or undefined");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.CHECK_CTOR:
					if (getNewTarget() == Val.UNDEF()) {
						Rt.throwError("TypeError", "Class constructor " + p.name + " cannot be invoked without 'new'");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.INIT_CTOR:
					var parent = Mem.getI64(fn, Val.FN_PROTO);
					var r = callNewWithTarget(parent, rawArgs, rawArgc, getNewTarget());
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.REST_ARGS:
					var n = rawArgc > c ? rawArgc - c : 0;
					var arr = Heap.newArr(0, n, Val.ELEM_INT, Rt.arrProto);
					for (i in 0...n) Heap.arrPush(arr, Mem.getI64(rawArgs, (c + i) * 8));
					Mem.setI64(regs, a * 8, Val.ofArr(arr));

				case IrOp.GET_ARGUMENTS:
					var arr = Heap.newArr(0, rawArgc, Val.ELEM_INT, Rt.arrProto);
					for (i in 0...rawArgc) Heap.arrPush(arr, Mem.getI64(rawArgs, i * 8));
					Mem.setI64(regs, a * 8, Val.ofArr(arr));

				case IrOp.THIS_FUNC:
					Mem.setI64(regs, a * 8, Val.ofFn(fn));

				case IrOp.NEW_TARGET:
					Mem.setI64(regs, a * 8, getNewTarget());

				case IrOp.HOME_OBJECT:
					Mem.setI64(regs, a * 8, Mem.getI64(fn, Val.FN_HOME));

				case IrOp.SET_HOME_OBJ:
					var mfn = Mem.getI64(regs, b * 8);
					if (Val.isFn(mfn)) { var fp = Val.asPtr(mfn); var hv = Mem.getI64(regs, a * 8); Mem.setI64(fp, Val.FN_HOME, hv); Heap.writeBarrierVal(fp, hv); }

				case IrOp.GET_SUPER:
					var o = Mem.getI64(regs, b * 8);
					var sp = if (Val.isObj(o)) Mem.getI64(Val.asPtr(o), Val.OBJ_PROTO)
						else if (Val.isFn(o)) Rt.fnProtoOf(Val.asPtr(o))
						else if (Val.isArr(o)) Mem.getI64(Val.asPtr(o), Val.ARR_PROTO)
						else Val.NULL();
					Mem.setI64(regs, a * 8, sp == (0 : I64) ? Val.NULL() : sp);

				case IrOp.GET_SUPER_VAL:
					var pr = Mem.getI64(regs, b * 8);
					var kv = Mem.getI64(regs, c * 8);
					var r = Rt.getSuperVal(pr, kv, Mem.getI64(regs, a * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				// ---- Classes ----
				case IrOp.DEF_CLASS:
					var superVal = Mem.getI64(regs, a * 8);
					var ctorVal = Mem.getI64(regs, b * 8);
					var hasSuper = ((c >>> 16) & 1) != 0;
					var parentProto:I64;
					var ctorParent:I64;
					if (hasSuper) {
						if (superVal == Val.NULL()) {
							parentProto = Val.NULL();
							ctorParent = Rt.fnProto;
						} else if (Rt.isConstructor(superVal)) {
							// (ClassDefinitionEvaluation: its prototype property, an object or null)
							parentProto = Rt.getProp(superVal, Rt.sPrototype);
							ctorParent = superVal;
							if (!Rt.hasExc && !Val.isObj(parentProto) && !Val.isArr(parentProto) && !Val.isFn(parentProto) && parentProto != Val.NULL())
								Rt.throwError("TypeError", "Class extends value does not have valid prototype property");
							if (Rt.hasExc) {
								if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
								return Val.EXC();
							}
						} else {
							Rt.throwError("TypeError", "Class extends value is not a constructor or null");
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
					} else {
						parentProto = Rt.objProto;
						ctorParent = Rt.fnProto;
					}
					var protoObj = Heap.newObj(parentProto);
					Rt.objSetOwn(protoObj, Rt.sConstructor, ctorVal);
					var pv = Val.ofObj(protoObj);
					Rt.markNonEnum(pv, Rt.sConstructor);
					if (Val.isFn(ctorVal)) {
						var cf = Val.asPtr(ctorVal);
						Mem.setI64(cf, Val.FN_CTOR_PROTO, pv);
						Rt.setFnProtoReadOnly(cf);
						Mem.setI64(cf, Val.FN_PROTO, ctorParent);
						Heap.writeBarrier(cf);
					}
					Mem.setI64(regs, a * 8, ctorVal);
					Mem.setI64(regs, b * 8, pv);

				case IrOp.DEF_METHOD:
					var objVal = Mem.getI64(regs, a * 8);
					var fnVal = Mem.getI64(regs, b * 8);
					var ki = c & 0xFFFF;
					var flags = (c >>> 16) & 0xFF;
					var namePtr = Val.asPtr(Mem.getI64(consts, ki * 8));
					Rt.defineMethod(objVal, namePtr, fnVal, flags);

				case IrOp.DEF_METHOD_COMP:
					var objVal = Mem.getI64(regs, a * 8);
					var keyVal = Mem.getI64(regs, b * 8);
					var fnVal = Mem.getI64(regs, (c & 0xFFFF) * 8);
					var flags = (c >>> 16) & 0xFF;
					Rt.defineMethodComp(objVal, keyVal, fnVal, flags);
					if (Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.COPY_PROPS:
					var dst = Mem.getI64(regs, a * 8), src = Mem.getI64(regs, b * 8);
					if (Val.isObj(dst) && Val.isObj(src)) {
						var ks = Rt.getOwnKeysArr(src);
						var n = Mem.getI32(ks, Val.ARR_LEN);
						var kd = Mem.getPtr(ks, Val.ARR_DATA);
						for (i in 0...n) {
							var kp = Val.asPtr(Mem.getI64(kd, i * 8));
							var pv = Rt.getProp(src, kp);
							if (Rt.hasExc) {
								if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; break; }
								return Val.EXC();
							}
							Rt.objSetOwn(Val.asPtr(dst), kp, pv);
						}
						if (!Rt.hasExc) {
							var syms = Rt.getOwnSymsArr(src);
							var sn = Mem.getI32(syms, Val.ARR_LEN);
							var sd = Mem.getPtr(syms, Val.ARR_DATA);
							for (i in 0...sn) {
								var kp = Val.asPtr(Mem.getI64(sd, i * 8));
								if (!Rt.isNonEnum(Val.asPtr(src), kp)) {
									var pv = Rt.getProp(src, kp);
									if (Rt.hasExc) {
										if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; break; }
										return Val.EXC();
									}
									Rt.objSetOwn(Val.asPtr(dst), kp, pv);
								}
							}
						}
					}

				case IrOp.REGEXP:
					var r = RegExpRt.makeFromVals(Mem.getI64(regs, b * 8), Mem.getI64(regs, c * 8));
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				case IrOp.WITH_GET_VAR:
					var wo = Mem.getI64(regs, a * 8);
					var wk = Mem.getI64(regs, b * 8);
					if ((Val.isObj(wo) || Val.isArr(wo) || Val.isFn(wo)) && Rt.inOp(wk, wo)) {
						var r = Rt.getProp(wo, Val.asPtr(wk));
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, r);
						pc = c;
					}

				case IrOp.WITH_PUT_VAR:
					var wo = Mem.getI64(regs, a * 8);
					var wk = Mem.getI64(regs, b * 8);
					if ((Val.isObj(wo) || Val.isArr(wo) || Val.isFn(wo)) && Rt.inOp(wk, wo)) {
						// (a with statement's write: sloppy code only)
						Rt.writeOwner = -1;
						var r = Rt.setProp(wo, Val.asPtr(wk), Mem.getI64(regs, (a - 1) * 8));
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						pc = c;
					}

				case IrOp.WITH_DEL_VAR:
					var wo = Mem.getI64(regs, a * 8);
					var wk = Mem.getI64(regs, b * 8);
					if ((Val.isObj(wo) || Val.isArr(wo) || Val.isFn(wo)) && Rt.inOp(wk, wo)) {
						var r = Rt.delElem(wo, wk);
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, r);
						pc = c;
					}

				case IrOp.WITH_GET_REF:
					var wo = Mem.getI64(regs, a * 8);
					var wk = Mem.getI64(regs, b * 8);
					if ((Val.isObj(wo) || Val.isArr(wo) || Val.isFn(wo)) && Rt.inOp(wk, wo)) {
						var r = Rt.getProp(wo, Val.asPtr(wk));
						if (r == Val.EXC()) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, (a + 1) * 8, r);
						pc = c;
					}

				case IrOp.EVAL_CALL:
					var callee = Mem.getI64(regs, a * 8);
					var r:I64;
					if (c != 0) {
						var arrV = Mem.getI64(regs, (a + 1) * 8);
						if (callee == Rt.evalFnVal) {
							var srcV = Val.isArr(arrV) && Mem.getI32(Val.asPtr(arrV), Val.ARR_LEN) > 0 ? Heap.arrGet(Val.asPtr(arrV), 0) : Val.UNDEF();
							r = evalCode(srcV, false, true, p.isArrow ? Rt.globalThisVal : Mem.getI64(regs, p.thisReg * 8), p.strict);
						} else if (Val.isArr(arrV)) {
							var aa = Val.asPtr(arrV);
							var an = Mem.getI32(aa, Val.ARR_LEN);
							var abuf = an <= 16 ? Mem.stack(128) : LibC.malloc((an * 8 : I64));
							for (i in 0...an) Mem.setI64(abuf, i * 8, Heap.arrGet(aa, i));
							r = callValue(callee, Val.UNDEF(), abuf, an);
							if (an > 16) LibC.free(abuf);
						} else {
							r = callValue(callee, Val.UNDEF(), Ptr.nil(), 0);
						}
					} else if (callee == Rt.evalFnVal) {
						r = b > 0 ? evalCode(Mem.getI64(regs, (a + 1) * 8), false, true, p.isArrow ? Rt.globalThisVal : Mem.getI64(regs, p.thisReg * 8), p.strict) : Val.UNDEF();
					} else {
						r = callValue(callee, Val.UNDEF(), regs.add((a + 1) * 8), b);
					}
					if (r == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, r);

				// ---- Exceptions & Finally ----
				case IrOp.PUSH_CATCH:
					if (catchPcs == null) { catchPcs = []; catchRegs = []; }
					if (catchTop >= catchPcs.length) { catchPcs.push(c); catchRegs.push(a); }
					else { catchPcs[catchTop] = c; catchRegs[catchTop] = a; }
					catchTop++;

				case IrOp.POP_CATCH:
					if (catchTop > 0) catchTop--;

				case IrOp.THROW:
					var ev = Mem.getI64(regs, a * 8);
					if (catchTop > 0) {
						catchTop--;
						Mem.setI64(regs, catchRegs[catchTop] * 8, ev);
						pc = catchPcs[catchTop];
					} else {
						return Rt.throwExc(ev);
					}

				case IrOp.GOSUB:
					Mem.setI64(regs, a * 8, Val.ofInt(pc));
					pc = c;

				case IrOp.FIN_RET:
					pc = Val.asInt(Mem.getI64(regs, a * 8));

				// ---- Iteration ----
				case IrOp.FOR_IN_START:
					Mem.setI64(regs, a * 8, Rt.forInStart(Mem.getI64(regs, b * 8)));

				case IrOp.FOR_IN_NEXT:
					var k = Rt.forInNext(Mem.getI64(regs, c * 8));
					if (k == Val.HOLE()) {
						Mem.setI64(regs, a * 8, Val.UNDEF());
						Mem.setI64(regs, b * 8, Val.TRUE());
					} else {
						Mem.setI64(regs, a * 8, k);
						Mem.setI64(regs, b * 8, Val.FALSE());
					}

				case IrOp.FOR_OF_START:
					var src = Mem.getI64(regs, a * 8);
					var itVal = Rt.forOfStart(src);
					if (itVal == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, itVal);
					Mem.setI64(regs, b * 8, Val.UNDEF());
					Mem.setI64(regs, c * 8, Val.UNDEF());

				case IrOp.FOR_OF_NEXT:
					var itVal = Mem.getI64(regs, c * 8);
					var v = Rt.forOfNext(itVal);
					if (v == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					if (v == Val.HOLE()) {
						Mem.setI64(regs, a * 8, Val.UNDEF());
						Mem.setI64(regs, b * 8, Val.TRUE());
					} else {
						Mem.setI64(regs, a * 8, v);
						Mem.setI64(regs, b * 8, Val.FALSE());
					}

				case IrOp.ITER_CLOSE:
					var cr = Rt.iteratorClose(Mem.getI64(regs, a * 8));
					if (cr == Val.EXC()) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.INITIAL_YIELD:
					if (suspendState != null && !suspendState.isNull()) {
						saveSuspendState(suspendState, 0, pc, regs, p.numRegs, catchPcs, catchRegs, catchTop, 0, 0, Val.UNDEF());
						return Val.HOLE();
					}

				case IrOp.YIELD:
					if (suspendState != null && !suspendState.isNull()) {
						saveSuspendState(suspendState, 1, pc, regs, p.numRegs, catchPcs, catchRegs, catchTop, a, b, Mem.getI64(regs, a * 8));
						return Val.HOLE();
					}

				case IrOp.YIELD_STAR:
					if (suspendState != null && !suspendState.isNull()) {
						var innerRes = Mem.getI64(regs, a * 8);
						var yv = Rt.getProp(innerRes, Rt.sValue);
						if (yv == Val.EXC() || Rt.hasExc) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						saveSuspendState(suspendState, 4, pc, regs, p.numRegs, catchPcs, catchRegs, catchTop, a, b, yv);
						return Val.HOLE();
					}

				case IrOp.ASYNC_YIELD_STAR:
					// (an async generator's yield*: the inner result's value as it is, not awaited again)
					if (suspendState != null && !suspendState.isNull()) {
						saveSuspendState(suspendState, 4, pc, regs, p.numRegs, catchPcs, catchRegs, catchTop, a, b, Mem.getI64(regs, a * 8));
						return Val.HOLE();
					}

				case IrOp.FOR_AWAIT_START:
					if (!forAwaitStart(regs, a, b, c)) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.FOR_AWAIT_NEXT:
					var nf = Mem.getI64(regs, c * 8);
					var nr = Val.isFn(nf) ? callValue(nf, Mem.getI64(regs, b * 8), Ptr.nil(), 0) : Rt.throwError("TypeError", "Iterator .next is not a function");
					if (nr == Val.EXC() || Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, nr);

				case IrOp.AWAIT:
					if (suspendState != null && !suspendState.isNull()) {
						saveSuspendState(suspendState, 5, pc, regs, p.numRegs, catchPcs, catchRegs, catchTop, a, 0, Mem.getI64(regs, a * 8));
						return Val.HOLE();
					}

				case IrOp.ITER_NEXT:
					var iterSlot = Mem.getI64(regs, b * 8);
					var sentVal = Mem.getI64(regs, a * 8);
					var nr:I64;
					if (Val.isCell(iterSlot)) {
						var it = Val.asPtr(iterSlot);
						var nf = Mem.getI64(it, 8);
						if (Val.isFn(nf)) {
							var a1 = Mem.stack(8);
							Mem.setI64(a1, 0, sentVal);
							nr = callValue(nf, Mem.getI64(it, 0), a1, 1);
						} else {
							var v = Rt.builtinIterNext(it);
							nr = v == Val.HOLE() ? makeIterResult(Val.UNDEF(), true) : makeIterResult(v, false);
						}
					} else {
						var nf = Mem.getI64(regs, c * 8);
						var a1 = Mem.stack(8);
						Mem.setI64(a1, 0, sentVal);
						nr = callValue(nf, iterSlot, a1, 1);
					}
					if (nr == Val.EXC() || Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, nr);

				case IrOp.ITER_CHECK_OBJ:
					var rv = Mem.getI64(regs, a * 8);
					if (!Val.isObj(rv) && !Val.isArr(rv) && !Val.isFn(rv)) {
						Rt.throwError("TypeError", "Iterator result is not an object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case IrOp.ITER_CALL:
					var flags = (c >>> 16) & 0xFF;
					var outReg = c & 0xFFFF;
					var iterSlot = Mem.getI64(regs, b * 8);
					var iterObj = Val.isCell(iterSlot) ? Mem.getI64(Val.asPtr(iterSlot), 0) : iterSlot;
					var mName = (flags & 1) != 0 ? Heap.internHx("throw") : Rt.sReturn;
					var method = Val.isObj(iterObj) ? Rt.getProp(iterObj, mName) : Val.UNDEF();
					if (Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					if (method == Val.UNDEF() || method == Val.NULL()) {
						Mem.setI64(regs, outReg * 8, Val.TRUE());
					} else {
						var cr:I64;
						if ((flags & 2) != 0) {
							cr = callValue(method, iterObj, Ptr.nil(), 0);
						} else {
							var a1 = Mem.stack(8);
							Mem.setI64(a1, 0, Mem.getI64(regs, a * 8));
							cr = callValue(method, iterObj, a1, 1);
						}
						if (cr == Val.EXC() || Rt.hasExc) {
							if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
							return Val.EXC();
						}
						Mem.setI64(regs, a * 8, cr);
						Mem.setI64(regs, outReg * 8, Val.FALSE());
					}

				case IrOp.ITER_VAL_DONE:
					var res = Mem.getI64(regs, a * 8);
					if (!Val.isObj(res) && !Val.isArr(res) && !Val.isFn(res)) {
						Rt.throwError("TypeError", "Iterator result is not an object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					var done = Rt.truthy(Rt.getProp(res, Rt.sDone));
					if (Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					var val = done ? Val.UNDEF() : Rt.getProp(res, Rt.sValue);
					if (Rt.hasExc) {
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, val);
					if (done) Mem.setI64(regs, c * 8, Val.UNDEF());
					Mem.setI64(regs, b * 8, Val.ofBool(done));

				case IrOp.PRIV_SYM:
					var desc = Val.asPtr(Mem.getI64(consts, c * 8));
					Mem.setI64(regs, a * 8, Val.ofSym(Heap.newSym(desc, Ptr.nil(), true)));

				case IrOp.PRIV_DEF:
					var ov = Mem.getI64(regs, a * 8), kv = Mem.getI64(regs, b * 8), vv = Mem.getI64(regs, c * 8);
					if (!Val.isObj(ov) && !Val.isArr(ov) && !Val.isFn(ov)) {
						Rt.throwError("TypeError", "Cannot define private field on non-object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					var kp = Val.asPtr(kv);
					var o = Val.isObj(ov) ? Val.asPtr(ov) : (Val.isFn(ov) ? Rt.fnEnsureProps(Val.asPtr(ov)) : Mem.getPtr(Val.asPtr(ov), Val.ARR_PROPS));
					if (o.isNull() && Val.isArr(ov)) {
						o = Heap.newObj(Val.NULL());
						Mem.setPtr(Val.asPtr(ov), Val.ARR_PROPS, o);
						Heap.writeBarrier(Val.asPtr(ov));
					}
					if (Rt.objGetOwn(o, kp) != Val.HOLE()) {
						Rt.throwError("TypeError", "Cannot initialize private field twice on the same object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Rt.objSetOwn(o, kp, vv);

				case IrOp.PRIV_GET:
					var ov = Mem.getI64(regs, b * 8), kv = Mem.getI64(regs, c * 8);
					var o = Val.isObj(ov) ? Val.asPtr(ov) : (Val.isFn(ov) ? Mem.getPtr(Val.asPtr(ov), Val.FN_PROPS) : (Val.isArr(ov) ? Mem.getPtr(Val.asPtr(ov), Val.ARR_PROPS) : Ptr.nil()));
					var res = !o.isNull() && Val.isSym(kv) ? Rt.objGetOwn(o, Val.asPtr(kv)) : Val.HOLE();
					if (res == Val.HOLE()) {
						Rt.throwError("TypeError", "Cannot read private member from an object whose class did not declare it");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Mem.setI64(regs, a * 8, res);

				case IrOp.PRIV_PUT:
					var ov = Mem.getI64(regs, a * 8), vv = Mem.getI64(regs, b * 8), kv = Mem.getI64(regs, c * 8);
					var o = Val.isObj(ov) ? Val.asPtr(ov) : (Val.isFn(ov) ? Mem.getPtr(Val.asPtr(ov), Val.FN_PROPS) : (Val.isArr(ov) ? Mem.getPtr(Val.asPtr(ov), Val.ARR_PROPS) : Ptr.nil()));
					if (o.isNull() || !Val.isSym(kv) || Rt.objGetOwn(o, Val.asPtr(kv)) == Val.HOLE()) {
						Rt.throwError("TypeError", "Cannot write private member to an object whose class did not declare it");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					Rt.objSetOwn(o, Val.asPtr(kv), vv);

				case IrOp.PRIV_IN:
					var ov = Mem.getI64(regs, b * 8), kv = Mem.getI64(regs, c * 8);
					if (!Val.isObj(ov) && !Val.isArr(ov) && !Val.isFn(ov)) {
						Rt.throwError("TypeError", "Cannot use 'in' operator to search for a private member in non-object");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}
					// (a private method's name holds the method: what it has is its class's brand)
					var o = Rt.privHolder(ov);
					var ks = Val.isSym(kv) ? Val.asPtr(kv) : Val.isFn(kv) ? Rt.brandSymFor(Mem.getI64(Val.asPtr(kv), Val.FN_HOME), false) : Ptr.nil();
					var has = !o.isNull() && !ks.isNull() && Rt.objGetOwn(o, ks) != Val.HOLE();
					Mem.setI64(regs, a * 8, Val.ofBool(has));

				case IrOp.ADD_BRAND:
					var ov = Mem.getI64(regs, a * 8), bv = Mem.getI64(regs, b * 8);
					var sym = Val.isSym(bv) ? Val.asPtr(bv) : Rt.brandSymFor(bv, true);
					if (!sym.isNull() && (Val.isObj(ov) || Val.isFn(ov) || Val.isArr(ov))) Rt.objSetOwn(Rt.objBackingPtr(ov), sym, Val.TRUE());

				case IrOp.CHECK_BRAND:
					var ov = Mem.getI64(regs, a * 8), bv = Mem.getI64(regs, b * 8);
					var sym = if (Val.isSym(bv)) Val.asPtr(bv)
						else if (Val.isFn(bv)) Rt.brandSymFor(Mem.getI64(Val.asPtr(bv), Val.FN_HOME), false)
						else Rt.brandSymFor(bv, false);
					var holder = Rt.privHolder(ov);
					if (holder.isNull() || sym.isNull() || Rt.objGetOwn(holder, sym) == Val.HOLE()) {
						Rt.throwError("TypeError", "Receiver must be an instance of the class that declares the private member");
						if (catchTop > 0) { catchTop--; Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal); Rt.hasExc = false; pc = catchPcs[catchTop]; continue; }
						return Val.EXC();
					}

				case _:
					return Rt.throwError("Error", "Unhandled IR op " + op);
			}
			if (Rt.hasExc) {
				if (catchTop > 0) {
					catchTop--;
					Mem.setI64(regs, catchRegs[catchTop] * 8, Rt.excVal);
					Rt.hasExc = false;
					pc = catchPcs[catchTop];
					continue;
				}
				return Val.EXC();
			}
		}
	}
}
