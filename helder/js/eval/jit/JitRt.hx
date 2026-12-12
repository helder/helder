package helder.js.eval.jit;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64" || hxmc.target == "windows-x86_64"))
import haxe.ds.Vector;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Symbols.JsSymbol;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Run;
import helder.js.eval.Slots;
import helder.js.eval.jit.JitMem.JitCall;
import hxmc.I64;
import hxmc.rt.Str;
import hxmc.rt.Types;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.Struct;
import hxmc.unsafe.UInt8;

// What compiled code reads of the runtime, the same on every CPU: where hxmc laid out the fields it reads, the
// headers of what it allocates and where the young space is, the type flags, and the table of the runtime's
// addresses (rtTable). Nothing here makes code.
@:access(helder.js.eval.Run)
@:hxmc.unsafe(gc)
class JitRt {
	public static inline var DOM_INT = 1;
	public static inline var DOM_NODE = 2;
	public static inline var DOM_OWNER_DOC = 3;
	public static inline var DOM_PARENT_EL = 4;
	public static inline var DOM_EL_STR = 5;
	public static inline var DOM_EL_CACHED_STR = 6;

	// typeFlags bitmask
	public static inline var TF_JSOBJ = 1;
	public static inline var TF_JSARR = 2;
	public static inline var TF_JSFN = 4;
	public static inline var TF_STR = 8;
	public static inline var TF_BOXFLOAT = 16;
	public static inline var TF_BOXINT = 32;
	public static inline var TF_BOXBOOL = 64;
	public static inline var TF_TYPED = 128;


	// rtTable indices (X24)
	public static inline var RT_TYPE_FLAGS = 0;
	public static inline var RT_BOOL_FALSE = 1;
	public static inline var RT_BOOL_TRUE = 2;
	public static inline var RT_SMALL_INTS = 3;
	public static inline var RT_SHAPES_EPOCH = 4;
	public static inline var RT_YOUNG_START = 5;
	public static inline var RT_YOUNG_END = 6;
	public static inline var RT_WRITE_BARRIER = 7;
	public static inline var RT_HX_BOX_FLOAT = 8;
	public static inline var RT_RUN_TOP = 9;
	public static inline var RT_RUN_DEPTH = 10;
	public static inline var RT_RUN_HIGH_DEPTH = 11;
	public static inline var RT_RUN_ACTIVE_DEPTH = 12;
	public static inline var RT_RUN_LEX_EPOCH = 13;
	public static inline var RT_SLOTS_END = 14;
	public static inline var RT_STUB_SET_REF_WB = 15;
	public static inline var RT_STUB_GET_FIELD = 16;
	public static inline var RT_STUB_GET_FIELD_MISS = 17;
	public static inline var RT_STUB_PUT_FIELD = 18;
	public static inline var RT_STUB_GET_ARRAY_EL = 19;
	public static inline var RT_STUB_PUT_ARRAY_EL = 20;
	public static inline var RT_STUB_GET_VAR = 21;
	public static inline var RT_STUB_CALL = 22;
	public static inline var RT_STUB_CALL_METHOD = 23;
	public static inline var RT_H_GET_FIELD = 24;
	public static inline var RT_H_PUT_FIELD = 25;
	public static inline var RT_H_GET_ARRAY_EL = 26;
	public static inline var RT_H_PUT_ARRAY_EL = 27;
	public static inline var RT_H_GET_LENGTH = 28;
	public static inline var RT_H_CALL = 29;
	public static inline var RT_H_CALL_METHOD = 30;
	public static inline var RT_H_CALL_CTOR = 31;
	public static inline var RT_H_BINOP = 32;
	public static inline var RT_H_UNOP = 33;
	public static inline var RT_H_CMP = 34;
	public static inline var RT_H_CMP_LOC_NUM = 35;
	public static inline var RT_H_TRUTH = 36;
	public static inline var RT_H_LOC_SLOW = 37;
	public static inline var RT_H_VAR_OP = 38;
	public static inline var RT_H_MISC = 39;
	public static inline var RT_H_EXIT = 40;
	public static inline var RT_STUB_EQ = 41;
	public static inline var RT_STUB_GET_FIELD_PRIM = 42;
	public static inline var RT_H_DEFINE_FIELD = 43;
	public static inline var RT_H_NEW_CELL = 44;
	public static inline var RT_STUB_DEFINE_FIELD = 45;
	public static inline var RT_RUN_CLEAN_ARRAY_EPOCH = 46;
	public static inline var RT_TLS_BASE = 47;
	public static inline var RT_HEAD_REF = 48;
	public static inline var RT_HEAD_OBJECT = 49;
	public static inline var RT_STUB_NEW_CELL = 50;
	public static inline var RT_STUB_OBJECT = 51;
	public static inline var RT_STUB_TRUTH = 52;
	public static inline var RT_STUB_FOR_IN_NEXT = 53;
	public static inline var RT_DOM_INFO = 54;
	public static inline var RT_MIR_LEAF_CTX = 55;
	public static inline var RT_MIR_LEAF_BAILS = 56;
	public static inline var RT_STUB_FRAME = 57;
	public static inline var RT_H_FRAME = 58;
	// (JitStats': calls made in compiled code; counted only where it is on)
	public static inline var RT_STATS = 59;
	public static inline var RT_H_MISC_NF = 60;
	public static inline var RT_STUB_TYPEOF = 61;
	public static inline var RT_STUB_ADD = 62;
	public static inline var RT_STUB_FOR_OF_NEXT = 63;
	public static inline var RT_HEAD_ROPE = 64;
	public static inline var RT_STUB_CLOSURE = 65;
	public static inline var RT_HEAD_FN = 66;
	public static inline var RT_HEAD_CLOSURE = 67;
	public static inline var RT_HEAD_REFS = 68;
	public static inline var RT_STUB_ARRAY = 69;
	public static inline var RT_HEAD_ARRAY = 70;
	public static inline var RT_HEAD_JS_ARRAY = 71;
	public static inline var RT_HEAD_NUMS = 72;
	public static inline var RT_EMPTY_NUMS = 73;
	public static inline var RT_STUB_CALL_CTOR = 74;
	public static inline var RT_H_CALL_CTOR_NF = 75;
	public static inline var RT_H_ENTER_ARGS = 76;
	// (the last bail of a leaf entered directly: its status and its function's info, for dropLeaf's flip)
	public static inline var RT_LEAF_BAIL_ST = 77;
	public static inline var RT_LEAF_BAIL_INFO = 78;
	public static inline var RT_H_MAP = 79;
	// (a MirJit body's: the context its code shares, and the Haxe its bridged ops and its bails go to)
	public static inline var RT_MIR_BODY_CTX = 80;
	public static inline var RT_STUB_MIR_STEP = 81;
	// (MirJit's, where it is built: MirJit.ensureCtx)
	public static inline var RT_H_MIR_BAIL = 82;
	public static inline var RT_H_MIR_STEP = 83;
	public static inline var RT_STUB_BODY_CALL = 84;
	public static inline var RT_STUB_BODY_CALL_METHOD = 85;
	public static inline var RT_COUNT = 86;

	public static var rtTable:Ptr = Ptr.nil();
	public static var typeFlags:Ptr = Ptr.nil();
	public static var domInfo:Ptr = Ptr.nil();
	public static var domNodeFlags:Ptr = Ptr.nil();


	// (where the thread's block, X27, keeps hxmc's young space: rt_young_ptr, and rt_young_limit after it; -1: not found, nothing
	// allocated by compiled code itself. Linux x86-64: below the thread pointer, negative, youngTlsPtr null where not found)
	public static var offYoung = -1;
	public static var youngTlsPtr:Ptr = Ptr.nil();

	public static var tHole = -1;
	public static var tStrRope = -1;
	// (document.all's: an undefined that is not the undefined)
	public static var tUndefined = -1;
	public static var tJsIterator = -1;
	public static var tJsArguments = -1;
	public static var tSymbol = -1;
	// (a rope's words, 0 where its header is not what it is taken to be; whether a string of bytes' is)
	public static var ropeWords = 0;
	public static var flatHeads = false;
	// (a function's and a closure's words, 0 where their headers or a Vector<Ref>'s are not what they are taken to be)
	public static var fnWords = 0;
	public static var closureWords = 0;
	// (a JsArray's words, 0 where its, an Array's or its storages' headers are not what they are taken to be; what
	// stubArray copies, a JsArray of nothing made as array_from makes one)
	public static var jsArrayWords = 0;

	public static var arrayShapeId = 0;
	// (JsObject.PROXY's)
	public static inline var proxyBit = 3;

	// The fields compiled code reads, where hxmc laid them out. (Its nightly of 2026-11-27 gives an Int's or a Bool's place
	// twice as far as it is: asked of an object.)
	public static final smallShift:Int = shift();

	public static function shift():Int {
		var o = new JsObject(null);
		o.bits = 0x13572468;
		return Mem.getI32(Mem.addr(o), Struct.fieldOffset((null : JsObject), "bits")) == 0x13572468 ? 0 : 1;
	}

	public static inline function small(off:Int):Int return off >> smallShift;


	public static final offObjProto:Int = Struct.fieldOffset((null : JsObject), "proto");
	public static final offObjShape:Int = Struct.fieldOffset((null : JsObject), "shape");
	#if helder_word_fields
	// (s0 right after shape, as Shapes.test checks: hxmc's fieldOffset of a Value field stops its TagCheck)
	public static final offObjS0:Int = Struct.fieldOffset((null : JsObject), "shape") + 8;
	#else
	public static final offObjS0:Int = Struct.fieldOffset((null : JsObject), "s0");
	#end
	#if helder_word_fields
	// (slots right after s3: checked against the object at start-up, JitRt.checkWordLayout)
	public static final offObjSlots:Int = offObjS0 + 32;
	#else
	public static final offObjSlots:Int = Struct.fieldOffset((null : JsObject), "slots");
	#end
	public static final offObjForm:Int = small(Struct.fieldOffset((null : JsObject), "form"));
	public static final offObjBits:Int = small(Struct.fieldOffset((null : JsObject), "bits"));
	public static final offArrNums:Int = Struct.fieldOffset((null : JsArray), "nums");
	public static final offArrItems:Int = Struct.fieldOffset((null : JsArray), "items");
	public static final offArrLen:Int = Struct.fieldOffset((null : JsArray), "length");
	public static final offShapeId:Int = small(Struct.fieldOffset((null : Shape), "id"));
	public static final offShapeCtorProto:Int = small(Struct.fieldOffset((null : Shape), "ctorProto"));
	public static final offShapeVersion:Int = small(Struct.fieldOffset((null : Shape), "version"));
	public static final offShapeLookup:Int = small(Struct.fieldOffset((null : Shape), "lookup"));
	public static final offShapeKeys:Int = Struct.fieldOffset((null : Shape), "keys");
	public static final offShapeAttrs:Int = Struct.fieldOffset((null : Shape), "attrs");
	public static final offShapeLayout:Int = Struct.fieldOffset((null : Shape), "layout");
	public static final offShapeDict:Int = small(Struct.fieldOffset((null : Shape), "dict"));
	public static final offSiteOwnShape:Int = Struct.fieldOffset((null : Sites.Site), "ownShape");
	public static final offSiteOwnSlot:Int = small(Struct.fieldOffset((null : Sites.Site), "ownSlot"));
	public static final offSiteProtoShape:Int = Struct.fieldOffset((null : Sites.Site), "protoShape");
	public static final offSiteProtoObj:Int = Struct.fieldOffset((null : Sites.Site), "protoObj");
	public static final offSiteProtoHolder:Int = Struct.fieldOffset((null : Sites.Site), "protoHolder");
	public static final offSiteProtoSlot:Int = small(Struct.fieldOffset((null : Sites.Site), "protoSlot"));
	public static final offSiteProtoEpoch:Int = small(Struct.fieldOffset((null : Sites.Site), "protoEpoch"));
	public static final offSiteFound:Int = Struct.fieldOffset((null : Sites.Site), "found");
	public static final offFoundKind:Int = small(Struct.fieldOffset((null : Sites.Found), "kind"));
	public static final offFoundShape:Int = Struct.fieldOffset((null : Sites.Found), "shape");
	public static final offFoundSlot:Int = small(Struct.fieldOffset((null : Sites.Found), "slot"));
	public static final offFoundNext:Int = Struct.fieldOffset((null : Sites.Found), "next");
	public static final offFoundProto:Int = Struct.fieldOffset((null : Sites.Found), "proto");
	public static final offFoundHolder:Int = Struct.fieldOffset((null : Sites.Found), "holder");
	public static final offFoundEpoch:Int = small(Struct.fieldOffset((null : Sites.Found), "epoch"));
	public static final offForInObj:Int = Struct.fieldOffset((null : ForIn), "obj");
	public static final offForInKeys:Int = Struct.fieldOffset((null : ForIn), "keys");
	public static final offForInShape:Int = Struct.fieldOffset((null : ForIn), "shape");
	public static final offForInI:Int = small(Struct.fieldOffset((null : ForIn), "i"));
	public static final offAccGetter:Int = Struct.fieldOffset((null : Accessor), "getter");
	public static final offAccSetter:Int = Struct.fieldOffset((null : Accessor), "setter");
	public static final offRefV:Int = Struct.fieldOffset((null : Ref), "v");
	public static final offRefN:Int = Struct.fieldOffset((null : Ref), "n");
	public static final offRefIsNum:Int = small(Struct.fieldOffset((null : Ref), "isNum"));
	public static final offGcEpoch:Int = small(Struct.fieldOffset((null : GlobalCache), "epoch"));
	public static final offGcLex:Int = Struct.fieldOffset((null : GlobalCache), "lex");
	public static final offLexConst:Int = small(Struct.fieldOffset((null : Run.LexRef), "isConst"));
	public static final offGcShape:Int = Struct.fieldOffset((null : GlobalCache), "shape");
	public static final offGcObj:Int = Struct.fieldOffset((null : GlobalCache), "obj");
	public static final offGcSlot:Int = small(Struct.fieldOffset((null : GlobalCache), "slot"));
	public static final offGcVersion:Int = small(Struct.fieldOffset((null : GlobalCache), "version"));
	public static final offFnFast:Int = small(Struct.fieldOffset((null : JsFunction), "fast"));
	public static final offFnDomKind:Int = small(Struct.fieldOffset((null : JsFunction), "domKind"));
	public static final offFnDomOff:Int = small(Struct.fieldOffset((null : JsFunction), "domOff"));
	public static final offFnCode:Int = Struct.fieldOffset((null : JsFunction), "code");
	public static final offFnKind:Int = small(Struct.fieldOffset((null : JsFunction), "kind"));
	public static final offFnAlloc:Int = Struct.fieldOffset((null : JsFunction), "alloc");
	public static final offFnParent:Int = Struct.fieldOffset((null : JsFunction), "parent");
	public static final offFnBoundFn:Int = Struct.fieldOffset((null : JsFunction), "boundFn");
	public static final offFnBoundSelf:Int = Struct.fieldOffset((null : JsFunction), "boundSelf");
	public static final offFnBoundArgs:Int = Struct.fieldOffset((null : JsFunction), "boundArgs");
	public static final offFnName:Int = Struct.fieldOffset((null : JsFunction), "name");

	public static final offClosureCode:Int = Struct.fieldOffset((null : Run.Closure), "code");
	public static final offClosureRefs:Int = Struct.fieldOffset((null : Run.Closure), "refs");
	public static final offClosureRealm:Int = Struct.fieldOffset((null : Run.Closure), "realm");
	public static final offCodeConsts:Int = Struct.fieldOffset((null : Code), "consts");
	public static final offCodeLocalCount:Int = small(Struct.fieldOffset((null : Code), "localCount"));
	public static final offCodeMaxStack:Int = small(Struct.fieldOffset((null : Code), "maxStack"));
	public static final offCodeMirId:Int = small(Struct.fieldOffset((null : Code), "mirId"));
	public static final offCodeDnlSlot:Int = small(Struct.fieldOffset((null : Code), "dnlSlot"));

	public static final offFrameFn:Int = Struct.fieldOffset((null : Frame), "fn");
	public static final offFrameC:Int = Struct.fieldOffset((null : Frame), "c");
	public static final offFrameSelf:Int = Struct.fieldOffset((null : Frame), "self");
	public static final offFrameS:Int = Struct.fieldOffset((null : Frame), "S");
	public static final offFrameBase:Int = small(Struct.fieldOffset((null : Frame), "base"));
	public static final offFrameStackBase:Int = small(Struct.fieldOffset((null : Frame), "stackBase"));
	public static final offFrameSp:Int = small(Struct.fieldOffset((null : Frame), "sp"));
	public static final offFramePc:Int = small(Struct.fieldOffset((null : Frame), "pc"));
	public static final offFrameNewTarget:Int = Struct.fieldOffset((null : Frame), "newTarget");
	public static final offFrameArgs:Int = Struct.fieldOffset((null : Frame), "args");
	public static final offFrameSavedTop:Int = small(Struct.fieldOffset((null : Frame), "savedTop"));
	public static final offFrameCaller:Int = Struct.fieldOffset((null : Frame), "caller");
	public static final offFrameDepth:Int = small(Struct.fieldOffset((null : Frame), "depth"));
	public static final offTaBuffer:Int = Struct.fieldOffset((null : JsTypedArray), "buffer");
	public static final offTaOffset:Int = small(Struct.fieldOffset((null : JsTypedArray), "offset"));
	public static final offTaCount:Int = small(Struct.fieldOffset((null : JsTypedArray), "count"));
	public static final offTaKind:Int = small(Struct.fieldOffset((null : JsTypedArray), "kind"));
	public static final offBufData:Int = Struct.fieldOffset((null : helder.js.Buffers.JsBuffer), "data");
	public static final offBytesB:Int = Struct.fieldOffset((null : haxe.io.Bytes), "b");
	public static final offRopeLeft:Int = Struct.fieldOffset((null : StrRope), "left");
	public static final offRopeRight:Int = Struct.fieldOffset((null : StrRope), "right");
	public static final offRopeLen:Int = small(Struct.fieldOffset((null : StrRope), "len"));
	public static final offRopeWide:Int = small(Struct.fieldOffset((null : StrRope), "wide"));
	public static final offItTarget:Int = Struct.fieldOffset((null : JsIterator), "target");
	public static final offItIndex:Int = Struct.fieldOffset((null : JsIterator), "index");
	public static final offItKind:Int = Struct.fieldOffset((null : JsIterator), "kind");
	public static final offArgsCount:Int = small(Struct.fieldOffset((null : Run.JsArguments), "count"));
	public static final offArgsMade:Int = Struct.fieldOffset((null : Run.JsArguments), "made");
	public static final offItFinished:Int = small(Struct.fieldOffset((null : JsIterator), "finished"));

	public static function isSubType(t:Int, target:Int):Bool {
		var cur = t;
		var guard = 0;
		while (cur >= Types.T_FIRST && guard++ < 64) {
			if (cur == target) return true;
			cur = Types.sup(Types.ty(cur));
		}
		return false;
	}


	public static inline function domIntOffset(off:Int):Int return off >> smallShift;

	// Register JsDom / Node / Element field offsets and type indices at startup from Nodes.setup()
	// (keeps helder.js.eval.jit completely decoupled from helder.engine.dom for standalone JS builds).
	public static function registerDomLayout(tJsDom:Int, tNode:Int, tElement:Int, offDomTarget:Int, offTargetRare:Int, offRareScript:Int, offNodeType:Int, offElIcState:Int):Void {
		if (!init()) return;
		var nt = Mem.getI32(Mem.sym("rt_ntypes"), 0);
		if (nt <= 0 || nt > 65536) return;
		var df:Ptr<UInt8> = domNodeFlags.raw();
		for (t in Types.T_FIRST...nt) {
			if (isSubType(t, tNode)) df[t] = isSubType(t, tElement) ? 3 : 1;
		}
		Mem.setI32(domInfo, 0, tJsDom);
		Mem.setI32(domInfo, 4, offDomTarget);
		Mem.setI32(domInfo, 8, offTargetRare);
		Mem.setI32(domInfo, 12, offNodeType >> smallShift);
		Mem.setI32(domInfo, 16, offElIcState >> smallShift);
		Mem.setI32(domInfo, 20, offRareScript);
	}

	static var initialized = false;
	static var available = false;

	// The tables above, made once: false where this machine runs no compiled code.
	#if helder_word_fields
	// (the word slots' offsets are derived, not asked of hxmc: check them on a real object; no JIT if wrong)
	static function checkWordLayout():Bool {
		var o = new JsObject(null);
		var w = new helder.js.Word.WordSlots(7);
		w[5] = (o : Dynamic);
		o.s0 = (o : Dynamic);
		o.s3 = (o : Dynamic);
		o.slots = w;
		var p = Mem.addr(o);
		var ref = Mem.wordBits((o : Dynamic));
		return Mem.getI64At(p, offObjS0, 0) == ref && Mem.getI64At(p, offObjS0 + 24, 0) == ref && Mem.getI64At(Ptr.ofI64(Mem.getI64At(p, offObjSlots, 0)), 0, 5) == ref
			&& Mem.getI32(Ptr.ofI64(Mem.getI64At(p, offObjSlots, 0)), -4) == 7
			&& Mem.getI64At(p, offObjS0 + 8, 0) == 0 && offObjS0 == 16;
	}
	#end
	public static function init():Bool {
		if (initialized) return available;
		initialized = true;
		if (!JitMem.isAvailable()) return false;
		#if helder_word_fields
		if (!checkWordLayout()) return false;
		#end
		tHole = Mem.typeIndexOf(Values.Hole);
		tStrRope = Mem.typeIndexOf(StrRope);
		tUndefined = Mem.typeIndexOf(helder.js.Seed.Undefined);
		tJsIterator = Mem.typeIndexOf(JsIterator);
		tJsArguments = Mem.typeIndexOf(Run.JsArguments);
		tSymbol = Mem.typeIndexOf(JsSymbol);
		arrayShapeId = Shapes.array.id;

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
		domInfo = JitMem.allocOffHeap(40);
		domNodeFlags = JitMem.allocOffHeap(nt);
		if (rtTable.isNull() || domInfo.isNull() || domNodeFlags.isNull()) return false;
		for (i in 0...RT_COUNT) Mem.setI64(rtTable, i * 8, 0);
		for (i in 0...6) Mem.setI32(domInfo, i * 4, 0);
		Mem.setPtr(domInfo, 24, domNodeFlags);
		var df:Ptr<UInt8> = domNodeFlags.raw();
		for (t in 0...nt) df[t] = 0;

		var rt:Ptr<Ptr> = rtTable.raw();
		findYoung();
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
		rt[RT_RUN_CLEAN_ARRAY_EPOCH] = Mem.sym("helder_run_clean_array_epoch");
		rt[RT_DOM_INFO] = domInfo;
		rt[RT_STATS] = JitMem.allocOffHeap(32);
		if (rt[RT_STATS].isNull()) return false;
		for (i in 0...4) Mem.setI64(rt[RT_STATS], i * 8, 0);
		available = true;
		return true;
	}


	// What a new Ref's and a new object's headers are, and where the thread's young space is, looked for in its block.
	// Where this thread's thread-locals start (or around: findYoung looks for the young space's two words near
	// it): Apple's through hxmc_tls_base, Linux x86-64's (static and glibc modes) below the thread pointer, where the
	// executable's own thread-locals are (local-exec: fs:0 holds the pointer).
	static function threadBlock():Ptr {
		var t = hxmc.Platform.target();
		if (t == 3 || t == 2) {
			var rt:Ptr<Ptr> = rtTable.raw();
			rt[RT_TLS_BASE] = Mem.sym("hxmc_tls_base");
			return Ptr.ofI64(JitCall.call5Fast(rt[RT_TLS_BASE], Ptr.nil(), Ptr.nil(), Ptr.nil(), Ptr.nil(), (0 : I64)));
		}
		if (isLinuxX64()) {
			// mov rax, fs:[0]; ret
			var tp = JitMem.emitBytes([0x64, 0x48, 0x8B, 0x04, 0x25, 0, 0, 0, 0, 0xC3]);
			if (tp.isNull()) return Ptr.nil();
			return Ptr.ofI64(JitCall.call5Fast(tp, Ptr.nil(), Ptr.nil(), Ptr.nil(), Ptr.nil(), (0 : I64)));
		}
		return Ptr.nil();
	}

	// (Linux x86-64: how far below the thread pointer the young space's words may be, its block's words read from
	// the pointer down, inside the block until they are found)
	static inline var YOUNG_SCAN = 65536;

	static inline function isLinuxX64():Bool {
		var t = hxmc.Platform.target();
		return t == 0 || t == 7;
	}

	static function findYoung():Void {
		var block = threadBlock();
		if (block.isNull()) return;
		var ref = new Ref(null), object = new JsObject(null);
		var refHead = Mem.getI64(Mem.addr(ref), -8), objectHead = Mem.getI64(Mem.addr(object), -8);
		Mem.setI64(rtTable, RT_HEAD_REF * 8, refHead);
		Mem.setI64(rtTable, RT_HEAD_OBJECT * 8, objectHead);
		if (refHead != ((3 << 16 | Mem.typeIndexOf(Ref)) : I64) || objectHead != ((8 << 16 | Mem.typeIndexOf(JsObject)) : I64)) return;
		var ropeHead = Mem.getI64(Mem.addr(new StrRope("", "", 0, false)), -8);
		for (w in 1...16) if (ropeHead == ((w << 16 | tStrRope) : I64)) {
			ropeWords = w;
			Mem.setI64(rtTable, RT_HEAD_ROPE * 8, ropeHead);
		}
		flatHeads = true;
		for (n in [1, 4, 5, 12, 13, 23]) {
			var str = Str.make1(n);
			if (Mem.getI64(Mem.addr(str), -8) != (((n + 11) >> 3) << 16 | Types.T_STRING1 : I64) || Mem.getI32(Mem.addr(str), 0) != n) flatHeads = false;
		}
		var fnHead = Mem.getI64(Mem.addr(new JsFunction(null, 0, null, 0)), -8);
		var closureHead = Mem.getI64(Mem.addr(new Closure(null, null)), -8);
		var refs1 = Mem.getI64(Mem.addr(new Vector<Ref>(1)), -8), refs3 = Mem.getI64(Mem.addr(new Vector<Ref>(3)), -8);
		// (an array's: its length in the high half, its words beside its type)
		var refsHead = refs1 - ((1 : I64) << 32) - ((1 : I64) << 16);
		if (refs3 == refsHead + ((3 : I64) << 32) + ((3 : I64) << 16) && (refsHead >>> 16) == (0 : I64)) {
			for (w in 1...64) if (fnHead == ((w << 16 | Mem.typeIndexOf(JsFunction)) : I64)) fnWords = w;
			for (w in 1...16) if (closureHead == ((w << 16 | Mem.typeIndexOf(Closure)) : I64)) closureWords = w;
			Mem.setI64(rtTable, RT_HEAD_FN * 8, fnHead);
			Mem.setI64(rtTable, RT_HEAD_CLOSURE * 8, closureHead);
			Mem.setI64(rtTable, RT_HEAD_REFS * 8, refsHead);
		}
		var nums0:Array<Float> = [], nums1:Array<Float> = [1.5], items1:Array<Dynamic> = [null], items3:Array<Dynamic> = [null, null, null];
		var arrHead = Mem.getI64(Mem.addr(nums0), -8), jsArrHead = Mem.getI64(Mem.addr(new JsArray(null, null, [])), -8);
		var store = (a:Dynamic) -> Mem.getPtr(Mem.addr(a), 8), head = (a:Dynamic) -> Mem.getI64(store(a), -8);
		var numsHead = head(nums1) - ((1 : I64) << 32) - ((1 : I64) << 16);
		var itemsHead = head(items1) - ((1 : I64) << 32) - ((1 : I64) << 16);
		if (arrHead == ((2 << 16 | Types.T_ARRAY) : I64) && head(items3) == itemsHead + ((3 : I64) << 32) + ((3 : I64) << 16) && itemsHead == refsHead
			&& (numsHead >>> 16) == (0 : I64) && store(nums0) == store(([] : Array<Float>)) && Mem.getI32(Mem.addr(nums1), 4) == Types.AK_F64
			&& Mem.getI32(Mem.addr(items1), 4) == Types.AK_PTR) {
			for (w in 1...32) if (jsArrHead == ((w << 16 | Mem.typeIndexOf(JsArray)) : I64)) jsArrayWords = w;
			Mem.setI64(rtTable, RT_HEAD_ARRAY * 8, arrHead);
			Mem.setI64(rtTable, RT_HEAD_JS_ARRAY * 8, jsArrHead);
			Mem.setI64(rtTable, RT_HEAD_NUMS * 8, numsHead);
			Mem.setPtr(rtTable, RT_EMPTY_NUMS * 8, store(nums0));
		}
		var ptr = Mem.tlsGet("rt_young_ptr"), limit = Mem.tlsGet("rt_young_limit");
		if (ptr.isNull() || limit.isNull()) return;
		if (isLinuxX64()) {
			for (k in 2...(YOUNG_SCAN >> 3)) if (Mem.getPtr(block, -k * 8) == ptr && Mem.getPtr(block, -k * 8 + 8) == limit) {
				offYoung = -k * 8;
				youngTlsPtr = block.add(offYoung);
				return;
			}
			return;
		}
		for (i in 0...48) if (Mem.getPtr(block, i * 8) == ptr && Mem.getPtr(block, i * 8 + 8) == limit) {
			offYoung = i * 8;
			youngTlsPtr = block.add(offYoung);
			return;
		}
	}
}
#else
class JitRt {
	public static inline var DOM_INT = 1;
	public static inline var DOM_NODE = 2;
	public static inline var DOM_OWNER_DOC = 3;
	public static inline var DOM_PARENT_EL = 4;
	public static inline var DOM_EL_STR = 5;
	public static inline var DOM_EL_CACHED_STR = 6;

	public static inline function domIntOffset(off:Int):Int return off;
	public static inline function registerDomLayout(tJsDom:Int, tNode:Int, tElement:Int, offDomTarget:Int, offTargetRare:Int, offRareScript:Int, offNodeType:Int, offElIcState:Int):Void {}
}
#end
