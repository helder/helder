package helder.js;

import helder.js.Val;
import helder.js.jit.JitA64;
import helder.js.eval.Def.Code;
import helder.js.eval.Def.ClosureVar;
import helder.js.eval.Def.GlobalDecl;
import helder.js.eval.Def.Special;
import helder.js.eval.Op;
import helder.js.eval.Resolve;
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Register Bytecode opcodes (8 bytes/ins: word0 = op | (a<<8) | (b<<20), word1 = c)
class IrOp {
	public static inline var NOP            = 0;
	public static inline var MOV            = 1;
	public static inline var LOAD_K         = 2;
	public static inline var LOAD_INT       = 3;
	public static inline var LOAD_SPEC      = 4;
	public static inline var LOAD_THIS      = 5;

	public static inline var ADD            = 6;
	public static inline var SUB            = 7;
	public static inline var MUL            = 8;
	public static inline var DIV            = 9;
	public static inline var MOD            = 10;
	public static inline var POW            = 11;
	public static inline var BAND           = 12;
	public static inline var BOR            = 13;
	public static inline var BXOR           = 14;
	public static inline var SHL            = 15;
	public static inline var SAR            = 16;
	public static inline var SHR            = 17;
	public static inline var NEG            = 18;
	public static inline var POS            = 19;
	public static inline var BNOT           = 20;
	public static inline var LNOT           = 21;
	public static inline var TYPEOF         = 22;
	public static inline var INC            = 23;
	public static inline var DEC            = 24;
	public static inline var ADD_INT        = 25;
	public static inline var ADD_K          = 26;
	public static inline var SUB_K          = 27;
	public static inline var MUL_K          = 28;

	public static inline var LT             = 29;
	public static inline var LTE            = 30;
	public static inline var GT             = 31;
	public static inline var GTE            = 32;
	public static inline var EQ             = 33;
	public static inline var NEQ            = 34;
	public static inline var SEQ            = 35;
	public static inline var SNEQ           = 36;
	public static inline var IN_OP          = 37;
	public static inline var INSTANCEOF     = 38;
	public static inline var IS_NULLISH     = 39;
	public static inline var IS_UNDEF       = 40;
	public static inline var IS_NULL        = 41;

	public static inline var JMP            = 42;
	public static inline var JMP_T          = 43;
	public static inline var JMP_F          = 44;
	public static inline var LT_JMP         = 45;
	public static inline var LTE_JMP        = 46;
	public static inline var GT_JMP         = 47;
	public static inline var GTE_JMP        = 48;
	public static inline var SEQ_JMP        = 49;
	public static inline var SNEQ_JMP       = 50;
	public static inline var NLT_JMP        = 51; // !(a < b)  (>= or NaN)
	public static inline var NLTE_JMP       = 52; // !(a <= b) (> or NaN)
	public static inline var NGT_JMP        = 53; // !(a > b)  (<= or NaN)
	public static inline var NGTE_JMP       = 54; // !(a >= b) (< or NaN)
	public static inline var LT_K_JMP       = 55;
	public static inline var LTE_K_JMP      = 56;
	public static inline var GT_K_JMP       = 57;
	public static inline var GTE_K_JMP      = 58;
	public static inline var SEQ_K_JMP      = 59;
	public static inline var SNEQ_K_JMP     = 60;
	public static inline var NLT_K_JMP      = 61; // !(a < K)  (>= or NaN)
	public static inline var NLTE_K_JMP     = 62; // !(a <= K) (> or NaN)
	public static inline var NGT_K_JMP      = 63; // !(a > K)  (<= or NaN)
	public static inline var NGTE_K_JMP     = 64; // !(a >= K) (< or NaN)
	public static inline var SWITCH_INT     = 65;
	public static inline var LOOP           = 66;

	public static inline var NEW_OBJ        = 67;
	public static inline var NEW_ARR        = 68;
	public static inline var GET_PROP       = 69;
	public static inline var SET_PROP       = 70;
	public static inline var DEF_PROP       = 71;
	public static inline var GET_LEN        = 72;
	public static inline var GET_ELEM       = 73;
	public static inline var SET_ELEM       = 74;
	public static inline var DEL_ELEM       = 75;
	public static inline var SET_PROTO      = 76;
	public static inline var TO_OBJ         = 77;
	public static inline var TO_STR         = 78;
	public static inline var TO_NUM         = 79;

	public static inline var GET_GLOB       = 80;
	public static inline var GET_GLOB_UNDEF = 81;
	public static inline var SET_GLOB       = 82;
	public static inline var NEW_CELL       = 83;
	public static inline var NEW_CELL_UNINIT = 84;
	public static inline var CLOSE_LOC      = 85;
	public static inline var GET_CELL       = 86;
	public static inline var SET_CELL       = 87;
	public static inline var GET_UPVAL      = 88;
	public static inline var SET_UPVAL      = 89;
	public static inline var INC_UPVAL      = 90;
	public static inline var CLOSURE        = 91;
	public static inline var GLOBAL_DECL    = 92;

	public static inline var CALL           = 93;
	public static inline var CALL_METHOD    = 94;
	public static inline var CALL_NEW       = 95;
	public static inline var RET            = 96;
	public static inline var RET_UNDEF      = 97;
	public static inline var DEF_CLASS      = 98;
	public static inline var DEF_METHOD     = 99;
	public static inline var CHECK_CTOR_RET = 100;
	public static inline var REST_ARGS      = 101;
	public static inline var GET_ARGUMENTS  = 102;
	public static inline var APPLY_CALL     = 103;
	public static inline var APPEND_ARR     = 104;

	public static inline var THROW          = 105;
	public static inline var PUSH_CATCH     = 106;
	public static inline var POP_CATCH      = 107;
	public static inline var FOR_IN_START   = 108;
	public static inline var FOR_IN_NEXT    = 109;
	public static inline var FOR_OF_START   = 110;
	public static inline var FOR_OF_NEXT    = 111;
	public static inline var GOSUB          = 112;
	public static inline var FIN_RET        = 113;
	public static inline var DEF_ARR_EL     = 114;
	public static inline var COPY_PROPS     = 115;
	public static inline var REGEXP         = 116;
	public static inline var THIS_FUNC      = 117;
	public static inline var NEW_TARGET     = 118;
	public static inline var GET_SUPER      = 119;
	public static inline var CALL_SUPER     = 120;
	public static inline var GET_ELEM_PROP  = 121; // r[a] = r[b][r[c]] (without IC, or fallback)
	public static inline var SET_NAME       = 122;
	public static inline var DEF_METHOD_COMP = 123;
	public static inline var ADD_I32        = 124; // (a + b) | 0
	public static inline var SUB_I32        = 125; // (a - b) | 0
	public static inline var DIV_I32        = 126; // (a / b) | 0
	public static inline var POST_INC       = 127; // a = toNum(b); b = a + 1
	public static inline var POST_DEC       = 128; // a = toNum(b); b = a - 1
	public static inline var CHECK_CTOR     = 129; // throw TypeError if called without new
	public static inline var INIT_CTOR      = 130; // a = construct(super, rawArgs, newTarget)
	public static inline var SET_HOME_OBJ   = 131; // fn(b).homeObj = a
	public static inline var HOME_OBJECT    = 132; // a = current fn.homeObj
	public static inline var GET_SUPER_VAL  = 133; // a = getKey(b=proto, c=key, recv=a)
	public static inline var WITH_GET_VAR   = 137; // if (has(r[a], r[b])) { r[a] = get(r[a], r[b]); goto c; }
	public static inline var WITH_PUT_VAR   = 138; // if (has(r[a], r[b])) { set(r[a], r[b], r[a-1]); goto c; }
	public static inline var WITH_DEL_VAR   = 139; // if (has(r[a], r[b])) { r[a] = del(r[a], r[b]); goto c; }
	public static inline var WITH_GET_REF   = 140; // if (has(r[a], r[b])) { r[a+1] = get(r[a], r[b]); goto c; }
	public static inline var EVAL_CALL      = 141; // r[a] = eval_or_call(r[a], args=r[a+1..a+b])
	public static inline var ITER_CLOSE     = 142; // iterator_close(r[a])
	public static inline var INITIAL_YIELD  = 143; // suspend generator at start
	public static inline var YIELD          = 144; // yield r[a]; on resume r[a]=sent, r[b]=isReturnBool
	public static inline var YIELD_STAR     = 145; // yield* r[a].value; on resume r[a]=sent, r[b]=modeInt(0/1/2)
	public static inline var AWAIT          = 146; // await r[a]; on resume r[a]=resolvedVal
	public static inline var ITER_NEXT      = 147; // r[a] = call(r[c], r[b], r[a])
	public static inline var ITER_CHECK_OBJ = 148; // throw TypeError if !isObj(r[a])
	public static inline var ITER_CALL      = 149; // iter=r[b], val=r[a], outBool=r[c&0xFFFF], flags=c>>>16
	public static inline var ITER_VAL_DONE  = 150; // res=r[a]->val, done=r[b], iter=r[c]
	public static inline var PRIV_SYM       = 151; // r[a] = new private Symbol(consts[c])
	public static inline var PRIV_DEF       = 152; // obj=r[a], key=r[b], val=r[c]
	public static inline var PRIV_GET       = 153; // r[a] = obj(r[b]).priv(r[c])
	public static inline var PRIV_PUT       = 154; // obj=r[a], val=r[b], key=r[c]
	public static inline var PRIV_IN        = 155; // r[a] = priv(r[c]) in obj(r[b])
	public static inline var ADD_BRAND      = 156; // addBrand(obj=r[a], brand=r[b])
	public static inline var CHECK_BRAND    = 157; // checkBrand(obj=r[a], brand=r[b])
	public static inline var FOR_AWAIT_START = 158; // r[a] = GetIterator(r[a], async), r[b] = its next, r[c] = undefined
	public static inline var FOR_AWAIT_NEXT = 159;  // r[a] = call next=r[c] on iterator r[b] (the result, to await)
	public static inline var ASYNC_YIELD_STAR = 160; // an async generator's yield* of the inner value r[a]; resumed: r[a] value, r[b] mode

	public static function isJumpOp(op:Int):Bool {
		return (op >= JMP && op <= NGTE_K_JMP) || (op >= WITH_GET_VAR && op <= WITH_GET_REF);
	}
}

class SwitchTable {
	public var minVal:Int;
	public var maxVal:Int;
	public var defaultPc:Int;
	public var targets:Array<Int>; // length = maxVal - minVal + 1, IR pc for each case
	public function new(minVal:Int, maxVal:Int, defaultPc:Int, targets:Array<Int>) {
		this.minVal = minVal;
		this.maxVal = maxVal;
		this.defaultPc = defaultPc;
		this.targets = targets;
	}
}

class GlobalInitEntry {
	public var slot:Int;
	public var kind:Int; // 0=var, 1=func, 2=let, 3=const
	public var childProtoId:Int; // >=0 for func
	public function new(slot:Int, kind:Int, childProtoId:Int) {
		this.slot = slot;
		this.kind = kind;
		this.childProtoId = childProtoId;
	}
}

@:hxmc.unsafe(gc)
class Proto {
	public var id:Int;
	public var name:String;
	public var argCount:Int;
	public var localCount:Int;
	public var thisReg:Int;
	public var numRegs:Int;
	public var strict:Bool;
	public var isClassCtor:Bool;
	public var isArrow:Bool;
	public var hasCatch:Bool = false;
	public var isScript:Bool = false;
	public var isEvalCode:Bool = false; // eval's code: its declarations EvalDeclarationInstantiation's (Vm.globalDecl)
	public var needsNewTarget:Bool = false;
	public var hasCheckCtor:Bool = false;
	public var isDerivedCtor:Bool = false;
	public var funcKind:Int = 0; // 0=normal, 1=generator, 2=async, 3=async_generator
	// its closures' [[Construct]] (ECMA-262 10.2.5 MakeConstructor: plain functions and classes), and the
	// prototype property they are made with (made when first used: Rt.fnGetCtorProto)
	public var isCtor:Bool = false;
	public var protoKind:Int = 0; // Ir.PROTO_*
	public var hasPriv:Bool = false;
	public var ctorInlineN:Int = 4;
	public var ctorRoots:Int = 0; // prototypes this code has had as a constructor (a root shape each): see Heap.rootOwner
	public var ctorRecreated = false; // it had a new one after code was optimized: see Heap.recreatedShape

	// Flat off-heap instruction buffer: 8 bytes/ins (word0, word1)
	public var ins:Ptr;
	public var insLen:Int;

	// Off-heap FnMeta* + tables
	public var meta:Ptr;
	public var consts:Ptr;
	public var constsLen:Int;
	public var constsOld:Bool = false;
	public var propIcs:Ptr;
	public var propIcLen:Int;
	public var callIcs:Ptr;
	public var callIcLen:Int;
	public var elemIcs:Ptr;
	public var elemIcLen:Int;

	// Haxe-side metadata for closures, switch tables, global decls, JIT/OSR
	public var closureVars:Array<ClosureVar>;
	public var childProtoIds:Map<Int, Int> = null;
	public var switches:Array<SwitchTable> = [];
	public var globalDecls:Array<Array<GlobalInitEntry>> = [];
	public var loopHeaders:Array<Bool> = [];
	public var osrEntries:Map<Int, Ptr> = new Map(); // loopPc -> native OSR entry Ptr
	// Tier-2 on-stack-replacement bodies by loop-header pc (Tier-1 code enters one from a loop that ran
	// long in one call), dropped when the function deopts; and failed compiles of one (stop at 2)
	public var ssaOsrEntries:Map<Int, Ptr> = null;
	public var ssaOsrFails:Int = 0;
	public var jitCodeBytes:Int = 0;
	public var recompileCount:Int = 0;
	public var tierUpTries:Int = 0;
	public var icChecksum:Int = 0;
	public var sawDbl:Array<Bool> = null;
	public var deoptedPcs:Array<Int> = null;
	public var deoptCount:Int = 0;
	public var tier1Entry:Ptr = Ptr.nil();
	// The Tier-2 code last emitted for this function and its fast entry (nil if it has none)
	public var t2Code:Ptr = Ptr.nil();
	public var t2Fast:Ptr = Ptr.nil();
	public var isTier2:Bool = false;
	public var forwardInitKey:Ptr = Ptr.nil();
	public var virtualArgs:Bool = false;
	public var vaBaseReg:Int = 0;
	public var vaLenReg:Int = 0;
	public var vaArgVregs:Array<Int> = null;
	public var icDirty:Bool = false;
	public var icDirtyHits:Int = 0;
	public var icReoptCount:Int = 0;
	public var inlinedInto:Array<Int> = null;
	// Tier-2 per-pc register bitsets, computed once from the (immutable) bytecode: live-in registers, and
	// registers whose zero sign can still be observed ([] when unknown). See SsaBuilder.liveIn/zeroSignObs.
	public var ssaLiveIn:Array<Int> = null;
	public var ssaZeroObs:Array<Int> = null;
	// The try handlers active at each pc (SsaBuilder.catchStacks): null where none, else
	// [handlerPc, catchReg, ...] innermost last. ssaCatchState: 0 not computed, 1 done, -1 unsupported.
	public var ssaCatch:Array<Array<Int>> = null;
	public var ssaCatchState:Int = 0;

	public function addInlinedInto(callerPid:Int) {
		if (callerPid == id) return;
		if (inlinedInto == null) inlinedInto = [callerPid];
		else if (inlinedInto.length < 8 && inlinedInto.indexOf(callerPid) < 0) inlinedInto.push(callerPid);
	}

	public function markDbl(pc:Int) {
		if (sawDbl == null) {
			sawDbl = new Array<Bool>();
			sawDbl.resize(insLen);
			for (i in 0...insLen) sawDbl[i] = false;
		}
		if (pc >= 0 && pc < sawDbl.length) sawDbl[pc] = true;
	}

	public function hasSawDbl(pc:Int):Bool {
		return sawDbl != null && pc >= 0 && pc < sawDbl.length && sawDbl[pc];
	}

	public function markDeoptPc(pc:Int) {
		if (deoptedPcs == null) {
			deoptedPcs = new Array<Int>();
			deoptedPcs.resize(insLen);
			for (i in 0...insLen) deoptedPcs[i] = 0;
		}
		if (pc >= 0 && pc < deoptedPcs.length) deoptedPcs[pc]++;
	}

	public function hasDeoptedPc(pc:Int):Bool {
		return deoptedPcs != null && pc >= 0 && pc < deoptedPcs.length && deoptedPcs[pc] >= 2;
	}

	public function hasDeoptedPc1(pc:Int):Bool {
		return deoptedPcs != null && pc >= 0 && pc < deoptedPcs.length && deoptedPcs[pc] >= 1;
	}

	public function new(id:Int, name:String) {
		this.id = id;
		this.name = name;
	}
}

@:hxmc.unsafe(gc)
class Ir {
	public static var protos:Array<Proto> = [];
	public static var globalNames:Array<String> = [];
	public static var globalDeclared:Array<Int> = []; // -1=undeclared, 0=var, 1=func, 2=let, 3=const
	public static var globalNameMap:Map<String, Int> = new Map();
	public static var globalStrs:Array<Ptr> = []; // each slot's name, interned (Val.STR_GLOBAL: slot + 1); roots
	// what reading or writing the slot as a binding must do beyond the slot (Rt.globalObj's attributes):
	// GLOB_ACCESSOR (the property is an accessor: the slot is HOLE), GLOB_READONLY; 0 for a plain data property.
	// GLOB_ACCESSOR and GLOB_READONLY are kept in the high nibble of the global's write-state byte (below), so
	// that compiled code tests them and the write state with one compare: a store is plain only where the byte
	// is GLOB_MANY. The other bits are in globalAttrs.
	public static var globalSpecial(default, never):GlobalSpecial = new GlobalSpecial();
	public static var globalAttrs:Array<Int> = []; // each global's GLOB_HIDDEN | GLOB_PERMANENT
	// a function's prototype property as its code makes it (Proto.protoKind)
	public static inline var PROTO_NONE = 0;            // none: arrows, methods, accessors, async functions
	public static inline var PROTO_ORDINARY = 1;        // a new object whose constructor is the function
	public static inline var PROTO_GENERATOR = 2;       // a new object inheriting %GeneratorPrototype%
	public static inline var PROTO_ASYNC_GENERATOR = 3; // a new object inheriting %AsyncGeneratorPrototype%
	public static inline var PROTO_CLASS = 4;           // the class's, made by its definition (DEF_CLASS)

	public static inline var GLOB_ACCESSOR = Val.A_ACCESSOR; // (the same bits as an object property's attributes)
	public static inline var GLOB_READONLY = Val.A_READONLY;
	// (not a binding's concern, the rest of a data property's attributes, kept here rather than in Rt's side
	// tables: not enumerable; not configurable)
	public static inline var GLOB_HIDDEN = Val.A_HIDDEN;
	public static inline var GLOB_PERMANENT = Val.A_PERMANENT;
	public static var globals:Ptr = Ptr.nil(); // Val[globalCap], preceded by one write-state byte per global
	public static var globalCap:Int = 0;

	// Below the value array: the globals epoch (I32 at globals[-8]) and one write-state byte per global
	// (globals[-9 - id]): GLOB_UNWRITTEN, GLOB_ONCE, GLOB_MANY (sticky), or GLOB_ASSUMED: written once and
	// folded to its value by optimized code, which checks the epoch is unchanged (SsaOp.GUARD_GLOB_EPOCH).
	// Every write steps the state (noteGlobalWrite; code the JIT tiers compile does the same inline), and a
	// write to an assumed global bumps the epoch first.
	public static inline var GLOB_UNWRITTEN = 0;
	public static inline var GLOB_ONCE = 1;
	public static inline var GLOB_MANY = 2;
	public static inline var GLOB_ASSUMED = 3;
	public static inline var GLOB_EPOCH_OFF = -8;
	// The shapes epoch (I32 at globals[-4]): bumped when an object leaves a shape that optimized code assumed
	// no object ever leaves (Heap.assumeShapeStable); checked by GUARD_GLOB_EPOCH with imm2 1. Just above the
	// globals epoch: the backends check both with one 64-bit compare at GLOB_EPOCH_OFF.
	public static inline var SHAPE_EPOCH_OFF = -4;
	public static inline var GLOB_STATE_OFF = -9; // + -id

	public static inline function globalState(id:Int):Int {
		return Mem.getU8(globals, GLOB_STATE_OFF - id) & 15;
	}

	public static inline function globalEpoch():Int {
		return Mem.getI32(globals, GLOB_EPOCH_OFF);
	}

	public static inline function shapeEpoch():Int {
		return Mem.getI32(globals, SHAPE_EPOCH_OFF);
	}

	public static inline function bumpShapeEpoch() {
		Mem.setI32(globals, SHAPE_EPOCH_OFF, Mem.getI32(globals, SHAPE_EPOCH_OFF) + 1);
	}

	// Optimized code being compiled folds global `id` (in GLOB_ONCE or GLOB_ASSUMED) to its current value.
	public static inline function assumeGlobal(id:Int) {
		Mem.setI8(globals, GLOB_STATE_OFF - id, (Mem.getU8(globals, GLOB_STATE_OFF - id) & 0xF0) | GLOB_ASSUMED);
	}

	// Every proto epoch bump bumps the globals epoch too, so optimized code checks the globals epoch alone
	// for both kinds of assumption (SsaOpt.run turns its proto epoch guards into globals epoch guards).
	public static function bumpGlobalEpoch() {
		if (!globals.isNull()) Mem.setI32(globals, GLOB_EPOCH_OFF, Mem.getI32(globals, GLOB_EPOCH_OFF) + 1);
	}

	public static inline function noteGlobalWrite(id:Int) {
		var b = Mem.getU8(globals, GLOB_STATE_OFF - id), st = b & 15;
		if (st == GLOB_ASSUMED) Mem.setI32(globals, GLOB_EPOCH_OFF, Mem.getI32(globals, GLOB_EPOCH_OFF) + 1);
		if (st != GLOB_MANY) Mem.setI8(globals, GLOB_STATE_OFF - id, (b & 0xF0) | (st == GLOB_UNWRITTEN ? GLOB_ONCE : GLOB_MANY));
	}

	static function allocGlobals(cap:Int):Ptr {
		var block = LibC.malloc(((8 + cap + cap * 8) : I64));
		var g = block.add(8 + cap);
		Mem.setI32(g, GLOB_EPOCH_OFF, 1);
		Mem.setI32(g, SHAPE_EPOCH_OFF, 1);
		for (i in 0...cap) {
			Mem.setI8(g, GLOB_STATE_OFF - i, GLOB_UNWRITTEN);
			Mem.setI64(g, i * 8, Val.HOLE());
		}
		return g;
	}

	public static function initGlobals() {
		protos = [];
		globalNames = [];
		globalDeclared = [];
		globalNameMap = new Map();
		globalStrs = [];
		globalAttrs = [];
		globalCap = 4096;
		globals = allocGlobals(globalCap);
	}

	public static function internGlobal(name:String):Int {
		var idx = globalNameMap.get(name);
		if (idx != null) return idx;
		var id = globalNames.length;
		if (id >= globalCap) {
			var ncap = globalCap * 2;
			var ng = allocGlobals(ncap);
			Mem.setI32(ng, GLOB_EPOCH_OFF, Mem.getI32(globals, GLOB_EPOCH_OFF));
			Mem.setI32(ng, SHAPE_EPOCH_OFF, Mem.getI32(globals, SHAPE_EPOCH_OFF));
			for (i in 0...globalCap) {
				Mem.setI8(ng, GLOB_STATE_OFF - i, Mem.getU8(globals, GLOB_STATE_OFF - i));
				Mem.setI64(ng, i * 8, Mem.getI64(globals, i * 8));
			}
			LibC.free(globals.add(-8 - globalCap));
			globals = ng;
			globalCap = ncap;
			if (!JitA64.helpersTable.isNull()) {
				Mem.setPtr(JitA64.helpersTable, JitA64.H_CONST_GLOBALS * 8, globals);
			}
		}
		globalNames.push(name);
		globalDeclared.push(-1);
		var str = Heap.internHx(name);
		Mem.setI32(str, Val.STR_GLOBAL, id + 1);
		globalStrs.push(str);
		globalAttrs.push(0);
		globalNameMap.set(name, id);
		return id;
	}

	public static inline function setGlobal(name:String, val:I64):Int {
		var id = internGlobal(name);
		noteGlobalWrite(id);
		Mem.setI64(globals, id * 8, val);
		return id;
	}

	public static inline function getGlobalSlot(id:Int):I64 {
		return Mem.getI64(globals, id * 8);
	}

	public static inline function setGlobalSlot(id:Int, val:I64) {
		noteGlobalWrite(id);
		Mem.setI64(globals, id * 8, val);
	}

	public static inline function getWord0(ins:Ptr, pc:Int):Int return Mem.getI32(ins, pc * 8);
	public static inline function getWord1(ins:Ptr, pc:Int):Int return Mem.getI32(ins, pc * 8 + 4);
	public static inline function opOf(w0:Int):Int return w0 & 0xFF;
	public static inline function aOf(w0:Int):Int return (w0 >>> 8) & 0xFFF;
	public static inline function bOf(w0:Int):Int return (w0 >>> 20) & 0xFFF;

	// Compile a helder.js.eval.Code (and all nested child functions) into Proto IR
	// the closure just made, which a set_name or a define_method that follows names (its proto id, -1: none)
	static var namedClosure = -1;

	// a function's code given the name SetFunctionName gives it (prefix "get "/"set " for accessors), where its
	// own is empty: the name its functions report (Rt.fnVirtualName)
	static function nameClosure(pid:Int, name:String, prefix:String) {
		if (pid < 0 || pid >= protos.length) return;
		var p = protos[pid];
		if (p.name == "<anon>" || p.name == "" || prefix != "" && p.name == name) p.name = prefix + name;
	}

	public static function compile(c:Code, isScript:Bool = false):Proto {
		Resolve.ensureCompiled(c);
		var pid = protos.length;
		var p = new Proto(pid, c.name != null && c.name != "" ? c.name : (isScript ? "<script>" : "<anon>"));
		protos.push(p);
		p.argCount = c.argCount;
		p.localCount = c.localCount;
		p.thisReg = c.localCount;
		p.strict = c.strict;
		p.funcKind = c.funcKind;
		p.isClassCtor = c.isClassConstructor;
		p.isArrow = c.isArrow;
		p.isCtor = c.isConstructor || c.isClassConstructor;
		p.protoKind = c.isClassConstructor ? PROTO_CLASS : c.funcKind == 1 ? PROTO_GENERATOR : c.funcKind == 3 ? PROTO_ASYNC_GENERATOR
			: c.hasPrototype ? PROTO_ORDINARY : PROTO_NONE;
		p.isScript = isScript;
		p.closureVars = c.closureVars != null ? c.closureVars : [];

		// Pre-compile child Code objects in c.consts
		var childProtoIds = new Map<Int, Int>();
		if (c.consts != null) {
			for (i in 0...c.consts.length) {
				var k:Dynamic = c.consts[i];
				if (Std.isOfType(k, Code)) {
					var cp = compile(cast k, false);
					childProtoIds.set(i, cp.id);
				}
			}
		}
		p.childProtoIds = childProtoIds;

		var qcode = c.code;
		var qlen = qcode.length;

		// Pass 1: compute static stack depth at every reachable QuickJS pc
		var depth = new Array<Int>();
		depth.resize(qlen + 1);
		for (i in 0...qlen + 1) depth[i] = -1;

		// Track catch mark stack slots at each QuickJS pc
		var catchAt = new Array<Array<Int>>();
		catchAt.resize(qlen + 1);
		var work:Array<Int> = [0];
		depth[0] = 0;
		catchAt[0] = [];
		var maxSp = 0;

		function enqueue(tpc:Int, d:Int, cm:Array<Int>) {
			if (tpc >= 0 && tpc <= qlen && depth[tpc] < 0) {
				var dd = d < 0 ? 0 : d;
				depth[tpc] = dd;
				var trimmed = cm;
				if (cm.length > 0 && cm[cm.length - 1] >= dd) {
					trimmed = [for (s in cm) if (s < dd) s];
				}
				catchAt[tpc] = trimmed;
				if (dd > maxSp) maxSp = dd;
				work.push(tpc);
			}
		}

		// Collect jump targets to recognize switch chains and catch marks
		var isJumpTarget = new Array<Bool>();
		isJumpTarget.resize(qlen + 1);
		for (i in 0...qlen + 1) isJumpTarget[i] = false;

		var wi = 0;
		while (wi < work.length) {
			var pc = work[wi++];
			if (pc >= qlen) continue;
			var sp = depth[pc];
			var cm = catchAt[pc];
			if (sp > maxSp) maxSp = sp;
			var op = qcode[pc];
			var sz = Op.SIZE[op];
			var next = pc + 1 + sz;
			switch op {
				case Op.goto_:
					var t = qcode[pc + 1];
					isJumpTarget[t] = true;
					enqueue(t, sp, cm);
				case Op.if_false | Op.if_true:
					var t = qcode[pc + 1];
					isJumpTarget[t] = true;
					enqueue(t, sp - 1, cm);
					enqueue(next, sp - 1, cm);
				case Op.cmp_jump:
					var t = qcode[pc + 3];
					isJumpTarget[t] = true;
					enqueue(t, sp - 2, cm);
					enqueue(next, sp - 2, cm);
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					var t = qcode[pc + 5];
					isJumpTarget[t] = true;
					enqueue(t, sp, cm);
					enqueue(next, sp, cm);
				case Op.catch_:
					var mark:helder.js.eval.Resolve.CatchMark = cast c.consts[qcode[pc + 1]];
					var t = mark.pos;
					isJumpTarget[t] = true;
					p.hasCatch = true;
					enqueue(t, sp + 1, cm); // exception pushed at handler (catch mark already popped!)
					var ncm = cm.copy();
					ncm.push(sp);
					enqueue(next, sp + 1, ncm); // catch mark pushed on stack at slot `sp`
				case Op.gosub:
					var t = qcode[pc + 1];
					isJumpTarget[t] = true;
					enqueue(t, sp + 1, cm);
					enqueue(next, sp, cm);
				case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error | Op.ret:
					// terminal
				case Op.call:
					var n = qcode[pc + 1];
					enqueue(next, sp - n, cm);
				case Op.eval:
					var n = qcode[pc + 1];
					enqueue(next, sp - n, cm);
				case Op.apply_eval:
					enqueue(next, sp - 1, cm);
				case Op.with_get_var | Op.with_delete_var:
					enqueue(qcode[pc + 2], sp, cm);
					enqueue(next, sp - 1, cm);
				case Op.with_put_var:
					enqueue(qcode[pc + 2], sp - 2, cm);
					enqueue(next, sp - 1, cm);
				case Op.with_get_ref:
					enqueue(qcode[pc + 2], sp + 1, cm);
					enqueue(next, sp - 1, cm);
				case Op.call_method:
					var n = qcode[pc + 1];
					enqueue(next, sp - n - 1, cm);
				case Op.call_constructor:
					var n = qcode[pc + 1];
					enqueue(next, sp - n - 1, cm);
				case Op.array_from:
					var n = qcode[pc + 1];
					enqueue(next, sp - n + 1, cm);
				case Op.nip_catch:
					var ncm = cm.copy();
					var targetSp = ncm.length > 0 ? ncm.pop() + 1 : (sp > 1 ? sp - 1 : 1);
					enqueue(next, targetSp, ncm);
				case Op.define_class | Op.define_class_computed:
					enqueue(next, sp, cm);
				case Op.for_in_start:
					enqueue(next, sp, cm);
				case Op.for_in_next:
					enqueue(next, sp + 2, cm);
				case Op.for_of_start:
					enqueue(next, sp + 2, cm);
				case Op.for_of_next:
					enqueue(next, sp + 2, cm);
				case Op.iterator_close:
					enqueue(next, sp - 3, cm);
				case _:
					var delta = Op.STACK[op];
					enqueue(next, sp + delta, cm);
			}
		}
		if (maxSp < c.maxStack) maxSp = c.maxStack;
		p.numRegs = c.localCount + 1 + maxSp + 4; // +4 scratch regs for shuffles

		inline function S(slot:Int):Int return c.localCount + 1 + slot;
		var tmp0 = c.localCount + 1 + maxSp;
		var tmp1 = tmp0 + 1;

		// Helpers for building IR
		var w0s:Array<Int> = [];
		var w1s:Array<Int> = [];
		var isPutLoc:Array<Bool> = [];
		var constList:Array<I64> = [];
		var constValMap = new Map<String, Int>(); // dedup string/num constants
		var propIcNames:Array<Ptr> = [];
		var callIcCount = 0;
		var elemIcCount = 0;

		function emit(op:Int, a:Int, b:Int, c:Int):Int {
			var idx = w0s.length;
			w0s.push((op & 0xFF) | ((a & 0xFFF) << 8) | ((b & 0xFFF) << 20));
			w1s.push(c);
			isPutLoc.push(false);
			return idx;
		}

		function addConst(v:I64):Int {
			var idx = constList.length;
			constList.push(v);
			return idx;
		}

		function addNumConst(f:Float):Int {
			return addConst(Val.ofNum(f));
		}

		function addPropIc(nameStr:Ptr):Int {
			var idx = propIcNames.length;
			propIcNames.push(nameStr);
			return idx;
		}

		function constToVal(raw:Dynamic):I64 {
			if (raw == null) return Val.NULL();
			if (Std.isOfType(raw, String)) return Val.ofStr(Heap.internHx(cast raw));
			if (Std.isOfType(raw, Float) || Std.isOfType(raw, Int)) return Val.ofNum(cast raw);
			if (Std.isOfType(raw, Bool)) return Val.ofBool(cast raw);
			#if helder_jit3
			if (Reflect.isObject(raw) && Reflect.hasField(raw, "cooked") && Reflect.hasField(raw, "raw")) {
				var cooked:Array<Dynamic> = Reflect.field(raw, "cooked");
				var raws:Array<Dynamic> = Reflect.field(raw, "raw");
				var n = cooked.length;
				var arr = Heap.newArr(n, n, Val.ELEM_VAL, Rt.arrProto);
				for (i in 0...n) Heap.arrSet(arr, i, constToVal(cooked[i]));
				var rn = raws.length;
				var rarr = Heap.newArr(rn, rn, Val.ELEM_VAL, Rt.arrProto);
				for (i in 0...rn) Heap.arrSet(rarr, i, constToVal(raws[i]));
				Rt.setProp(Val.ofArr(arr), Heap.internHx("raw"), Val.ofArr(rarr));
				return Val.ofArr(arr);
			}
			#else
			if (Std.isOfType(raw, helder.js.Values.JsArray)) {
				var ja:helder.js.Values.JsArray = cast raw;
				var n = Std.int(ja.length);
				var arr = Heap.newArr(n, n, Val.ELEM_VAL, Rt.arrProto);
				for (i in 0...n) Heap.arrSet(arr, i, constToVal(helder.js.Lib.get(ja, i)));
				if (ja.hasOwn("raw")) {
					var rawVal = constToVal(ja.getOwn("raw"));
					Rt.setProp(Val.ofArr(arr), Heap.internHx("raw"), rawVal);
				}
				return Val.ofArr(arr);
			}
			#end
			return Val.UNDEF();
		}

		function constName(ci:Int):String {
			var raw:Dynamic = c.consts[ci];
			if (Std.isOfType(raw, String)) return cast raw;
			if (Std.isOfType(raw, helder.js.eval.Resolve.GlobalCache)) return (cast raw : helder.js.eval.Resolve.GlobalCache).name;
			return Std.string(raw);
		}

		// Map QuickJS pc -> IR pc (and collect jump fixups)
		var qToIr = new Array<Int>();
		qToIr.resize(qlen + 1);
		for (i in 0...qlen + 1) qToIr[i] = -1;

		var jumpFixups:Array<{irPc:Int, qTarget:Int}> = [];
		var switchFixups:Array<{tbl:SwitchTable, qTargets:Array<Int>, qDefault:Int}> = [];

		function emitJump(op:Int, a:Int, b:Int, qTarget:Int) {
			var ip = emit(op, a, b, 0);
			jumpFixups.push({irPc: ip, qTarget: qTarget});
		}

		function cmpKindToJmp(kind:Int, jumpIfTrue:Bool, isK:Bool):Int {
			// kind: 0=lt, 1=lte, 2=gt, 3=gte, 4=strict_eq, 5=strict_neq
			// Preserves exact IEEE-754 NaN semantics via NLT/NLTE/NGT/NGTE when !jumpIfTrue!
			return if (isK) {
				if (jumpIfTrue) {
					switch kind {
						case 0: IrOp.LT_K_JMP;
						case 1: IrOp.LTE_K_JMP;
						case 2: IrOp.GT_K_JMP;
						case 3: IrOp.GTE_K_JMP;
						case 4: IrOp.SEQ_K_JMP;
						case _: IrOp.SNEQ_K_JMP;
					}
				} else {
					switch kind {
						case 0: IrOp.NLT_K_JMP;
						case 1: IrOp.NLTE_K_JMP;
						case 2: IrOp.NGT_K_JMP;
						case 3: IrOp.NGTE_K_JMP;
						case 4: IrOp.SNEQ_K_JMP;
						case _: IrOp.SEQ_K_JMP;
					}
				}
			} else {
				if (jumpIfTrue) {
					switch kind {
						case 0: IrOp.LT_JMP;
						case 1: IrOp.LTE_JMP;
						case 2: IrOp.GT_JMP;
						case 3: IrOp.GTE_JMP;
						case 4: IrOp.SEQ_JMP;
						case _: IrOp.SNEQ_JMP;
					}
				} else {
					switch kind {
						case 0: IrOp.NLT_JMP;
						case 1: IrOp.NLTE_JMP;
						case 2: IrOp.NGT_JMP;
						case 3: IrOp.NGTE_JMP;
						case 4: IrOp.SNEQ_JMP;
						case _: IrOp.SEQ_JMP;
					}
				}
			}
		}

		// Helper: try to match a dense integer switch chain starting at qpc:
		// Pattern in QuickJS:
		//   dup; (push_num ni | push_const ci); strict_eq; if_true Ltarget
		//   ... repeated >= 4 times ...
		//   drop; goto Ldefault (or fallthrough)
		// Also QuickJS may fuse `push_num; cmp_jump 4 1 Ltarget`!
		function trySwitchChain(startPc:Int, sp:Int):Int {
			var cases:Array<{val:Int, target:Int}> = [];
			var cur = startPc;
			var minV = 0x7FFFFFFF;
			var maxV = -0x7FFFFFFF;
			while (cur < qlen) {
				if (cur > startPc && isJumpTarget[cur]) break;
				if (qcode[cur] != Op.dup) break;
				var p1 = cur + 1;
				if (p1 >= qlen) break;
				var kVal:Null<Int> = null;
				var p2 = 0;
				if (qcode[p1] == Op.push_num) {
					var f = c.numConsts[qcode[p1 + 1]];
					var iv = Std.int(f);
					if ((iv : Float) == f) kVal = iv;
					p2 = p1 + 2;
				} else if (qcode[p1] == Op.push_const) {
					var raw:Dynamic = c.consts[qcode[p1 + 1]];
					if (Std.isOfType(raw, Int) || Std.isOfType(raw, Float)) {
						var f:Float = cast raw;
						var iv = Std.int(f);
						if ((iv : Float) == f) kVal = iv;
					}
					p2 = p1 + 2;
				}
				if (kVal == null || p2 >= qlen) break;
				var target = -1;
				var pNext = -1;
				if (qcode[p2] == Op.cmp_jump && qcode[p2 + 1] == 4 && qcode[p2 + 2] == 1) {
					target = qcode[p2 + 3];
					pNext = p2 + 4;
				} else if (qcode[p2] == Op.strict_eq && p2 + 1 < qlen && qcode[p2 + 1] == Op.if_true) {
					target = qcode[p2 + 2];
					pNext = p2 + 3;
				} else {
					break;
				}
				// Remember: QuickJS jumps to `target` with the scrutinee STILL on stack (then target starts with `drop`)!
				// Check if `target` begins with `Op.drop`: if so, we can skip it or keep stack depth consistent.
				cases.push({val: kVal, target: target});
				if (kVal < minV) minV = kVal;
				if (kVal > maxV) maxV = kVal;
				cur = pNext;
			}
			if (cases.length < 4) return -1;
			var span = maxV - minV + 1;
			if (span <= 0 || span > 256 || span > cases.length * 2) return -1;
			// Emit SWITCH_INT on S(sp - 1)! Default jumps to `cur` (which runs whatever follows the chain, e.g. drop + goto default)
			var qTargets = new Array<Int>();
			qTargets.resize(span);
			for (i in 0...span) qTargets[i] = cur;
			// Earlier cases win on duplicate case values
			var ci = cases.length - 1;
			while (ci >= 0) {
				qTargets[cases[ci].val - minV] = cases[ci].target;
				ci--;
			}
			var tbl = new SwitchTable(minV, maxV, 0, []);
			var tblIdx = p.switches.length;
			p.switches.push(tbl);
			switchFixups.push({tbl: tbl, qTargets: qTargets, qDefault: cur});
			emit(IrOp.SWITCH_INT, S(sp - 1), 0, tblIdx);
			return cur;
		}

		// Pass 2: linear translation of QuickJS bytecode -> Register IR
		var pc = 0;
		while (pc < qlen) {
			var sp = depth[pc];
			if (sp < 0) {
				// Unreachable dead code
				pc += 1 + Op.SIZE[qcode[pc]];
				continue;
			}
			qToIr[pc] = w0s.length;

			// Try dense integer switch table recognition!
			if (qcode[pc] == Op.dup) {
				var afterSw = trySwitchChain(pc, sp);
				if (afterSw > pc) {
					pc = afterSw;
					continue;
				}
			}

			var op = qcode[pc];
			var sz = Op.SIZE[op];
			var next = pc + 1 + sz;
			// (the function a set_name or define_method next names: only through these)
			if (op != Op.set_name && op != Op.set_home_object && op != Op.define_method && op != Op.line_num && op != Op.nop) namedClosure = -1;

			switch op {
				case Op.nop | Op.line_num | Op.enter_scope | Op.leave_scope | Op.label:
					// ignore

				case Op.push_const:
					var ci = qcode[pc + 1];
					var raw:Dynamic = c.consts[ci];
					if (Std.isOfType(raw, Code)) {
						var child = compile(cast raw, false);
						emit(IrOp.CLOSURE, S(sp), 0, child.id);
					} else {
						var v = constToVal(raw);
						if (Val.isInt(v)) emit(IrOp.LOAD_INT, S(sp), 0, Val.asInt(v));
						else emit(IrOp.LOAD_K, S(sp), 0, addConst(v));
					}

				case Op.push_num:
					var f = c.numConsts[qcode[pc + 1]];
					var v = Val.ofNum(f);
					if (Val.isInt(v)) emit(IrOp.LOAD_INT, S(sp), 0, Val.asInt(v));
					else emit(IrOp.LOAD_K, S(sp), 0, addConst(v));

				case Op.undefined: emit(IrOp.LOAD_SPEC, S(sp), 0, 0);
				case Op.null_:     emit(IrOp.LOAD_SPEC, S(sp), 0, 1);
				case Op.push_false: emit(IrOp.LOAD_SPEC, S(sp), 0, 2);
				case Op.push_true:  emit(IrOp.LOAD_SPEC, S(sp), 0, 3);
				case Op.push_this:  emit(IrOp.MOV, S(sp), p.thisReg, 0);
				case Op.object:     emit(IrOp.NEW_OBJ, S(sp), 0, 0);

				case Op.special_object:
					var sk = qcode[pc + 1];
					if (sk == Special.THIS_FUNC) emit(IrOp.THIS_FUNC, S(sp), 0, 0);
					else if (sk == Special.NEW_TARGET) { p.needsNewTarget = true; emit(IrOp.NEW_TARGET, S(sp), 0, 0); }
					else if (sk == Special.HOME_OBJECT) emit(IrOp.HOME_OBJECT, S(sp), 0, 0);
					else if (sk == Special.ARGUMENTS || sk == Special.MAPPED_ARGUMENTS || sk == Special.GIVEN_ARGUMENTS)
						emit(IrOp.GET_ARGUMENTS, S(sp), 0, 0);
					else emit(IrOp.NEW_OBJ, S(sp), 0, 0);

				case Op.rest:
					emit(IrOp.REST_ARGS, S(sp), 0, qcode[pc + 1]);

				case Op.fclosure:
					var cid = childProtoIds.get(qcode[pc + 1]);
					emit(IrOp.CLOSURE, S(sp), 0, cid != null ? cid : 0);
					namedClosure = cid != null ? cid : -1;

				case Op.array_from:
					var n = qcode[pc + 1];
					emit(IrOp.NEW_ARR, S(sp - n), S(sp - n), n);

				case Op.drop:
					var cm = catchAt[pc];
					if (cm != null && cm.length > 0 && cm[cm.length - 1] == sp - 1) {
						emit(IrOp.POP_CATCH, 0, 0, 0);
					}
				case Op.nip:
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
				case Op.nip1:
					emit(IrOp.MOV, S(sp - 3), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
				case Op.dup:
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
				case Op.dup1:
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), S(sp - 2), 0);
				case Op.dup2:
					emit(IrOp.MOV, S(sp), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp + 1), S(sp - 1), 0);
				case Op.dup3:
					emit(IrOp.MOV, S(sp), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp + 1), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp + 2), S(sp - 1), 0);
				case Op.insert2:
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp), 0);
				case Op.insert3:
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp), 0);
				case Op.insert4:
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 4), 0);
					emit(IrOp.MOV, S(sp - 4), S(sp), 0);
				case Op.swap:
					emit(IrOp.MOV, tmp0, S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), tmp0, 0);
				case Op.swap2:
					emit(IrOp.MOV, tmp0, S(sp - 4), 0);
					emit(IrOp.MOV, tmp1, S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 4), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 2), tmp0, 0);
					emit(IrOp.MOV, S(sp - 1), tmp1, 0);
				case Op.perm3:
					emit(IrOp.MOV, tmp0, S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), tmp0, 0);
				case Op.perm4:
					emit(IrOp.MOV, tmp0, S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 4), 0);
					emit(IrOp.MOV, S(sp - 4), tmp0, 0);
				case Op.perm5:
					emit(IrOp.MOV, tmp0, S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 4), 0);
					emit(IrOp.MOV, S(sp - 4), S(sp - 5), 0);
					emit(IrOp.MOV, S(sp - 5), tmp0, 0);
				case Op.rot3l:
					emit(IrOp.MOV, tmp0, S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), tmp0, 0);
				case Op.rot3r:
					emit(IrOp.MOV, tmp0, S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), tmp0, 0);
				case Op.rot4l:
					emit(IrOp.MOV, tmp0, S(sp - 4), 0);
					emit(IrOp.MOV, S(sp - 4), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), tmp0, 0);
				case Op.rot5l:
					emit(IrOp.MOV, tmp0, S(sp - 5), 0);
					emit(IrOp.MOV, S(sp - 5), S(sp - 4), 0);
					emit(IrOp.MOV, S(sp - 4), S(sp - 3), 0);
					emit(IrOp.MOV, S(sp - 3), S(sp - 2), 0);
					emit(IrOp.MOV, S(sp - 2), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp - 1), tmp0, 0);

				// Locals
				case Op.get_loc | Op.get_loc_check:
					emit(IrOp.MOV, S(sp), qcode[pc + 1], 0);
				case Op.put_loc | Op.put_loc_check | Op.put_loc_check_init:
					var mi = emit(IrOp.MOV, qcode[pc + 1], S(sp - 1), 0);
					isPutLoc[mi] = true;
				case Op.set_loc:
					emit(IrOp.MOV, qcode[pc + 1], S(sp - 1), 0);
				case Op.set_loc_uninitialized:
					emit(IrOp.LOAD_SPEC, qcode[pc + 1], 0, 4); // HOLE

				// Cells & Upvalues
				case Op.new_cell:
					emit(IrOp.NEW_CELL, qcode[pc + 1], 0, 0);
				case Op.new_cell_uninit:
					emit(IrOp.NEW_CELL_UNINIT, qcode[pc + 1], 0, 0);
				case Op.close_loc:
					emit(IrOp.CLOSE_LOC, qcode[pc + 1], 0, 0);
				case Op.get_cell | Op.get_cell_check:
					emit(IrOp.GET_CELL, S(sp), qcode[pc + 1], 0);
				case Op.put_cell | Op.put_cell_check | Op.put_cell_check_init | Op.set_cell:
					emit(IrOp.SET_CELL, qcode[pc + 1], S(sp - 1), 0);
				case Op.get_var_ref | Op.get_var_ref_check:
					emit(IrOp.GET_UPVAL, S(sp), 0, qcode[pc + 1]);
				case Op.put_var_ref | Op.put_var_ref_check | Op.put_var_ref_check_init | Op.set_var_ref:
					emit(IrOp.SET_UPVAL, S(sp - 1), 0, qcode[pc + 1]);
				case Op.inc_var_ref:
					emit(IrOp.INC_UPVAL, 0, 0, qcode[pc + 1]);

				// Globals
				case Op.get_var:
					var gslot = internGlobal(constName(qcode[pc + 1]));
					emit(IrOp.GET_GLOB, S(sp), 0, gslot);
				case Op.get_var_undef:
					var gslot = internGlobal(constName(qcode[pc + 1]));
					emit(IrOp.GET_GLOB_UNDEF, S(sp), 0, gslot);
				case Op.put_var | Op.put_var_init:
					var gslot = internGlobal(constName(qcode[pc + 1]));
					emit(IrOp.SET_GLOB, S(sp - 1), 0, gslot);
				case Op.define_var:
					var gslot = internGlobal(constName(qcode[pc + 1]));
					// ensure defined (handled by global_decl)
				case Op.delete_var:
					emit(IrOp.LOAD_SPEC, S(sp), 0, 2); // false
				case Op.global_decl:
					var gd:GlobalDecl = cast c.consts[qcode[pc + 1]];
					var entries:Array<GlobalInitEntry> = [];
					for (i in 0...gd.names.length) {
						var gs = internGlobal(gd.names[i]);
						var cpid = gd.pool[i] >= 0 ? childProtoIds.get(gd.pool[i]) : -1;
						entries.push(new GlobalInitEntry(gs, gd.kinds[i], cpid != null ? cpid : -1));
					}
					var didx = p.globalDecls.length;
					p.globalDecls.push(entries);
					emit(IrOp.GLOBAL_DECL, 0, 0, didx);

				// Fields & Elements
				case Op.get_field:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 1])));
					emit(IrOp.GET_PROP, S(sp - 1), S(sp - 1), ic);
				case Op.get_field2:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 1])));
					emit(IrOp.GET_PROP, S(sp), S(sp - 1), ic);
				case Op.get_loc_field:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 2])));
					emit(IrOp.GET_PROP, S(sp), qcode[pc + 1], ic);
				case Op.get_this_field:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 1])));
					emit(IrOp.GET_PROP, S(sp), p.thisReg, ic);
				case Op.put_field:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 1])));
					emit(IrOp.SET_PROP, S(sp - 2), S(sp - 1), ic);
				case Op.define_field:
					var ic = addPropIc(Heap.internHx(constName(qcode[pc + 1])));
					emit(IrOp.DEF_PROP, S(sp - 2), S(sp - 1), ic);
				case Op.get_length:
					emit(IrOp.GET_LEN, S(sp - 1), S(sp - 1), 0);
				case Op.get_loc_length:
					emit(IrOp.GET_LEN, S(sp), qcode[pc + 1], 0);
				case Op.get_array_el:
					var eic = elemIcCount++;
					emit(IrOp.GET_ELEM, S(sp - 2), S(sp - 2), (S(sp - 1) & 0xFFF) | (eic << 12));
				case Op.get_array_el2:
					var eic = elemIcCount++;
					emit(IrOp.GET_ELEM, S(sp - 1), S(sp - 2), (S(sp - 1) & 0xFFF) | (eic << 12));
				case Op.get_array_el3:
					var eic = elemIcCount++;
					emit(IrOp.GET_ELEM, S(sp), S(sp - 2), (S(sp - 1) & 0xFFF) | (eic << 12));
				case Op.get_loc_array_el:
					var eic = elemIcCount++;
					emit(IrOp.GET_ELEM, S(sp), qcode[pc + 1], (qcode[pc + 2] & 0xFFF) | (eic << 12));
				case Op.put_array_el:
					var eic = elemIcCount++;
					emit(IrOp.SET_ELEM, S(sp - 3), S(sp - 2), (S(sp - 1) & 0xFFF) | (eic << 12));
				case Op.put_array_el_loc_num:
					var f = c.numConsts[qcode[pc + 3]];
					var v = Val.ofNum(f);
					if (Val.isInt(v)) emit(IrOp.LOAD_INT, tmp0, 0, Val.asInt(v));
					else emit(IrOp.LOAD_K, tmp0, 0, addConst(v));
					var eic = elemIcCount++;
					emit(IrOp.SET_ELEM, qcode[pc + 1], qcode[pc + 2], (tmp0 & 0xFFF) | (eic << 12));
				case Op.define_array_el:
					emit(IrOp.DEF_ARR_EL, S(sp - 3), S(sp - 2), S(sp - 1));
				case Op.append:
					emit(IrOp.APPEND_ARR, S(sp - 3), S(sp - 1), S(sp - 2));
				case Op.set_proto:
					emit(IrOp.SET_PROTO, S(sp - 2), S(sp - 1), 0);
				case Op.set_name | Op.set_name_computed:
					// (SetFunctionName where the name is known when compiled: the function's code is named, so its
					// `name` costs nothing when the closure is made; a computed one stays anonymous)
					if (op == Op.set_name) nameClosure(namedClosure, constName(qcode[pc + 1]), "");
				case Op.delete_:
					emit(IrOp.DEL_ELEM, S(sp - 2), S(sp - 2), S(sp - 1));

				// Arithmetic & Unary
				case Op.add: emit(IrOp.ADD, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.sub: emit(IrOp.SUB, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.mul: emit(IrOp.MUL, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.div: emit(IrOp.DIV, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.mod: emit(IrOp.MOD, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.pow: emit(IrOp.POW, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.and: emit(IrOp.BAND, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.or:  emit(IrOp.BOR, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.xor: emit(IrOp.BXOR, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.shl: emit(IrOp.SHL, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.sar: emit(IrOp.SAR, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.shr: emit(IrOp.SHR, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.neg: emit(IrOp.NEG, S(sp - 1), S(sp - 1), 0);
				case Op.plus: emit(IrOp.POS, S(sp - 1), S(sp - 1), 0);
				case Op.not: emit(IrOp.BNOT, S(sp - 1), S(sp - 1), 0);
				case Op.lnot: emit(IrOp.LNOT, S(sp - 1), S(sp - 1), 0);
				case Op.typeof_: emit(IrOp.TYPEOF, S(sp - 1), S(sp - 1), 0);
				case Op.inc: emit(IrOp.INC, S(sp - 1), 0, 0);
				case Op.dec: emit(IrOp.DEC, S(sp - 1), 0, 0);
				case Op.inc_loc: emit(IrOp.INC, qcode[pc + 1], 0, 0);
				case Op.dec_loc: emit(IrOp.DEC, qcode[pc + 1], 0, 0);
				case Op.post_inc:
					emit(IrOp.TO_NUM, S(sp - 1), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.INC, S(sp), 0, 0);
				case Op.post_dec:
					emit(IrOp.TO_NUM, S(sp - 1), S(sp - 1), 0);
					emit(IrOp.MOV, S(sp), S(sp - 1), 0);
					emit(IrOp.DEC, S(sp), 0, 0);
				case Op.add_loc_loc:
					emit(IrOp.ADD, qcode[pc + 1], qcode[pc + 1], qcode[pc + 2]);
				case Op.get_loc_add_num:
					var f = c.numConsts[qcode[pc + 2]];
					var iv = Std.int(f);
					if ((iv : Float) == f) emit(IrOp.ADD_INT, S(sp), qcode[pc + 1], iv);
					else emit(IrOp.ADD_K, S(sp), qcode[pc + 1], addNumConst(f));
				case Op.get_loc_sub_num:
					var f = c.numConsts[qcode[pc + 2]];
					var iv = Std.int(f);
					if ((iv : Float) == f && iv != -2147483647 - 1) emit(IrOp.ADD_INT, S(sp), qcode[pc + 1], -iv);
					else emit(IrOp.SUB_K, S(sp), qcode[pc + 1], addNumConst(f));

				// Comparisons
				case Op.lt:         emit(IrOp.LT, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.lte:        emit(IrOp.LTE, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.gt:         emit(IrOp.GT, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.gte:        emit(IrOp.GTE, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.eq:         emit(IrOp.EQ, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.neq:        emit(IrOp.NEQ, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.strict_eq:  emit(IrOp.SEQ, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.strict_neq: emit(IrOp.SNEQ, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.in_:        emit(IrOp.IN_OP, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.instanceof_: emit(IrOp.INSTANCEOF, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.is_undefined_or_null: emit(IrOp.IS_NULLISH, S(sp - 1), S(sp - 1), 0);
				case Op.is_undefined:         emit(IrOp.IS_UNDEF, S(sp - 1), S(sp - 1), 0);
				case Op.is_null:              emit(IrOp.IS_NULL, S(sp - 1), S(sp - 1), 0);

				// Jumps
				case Op.goto_:
					emitJump(IrOp.JMP, 0, 0, qcode[pc + 1]);
				case Op.if_true:
					emitJump(IrOp.JMP_T, S(sp - 1), 0, qcode[pc + 1]);
				case Op.if_false:
					emitJump(IrOp.JMP_F, S(sp - 1), 0, qcode[pc + 1]);
				case Op.cmp_jump:
					var kind = qcode[pc + 1], jt = qcode[pc + 2] != 0, tgt = qcode[pc + 3];
					emitJump(cmpKindToJmp(kind, jt, false), S(sp - 2), S(sp - 1), tgt);
				case Op.cmp_loc_loc_jump:
					var la = qcode[pc + 1], lb = qcode[pc + 2], kind = qcode[pc + 3], jt = qcode[pc + 4] != 0, tgt = qcode[pc + 5];
					emitJump(cmpKindToJmp(kind, jt, false), la, lb, tgt);
				case Op.cmp_loc_num_jump:
					var la = qcode[pc + 1], ni = qcode[pc + 2], kind = qcode[pc + 3], jt = qcode[pc + 4] != 0, tgt = qcode[pc + 5];
					var ki = addNumConst(c.numConsts[ni]);
					emitJump(cmpKindToJmp(kind, jt, true), la, ki, tgt);

				// Calls & Returns
				case Op.call:
					var n = qcode[pc + 1];
					var cic = callIcCount++;
					emit(IrOp.CALL, S(sp - n - 1), S(sp - n - 1), (n & 0xFF) | (cic << 8));
				case Op.call_method:
					var n = qcode[pc + 1];
					var cic = callIcCount++;
					emit(IrOp.CALL_METHOD, S(sp - n - 2), S(sp - n - 2), (n & 0xFF) | (cic << 8));
				case Op.call_constructor:
					var n = qcode[pc + 1];
					var cic = callIcCount++;
					emit(IrOp.CALL_NEW, S(sp - n - 2), S(sp - n - 2), (n & 0xFF) | (cic << 8));
				case Op.apply:
					emit(IrOp.APPLY_CALL, S(sp - 3), S(sp - 3), qcode[pc + 1]);
				case Op.eval:
					var n = qcode[pc + 1];
					emit(IrOp.EVAL_CALL, S(sp - n - 1), n, 0);
				case Op.apply_eval:
					emit(IrOp.EVAL_CALL, S(sp - 2), 1, 1);
				case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
					var wname = constName(qcode[pc + 1]);
					var tgt = qcode[pc + 2];
					var ki = addConst(Val.ofStr(Heap.internHx(wname)));
					emit(IrOp.LOAD_K, tmp0, 0, ki);
					var wop = switch op {
						case Op.with_get_var: IrOp.WITH_GET_VAR;
						case Op.with_put_var: IrOp.WITH_PUT_VAR;
						case Op.with_delete_var: IrOp.WITH_DEL_VAR;
						case _: IrOp.WITH_GET_REF;
					};
					emitJump(wop, S(sp - 1), tmp0, tgt);
				case Op.return_ | Op.return_async:
					emit(IrOp.RET, S(sp - 1), 0, 0);
				case Op.return_undef:
					emit(IrOp.RET_UNDEF, 0, 0, 0);
				case Op.check_ctor_return:
					emit(IrOp.CHECK_CTOR_RET, S(sp), S(sp - 1), 0);
				case Op.check_ctor:
					p.hasCheckCtor = true;
					emit(IrOp.CHECK_CTOR, 0, 0, 0);
				case Op.init_ctor:
					p.needsNewTarget = true;
					p.isDerivedCtor = true;
					emit(IrOp.INIT_CTOR, S(sp), 0, 0);
				case Op.get_super:
					emit(IrOp.GET_SUPER, S(sp - 1), S(sp - 1), 0);
				case Op.get_super_value:
					emit(IrOp.GET_SUPER_VAL, S(sp - 3), S(sp - 2), S(sp - 1));

				// Exceptions & Finally
				case Op.throw_:
					emit(IrOp.THROW, S(sp - 1), 0, 0);
				case Op.throw_error:
					var msg = constName(qcode[pc + 1]);
					emit(IrOp.LOAD_K, tmp0, 0, addConst(Val.ofStr(Heap.internHx(msg))));
					emit(IrOp.THROW, tmp0, 0, 0);
				case Op.catch_:
					var mark:helder.js.eval.Resolve.CatchMark = cast c.consts[qcode[pc + 1]];
					emitJump(IrOp.PUSH_CATCH, S(sp), 0, mark.pos);
				case Op.nip_catch:
					var cm = catchAt[pc];
					var cslot = (cm != null && cm.length > 0) ? cm[cm.length - 1] : sp - 2;
					emit(IrOp.POP_CATCH, 0, 0, 0);
					emit(IrOp.MOV, S(cslot), S(sp - 1), 0);
				case Op.gosub:
					emitJump(IrOp.GOSUB, S(sp), 0, qcode[pc + 1]);
				case Op.ret:
					emit(IrOp.FIN_RET, S(sp - 1), 0, 0);

				// Iteration
				case Op.for_in_start:
					emit(IrOp.FOR_IN_START, S(sp - 1), S(sp - 1), 0);
				case Op.for_in_next:
					emit(IrOp.FOR_IN_NEXT, S(sp), S(sp + 1), S(sp - 1));
				case Op.for_of_start:
					emit(IrOp.FOR_OF_START, S(sp - 1), S(sp), S(sp + 1));
				case Op.for_of_next:
					emit(IrOp.FOR_OF_NEXT, S(sp), S(sp + 1), S(sp - 3 - qcode[pc + 1]));
				case Op.iterator_close:
					emit(IrOp.ITER_CLOSE, S(sp - 3), 0, 0);
				case Op.initial_yield:
					emit(IrOp.INITIAL_YIELD, 0, 0, 0);
				case Op.yield_:
					emit(IrOp.YIELD, S(sp - 1), S(sp), 0);
				case Op.yield_star:
					emit(IrOp.YIELD_STAR, S(sp - 1), S(sp), 0);
				case Op.await_:
					emit(IrOp.AWAIT, S(sp - 1), 0, 0);
				case Op.for_await_of_start:
					emit(IrOp.FOR_AWAIT_START, S(sp - 1), S(sp), S(sp + 1));
				case Op.for_await_of_next:
					emit(IrOp.FOR_AWAIT_NEXT, S(sp), S(sp - 3), S(sp - 2));
				case Op.async_yield_star:
					emit(IrOp.ASYNC_YIELD_STAR, S(sp - 1), S(sp), 0);
				case Op.iterator_next:
					emit(IrOp.ITER_NEXT, S(sp - 1), S(sp - 4), S(sp - 3));
				case Op.iterator_check_object:
					emit(IrOp.ITER_CHECK_OBJ, S(sp - 1), 0, 0);
				case Op.iterator_call:
					var flags = qcode[pc + 1];
					emit(IrOp.ITER_CALL, S(sp - 1), S(sp - 4), (S(sp) & 0xFFFF) | (flags << 16));
				case Op.iterator_get_value_done:
					emit(IrOp.ITER_VAL_DONE, S(sp - 1), S(sp), S(sp - 4));
				case Op.private_symbol:
					p.hasPriv = true;
					var ki = addConst(Val.ofStr(Heap.internHx(constName(qcode[pc + 1]))));
					emit(IrOp.PRIV_SYM, S(sp), 0, ki);
				case Op.define_private_field:
					p.hasPriv = true;
					emit(IrOp.PRIV_DEF, S(sp - 3), S(sp - 2), S(sp - 1));
				case Op.get_private_field:
					p.hasPriv = true;
					emit(IrOp.PRIV_GET, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.put_private_field:
					p.hasPriv = true;
					emit(IrOp.PRIV_PUT, S(sp - 3), S(sp - 2), S(sp - 1));
				case Op.private_in:
					p.hasPriv = true;
					emit(IrOp.PRIV_IN, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.add_brand:
					p.hasPriv = true;
					emit(IrOp.ADD_BRAND, S(sp - 2), S(sp - 1), 0);
				case Op.check_brand:
					p.hasPriv = true;
					emit(IrOp.CHECK_BRAND, S(sp - 2), S(sp - 1), 0);
				case Op.to_object:
					emit(IrOp.TO_OBJ, S(sp - 1), S(sp - 1), 0);
				case Op.to_string:
					emit(IrOp.TO_STR, S(sp - 1), S(sp - 1), 0);
				case Op.to_propkey:
					emit(IrOp.TO_STR, S(sp - 1), S(sp - 1), 1);

				// Classes & Methods
				case Op.define_class | Op.define_class_computed:
					var cname = op == Op.define_class ? constName(qcode[pc + 1]) : "";
					var flags = op == Op.define_class ? qcode[pc + 2] : qcode[pc + 1];
					var ki = addConst(Val.ofStr(Heap.internHx(cname)));
					emit(IrOp.DEF_CLASS, S(sp - 2), S(sp - 1), (ki & 0xFFFF) | (flags << 16));
				case Op.define_method:
					var mname = constName(qcode[pc + 1]);
					var flags = qcode[pc + 2];
					nameClosure(namedClosure, mname, (flags & 3) == 1 ? "get " : (flags & 3) == 2 ? "set " : "");
					var ki = addConst(Val.ofStr(Heap.internHx(mname)));
					emit(IrOp.DEF_METHOD, S(sp - 2), S(sp - 1), (ki & 0xFFFF) | (flags << 16));
				case Op.define_method_computed:
					var flags = qcode[pc + 1];
					emit(IrOp.DEF_METHOD_COMP, S(sp - 3), S(sp - 2), (S(sp - 1) & 0xFFFF) | (flags << 16));
				case Op.copy_data_properties:
					var mask = qcode[pc + 1];
					emit(IrOp.COPY_PROPS, S(sp - 1 - (mask & 3)), S(sp - 1 - ((mask >> 2) & 7)), 0);
				case Op.regexp:
					emit(IrOp.REGEXP, S(sp - 2), S(sp - 2), S(sp - 1));
				case Op.import_:
					var fnC = addConst(Rt.makeNativeFn(Host.B_DYN_IMPORT, 2));
					var urlC = addConst(Val.ofStr(Heap.fromHx(c.url != null ? c.url : "")));
					var cic = callIcCount++;
					var fReg = S(sp);
					var a0Reg = S(sp + 1);
					var a1Reg = S(sp + 2);
					emit(IrOp.LOAD_K, fReg, 0, fnC);
					emit(IrOp.MOV, a0Reg, S(sp - 1), 0);
					emit(IrOp.LOAD_K, a1Reg, 0, urlC);
					emit(IrOp.CALL, S(sp - 1), fReg, 2 | (cic << 8));
				case Op.set_home_object:
					emit(IrOp.SET_HOME_OBJ, S(sp - 2), S(sp - 1), 0);

				case _:
					throw "helder-js: unsupported QuickJS op " + op + " at pc=" + pc + " in " + p.name;
			}
			pc = next;
		}
		qToIr[qlen] = w0s.length;
		// Ensure function ends with RET_UNDEF
		emit(IrOp.RET_UNDEF, 0, 0, 0);

		// Patch jump targets & detect loop headers
		var irLen = w0s.length;
		p.loopHeaders = new Array<Bool>();
		p.loopHeaders.resize(irLen);
		for (i in 0...irLen) p.loopHeaders[i] = false;

		for (jf in jumpFixups) {
			var tgt = jf.qTarget <= qlen ? qToIr[jf.qTarget] : irLen - 1;
			if (tgt < 0) tgt = irLen - 1;
			w1s[jf.irPc] = tgt;
			var jop = w0s[jf.irPc] & 0xFF;
			if (tgt <= jf.irPc && jop != IrOp.PUSH_CATCH && jop != IrOp.GOSUB) {
				p.loopHeaders[tgt] = true;
			}
		}
		for (sf in switchFixups) {
			sf.tbl.defaultPc = sf.qDefault <= qlen ? qToIr[sf.qDefault] : irLen - 1;
			sf.tbl.targets = [for (qt in sf.qTargets) (qt <= qlen && qToIr[qt] >= 0) ? qToIr[qt] : sf.tbl.defaultPc];
		}

		// Peephole Pass 3: fold `OP S(x), ...; MOV loc, S(x)` when S(x) is not a jump target,
		// and fold `MOV S(x), loc1; MOV S(y), loc2; OP S(x), S(x), S(y)` into direct 3-address!
		var isIrTarget = new Array<Bool>();
		isIrTarget.resize(irLen);
		for (i in 0...irLen) isIrTarget[i] = false;
		for (jf in jumpFixups) {
			var t = w1s[jf.irPc];
			if (t >= 0 && t < irLen) isIrTarget[t] = true;
		}
		for (sf in switchFixups) {
			if (sf.tbl.defaultPc >= 0 && sf.tbl.defaultPc < irLen) isIrTarget[sf.tbl.defaultPc] = true;
			for (t in sf.tbl.targets) if (t >= 0 && t < irLen) isIrTarget[t] = true;
		}

		// Peephole 3a: `MOV tmp, src; OP dst, ..., tmp` or `OP tmp, a, b; MOV dst, tmp`
		// Keep it super safe: only fold `OP S(x), b, c; MOV dst, S(x)` where next instruction doesn't read S(x) (verified: put_loc always consumes S(x)!)
		// Actually `S(x)` is ONLY alive up to the instruction that consumes it. Let's fold the most frequent patterns safely:
		// 1) `MOV S(s), locA; MOV S(s+1), locB; BINOP S(s), S(s), S(s+1)` -> `NOP; NOP; BINOP S(s), locA, locB`
		// 2) `MOV S(s), locA; BINOP S(s-1), S(s-1), S(s)` -> `NOP; BINOP S(s-1), S(s-1), locA`
		// 3) `MOV S(s), locA; JMP_T/JMP_F S(s), tgt` -> `NOP; JMP_T/JMP_F locA, tgt`
		// 4) `CMP tmp0, a, b; JMP_F tmp0, tgt` -> keep as-is (JIT handles directly!)
		// Peephole Pass 3: eliminate redundant stack-slot MOVs!
		var sBase = c.localCount + 1;
		// 3a0: Fold `LOAD_INT ra, k; NEG ra, ra` -> `LOAD_INT ra, -k` (and `LOAD_K int + NEG`)
		// AND `MOV S(k), loc; TO_NUM S(k), S(k); MOV S(k+1), S(k); INC/DEC S(k+1); put_loc loc` -> `POST_INC/POST_DEC S(k), loc`!
		for (i in 0...irLen - 1) {
			var op0 = w0s[i] & 0xFF;
			var a0 = (w0s[i] >>> 8) & 0xFFF;
			var b0 = (w0s[i] >>> 20) & 0xFFF;
			var c0 = w1s[i];
			if (!isIrTarget[i + 1] && (w0s[i + 1] & 0xFF) == IrOp.NEG) {
				var a1 = (w0s[i + 1] >>> 8) & 0xFFF;
				var b1 = (w0s[i + 1] >>> 20) & 0xFFF;
				if (a1 == a0 && b1 == a0) {
					if (op0 == IrOp.LOAD_INT && c0 != 0 && c0 != (-2147483647 - 1)) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = IrOp.LOAD_INT | (a0 << 8);
						w1s[i + 1] = -c0;
						continue;
					} else if (op0 == IrOp.LOAD_K && Val.isInt(constList[c0])) {
						var ki = Val.asInt(constList[c0]);
						if (ki != 0 && ki != (-2147483647 - 1)) {
							w0s[i] = IrOp.NOP;
							w0s[i + 1] = IrOp.LOAD_INT | (a0 << 8);
							w1s[i + 1] = -ki;
							continue;
						}
					}
				}
			}
			if (op0 == IrOp.MOV && a0 >= sBase && b0 < sBase && i + 4 < irLen
				&& !isIrTarget[i + 1] && !isIrTarget[i + 2] && !isIrTarget[i + 3] && !isIrTarget[i + 4]
				&& isPutLoc[i + 4]) {
				var op1 = w0s[i + 1] & 0xFF;
				var op2 = w0s[i + 2] & 0xFF;
				var op3 = w0s[i + 3] & 0xFF;
				var a1 = (w0s[i + 1] >>> 8) & 0xFFF; var b1 = (w0s[i + 1] >>> 20) & 0xFFF;
				var a2 = (w0s[i + 2] >>> 8) & 0xFFF; var b2 = (w0s[i + 2] >>> 20) & 0xFFF;
				var a3 = (w0s[i + 3] >>> 8) & 0xFFF;
				var a4 = (w0s[i + 4] >>> 8) & 0xFFF; var b4 = (w0s[i + 4] >>> 20) & 0xFFF;
				if (op1 == IrOp.TO_NUM && a1 == a0 && b1 == a0
					&& op2 == IrOp.MOV && a2 == a0 + 1 && b2 == a0
					&& (op3 == IrOp.INC || op3 == IrOp.DEC) && a3 == a0 + 1
					&& a4 == b0 && b4 == a0 + 1) {
					w0s[i] = IrOp.NOP;
					w0s[i + 1] = IrOp.NOP;
					w0s[i + 2] = IrOp.NOP;
					w0s[i + 3] = IrOp.NOP;
					w0s[i + 4] = (op3 == IrOp.INC ? IrOp.POST_INC : IrOp.POST_DEC) | (a0 << 8) | (b0 << 20);
					w1s[i + 4] = 0;
					isPutLoc[i + 4] = false;
					continue;
				}
			}
		}
		// 3a: Fold `MOV S(s), locA; OP ...` into direct local operands
		for (i in 0...irLen - 1) {
			var op0 = w0s[i] & 0xFF;
			if (op0 == IrOp.MOV && !isIrTarget[i + 1]) {
				var dst0 = (w0s[i] >>> 8) & 0xFFF;
				var src0 = (w0s[i] >>> 20) & 0xFFF;
				if (dst0 >= sBase && src0 < sBase) {
					var op1 = w0s[i + 1] & 0xFF;
					var a1 = (w0s[i + 1] >>> 8) & 0xFFF;
					var b1 = (w0s[i + 1] >>> 20) & 0xFFF;
					var c1 = w1s[i + 1];
					// Pattern: `MOV S(s), loc1; MOV S(s+1), loc2; BINOP/CMP/GET_ELEM S(s), S(s), S(s+1)`
					if (i + 2 < irLen && !isIrTarget[i + 2] && op1 == IrOp.MOV && a1 == dst0 + 1 && b1 < sBase) {
						var op2 = w0s[i + 2] & 0xFF;
						var a2 = (w0s[i + 2] >>> 8) & 0xFFF;
						var b2 = (w0s[i + 2] >>> 20) & 0xFFF;
						var c2 = w1s[i + 2];
						if (((op2 >= IrOp.ADD && op2 <= IrOp.SHR) || (op2 >= IrOp.LT && op2 <= IrOp.SNEQ)) && a2 == dst0 && b2 == dst0 && c2 == a1) {
							w0s[i] = IrOp.NOP;
							w0s[i + 1] = IrOp.NOP;
							w0s[i + 2] = op2 | (dst0 << 8) | (src0 << 20);
							w1s[i + 2] = b1;
							continue;
						}
						if (op2 == IrOp.GET_ELEM && a2 == dst0 && b2 == dst0 && (c2 & 0xFFF) == a1) {
							w0s[i] = IrOp.NOP;
							w0s[i + 1] = IrOp.NOP;
							w0s[i + 2] = op2 | (dst0 << 8) | (src0 << 20);
							w1s[i + 2] = (c2 & ~0xFFF) | b1;
							continue;
						}
					}
					if ((op1 == IrOp.JMP_T || op1 == IrOp.JMP_F || op1 == IrOp.SWITCH_INT) && a1 == dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (src0 << 8) | (b1 << 20);
					} else if (((op1 >= IrOp.ADD && op1 <= IrOp.SHR) || (op1 >= IrOp.LT && op1 <= IrOp.SNEQ)) && c1 == dst0 && a1 != dst0 && b1 != dst0) {
						w0s[i] = IrOp.NOP;
						w1s[i + 1] = src0;
					} else if (op1 == IrOp.GET_ELEM && (c1 & 0xFFF) == dst0 && a1 == dst0 - 1 && b1 != dst0) {
						w0s[i] = IrOp.NOP;
						w1s[i + 1] = (c1 & ~0xFFF) | src0;
					} else if (op1 == IrOp.SET_ELEM && (c1 & 0xFFF) == dst0 && a1 != dst0 && b1 != dst0) {
						w0s[i] = IrOp.NOP;
						w1s[i + 1] = (c1 & ~0xFFF) | src0;
					} else if (op1 == IrOp.RET && a1 == dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (src0 << 8);
					} else if (op1 == IrOp.SET_PROP && b1 == dst0 && a1 != dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (a1 << 8) | (src0 << 20);
					} else if (op1 == IrOp.GET_PROP && a1 == dst0 && b1 == dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (dst0 << 8) | (src0 << 20);
					} else if (op1 == IrOp.GET_LEN && a1 == dst0 && b1 == dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (dst0 << 8) | (src0 << 20);
					} else if ((op1 == IrOp.NEG || op1 == IrOp.LNOT || op1 == IrOp.BNOT || op1 == IrOp.POS || op1 == IrOp.TO_NUM) && a1 == dst0 && b1 == dst0) {
						w0s[i] = IrOp.NOP;
						w0s[i + 1] = op1 | (dst0 << 8) | (src0 << 20);
					} else {
						// Forward scan up to 16 ops in same basic block to fold `MOV S(k), localArr; ...; GET_ELEM/SET_ELEM S(k), ...`!
						var lim = i + 16 < irLen ? i + 16 : irLen;
						var j = i + 1;
						while (j < lim) {
							if (isIrTarget[j]) break;
							var jw0 = w0s[j];
							var jop = jw0 & 0xFF;
							var jra = (jw0 >>> 8) & 0xFFF;
							var jrb = (jw0 >>> 20) & 0xFFF;
							var jc  = w1s[j];
							if (jop == IrOp.GET_ELEM && jra == dst0 && jrb == dst0 && (jc & 0xFFF) != dst0) {
								w0s[i] = IrOp.NOP;
								w0s[j] = jop | (dst0 << 8) | (src0 << 20);
								break;
							}
							if (jop == IrOp.SET_ELEM && jra == dst0 && jrb != dst0 && (jc & 0xFFF) != dst0) {
								w0s[i] = IrOp.NOP;
								w0s[j] = jop | (src0 << 8) | (jrb << 20);
								break;
							}
							// Stop if control flow, call touching stack slots <= dst0, or any read/write of dst0 or write of src0!
							if ((jop >= IrOp.JMP && jop <= IrOp.SWITCH_INT) || jop == IrOp.RET || jop == IrOp.RET_UNDEF || jop == IrOp.THROW
								|| jop == IrOp.NEW_ARR || jop == IrOp.APPLY_CALL) break;
							if ((jop == IrOp.CALL || jop == IrOp.CALL_METHOD || jop == IrOp.CALL_NEW) && jrb <= dst0) break;
							if (jra == dst0 || jrb == dst0) break;
							if (jra == src0 && jop != IrOp.SET_PROP && jop != IrOp.DEF_PROP && jop != IrOp.SET_ELEM && jop != IrOp.SET_GLOB && jop != IrOp.SET_UPVAL) break;
							if (((jop >= IrOp.ADD && jop <= IrOp.SHR) || (jop >= IrOp.LT && jop <= IrOp.INSTANCEOF)) && jc == dst0) break;
							if ((jop == IrOp.GET_ELEM || jop == IrOp.SET_ELEM) && (jc & 0xFFF) == dst0) break;
							j++;
						}
					}
				}
			}
		}
		// 3a2: Fuse `(a + b) | 0`, `(a - b) | 0`, `(a / b) | 0` -> ADD_I32 / SUB_I32 / DIV_I32!
		for (i in 0...irLen - 2) {
			var op0 = w0s[i] & 0xFF;
			if (op0 != IrOp.ADD && op0 != IrOp.SUB && op0 != IrOp.DIV) continue;
			var dst0 = (w0s[i] >>> 8) & 0xFFF;
			var b0 = (w0s[i] >>> 20) & 0xFFF;
			var c0 = w1s[i];
			if (dst0 < sBase) continue;
			var j1 = i + 1;
			while (j1 < irLen && (w0s[j1] & 0xFF) == IrOp.NOP && !isIrTarget[j1]) j1++;
			if (j1 >= irLen - 1 || isIrTarget[j1]) continue;
			var op1 = w0s[j1] & 0xFF;
			var a1 = (w0s[j1] >>> 8) & 0xFFF;
			var c1 = w1s[j1];
			var isZero = (op1 == IrOp.LOAD_INT && c1 == 0)
				|| (op1 == IrOp.LOAD_K && Val.isInt(constList[c1]) && Val.asInt(constList[c1]) == 0);
			if (!isZero || a1 < sBase || a1 == dst0) continue;
			var j2 = j1 + 1;
			while (j2 < irLen && (w0s[j2] & 0xFF) == IrOp.NOP && !isIrTarget[j2]) j2++;
			if (j2 >= irLen || isIrTarget[j2]) continue;
			var op2 = w0s[j2] & 0xFF;
			var a2 = (w0s[j2] >>> 8) & 0xFFF;
			var b2 = (w0s[j2] >>> 20) & 0xFFF;
			var c2 = w1s[j2];
			if (op2 == IrOp.BOR && ((b2 == dst0 && c2 == a1) || (b2 == a1 && c2 == dst0))) {
				var newOp = op0 == IrOp.ADD ? IrOp.ADD_I32 : (op0 == IrOp.SUB ? IrOp.SUB_I32 : IrOp.DIV_I32);
				w0s[i] = IrOp.NOP;
				w0s[j1] = IrOp.NOP;
				w0s[j2] = newOp | (a2 << 8) | (b0 << 20);
				w1s[j2] = c0;
			}
		}
		// 3b: Fold `OP S(s), ...; put_loc locDst` -> `OP locDst, ...; NOP`! (100% sound: put_loc consumes S(s)!)
		for (i in 0...irLen - 1) {
			if (!isIrTarget[i + 1] && isPutLoc[i + 1]) {
				var op0 = w0s[i] & 0xFF;
				var dst0 = (w0s[i] >>> 8) & 0xFFF;
				var b0 = (w0s[i] >>> 20) & 0xFFF;
				var dst1 = (w0s[i + 1] >>> 8) & 0xFFF;
				var src1 = (w0s[i + 1] >>> 20) & 0xFFF;
				if (dst0 >= sBase && src1 == dst0 && dst1 < sBase) {
					var isSafeProd = (op0 >= IrOp.MOV && op0 <= IrOp.LOAD_THIS)
						|| (op0 >= IrOp.ADD && op0 <= IrOp.TYPEOF)
						|| (op0 >= IrOp.ADD_INT && op0 <= IrOp.IS_NULL)
						|| (op0 >= IrOp.ADD_I32 && op0 <= IrOp.DIV_I32)
						|| op0 == IrOp.GET_PROP || op0 == IrOp.GET_LEN || op0 == IrOp.GET_ELEM
						|| op0 == IrOp.GET_GLOB || op0 == IrOp.GET_GLOB_UNDEF
						|| op0 == IrOp.GET_CELL || op0 == IrOp.GET_UPVAL
						|| op0 == IrOp.NEW_OBJ || op0 == IrOp.NEW_ARR || op0 == IrOp.CLOSURE || op0 == IrOp.GET_ARGUMENTS
						|| op0 == IrOp.CALL || op0 == IrOp.CALL_METHOD || op0 == IrOp.CALL_NEW;
					if (isSafeProd) {
						w0s[i] = op0 | (dst1 << 8) | (b0 << 20);
						w0s[i + 1] = IrOp.NOP;
						isPutLoc[i + 1] = false;
					}
				}
			}
		}

		// Allocate flat off-heap instruction buffer & tables
		p.insLen = irLen;
		p.ins = LibC.malloc((irLen * 8 : I64));
		for (i in 0...irLen) {
			Mem.setI32(p.ins, i * 8, w0s[i]);
			Mem.setI32(p.ins, i * 8 + 4, w1s[i]);
		}

		p.constsLen = constList.length;
		p.consts = constList.length > 0 ? LibC.malloc((constList.length * 8 : I64)) : Ptr.nil();
		for (i in 0...constList.length) Mem.setI64(p.consts, i * 8, constList[i]);

		p.propIcLen = propIcNames.length;
		p.propIcs = propIcNames.length > 0 ? Heap.rawCalloc(propIcNames.length * Val.PIC_SIZE) : Ptr.nil();
		for (i in 0...propIcNames.length) {
			Mem.setPtr(p.propIcs, i * Val.PIC_SIZE + Val.PIC_NAME, propIcNames[i]);
			Mem.setI32(p.propIcs, i * Val.PIC_SIZE + Val.PIC_OWNER, p.id);
		}

		p.callIcLen = callIcCount;
		p.callIcs = callIcCount > 0 ? Heap.rawCalloc(callIcCount * Val.CIC_SIZE) : Ptr.nil();
		for (i in 0...callIcCount) {
			Mem.setI32(p.callIcs, i * Val.CIC_SIZE + Val.CIC_PID, -1); // empty
			Mem.setI32(p.callIcs, i * Val.CIC_SIZE + Val.CIC_OWNER, p.id);
		}

		p.elemIcLen = elemIcCount;
		p.elemIcs = elemIcCount > 0 ? Heap.rawCalloc(elemIcCount * Val.EIC_SIZE) : Ptr.nil();
		for (i in 0...elemIcCount) Mem.setI32(p.elemIcs, i * Val.EIC_SIZE + Val.EIC_OWNER, p.id);

		// Off-heap FnMeta
		p.meta = Heap.rawCalloc(Val.FM_SIZE);
		Mem.setPtr(p.meta, Val.FM_ENTRY, Ptr.nil());
		Mem.setPtr(p.meta, Val.FM_CONSTS, p.consts);
		Mem.setPtr(p.meta, Val.FM_PROP_ICS, p.propIcs);
		Mem.setPtr(p.meta, Val.FM_CALL_ICS, p.callIcs);
		Mem.setPtr(p.meta, Val.FM_ELEM_ICS, p.elemIcs);
		Mem.setI32(p.meta, Val.FM_NUM_REGS, p.numRegs);
		Mem.setI32(p.meta, Val.FM_ARG_COUNT, p.argCount);
		Mem.setI32(p.meta, Val.FM_HOT, 0);
		Mem.setI32(p.meta, Val.FM_PROTO_ID, p.id);
		Mem.setI32(p.meta, Val.FM_JIT_STATE, (p.funcKind != 0 || p.hasPriv) ? -1 : 0);
		Mem.setI32(p.meta, Val.FM_LOCAL_CNT, p.localCount);
		Mem.setI32(p.meta, Val.FM_THIS_REG, p.thisReg);
		Mem.setI32(p.meta, Val.FM_FRAME_BYTES, (p.numRegs * 8 + 15) & ~15);
		var fmFlags = ((p.isClassCtor || p.hasCheckCtor || p.needsNewTarget) ? 1 : 0) | (p.isDerivedCtor ? 2 : 0);
		Mem.setI32(p.meta, Val.FM_FLAGS, fmFlags);

		// Detect forwarding constructor wrapper: `function() { this.<key>.apply(this, arguments); }`
		if (!isScript && p.argCount == 0 && p.closureVars.length == 0 && !p.isClassCtor && !p.isDerivedCtor && !p.hasCatch && irLen <= 14 && propIcNames.length == 2 && callIcCount == 1) {
			var gp0:Ptr = Ptr.nil(), gp1:Ptr = Ptr.nil();
			var nArgsOp = 0, nCallMeth = 0, ok = true;
			for (i in 0...irLen) {
				var iop = w0s[i] & 0xFF;
				var ia = (w0s[i] >>> 8) & 0xFFF;
				var ib = (w0s[i] >>> 20) & 0xFFF;
				var ic = w1s[i];
				switch iop {
					case IrOp.MOV | IrOp.LOAD_THIS | IrOp.RET_UNDEF | IrOp.LOAD_SPEC | IrOp.NOP:
					case IrOp.GET_PROP:
						var kn = propIcNames[ic];
						if (gp0.isNull()) gp0 = kn;
						else if (gp1.isNull()) gp1 = kn;
						else ok = false;
					case IrOp.GET_ARGUMENTS:
						nArgsOp++;
					case IrOp.CALL_METHOD:
						if ((ic & 0xFF) == 2) nCallMeth++; else ok = false;
					case _:
						ok = false;
				}
			}
			if (ok && !gp0.isNull() && !gp1.isNull() && nArgsOp == 1 && nCallMeth == 1 && Heap.toHx(gp1) == "apply") {
				p.forwardInitKey = gp0;
			}
		}

		// Detect virtual `arguments` (non-escaping: only read via .length and [i], no formal param writes)
		if (!isScript && p.forwardInitKey.isNull() && p.closureVars.length == 0 && !p.isClassCtor && !p.isDerivedCtor && !p.hasCatch && p.argCount <= 8) {
			var hasGetArgs = false, hasRest = false, formalWrite = false;
			var isArg = [for (_ in 0...p.numRegs) false];
			var locArg = [for (_ in 0...sBase) false];
			var locNonArg = [for (_ in 0...sBase) false];
			var ok = true;
			for (pass in 0...2) {
				for (r in sBase...p.numRegs) isArg[r] = false;
				for (i in 0...irLen) {
					var iop = w0s[i] & 0xFF;
					var ia = (w0s[i] >>> 8) & 0xFFF;
					var ib = (w0s[i] >>> 20) & 0xFFF;
					var ic = w1s[i];
					if (iop == IrOp.REST_ARGS || iop == IrOp.APPLY_CALL) { hasRest = true; break; }
					if (iop == IrOp.GET_ARGUMENTS) {
						hasGetArgs = true;
						isArg[ia] = true;
						if (ia < sBase) locArg[ia] = true;
						continue;
					}
					if (iop == IrOp.NOP || iop == IrOp.LOOP || iop == IrOp.JMP || iop == IrOp.RET_UNDEF) continue;
					if (iop == IrOp.MOV) {
						if (ia < p.argCount) formalWrite = true;
						var srcIsArg = ib < p.numRegs && isArg[ib];
						isArg[ia] = srcIsArg;
						if (ia < sBase) { if (srcIsArg) locArg[ia] = true else locNonArg[ia] = true; }
						continue;
					}
					// Check reads before updating `ia`
					if (iop == IrOp.GET_LEN || (iop == IrOp.GET_PROP && propIcNames[ic] == Rt.sLength)) {
						// Allowed read of `arguments`
					} else if (iop == IrOp.GET_ELEM) {
						if ((ic & 0xFFF) < p.numRegs && isArg[ic & 0xFFF]) { ok = false; break; }
					} else if (iop == IrOp.CALL || iop == IrOp.CALL_METHOD || iop == IrOp.CALL_NEW) {
						var na = ic & 0xFF;
						var cnt = (iop == IrOp.CALL ? 1 : 2) + na;
						for (k in 0...cnt) if (ib + k < p.numRegs && isArg[ib + k]) { ok = false; break; }
						if (!ok) break;
					} else if (iop == IrOp.NEW_ARR) {
						for (k in 0...ic) if (ib + k < p.numRegs && isArg[ib + k]) { ok = false; break; }
						if (!ok) break;
					} else if (iop == IrOp.SET_PROP || iop == IrOp.DEF_PROP || iop == IrOp.SET_ELEM) {
						if ((ia < p.numRegs && isArg[ia]) || (ib < p.numRegs && isArg[ib])) { ok = false; break; }
						if (iop == IrOp.SET_ELEM && (ic & 0xFFF) < p.numRegs && isArg[ic & 0xFFF]) { ok = false; break; }
						continue;
					} else {
						if (iop == IrOp.RET || iop == IrOp.THROW || iop == IrOp.JMP_T || iop == IrOp.JMP_F
							|| iop == IrOp.SET_GLOB || iop == IrOp.SET_UPVAL || iop == IrOp.SET_CELL
							|| iop == IrOp.INC || iop == IrOp.DEC) {
							if (ia < p.numRegs && isArg[ia]) { ok = false; break; }
						}
						if (ib < p.numRegs && isArg[ib]) { ok = false; break; }
						if (((iop >= IrOp.ADD && iop <= IrOp.SHR) || (iop >= IrOp.LT && iop <= IrOp.INSTANCEOF)
							|| (iop >= IrOp.LT_JMP && iop <= IrOp.NGTE_JMP) || (iop >= IrOp.ADD_I32 && iop <= IrOp.DIV_I32))
							&& ic >= 0 && ic < p.numRegs && isArg[ic]) { ok = false; break; }
					}
					// Update write target `ia` (non-arg result)
					if (iop != IrOp.JMP_T && iop != IrOp.JMP_F && !(iop >= IrOp.LT_JMP && iop <= IrOp.SWITCH_INT)
						&& iop != IrOp.RET && iop != IrOp.THROW && iop != IrOp.SET_GLOB && iop != IrOp.SET_UPVAL
						&& iop != IrOp.INC_UPVAL && iop != IrOp.SET_CELL) {
						if (ia < p.numRegs) isArg[ia] = false;
						if (ia < sBase) locNonArg[ia] = true;
						if (ia < p.argCount) formalWrite = true;
					}
				}
				if (!ok || hasRest || formalWrite) break;
			}
			if (ok && hasGetArgs && !hasRest && !formalWrite) {
				for (r in 0...sBase) if (locArg[r] && locNonArg[r]) { ok = false; break; }
				if (ok) {
					p.virtualArgs = true;
					p.vaBaseReg = p.numRegs;
					p.vaLenReg = p.numRegs + 8;
					p.numRegs += 9;
					p.vaArgVregs = [for (r in 0...sBase) if (locArg[r]) r];
					Mem.setI32(p.meta, Val.FM_NUM_REGS, p.numRegs);
					Mem.setI32(p.meta, Val.FM_FRAME_BYTES, (p.numRegs * 8 + 15) & ~15);
					Mem.setI32(p.meta, Val.FM_FLAGS, fmFlags | 4);
				}
			}
		}

		// Size-hint object literals (NEW_OBJ c = inlineN: 2/4/8) and constructors (p.ctorInlineN = 2/4/8)
		var thisSetProps = 0;
		var hasThisCall = false;
		var thisAliases:Array<Int> = [p.thisReg];
		for (i in 0...irLen) {
			var iop = w0s[i] & 0xFF;
			var ia = (w0s[i] >>> 8) & 0xFFF;
			var ib = (w0s[i] >>> 20) & 0xFFF;
			if (iop == IrOp.NEW_OBJ) {
				var k = 0;
				var j = i + 1;
				while (j < irLen && j < i + 20) {
					var jop = w0s[j] & 0xFF;
					var ja = (w0s[j] >>> 8) & 0xFFF;
					if (jop == IrOp.DEF_PROP && ja == ia) { k++; j++; continue; }
					if (IrOp.isJumpOp(jop) || jop == IrOp.SWITCH_INT || jop == IrOp.RET || jop == IrOp.RET_UNDEF || jop == IrOp.THROW) break;
					if (ja == ia) break;
					j++;
				}
				var inlN = (k > 0 && k <= 2) ? 2 : (k > 4 ? 8 : 4);
				Mem.setI32(p.ins, i * 8 + 4, inlN);
			} else if (iop == IrOp.LOAD_THIS || (iop == IrOp.MOV && thisAliases.indexOf(ib) >= 0)) {
				if (thisAliases.indexOf(ia) < 0) thisAliases.push(ia);
			} else if (iop == IrOp.SET_PROP && thisAliases.indexOf(ia) >= 0) {
				thisSetProps++;
			} else if (iop == IrOp.CALL || iop == IrOp.CALL_METHOD || iop == IrOp.CALL_SUPER) {
				hasThisCall = true;
			} else if (ia != p.thisReg && thisAliases.indexOf(ia) >= 0 && iop != IrOp.DEF_PROP && iop != IrOp.SET_ELEM && iop != IrOp.JMP_T && iop != IrOp.JMP_F && iop != IrOp.RET) {
				thisAliases.remove(ia);
			}
		}
		p.ctorInlineN = (p.isDerivedCtor || hasThisCall || thisSetProps > 4) ? 8 : (thisSetProps > 0 && thisSetProps <= 2 ? 2 : 4);

		return p;
	}
}

// Ir.globalSpecial: global id's attribute bits: GLOB_ACCESSOR and GLOB_READONLY in the high nibble of its
// write-state byte, GLOB_HIDDEN and GLOB_PERMANENT in Ir.globalAttrs
@:hxmc.unsafe(gc)
abstract GlobalSpecial(Int) {
	public inline function new() this = 0;

	@:arrayAccess inline function get(id:Int):Int
		return (Mem.getU8(Ir.globals, Ir.GLOB_STATE_OFF - id) >> 4) | Ir.globalAttrs[id];

	@:arrayAccess inline function set(id:Int, bits:Int):Int {
		var binding = bits & (Ir.GLOB_ACCESSOR | Ir.GLOB_READONLY);
		Mem.setI8(Ir.globals, Ir.GLOB_STATE_OFF - id, (Mem.getU8(Ir.globals, Ir.GLOB_STATE_OFF - id) & 15) | (binding << 4));
		Ir.globalAttrs[id] = bits & ~(Ir.GLOB_ACCESSOR | Ir.GLOB_READONLY);
		return bits;
	}
}
