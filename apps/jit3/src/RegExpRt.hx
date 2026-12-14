import Ir;
import Rt;
import Val;
import helder.js.Regex.Compiled;
import helder.js.RegexParser;
import helder.js.RegexParser.RegexSyntax;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

typedef RxEntry = {
	compiled:Compiled,
	source:String,
	flags:String,
	bits:Int,
	sourceVal:I64,
	flagsVal:I64,
	global:Bool,
	ignoreCase:Bool,
	multiline:Bool,
	sticky:Bool,
	unicode:Bool,
	dotAll:Bool,
	reqLit:Null<String>,
	reqMaxBefore:Int,
}

// Fast RegExp runtime for jit3 backed by Helder's SIMD-accelerated Regex engine.
@:hxmc.unsafe(gc)
class RegExpRt {
	public static inline var OBJ_FLAG_REGEXP = 2;
	public static inline var OBJ_FLAG_DATE   = 4;
	public static inline var RX_ID_OVERFLOW  = 8191;

	static inline var BIT_GLOBAL  = 1;
	static inline var BIT_UNICODE = 2;
	static inline var BIT_STICKY  = 4;
	static inline var BIT_INDICES = 8;

	public static var regExpProto:I64 = (0 : I64);
	public static var rxShape:Ptr = Ptr.nil();
	static var matchPropsShape:Ptr = Ptr.nil();
	static var matchPropsShapeId:Int = 0;

	// 256-entry direct-mapped Str* -> Haxe String cache (cleared on every GC!)
	static inline var STR_CACHE_SIZE = 256;
	static inline var STR_CACHE_MASK = 255;
	static var strCachePtrs:Array<Ptr> = null;
	static var strCacheVals:Array<String> = null;

	public static function clearStrCache() {
		if (strCachePtrs == null) return;
		var nilP = Ptr.nil();
		for (i in 0...STR_CACHE_SIZE) {
			strCachePtrs[i] = nilP;
			strCacheVals[i] = null;
		}
	}

	static inline function toHxCached(sPtr:Ptr):String {
		var h = (sPtr.toI64() >>> 4).toInt() & STR_CACHE_MASK;
		if (strCachePtrs[h] == sPtr) return strCacheVals[h];
		var hs = Heap.toHx(sPtr);
		strCachePtrs[h] = sPtr;
		strCacheVals[h] = hs;
		return hs;
	}

	public static var sLastIndex:Ptr = Ptr.nil();
	public static var sSource:Ptr = Ptr.nil();
	public static var sFlags:Ptr = Ptr.nil();
	public static var sGlobal:Ptr = Ptr.nil();
	public static var sIgnoreCase:Ptr = Ptr.nil();
	public static var sMultiline:Ptr = Ptr.nil();
	public static var sSticky:Ptr = Ptr.nil();
	public static var sUnicode:Ptr = Ptr.nil();
	public static var sDotAll:Ptr = Ptr.nil();
	public static var sIndex:Ptr = Ptr.nil();
	public static var sInput:Ptr = Ptr.nil();

	static var rxPool:Array<RxEntry> = [];
	static var rxCache:Map<String, Map<String, Int>> = new Map();
	static var rxOverflow:Map<String, Int> = new Map();

	public static function init() {
		rxPool = [];
		rxCache = new Map();
		rxOverflow = new Map();

		sLastIndex  = Heap.internHx("lastIndex");
		sSource     = Heap.internHx("source");
		sFlags      = Heap.internHx("flags");
		sGlobal     = Heap.internHx("global");
		sIgnoreCase = Heap.internHx("ignoreCase");
		sMultiline  = Heap.internHx("multiline");
		sSticky     = Heap.internHx("sticky");
		sUnicode    = Heap.internHx("unicode");
		sDotAll     = Heap.internHx("dotAll");
		sIndex      = Heap.internHx("index");
		sInput      = Heap.internHx("input");

		// Pre-built 1-slot shape for RegExp instances (slot 0 = lastIndex)
		rxShape = Heap.shapeAdd(Heap.rootShape, sLastIndex);
		// Pre-built 2-slot shape for match array extra props (slot 0 = index, slot 1 = input)
		matchPropsShape = Heap.shapeAdd(Heap.shapeAdd(Heap.rootShape, sIndex), sInput);
		matchPropsShapeId = Mem.getI32(matchPropsShape, Val.SH_ID);
		strCachePtrs = [for (_ in 0...STR_CACHE_SIZE) Ptr.nil()];
		strCacheVals = [for (_ in 0...STR_CACHE_SIZE) null];

		regExpProto = Val.ofObj(Heap.newObj(Rt.objProto));
		var rp = Val.asPtr(regExpProto);
		inline function addM(name:String, bid:Int, arity:Int) {
			var k = Heap.internHx(name);
			Rt.objSetOwn(rp, k, Rt.makeNativeFn(bid, arity));
			Rt.markNonEnum(regExpProto, k);
		}
		addM("exec", Rt.B_RX_EXEC, 1);
		addM("test", Rt.B_RX_TEST, 1);
		addM("toString", Rt.B_RX_TOSTRING, 0);
		addM("compile", Rt.B_RX_COMPILE, 2);

		var rxCtor = Rt.makeNativeFn(Rt.B_RX_CTOR, 2);
		Rt.fnSetProp(Val.asPtr(rxCtor), Rt.sPrototype, regExpProto);
		Rt.objSetOwn(Val.asPtr(regExpProto), Rt.sConstructor, rxCtor);
		Rt.markNonEnum(regExpProto, Rt.sConstructor);
		Ir.setGlobal("RegExp", rxCtor);
	}

	public static function traceRoots(markVal:I64->Void, markPtr:Ptr->Void) {
		markVal(regExpProto);
		markPtr(sLastIndex);
		markPtr(sSource);
		markPtr(sFlags);
		markPtr(sGlobal);
		markPtr(sIgnoreCase);
		markPtr(sMultiline);
		markPtr(sSticky);
		markPtr(sUnicode);
		markPtr(sDotAll);
		markPtr(sIndex);
		markPtr(sInput);
		for (e in rxPool) {
			markVal(e.sourceVal);
			markVal(e.flagsVal);
		}
	}

	public static inline function isRegExp(v:I64):Bool {
		return Val.isObj(v) && (Mem.getU16(Val.asPtr(v), -2) & OBJ_FLAG_REGEXP) != 0;
	}

	public static inline function getEntryPtr(o:Ptr):RxEntry {
		var flags = Mem.getU16(o, -2);
		var id = flags >>> 3;
		if (id == RX_ID_OVERFLOW) {
			var oi = rxOverflow.get(Std.string(o.toI64()));
			id = oi == null ? 0 : oi;
		}
		return rxPool[id];
	}

	public static function onSweepDeadObj(p:Ptr) {
		var flags = Mem.getU16(p, -2);
		if ((flags & OBJ_FLAG_REGEXP) != 0 && (flags >>> 3) == RX_ID_OVERFLOW) {
			rxOverflow.remove(Std.string(p.toI64()));
		}
	}

	static function maxWidth(n:helder.js.RegexParser.RxNode):Int {
		return switch n {
			case RChar(_) | RSet(_): 1;
			case RStart(_) | REnd(_) | RWord(_, _) | RLook(_, _, _): 0;
			case RGroup(_, inner): maxWidth(inner);
			case RSeq(items):
				var total = 0;
				for (it in items) {
					var w = maxWidth(it);
					if (w < 0) return -1;
					total += w;
				}
				total;
			case RAlt(opts):
				var best = 0;
				for (o in opts) {
					var w = maxWidth(o);
					if (w < 0) return -1;
					if (w > best) best = w;
				}
				best;
			case RRepeat(inner, _, max, _, _, _):
				if (max < 0) -1;
				else {
					var w = maxWidth(inner);
					w < 0 ? -1 : w * max;
				}
			case _: -1;
		};
	}

	// Extract longest mandatory literal substring from top-level sequence (for O(n/16) indexOf prefilter).
	static function extractReqLit(n:helder.js.RegexParser.RxNode):{lit:Null<String>, maxBefore:Int} {
		var bestLit:Null<String> = null;
		var bestBefore = -1;
		var cur = new StringBuf();
		var curBefore = 0;
		var prefixMax = 0;

		inline function flushRun() {
			if (cur.length >= 2 && (bestLit == null || cur.length > bestLit.length)) {
				bestLit = cur.toString();
				bestBefore = curBefore;
			}
			if (cur.length > 0) cur = new StringBuf();
		}

		function walk(node:helder.js.RegexParser.RxNode) {
			switch node {
				case RChar(c) if (c < 0xD800):
					if (cur.length == 0) curBefore = prefixMax;
					cur.addChar(c);
					if (prefixMax >= 0) prefixMax++;
				case RGroup(_, inner):
					walk(inner);
				case RSeq(items):
					for (it in items) walk(it);
				case _:
					flushRun();
					if (prefixMax >= 0) {
						var w = maxWidth(node);
						prefixMax = w < 0 ? -1 : prefixMax + w;
					}
			}
		}
		walk(n);
		flushRun();
		return {lit: bestLit, maxBefore: bestBefore};
	}

	static function compilePattern(source:String, flags:String):Int {
		var bySource = rxCache.get(flags);
		if (bySource == null) {
			for (k in 0...flags.length) {
				var f = flags.charAt(k);
				if ("dgimsuvy".indexOf(f) < 0 || flags.indexOf(f) != k || (f == "v" && flags.indexOf("u") >= 0)) {
					Rt.throwError("SyntaxError", "Invalid flags supplied to RegExp constructor '" + flags + "'");
					return -1;
				}
			}
			bySource = new Map();
			rxCache.set(flags, bySource);
		}
		var existing = bySource.get(source);
		if (existing != null) return existing;

		var bits = 0;
		var canonFlags = "";
		for (f in ["d", "g", "i", "m", "s", "u", "v", "y"]) {
			if (flags.indexOf(f) >= 0) {
				canonFlags += f;
				bits |= switch f {
					case "d": BIT_INDICES;
					case "g": BIT_GLOBAL;
					case "u" | "v": BIT_UNICODE;
					case "y": BIT_STICKY;
					case _: 0;
				};
			}
		}
		var comp:Compiled;
		try {
			comp = new Compiled(source, canonFlags, bits);
		} catch (e:RegexSyntax) {
			Rt.throwError("SyntaxError", "Invalid regular expression: /" + source + "/" + flags + ": " + e.message);
			return -1;
		}
		var reqLit:Null<String> = null;
		var reqMaxBefore = -1;
		if (comp.prefix == null && (bits & BIT_UNICODE) == 0 && canonFlags.indexOf("i") < 0) {
			var parsed = RegexParser.parse(source, canonFlags);
			var rl = extractReqLit(parsed.program);
			reqLit = rl.lit;
			reqMaxBefore = rl.maxBefore;
		}
		var normSource = source == "" ? "(?:)" : source;
		var entry:RxEntry = {
			compiled: comp,
			source: normSource,
			flags: canonFlags,
			bits: bits,
			sourceVal: Val.ofStr(Heap.fromHx(normSource)),
			flagsVal: Val.ofStr(Heap.fromHx(canonFlags)),
			global: (bits & BIT_GLOBAL) != 0,
			ignoreCase: canonFlags.indexOf("i") >= 0,
			multiline: canonFlags.indexOf("m") >= 0,
			sticky: (bits & BIT_STICKY) != 0,
			unicode: (bits & BIT_UNICODE) != 0,
			dotAll: canonFlags.indexOf("s") >= 0,
			reqLit: reqLit,
			reqMaxBefore: reqMaxBefore,
		};
		var id = rxPool.length;
		rxPool.push(entry);
		bySource.set(source, id);
		return id;
	}

	public static function makeFromHx(source:String, flags:String):I64 {
		var id = compilePattern(source, flags);
		if (id < 0) return Val.EXC();
		var o = Heap.newObj(regExpProto);
		Mem.setPtr(o, Val.OBJ_SHAPE, rxShape);
		Mem.setI32(o, Val.OBJ_SHAPE_ID, Mem.getI32(rxShape, Val.SH_ID));
		Mem.setI64(o, Val.OBJ_INLINE, Val.ofInt(0)); // slot 0 = lastIndex
		if (id < RX_ID_OVERFLOW) {
			Mem.setI16(o, -2, OBJ_FLAG_REGEXP | (id << 3));
		} else {
			Mem.setI16(o, -2, 1 | OBJ_FLAG_REGEXP | (RX_ID_OVERFLOW << 3));
			rxOverflow.set(Std.string(o.toI64()), id);
		}
		return Val.ofObj(o);
	}

	public static function makeFromVals(patVal:I64, flagsVal:I64):I64 {
		var source:String;
		var flags:String;
		if (isRegExp(patVal)) {
			var e = getEntryPtr(Val.asPtr(patVal));
			source = e.source;
			if (flagsVal == Val.UNDEF()) {
				flags = e.flags;
			} else {
				var fp = Rt.toStrPtr(flagsVal);
				if (Rt.hasExc) return Val.EXC();
				flags = Heap.toHx(fp);
			}
		} else {
			if (patVal == Val.UNDEF()) {
				source = "";
			} else {
				var sp = Rt.toStrPtr(patVal);
				if (Rt.hasExc) return Val.EXC();
				source = Heap.toHx(sp);
			}
			if (flagsVal == Val.UNDEF()) {
				flags = "";
			} else {
				var fp = Rt.toStrPtr(flagsVal);
				if (Rt.hasExc) return Val.EXC();
				flags = Heap.toHx(fp);
			}
		}
		return makeFromHx(source, flags);
	}

	public static function recompile(self:I64, patVal:I64, flagsVal:I64):I64 {
		if (!isRegExp(self)) return Rt.throwError("TypeError", "Method RegExp.prototype.compile called on incompatible receiver");
		var source:String;
		var flags:String;
		if (isRegExp(patVal)) {
			if (flagsVal != Val.UNDEF()) return Rt.throwError("TypeError", "Cannot supply flags when constructing one RegExp from another");
			var e = getEntryPtr(Val.asPtr(patVal));
			source = e.source;
			flags = e.flags;
		} else {
			source = patVal == Val.UNDEF() ? "" : { var sp = Rt.toStrPtr(patVal); if (Rt.hasExc) return Val.EXC(); Heap.toHx(sp); };
			flags = flagsVal == Val.UNDEF() ? "" : { var fp = Rt.toStrPtr(flagsVal); if (Rt.hasExc) return Val.EXC(); Heap.toHx(fp); };
		}
		var id = compilePattern(source, flags);
		if (id < 0) return Val.EXC();
		var o = Val.asPtr(self);
		var oldFlags = Mem.getU16(o, -2);
		var keepNonEnum = oldFlags & 1;
		if (id < RX_ID_OVERFLOW) {
			if ((oldFlags >>> 3) == RX_ID_OVERFLOW) rxOverflow.remove(Std.string(o.toI64()));
			Mem.setI16(o, -2, keepNonEnum | OBJ_FLAG_REGEXP | (id << 3));
		} else {
			Mem.setI16(o, -2, 1 | OBJ_FLAG_REGEXP | (RX_ID_OVERFLOW << 3));
			rxOverflow.set(Std.string(o.toI64()), id);
		}
		setLastIndex(o, 0);
		return self;
	}

	// Fast O(1) getter for built-in RegExp properties (source, flags, global, etc.)
	public static function getBuiltinProp(o:Ptr, key:Ptr):I64 {
		var e = getEntryPtr(o);
		if (key == sSource) return e.sourceVal;
		if (key == sFlags) return e.flagsVal;
		if (key == sGlobal) return Val.ofBool(e.global);
		if (key == sIgnoreCase) return Val.ofBool(e.ignoreCase);
		if (key == sMultiline) return Val.ofBool(e.multiline);
		if (key == sSticky) return Val.ofBool(e.sticky);
		if (key == sUnicode) return Val.ofBool(e.unicode);
		if (key == sDotAll) return Val.ofBool(e.dotAll);
		return Val.HOLE();
	}

	static inline function getLastIndex(o:Ptr):Int {
		var v = (Mem.getPtr(o, Val.OBJ_SHAPE) == rxShape)
			? Mem.getI64(o, Val.OBJ_INLINE)
			: Rt.getProp(Val.ofObj(o), sLastIndex);
		if (Val.isInt(v)) {
			var i = Val.asInt(v);
			return i < 0 ? 0 : i;
		}
		var f = Rt.toNum(v);
		if (f != f || f <= 0.0) return 0;
		if (f >= 2147483647.0) return 2147483647;
		return Std.int(Math.ffloor(f));
	}

	static inline function setLastIndex(o:Ptr, idx:Int) {
		if (Mem.getPtr(o, Val.OBJ_SHAPE) == rxShape) {
			Mem.setI64(o, Val.OBJ_INLINE, Val.ofInt(idx));
		} else {
			Rt.setProp(Val.ofObj(o), sLastIndex, Val.ofInt(idx));
		}
	}

	static function advanceIndex(s:String, i:Int, unicode:Bool):Int {
		if (!unicode || i + 1 >= s.length) return i + 1;
		var c = StringTools.fastCodeAt(s, i);
		if (c >= 0xD800 && c <= 0xDBFF) {
			var c2 = StringTools.fastCodeAt(s, i + 1);
			if (c2 >= 0xDC00 && c2 <= 0xDFFF) return i + 2;
		}
		return i + 1;
	}

	// Zero-allocation match with captures in comp.matcher.caps (returns true on match, false on miss).
	static function findCapsInPlace(e:RxEntry, s:String, from:Int, sticky:Bool):Bool {
		var comp = e.compiled;
		var n = s.length;
		if (from > n) return false;
		var m = comp.matcher;
		if (sticky) return m.matchInPlace(s, from);
		var reqLit = e.reqLit;
		var reqMaxBefore = e.reqMaxBefore;
		var k = from;
		var lp = -1;
		if (reqLit != null) {
			lp = s.indexOf(reqLit, k);
			if (lp < 0) return false;
			if (reqMaxBefore >= 0 && lp - reqMaxBefore > k) k = lp - reqMaxBefore;
		}
		while (k <= n) {
			k = comp.scan(s, k);
			if (k < 0 || k > n) return false;
			if (m.matchInPlace(s, k)) return true;
			k++;
			if (reqLit != null && reqMaxBefore >= 0 && k > lp) {
				lp = s.indexOf(reqLit, k);
				if (lp < 0) return false;
				if (lp - reqMaxBefore > k) k = lp - reqMaxBefore;
			}
		}
		return false;
	}

	// Find first match starting at or after `from` (or strictly at `from` if sticky).
	// Returns null on no match, or [start, end, ...captures].
	static function findCaps(e:RxEntry, s:String, from:Int, sticky:Bool):Null<Array<Int>> {
		if (!findCapsInPlace(e, s, from, sticky)) return null;
		return e.compiled.matcher.copyCaps(e.compiled.groups);
	}

	// Zero-allocation match returning start in matchStart and end as return value (-1 on miss).
	static var matchStart:Int = 0;
	static function findBounds(e:RxEntry, s:String, from:Int, sticky:Bool):Int {
		var comp = e.compiled;
		var n = s.length;
		if (from > n) return -1;
		if (sticky) {
			var end = comp.matchEndAt(s, from);
			if (end >= 0) { matchStart = from; return end; }
			return -1;
		}
		var reqLit = e.reqLit;
		var reqMaxBefore = e.reqMaxBefore;
		var k = from;
		var lp = -1;
		if (reqLit != null) {
			lp = s.indexOf(reqLit, k);
			if (lp < 0) return -1;
			if (reqMaxBefore >= 0 && lp - reqMaxBefore > k) k = lp - reqMaxBefore;
		}
		while (k <= n) {
			k = comp.scan(s, k);
			if (k < 0 || k > n) return -1;
			var end = comp.matchEndAt(s, k);
			if (end >= 0) { matchStart = k; return end; }
			k++;
			if (reqLit != null && reqMaxBefore >= 0 && k > lp) {
				lp = s.indexOf(reqLit, k);
				if (lp < 0) return -1;
				if (lp - reqMaxBefore > k) k = lp - reqMaxBefore;
			}
		}
		return -1;
	}

	static function buildMatchArrInPlace(sPtr:Ptr, matcher:helder.js.RegexMatcher, groups:Int):I64 {
		var count = groups + 1;
		var arr = Heap.newArr(count, count, Val.ELEM_VAL, Rt.arrProto);
		var data = Mem.getPtr(arr, Val.ARR_DATA);
		for (i in 0...count) {
			var cs = matcher.capAt(i * 2);
			var ce = matcher.capAt(i * 2 + 1);
			if (cs < 0 || ce < 0) {
				Mem.setI64(data, i * 8, Val.UNDEF());
			} else {
				Mem.setI64(data, i * 8, Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
			}
		}
		var pr = Heap.newObj(Val.NULL());
		Mem.setPtr(pr, Val.OBJ_SHAPE, matchPropsShape);
		Mem.setI32(pr, Val.OBJ_SHAPE_ID, matchPropsShapeId);
		Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(matcher.capStart()));
		Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
		Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Mem.setI32(arr, Val.ARR_FLAGS, 1);
		return Val.ofArr(arr);
	}

	static function buildMatchArr(sPtr:Ptr, hs:String, start:Int, end:Int, caps:Null<Array<Int>>, groups:Int):I64 {
		var count = groups + 1;
		var arr = Heap.newArr(count, count, Val.ELEM_VAL, Rt.arrProto);
		var data = Mem.getPtr(arr, Val.ARR_DATA);
		if (caps == null) {
			Mem.setI64(data, 0, Val.ofStr(Heap.strSlice(sPtr, start, end - start)));
		} else {
			for (i in 0...count) {
				var cs = caps[i * 2];
				var ce = caps[i * 2 + 1];
				if (cs < 0 || ce < 0) {
					Mem.setI64(data, i * 8, Val.UNDEF());
				} else {
					Mem.setI64(data, i * 8, Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
				}
			}
		}
		var pr = Heap.newObj(Val.NULL());
		Mem.setPtr(pr, Val.OBJ_SHAPE, matchPropsShape);
		Mem.setI32(pr, Val.OBJ_SHAPE_ID, matchPropsShapeId);
		Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(start));
		Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
		Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Mem.setI32(arr, Val.ARR_FLAGS, 1);
		return Val.ofArr(arr);
	}

	public static function exec(self:I64, arg0:I64):I64 {
		if (!isRegExp(self)) return Rt.throwError("TypeError", "Method RegExp.prototype.exec called on incompatible receiver");
		var sPtr = Rt.toStrPtr(arg0);
		if (Rt.hasExc) return Val.EXC();
		var o = Val.asPtr(self);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var hs = toHxCached(sPtr);
		var from = (e.global || e.sticky) ? getLastIndex(o) : 0;
		if (comp.groups == 0) {
			var end = findBounds(e, hs, from, e.sticky);
			if (end < 0) {
				if (e.global || e.sticky) setLastIndex(o, 0);
				return Val.NULL();
			}
			if (e.global || e.sticky) setLastIndex(o, end);
			return buildMatchArr(sPtr, hs, matchStart, end, null, 0);
		}
		if (!findCapsInPlace(e, hs, from, e.sticky)) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.NULL();
		}
		var m = comp.matcher;
		if (e.global || e.sticky) setLastIndex(o, m.capEnd());
		return buildMatchArrInPlace(sPtr, m, comp.groups);
	}

	public static function test(self:I64, arg0:I64):I64 {
		if (!isRegExp(self)) return Rt.throwError("TypeError", "Method RegExp.prototype.test called on incompatible receiver");
		var sPtr = Rt.toStrPtr(arg0);
		if (Rt.hasExc) return Val.EXC();
		var o = Val.asPtr(self);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var hs = toHxCached(sPtr);
		var from = (e.global || e.sticky) ? getLastIndex(o) : 0;
		var end = findBounds(e, hs, from, e.sticky);
		if (end < 0) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.FALSE();
		}
		if (e.global || e.sticky) setLastIndex(o, end);
		return Val.TRUE();
	}

	public static function toString(self:I64):I64 {
		if (!isRegExp(self)) return Rt.throwError("TypeError", "Method RegExp.prototype.toString called on incompatible receiver");
		var e = getEntryPtr(Val.asPtr(self));
		return Val.ofStr(Heap.fromHx("/" + e.source + "/" + e.flags));
	}

	public static function strMatch(sPtr:Ptr, rxArg:I64):I64 {
		var rxVal = isRegExp(rxArg) ? rxArg : makeFromVals(rxArg, Val.UNDEF());
		if (rxVal == Val.EXC()) return Val.EXC();
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		if (!e.global) return exec(rxVal, Val.ofStr(sPtr));
		var hs = toHxCached(sPtr);
		var n = hs.length;
		var comp = e.compiled;
		setLastIndex(o, 0);
		var out = Heap.newArr(0, 8, Val.ELEM_VAL, Rt.arrProto);
		var pos = 0;
		var found = false;
		while (pos <= n) {
			var end = findBounds(e, hs, pos, e.sticky);
			if (end < 0) break;
			found = true;
			var st = matchStart;
			Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, st, end - st)));
			pos = (end == st) ? advanceIndex(hs, end, e.unicode) : end;
		}
		setLastIndex(o, 0);
		return found ? Val.ofArr(out) : Val.NULL();
	}

	public static function strSearch(sPtr:Ptr, rxArg:I64):I64 {
		var rxVal = isRegExp(rxArg) ? rxArg : makeFromVals(rxArg, Val.UNDEF());
		if (rxVal == Val.EXC()) return Val.EXC();
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		var hs = toHxCached(sPtr);
		var end = findBounds(e, hs, 0, e.sticky);
		return Val.ofInt(end < 0 ? -1 : matchStart);
	}

	static function expandSubst(repStr:String, hs:String, start:Int, end:Int, caps:Null<Array<Int>>, groups:Int):String {
		var sb = new StringBuf();
		var i = 0, rn = repStr.length;
		while (i < rn) {
			var ch = StringTools.fastCodeAt(repStr, i);
			if (ch == 36 && i + 1 < rn) {
				var nx = StringTools.fastCodeAt(repStr, i + 1);
				if (nx == 36) { sb.addChar(36); i += 2; continue; }
				if (nx == 38) { sb.addSub(hs, start, end - start); i += 2; continue; }
				if (nx == 96) { sb.addSub(hs, 0, start); i += 2; continue; }
				if (nx == 39) { sb.addSub(hs, end, hs.length - end); i += 2; continue; }
				if (nx >= 48 && nx <= 57 && groups > 0 && caps != null) {
					var d1 = nx - 48;
					var idx = d1;
					var consumed = 2;
					if (i + 2 < rn) {
						var nx2 = StringTools.fastCodeAt(repStr, i + 2);
						if (nx2 >= 48 && nx2 <= 57) {
							var two = d1 * 10 + (nx2 - 48);
							if (two >= 1 && two <= groups) { idx = two; consumed = 3; }
						}
					}
					if (idx >= 1 && idx <= groups) {
						var cs = caps[idx * 2], ce = caps[idx * 2 + 1];
						if (cs >= 0 && ce >= 0) sb.addSub(hs, cs, ce - cs);
						i += consumed;
						continue;
					}
				}
			}
			sb.addChar(ch);
			i++;
		}
		return sb.toString();
	}

	public static function strReplace(sPtr:Ptr, rxVal:I64, repArg:I64):I64 {
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var hs = toHxCached(sPtr);
		var n = hs.length;
		var isFn = Val.isFn(repArg);
		var repStr = isFn ? "" : (Val.isStr(repArg) ? toHxCached(Val.asPtr(repArg)) : {
			var rp = Rt.toStrPtr(repArg);
			if (Rt.hasExc) return Val.EXC();
			toHxCached(rp);
		});
		var hasDollar = !isFn && repStr.indexOf("$") >= 0;
		var needCaps = isFn || (hasDollar && comp.groups > 0);
		if (e.global) setLastIndex(o, 0);

		// Fast path for non-global plain-string replacement without StringBuf/capture/fn overhead
		if (!e.global && !isFn && !hasDollar) {
			var end = findBounds(e, hs, 0, e.sticky);
			if (end < 0) {
				if (e.sticky) setLastIndex(o, 0);
				return Val.ofStr(sPtr);
			}
			var st = matchStart;
			if (e.sticky) setLastIndex(o, end);
			if (repStr.length == 0) {
				if (st == 0) return Val.ofStr(Heap.strSlice(sPtr, end, n - end));
				if (end == n) return Val.ofStr(Heap.strSlice(sPtr, 0, st));
				return Val.ofStr(Heap.concatStr(Heap.strSlice(sPtr, 0, st), Heap.strSlice(sPtr, end, n - end)));
			}
			var rp = Val.isStr(repArg) ? Val.asPtr(repArg) : Rt.toStrPtr(repArg);
			var prefix = st > 0 ? Heap.strSlice(sPtr, 0, st) : Ptr.nil();
			var suffix = end < n ? Heap.strSlice(sPtr, end, n - end) : Ptr.nil();
			var res = prefix.isNull() ? rp : Heap.concatStr(prefix, rp);
			if (!suffix.isNull()) res = Heap.concatStr(res, suffix);
			return Val.ofStr(res);
		}

		var out:StringBuf = null;
		var lastPos = 0;
		var searchPos = 0;
		var matchedAny = false;

		while (searchPos <= n) {
			var st:Int;
			var end:Int;
			var caps:Null<Array<Int>> = null;
			if (!needCaps) {
				end = findBounds(e, hs, searchPos, e.sticky);
				if (end < 0) break;
				st = matchStart;
			} else {
				caps = findCaps(e, hs, searchPos, e.sticky);
				if (caps == null) break;
				st = caps[0];
				end = caps[1];
			}
			matchedAny = true;
			if (out == null) out = new StringBuf();
			if (st > lastPos) out.addSub(hs, lastPos, st - lastPos);

			if (isFn) {
				var g = comp.groups;
				var nArgs = 1 + g + 2;
				var ca = nArgs <= 16 ? Mem.stack(128) : hxmc.unsafe.LibC.malloc((nArgs * 8 : I64));
				Mem.setI64(ca, 0, Val.ofStr(Heap.strSlice(sPtr, st, end - st)));
				for (gi in 1...(g + 1)) {
					var cs = caps[gi * 2], ce = caps[gi * 2 + 1];
					Mem.setI64(ca, gi * 8, (cs < 0 || ce < 0) ? Val.UNDEF() : Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
				}
				Mem.setI64(ca, (1 + g) * 8, Val.ofInt(st));
				Mem.setI64(ca, (2 + g) * 8, Val.ofStr(sPtr));
				var r = Rt.callJsFn(repArg, Val.UNDEF(), ca, nArgs);
				if (nArgs > 16) hxmc.unsafe.LibC.free(ca);
				if (r == Val.EXC() || Rt.hasExc) return Val.EXC();
				var rs = Rt.toStrPtr(r);
				if (Rt.hasExc) return Val.EXC();
				out.add(Heap.toHx(rs));
			} else if (!hasDollar) {
				out.add(repStr);
			} else {
				out.add(expandSubst(repStr, hs, st, end, caps, comp.groups));
			}

			lastPos = end;
			if (!e.global) {
				if (e.sticky) setLastIndex(o, end);
				break;
			}
			searchPos = (end == st) ? advanceIndex(hs, end, e.unicode) : end;
		}
		if (e.global) setLastIndex(o, 0);
		if (!matchedAny) return Val.ofStr(sPtr);
		if (lastPos < n) out.addSub(hs, lastPos, n - lastPos);
		return Val.ofStr(Heap.fromHx(out.toString()));
	}

	public static function strSplit(sPtr:Ptr, rxVal:I64, lim:Int):I64 {
		var out = Heap.newArr(0, 8, Val.ELEM_VAL, Rt.arrProto);
		if (lim == 0) return Val.ofArr(out);
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var hs = toHxCached(sPtr);
		var n = hs.length;

		if (n == 0) {
			var z = findBounds(e, hs, 0, false);
			if (z < 0) Heap.arrPush(out, Val.ofStr(sPtr));
			return Val.ofArr(out);
		}

		var p = 0;
		var q = 0;
		var pushed = 0;
		while (q < n && pushed < lim) {
			var st:Int;
			var end:Int;
			var caps:Null<Array<Int>> = null;
			if (comp.groups == 0) {
				end = findBounds(e, hs, q, false);
				if (end < 0) break;
				st = matchStart;
			} else {
				caps = findCaps(e, hs, q, false);
				if (caps == null) break;
				st = caps[0];
				end = caps[1];
			}
			if (end == p) {
				q = advanceIndex(hs, q, e.unicode);
				continue;
			}
			Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, p, st - p)));
			pushed++;
			if (pushed >= lim) return Val.ofArr(out);
			if (caps != null && comp.groups > 0) {
				for (gi in 1...(comp.groups + 1)) {
					var cs = caps[gi * 2], ce = caps[gi * 2 + 1];
					Heap.arrPush(out, (cs < 0 || ce < 0) ? Val.UNDEF() : Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
					pushed++;
					if (pushed >= lim) return Val.ofArr(out);
				}
			}
			p = end;
			q = end;
		}
		if (pushed < lim) Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, p, n - p)));
		return Val.ofArr(out);
	}
}
