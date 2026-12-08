package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.Builtins;
import helder.js.Frames;
import helder.js.Kind;
import helder.js.Lib;
import helder.js.Seed;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.Operators;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Run;
import helder.js.eval.Slots;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import hxmc.I64;
import hxmc.rt.Types;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.UInt8;

@:hxmc.unsafe
class SlotsCompiled {
	// Off-heap 32-byte struct:
	//   [+0]  fastEntry:Ptr
	//   [+8]  numConsts:Ptr
	//   [+16] argCount:Int32
	//   [+20] localCount:Int32
	//   [+24] frameSize:Int32 (localCount + maxStack)
	//   [+28] flags:Int32 (bit 0: needArgs, bit 1: strict || isArrow, bit 2: isClassConstructor)
	public final info:Ptr;
	public final osrPcs:Null<Array<Int>>;
	public final osrAddrs:Null<Array<Ptr>>;
	public final enterFromHaxe:Bool;

	public function new(info:Ptr, enterFromHaxe:Bool, ?osrPcs:Array<Int>, ?osrAddrs:Array<Ptr>) {
		this.info = info;
		this.enterFromHaxe = enterFromHaxe;
		this.osrPcs = osrPcs;
		this.osrAddrs = osrAddrs;
	}

	public function findOsr(pc:Int):Ptr {
		if (osrPcs == null) return Ptr.nil();
		for (i in 0...osrPcs.length) if (osrPcs[i] == pc) return osrAddrs[i];
		return Ptr.nil();
	}
}

// Compact ARM64 Baseline JIT operating directly in-place on Slots (Slots.refs / Slots.nums / Slots.tags).
//
// Design invariants:
//   1. Zero-copy shadow stack: locals and operands stay in Slots.refs (hxmc shadow stack),
//      Slots.nums (off-heap double*), and Slots.tags (off-heap uint8*).
//   2. Thread stays in RUNNING state (entered via Mem.callRef2, helpers via @:hxmc.export):
//      no rt_blocking_enter/leave atomic barriers; no other thread can collect between helpers.
//   3. Zero GC pointers in callee-saved registers (X19..X25 hold only shadow-stack or malloc'd
//      addresses). Per-frame GC roots [f, consts, refs, self, undef, UNINIT] live in a 48-byte
//      shadow-stack meta block (X23) that hxmc's collector scans and updates in place.
//   4. Static operand-stack height (spAt[pc]) eliminates runtime SP tracking and uses constant
//      ARM64 immediate offsets for every slot access.
//   5. All slow paths live out-of-line at the end of each function for tight hot-loop I-cache.
@:hxmc.unsafe(gc)
class SlotsJit {
	public static var enabled = true;
	public static var threshold = 64;
	public static var compiledCount(default, null) = 0;

	static inline var MAX_SLOTS = 512;
	static inline var MAX_BC_LEN = 4096;
	static inline var META_SLAB = 64;
	static inline var FAST_FRAMES = 128;

	// Reusable compiler scratch buffers (avoid per-compile Map/Array churn)
	static final spAtBuf:Array<Int> = [];
	static final labelAtBuf:Array<Int> = [];
	static final workBuf:Array<Int> = [];
	static final backBuf:Array<Int> = [];

	// typeFlags bitmask
	static inline var TF_JSOBJ = 1;
	static inline var TF_JSARR = 2;
	static inline var TF_JSFN = 4;
	static inline var TF_STR = 8;
	static inline var TF_BOXFLOAT = 16;
	static inline var TF_BOXINT = 32;
	static inline var TF_BOXBOOL = 64;
	static inline var TF_TYPED = 128;

	// rtTable indices (X24)
	static inline var RT_TYPE_FLAGS = 0;
	static inline var RT_BOOL_FALSE = 1;
	static inline var RT_BOOL_TRUE = 2;
	static inline var RT_SMALL_INTS = 3;
	static inline var RT_SHAPES_EPOCH = 4;
	static inline var RT_YOUNG_START = 5;
	static inline var RT_YOUNG_END = 6;
	static inline var RT_WRITE_BARRIER = 7;
	static inline var RT_HX_BOX_FLOAT = 8;
	static inline var RT_RUN_TOP = 9;
	static inline var RT_RUN_DEPTH = 10;
	static inline var RT_RUN_HIGH_DEPTH = 11;
	static inline var RT_RUN_ACTIVE_DEPTH = 12;
	static inline var RT_RUN_LEX_EPOCH = 13;
	static inline var RT_SLOTS_END = 14;
	static inline var RT_STUB_SET_REF_WB = 15;
	static inline var RT_STUB_GET_FIELD = 16;
	static inline var RT_STUB_GET_FIELD_MISS = 17;
	static inline var RT_STUB_PUT_FIELD = 18;
	static inline var RT_STUB_GET_ARRAY_EL = 19;
	static inline var RT_STUB_PUT_ARRAY_EL = 20;
	static inline var RT_STUB_GET_VAR = 21;
	static inline var RT_STUB_CALL = 22;
	static inline var RT_STUB_CALL_METHOD = 23;
	static inline var RT_H_GET_FIELD = 24;
	static inline var RT_H_PUT_FIELD = 25;
	static inline var RT_H_GET_ARRAY_EL = 26;
	static inline var RT_H_PUT_ARRAY_EL = 27;
	static inline var RT_H_GET_LENGTH = 28;
	static inline var RT_H_CALL = 29;
	static inline var RT_H_CALL_METHOD = 30;
	static inline var RT_H_CALL_CTOR = 31;
	static inline var RT_H_BINOP = 32;
	static inline var RT_H_UNOP = 33;
	static inline var RT_H_CMP = 34;
	static inline var RT_H_CMP_LOC_NUM = 35;
	static inline var RT_H_TRUTH = 36;
	static inline var RT_H_LOC_SLOW = 37;
	static inline var RT_H_VAR_OP = 38;
	static inline var RT_H_MISC = 39;
	static inline var RT_COUNT = 40;

	// Dynamic field offsets probed once at init()
	static var initialized = false;
	static var available = false;
	static var rtTable:Ptr = Ptr.nil();
	static var typeFlags:Ptr = Ptr.nil();
	static var stubEnter:Ptr = Ptr.nil();
	static var stubGetFieldMissOff = 0;

	static var tHole = -1;
	static var arrayShapeId = 0;
	static var proxyBit = -1;

	static var offObjProto = -1;
	static var offObjShape = -1;
	static var offObjS0 = -1;
	static var offObjSlots = -1;
	static var offObjBits = -1;

	static var offArrNums = -1;
	static var offArrItems = -1;
	static var offArrLen = -1;

	static var offShapeId = -1;
	static var offShapeVersion = -1;

	static var offSiteOwnShape = -1;
	static var offSiteOwnSlot = -1;
	static var offSiteProtoShape = -1;
	static var offSiteProtoObj = -1;
	static var offSiteProtoHolder = -1;
	static var offSiteProtoSlot = -1;
	static var offSiteProtoEpoch = -1;
	static var offSiteFound = -1;

	static var offFoundKind = -1;
	static var offFoundShape = -1;
	static var offFoundSlot = -1;
	static var offFoundProto = -1;
	static var offFoundHolder = -1;
	static var offFoundEpoch = -1;

	static var offRefV = -1;
	static var offRefN = -1;
	static var offRefIsNum = -1;

	static var offGcEpoch = -1;
	static var offGcLex = -1;
	static var offGcShape = -1;
	static var offGcSlot = -1;
	static var offGcVersion = -1;

	static var offFnCode = -1;
	static var offClosureCode = -1;
	static var offClosureRefs = -1;
	static var offClosureRealm = -1;
	static var offCodeConsts = -1;
	static var offCodeJitState = -1;
	static var offCodeJitEntry = -1;
	static var offCompInfo = -1;

	static var offFrameFn = -1;
	static var offFrameC = -1;
	static var offFrameSelf = -1;
	static var offFrameS = -1;
	static var offFrameBase = -1;
	static var offFrameStackBase = -1;
	static var offFrameSp = -1;
	static var offFramePc = -1;
	static var offFrameNewTarget = -1;
	static var offFrameArgs = -1;
	static var offFrameSavedTop = -1;
	static var offFrameCaller = -1;

	static var offTaBuffer = -1;
	static var offTaOffset = -1;
	static var offTaCount = -1;
	static var offTaKind = -1;
	static var offBufData = -1;
	static var offBytesB = -1;

	public static var thrownError:Dynamic = null;
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;
	public static var outVal:Dynamic = null;

	// ---- Field offset probing (100% immune to Haxe/hxmc field reordering) ----

	static function findRefOff(obj:Dynamic, target:Dynamic):Int {
		var p = Mem.addr(obj), tp = Mem.addr(target), n = Types.nslots(obj);
		for (i in 0...n) if (Mem.getPtr(p, i * 8) == tp) return i * 8;
		return -1;
	}

	static function findI32Off(obj:Dynamic, target:Int):Int {
		var p = Mem.addr(obj), n = Types.nslots(obj) * 2;
		for (i in 0...n) if (Mem.getI32(p, i * 4) == target) return i * 4;
		return -1;
	}

	static function findF64Off(obj:Dynamic, target:Float):Int {
		var p = Mem.addr(obj), tb = Mem.f64Bits(target), n = Types.nslots(obj);
		for (i in 0...n) if (Mem.getI64(p, i * 8) == tb) return i * 8;
		return -1;
	}

	static function findPtrOff(obj:Dynamic, target:Ptr):Int {
		var p = Mem.addr(obj), n = Types.nslots(obj);
		for (i in 0...n) if (Mem.getPtr(p, i * 8) == target) return i * 8;
		return -1;
	}

	static function probeOffsets():Bool {
		tHole = Mem.typeIndexOf(Values.Hole);
		arrayShapeId = Shapes.array.id;
		proxyBit = 0;
		var pm = JsObject.PROXY;
		while (proxyBit < 32 && (pm & (1 << proxyBit)) == 0) proxyBit++;
		if (proxyBit >= 32) return false;

		// Probe JsObject
		var pProto = new JsObject(null);
		var pShape = new Shape(null, [], [], false, true);
		var pObj = new JsObject(pProto);
		pObj.shape = pShape;
		var p0 = new JsObject(null), p1 = new JsObject(null), p2 = new JsObject(null), p3 = new JsObject(null);
		var pSlots:Array<Dynamic> = [p0];
		pObj.s0 = p0;
		pObj.s1 = p1;
		pObj.s2 = p2;
		pObj.s3 = p3;
		pObj.slots = pSlots;
		pObj.bits = 0x13572468;
		offObjProto = findRefOff(pObj, pProto);
		offObjShape = findRefOff(pObj, pShape);
		offObjS0 = findRefOff(pObj, p0);
		var offS1 = findRefOff(pObj, p1);
		var offS2 = findRefOff(pObj, p2);
		var offS3 = findRefOff(pObj, p3);
		offObjSlots = findRefOff(pObj, pSlots);
		offObjBits = findI32Off(pObj, 0x13572468);
		if (offObjProto < 0 || offObjShape < 0 || offObjS0 < 0 || offS1 != offObjS0 + 8 || offS2 != offObjS0 + 16 || offS3 != offObjS0 + 24 || offObjSlots < 0 || offObjBits < 0)
			return false;

		// Probe Shape.id and Shape.version
		pShape.version = 0x24681357;
		offShapeId = findI32Off(pShape, pShape.id);
		offShapeVersion = findI32Off(pShape, 0x24681357);
		if (offShapeId < 0 || offShapeVersion < 0) return false;

		// Probe JsArray
		var pNums:Array<Float> = [1.25];
		var pArrN = new JsArray(null, null, pNums);
		pArrN.length = 123456.75;
		offArrNums = findRefOff(pArrN, pNums);
		offArrLen = findF64Off(pArrN, 123456.75);
		var pItems:Array<Dynamic> = [p0];
		var pArrI = new JsArray(null, pItems, null);
		offArrItems = findRefOff(pArrI, pItems);
		if (offArrNums < 0 || offArrItems < 0 || offArrLen < 0) return false;

		// Probe Sites.Site
		var sOwn = new Shape(null, [], [], false, true);
		var sPro = new Shape(null, [], [], false, true);
		var site = new Sites.Site("probe");
		site.ownShape = sOwn;
		site.ownSlot = 0x1122334;
		site.protoShape = sPro;
		site.protoObj = p0;
		site.protoHolder = p1;
		site.protoSlot = 0x2233445;
		site.protoEpoch = 0x3344556;
		offSiteOwnShape = findRefOff(site, sOwn);
		offSiteOwnSlot = findI32Off(site, 0x1122334);
		offSiteProtoShape = findRefOff(site, sPro);
		offSiteProtoObj = findRefOff(site, p0);
		offSiteProtoHolder = findRefOff(site, p1);
		offSiteProtoSlot = findI32Off(site, 0x2233445);
		offSiteProtoEpoch = findI32Off(site, 0x3344556);
		offSiteFound = findRefOff(site, site.found);
		if (offSiteOwnShape < 0 || offSiteOwnSlot < 0 || offSiteProtoShape < 0 || offSiteProtoObj < 0 || offSiteProtoHolder < 0 || offSiteProtoSlot < 0 || offSiteProtoEpoch < 0 || offSiteFound < 0)
			return false;

		// Probe Sites.Found
		var savedEpoch = Shapes.epoch;
		Shapes.epoch = 0x4455667;
		var fd = new Sites.Found(0x1234567, sOwn, 0x2345678, p0, p1, sPro);
		Shapes.epoch = savedEpoch;
		offFoundKind = findI32Off(fd, 0x1234567);
		offFoundShape = findRefOff(fd, sOwn);
		offFoundSlot = findI32Off(fd, 0x2345678);
		offFoundProto = findRefOff(fd, p0);
		offFoundHolder = findRefOff(fd, p1);
		offFoundEpoch = findI32Off(fd, 0x4455667);
		if (offFoundKind < 0 || offFoundShape < 0 || offFoundSlot < 0 || offFoundProto < 0 || offFoundHolder < 0 || offFoundEpoch < 0)
			return false;

		// Probe Ref
		var r1 = new Ref(p0, 98765.5, false);
		var r2 = new Ref(p0, 98765.5, true);
		offRefV = findRefOff(r1, p0);
		offRefN = findF64Off(r1, 98765.5);
		var pR1 = Mem.addr(r1), pR2 = Mem.addr(r2), rBytes = Types.nslots(r1) * 8;
		offRefIsNum = -1;
		for (i in 0...rBytes) {
			if (Mem.getU8(pR1, i) == 0 && Mem.getU8(pR2, i) == 1) {
				offRefIsNum = i;
				break;
			}
		}
		if (offRefV < 0 || offRefN < 0 || offRefIsNum < 0) return false;

		// Probe GlobalCache
		var gc = new GlobalCache("probe_gc");
		var pLex = new Run.LexRef(p0, false);
		gc.epoch = 0x1111222;
		gc.lex = pLex;
		gc.shape = sOwn;
		gc.slot = 0x2222333;
		gc.version = 0x3333444;
		offGcEpoch = findI32Off(gc, 0x1111222);
		offGcLex = findRefOff(gc, pLex);
		offGcShape = findRefOff(gc, sOwn);
		offGcSlot = findI32Off(gc, 0x2222333);
		offGcVersion = findI32Off(gc, 0x3333444);
		if (offGcEpoch < 0 || offGcLex < 0 || offGcShape < 0 || offGcSlot < 0 || offGcVersion < 0) return false;

		// Probe JsFunction, Closure, Code, SlotsCompiled
		var pConsts = new Vector<Dynamic>(1);
		pConsts[0] = p0;
		var pCode = new Code();
		pCode.consts = pConsts;
		var pComp = new SlotsCompiled(Mem.addr(p1), true);
		pCode.jitState = 0x5566778;
		pCode.jitEntry = pComp;
		var pRefs = new Vector<Ref>(1);
		pRefs[0] = r1;
		var pRealm = new Run.Realm(pObj);
		var pClo = new Run.Closure(pCode, pRefs);
		pClo.realm = pRealm;
		var pFn = new JsFunction(null, JsFunction.PLAIN, "probe_fn", 0);
		pFn.code = pClo;
		offFnCode = findRefOff(pFn, pClo);
		offClosureCode = findRefOff(pClo, pCode);
		offClosureRefs = findRefOff(pClo, pRefs);
		offClosureRealm = findRefOff(pClo, pRealm);
		offCodeConsts = findRefOff(pCode, pConsts);
		offCodeJitState = findI32Off(pCode, 0x5566778);
		offCodeJitEntry = findRefOff(pCode, pComp);
		offCompInfo = findPtrOff(pComp, Mem.addr(p1));
		if (offFnCode < 0 || offClosureCode < 0 || offClosureRefs < 0 || offClosureRealm < 0 || offCodeConsts < 0 || offCodeJitState < 0 || offCodeJitEntry < 0 || offCompInfo < 0)
			return false;

		// Probe Frame
		var pFr = new Frame();
		var pFrCaller = new Frame();
		var pFrArgs:Array<Dynamic> = [p2];
		pFr.fn = pFn;
		pFr.c = pClo;
		pFr.self = p0;
		pFr.S = new Refs(Mem.addr(p3));
		pFr.base = 0x1020304;
		pFr.stackBase = 0x2030405;
		pFr.sp = 0x3040506;
		pFr.pc = 0x4050607;
		pFr.newTarget = p1;
		pFr.args = pFrArgs;
		pFr.savedTop = 0x5060708;
		pFr.caller = pFrCaller;
		offFrameFn = findRefOff(pFr, pFn);
		offFrameC = findRefOff(pFr, pClo);
		offFrameSelf = findRefOff(pFr, p0);
		offFrameS = findPtrOff(pFr, Mem.addr(p3));
		offFrameBase = findI32Off(pFr, 0x1020304);
		offFrameStackBase = findI32Off(pFr, 0x2030405);
		offFrameSp = findI32Off(pFr, 0x3040506);
		offFramePc = findI32Off(pFr, 0x4050607);
		offFrameNewTarget = findRefOff(pFr, p1);
		offFrameArgs = findRefOff(pFr, pFrArgs);
		offFrameSavedTop = findI32Off(pFr, 0x5060708);
		offFrameCaller = findRefOff(pFr, pFrCaller);
		if (offFrameFn < 0 || offFrameC < 0 || offFrameSelf < 0 || offFrameS < 0 || offFrameBase < 0 || offFrameStackBase < 0 || offFrameSp < 0 || offFramePc < 0 || offFrameNewTarget < 0 || offFrameArgs < 0 || offFrameSavedTop < 0 || offFrameCaller < 0)
			return false;

		// Probe JsTypedArray, JsBuffer, haxe.io.Bytes
		var pBytes = haxe.io.Bytes.alloc(32);
		var pBytesData = pBytes.getData();
		var pBuf = new helder.js.Buffers.JsBuffer(null, pBytes, 32, false);
		var pTa = new JsTypedArray(null, 0x1234, pBuf, 0x2345, 0x3456);
		offTaBuffer = findRefOff(pTa, pBuf);
		offTaOffset = findI32Off(pTa, 0x2345);
		offTaCount = findI32Off(pTa, 0x3456);
		offTaKind = findI32Off(pTa, 0x1234);
		offBufData = findRefOff(pBuf, pBytes);
		offBytesB = findRefOff(pBytes, pBytesData);
		// Verify BytesData length sits at offset -4 in header (hxmc T_BYTES layout)
		var bdLen = Mem.getI32(Mem.addr(pBytesData), -4);
		if (offTaBuffer < 0 || offTaOffset < 0 || offTaCount < 0 || offTaKind < 0 || offBufData < 0 || offBytesB < 0 || bdLen != 32)
			return false;

		return true;
	}

	static function isSubType(t:Int, target:Int):Bool {
		var cur = t;
		var guard = 0;
		while (cur >= Types.T_FIRST && guard++ < 64) {
			if (cur == target) return true;
			cur = Types.sup(Types.ty(cur));
		}
		return false;
	}

	static function init():Bool {
		if (initialized) return available;
		initialized = true;
		if (Sys.getEnv("HELDER_NO_SLOTS_JIT") == "1") return false;
		if (!JitMem.isAvailable() || !JitMem.isArm64()) return false;
		if (!probeOffsets()) return false;

		var nt = Mem.getI32(Mem.sym("rt_ntypes"), 0);
		if (nt <= 0 || nt > 65536) return false;
		typeFlags = JitMem.allocOffHeap(nt);
		if (typeFlags.isNull()) return false;
		var tf:Ptr<UInt8> = typeFlags.raw();
		var tJsObj = Mem.typeIndexOf(Values.JsObject);
		var tJsArr = Mem.typeIndexOf(Values.JsArray);
		var tJsFn = Mem.typeIndexOf(Values.JsFunction);
		var tJsTyped = Mem.typeIndexOf(TypedArrays.JsTypedArray);
		for (t in 0...nt) {
			var f = 0;
			if (t == Types.T_STRING || t == Types.T_STRING1) f |= TF_STR;
			else if (t == Types.T_BOXFLOAT) f |= TF_BOXFLOAT;
			else if (t == Types.T_BOXINT) f |= TF_BOXINT;
			else if (t == Types.T_BOXBOOL) f |= TF_BOXBOOL;
			else if (t >= Types.T_FIRST) {
				if (isSubType(t, tJsObj)) {
					f |= TF_JSOBJ;
					if (isSubType(t, tJsArr)) f |= TF_JSARR;
					if (isSubType(t, tJsFn)) f |= TF_JSFN;
					if (isSubType(t, tJsTyped)) f |= TF_TYPED;
				}
			}
			tf[t] = f;
		}

		rtTable = JitMem.allocOffHeap(RT_COUNT * 8);
		if (rtTable.isNull()) return false;
		Run.jitEnsureFrames(FAST_FRAMES);

		stubEnter = emitStubEnter();
		var stubWB = emitStubSetRefWB();
		var stubGet = emitStubGetField();
		var stubPut = emitStubPutField();
		var stubGetArr = emitStubGetArrayEl();
		var stubPutArr = emitStubPutArrayEl();
		var stubGetVar = emitStubGetVar();
		var stubCall = emitStubCall(false);
		var stubCallMethod = emitStubCall(true);
		if (stubEnter.isNull() || stubWB.isNull() || stubGet.isNull() || stubPut.isNull() || stubGetArr.isNull() || stubPutArr.isNull() || stubGetVar.isNull() || stubCall.isNull() || stubCallMethod.isNull())
			return false;

		var rt:Ptr<Ptr> = rtTable.raw();
		rt[RT_TYPE_FLAGS] = typeFlags;
		rt[RT_BOOL_FALSE] = Mem.sym("rt_bool_boxes").add(8);
		rt[RT_BOOL_TRUE] = Mem.sym("rt_bool_boxes").add(24);
		rt[RT_SMALL_INTS] = Mem.sym("rt_small_ints");
		rt[RT_SHAPES_EPOCH] = Mem.sym("helder_shapes_epoch");
		rt[RT_YOUNG_START] = Mem.sym("rt_young_start");
		rt[RT_YOUNG_END] = Mem.sym("rt_young_end");
		rt[RT_WRITE_BARRIER] = Mem.sym("hxmc_barrier_slow");
		rt[RT_HX_BOX_FLOAT] = Mem.sym("hx_box_float");
		rt[RT_RUN_TOP] = Mem.sym("helder_run_top");
		rt[RT_RUN_DEPTH] = Mem.sym("helder_run_depth");
		rt[RT_RUN_HIGH_DEPTH] = Mem.sym("helder_run_high_depth");
		rt[RT_RUN_ACTIVE_DEPTH] = Mem.sym("helder_run_active_depth");
		rt[RT_RUN_LEX_EPOCH] = Mem.sym("helder_run_lex_epoch");
		rt[RT_SLOTS_END] = Mem.sym("helder_slots_end");
		rt[RT_STUB_SET_REF_WB] = stubWB;
		rt[RT_STUB_GET_FIELD] = stubGet;
		rt[RT_STUB_GET_FIELD_MISS] = stubGet.add(stubGetFieldMissOff << 2);
		rt[RT_STUB_PUT_FIELD] = stubPut;
		rt[RT_STUB_GET_ARRAY_EL] = stubGetArr;
		rt[RT_STUB_PUT_ARRAY_EL] = stubPutArr;
		rt[RT_STUB_GET_VAR] = stubGetVar;
		rt[RT_STUB_CALL] = stubCall;
		rt[RT_STUB_CALL_METHOD] = stubCallMethod;
		rt[RT_H_GET_FIELD] = Mem.sym("sj_get_field");
		rt[RT_H_PUT_FIELD] = Mem.sym("sj_put_field");
		rt[RT_H_GET_ARRAY_EL] = Mem.sym("sj_get_array_el");
		rt[RT_H_PUT_ARRAY_EL] = Mem.sym("sj_put_array_el");
		rt[RT_H_GET_LENGTH] = Mem.sym("sj_get_length");
		rt[RT_H_CALL] = Mem.sym("sj_call");
		rt[RT_H_CALL_METHOD] = Mem.sym("sj_call_method");
		rt[RT_H_CALL_CTOR] = Mem.sym("sj_call_ctor");
		rt[RT_H_BINOP] = Mem.sym("sj_binop");
		rt[RT_H_UNOP] = Mem.sym("sj_unop");
		rt[RT_H_CMP] = Mem.sym("sj_cmp");
		rt[RT_H_CMP_LOC_NUM] = Mem.sym("sj_cmp_loc_num");
		rt[RT_H_TRUTH] = Mem.sym("sj_truth");
		rt[RT_H_LOC_SLOW] = Mem.sym("sj_loc_slow");
		rt[RT_H_VAR_OP] = Mem.sym("sj_var_op");
		rt[RT_H_MISC] = Mem.sym("sj_misc");

		available = true;
		return true;
	}

	// ---- Shared ARM64 Entry, Write-Barrier, Call, and IC Stubs ----

	// Shared top-level entry trampoline called via Mem.callRef2(stubEnter, f, argsPtr).
	// argsPtr[0..56]: [refs, nums, tags, numConsts, meta, rtTable, metaLimit, fastEntry]
	static function emitStubEnter():Ptr {
		var a = new Arm64();
		a.stpPre(Arm64.X29, Arm64.X30, -96);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X24, 48);
		a.stpOff(Arm64.X25, Arm64.X26, 64);
		a.strX(Arm64.X1, Arm64.SP, 10); // save argsPtr at [SP, #80]
		a.ldrX(Arm64.X19, Arm64.X1, 0); // refs
		a.ldrX(Arm64.X20, Arm64.X1, 1); // nums
		a.ldrX(Arm64.X21, Arm64.X1, 2); // tags
		a.ldrX(Arm64.X22, Arm64.X1, 3); // numConsts
		a.ldrX(Arm64.X23, Arm64.X1, 4); // meta
		a.ldrX(Arm64.X24, Arm64.X1, 5); // rtTable
		a.ldrX(Arm64.X25, Arm64.X24, RT_TYPE_FLAGS);
		a.ldrX(Arm64.X26, Arm64.X1, 6); // metaLimit
		a.ldrX(Arm64.X15, Arm64.X1, 7); // fastEntry
		a.blr(Arm64.X15);
		a.ldrX(Arm64.X9, Arm64.SP, 10); // saved argsPtr
		a.strW(Arm64.X0, Arm64.X9, 0);  // write status into argsPtr[0]
		a.movzX(Arm64.X0, 0);           // return null (valid Dynamic for Mem.callRef2!)
		a.ldpOff(Arm64.X25, Arm64.X26, 64);
		a.ldpOff(Arm64.X23, Arm64.X24, 48);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 96);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Write-barrier helper for ref fields: stubSetRefWB(X0 = obj, X1 = byteOff, X2 = val).
	// Preserves X3..X14 and X19..X26! Clobbers only X0, X1, X2, X15, X16, X17.
	// Safe across rt_write_barrier because rt_write_barrier NEVER triggers GC.
	static function emitStubSetRefWB():Ptr {
		var a = new Arm64();
		var doneLbl = a.newLabel();
		var slowLbl = a.newLabel();
		a.addX(Arm64.X16, Arm64.X0, Arm64.X1); // slotAddr = obj + byteOff
		a.ldrX(Arm64.X17, Arm64.X16, 0);       // prev
		a.cmpX(Arm64.X17, Arm64.X2);
		a.bCond(Arm64.COND_EQ, doneLbl);
		a.strX(Arm64.X2, Arm64.X16, 0);        // *slotAddr = val
		a.cbzX(Arm64.X2, doneLbl);             // storing null needs no barrier
		a.ldrX(Arm64.X17, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X17, Arm64.X17, 0);
		a.cmpX(Arm64.X2, Arm64.X17);
		a.bCond(Arm64.COND_CC, doneLbl);       // val < youngStart -> not young
		a.ldrX(Arm64.X15, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X15, Arm64.X15, 0);
		a.cmpX(Arm64.X2, Arm64.X15);
		a.bCond(Arm64.COND_CS, doneLbl);       // val >= youngEnd -> not young
		// val IS young: barrier needed iff obj is NOT young
		a.cmpX(Arm64.X0, Arm64.X17);
		a.bCond(Arm64.COND_CC, slowLbl);
		a.cmpX(Arm64.X0, Arm64.X15);
		a.bCond(Arm64.COND_CC, doneLbl);       // obj is young -> no barrier

		a.bind(slowLbl);
		// rt_write_barrier(X0 = obj, X1 = slotAddr, X2 = val) — never allocates / never GCs!
		a.stpPre(Arm64.X29, Arm64.X30, -112);
		a.stpOff(Arm64.X3, Arm64.X4, 16);
		a.stpOff(Arm64.X5, Arm64.X6, 32);
		a.stpOff(Arm64.X7, Arm64.X8, 48);
		a.stpOff(Arm64.X9, Arm64.X10, 64);
		a.stpOff(Arm64.X11, Arm64.X12, 80);
		a.stpOff(Arm64.X13, Arm64.X14, 96);
		a.movX(Arm64.X1, Arm64.X16);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.blr(Arm64.X15);
		a.ldpOff(Arm64.X13, Arm64.X14, 96);
		a.ldpOff(Arm64.X11, Arm64.X12, 80);
		a.ldpOff(Arm64.X9, Arm64.X10, 64);
		a.ldpOff(Arm64.X7, Arm64.X8, 48);
		a.ldpOff(Arm64.X5, Arm64.X6, 32);
		a.ldpOff(Arm64.X3, Arm64.X4, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 112);
		a.bind(doneLbl);
		a.ret();
		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Emits: store Dynamic value in `valReg` into dynamic slot `slotReg` (clobbers X12, D0), then `MOV W0, #0; RET`.
	static function emitStoreDynAndRet(a:Arm64, valReg:Int, slotReg:Int):Void {
		var isRefLbl = a.newLabel();
		var isF64Lbl = a.newLabel();
		var isI32Lbl = a.newLabel();
		a.cbzX(valReg, isRefLbl);
		a.ldurH(Arm64.X12, valReg, -8);
		a.cmpWImm(Arm64.X12, Types.T_BOXFLOAT);
		a.bCond(Arm64.COND_EQ, isF64Lbl);
		a.cmpWImm(Arm64.X12, Types.T_BOXINT);
		a.bCond(Arm64.COND_EQ, isI32Lbl);
		a.bind(isRefLbl);
		a.strXIdx(valReg, Arm64.X19, slotReg);
		a.strbIdx(Arm64.XZR, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(isF64Lbl);
		a.ldrD(Arm64.D0, valReg, 0);
		a.strDIdx(Arm64.D0, Arm64.X20, slotReg);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(isI32Lbl);
		a.ldrW(Arm64.X12, valReg, 0);
		a.scvtfW(Arm64.D0, Arm64.X12);
		a.strDIdx(Arm64.D0, Arm64.X20, slotReg);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, slotReg);
		a.movzX(Arm64.X0, 0);
		a.ret();
	}

	// Emits: read obj.getSlot(slotW) into X10, where obj is in `objReg` and slot index (u32) is in `slotReg`.
	// Clobbers X10, X12.
	static function emitReadObjSlot(a:Arm64, objReg:Int, slotReg:Int):Void {
		var ovfLbl = a.newLabel();
		var doneLbl = a.newLabel();
		a.cmpWImm(slotReg, 4);
		a.bCond(Arm64.COND_CS, ovfLbl);
		a.addXImm(Arm64.X12, objReg, offObjS0);
		a.ldrXIdx(Arm64.X10, Arm64.X12, slotReg);
		a.b(doneLbl);
		a.bind(ovfLbl);
		a.ldrXByte(Arm64.X12, objReg, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X12, 1); // slots.data at offset 8
		a.subXImm(Arm64.X10, slotReg, 4);
		a.ldrXIdx(Arm64.X10, Arm64.X12, Arm64.X10);
		a.bind(doneLbl);
	}

	// stubGetField(X0 = obj, X1 = objSlot (-1 for this), X2 = ci, X3 = dstSlot, X4 = pc) -> W0 (0 or -2)
	// Handles: monomorphic own (inline + overflow), monomorphic proto, polymorphic site.found (OWN/PROTO/ABSENT).
	static function emitStubGetField():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkProtoLbl = a.newLabel();
		var checkFoundLbl = a.newLabel();
		var foundLoopLbl = a.newLabel();
		var foundNextLbl = a.newLabel();
		var storeValLbl = a.newLabel();

		// 1. Check obj != null && is JsObject
		a.cbzX(Arm64.X0, slowLbl);
		a.ldurH(Arm64.X9, Arm64.X0, -8);
		a.ldrbIdx(Arm64.X9, Arm64.X25, Arm64.X9);
		a.tbzX(Arm64.X9, 0, slowLbl);

		// 2. X11 = b.consts[ci] (Site*), X12 = obj.shape
		a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X12, Arm64.X0, offObjShape);

		// Secondary entry point (RT_STUB_GET_FIELD_MISS): caller already verified non-null JsObject
		// and passed X0 = obj, X11 = Site*, X12 = obj.shape!
		stubGetFieldMissOff = a.code.length;

		// 3. Monomorphic own: obj.shape == site.ownShape
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkProtoLbl);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
		emitReadObjSlot(a, Arm64.X0, Arm64.X14);
		a.b(storeValLbl);

		// 4. Monomorphic proto: obj.shape == site.protoShape && obj.proto == site.protoObj && site.protoEpoch == Shapes.epoch
		a.bind(checkProtoLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrXByte(Arm64.X13, Arm64.X0, offObjProto);
		a.ldrXByte(Arm64.X14, Arm64.X11, offSiteProtoObj);
		a.cmpX(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrX(Arm64.X13, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X13, Arm64.X13, 0);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoEpoch);
		a.cmpW(Arm64.X13, Arm64.X14);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoHolder);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoSlot);
		emitReadObjSlot(a, Arm64.X13, Arm64.X14);
		a.b(storeValLbl);

		// 5. Polymorphic site.found loop (X11 = Site*, X12 = obj.shape)
		// X5 = found.data, X6 = found.length, X7 = index (0..len)
		a.bind(checkFoundLbl);
		a.ldrXByte(Arm64.X5, Arm64.X11, offSiteFound);
		a.ldrW(Arm64.X6, Arm64.X5, 0); // found.length
		a.cbzW(Arm64.X6, slowLbl);
		a.ldrX(Arm64.X5, Arm64.X5, 1); // found.data
		a.movzX(Arm64.X7, 0);

		a.bind(foundLoopLbl);
		a.ldrXIdx(Arm64.X13, Arm64.X5, Arm64.X7); // X13 = Found*
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundShape);
		a.cmpX(Arm64.X14, Arm64.X12);
		a.bCond(Arm64.COND_NE, foundNextLbl);

		// Matched shape! Check fd.kind: OWN (0), PROTO (3), ABSENT (5)
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundKind);
		var notOwnLbl = a.newLabel();
		a.cbnzW(Arm64.X14, notOwnLbl);
		// OWN
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X0, Arm64.X14);
		a.b(storeValLbl);

		a.bind(notOwnLbl);
		var isAbsentLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.PROTO);
		a.bCond(Arm64.COND_EQ, isAbsentLbl); // shared epoch+proto check below
		a.cmpWImm(Arm64.X14, Sites.Found.ABSENT);
		a.bCond(Arm64.COND_NE, slowLbl);

		a.bind(isAbsentLbl);
		// Check fd.epoch == Shapes.epoch && fd.proto == obj.proto
		a.ldrX(Arm64.X9, Arm64.X24, RT_SHAPES_EPOCH);
		a.ldrW(Arm64.X9, Arm64.X9, 0);
		a.ldrWByte(Arm64.X10, Arm64.X13, offFoundEpoch);
		a.cmpW(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X9, Arm64.X0, offObjProto);
		a.ldrXByte(Arm64.X10, Arm64.X13, offFoundProto);
		a.cmpX(Arm64.X9, Arm64.X10);
		a.bCond(Arm64.COND_NE, slowLbl);
		// Differentiate PROTO vs ABSENT
		var doAbsentLbl = a.newLabel();
		a.cmpWImm(Arm64.X14, Sites.Found.ABSENT);
		a.bCond(Arm64.COND_EQ, doAbsentLbl);
		// PROTO
		a.ldrXByte(Arm64.X9, Arm64.X13, offFoundHolder);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		emitReadObjSlot(a, Arm64.X9, Arm64.X14);
		a.b(storeValLbl);

		a.bind(doAbsentLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 0); // Lib.undef()
		a.strXIdx(Arm64.X10, Arm64.X19, Arm64.X3);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X3);
		a.movzX(Arm64.X0, 0);
		a.ret();

		a.bind(foundNextLbl);
		a.addXImm(Arm64.X7, Arm64.X7, 1);
		a.cmpW(Arm64.X7, Arm64.X6);
		a.bCond(Arm64.COND_CC, foundLoopLbl);

		// 6. Slow path: tail-call sj_get_field(f, objSlot, ci, dstSlot, pc)
		a.bind(slowLbl);
		a.ldrX(Arm64.X0, Arm64.X23, 0); // f
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_GET_FIELD);
		a.br(Arm64.X15);

		// 7. Store X10 into dstSlot (X3) and return 0
		a.bind(storeValLbl);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X3);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubPutField(X0 = objSlot, X1 = valSlot, X2 = ci, X3 = pc)
	// Handles: monomorphic own + polymorphic Found.SET, inline (<4) & overflow (>=4) slots,
	// ref values, small-int numbers (zero-alloc rt_small_ints!), general floats (hx_box_float),
	// and exact inline write-barrier skip + tail-call rt_write_barrier.
	static function emitStubPutField():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkFoundLbl = a.newLabel();
		var foundLoopLbl = a.newLabel();
		var foundNextLbl = a.newLabel();
		var haveSlotLbl = a.newLabel();
		var numValLbl = a.newLabel();
		var boxFloatLbl = a.newLabel();
		var storeNoWbLbl = a.newLabel();
		var storeRefLbl = a.newLabel();
		var ovfNoWbLbl = a.newLabel();
		var ovfRefLbl = a.newLabel();
		var doWbCheckLbl = a.newLabel();
		var doWbLbl = a.newLabel();
		var retLbl = a.newLabel();

		// Check tags[objSlot] == 0
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);

		// X9 = obj = refs[objSlot], check non-null JsObject
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 0, slowLbl);

		// X11 = Site*, X12 = obj.shape
		a.ldrX(Arm64.X11, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X2);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);

		// 1. Monomorphic ownShape hit
		a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, checkFoundLbl);
		a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
		a.b(haveSlotLbl);

		// 2. Polymorphic site.found loop (Found.SET only)
		a.bind(checkFoundLbl);
		a.ldrXByte(Arm64.X5, Arm64.X11, offSiteFound);
		a.ldrW(Arm64.X6, Arm64.X5, 0);
		a.cbzW(Arm64.X6, slowLbl);
		a.ldrX(Arm64.X5, Arm64.X5, 1);
		a.movzX(Arm64.X7, 0);
		a.bind(foundLoopLbl);
		a.ldrXIdx(Arm64.X13, Arm64.X5, Arm64.X7);
		a.ldrXByte(Arm64.X14, Arm64.X13, offFoundShape);
		a.cmpX(Arm64.X14, Arm64.X12);
		a.bCond(Arm64.COND_NE, foundNextLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundKind);
		a.cmpWImm(Arm64.X14, Sites.Found.SET);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X14, Arm64.X13, offFoundSlot);
		a.b(haveSlotLbl);
		a.bind(foundNextLbl);
		a.addXImm(Arm64.X7, Arm64.X7, 1);
		a.cmpW(Arm64.X7, Arm64.X6);
		a.bCond(Arm64.COND_CC, foundLoopLbl);
		a.b(slowLbl);

		// 3. Have X9 = obj, W14 = slot. Dispatch on tags[valSlot].
		a.bind(haveSlotLbl);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.cbnzW(Arm64.X10, numValLbl);
		// Ref value
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X1);
		a.b(storeRefLbl);

		// Numeric value: try zero-alloc static rt_small_ints [-128, 1023] (excluding -0.0!)
		a.bind(numValLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, boxFloatLbl);
		var notZeroLbl = a.newLabel();
		a.cbnzW(Arm64.X11, notZeroLbl);
		a.fmovXFromD(Arm64.X12, Arm64.D0);
		a.cbnzX(Arm64.X12, boxFloatLbl); // -0.0 must box as Float!
		a.bind(notZeroLbl);
		a.addWImm(Arm64.X12, Arm64.X11, 128);
		a.cmpWImm(Arm64.X12, 1152); // 1023 - (-128) + 1
		a.bCond(Arm64.COND_CS, boxFloatLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X12, Arm64.X12, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X12);
		a.addXImm(Arm64.X10, Arm64.X10, 8);

		// Static small int: store with ZERO write barrier!
		a.bind(storeNoWbLbl);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, ovfNoWbLbl);
		a.addXImm(Arm64.X12, Arm64.X9, offObjS0);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X14);
		a.ret();
		a.bind(ovfNoWbLbl);
		a.ldrXByte(Arm64.X12, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X12, Arm64.X12, 1); // slots.data
		a.subXImm(Arm64.X13, Arm64.X14, 4);
		a.strXIdx(Arm64.X10, Arm64.X12, Arm64.X13);
		a.ret();

		// General float: box via hx_box_float(D0), reload obj from shadow stack (GC-safe!)
		a.bind(boxFloatLbl);
		a.stpPre(Arm64.X29, Arm64.X30, -32);
		a.stpOff(Arm64.X0, Arm64.X14, 16); // save objSlot and slot (integers only!)
		a.ldrX(Arm64.X15, Arm64.X24, RT_HX_BOX_FLOAT);
		a.blr(Arm64.X15);
		a.movX(Arm64.X10, Arm64.X0);
		a.ldpOff(Arm64.X1, Arm64.X14, 16);
		a.ldpPost(Arm64.X29, Arm64.X30, 32);
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X1); // reload obj from Slots.refs

		// Store X10 into obj slot W14 with write-barrier check
		a.bind(storeRefLbl);
		a.cmpWImm(Arm64.X14, 4);
		a.bCond(Arm64.COND_CS, ovfRefLbl);
		a.addXImm(Arm64.X15, Arm64.X9, offObjS0);
		a.addXShift(Arm64.X15, Arm64.X15, Arm64.X14, 3);
		a.movX(Arm64.X13, Arm64.X9);
		a.b(doWbCheckLbl);
		a.bind(ovfRefLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offObjSlots);
		a.ldrX(Arm64.X13, Arm64.X13, 1); // slots.data is the GC container
		a.subXImm(Arm64.X12, Arm64.X14, 4);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X12, 3);

		a.bind(doWbCheckLbl);
		a.strX(Arm64.X10, Arm64.X15, 0);
		a.cbzX(Arm64.X10, retLbl);
		a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X11, Arm64.X11, 0);
		a.cmpX(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_CC, retLbl);
		a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X12, Arm64.X12, 0);
		a.cmpX(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_CS, retLbl);
		// X10 IS young: barrier iff container X13 is NOT young
		a.cmpX(Arm64.X13, Arm64.X11);
		a.bCond(Arm64.COND_CC, doWbLbl);
		a.cmpX(Arm64.X13, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl);

		a.bind(doWbLbl);
		a.movX(Arm64.X0, Arm64.X13);
		a.movX(Arm64.X1, Arm64.X15);
		a.movX(Arm64.X2, Arm64.X10);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.br(Arm64.X15); // tail call!

		a.bind(retLbl);
		a.ret();

		// Slow path: tail-call sj_put_field(f, objSlot, valSlot, ci, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_PUT_FIELD);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubGetArrayEl(X0 = objSlot, X1 = keySlot, X2 = dstSlot, X3 = pc) -> W0 (0 or -2)
	static function emitStubGetArrayEl():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var itemsLbl = a.newLabel();

		// tags[objSlot] == 0 && tags[keySlot] == 1
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X9, slowLbl);

		// X9 = obj, check non-null JsArray or JsTypedArray
		var typedLbl = a.newLabel();
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 1, typedLbl); // not TF_JSARR -> check TF_TYPED

		// Convert key to non-negative exact int32 in W11 (zero-extended in X11)
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);

		// Check a.nums != null
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
		a.cbzX(Arm64.X10, itemsLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // nums.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // nums.data
		a.ldrDIdx(Arm64.D0, Arm64.X10, Arm64.X11);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// a.nums == null -> a.items
		a.bind(itemsLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // items.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // items.data
		a.ldrXIdx(Arm64.X10, Arm64.X10, Arm64.X11); // el
		// Check for hole (tindex == tHole)
		var notNullEl = a.newLabel();
		a.cbnzX(Arm64.X10, notNullEl);
		a.strXIdx(Arm64.XZR, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();
		a.bind(notNullEl);
		a.ldurH(Arm64.X12, Arm64.X10, -8);
		a.movImm32(Arm64.X13, tHole);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_EQ, slowLbl);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);

		// TypedArray fast path (UINT32, INT32, FLOAT64, UINT8)
		a.bind(typedLbl);
		a.tbzX(Arm64.X10, 7, slowLbl); // TF_TYPED
		// Exact non-negative int32 index in W11
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);
		// Check count > 0 && idx < count
		a.ldrWByte(Arm64.X12, Arm64.X9, offTaCount);
		a.cmpWImm(Arm64.X12, 0);
		a.bCond(Arm64.COND_LE, slowLbl);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		// X13 = ta.buffer.data.b (BytesData*), W14 = bytesLen
		a.ldrXByte(Arm64.X13, Arm64.X9, offTaBuffer);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBufData);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBytesB);
		a.subXImm(Arm64.X14, Arm64.X13, 4);
		a.ldrW(Arm64.X14, Arm64.X14, 0);
		a.ldrWByte(Arm64.X15, Arm64.X9, offTaOffset);
		a.ldrWByte(Arm64.X10, Arm64.X9, offTaKind);
		var taNotU32 = a.newLabel();
		var taNotI32 = a.newLabel();
		var taNotF64 = a.newLabel();
		var taStoreNum = a.newLabel();
		// UINT32 (6)
		a.cmpWImm(Arm64.X10, TypedArrays.UINT32);
		a.bCond(Arm64.COND_NE, taNotU32);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ucvtfW(Arm64.D0, Arm64.X12);
		a.b(taStoreNum);
		// INT32 (5)
		a.bind(taNotU32);
		a.cmpWImm(Arm64.X10, TypedArrays.INT32);
		a.bCond(Arm64.COND_NE, taNotI32);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.scvtfW(Arm64.D0, Arm64.X12);
		a.b(taStoreNum);
		// FLOAT64 (9)
		a.bind(taNotI32);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT64);
		a.bCond(Arm64.COND_NE, taNotF64);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 3);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrDIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.b(taStoreNum);
		// UINT8 (1)
		a.bind(taNotF64);
		a.cmpWImm(Arm64.X10, TypedArrays.UINT8);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addX(Arm64.X10, Arm64.X15, Arm64.X12);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.ldrbIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ucvtfW(Arm64.D0, Arm64.X12);
		a.bind(taStoreNum);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.movzX(Arm64.X12, 1);
		a.strbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.movzX(Arm64.X0, 0);
		a.ret();

		// Slow path: tail-call sj_get_array_el(f, objSlot, keySlot, dstSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_GET_ARRAY_EL);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubPutArrayEl(X0 = objSlot, X1 = keySlot, X2 = valSlot, X3 = pc)
	// Fast path: in-bounds JsArray.nums write (zero GC barrier) AND JsArray.items write (refs + small ints + WB).
	static function emitStubPutArrayEl():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var itemsLbl = a.newLabel();
		var itemsNotHoleLbl = a.newLabel();
		var itemsNumLbl = a.newLabel();
		var doWbLbl = a.newLabel();
		var retLbl = a.newLabel();

		// tags[objSlot] == 0 && tags[keySlot] == 1
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X0);
		a.cbnzW(Arm64.X9, slowLbl);
		a.ldrbIdx(Arm64.X9, Arm64.X21, Arm64.X1);
		a.cbzW(Arm64.X9, slowLbl);

		// Check non-null JsArray (or JsTypedArray)
		var typedPutLbl = a.newLabel();
		a.ldrXIdx(Arm64.X9, Arm64.X19, Arm64.X0);
		a.cbzX(Arm64.X9, slowLbl);
		a.ldurH(Arm64.X10, Arm64.X9, -8);
		a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
		a.tbzX(Arm64.X10, 1, typedPutLbl);
		a.ldrWByte(Arm64.X10, Arm64.X9, offObjBits);
		a.tbnzX(Arm64.X10, 0, slowLbl); // NOT_EXTENSIBLE
		a.ldrXByte(Arm64.X10, Arm64.X9, offObjShape);
		a.ldrWByte(Arm64.X10, Arm64.X10, offShapeId);
		a.movImm32(Arm64.X11, arrayShapeId);
		a.cmpW(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_NE, slowLbl);

		// Exact non-negative int32 index in W11
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);

		// Branch: a.nums != null vs a.items
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrNums);
		a.cbzX(Arm64.X10, itemsLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbzW(Arm64.X12, slowLbl); // non-num into nums array -> convert in slow helper
		a.ldrW(Arm64.X12, Arm64.X10, 0);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X10, 1); // nums.data
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.strDIdx(Arm64.D0, Arm64.X10, Arm64.X11);
		a.ret();

		// a.items fast path
		a.bind(itemsLbl);
		a.ldrXByte(Arm64.X10, Arm64.X9, offArrItems);
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrW(Arm64.X12, Arm64.X10, 0); // items.length
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X13, Arm64.X10, 1); // X13 = items.data (GC container)
		a.ldrXIdx(Arm64.X12, Arm64.X13, Arm64.X11); // existing el
		a.cbzX(Arm64.X12, itemsNotHoleLbl);
		a.ldurH(Arm64.X14, Arm64.X12, -8);
		a.movImm32(Arm64.X15, tHole);
		a.cmpW(Arm64.X14, Arm64.X15);
		a.bCond(Arm64.COND_EQ, slowLbl);

		a.bind(itemsNotHoleLbl);
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbnzW(Arm64.X12, itemsNumLbl);
		// Ref value into a.items[idx]
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X2);
		a.addXShift(Arm64.X15, Arm64.X13, Arm64.X11, 3);
		a.strX(Arm64.X10, Arm64.X15, 0);
		a.cbzX(Arm64.X10, retLbl);
		a.ldrX(Arm64.X11, Arm64.X24, RT_YOUNG_START);
		a.ldrX(Arm64.X11, Arm64.X11, 0);
		a.cmpX(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_CC, retLbl);
		a.ldrX(Arm64.X12, Arm64.X24, RT_YOUNG_END);
		a.ldrX(Arm64.X12, Arm64.X12, 0);
		a.cmpX(Arm64.X10, Arm64.X12);
		a.bCond(Arm64.COND_CS, retLbl);
		a.cmpX(Arm64.X13, Arm64.X11);
		a.bCond(Arm64.COND_CC, doWbLbl);
		a.cmpX(Arm64.X13, Arm64.X12);
		a.bCond(Arm64.COND_CC, retLbl);

		a.bind(doWbLbl);
		a.movX(Arm64.X0, Arm64.X13);
		a.movX(Arm64.X1, Arm64.X15);
		a.movX(Arm64.X2, Arm64.X10);
		a.movzX(Arm64.X3, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_WRITE_BARRIER);
		a.br(Arm64.X15);

		// Small-int number into a.items[idx] (zero barrier!)
		a.bind(itemsNumLbl);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.fcvtzsW(Arm64.X12, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X12);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		var arrNotZeroLbl = a.newLabel();
		a.cbnzW(Arm64.X12, arrNotZeroLbl);
		a.fmovXFromD(Arm64.X14, Arm64.D0);
		a.cbnzX(Arm64.X14, slowLbl);
		a.bind(arrNotZeroLbl);
		a.addWImm(Arm64.X14, Arm64.X12, 128);
		a.cmpWImm(Arm64.X14, 1152);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X10, Arm64.X24, RT_SMALL_INTS);
		a.lslXImm(Arm64.X14, Arm64.X14, 4);
		a.addX(Arm64.X10, Arm64.X10, Arm64.X14);
		a.addXImm(Arm64.X10, Arm64.X10, 8);
		a.strXIdx(Arm64.X10, Arm64.X13, Arm64.X11);
		a.bind(retLbl);
		a.ret();

		// TypedArray numeric write fast path (UINT32 / INT32 / FLOAT64)
		a.bind(typedPutLbl);
		a.tbzX(Arm64.X10, 7, slowLbl); // TF_TYPED
		a.ldrbIdx(Arm64.X12, Arm64.X21, Arm64.X2);
		a.cbzW(Arm64.X12, slowLbl); // require numeric val
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.fcvtzsW(Arm64.X11, Arm64.D0);
		a.scvtfW(Arm64.D1, Arm64.X11);
		a.fcmp(Arm64.D0, Arm64.D1);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.cmpWImm(Arm64.X11, 0);
		a.bCond(Arm64.COND_LT, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X9, offTaCount);
		a.cmpWImm(Arm64.X12, 0);
		a.bCond(Arm64.COND_LE, slowLbl);
		a.cmpW(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X9, offTaBuffer);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBufData);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X13, offBytesB);
		a.subXImm(Arm64.X14, Arm64.X13, 4);
		a.ldrW(Arm64.X14, Arm64.X14, 0);
		a.ldrWByte(Arm64.X15, Arm64.X9, offTaOffset);
		a.ldrWByte(Arm64.X10, Arm64.X9, offTaKind);
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		var tpF64Lbl = a.newLabel();
		var tpIntLbl = a.newLabel();
		a.cmpWImm(Arm64.X10, TypedArrays.UINT32);
		a.bCond(Arm64.COND_EQ, tpIntLbl);
		a.cmpWImm(Arm64.X10, TypedArrays.INT32);
		a.bCond(Arm64.COND_NE, tpF64Lbl);
		a.bind(tpIntLbl);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 2);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.fcvtzsX(Arm64.X12, Arm64.D0);
		a.asrXImm(Arm64.X14, Arm64.X12, 52);
		a.addXImm(Arm64.X14, Arm64.X14, 1);
		a.cmpXImm(Arm64.X14, 1);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.strWIdx(Arm64.X12, Arm64.X13, Arm64.X11);
		a.ret();
		a.bind(tpF64Lbl);
		a.cmpWImm(Arm64.X10, TypedArrays.FLOAT64);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.addXShift(Arm64.X10, Arm64.X15, Arm64.X12, 3);
		a.cmpX(Arm64.X10, Arm64.X14);
		a.bCond(Arm64.COND_HI, slowLbl);
		a.addX(Arm64.X13, Arm64.X13, Arm64.X15);
		a.strDIdx(Arm64.D0, Arm64.X13, Arm64.X11);
		a.ret();

		// Slow path: tail-call sj_put_array_el(f, objSlot, keySlot, valSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_PUT_ARRAY_EL);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// stubGetVar(X0 = op, X1 = ci, X2 = dstSlot, X3 = pc)
	// Fast path for Op.get_var / Op.get_var_undef: GlobalCache hit on lex Ref or globalObject slot.
	static function emitStubGetVar():Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var checkGlobLbl = a.newLabel();
		var lexRefLbl = a.newLabel();

		// X9 = b.consts[ci] (GlobalCache*)
		a.ldrX(Arm64.X9, Arm64.X23, 1);
		a.ldrXIdx(Arm64.X9, Arm64.X9, Arm64.X1);

		// Check gc.epoch == Run.lexEpoch
		a.ldrWByte(Arm64.X10, Arm64.X9, offGcEpoch);
		a.ldrX(Arm64.X11, Arm64.X24, RT_RUN_LEX_EPOCH);
		a.ldrW(Arm64.X11, Arm64.X11, 0);
		a.cmpW(Arm64.X10, Arm64.X11);
		a.bCond(Arm64.COND_NE, slowLbl);

		// Check gc.lex != null
		a.ldrXByte(Arm64.X10, Arm64.X9, offGcLex);
		a.cbzX(Arm64.X10, checkGlobLbl);
		a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
		a.cbzW(Arm64.X11, lexRefLbl);
		a.ldrDByte(Arm64.D0, Arm64.X10, offRefN);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X2);
		a.strbIdx(Arm64.X11, Arm64.X21, Arm64.X2);
		a.ret();
		a.bind(lexRefLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
		a.ldrX(Arm64.X12, Arm64.X26, 1); // UNINIT
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_EQ, slowLbl);
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X2);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X2);
		a.ret();

		// Global object property cache hit: g.shape == gc.shape && shape.version == gc.version
		a.bind(checkGlobLbl);
		a.ldrX(Arm64.X10, Arm64.X26, 2); // globalObject
		a.cbzX(Arm64.X10, slowLbl);
		a.ldrXByte(Arm64.X11, Arm64.X10, offObjShape);
		a.ldrXByte(Arm64.X12, Arm64.X9, offGcShape);
		a.cmpX(Arm64.X11, Arm64.X12);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X12, Arm64.X11, offShapeVersion);
		a.ldrWByte(Arm64.X13, Arm64.X9, offGcVersion);
		a.cmpW(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrWByte(Arm64.X14, Arm64.X9, offGcSlot);
		emitReadObjSlot(a, Arm64.X10, Arm64.X14);
		emitStoreDynAndRet(a, Arm64.X10, Arm64.X2);

		// Slow path: tail-call sj_var_op(f, op, ci, dstSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X4, Arm64.X3);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.ldrX(Arm64.X15, Arm64.X24, RT_H_VAR_OP);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// Direct native ARM64 JIT-to-JIT call stub!
	// stubCall / stubCallMethod(X0 = argc, X1 = argStartSlot, X2 = pc).
	// Executes another SlotsJit-compiled function directly in-place on Slots with ZERO Haxe roundtrip!
	static function emitStubCall(isMethod:Bool):Ptr {
		var a = new Arm64();
		var slowLbl = a.newLabel();
		var haveSelfLbl = a.newLabel();

		// 1. Check fn = refs[argStartSlot - 1] is a non-proxy JsFunction
		a.subXImm(Arm64.X9, Arm64.X1, 1);
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
		a.cbnzW(Arm64.X10, slowLbl);
		a.ldrXIdx(Arm64.X10, Arm64.X19, Arm64.X9); // X10 = jfn
		a.cbzX(Arm64.X10, slowLbl);
		a.ldurH(Arm64.X11, Arm64.X10, -8);
		a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
		a.tbzX(Arm64.X11, 2, slowLbl); // TF_JSFN
		a.ldrWByte(Arm64.X11, Arm64.X10, offObjBits);
		a.tbnzX(Arm64.X11, proxyBit, slowLbl);

		// 2. X11 = cc = jfn.code (non-null -> interpreted), same realm as caller (works in main realm AND iframes!)
		a.ldrXByte(Arm64.X11, Arm64.X10, offFnCode);
		a.cbzX(Arm64.X11, slowLbl);
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureRealm);
		a.ldrX(Arm64.X13, Arm64.X26, 4); // currentRealm from sharedMeta
		a.cmpX(Arm64.X12, Arm64.X13);
		a.bCond(Arm64.COND_NE, slowLbl);

		// 3. X12 = cb = cc.code, check cb.jitState == 5, X14 = comp.info (off-heap!)
		a.ldrXByte(Arm64.X12, Arm64.X11, offClosureCode);
		a.ldrWByte(Arm64.X13, Arm64.X12, offCodeJitState);
		a.cmpWImm(Arm64.X13, 5);
		a.bCond(Arm64.COND_NE, slowLbl);
		a.ldrXByte(Arm64.X13, Arm64.X12, offCodeJitEntry);
		a.cbzX(Arm64.X13, slowLbl);
		a.ldrXByte(Arm64.X14, Arm64.X13, offCompInfo); // X14 = off-heap info
		a.ldrW(Arm64.X15, Arm64.X14, 7); // flags at +28
		a.tbnzX(Arm64.X15, 0, slowLbl);  // needArgs != 0 -> slow
		a.tbnzX(Arm64.X15, 2, slowLbl);  // isClassConstructor != 0 -> slow (must throw without new)

		// 4. Compute cself in X4
		if (!isMethod) {
			var useUndefLbl = a.newLabel();
			a.tbnzX(Arm64.X15, 1, useUndefLbl); // strict || isArrow -> undef
			a.ldrX(Arm64.X4, Arm64.X26, 2);     // globalObject
			a.cbzX(Arm64.X4, slowLbl);
			a.b(haveSelfLbl);
			a.bind(useUndefLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 0);     // undef
		} else {
			var useGlobalLbl = a.newLabel();
			a.subXImm(Arm64.X6, Arm64.X1, 2);   // selfSlot = argStartSlot - 2
			a.ldrbIdx(Arm64.X7, Arm64.X21, Arm64.X6);
			a.cbnzW(Arm64.X7, slowLbl);         // numeric `this` -> slow
			a.ldrXIdx(Arm64.X4, Arm64.X19, Arm64.X6);
			a.tbnzX(Arm64.X15, 1, haveSelfLbl); // strict || isArrow -> pass ref as-is
			a.cbzX(Arm64.X4, useGlobalLbl);     // null -> global
			a.ldrX(Arm64.X7, Arm64.X26, 0);     // undef
			a.cmpX(Arm64.X4, Arm64.X7);
			a.bCond(Arm64.COND_EQ, useGlobalLbl);
			a.ldurH(Arm64.X7, Arm64.X4, -8);
			a.ldrbIdx(Arm64.X7, Arm64.X25, Arm64.X7);
			a.tbzX(Arm64.X7, 0, slowLbl);       // primitive ref (String/Bool/etc.) -> slow Lib.toObject
			a.b(haveSelfLbl);
			a.bind(useGlobalLbl);
			a.ldrX(Arm64.X4, Arm64.X26, 2);     // globalObject
			a.cbzX(Arm64.X4, slowLbl);
		}
		a.bind(haveSelfLbl);

		// 5. Check meta slab room (X5 = X23 + 32 < X26)
		a.addXImm(Arm64.X5, Arm64.X23, 32);
		a.cmpX(Arm64.X5, Arm64.X26);
		a.bCond(Arm64.COND_CS, slowLbl);

		// 6. Check Slots.end room: newTop = callerF.base + argStartSlot + frameSize <= Slots.end
		a.ldrX(Arm64.X6, Arm64.X23, 0); // X6 = callerF
		a.ldrWByte(Arm64.X7, Arm64.X6, offFrameBase);
		a.addW(Arm64.X7, Arm64.X7, Arm64.X1); // W7 = cbase
		a.ldrW(Arm64.X3, Arm64.X14, 6);       // frameSize at +24
		a.addW(Arm64.X3, Arm64.X7, Arm64.X3); // W3 = newTop
		a.ldrX(Arm64.X9, Arm64.X24, RT_SLOTS_END);
		a.ldrW(Arm64.X9, Arm64.X9, 0);
		a.cmpW(Arm64.X3, Arm64.X9);
		a.bCond(Arm64.COND_HI, slowLbl);

		// 7. Check Run.depth < FAST_FRAMES && frames[depth] != null
		a.ldrX(Arm64.X9, Arm64.X24, RT_RUN_DEPTH);
		a.ldrW(Arm64.X9, Arm64.X9, 0); // W9 = oldDepth = d
		a.cmpWImm(Arm64.X9, FAST_FRAMES);
		a.bCond(Arm64.COND_CS, slowLbl);
		a.ldrX(Arm64.X8, Arm64.X26, 3); // Run.frames
		a.ldrXIdx(Arm64.X8, Arm64.X8, Arm64.X9); // X8 = nf
		a.cbzX(Arm64.X8, slowLbl);

		// ---- Point of no return: commit frame & call fastEntry! ----
		// Update callerF.pc = pc and callerF.sp = callerF.stackBase (for exact unwind/traces)
		a.strWByte(Arm64.X2, Arm64.X6, offFramePc);
		a.ldrWByte(Arm64.X13, Arm64.X6, offFrameStackBase);
		a.strWByte(Arm64.X13, Arm64.X6, offFrameSp);

		// Save caller registers + state on ARM64 stack (ZERO GC pointers!)
		a.stpPre(Arm64.X29, Arm64.X30, -80);
		a.stpOff(Arm64.X19, Arm64.X20, 16);
		a.stpOff(Arm64.X21, Arm64.X22, 32);
		a.stpOff(Arm64.X23, Arm64.X1, 48); // [SP,#48] = caller X23, [SP,#56] = argStartSlot

		// Read oldTop, prevActive; save oldTop/oldDepth/prevActive; update Run.top/depth/highDepth/activeDepth
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_TOP);
		a.ldrW(Arm64.X13, Arm64.X15, 0); // W13 = oldTop
		a.strW(Arm64.X3, Arm64.X15, 0);  // Run.top = newTop
		a.strW(Arm64.X13, Arm64.SP, 16); // [SP,#64] = oldTop
		a.strW(Arm64.X9, Arm64.SP, 17);  // [SP,#68] = oldDepth

		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_ACTIVE_DEPTH);
		a.ldrW(Arm64.X16, Arm64.X15, 0); // W16 = prevActive
		a.strW(Arm64.X16, Arm64.SP, 18); // [SP,#72] = prevActive
		a.strW(Arm64.X9, Arm64.X15, 0);  // Run.activeDepth = oldDepth (nf.depth)

		a.addWImm(Arm64.X16, Arm64.X9, 1); // W16 = oldDepth + 1
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_DEPTH);
		a.strW(Arm64.X16, Arm64.X15, 0);   // Run.depth = oldDepth + 1
		a.ldrX(Arm64.X15, Arm64.X24, RT_RUN_HIGH_DEPTH);
		a.ldrW(Arm64.X17, Arm64.X15, 0);
		var skipHiLbl = a.newLabel();
		a.cmpW(Arm64.X16, Arm64.X17);
		a.bCond(Arm64.COND_LE, skipHiLbl);
		a.strW(Arm64.X16, Arm64.X15, 0);
		a.bind(skipHiLbl);

		// Populate nf non-GC fields (W13 = oldTop, W7 = cbase, X8 = nf, X6 = callerF, X14 = info)
		a.strWByte(Arm64.XZR, Arm64.X8, offFramePc);
		a.strWByte(Arm64.X7, Arm64.X8, offFrameBase);
		a.strWByte(Arm64.X13, Arm64.X8, offFrameSavedTop);
		a.ldrW(Arm64.X15, Arm64.X14, 5); // localCount at +20
		a.addW(Arm64.X13, Arm64.X7, Arm64.X15);
		a.strWByte(Arm64.X13, Arm64.X8, offFrameStackBase);
		a.strWByte(Arm64.X13, Arm64.X8, offFrameSp);
		a.ldrXByte(Arm64.X13, Arm64.X6, offFrameS);
		a.strXByte(Arm64.X13, Arm64.X8, offFrameS);
		a.ldrX(Arm64.X13, Arm64.X26, 0); // undef (static old -> no barrier!)
		a.strXByte(Arm64.X13, Arm64.X8, offFrameNewTarget);
		a.strXByte(Arm64.XZR, Arm64.X8, offFrameArgs);

		// Populate calleeMeta (X5) — ONLY 4 slots [nf, cb.consts, cc.refs, cself]!
		a.strX(Arm64.X8, Arm64.X5, 0);  // nf
		a.ldrXByte(Arm64.X13, Arm64.X12, offCodeConsts);
		a.strX(Arm64.X13, Arm64.X5, 1); // cb.consts
		a.ldrXByte(Arm64.X13, Arm64.X11, offClosureRefs);
		a.strX(Arm64.X13, Arm64.X5, 2); // cc.refs
		a.strX(Arm64.X4, Arm64.X5, 3);  // cself

		// Shift X19..X23 to callee's view (X1 = argStartSlot)
		a.addXShift(Arm64.X19, Arm64.X19, Arm64.X1, 3);
		a.addXShift(Arm64.X20, Arm64.X20, Arm64.X1, 3);
		a.addX(Arm64.X21, Arm64.X21, Arm64.X1);
		a.ldrX(Arm64.X22, Arm64.X14, 1); // info.numConsts
		a.movX(Arm64.X23, Arm64.X5);     // calleeMeta

		// Initialize missing locals [min(argc, argCount) .. localCount) to undef
		// (W0 = argc, W15 = localCount)
		a.ldrW(Arm64.X13, Arm64.X14, 4); // argCount at +16
		var haveGivenLbl = a.newLabel();
		a.cmpW(Arm64.X0, Arm64.X13);
		a.bCond(Arm64.COND_GE, haveGivenLbl);
		a.movW(Arm64.X13, Arm64.X0);
		a.bind(haveGivenLbl);
		var doneInitLbl = a.newLabel();
		a.cmpW(Arm64.X13, Arm64.X15);
		a.bCond(Arm64.COND_CS, doneInitLbl);
		a.ldrX(Arm64.X7, Arm64.X26, 0); // undef
		var initLoopLbl = a.newLabel();
		a.bind(initLoopLbl);
		a.strXIdx(Arm64.X7, Arm64.X19, Arm64.X13);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X13);
		a.addXImm(Arm64.X13, Arm64.X13, 1);
		a.cmpW(Arm64.X13, Arm64.X15);
		a.bCond(Arm64.COND_CC, initLoopLbl);
		a.bind(doneInitLbl);

		// Update nf.fn, nf.c, nf.self, nf.caller inline-checked (skip BLR when unchanged!)
		inline function setFrameField(off:Int, valReg:Int):Void {
			var skipLbl = a.newLabel();
			a.ldrXByte(Arm64.X16, Arm64.X8, off);
			a.cmpX(Arm64.X16, valReg);
			a.bCond(Arm64.COND_EQ, skipLbl);
			a.movX(Arm64.X0, Arm64.X8);
			a.movImm32(Arm64.X1, off);
			a.movX(Arm64.X2, valReg);
			a.ldrX(Arm64.X15, Arm64.X24, RT_STUB_SET_REF_WB);
			a.blr(Arm64.X15);
			a.bind(skipLbl);
		}
		setFrameField(offFrameFn, Arm64.X10);
		setFrameField(offFrameC, Arm64.X11);
		setFrameField(offFrameSelf, Arm64.X4);
		setFrameField(offFrameCaller, Arm64.X6);

		// Direct native call to callee's fastEntry!
		a.ldrX(Arm64.X15, Arm64.X14, 0);
		a.blr(Arm64.X15);

		// Copy return value into caller's dstSlot and restore caller registers + Run state
		var retUndefLbl = a.newLabel();
		var retRefLbl = a.newLabel();
		var finishLbl = a.newLabel();

		a.ldrX(Arm64.X1, Arm64.SP, 7); // argStartSlot at [SP, #56]
		a.subXImm(Arm64.X1, Arm64.X1, isMethod ? 2 : 1); // X1 = dstSlot

		a.cmpWImm(Arm64.X0, 1);
		a.bCond(Arm64.COND_EQ, retUndefLbl);

		a.lsrWImm(Arm64.X9, Arm64.X0, 2); // retRel
		a.ldrbIdx(Arm64.X10, Arm64.X21, Arm64.X9);
		a.cbzW(Arm64.X10, retRefLbl);
		// Numeric return value
		a.ldrDIdx(Arm64.D0, Arm64.X20, Arm64.X9);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldrX(Arm64.X23, Arm64.SP, 6);
		a.strDIdx(Arm64.D0, Arm64.X20, Arm64.X1);
		a.strbIdx(Arm64.X10, Arm64.X21, Arm64.X1);
		a.b(finishLbl);

		// Ref return value
		a.bind(retRefLbl);
		a.ldrXIdx(Arm64.X11, Arm64.X19, Arm64.X9);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldrX(Arm64.X23, Arm64.SP, 6);
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);
		a.b(finishLbl);

		// return_undef
		a.bind(retUndefLbl);
		a.ldpOff(Arm64.X19, Arm64.X20, 16);
		a.ldpOff(Arm64.X21, Arm64.X22, 32);
		a.ldrX(Arm64.X23, Arm64.SP, 6);
		a.ldrX(Arm64.X11, Arm64.X26, 0); // undef
		a.strXIdx(Arm64.X11, Arm64.X19, Arm64.X1);
		a.strbIdx(Arm64.XZR, Arm64.X21, Arm64.X1);

		// Restore Run.top, Run.depth, Run.activeDepth
		a.bind(finishLbl);
		a.ldrW(Arm64.X9, Arm64.SP, 16);  // oldTop
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_TOP);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.ldrW(Arm64.X9, Arm64.SP, 17);  // oldDepth
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_DEPTH);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.ldrW(Arm64.X9, Arm64.SP, 18);  // prevActive
		a.ldrX(Arm64.X10, Arm64.X24, RT_RUN_ACTIVE_DEPTH);
		a.strW(Arm64.X9, Arm64.X10, 0);
		a.ldpPost(Arm64.X29, Arm64.X30, 80);
		a.ret();

		// Slow path: tail-call sj_call / sj_call_method(f, argc, argStartSlot, pc)
		a.bind(slowLbl);
		a.movX(Arm64.X3, Arm64.X2);
		a.movX(Arm64.X2, Arm64.X1);
		a.movX(Arm64.X1, Arm64.X0);
		a.ldrX(Arm64.X0, Arm64.X23, 0);
		a.ldrX(Arm64.X15, Arm64.X24, isMethod ? RT_H_CALL_METHOD : RT_H_CALL);
		a.br(Arm64.X15);

		var words = a.finish();
		return words == null ? Ptr.nil() : JitMem.emitWords(words);
	}

	// ---- Runtime @:hxmc.export helpers (direct AAPCS64 calls, ZERO rt_blocking overhead!) ----

	static inline function boxSlot(f:Frame, relSlot:Int):Dynamic {
		var i = f.base + relSlot;
		return Slots.tags[i] ? (Slots.nums[i] : Dynamic) : f.S[i];
	}

	static inline function storeSlot(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		if (Kind.number(v)) {
			Slots.tags[i] = true;
			Slots.nums[i] = Kind.float(v);
		} else {
			Slots.tags[i] = false;
			f.S[i] = v;
		}
	}

	static inline function storeNum(f:Frame, relSlot:Int, n:Float):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = true;
		Slots.nums[i] = n;
	}

	static inline function storeRef(f:Frame, relSlot:Int, v:Dynamic):Void {
		var i = f.base + relSlot;
		Slots.tags[i] = false;
		f.S[i] = v;
	}

	static inline function copySlotLocal(f:Frame, dst:Int, src:Int):Void {
		var di = f.base + dst, si = f.base + src;
		if (Slots.tags[si]) {
			Slots.tags[di] = true;
			Slots.nums[di] = Slots.nums[si];
		} else {
			Slots.tags[di] = false;
			f.S[di] = f.S[si];
		}
	}

	@:keep @:hxmc.export("sj_get_field")
	static function hjGetField(f:Frame, objSlot:Int, ci:Int, dstSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var o:Dynamic = objSlot < 0 ? f.self : boxSlot(f, objSlot);
		var fv:Dynamic = Sites.get(o, Run.jitEnsureSite(f.c.code.consts, ci));
		storeSlot(f, dstSlot, fv);
	}

	@:keep @:hxmc.export("sj_put_field")
	static function hjPutField(f:Frame, objSlot:Int, valSlot:Int, ci:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + objSlot;
		var b = f.c.code;
		var oi = f.base + objSlot;
		var raw:Dynamic = b.consts[ci];
		if (!Slots.tags[oi] && !Kind.string(raw)) {
			var site:Sites.Site = cast raw;
			var o:Dynamic = f.S[oi];
			if (Std.isOfType(o, JsObject)) {
				var obj:JsObject = cast o;
				var s = obj.shape;
				if (s == site.ownShape) {
					obj.setSlot(site.ownSlot, boxSlot(f, valSlot));
					return;
				}
				var fs = site.found;
				var fi = 0, fl = fs.length;
				while (fi < fl) {
					var fd = fs[fi++];
					if (fd.shape == s) {
						var fk = fd.kind;
						if (fk == Sites.Found.SET) {
							obj.setSlot(fd.slot, boxSlot(f, valSlot));
							return;
						} else if (fk == Sites.Found.ADD && fd.epoch == Shapes.epoch && fd.proto == obj.proto && obj.bits & JsObject.NOT_EXTENSIBLE == 0) {
							obj.pushSlot(fd.slot, boxSlot(f, valSlot));
							obj.shape = fd.next;
							if (obj.bits & JsObject.WATCHED != 0) Shapes.epoch++;
							return;
						}
						break;
					}
				}
			}
		}
		Sites.put(boxSlot(f, objSlot), Run.jitEnsureSite(b.consts, ci), boxSlot(f, valSlot), !b.strict);
	}

	@:keep @:hxmc.export("sj_get_array_el")
	static function hjGetArrayEl(f:Frame, objSlot:Int, keySlot:Int, dstSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var oi = f.base + objSlot, ki = f.base + keySlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = f.S[oi];
			if (Slots.tags[ki]) {
				if (Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							storeNum(f, dstSlot, TypedArrays.read(ta, idx));
							return;
						}
					}
				}
			} else if (Std.isOfType(o, JsObject) && Kind.string(f.S[ki])) {
				var obj:JsObject = cast o;
				if (obj.bits & JsObject.PROXY == 0) {
					var s = obj.shape;
					var slot = s.slotOf(cast f.S[ki]);
					if (slot >= 0 && s.attrs[slot] & Attr.ACCESSOR == 0) {
						storeSlot(f, dstSlot, obj.getSlot(slot));
						return;
					}
				}
			}
		}
		var av:Dynamic = Lib.get(boxSlot(f, objSlot), boxSlot(f, keySlot));
		storeSlot(f, dstSlot, av);
	}

	@:keep @:hxmc.export("sj_put_array_el")
	static function hjPutArrayEl(f:Frame, objSlot:Int, keySlot:Int, valSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + objSlot;
		var oi = f.base + objSlot, ki = f.base + keySlot, vi = f.base + valSlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = f.S[oi];
			if (Slots.tags[ki]) {
				if (Std.isOfType(o, JsArray)) {
					var a:JsArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (Slots.tags[vi]) {
								var nv = Slots.nums[vi];
								if (idx < a.nums.length) {
									a.nums[idx] = nv;
									return;
								}
								if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
									a.nums.push(nv);
									a.length = a.nums.length;
									return;
								}
							} else if (idx == 0 && a.nums.length == 0 && a.length == 0 && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items = [f.S[vi]];
								a.length = 1;
								return;
							}
						} else {
							if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
								a.items[idx] = boxSlot(f, valSlot);
								return;
							}
							if (idx == a.items.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.items.push(boxSlot(f, valSlot));
								if (idx >= a.length) a.length = idx + 1;
								return;
							}
						}
					}
				} else if (Slots.tags[vi] && Std.isOfType(o, JsTypedArray)) {
					var ta:JsTypedArray = cast o;
					var fi = Slots.nums[ki];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && ta.kind < TypedArrays.BIGINT64) {
						var data = ta.buffer.data;
						var len = ta.count;
						if (data != null && len >= 0 && idx < len && ta.offset + len * TypedArrays.WIDTHS[ta.kind] <= data.length) {
							TypedArrays.write(ta, idx, Slots.nums[vi]);
							return;
						}
					}
				}
			} else if (Std.isOfType(o, JsObject) && Kind.string(f.S[ki])) {
				var obj:JsObject = cast o;
				if (obj.form == Form.PLAIN && obj.bits & (JsObject.PROXY | JsObject.LOCKED) == 0) {
					var s = obj.shape;
					var slot = s.slotOf(cast f.S[ki]);
					if (slot >= 0 && s.attrs[slot] & (Attr.READONLY | Attr.ACCESSOR | Attr.FROZEN) == 0) {
						obj.setSlot(slot, boxSlot(f, valSlot));
						return;
					}
				}
			}
		}
		var ov:Dynamic = boxSlot(f, objSlot), kv:Dynamic = boxSlot(f, keySlot), vv:Dynamic = boxSlot(f, valSlot);
		if (f.c.code.strict) Lib.put(ov, kv, vv) else Run.jitSloppyPut(ov, kv, vv);
	}

	@:keep @:hxmc.export("sj_get_length")
	static function hjGetLength(f:Frame, objSlot:Int, ci:Int, dstSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + dstSlot;
		var oi = f.base + objSlot;
		if (!Slots.tags[oi]) {
			var o:Dynamic = f.S[oi];
			if (Std.isOfType(o, JsTypedArray)) {
				var ta:JsTypedArray = cast o;
				if (ta.shape == Shapes.typed && ta.proto != null && Run.jitCleanArrayProto()) {
					storeNum(f, dstSlot, ta.length());
					return;
				}
			}
		}
		var lv:Dynamic = Sites.get(boxSlot(f, objSlot), Run.jitEnsureSite(f.c.code.consts, ci));
		storeSlot(f, dstSlot, lv);
	}

	@:keep @:hxmc.export("sj_call")
	static function hjCall(f:Frame, argc:Int, argStartSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + argStartSlot + argc;
		Run.jitSlotsCall(f, argc, f.base + argStartSlot, pc, false);
	}

	@:keep @:hxmc.export("sj_call_method")
	static function hjCallMethod(f:Frame, argc:Int, argStartSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + argStartSlot + argc;
		Run.jitSlotsCall(f, argc, f.base + argStartSlot, pc, true);
	}

	@:keep @:hxmc.export("sj_call_ctor")
	static function hjCallCtor(f:Frame, argc:Int, argStartSlot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + argStartSlot + argc;
		Run.jitSlotsCallCtor(f, argc, f.base + argStartSlot, pc);
	}

	@:keep @:hxmc.export("sj_binop")
	static function hjBinOp(f:Frame, op:Int, sa:Int, pc:Int):Void {
		var sb = sa + 1;
		f.pc = pc;
		f.sp = f.base + sb + 1;
		var ia = f.base + sa, ib = f.base + sb;
		switch op {
			case Op.add:
				if (!Slots.tags[ia] && !Slots.tags[ib] && Kind.string(f.S[ia]) && Kind.string(f.S[ib])) {
					storeRef(f, sa, (f.S[ia] : String) + (f.S[ib] : String));
				} else {
					var rv:Dynamic = Seed.add(boxSlot(f, sa), boxSlot(f, sb));
					storeSlot(f, sa, rv);
				}
			case Op.mod:
				if (Slots.tags[ia] && Slots.tags[ib]) {
					storeNum(f, sa, Slots.nums[ia] % Slots.nums[ib]);
				} else {
					var rv:Dynamic = Operators.binary(op, boxSlot(f, sa), boxSlot(f, sb));
					storeSlot(f, sa, rv);
				}
			case Op.sub | Op.mul | Op.div | Op.pow | Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
				var rv:Dynamic = Operators.binary(op, boxSlot(f, sa), boxSlot(f, sb));
				storeSlot(f, sa, rv);
			case Op.lt:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] < Slots.nums[ib] : Lib.relation(boxSlot(f, sa), boxSlot(f, sb), "<");
				storeRef(f, sa, r);
			case Op.lte:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] <= Slots.nums[ib] : Lib.relation(boxSlot(f, sa), boxSlot(f, sb), "<=");
				storeRef(f, sa, r);
			case Op.gt:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] > Slots.nums[ib] : Lib.relation(boxSlot(f, sa), boxSlot(f, sb), ">");
				storeRef(f, sa, r);
			case Op.gte:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] >= Slots.nums[ib] : Lib.relation(boxSlot(f, sa), boxSlot(f, sb), ">=");
				storeRef(f, sa, r);
			case Op.eq:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] == Slots.nums[ib] : Seed.looseEq(boxSlot(f, sa), boxSlot(f, sb));
				storeRef(f, sa, r);
			case Op.neq:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] != Slots.nums[ib] : !Seed.looseEq(boxSlot(f, sa), boxSlot(f, sb));
				storeRef(f, sa, r);
			case Op.strict_eq:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] == Slots.nums[ib] : (Slots.tags[ia] != Slots.tags[ib] ? false : Seed.strictEq(f.S[ia], f.S[ib]));
				storeRef(f, sa, r);
			case Op.strict_neq:
				var r = Slots.tags[ia] && Slots.tags[ib] ? Slots.nums[ia] != Slots.nums[ib] : (Slots.tags[ia] != Slots.tags[ib] ? true : !Seed.strictEq(f.S[ia], f.S[ib]));
				storeRef(f, sa, r);
			case Op.instanceof_:
				storeRef(f, sa, Lib.instanceOf(boxSlot(f, sa), boxSlot(f, sb)));
			case Op.in_:
				var obj:Dynamic = boxSlot(f, sb);
				if (!Lib.isObject(obj)) Lib.error("TypeError", "Cannot use 'in' operator to search for '" + Seed.text(boxSlot(f, sa)) + "' in " + Seed.text(obj));
				storeRef(f, sa, Lib.has(obj, Lib.key(boxSlot(f, sa))));
			case Op.delete_:
				storeRef(f, sa, Run.jitDeleteProperty(boxSlot(f, sa), boxSlot(f, sb), f.c.code.strict));
			case _:
		}
	}

	@:keep @:hxmc.export("sj_unop")
	static function hjUnOp(f:Frame, op:Int, s:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + s + 1;
		var is = f.base + s;
		switch op {
			case Op.neg | Op.plus | Op.inc | Op.dec | Op.not:
				var rv:Dynamic = Operators.unary(op, boxSlot(f, s));
				storeSlot(f, s, rv);
			case Op.post_inc | Op.post_dec:
				var v:Dynamic = Operators.toNumeric(boxSlot(f, s));
				storeSlot(f, s, v);
				var r2:Dynamic = Operators.unary(op == Op.post_inc ? Op.inc : Op.dec, v);
				storeSlot(f, s + 1, r2);
			case Op.lnot:
				var truth = if (Slots.tags[is]) {
					var x = Slots.nums[is];
					x != 0 && x == x;
				} else Seed.truth(f.S[is]);
				storeRef(f, s, !truth);
			case Op.typeof_:
				storeRef(f, s, Slots.tags[is] ? "number" : Seed.typeOf(f.S[is]));
			case Op.to_string:
				var v:Dynamic = boxSlot(f, s);
				if (Std.isOfType(v, helder.js.Symbols.JsSymbol)) Lib.error("TypeError", "Cannot convert a Symbol value to a string");
				storeRef(f, s, Seed.text(v));
			case Op.to_object:
				storeRef(f, s, Lib.toObject(boxSlot(f, s)));
			case Op.to_propkey:
				storeSlot(f, s, Run.jitPropKey(boxSlot(f, s)));
			case _:
		}
	}

	@:keep @:hxmc.export("sj_cmp")
	static function hjCmp(f:Frame, kind:Int, sa:Int, sb:Int, pc:Int):Int {
		f.pc = pc;
		var ia = f.base + sa, ib = f.base + sb;
		if (kind == 4 || kind == 5) {
			var ta = Slots.tags[ia], tb = Slots.tags[ib];
			var eq = if (ta && tb) Slots.nums[ia] == Slots.nums[ib] else if (ta != tb) false else Seed.strictEq(f.S[ia], f.S[ib]);
			return (kind == 4 ? eq : !eq) ? 1 : 0;
		}
		var a:Dynamic = boxSlot(f, sa), b:Dynamic = boxSlot(f, sb);
		var res = switch kind {
			case 0: Lib.relation(a, b, "<");
			case 1: Lib.relation(a, b, "<=");
			case 2: Lib.relation(a, b, ">");
			case 3: Lib.relation(a, b, ">=");
			case 6: Seed.looseEq(a, b);
			case _: !Seed.looseEq(a, b);
		};
		return res ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_cmp_loc_num")
	static function hjCmpLocNum(f:Frame, loc:Int, ci:Int, kind:Int, pc:Int):Int {
		f.pc = pc;
		var nv = f.c.code.numConsts[ci];
		if (kind == 4 || kind == 5) {
			var il = f.base + loc;
			var eq = Slots.tags[il] && Slots.nums[il] == nv;
			return (kind == 4 ? eq : !eq) ? 1 : 0;
		}
		var a:Dynamic = boxSlot(f, loc);
		var b:Dynamic = (nv : Dynamic);
		var res = switch kind {
			case 0: Lib.relation(a, b, "<");
			case 1: Lib.relation(a, b, "<=");
			case 2: Lib.relation(a, b, ">");
			case 3: Lib.relation(a, b, ">=");
			case 6: Seed.looseEq(a, b);
			case _: !Seed.looseEq(a, b);
		};
		return res ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_truth")
	static function hjTruth(f:Frame, slot:Int):Int {
		var i = f.base + slot;
		if (Slots.tags[i]) {
			var x = Slots.nums[i];
			return x != 0 && x == x ? 1 : 0;
		}
		var v:Dynamic = f.S[i];
		return Seed.truth(v) ? 1 : 0;
	}

	@:keep @:hxmc.export("sj_loc_slow")
	static function hjLocSlow(f:Frame, kind:Int, a:Int, b:Int, dstOrPc:Int, pc:Int):Void {
		f.pc = pc;
		switch kind {
			case 0: // inc_loc a
				var r:Dynamic = Operators.unary(Op.inc, boxSlot(f, a));
				storeSlot(f, a, r);
			case 1: // dec_loc a
				var r:Dynamic = Operators.unary(Op.dec, boxSlot(f, a));
				storeSlot(f, a, r);
			case 2: // add_loc_loc dst=a src=b
				var r:Dynamic = Seed.add(boxSlot(f, a), boxSlot(f, b));
				storeSlot(f, a, r);
			case 3: // get_loc_add_num slot=a ci=b dst=dstOrPc
				var r:Dynamic = Seed.add(boxSlot(f, a), (f.c.code.numConsts[b] : Dynamic));
				storeSlot(f, dstOrPc, r);
			case _: // get_loc_sub_num slot=a ci=b dst=dstOrPc
				var r:Dynamic = Operators.binary(Op.sub, boxSlot(f, a), f.c.code.numConsts[b]);
				storeSlot(f, dstOrPc, r);
		}
	}

	@:keep @:hxmc.export("sj_var_op")
	static function hjVarOp(f:Frame, op:Int, arg:Int, slot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.get_var:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], false);
				storeSlot(f, slot, gv);
			case Op.get_var_undef:
				var gv:Dynamic = Run.jitGlobalGet(b.consts[arg], true);
				storeSlot(f, slot, gv);
			case Op.put_var:
				Run.jitGlobalPut(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.put_var_init:
				Run.jitGlobalPutInit(b.consts[arg], boxSlot(f, slot), b.strict);
			case Op.delete_var:
				storeRef(f, slot, Run.jitDeleteVar(b.consts[arg]));
			case Op.get_var_ref_check:
				Run.jitUninitializedRef(b, arg);
			case Op.put_var_ref | Op.put_var_ref_check_init | Op.set_var_ref:
				var r = f.c.refs[arg];
				var i = f.base + slot;
				if (Slots.tags[i]) {
					r.isNum = true;
					r.n = Slots.nums[i];
				} else {
					r.isNum = false;
					r.v = f.S[i];
				}
			case Op.put_var_ref_check:
				var r = f.c.refs[arg];
				if (!r.isNum && Lib.same(r.v, Run.UNINIT)) Run.jitUninitializedRef(b, arg);
				var i = f.base + slot;
				if (Slots.tags[i]) {
					r.isNum = true;
					r.n = Slots.nums[i];
				} else {
					r.isNum = false;
					r.v = f.S[i];
				}
			case Op.inc_var_ref:
				var r = f.c.refs[arg];
				if (r.isNum) r.n = r.n + 1.0 else Run.slowIncRef(r);
			case Op.put_cell | Op.put_cell_check_init | Op.set_cell:
				var r:Ref = cast f.S[f.base + arg];
				var i = f.base + slot;
				if (Slots.tags[i]) {
					r.isNum = true;
					r.n = Slots.nums[i];
				} else {
					r.isNum = false;
					r.v = f.S[i];
				}
			case Op.put_cell_check:
				var r:Ref = cast f.S[f.base + arg];
				if (!r.isNum && Lib.same(r.v, Run.UNINIT)) Run.jitUninitialized(b, arg);
				var i = f.base + slot;
				if (Slots.tags[i]) {
					r.isNum = true;
					r.n = Slots.nums[i];
				} else {
					r.isNum = false;
					r.v = f.S[i];
				}
			case Op.get_cell_check:
				Run.jitUninitialized(b, arg);
			case _:
		}
	}

	@:keep @:hxmc.export("sj_misc")
	static function hjMisc(f:Frame, op:Int, a0:Int, a1:Int, slot:Int, pc:Int):Void {
		f.pc = pc;
		f.sp = f.base + slot;
		var b = f.c.code;
		switch op {
			case Op.object:
				storeRef(f, slot, new JsObject(Builtins.ObjectProto));
			case Op.fclosure:
				storeRef(f, slot, Run.jitClosure(b.consts[a0], f));
			case Op.array_from:
				var n = a0;
				var base = f.base + slot;
				if (n == 0) {
					storeRef(f, slot, new JsArray(Builtins.ArrayProto, null, []));
				} else {
					var allNum = true;
					for (i in 0...n) if (!Slots.tags[base + i]) {
						allNum = false;
						break;
					}
					if (allNum) {
						var an = new Array<Float>();
						an.resize(n);
						for (i in 0...n) an[i] = Slots.nums[base + i];
						var arr = new JsArray(Builtins.ArrayProto, null, an);
						arr.length = n;
						storeRef(f, slot, arr);
					} else {
						var items = new Array<Dynamic>();
						items.resize(n);
						for (i in 0...n) items[i] = boxSlot(f, slot + i);
						storeRef(f, slot, Lib.array(items));
					}
				}
			case Op.define_field:
				var name:String = b.consts[a0];
				var oi = f.base + slot - 1;
				if (!Slots.tags[oi] && Std.isOfType(f.S[oi], JsObject)) {
					var obj:JsObject = cast f.S[oi];
					if (obj.form == Form.PLAIN && obj.bits == 0 && !obj.shape.dict && obj.layout == null) {
						var s = obj.shape;
						var sl = s.keys.length == 0 ? -1 : s.slotOf(name);
						if (sl < 0) {
							var next = s.with(name, 0, Shapes.KEYS, false);
							if (next != null) {
								obj.pushSlot(s.keys.length, boxSlot(f, slot));
								obj.shape = next;
								return;
							}
						} else if (s.attrs[sl] == 0) {
							obj.setSlot(sl, boxSlot(f, slot));
							return;
						}
					}
				}
				Lib.defineOwn(boxSlot(f, slot - 1), name, boxSlot(f, slot));
			case Op.define_array_el:
				Lib.defineOwn(boxSlot(f, slot - 2), Lib.key(boxSlot(f, slot - 1)), boxSlot(f, slot));
			case Op.append:
				var idx = Run.jitAppend(boxSlot(f, slot - 2), boxSlot(f, slot - 1), boxSlot(f, slot));
				storeNum(f, slot - 1, idx);
			case Op.copy_data_properties:
				var m = a0;
				Run.jitCopyDataProperties(boxSlot(f, slot - 1 - (m & 3)), boxSlot(f, slot - 1 - ((m >> 2) & 7)), boxSlot(f, slot - 1 - ((m >> 5) & 7)));
			case Op.set_name:
				Run.jitSetName(boxSlot(f, slot - 1), b.consts[a0]);
			case Op.set_name_computed:
				Run.jitSetName(boxSlot(f, slot - 1), helder.js.Symbols.functionName(Lib.key(boxSlot(f, slot - 2))));
			case Op.set_proto:
				var p:Dynamic = boxSlot(f, slot);
				if (p == null || Lib.isObject(p)) Lib.setPrototype(boxSlot(f, slot - 1), p);
			case Op.define_method:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), b.consts[a0], boxSlot(f, slot), a1);
			case Op.define_method_computed:
				Run.jitDefineMethod(f, boxSlot(f, slot - 1), boxSlot(f, slot), boxSlot(f, slot + 1), a0);
			case Op.regexp:
				storeRef(f, slot - 1, Seed.libRegExp(boxSlot(f, slot - 1), boxSlot(f, slot)));
			case Op.special_object:
				var res:Dynamic = switch a0 {
					case Special.ARGUMENTS: Run.jitArguments(f.args, null, f.fn);
					case Special.MAPPED_ARGUMENTS: Run.jitArguments(f.args, [for (i in 0...b.argCount) f.S[f.base + i]], f.fn);
					case Special.VAR_OBJECT: new JsObject(null);
					case Special.THIS_FUNC: f.fn;
					case Special.NEW_TARGET: f.newTarget;
					case _: f.c.home;
				};
				storeRef(f, slot, res);
			case Op.rest:
				var first = a0;
				storeRef(f, slot, Lib.array(first < f.args.length ? f.args.slice(first) : []));
			case Op.apply:
				var args = Lib.toList(boxSlot(f, slot + 2));
				var r:Dynamic = a0 == 0 ? Lib.call(boxSlot(f, slot), boxSlot(f, slot + 1), args) : Lib.construct(boxSlot(f, slot), args, boxSlot(f, slot + 1));
				storeSlot(f, slot, r);
			case Op.new_cell:
				var i = f.base + a0;
				var r = Slots.tags[i] ? new Ref(null, Slots.nums[i], true) : new Ref(f.S[i], 0, false);
				Slots.tags[i] = false;
				f.S[i] = r;
			case Op.close_loc:
				var i = f.base + a0;
				var r:Ref = cast f.S[i];
				f.S[i] = new Ref(r.v, r.n, r.isNum);
			case Op.get_array_el2:
				var av:Dynamic = Lib.get(boxSlot(f, slot - 2), boxSlot(f, slot - 1));
				storeSlot(f, slot - 1, av);
			case Op.get_array_el3:
				var o:Dynamic = boxSlot(f, slot - 2), rawK:Dynamic = boxSlot(f, slot - 1);
				if (o == null || Lib.same(o, Lib.undef())) Lib.get(o, rawK);
				var k:Dynamic = Run.jitPropKey(rawK);
				storeSlot(f, slot - 1, k);
				var av:Dynamic = Lib.get(o, k);
				storeSlot(f, slot, av);
			case Op.put_array_el_loc_num:
				var al = a0, il = a1, ci = slot;
				var nv = b.numConsts[ci];
				var ai = f.base + al, ii = f.base + il;
				if (Slots.tags[ii] && !Slots.tags[ai] && Std.isOfType(f.S[ai], JsArray)) {
					var a:JsArray = cast f.S[ai];
					var fi = Slots.nums[ii];
					var idx = Std.int(fi);
					if (idx >= 0 && fi == idx && a.shape == Shapes.array && a.extensible) {
						if (a.nums != null) {
							if (idx < a.nums.length) {
								a.nums[idx] = nv;
								return;
							}
							if (idx == a.nums.length && a.lengthWritable && a.proto == Builtins.ArrayProto && Run.jitCleanArrayProto()) {
								a.nums.push(nv);
								a.length = a.nums.length;
								return;
							}
						} else if (idx < a.items.length && !Lib.same(a.items[idx], Lib.hole)) {
							a.items[idx] = (nv : Dynamic);
							return;
						}
					}
				}
				var ov:Dynamic = boxSlot(f, al), kv:Dynamic = boxSlot(f, il);
				if (b.strict) Lib.put(ov, kv, (nv : Dynamic)) else Run.jitSloppyPut(ov, kv, (nv : Dynamic));
			case Op.for_in_start:
				Run.jitForInStart(f, slot - 1);
			case Op.for_in_next:
				Run.jitForInNext(f, slot);
			case Op.throw_:
				throw Frames.throwing(boxSlot(f, slot));
			case Op.throw_error:
				Run.jitThrowError(b.consts[a0], a1);
			case Op.get_loc_check: // TDZ error
				Run.jitUninitialized(b, a0);
			case Op.perm3 | Op.perm4 | Op.perm5 | Op.insert2 | Op.insert3 | Op.insert4 | Op.swap2 | Op.rot4l | Op.rot5l | Op.dup3:
				doStackPerm(f, op, slot);
			case _:
		}
	}

	static function doStackPerm(f:Frame, op:Int, sp:Int):Void {
		var base = f.base, S = f.S, N = Slots.nums, T = Slots.tags;
		switch op {
			case Op.dup3:
				copySlotLocal(f, sp, sp - 3);
				copySlotLocal(f, sp + 1, sp - 2);
				copySlotLocal(f, sp + 2, sp - 1);
			case Op.insert2:
				copySlotLocal(f, sp, sp - 1);
				copySlotLocal(f, sp - 1, sp - 2);
				copySlotLocal(f, sp - 2, sp);
			case Op.insert3:
				copySlotLocal(f, sp, sp - 1);
				copySlotLocal(f, sp - 1, sp - 2);
				copySlotLocal(f, sp - 2, sp - 3);
				copySlotLocal(f, sp - 3, sp);
			case Op.insert4:
				copySlotLocal(f, sp, sp - 1);
				copySlotLocal(f, sp - 1, sp - 2);
				copySlotLocal(f, sp - 2, sp - 3);
				copySlotLocal(f, sp - 3, sp - 4);
				copySlotLocal(f, sp - 4, sp);
			case Op.perm3:
				var i2 = base + sp - 2, tt = T[i2], tn = tt ? N[i2] : 0.0, tv:Dynamic = tt ? null : S[i2];
				copySlotLocal(f, sp - 2, sp - 3);
				var i3 = base + sp - 3;
				T[i3] = tt;
				if (tt) N[i3] = tn else S[i3] = tv;
			case Op.perm4:
				var i2 = base + sp - 2, tt = T[i2], tn = tt ? N[i2] : 0.0, tv:Dynamic = tt ? null : S[i2];
				copySlotLocal(f, sp - 2, sp - 3);
				copySlotLocal(f, sp - 3, sp - 4);
				var i4 = base + sp - 4;
				T[i4] = tt;
				if (tt) N[i4] = tn else S[i4] = tv;
			case Op.perm5:
				var i2 = base + sp - 2, tt = T[i2], tn = tt ? N[i2] : 0.0, tv:Dynamic = tt ? null : S[i2];
				copySlotLocal(f, sp - 2, sp - 3);
				copySlotLocal(f, sp - 3, sp - 4);
				copySlotLocal(f, sp - 4, sp - 5);
				var i5 = base + sp - 5;
				T[i5] = tt;
				if (tt) N[i5] = tn else S[i5] = tv;
			case Op.swap2:
				var i4 = base + sp - 4, t1 = T[i4], n1 = t1 ? N[i4] : 0.0, v1:Dynamic = t1 ? null : S[i4];
				var i3 = base + sp - 3, t2 = T[i3], n2 = t2 ? N[i3] : 0.0, v2:Dynamic = t2 ? null : S[i3];
				copySlotLocal(f, sp - 4, sp - 2);
				copySlotLocal(f, sp - 3, sp - 1);
				var i2 = base + sp - 2, i1 = base + sp - 1;
				T[i2] = t1;
				if (t1) N[i2] = n1 else S[i2] = v1;
				T[i1] = t2;
				if (t2) N[i1] = n2 else S[i1] = v2;
			case Op.rot4l:
				var i4 = base + sp - 4, tt = T[i4], tn = tt ? N[i4] : 0.0, tv:Dynamic = tt ? null : S[i4];
				copySlotLocal(f, sp - 4, sp - 3);
				copySlotLocal(f, sp - 3, sp - 2);
				copySlotLocal(f, sp - 2, sp - 1);
				var i1 = base + sp - 1;
				T[i1] = tt;
				if (tt) N[i1] = tn else S[i1] = tv;
			case Op.rot5l:
				var i5 = base + sp - 5, tt = T[i5], tn = tt ? N[i5] : 0.0, tv:Dynamic = tt ? null : S[i5];
				copySlotLocal(f, sp - 5, sp - 4);
				copySlotLocal(f, sp - 4, sp - 3);
				copySlotLocal(f, sp - 3, sp - 2);
				copySlotLocal(f, sp - 2, sp - 1);
				var i1 = base + sp - 1;
				T[i1] = tt;
				if (tt) N[i1] = tn else S[i1] = tv;
			case _:
		}
	}

	// ---- Compiler ----

	static function isSupported(op:Int):Bool {
		return switch op {
			case Op.push_num | Op.push_const | Op.fclosure | Op.undefined | Op.null_ | Op.push_this
				| Op.push_false | Op.push_true | Op.object | Op.special_object | Op.rest
				| Op.drop | Op.nip | Op.nip1 | Op.dup | Op.dup1 | Op.dup2 | Op.dup3
				| Op.insert2 | Op.insert3 | Op.insert4 | Op.perm3 | Op.perm4 | Op.perm5
				| Op.swap | Op.swap2 | Op.rot3l | Op.rot3r | Op.rot4l | Op.rot5l
				| Op.call | Op.call_method | Op.call_constructor | Op.array_from | Op.apply
				| Op.return_ | Op.return_undef | Op.throw_ | Op.throw_error | Op.regexp
				| Op.get_var_undef | Op.get_var | Op.put_var | Op.put_var_init | Op.delete_var
				| Op.get_field | Op.get_field2 | Op.put_field
				| Op.get_array_el | Op.get_array_el2 | Op.get_array_el3 | Op.put_array_el
				| Op.define_field | Op.set_name | Op.set_name_computed | Op.set_proto
				| Op.define_array_el | Op.append | Op.copy_data_properties
				| Op.define_method | Op.define_method_computed
				| Op.get_loc | Op.put_loc | Op.set_loc | Op.set_loc_uninitialized
				| Op.get_loc_check | Op.put_loc_check | Op.put_loc_check_init
				| Op.get_cell | Op.put_cell | Op.set_cell
				| Op.get_cell_check | Op.put_cell_check | Op.put_cell_check_init
				| Op.new_cell | Op.close_loc
				| Op.get_var_ref | Op.put_var_ref | Op.set_var_ref
				| Op.get_var_ref_check | Op.put_var_ref_check | Op.put_var_ref_check_init
				| Op.if_false | Op.if_true | Op.goto_
				| Op.to_object | Op.to_propkey | Op.to_string
				| Op.for_in_start | Op.for_in_next
				| Op.neg | Op.plus | Op.dec | Op.inc | Op.post_dec | Op.post_inc | Op.not | Op.lnot
				| Op.typeof_ | Op.delete_
				| Op.mul | Op.div | Op.mod | Op.add | Op.sub | Op.pow
				| Op.shl | Op.sar | Op.shr | Op.and | Op.xor | Op.or
				| Op.lt | Op.lte | Op.gt | Op.gte | Op.instanceof_ | Op.in_
				| Op.eq | Op.neq | Op.strict_eq | Op.strict_neq
				| Op.is_undefined_or_null | Op.is_undefined | Op.is_null
				| Op.nop | Op.line_num
				| Op.get_length | Op.cmp_jump
				| Op.inc_loc | Op.dec_loc | Op.inc_var_ref | Op.add_loc_loc
				| Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump
				| Op.get_loc_sub_num | Op.get_loc_add_num
				| Op.get_loc_array_el | Op.put_array_el_loc_num
				| Op.get_loc_field | Op.get_loc_length | Op.get_this_field:
				true;
			case _:
				false;
		}
	}

	static inline function cmpCond(kind:Int, jumpWhenTrue:Bool):Int {
		var base = switch kind {
			case 0: Arm64.COND_MI; // <  (false for NaN)
			case 1: Arm64.COND_LS; // <= (false for NaN)
			case 2: Arm64.COND_GT; // >  (false for NaN)
			case 3: Arm64.COND_GE; // >= (false for NaN)
			case 4 | 6: Arm64.COND_EQ; // === / == (false for NaN)
			case _: Arm64.COND_NE; // !== / != (true for NaN)
		};
		return jumpWhenTrue ? base : (base ^ 1);
	}

	static inline function stackEffect(code:Vector<Int>, pc:Int, op:Int):Int {
		return switch op {
			case Op.call: -code[pc + 1];
			case Op.call_method | Op.call_constructor: -code[pc + 1] - 1;
			case Op.array_from: 1 - code[pc + 1];
			case _: Op.STACK[op];
		};
	}

	public static function compile(b:Code):Null<SlotsCompiled> {
		if (!Jit.enabled || !enabled || !init()) return null;
		if (b.funcKind != FuncKind.NORMAL || b.isDerivedClassConstructor) return null;
		var code = b.code;
		if (code == null || code.length == 0 || code.length > MAX_BC_LEN) return null;
		var lc = b.localCount;
		if (lc + b.maxStack >= MAX_SLOTS) return null;

		// Pass 1: verify all ops supported + compute exact static sp at every reachable PC
		var len = code.length;
		var spAt = spAtBuf;
		var labelAt = labelAtBuf;
		var work = workBuf;
		var backTargets = backBuf;
		spAt.resize(len);
		labelAt.resize(len);
		for (i in 0...len) {
			spAt[i] = -1;
			labelAt[i] = -1;
		}
		work.resize(0);
		backTargets.resize(0);
		work.push(0);
		spAt[0] = 0;

		var a = new Arm64();

		inline function getLabel(t:Int):Int {
			var l = labelAt[t];
			if (l < 0) {
				l = a.newLabel();
				labelAt[t] = l;
			}
			return l;
		}

		inline function recordBack(fromPc:Int, target:Int):Void {
			if (target <= fromPc && backTargets.indexOf(target) < 0) backTargets.push(target);
		}

		inline function edge(target:Int, d:Int):Bool {
			if (target < 0 || target >= len || d < 0 || lc + d >= MAX_SLOTS) return false;
			var prev = spAt[target];
			if (prev == -1) {
				spAt[target] = d;
				work.push(target);
				return true;
			}
			return prev == d;
		}

		var hasCalls = false;
		while (work.length > 0) {
			var p = work.pop();
			var d = spAt[p];
			var op = code[p];
			if (!isSupported(op)) return null;
			if (op == Op.call || op == Op.call_method || op == Op.call_constructor || op == Op.apply) hasCalls = true;
			var next = p + 1 + Op.SIZE[op];
			var after = d + stackEffect(code, p, op);
			switch op {
				case Op.return_ | Op.return_undef | Op.throw_ | Op.throw_error:
				case Op.goto_:
					var t = code[p + 1];
					if (t < 0 || t >= len) return null;
					getLabel(t);
					recordBack(p, t);
					if (!edge(t, after)) return null;
				case Op.if_false | Op.if_true:
					var t = code[p + 1];
					if (t < 0 || t >= len) return null;
					getLabel(t);
					recordBack(p, t);
					if (!edge(t, after) || !edge(next, after)) return null;
				case Op.cmp_jump:
					var t = code[p + 3];
					if (t < 0 || t >= len) return null;
					getLabel(t);
					recordBack(p, t);
					if (!edge(t, after) || !edge(next, after)) return null;
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					var t = code[p + 5];
					if (t < 0 || t >= len) return null;
					getLabel(t);
					recordBack(p, t);
					if (!edge(t, after) || !edge(next, after)) return null;
				case _:
					if (next < len && !edge(next, after)) return null;
			}
		}

		// Pre-ensure Site objects for all property ops so JIT reads Site* directly without string check
		var consts = b.consts;
		if (consts != null) {
			var p = 0;
			while (p < len) {
				var op = code[p];
				if (spAt[p] >= 0) {
					switch op {
						case Op.get_field | Op.get_field2 | Op.put_field | Op.get_this_field | Op.get_length:
							Run.jitEnsureSite(consts, code[p + 1]);
						case Op.get_loc_field | Op.get_loc_length:
							Run.jitEnsureSite(consts, code[p + 2]);
						case _:
					}
				}
				p += 1 + Op.SIZE[op];
			}
		}

		// Copy numConsts off-heap (never moves!)
		var numConsts = b.numConsts;
		var nConsts = numConsts != null ? numConsts.length : 0;
		var constBuf = JitMem.allocOffHeap((nConsts > 0 ? nConsts : 1) * 8);
		if (constBuf.isNull()) return null;
		var constF:Ptr<Float> = constBuf.raw();
		for (i in 0...nConsts) constF[i] = numConsts[i];

		// Out-of-line slow stubs appended after main bytecode stream
		var slowFns:Array<() -> Void> = [];
		inline function addSlow(fn:() -> Void):Int {
			var lbl = a.newLabel();
			slowFns.push(() -> {
				a.bind(lbl);
				fn();
			});
			return lbl;
		}

		var epilogue = a.newLabel();
		var epilogueUndef = a.newLabel();
		var epilogueThrow = a.newLabel();

		// ---- Fast Entry Prologue ----
		// Entered from shared stubEnter OR directly from stubCall/stubCallMethod!
		// X19..X26 are already set up: [refs, nums, tags, numConsts, meta, rtTable, typeFlags, metaLimit].
		a.stpPre(Arm64.X29, Arm64.X30, -16);

		// Helper emitters
		inline function callRt(rtIdx:Int):Void {
			a.ldrX(Arm64.X15, Arm64.X24, rtIdx);
			a.blr(Arm64.X15);
		}
		inline function checkThrow():Void {}

		// Copy slot `src` -> `dst` (branchless 6 instructions! Every Slots.refs slot holds null or valid GC ref)
		function emitCopySlot(dst:Int, src:Int):Void {
			if (dst == src) return;
			a.ldrb(Arm64.X9, Arm64.X21, src);
			a.ldrD(Arm64.D0, Arm64.X20, src);
			a.ldrX(Arm64.X10, Arm64.X19, src);
			a.strb(Arm64.X9, Arm64.X21, dst);
			a.strD(Arm64.D0, Arm64.X20, dst);
			a.strX(Arm64.X10, Arm64.X19, dst);
		}

		// Store Dynamic in `valReg` into constant slot `dst` (unboxes T_BOXFLOAT/T_BOXINT, else stores ref).
		function emitStoreDynConst(valReg:Int, dst:Int):Void {
			var isRefLbl = a.newLabel();
			var doneLbl = a.newLabel();
			a.cbzX(valReg, isRefLbl);
			a.ldurH(Arm64.X12, valReg, -8);
			a.cmpWImm(Arm64.X12, Types.T_BOXFLOAT);
			var notF64Lbl = a.newLabel();
			a.bCond(Arm64.COND_NE, notF64Lbl);
			a.ldrD(Arm64.D0, valReg, 0);
			a.strD(Arm64.D0, Arm64.X20, dst);
			a.movzX(Arm64.X12, 1);
			a.strb(Arm64.X12, Arm64.X21, dst);
			a.b(doneLbl);
			a.bind(notF64Lbl);
			a.cmpWImm(Arm64.X12, Types.T_BOXINT);
			a.bCond(Arm64.COND_NE, isRefLbl);
			a.ldrW(Arm64.X12, valReg, 0);
			a.scvtfW(Arm64.D0, Arm64.X12);
			a.strD(Arm64.D0, Arm64.X20, dst);
			a.movzX(Arm64.X12, 1);
			a.strb(Arm64.X12, Arm64.X21, dst);
			a.b(doneLbl);
			a.bind(isRefLbl);
			a.strX(valReg, Arm64.X19, dst);
			a.strb(Arm64.XZR, Arm64.X21, dst);
			a.bind(doneLbl);
		}

		// Emit inline monomorphic property read (with inline overflow!) + out-of-line stubGetField fallback.
		// `objSlot == -1` means `this` ([X23, #24]). `protoFirst == true` (for Op.get_field2 method calls) checks protoShape inline!
		function emitGetField(objSlot:Int, ci:Int, dstSlot:Int, curPc:Int, protoFirst:Bool = false):Void {
			var contLbl = a.newLabel();
			var slowNonObjLbl = addSlow(() -> {
				a.ldrX(Arm64.X0, Arm64.X23, 0);
				a.movImm32(Arm64.X1, objSlot);
				a.movImm32(Arm64.X2, ci);
				a.movImm32(Arm64.X3, dstSlot);
				a.movImm32(Arm64.X4, curPc);
				callRt(RT_H_GET_FIELD);
				a.b(contLbl);
			});
			var shapeMissLbl = addSlow(() -> {
				// X9 = verified non-null JsObject, X11 = Site*, X12 = obj.shape!
				a.movX(Arm64.X0, Arm64.X9);
				a.movImm32(Arm64.X1, objSlot);
				a.movImm32(Arm64.X2, ci);
				a.movImm32(Arm64.X3, dstSlot);
				a.movImm32(Arm64.X4, curPc);
				callRt(RT_STUB_GET_FIELD_MISS);
				a.b(contLbl);
			});

			// Hot inline fast path: JsObject + shape check + inline OR overflow slot read
			if (objSlot < 0) {
				a.ldrX(Arm64.X9, Arm64.X23, 3);
			} else {
				a.ldrb(Arm64.X9, Arm64.X21, objSlot);
				a.cbnzW(Arm64.X9, slowNonObjLbl);
				a.ldrX(Arm64.X9, Arm64.X19, objSlot);
			}
			a.cbzX(Arm64.X9, slowNonObjLbl);
			a.ldurH(Arm64.X10, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
			a.tbzX(Arm64.X10, 0, slowNonObjLbl);
			a.ldrX(Arm64.X11, Arm64.X23, 1); // b.consts
			if (ci <= 4095) a.ldrX(Arm64.X11, Arm64.X11, ci) else {
				a.movImm32(Arm64.X10, ci);
				a.ldrXIdx(Arm64.X11, Arm64.X11, Arm64.X10);
			}
			a.ldrXByte(Arm64.X12, Arm64.X9, offObjShape);
			if (protoFirst) {
				// Method lookup (obj.method()): 95% prototype hit!
				a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoShape);
				a.cmpX(Arm64.X12, Arm64.X13);
				a.bCond(Arm64.COND_NE, shapeMissLbl);
				a.ldrXByte(Arm64.X13, Arm64.X9, offObjProto);
				a.ldrXByte(Arm64.X14, Arm64.X11, offSiteProtoObj);
				a.cmpX(Arm64.X13, Arm64.X14);
				a.bCond(Arm64.COND_NE, shapeMissLbl);
				a.ldrX(Arm64.X13, Arm64.X24, RT_SHAPES_EPOCH);
				a.ldrW(Arm64.X13, Arm64.X13, 0);
				a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoEpoch);
				a.cmpW(Arm64.X13, Arm64.X14);
				a.bCond(Arm64.COND_NE, shapeMissLbl);
				a.ldrXByte(Arm64.X13, Arm64.X11, offSiteProtoHolder);
				a.ldrWByte(Arm64.X14, Arm64.X11, offSiteProtoSlot);
				emitReadObjSlot(a, Arm64.X13, Arm64.X14);
			} else {
				a.ldrXByte(Arm64.X13, Arm64.X11, offSiteOwnShape);
				a.cmpX(Arm64.X12, Arm64.X13);
				a.bCond(Arm64.COND_NE, shapeMissLbl);
				a.ldrWByte(Arm64.X14, Arm64.X11, offSiteOwnSlot);
				emitReadObjSlot(a, Arm64.X9, Arm64.X14);
			}
			emitStoreDynConst(Arm64.X10, dstSlot);
			a.bind(contLbl);
		}

		// Emit inline truthiness test on `slot` (handles num, null, undef, JsObject, Bool, String inline!)
		function emitTruthBranch(slot:Int, jumpWhenTrue:Bool, tgtLbl:Int):Void {
			var fallLbl = a.newLabel();
			var trueLbl = jumpWhenTrue ? tgtLbl : fallLbl;
			var falseLbl = jumpWhenTrue ? fallLbl : tgtLbl;
			var refLbl = a.newLabel();
			var slowLbl = addSlow(() -> {
				a.ldrX(Arm64.X0, Arm64.X23, 0);
				a.movImm32(Arm64.X1, slot);
				callRt(RT_H_TRUTH);
				if (jumpWhenTrue) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
				a.b(fallLbl);
			});

			a.ldrb(Arm64.X9, Arm64.X21, slot);
			a.cbzW(Arm64.X9, refLbl);
			// Number: falsy iff 0 or NaN
			a.ldrD(Arm64.D0, Arm64.X20, slot);
			a.fcmpZero(Arm64.D0);
			a.bCond(Arm64.COND_EQ, falseLbl);
			a.bCond(Arm64.COND_VS, falseLbl);
			if (jumpWhenTrue) a.b(tgtLbl) else a.b(fallLbl);

			// Reference: null / undef / JsObject / Bool / String
			a.bind(refLbl);
			a.ldrX(Arm64.X9, Arm64.X19, slot);
			a.cbzX(Arm64.X9, falseLbl); // null
			a.ldrX(Arm64.X10, Arm64.X26, 0); // undef
			a.cmpX(Arm64.X9, Arm64.X10);
			a.bCond(Arm64.COND_EQ, falseLbl);
			a.ldurH(Arm64.X10, Arm64.X9, -8);
			a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X10);
			a.tbnzX(Arm64.X11, 0, trueLbl); // JsObject -> always truthy
			var checkStrLbl = a.newLabel();
			a.tbzX(Arm64.X11, 6, checkStrLbl); // TF_BOXBOOL
			a.ldrW(Arm64.X10, Arm64.X9, 0);
			a.cbzW(Arm64.X10, falseLbl);
			if (jumpWhenTrue) a.b(tgtLbl) else a.b(fallLbl);
			a.bind(checkStrLbl);
			a.tbzX(Arm64.X11, 3, slowLbl); // TF_STR
			a.ldrW(Arm64.X10, Arm64.X9, 0); // String.length
			a.cbzW(Arm64.X10, falseLbl);
			if (jumpWhenTrue) a.b(tgtLbl);
			a.bind(fallLbl);
		}

		// Emit comparison + branch on slots `sa` and `sb` (numeric fast path + strict_eq/neq ref fast path!)
		function emitCmpBranch(sa:Int, sb:Int, kind:Int, jt:Bool, tgtLbl:Int, curPc:Int):Void {
			var fallLbl = a.newLabel();
			var slowLbl = addSlow(() -> {
				a.ldrX(Arm64.X0, Arm64.X23, 0);
				a.movImm32(Arm64.X1, kind);
				a.movImm32(Arm64.X2, sa);
				a.movImm32(Arm64.X3, sb);
				a.movImm32(Arm64.X4, curPc);
				callRt(RT_H_CMP);
				if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
				a.b(fallLbl);
			});

			a.ldrb(Arm64.X9, Arm64.X21, sa);
			a.ldrb(Arm64.X10, Arm64.X21, sb);
			if (kind == 4 || kind == 5) {
				// strict_eq (4) / strict_neq (5): fast path for BOTH nums AND refs (null/undef/obj/bool)!
				var notBothNum = a.newLabel();
				a.andW(Arm64.X11, Arm64.X9, Arm64.X10);
				a.cbzW(Arm64.X11, notBothNum);
				a.ldrD(Arm64.D0, Arm64.X20, sa);
				a.ldrD(Arm64.D1, Arm64.X20, sb);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(cmpCond(kind, jt), tgtLbl);
				a.b(fallLbl);

				a.bind(notBothNum);
				var isEq = (kind == 4);
				var eqLbl = (isEq == jt) ? tgtLbl : fallLbl;
				var neLbl = (isEq == jt) ? fallLbl : tgtLbl;
				// If tags differ -> definitely not strictly equal!
				a.cmpW(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_NE, neLbl);
				// Both tags are 0 (refs): compare pointers
				a.ldrX(Arm64.X9, Arm64.X19, sa);
				a.ldrX(Arm64.X10, Arm64.X19, sb);
				a.cmpX(Arm64.X9, Arm64.X10);
				a.bCond(Arm64.COND_EQ, eqLbl);
				// Pointers differ: if either is null -> definitely not equal!
				a.cbzX(Arm64.X9, neLbl);
				a.cbzX(Arm64.X10, neLbl);
				// If X9 is JsObject or Bool -> identity equality -> definitely not equal!
				a.ldurH(Arm64.X11, Arm64.X9, -8);
				a.ldrbIdx(Arm64.X11, Arm64.X25, Arm64.X11);
				a.tbnzX(Arm64.X11, 0, neLbl); // TF_JSOBJ
				a.tbnzX(Arm64.X11, 6, neLbl); // TF_BOXBOOL
				// If X9 is undef -> identity equality -> definitely not equal!
				a.ldrX(Arm64.X12, Arm64.X26, 0);
				a.cmpX(Arm64.X9, Arm64.X12);
				a.bCond(Arm64.COND_EQ, neLbl);
				// Otherwise (String / BigInt): fall back to slow helper
				a.b(slowLbl);
			} else {
				a.andW(Arm64.X11, Arm64.X9, Arm64.X10);
				a.cbzW(Arm64.X11, slowLbl);
				a.ldrD(Arm64.D0, Arm64.X20, sa);
				a.ldrD(Arm64.D1, Arm64.X20, sb);
				a.fcmp(Arm64.D0, Arm64.D1);
				a.bCond(cmpCond(kind, jt), tgtLbl);
			}
			a.bind(fallLbl);
		}

		// ---- Main Bytecode Emission ----
		var pc = 0;
		while (pc < len) {
			var sp = spAt[pc];
			if (sp < 0) {
				pc += 1 + Op.SIZE[code[pc]];
				continue;
			}
			var lbl = labelAt[pc];
			if (lbl >= 0) a.bind(lbl);

			var op = code[pc++];

			// Fused comparison + branch when not jumped into the middle
			var cmpKind = switch op {
				case Op.lt: 0;
				case Op.lte: 1;
				case Op.gt: 2;
				case Op.gte: 3;
				case Op.strict_eq: 4;
				case Op.strict_neq: 5;
				case Op.eq: 6;
				case Op.neq: 7;
				case _: -1;
			};
			if (cmpKind >= 0 && pc < len && labelAt[pc] < 0 && (code[pc] == Op.if_false || code[pc] == Op.if_true)) {
				var brOp = code[pc++];
				var target = code[pc++];
				emitCmpBranch(lc + sp - 2, lc + sp - 1, cmpKind, brOp == Op.if_true, labelAt[target], pc);
				continue;
			}

			// Fused is_undefined / is_null / is_undefined_or_null + if_false / if_true
			if ((op == Op.is_undefined || op == Op.is_null || op == Op.is_undefined_or_null) && pc < len && labelAt[pc] < 0 && (code[pc] == Op.if_false || code[pc] == Op.if_true)) {
				var brOp = code[pc++];
				var target = code[pc++];
				var tgtLbl = labelAt[target];
				var fallLbl = a.newLabel();
				var jt = brOp == Op.if_true;
				var matchLbl = jt ? tgtLbl : fallLbl;
				var noMatchLbl = jt ? fallLbl : tgtLbl;
				var s = lc + sp - 1;
				a.ldrb(Arm64.X9, Arm64.X21, s);
				a.cbnzW(Arm64.X9, noMatchLbl);
				a.ldrX(Arm64.X9, Arm64.X19, s);
				if (op == Op.is_null) {
					a.cbzX(Arm64.X9, matchLbl);
					if (!jt) a.b(tgtLbl);
				} else if (op == Op.is_undefined) {
					a.ldrX(Arm64.X10, Arm64.X26, 0);
					a.cmpX(Arm64.X9, Arm64.X10);
					a.bCond(jt ? Arm64.COND_EQ : Arm64.COND_NE, tgtLbl);
				} else {
					a.cbzX(Arm64.X9, matchLbl);
					a.ldrX(Arm64.X10, Arm64.X26, 0);
					a.cmpX(Arm64.X9, Arm64.X10);
					a.bCond(jt ? Arm64.COND_EQ : Arm64.COND_NE, tgtLbl);
				}
				a.bind(fallLbl);
				continue;
			}

			// Fused lnot + if_false / if_true
			if (op == Op.lnot && pc < len && labelAt[pc] < 0 && (code[pc] == Op.if_false || code[pc] == Op.if_true)) {
				var brOp = code[pc++];
				var target = code[pc++];
				emitTruthBranch(lc + sp - 1, brOp == Op.if_false, labelAt[target]);
				continue;
			}

			switch op {
				case Op.nop | Op.line_num:
					pc += Op.SIZE[op];

				case Op.push_num:
					var ci = code[pc++];
					var dst = lc + sp;
					if (ci <= 4095) a.ldrD(Arm64.D0, Arm64.X22, ci) else {
						a.movImm32(Arm64.X9, ci);
						a.ldrDIdx(Arm64.D0, Arm64.X22, Arm64.X9);
					}
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);

				case Op.push_const:
					var ci = code[pc++];
					var dst = lc + sp;
					a.ldrX(Arm64.X9, Arm64.X23, 1); // b.consts
					if (ci <= 4095) a.ldrX(Arm64.X9, Arm64.X9, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrXIdx(Arm64.X9, Arm64.X9, Arm64.X10);
					}
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.undefined:
					var dst = lc + sp;
					a.ldrX(Arm64.X9, Arm64.X26, 0);
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.null_:
					var dst = lc + sp;
					a.strX(Arm64.XZR, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.push_false:
					var dst = lc + sp;
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_FALSE);
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.push_true:
					var dst = lc + sp;
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_TRUE);
					a.strX(Arm64.X9, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);

				case Op.push_this:
					var dst = lc + sp;
					a.ldrX(Arm64.X9, Arm64.X23, 3); // f.self
					emitStoreDynConst(Arm64.X9, dst);

				case Op.get_loc:
					var slot = code[pc++];
					emitCopySlot(lc + sp, slot);

				case Op.get_loc_check:
					var slot = code[pc++];
					var dst = lc + sp;
					var curPc = pc;
					var tdzLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.get_loc_check);
						a.movImm32(Arm64.X2, slot);
						a.movzX(Arm64.X3, 0);
						a.movImm32(Arm64.X4, dst);
						a.movImm32(Arm64.X5, curPc);
						callRt(RT_H_MISC);
						a.b(epilogueThrow);
					});
					var refLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, refLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(refLbl);
					a.ldrX(Arm64.X10, Arm64.X19, slot);
					a.ldrX(Arm64.X11, Arm64.X26, 1); // UNINIT
					a.cmpX(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_EQ, tdzLbl);
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_loc | Op.put_loc_check_init:
					var slot = code[pc++];
					emitCopySlot(slot, lc + sp - 1);

				case Op.put_loc_check:
					var slot = code[pc++];
					var curPc = pc;
					var tdzLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.get_loc_check);
						a.movImm32(Arm64.X2, slot);
						a.movzX(Arm64.X3, 0);
						a.movImm32(Arm64.X4, lc + sp - 1);
						a.movImm32(Arm64.X5, curPc);
						callRt(RT_H_MISC);
						a.b(epilogueThrow);
					});
					var okLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbnzW(Arm64.X9, okLbl);
					a.ldrX(Arm64.X10, Arm64.X19, slot);
					a.ldrX(Arm64.X11, Arm64.X26, 1);
					a.cmpX(Arm64.X10, Arm64.X11);
					a.bCond(Arm64.COND_EQ, tdzLbl);
					a.bind(okLbl);
					emitCopySlot(slot, lc + sp - 1);

				case Op.set_loc:
					var slot = code[pc++];
					emitCopySlot(slot, lc + sp - 1);

				case Op.set_loc_uninitialized:
					var slot = code[pc++];
					a.ldrX(Arm64.X9, Arm64.X26, 1); // UNINIT
					a.strX(Arm64.X9, Arm64.X19, slot);
					a.strb(Arm64.XZR, Arm64.X21, slot);

				case Op.get_var_ref | Op.get_var_ref_check:
					var ri = code[pc++];
					var dst = lc + sp;
					var curPc = pc;
					var tdzLbl = op == Op.get_var_ref_check ? addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.get_var_ref_check);
						a.movImm32(Arm64.X2, ri);
						a.movImm32(Arm64.X3, dst);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_VAR_OP);
						a.b(epilogueThrow);
					}) : -1;
					var isObjLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrX(Arm64.X9, Arm64.X23, 2); // c.refs
					a.ldrX(Arm64.X9, Arm64.X9, ri);
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, isObjLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X10, 1);
					a.strb(Arm64.X10, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(isObjLbl);
					a.ldrXByte(Arm64.X10, Arm64.X9, offRefV);
					if (op == Op.get_var_ref_check) {
						a.ldrX(Arm64.X11, Arm64.X26, 1);
						a.cmpX(Arm64.X10, Arm64.X11);
						a.bCond(Arm64.COND_EQ, tdzLbl);
					}
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_var_ref | Op.put_var_ref_check_init | Op.put_var_ref_check | Op.set_var_ref:
					var ri = code[pc++];
					var src = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, ri);
						a.movImm32(Arm64.X3, src);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_VAR_OP);
						checkThrow();
						a.b(contLbl);
					});
					// Inline fast path for numeric store to Ref (no write barrier!)
					a.ldrb(Arm64.X9, Arm64.X21, src);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrX(Arm64.X10, Arm64.X23, 2); // c.refs
					a.ldrX(Arm64.X10, Arm64.X10, ri);
					if (op == Op.put_var_ref_check) {
						var okLbl = a.newLabel();
						a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
						a.cbnzW(Arm64.X11, okLbl);
						a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
						a.ldrX(Arm64.X12, Arm64.X26, 1);
						a.cmpX(Arm64.X11, Arm64.X12);
						a.bCond(Arm64.COND_EQ, slowLbl);
						a.bind(okLbl);
					}
					a.ldrD(Arm64.D0, Arm64.X20, src);
					a.strDByte(Arm64.D0, Arm64.X10, offRefN);
					a.movzX(Arm64.X11, 1);
					a.strb(Arm64.X11, Arm64.X10, offRefIsNum);
					a.bind(contLbl);

				case Op.inc_var_ref:
					var ri = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.inc_var_ref);
						a.movImm32(Arm64.X2, ri);
						a.movImm32(Arm64.X3, lc + sp);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_VAR_OP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrX(Arm64.X9, Arm64.X23, 2);
					a.ldrX(Arm64.X9, Arm64.X9, ri);
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, slowLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.fmovOne(Arm64.D1);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strDByte(Arm64.D0, Arm64.X9, offRefN);
					a.bind(contLbl);

				case Op.get_cell | Op.get_cell_check:
					var loc = code[pc++];
					var dst = lc + sp;
					var curPc = pc;
					var tdzLbl = op == Op.get_cell_check ? addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.get_cell_check);
						a.movImm32(Arm64.X2, loc);
						a.movImm32(Arm64.X3, dst);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_VAR_OP);
						a.b(epilogueThrow);
					}) : -1;
					var isObjLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrX(Arm64.X9, Arm64.X19, loc); // Ref*
					a.ldrb(Arm64.X10, Arm64.X9, offRefIsNum);
					a.cbzW(Arm64.X10, isObjLbl);
					a.ldrDByte(Arm64.D0, Arm64.X9, offRefN);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X10, 1);
					a.strb(Arm64.X10, Arm64.X21, dst);
					a.b(doneLbl);
					a.bind(isObjLbl);
					a.ldrXByte(Arm64.X10, Arm64.X9, offRefV);
					if (op == Op.get_cell_check) {
						a.ldrX(Arm64.X11, Arm64.X26, 1);
						a.cmpX(Arm64.X10, Arm64.X11);
						a.bCond(Arm64.COND_EQ, tdzLbl);
					}
					a.strX(Arm64.X10, Arm64.X19, dst);
					a.strb(Arm64.XZR, Arm64.X21, dst);
					a.bind(doneLbl);

				case Op.put_cell | Op.put_cell_check_init | Op.put_cell_check | Op.set_cell:
					var loc = code[pc++];
					var src = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, loc);
						a.movImm32(Arm64.X3, src);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_VAR_OP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, src);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrX(Arm64.X10, Arm64.X19, loc);
					if (op == Op.put_cell_check) {
						var okLbl = a.newLabel();
						a.ldrb(Arm64.X11, Arm64.X10, offRefIsNum);
						a.cbnzW(Arm64.X11, okLbl);
						a.ldrXByte(Arm64.X11, Arm64.X10, offRefV);
						a.ldrX(Arm64.X12, Arm64.X26, 1);
						a.cmpX(Arm64.X11, Arm64.X12);
						a.bCond(Arm64.COND_EQ, slowLbl);
						a.bind(okLbl);
					}
					a.ldrD(Arm64.D0, Arm64.X20, src);
					a.strDByte(Arm64.D0, Arm64.X10, offRefN);
					a.movzX(Arm64.X11, 1);
					a.strb(Arm64.X11, Arm64.X10, offRefIsNum);
					a.bind(contLbl);

				case Op.get_var | Op.get_var_undef:
					var ci = code[pc++];
					a.movImm32(Arm64.X0, op);
					a.movImm32(Arm64.X1, ci);
					a.movImm32(Arm64.X2, lc + sp);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_STUB_GET_VAR);

				case Op.delete_var:
					var ci = code[pc++];
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, op);
					a.movImm32(Arm64.X2, ci);
					a.movImm32(Arm64.X3, lc + sp);
					a.movImm32(Arm64.X4, pc);
					callRt(RT_H_VAR_OP);
					checkThrow();

				case Op.put_var | Op.put_var_init:
					var ci = code[pc++];
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, op);
					a.movImm32(Arm64.X2, ci);
					a.movImm32(Arm64.X3, lc + sp - 1);
					a.movImm32(Arm64.X4, pc);
					callRt(RT_H_VAR_OP);
					checkThrow();

				case Op.inc_loc | Op.dec_loc:
					var slot = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movzX(Arm64.X1, op == Op.inc_loc ? 0 : 1);
						a.movImm32(Arm64.X2, slot);
						a.movzX(Arm64.X3, 0);
						a.movzX(Arm64.X4, 0);
						a.movImm32(Arm64.X5, curPc);
						callRt(RT_H_LOC_SLOW);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					a.fmovOne(Arm64.D1);
					if (op == Op.inc_loc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, slot);
					a.bind(contLbl);

				case Op.add_loc_loc:
					var dst = code[pc++], src = code[pc++];
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movzX(Arm64.X1, 2);
						a.movImm32(Arm64.X2, dst);
						a.movImm32(Arm64.X3, src);
						a.movzX(Arm64.X4, 0);
						a.movImm32(Arm64.X5, curPc);
						callRt(RT_H_LOC_SLOW);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, dst);
					a.ldrb(Arm64.X10, Arm64.X21, src);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, dst);
					a.ldrD(Arm64.D1, Arm64.X20, src);
					a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.bind(contLbl);

				case Op.get_loc_add_num | Op.get_loc_sub_num:
					var slot = code[pc++], ci = code[pc++];
					var dst = lc + sp;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movzX(Arm64.X1, op == Op.get_loc_add_num ? 3 : 4);
						a.movImm32(Arm64.X2, slot);
						a.movImm32(Arm64.X3, ci);
						a.movImm32(Arm64.X4, dst);
						a.movImm32(Arm64.X5, curPc);
						callRt(RT_H_LOC_SLOW);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X10);
					}
					if (op == Op.get_loc_add_num) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.get_field:
					var ci = code[pc++];
					emitGetField(lc + sp - 1, ci, lc + sp - 1, pc);

				case Op.get_field2:
					var ci = code[pc++];
					emitGetField(lc + sp - 1, ci, lc + sp, pc, true);

				case Op.get_loc_field:
					var loc = code[pc++], ci = code[pc++];
					emitGetField(loc, ci, lc + sp, pc);

				case Op.get_this_field:
					var ci = code[pc++];
					emitGetField(-1, ci, lc + sp, pc);

				case Op.put_field:
					var ci = code[pc++];
					a.movImm32(Arm64.X0, lc + sp - 2);
					a.movImm32(Arm64.X1, lc + sp - 1);
					a.movImm32(Arm64.X2, ci);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_STUB_PUT_FIELD);
					checkThrow();

				case Op.get_length | Op.get_loc_length:
					var objSlot = op == Op.get_loc_length ? code[pc++] : lc + sp - 1;
					var ci = code[pc++];
					var dst = op == Op.get_loc_length ? lc + sp : lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, objSlot);
						a.movImm32(Arm64.X2, ci);
						a.movImm32(Arm64.X3, dst);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_GET_LENGTH);
						checkThrow();
						a.b(contLbl);
					});
					var checkStrLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, objSlot);
					a.cbnzW(Arm64.X9, slowLbl);
					a.ldrX(Arm64.X9, Arm64.X19, objSlot);
					a.cbzX(Arm64.X9, slowLbl);
					a.ldurH(Arm64.X10, Arm64.X9, -8);
					a.ldrbIdx(Arm64.X10, Arm64.X25, Arm64.X10);
					a.tbzX(Arm64.X10, 1, checkStrLbl); // TF_JSARR
					a.ldrDByte(Arm64.D0, Arm64.X9, offArrLen);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.b(contLbl);
					a.bind(checkStrLbl);
					a.tbzX(Arm64.X10, 3, slowLbl); // TF_STR
					a.ldrW(Arm64.X9, Arm64.X9, 0);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.movzX(Arm64.X9, 1);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.get_array_el:
					a.movImm32(Arm64.X0, lc + sp - 2);
					a.movImm32(Arm64.X1, lc + sp - 1);
					a.movImm32(Arm64.X2, lc + sp - 2);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_STUB_GET_ARRAY_EL);
					checkThrow();

				case Op.get_loc_array_el:
					var al = code[pc++], il = code[pc++];
					a.movImm32(Arm64.X0, al);
					a.movImm32(Arm64.X1, il);
					a.movImm32(Arm64.X2, lc + sp);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_STUB_GET_ARRAY_EL);
					checkThrow();

				case Op.put_array_el:
					a.movImm32(Arm64.X0, lc + sp - 3);
					a.movImm32(Arm64.X1, lc + sp - 2);
					a.movImm32(Arm64.X2, lc + sp - 1);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_STUB_PUT_ARRAY_EL);
					checkThrow();

				case Op.call:
					var argc = code[pc++];
					a.movImm32(Arm64.X0, argc);
					a.movImm32(Arm64.X1, lc + sp - argc);
					a.movImm32(Arm64.X2, pc);
					callRt(RT_STUB_CALL);
					checkThrow();

				case Op.call_method:
					var argc = code[pc++];
					a.movImm32(Arm64.X0, argc);
					a.movImm32(Arm64.X1, lc + sp - argc);
					a.movImm32(Arm64.X2, pc);
					callRt(RT_STUB_CALL_METHOD);
					checkThrow();

				case Op.call_constructor:
					var argc = code[pc++];
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, argc);
					a.movImm32(Arm64.X2, lc + sp - argc);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_H_CALL_CTOR);
					checkThrow();

				case Op.add | Op.sub | Op.mul | Op.div:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, sa);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_BINOP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, sa);
					a.ldrb(Arm64.X10, Arm64.X21, sb);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, sa);
					a.ldrD(Arm64.D1, Arm64.X20, sb);
					switch op {
						case Op.add: a.fadd(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.sub: a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						case Op.mul: a.fmul(Arm64.D0, Arm64.D0, Arm64.D1);
						case _: a.fdiv(Arm64.D0, Arm64.D0, Arm64.D1);
					}
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.and | Op.or | Op.xor | Op.shl | Op.sar | Op.shr:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, sa);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_BINOP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, sa);
					a.ldrb(Arm64.X10, Arm64.X21, sb);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, sa);
					a.ldrD(Arm64.D1, Arm64.X20, sb);
					// Exact JS ToInt32 for all finite doubles in [-2^52, 2^52-1] + NaN (handles Uint32 >= 2^31!)
					a.fcvtzsX(Arm64.X9, Arm64.D0);
					a.asrXImm(Arm64.X11, Arm64.X9, 52);
					a.addXImm(Arm64.X11, Arm64.X11, 1);
					a.cmpXImm(Arm64.X11, 1);
					a.bCond(Arm64.COND_HI, slowLbl);
					a.fcvtzsX(Arm64.X10, Arm64.D1);
					a.asrXImm(Arm64.X11, Arm64.X10, 52);
					a.addXImm(Arm64.X11, Arm64.X11, 1);
					a.cmpXImm(Arm64.X11, 1);
					a.bCond(Arm64.COND_HI, slowLbl);
					switch op {
						case Op.and: a.andW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.or: a.orrW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.xor: a.eorW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.shl: a.lslvW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case Op.sar: a.asrvW(Arm64.X9, Arm64.X9, Arm64.X10); a.scvtfW(Arm64.D0, Arm64.X9);
						case _: a.lsrvW(Arm64.X9, Arm64.X9, Arm64.X10); a.ucvtfW(Arm64.D0, Arm64.X9);
					}
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.lt | Op.lte | Op.gt | Op.gte | Op.eq | Op.neq | Op.strict_eq | Op.strict_neq:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var trueLbl = a.newLabel();
					var falseLbl = a.newLabel();
					var doneLbl = a.newLabel();
					emitCmpBranch(sa, sb, cmpKind, true, trueLbl, pc);
					a.bind(falseLbl);
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_FALSE);
					a.strX(Arm64.X9, Arm64.X19, sa);
					a.strb(Arm64.XZR, Arm64.X21, sa);
					a.b(doneLbl);
					a.bind(trueLbl);
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_TRUE);
					a.strX(Arm64.X9, Arm64.X19, sa);
					a.strb(Arm64.XZR, Arm64.X21, sa);
					a.bind(doneLbl);

				case Op.mod:
					var sa = lc + sp - 2, sb = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.mod);
						a.movImm32(Arm64.X2, sa);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_BINOP);
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, sa);
					a.ldrb(Arm64.X10, Arm64.X21, sb);
					a.andW(Arm64.X9, Arm64.X9, Arm64.X10);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, sa);
					a.ldrD(Arm64.D1, Arm64.X20, sb);
					// Exact fast path for non-negative int32 operands: a >= 0, b > 0 -> a - trunc(a / b) * b
					a.fcvtzsW(Arm64.X9, Arm64.D0);
					a.cmpWImm(Arm64.X9, 0);
					a.bCond(Arm64.COND_LT, slowLbl);
					a.scvtfW(Arm64.D2, Arm64.X9);
					a.fcmp(Arm64.D0, Arm64.D2);
					a.bCond(Arm64.COND_NE, slowLbl);
					a.fcvtzsW(Arm64.X10, Arm64.D1);
					a.cmpWImm(Arm64.X10, 0);
					a.bCond(Arm64.COND_LE, slowLbl);
					a.scvtfW(Arm64.D2, Arm64.X10);
					a.fcmp(Arm64.D1, Arm64.D2);
					a.bCond(Arm64.COND_NE, slowLbl);
					// Also reject -0.0 (bit 63 set)
					a.fmovXFromD(Arm64.X11, Arm64.D0);
					a.tbnzX(Arm64.X11, 63, slowLbl);
					a.fdiv(Arm64.D2, Arm64.D0, Arm64.D1);
					a.frintz(Arm64.D2, Arm64.D2);
					a.fmsub(Arm64.D0, Arm64.D2, Arm64.D1, Arm64.D0);
					a.strD(Arm64.D0, Arm64.X20, sa);
					a.bind(contLbl);

				case Op.pow | Op.instanceof_ | Op.in_ | Op.delete_:
					var sa = lc + sp - 2;
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, op);
					a.movImm32(Arm64.X2, sa);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_H_BINOP);
					checkThrow();

				case Op.neg | Op.inc | Op.dec | Op.plus:
					var s = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, s);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_UNOP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					if (op != Op.plus) {
						a.ldrD(Arm64.D0, Arm64.X20, s);
						if (op == Op.neg) a.fneg(Arm64.D0, Arm64.D0) else {
							a.fmovOne(Arm64.D1);
							if (op == Op.inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
						}
						a.strD(Arm64.D0, Arm64.X20, s);
					}
					a.bind(contLbl);

				case Op.post_inc | Op.post_dec:
					var s = lc + sp - 1, dst = lc + sp;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, op);
						a.movImm32(Arm64.X2, s);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_UNOP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, s);
					a.fmovOne(Arm64.D1);
					if (op == Op.post_inc) a.fadd(Arm64.D0, Arm64.D0, Arm64.D1) else a.fsub(Arm64.D0, Arm64.D0, Arm64.D1);
					a.strD(Arm64.D0, Arm64.X20, dst);
					a.strb(Arm64.X9, Arm64.X21, dst);
					a.bind(contLbl);

				case Op.not:
					var s = lc + sp - 1;
					var curPc = pc;
					var contLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, Op.not);
						a.movImm32(Arm64.X2, s);
						a.movImm32(Arm64.X3, curPc);
						callRt(RT_H_UNOP);
						checkThrow();
						a.b(contLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, s);
					a.fcvtzsX(Arm64.X9, Arm64.D0);
					a.asrXImm(Arm64.X11, Arm64.X9, 52);
					a.addXImm(Arm64.X11, Arm64.X11, 1);
					a.cmpXImm(Arm64.X11, 1);
					a.bCond(Arm64.COND_HI, slowLbl);
					a.mvnW(Arm64.X9, Arm64.X9);
					a.scvtfW(Arm64.D0, Arm64.X9);
					a.strD(Arm64.D0, Arm64.X20, s);
					a.bind(contLbl);

				case Op.is_undefined | Op.is_null | Op.is_undefined_or_null:
					var s = lc + sp - 1;
					var trueLbl = a.newLabel();
					var falseLbl = a.newLabel();
					var doneLbl = a.newLabel();
					a.ldrb(Arm64.X9, Arm64.X21, s);
					a.cbnzW(Arm64.X9, falseLbl);
					a.ldrX(Arm64.X9, Arm64.X19, s);
					if (op == Op.is_null) {
						a.cbzX(Arm64.X9, trueLbl);
					} else if (op == Op.is_undefined) {
						a.ldrX(Arm64.X10, Arm64.X26, 0);
						a.cmpX(Arm64.X9, Arm64.X10);
						a.bCond(Arm64.COND_EQ, trueLbl);
					} else {
						a.cbzX(Arm64.X9, trueLbl);
						a.ldrX(Arm64.X10, Arm64.X26, 0);
						a.cmpX(Arm64.X9, Arm64.X10);
						a.bCond(Arm64.COND_EQ, trueLbl);
					}
					a.bind(falseLbl);
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_FALSE);
					a.strX(Arm64.X9, Arm64.X19, s);
					a.strb(Arm64.XZR, Arm64.X21, s);
					a.b(doneLbl);
					a.bind(trueLbl);
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_TRUE);
					a.strX(Arm64.X9, Arm64.X19, s);
					a.strb(Arm64.XZR, Arm64.X21, s);
					a.bind(doneLbl);

				case Op.lnot:
					var s = lc + sp - 1;
					var trueLbl = a.newLabel();
					var doneLbl = a.newLabel();
					emitTruthBranch(s, false, trueLbl); // falsy -> !x is true!
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_FALSE);
					a.strX(Arm64.X9, Arm64.X19, s);
					a.strb(Arm64.XZR, Arm64.X21, s);
					a.b(doneLbl);
					a.bind(trueLbl);
					a.ldrX(Arm64.X9, Arm64.X24, RT_BOOL_TRUE);
					a.strX(Arm64.X9, Arm64.X19, s);
					a.strb(Arm64.XZR, Arm64.X21, s);
					a.bind(doneLbl);

				case Op.typeof_ | Op.to_string | Op.to_object | Op.to_propkey:
					var s = lc + sp - 1;
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, op);
					a.movImm32(Arm64.X2, s);
					a.movImm32(Arm64.X3, pc);
					callRt(RT_H_UNOP);
					checkThrow();

				case Op.cmp_jump:
					var kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					emitCmpBranch(lc + sp - 2, lc + sp - 1, kind, jt, labelAt[target], pc);

				case Op.cmp_loc_num_jump:
					var slot = code[pc++], ci = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					var tgtLbl = labelAt[target];
					var curPc = pc;
					var fallLbl = a.newLabel();
					var slowLbl = addSlow(() -> {
						a.ldrX(Arm64.X0, Arm64.X23, 0);
						a.movImm32(Arm64.X1, slot);
						a.movImm32(Arm64.X2, ci);
						a.movImm32(Arm64.X3, kind);
						a.movImm32(Arm64.X4, curPc);
						callRt(RT_H_CMP_LOC_NUM);
						if (jt) a.cbnzW(Arm64.X0, tgtLbl) else a.cbzW(Arm64.X0, tgtLbl);
						a.b(fallLbl);
					});
					a.ldrb(Arm64.X9, Arm64.X21, slot);
					a.cbzW(Arm64.X9, slowLbl);
					a.ldrD(Arm64.D0, Arm64.X20, slot);
					if (ci <= 4095) a.ldrD(Arm64.D1, Arm64.X22, ci) else {
						a.movImm32(Arm64.X10, ci);
						a.ldrDIdx(Arm64.D1, Arm64.X22, Arm64.X10);
					}
					a.fcmp(Arm64.D0, Arm64.D1);
					a.bCond(cmpCond(kind, jt), tgtLbl);
					a.bind(fallLbl);

				case Op.cmp_loc_loc_jump:
					var la = code[pc++], lb = code[pc++], kind = code[pc++], jt = code[pc++] != 0, target = code[pc++];
					emitCmpBranch(la, lb, kind, jt, labelAt[target], pc);

				case Op.if_false:
					var target = code[pc++];
					emitTruthBranch(lc + sp - 1, false, labelAt[target]);

				case Op.if_true:
					var target = code[pc++];
					emitTruthBranch(lc + sp - 1, true, labelAt[target]);

				case Op.goto_:
					var target = code[pc++];
					a.b(labelAt[target]);

				case Op.drop:
					// Static sp! Zero instructions!

				case Op.dup:
					emitCopySlot(lc + sp, lc + sp - 1);

				case Op.dup1:
					emitCopySlot(lc + sp, lc + sp - 1);
					emitCopySlot(lc + sp - 1, lc + sp - 2);

				case Op.dup2:
					emitCopySlot(lc + sp, lc + sp - 2);
					emitCopySlot(lc + sp + 1, lc + sp - 1);

				case Op.nip:
					emitCopySlot(lc + sp - 2, lc + sp - 1);

				case Op.nip1:
					emitCopySlot(lc + sp - 3, lc + sp - 2);
					emitCopySlot(lc + sp - 2, lc + sp - 1);

				case Op.swap:
					var s0 = lc + sp - 2, s1 = lc + sp - 1;
					// Copy both tags, nums, and refs in place (no branches needed! Only touches valid refs/nums)
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.strb(Arm64.X10, Arm64.X21, s0);
					a.strb(Arm64.X9, Arm64.X21, s1);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.strD(Arm64.D1, Arm64.X20, s0);
					a.strD(Arm64.D0, Arm64.X20, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s0);
					a.ldrX(Arm64.X12, Arm64.X19, s1);
					a.strX(Arm64.X12, Arm64.X19, s0);
					a.strX(Arm64.X11, Arm64.X19, s1);

				case Op.rot3l:
					var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.ldrb(Arm64.X11, Arm64.X21, s2);
					a.strb(Arm64.X10, Arm64.X21, s0);
					a.strb(Arm64.X11, Arm64.X21, s1);
					a.strb(Arm64.X9, Arm64.X21, s2);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.ldrD(Arm64.D2, Arm64.X20, s2);
					a.strD(Arm64.D1, Arm64.X20, s0);
					a.strD(Arm64.D2, Arm64.X20, s1);
					a.strD(Arm64.D0, Arm64.X20, s2);
					a.ldrX(Arm64.X9, Arm64.X19, s0);
					a.ldrX(Arm64.X10, Arm64.X19, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s2);
					a.strX(Arm64.X10, Arm64.X19, s0);
					a.strX(Arm64.X11, Arm64.X19, s1);
					a.strX(Arm64.X9, Arm64.X19, s2);

				case Op.rot3r:
					var s0 = lc + sp - 3, s1 = lc + sp - 2, s2 = lc + sp - 1;
					a.ldrb(Arm64.X9, Arm64.X21, s0);
					a.ldrb(Arm64.X10, Arm64.X21, s1);
					a.ldrb(Arm64.X11, Arm64.X21, s2);
					a.strb(Arm64.X11, Arm64.X21, s0);
					a.strb(Arm64.X9, Arm64.X21, s1);
					a.strb(Arm64.X10, Arm64.X21, s2);
					a.ldrD(Arm64.D0, Arm64.X20, s0);
					a.ldrD(Arm64.D1, Arm64.X20, s1);
					a.ldrD(Arm64.D2, Arm64.X20, s2);
					a.strD(Arm64.D2, Arm64.X20, s0);
					a.strD(Arm64.D0, Arm64.X20, s1);
					a.strD(Arm64.D1, Arm64.X20, s2);
					a.ldrX(Arm64.X9, Arm64.X19, s0);
					a.ldrX(Arm64.X10, Arm64.X19, s1);
					a.ldrX(Arm64.X11, Arm64.X19, s2);
					a.strX(Arm64.X11, Arm64.X19, s0);
					a.strX(Arm64.X9, Arm64.X19, s1);
					a.strX(Arm64.X10, Arm64.X19, s2);

				case Op.return_:
					var retSlot = lc + sp - 1;
					a.movImm32(Arm64.X0, retSlot << 2);
					a.b(epilogue);

				case Op.return_undef:
					a.b(epilogueUndef);

				case Op.throw_:
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, Op.throw_);
					a.movzX(Arm64.X2, 0);
					a.movzX(Arm64.X3, 0);
					a.movImm32(Arm64.X4, lc + sp - 1);
					a.movImm32(Arm64.X5, pc);
					callRt(RT_H_MISC);
					a.b(epilogueThrow);

				case Op.throw_error:
					var ci = code[pc++], kind = code[pc++];
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, Op.throw_error);
					a.movImm32(Arm64.X2, ci);
					a.movImm32(Arm64.X3, kind);
					a.movImm32(Arm64.X4, lc + sp);
					a.movImm32(Arm64.X5, pc);
					callRt(RT_H_MISC);
					a.b(epilogueThrow);

				case Op.object | Op.fclosure | Op.array_from | Op.define_field | Op.define_array_el
					| Op.append | Op.copy_data_properties | Op.set_name | Op.set_name_computed
					| Op.set_proto | Op.define_method | Op.define_method_computed | Op.regexp
					| Op.special_object | Op.rest | Op.apply
					| Op.new_cell | Op.close_loc
					| Op.get_array_el2 | Op.get_array_el3 | Op.put_array_el_loc_num
					| Op.for_in_start | Op.for_in_next
					| Op.perm3 | Op.perm4 | Op.perm5 | Op.insert2 | Op.insert3 | Op.insert4
					| Op.swap2 | Op.rot4l | Op.rot5l | Op.dup3:
					var a0 = 0, a1 = 0, slotArg = lc + sp;
					switch op {
						case Op.fclosure | Op.special_object | Op.rest | Op.new_cell | Op.close_loc | Op.set_name | Op.copy_data_properties:
							a0 = code[pc++];
						case Op.define_method_computed:
							a0 = code[pc++];
							slotArg = lc + sp - 2;
						case Op.array_from:
							a0 = code[pc++];
							slotArg = lc + sp - a0;
						case Op.define_field:
							a0 = code[pc++];
							slotArg = lc + sp - 1;
						case Op.define_array_el | Op.append | Op.set_proto | Op.regexp:
							slotArg = lc + sp - 1;
						case Op.apply:
							a0 = code[pc++];
							slotArg = lc + sp - 3;
						case Op.define_method:
							a0 = code[pc++];
							a1 = code[pc++];
							slotArg = lc + sp - 1;
						case Op.put_array_el_loc_num:
							a0 = code[pc++];
							a1 = code[pc++];
							slotArg = code[pc++];
						case _:
					}
					a.ldrX(Arm64.X0, Arm64.X23, 0);
					a.movImm32(Arm64.X1, op);
					a.movImm32(Arm64.X2, a0);
					a.movImm32(Arm64.X3, a1);
					a.movImm32(Arm64.X4, slotArg);
					a.movImm32(Arm64.X5, pc);
					callRt(RT_H_MISC);
					checkThrow();

				case _:
					JitMem.freeOffHeap(constBuf);
					return null;
			}
		}

		// Fallthrough off end of bytecode = return_undef
		a.b(epilogueUndef);

		// ---- Out-of-line slow stubs ----
		for (sf in slowFns) sf();

		// ---- Epilogues ----
		a.bind(epilogueUndef);
		a.movzX(Arm64.X0, 1);
		a.b(epilogue);

		a.bind(epilogueThrow);
		a.movImm32(Arm64.X0, -2);

		a.bind(epilogue);
		a.ldpPost(Arm64.X29, Arm64.X30, 16);
		a.ret();

		// ---- OSR Entry Trampolines (2 instructions per loop header with sp == 0!) ----
		var osrPcs:Array<Int> = null;
		var osrWordOffs:Array<Int> = null;
		for (t in backTargets) {
			if (spAt[t] == 0) {
				var lbl = labelAt[t];
				if (lbl >= 0) {
					if (osrPcs == null) {
						osrPcs = [];
						osrWordOffs = [];
					}
					osrPcs.push(t);
					osrWordOffs.push(a.code.length);
					a.stpPre(Arm64.X29, Arm64.X30, -16);
					a.b(lbl);
				}
			}
		}

		var words = a.finish();
		if (words == null) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		var fastEntry = JitMem.emitWords(words);
		if (fastEntry.isNull()) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		var info = JitMem.allocOffHeap(32);
		if (info.isNull()) {
			JitMem.freeOffHeap(constBuf);
			return null;
		}
		Mem.setPtr(info, 0, fastEntry);
		Mem.setPtr(info, 8, constBuf);
		Mem.setI32(info, 16, b.argCount);
		Mem.setI32(info, 20, lc);
		Mem.setI32(info, 24, lc + b.maxStack);
		Mem.setI32(info, 28, (b.needArgs ? 1 : 0) | ((b.strict || b.isArrow) ? 2 : 0) | (b.isClassConstructor ? 4 : 0));
		var osrAddrs:Array<Ptr> = null;
		if (osrPcs != null) {
			osrAddrs = [for (off in osrWordOffs) fastEntry.add(off << 2)];
		}
		var enterFromHaxe = osrPcs != null || hasCalls || len >= 36;
		compiledCount++;
		return new SlotsCompiled(info, enterFromHaxe, osrPcs, osrAddrs);
	}

	// Execute a SlotsJit-compiled function directly in-place on `f`'s Slots segment.
	// Returns true when handled (result in outIsNum / outNum / outVal); throws on JS exception.
	public static inline function run(f:Frame):Bool {
		var comp:SlotsCompiled = cast f.c.code.jitEntry;
		if (comp == null || !comp.enterFromHaxe) return false;
		return runAt(f, Ptr.nil());
	}

	// Execute a SlotsJit-compiled function unconditionally (used from jitSlotsCall / jitSlotsCallCtor).
	public static inline function runAlways(f:Frame):Bool {
		return runAt(f, Ptr.nil());
	}

	// Execute a SlotsJit-compiled function at `entryPtr` (or fastEntry when entryPtr is null).
	public static function runAt(f:Frame, entryPtr:Ptr):Bool {
		if (!Jit.enabled || !enabled) return false;
		var b = f.c.code;
		var comp:SlotsCompiled = cast b.jitEntry;
		if (comp == null) return false;

		var base = f.base;
		var info = comp.info;
		// Reserve a slab of META_SLAB shadow-stack meta frames (32 bytes each) + 40-byte shared root tail at X26.
		var meta = Mem.tlsGet("rt_sp");
		var sharedMeta = meta.add(META_SLAB * 32);
		var nextMeta = sharedMeta.add(40);
		Mem.tlsSet("rt_sp", nextMeta);
		if (Mem.tlsGet("rt_sp_hw").ult(nextMeta)) Mem.tlsSet("rt_sp_hw", nextMeta);
		Mem.setRef(meta, 0, f);
		Mem.setRef(meta, 8, b.consts);
		Mem.setRef(meta, 16, f.c.refs);
		Mem.setRef(meta, 24, f.self);
		Mem.setRef(sharedMeta, 0, Lib.undef());
		Mem.setRef(sharedMeta, 8, Run.UNINIT);
		Mem.setRef(sharedMeta, 16, Run.currentGlobal());
		Mem.setRef(sharedMeta, 24, Run.jitFrames());
		Mem.setRef(sharedMeta, 32, Run.currentRealm);

		var args = Mem.stack(64);
		Mem.setPtr(args, 0, f.S.ptr(base));
		Mem.setPtr(args, 8, Slots.nums.ptr(base));
		Mem.setPtr(args, 16, Slots.tags.ptr(base));
		Mem.setPtr(args, 24, Mem.getPtr(info, 8)); // numConsts
		Mem.setPtr(args, 32, meta);
		Mem.setPtr(args, 40, rtTable);
		Mem.setPtr(args, 48, sharedMeta); // metaLimit + shared roots [undef, UNINIT, globalObject, frames] (X26)
		Mem.setPtr(args, 56, entryPtr.isNull() ? Mem.getPtr(info, 0) : entryPtr);

		Mem.callRef2(stubEnter, f, args);
		Mem.tlsSet("rt_sp", meta);

		var status = Mem.getI32(args, 0);
		if (status == 1) {
			outIsNum = false;
			outVal = Lib.undef();
			return true;
		}
		if (status == -2) {
			var err:Dynamic = thrownError;
			thrownError = null;
			throw err;
		}
		var retIdx = base + (status >> 2);
		if (Slots.tags[retIdx]) {
			outIsNum = true;
			outNum = Slots.nums[retIdx];
		} else {
			outIsNum = false;
			outVal = f.S[retIdx];
		}
		return true;
	}
}
#else
class SlotsJit {
	public static var enabled = false;
	public static var threshold = 64;
	public static var compiledCount(default, null) = 0;
	public static var outIsNum:Bool = false;
	public static var outNum:Float = 0.0;
	public static var outVal:Dynamic = null;

	public static inline function compile(b:Code):Dynamic return null;
	public static inline function run(f:Frame):Bool return false;
	public static inline function runAlways(f:Frame):Bool return false;
}
#end
