package helder.js;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.RegexJit;
import helder.js.Regex.Compiled;
import helder.js.RegexParser;
import helder.js.RegexParser.RegexSyntax;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

@:hxmc.c @:hxmc.fast extern class RxMemChr {
	public static function memchr(s:Ptr, c:Int, n:I64):Ptr;
}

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
	reqLitPtr:Ptr,
	reqLitLen:Int,
	reqLitScanOff:Int,
	litOnlyPtr:Ptr,
	litOnlyLen:Int,
	litOnlyScanOff:Int,
	litOnlyAnchor:Bool,
	jitEntry:Ptr,
	jitState:Int,
	jitHits:Int,
	firstByte:Int,
	firstLut:Ptr,
}

// Fast RegExp runtime for the engine, backed by Helder's SIMD-accelerated Regex engine.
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
	static var rxShapeId:Int = 0;
	static var matchPropsShape:Ptr = Ptr.nil();
	static var matchPropsShapeId:Int = 0;

	// 256-entry direct-mapped Str* -> Haxe String cache (cleared on every GC!)
	static inline var STR_CACHE_SIZE = 256;
	static inline var STR_CACHE_MASK = 255;
	static var strCachePtrs:Array<Ptr> = null;
	static var strCacheVals:Array<String> = null;

	// 1024-entry direct-mapped (patPtr, flagsPtr) -> rxId cache for makeFromVals (cleared on every GC!)
	static inline var RX_PTR_CACHE_SIZE = 1024;
	static inline var RX_PTR_CACHE_MASK = 1023;
	static var rxCachePat:Array<Ptr> = null;
	static var rxCacheFlg:Array<Ptr> = null;
	static var rxCacheId:Array<Int> = null;

	public static function clearStrCache() {
		var nilP = Ptr.nil();
		if (strCachePtrs != null) {
			for (i in 0...STR_CACHE_SIZE) {
				strCachePtrs[i] = nilP;
				strCacheVals[i] = null;
			}
		}
		if (rxCachePat != null) {
			for (i in 0...RX_PTR_CACHE_SIZE) {
				rxCachePat[i] = nilP;
				rxCacheId[i] = -1;
			}
		}
	}

	static function toHxCached(sPtr:Ptr):String {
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

		// Pre-built 1-slot compact shape for RegExp instances (slot 0 = lastIndex)
		rxShape = Heap.shapeAdd(Heap.rootShape2, sLastIndex);
		rxShapeId = Mem.getI32(rxShape, Val.SH_ID);
		// Pre-built 2-slot shape for match array extra props (slot 0 = index, slot 1 = input)
		matchPropsShape = Heap.shapeAdd(Heap.shapeAdd(Heap.rootShape2, sIndex), sInput);
		matchPropsShapeId = Mem.getI32(matchPropsShape, Val.SH_ID);
		// Their slots are written directly (lastIndex, match index and input): no tracked field types
		Heap.setFieldType(rxShapeId, Heap.FT_GENERIC);
		Heap.setFieldType(Mem.getI32(Mem.getPtr(matchPropsShape, Val.SH_PARENT), Val.SH_ID), Heap.FT_GENERIC);
		Heap.setFieldType(matchPropsShapeId, Heap.FT_GENERIC);
		strCachePtrs = [for (_ in 0...STR_CACHE_SIZE) Ptr.nil()];
		strCacheVals = [for (_ in 0...STR_CACHE_SIZE) null];
		rxCachePat = [for (_ in 0...RX_PTR_CACHE_SIZE) Ptr.nil()];
		rxCacheFlg = [for (_ in 0...RX_PTR_CACHE_SIZE) Ptr.nil()];
		rxCacheId = [for (_ in 0...RX_PTR_CACHE_SIZE) -1];

		regExpProto = Val.ofObj(Heap.newObj(Rt.objProto));
		var rp = Val.asPtr(regExpProto);
		inline function addM(name:String, bid:Int, arity:Int) {
			var k = Heap.internHx(name);
			Rt.objSetOwn(rp, k, Rt.nativeFn(name, bid, arity));
			Rt.markNonEnum(regExpProto, k);
		}
		addM("exec", Rt.B_RX_EXEC, 1);
		addM("test", Rt.B_RX_TEST, 1);
		addM("toString", Rt.B_RX_TOSTRING, 0);
		addM("compile", Rt.B_RX_COMPILE, 2);

		var rxCtor = Rt.makeNativeFn(Rt.B_RX_CTOR, 2);
		Rt.defineCtorProto(rxCtor, regExpProto);
		Rt.defineSpecies(rxCtor);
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
			if (cur.length >= 1 && (bestLit == null || cur.length > bestLit.length)) {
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

	static function isAnchorStartLitOnly(n:helder.js.RegexParser.RxNode):Bool {
		return switch n {
			case RSeq(items) if (items.length >= 2):
				switch items[0] {
					case RStart(false):
						for (i in 1...items.length) {
							switch items[i] {
								case RChar(c) if (c < 256):
								case _: return false;
							}
						}
						true;
					case _: false;
				}
			case _: false;
		};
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
		var reqLitPtr = Ptr.nil();
		var reqLitLen = 0;
		if (reqLit != null && reqLit.length >= 1) {
			var allL1 = true;
			for (i in 0...reqLit.length) if (StringTools.fastCodeAt(reqLit, i) >= 256) { allL1 = false; break; }
			if (allL1) {
				reqLitLen = reqLit.length;
				reqLitPtr = Heap.rawCalloc(reqLitLen);
				for (i in 0...reqLitLen) Mem.setI8(reqLitPtr, i, StringTools.fastCodeAt(reqLit, i));
			}
		}
		var litOnlyPtr = Ptr.nil();
		var litOnlyLen = 0;
		var litOnlyAnchor = false;
		if (comp.literalOnly && comp.prefix != null && comp.prefix.length >= 1) {
			var allL1 = true;
			for (i in 0...comp.prefix.length) if (StringTools.fastCodeAt(comp.prefix, i) >= 256) { allL1 = false; break; }
			if (allL1) {
				litOnlyLen = comp.prefix.length;
				litOnlyPtr = Heap.rawCalloc(litOnlyLen);
				for (i in 0...litOnlyLen) Mem.setI8(litOnlyPtr, i, StringTools.fastCodeAt(comp.prefix, i));
			}
		} else if (comp.anchor == 1 && comp.groups == 0 && (bits & BIT_UNICODE) == 0
			&& canonFlags.indexOf("i") < 0 && canonFlags.indexOf("m") < 0
			&& comp.prefix != null && comp.prefix.length >= 1) {
			var parsed = RegexParser.parse(source, canonFlags);
			if (isAnchorStartLitOnly(parsed.program)) {
				var allL1 = true;
				for (i in 0...comp.prefix.length) if (StringTools.fastCodeAt(comp.prefix, i) >= 256) { allL1 = false; break; }
				if (allL1) {
					litOnlyLen = comp.prefix.length;
					litOnlyPtr = Heap.rawCalloc(litOnlyLen);
					for (i in 0...litOnlyLen) Mem.setI8(litOnlyPtr, i, StringTools.fastCodeAt(comp.prefix, i));
					litOnlyAnchor = true;
				}
			}
		}
		var firstByte = -1;
		var firstLut = Ptr.nil();
		if (comp.prefix != null && comp.prefix.length > 0) {
			var fc = StringTools.fastCodeAt(comp.prefix, 0);
			if (fc < 256) firstByte = fc;
		} else if (comp.ascii != null && comp.highMode == 0) {
			var cnt = 0, single = -1;
			for (c in 0...128) if (comp.ascii[c]) { cnt++; single = c; }
			if (cnt == 1) firstByte = single;
			else if (cnt > 0 && cnt < 128) {
				firstLut = Heap.rawCalloc(256);
				for (c in 0...128) if (comp.ascii[c]) Mem.setI8(firstLut, c, 1);
			}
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
			reqLitPtr: reqLitPtr,
			reqLitLen: reqLitLen,
			reqLitScanOff: pickRareOff(reqLitPtr, reqLitLen),
			litOnlyPtr: litOnlyPtr,
			litOnlyLen: litOnlyLen,
			litOnlyScanOff: pickRareOff(litOnlyPtr, litOnlyLen),
			litOnlyAnchor: litOnlyAnchor,
			jitEntry: Ptr.nil(),
			jitState: 0,
			jitHits: 0,
			firstByte: firstByte,
			firstLut: firstLut,
		};
		var id = rxPool.length;
		rxPool.push(entry);
		bySource.set(source, id);
		return id;
	}

	static function byteRarity(b:Int):Int {
		// Higher = rarer in typical JS/HTML/English text (scanned first by SIMD memchr)
		if (b == 32 || b == 10 || b == 9) return 1; // whitespace
		if (b == 101 || b == 116 || b == 97 || b == 111 || b == 105 || b == 110 || b == 115 || b == 114) return 2; // e t a o i n s r
		if (b == 34 || b == 39 || b == 47 || b == 60 || b == 62 || b == 61 || b == 45 || b == 46 || b == 44) return 3; // " ' / < > = - . ,
		if (b >= 97 && b <= 122) return 4; // other lowercase
		if (b >= 48 && b <= 57) return 5; // digits
		if (b >= 65 && b <= 90) return 7; // uppercase
		return 8; // rare punctuation / non-ASCII
	}

	static function pickRareOff(p:Ptr, len:Int):Int {
		if (p.isNull() || len <= 1) return 0;
		var bestOff = 0;
		var bestScore = byteRarity(Mem.getU8(p, 0));
		for (i in 1...len) {
			var sc = byteRarity(Mem.getU8(p, i));
			if (sc > bestScore) { bestScore = sc; bestOff = i; }
		}
		return bestOff;
	}

	static inline function makeFromId(id:Int):I64 {
		var o = Heap.newObjWithShape(regExpProto, rxShape, rxShapeId);
		Mem.setI64(o, Val.OBJ_INLINE, Val.ofInt(0)); // slot 0 = lastIndex
		if (id < RX_ID_OVERFLOW) {
			Mem.setI16(o, -2, OBJ_FLAG_REGEXP | (id << 3));
		} else {
			Mem.setI16(o, -2, 1 | OBJ_FLAG_REGEXP | (RX_ID_OVERFLOW << 3));
			Heap.markSlabHasExt(o);
			rxOverflow.set(Std.string(o.toI64()), id);
		}
		return Val.ofObj(o);
	}

	public static function makeFromHx(source:String, flags:String):I64 {
		var id = compilePattern(source, flags);
		if (id < 0) return Val.EXC();
		return makeFromId(id);
	}

	public static function makeFromVals(patVal:I64, flagsVal:I64):I64 {
		// Fast pointer-identity cache for string literal patterns (skips toHx + StringMap hashing!)
		if (Val.isStr(patVal) && (flagsVal == Val.UNDEF() || Val.isStr(flagsVal)) && rxCachePat != null) {
			var pp = Val.asPtr(patVal);
			var fp = flagsVal == Val.UNDEF() ? Ptr.nil() : Val.asPtr(flagsVal);
			var h = ((pp.toI64() >>> 4) ^ (fp.toI64() >>> 2)).toInt() & RX_PTR_CACHE_MASK;
			if (rxCachePat[h] == pp && rxCacheFlg[h] == fp) {
				var cid = rxCacheId[h];
				if (cid >= 0) return makeFromId(cid);
			}
			var source = Heap.toHx(pp);
			var flags = fp.isNull() ? "" : Heap.toHx(fp);
			var id = compilePattern(source, flags);
			if (id < 0) return Val.EXC();
			rxCachePat[h] = pp;
			rxCacheFlg[h] = fp;
			rxCacheId[h] = id;
			return makeFromId(id);
		}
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
			Heap.markSlabHasExt(o);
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

	static function getLastIndex(o:Ptr):Int {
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

	static function setLastIndex(o:Ptr, idx:Int) {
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
				{ var sv = Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)); Mem.setI64(data, i * 8, sv); Heap.writeBarrierVal(arr, sv); }
			}
		}
		var pr = Heap.newObjWithShape(Val.NULL(), matchPropsShape, matchPropsShapeId);
		Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(matcher.capStart()));
		Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
		Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Heap.writeBarrierVal(arr, Val.ofObj(pr));
		Mem.setI32(arr, Val.ARR_FLAGS, 1);
		return Val.ofArr(arr);
	}

	static function buildMatchArr(sPtr:Ptr, hs:String, start:Int, end:Int, caps:Null<Array<Int>>, groups:Int):I64 {
		var count = groups + 1;
		var arr = Heap.newArr(count, count, Val.ELEM_VAL, Rt.arrProto);
		var data = Mem.getPtr(arr, Val.ARR_DATA);
		if (caps == null) {
			{ var sv = Val.ofStr(Heap.strSlice(sPtr, start, end - start)); Mem.setI64(data, 0, sv); Heap.writeBarrierVal(arr, sv); }
		} else {
			for (i in 0...count) {
				var cs = caps[i * 2];
				var ce = caps[i * 2 + 1];
				if (cs < 0 || ce < 0) {
					Mem.setI64(data, i * 8, Val.UNDEF());
				} else {
					{ var sv = Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)); Mem.setI64(data, i * 8, sv); Heap.writeBarrierVal(arr, sv); }
				}
			}
		}
		var pr = Heap.newObjWithShape(Val.NULL(), matchPropsShape, matchPropsShapeId);
		Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(start));
		Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
		Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Heap.writeBarrierVal(arr, Val.ofObj(pr));
		Mem.setI32(arr, Val.ARR_FLAGS, 1);
		return Val.ofArr(arr);
	}

	static var repScratch:Ptr = Ptr.nil();
	static var repScratchCap:Int = 0;

	static function hasByte(p:Ptr, len:Int, b:Int):Bool {
		var i = 0;
		while (i < len) {
			if (Mem.getU8(p, i) == b) return true;
			i++;
		}
		return false;
	}

	static function ensureRepScratch(need:Int):Ptr {
		if (need > repScratchCap) {
			var nc = repScratchCap == 0 ? 4096 : repScratchCap * 2;
			while (nc < need) nc *= 2;
			if (!repScratch.isNull()) hxmc.unsafe.LibC.free(repScratch);
			repScratch = hxmc.unsafe.LibC.malloc((nc : I64));
			repScratchCap = nc;
		}
		return repScratch;
	}

	static function findLitLatin1(data:Ptr, n:Int, lit:Ptr, litLen:Int, from:Int, scanOff:Int = 0):Int {
		if (from + litLen > n) return -1;
		if (litLen == 1) {
			var p = RxMemChr.memchr(data.add(from), Mem.getU8(lit, 0), ((n - from) : I64));
			return p.isNull() ? -1 : (p.toI64() - data.toI64()).toInt();
		}
		var bScan = Mem.getU8(lit, scanOff);
		var b0 = Mem.getU8(lit, 0);
		var lastIdx = litLen - 1;
		var bLast = Mem.getU8(lit, lastIdx);
		var pos = from;
		var lim = n - litLen;
		while (pos <= lim) {
			var p = RxMemChr.memchr(data.add(pos + scanOff), bScan, ((lim - pos + 1) : I64));
			if (p.isNull()) return -1;
			pos = (p.toI64() - data.toI64()).toInt() - scanOff;
			if (Mem.getU8(data, pos) == b0 && Mem.getU8(data, pos + lastIdx) == bLast) {
				if (litLen == 2) return pos;
				if (litLen == 3) {
					if (Mem.getU8(data, pos + 1) == Mem.getU8(lit, 1)) return pos;
				} else if (litLen == 4) {
					if (Mem.getI32(data, pos) == Mem.getI32(lit, 0)) return pos;
				} else if (hxmc.unsafe.LibC.memcmp(data.add(pos), lit, (litLen : I64)) == 0) {
					return pos;
				}
			}
			pos++;
		}
		return -1;
	}

	static function findLitU16(data:Ptr, n:Int, lit:Ptr, litLen:Int, from:Int):Int {
		if (from + litLen > n) return -1;
		var lastIdx = litLen - 1;
		var bLast = Mem.getU8(lit, lastIdx);
		var bytePos = (from + lastIdx) << 1;
		var byteLim = n << 1;
		while (bytePos < byteLim) {
			var p = RxMemChr.memchr(data.add(bytePos), bLast, ((byteLim - bytePos) : I64));
			if (p.isNull()) return -1;
			var off = (p.toI64() - data.toI64()).toInt();
			if ((off & 1) == 0 && Mem.getU8(data, off + 1) == 0) {
				var pos = (off >>> 1) - lastIdx;
				if (litLen == 1) return pos;
				var ok = true;
				var k = 0;
				while (k < lastIdx) {
					if (Mem.getU16(data, (pos + k) << 1) != Mem.getU8(lit, k)) { ok = false; break; }
					k++;
				}
				if (ok) return pos;
				bytePos = off + 2;
			} else {
				bytePos = off + 1;
			}
		}
		return -1;
	}

	static function u16CanReject(e:RxEntry, sPtr:Ptr, from:Int):Bool {
		if (!Heap.strIsU16(sPtr) || e.sticky || e.ignoreCase) return false;
		var n = Heap.strLen(sPtr);
		var data = sPtr.add(Val.STR_DATA);
		if (e.litOnlyLen >= 1) {
			var ll = e.litOnlyLen;
			if (e.litOnlyAnchor) {
				if (from > 0 || ll > n) return true;
				for (k in 0...ll) if (Mem.getU16(data, k << 1) != Mem.getU8(e.litOnlyPtr, k)) return true;
				return false;
			}
			return findLitU16(data, n, e.litOnlyPtr, ll, from) < 0;
		}
		if (e.reqLitLen >= 1) {
			return findLitU16(data, n, e.reqLitPtr, e.reqLitLen, from) < 0;
		}
		return false;
	}

	// Fast native JIT search on Latin-1 Str* (returns 1=match in RegexJit.capsBuf, 0=no match, -1=fallback).
	static function findJitLatin1(e:RxEntry, sPtr:Ptr, from:Int, sticky:Bool):Int {
		if (Heap.strIsU16(sPtr)) return -1;
		var n = Heap.strLen(sPtr);
		if (from > n) return 0;
		var data = sPtr.add(Val.STR_DATA);
		// 1) Pure literal regex fast path using hardware SIMD memchr + memcmp (zero JIT call overhead!)
		if (e.litOnlyLen > 0) {
			var ll = e.litOnlyLen;
			if (e.litOnlyAnchor) {
				if (from > 0 || ll > n) return 0;
				if (Mem.getU8(data, 0) != Mem.getU8(e.litOnlyPtr, 0)) return 0;
				if (ll > 1 && hxmc.unsafe.LibC.memcmp(data.add(1), e.litOnlyPtr.add(1), ((ll - 1) : I64)) != 0) return 0;
				if (RegexJit.capsBuf.isNull()) RegexJit.ensureBufs();
				Mem.setI32(RegexJit.capsBuf, 0, 0);
				Mem.setI32(RegexJit.capsBuf, 4, ll);
				return 1;
			}
			if (sticky) {
				if (from + ll > n) return 0;
				if (Mem.getU8(data, from) != Mem.getU8(e.litOnlyPtr, 0)) return 0;
				if (ll > 1 && hxmc.unsafe.LibC.memcmp(data.add(from + 1), e.litOnlyPtr.add(1), ((ll - 1) : I64)) != 0) return 0;
				if (RegexJit.capsBuf.isNull()) RegexJit.ensureBufs();
				Mem.setI32(RegexJit.capsBuf, 0, from);
				Mem.setI32(RegexJit.capsBuf, 4, from + ll);
				return 1;
			}
			var pos = findLitLatin1(data, n, e.litOnlyPtr, ll, from, e.litOnlyScanOff);
			if (pos < 0) return 0;
			if (RegexJit.capsBuf.isNull()) RegexJit.ensureBufs();
			Mem.setI32(RegexJit.capsBuf, 0, pos);
			Mem.setI32(RegexJit.capsBuf, 4, pos + ll);
			return 1;
		}
		// 2) Anchored `^` + known firstByte fast rejection (e.g. `/^ba/.exec(s)` — 2 instructions!)
		var comp = e.compiled;
		if (!sticky && comp.anchor == 1) {
			if (from > 0) return 0;
			if (e.firstByte >= 0 && (n == 0 || Mem.getU8(data, 0) != e.firstByte)) return 0;
		}
		if (e.jitState < 0) return -1;
		if (e.jitState == 0) {
			e.jitHits++;
			if (e.jitHits < 2) return -1;
			var ent = RegexJit.compile(comp.matcher, comp.anchor, e.firstByte, e.firstLut);
			if (ent.isNull()) { e.jitState = -1; return -1; }
			e.jitEntry = ent;
			e.jitState = 1;
		}
		var startK = from;
		if (!sticky) {
			// 3) Mandatory literal prefilter (SIMD memchr!) — skips huge non-matching chunks in ns!
			if (e.reqLitLen >= 1) {
				var lp = findLitLatin1(data, n, e.reqLitPtr, e.reqLitLen, from, e.reqLitScanOff);
				if (lp < 0) return 0;
				if (e.reqMaxBefore >= 0 && lp - e.reqMaxBefore > startK) startK = lp - e.reqMaxBefore;
			} else if (e.firstByte >= 0 && n - from >= 16) {
				var p = RxMemChr.memchr(data.add(from), e.firstByte, ((n - from) : I64));
				if (p.isNull()) return 0;
				startK = (p.toI64() - data.toI64()).toInt();
			}
		}
		return RegexJit.run(e.jitEntry, data, n, startK, sticky);
	}

	static inline function sliceLatin1Fast(sPtr:Ptr, sLen:Int, cs:Int, len:Int):I64 {
		return if (len <= 0) Val.ofStr(Heap.emptyStr)
		else if (cs == 0 && len == sLen) Val.ofStr(sPtr)
		else if (len == 1) {
			var ch = Mem.getU8(sPtr, Val.STR_DATA + cs);
			Val.ofStr((ch < 128 && !Heap.ascii1.isNull()) ? Mem.getPtr(Heap.ascii1, ch * 8) : Heap.makeStrBytes(sPtr.add(Val.STR_DATA + cs), 1));
		} else Val.ofStr(Heap.makeStrBytes(sPtr.add(Val.STR_DATA + cs), len));
	}

	static function buildMatchArrJit(sPtr:Ptr, groups:Int):I64 {
		var count = groups + 1;
		var sLen = Heap.strLen(sPtr);
		var cap0 = RegexJit.capAt(0);
		var arr:Ptr;
		var data:Ptr;
		if (count == 1) {
			var v0 = sliceLatin1Fast(sPtr, sLen, cap0, RegexJit.capAt(1) - cap0);
			var pr = Heap.newObjWithShape(Val.NULL(), matchPropsShape, matchPropsShapeId);
			Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(cap0));
			Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
			arr = Heap.allocGc(Val.ARR_SIZE, Val.GC_ARR);
			data = arr.add(Val.ARR_INLINE);
			Mem.setI32(arr, Val.ARR_LEN, 1);
			Mem.setI32(arr, Val.ARR_CAP, Val.ARR_INLINE_VAL_CAP);
			Mem.setI32(arr, Val.ARR_KIND, Val.ELEM_VAL);
			Mem.setI32(arr, Val.ARR_FLAGS, 1);
			Mem.setPtr(arr, Val.ARR_DATA, data);
			Mem.setI64(arr, Val.ARR_PROTO, Rt.arrProto);
			Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Heap.writeBarrierVal(arr, Val.ofObj(pr));
			Mem.setI64(data, 0, v0);
			return Val.ofArr(arr);
		}
		if (count <= Val.ARR_INLINE_VAL_CAP) {
			arr = Heap.allocGc(Val.ARR_SIZE, Val.GC_ARR);
			data = arr.add(Val.ARR_INLINE);
			Mem.setI32(arr, Val.ARR_LEN, 0);
			Mem.setI32(arr, Val.ARR_CAP, Val.ARR_INLINE_VAL_CAP);
			Mem.setI32(arr, Val.ARR_KIND, Val.ELEM_VAL);
			Mem.setI32(arr, Val.ARR_FLAGS, 1);
			Mem.setPtr(arr, Val.ARR_DATA, data);
			Mem.setI64(arr, Val.ARR_PROTO, Rt.arrProto);
			Mem.setPtr(arr, Val.ARR_PROPS, Ptr.nil());
		} else {
			arr = Heap.newArr(count, count, Val.ELEM_VAL, Rt.arrProto);
			data = Mem.getPtr(arr, Val.ARR_DATA);
			Mem.setI32(arr, Val.ARR_FLAGS, 1);
		}
		for (i in 0...count) {
			var cs = RegexJit.capAt(i * 2);
			var ce = RegexJit.capAt(i * 2 + 1);
			var v = (cs < 0 || ce < 0) ? Val.UNDEF() : sliceLatin1Fast(sPtr, sLen, cs, ce - cs);
			Mem.setI64(data, i * 8, v);
			if (count <= Val.ARR_INLINE_VAL_CAP) Mem.setI32(arr, Val.ARR_LEN, i + 1);
		}
		var pr = Heap.newObjWithShape(Val.NULL(), matchPropsShape, matchPropsShapeId);
		Mem.setI64(pr, Val.OBJ_INLINE, Val.ofInt(cap0));
		Mem.setI64(pr, Val.OBJ_INLINE + 8, Val.ofStr(sPtr));
		Mem.setPtr(arr, Val.ARR_PROPS, pr);
		Heap.writeBarrierVal(arr, Val.ofObj(pr));
		Heap.writeBarrier(arr);
		return Val.ofArr(arr);
	}

	public static function exec(self:I64, arg0:I64):I64 {
		if (!isRegExp(self)) return Rt.throwError("TypeError", "Method RegExp.prototype.exec called on incompatible receiver");
		var sPtr = Heap.flat(Rt.toStrPtr(arg0));
		if (Rt.hasExc) return Val.EXC();
		var o = Val.asPtr(self);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var from = (e.global || e.sticky) ? getLastIndex(o) : 0;
		var jr = findJitLatin1(e, sPtr, from, e.sticky);
		if (jr == 0) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.NULL();
		}
		if (jr == 1) {
			if (e.global || e.sticky) setLastIndex(o, RegexJit.capAt(1));
			return buildMatchArrJit(sPtr, comp.groups);
		}
		if (u16CanReject(e, sPtr, from)) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.NULL();
		}
		var hs = toHxCached(sPtr);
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
		var sPtr = Heap.flat(Rt.toStrPtr(arg0));
		if (Rt.hasExc) return Val.EXC();
		var o = Val.asPtr(self);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var from = (e.global || e.sticky) ? getLastIndex(o) : 0;
		var jr = findJitLatin1(e, sPtr, from, e.sticky);
		if (jr == 0) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.FALSE();
		}
		if (jr == 1) {
			if (e.global || e.sticky) setLastIndex(o, RegexJit.capAt(1));
			return Val.TRUE();
		}
		if (u16CanReject(e, sPtr, from)) {
			if (e.global || e.sticky) setLastIndex(o, 0);
			return Val.FALSE();
		}
		var hs = toHxCached(sPtr);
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
		sPtr = Heap.flat(sPtr);
		var rxVal = isRegExp(rxArg) ? rxArg : makeFromVals(rxArg, Val.UNDEF());
		if (rxVal == Val.EXC()) return Val.EXC();
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		if (!e.global) return exec(rxVal, Val.ofStr(sPtr));
		var n = Heap.strLen(sPtr);
		var isLat1 = (Mem.getI32(sPtr, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0;
		var hs:String = null;
		setLastIndex(o, 0);
		if (!isLat1 && u16CanReject(e, sPtr, 0)) return Val.NULL();
		var out = Heap.newArr(0, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, Rt.arrProto);
		var pos = 0;
		var found = false;
		while (pos <= n) {
			var st:Int;
			var end:Int;
			var jr = isLat1 ? findJitLatin1(e, sPtr, pos, e.sticky) : -1;
			if (jr == 0) break;
			else if (jr == 1) {
				st = RegexJit.capAt(0);
				end = RegexJit.capAt(1);
			} else {
				if (hs == null) hs = toHxCached(sPtr);
				end = findBounds(e, hs, pos, e.sticky);
				if (end < 0) break;
				st = matchStart;
			}
			found = true;
			Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, st, end - st)));
			if (end == st) {
				if (isLat1) pos = end + 1;
				else { if (hs == null) hs = toHxCached(sPtr); pos = advanceIndex(hs, end, e.unicode); }
			} else {
				pos = end;
			}
		}
		setLastIndex(o, 0);
		return found ? Val.ofArr(out) : Val.NULL();
	}

	public static function strSearch(sPtr:Ptr, rxArg:I64):I64 {
		sPtr = Heap.flat(sPtr);
		var rxVal = isRegExp(rxArg) ? rxArg : makeFromVals(rxArg, Val.UNDEF());
		if (rxVal == Val.EXC()) return Val.EXC();
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		if ((Mem.getI32(sPtr, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0) {
			var jr = findJitLatin1(e, sPtr, 0, e.sticky);
			if (jr == 0) return Val.ofInt(-1);
			if (jr == 1) return Val.ofInt(RegexJit.capAt(0));
		} else if (u16CanReject(e, sPtr, 0)) {
			return Val.ofInt(-1);
		}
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

	static function appendRepTemplateLatin1(sData:Ptr, n:Int, repData:Ptr, repLen:Int, st:Int, end:Int, groups:Int, outPos:Int):Int {
		var i = 0;
		while (i < repLen) {
			var ch = Mem.getU8(repData, i);
			if (ch == 36 && i + 1 < repLen) {
				var c2 = Mem.getU8(repData, i + 1);
				if (c2 == 36) { // $$
					var buf = ensureRepScratch(outPos + 1);
					Mem.setI8(buf, outPos++, 36);
					i += 2;
					continue;
				} else if (c2 == 38) { // $&
					var ml = end - st;
					if (ml > 0) {
						var buf = ensureRepScratch(outPos + ml);
						hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(st), (ml : I64));
						outPos += ml;
					}
					i += 2;
					continue;
				} else if (c2 == 96) { // $`
					if (st > 0) {
						var buf = ensureRepScratch(outPos + st);
						hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData, (st : I64));
						outPos += st;
					}
					i += 2;
					continue;
				} else if (c2 == 39) { // $'
					var tl = n - end;
					if (tl > 0) {
						var buf = ensureRepScratch(outPos + tl);
						hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(end), (tl : I64));
						outPos += tl;
					}
					i += 2;
					continue;
				} else if (c2 >= 48 && c2 <= 57 && groups > 0) { // $1..$99
					var d1 = c2 - 48;
					var idx = d1;
					var consumed = 2;
					if (i + 2 < repLen) {
						var c3 = Mem.getU8(repData, i + 2);
						if (c3 >= 48 && c3 <= 57) {
							var two = d1 * 10 + (c3 - 48);
							if (two >= 1 && two <= groups) { idx = two; consumed = 3; }
						}
					}
					if (idx >= 1 && idx <= groups) {
						var cs = RegexJit.capAt(idx * 2);
						var ce = RegexJit.capAt(idx * 2 + 1);
						if (cs >= 0 && ce > cs) {
							var gl = ce - cs;
							var buf = ensureRepScratch(outPos + gl);
							hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(cs), (gl : I64));
							outPos += gl;
						}
						i += consumed;
						continue;
					}
				}
			}
			var runStart = i;
			i++;
			while (i < repLen && Mem.getU8(repData, i) != 36) i++;
			var rl = i - runStart;
			var buf = ensureRepScratch(outPos + rl);
			if (rl == 1) Mem.setI8(buf, outPos++, ch)
			else { hxmc.unsafe.LibC.memcpy(buf.add(outPos), repData.add(runStart), (rl : I64)); outPos += rl; }
		}
		return outPos;
	}

	public static function strReplace(sPtr:Ptr, rxVal:I64, repArg:I64):I64 {
		sPtr = Heap.flat(sPtr);
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var isFn = Val.isFn(repArg);
		// Fast zero-StringBuf, zero-toHx Latin-1 replacement path (both global and non-global!)
		if (!isFn && !Heap.strIsU16(sPtr)) {
			var repPtr = Heap.flat(Val.isStr(repArg) ? Val.asPtr(repArg) : Rt.toStrPtr(repArg));
			if (Rt.hasExc) return Val.EXC();
			if (!Heap.strIsU16(repPtr)) {
				var repLen = Heap.strLen(repPtr);
				var repData = repPtr.add(Val.STR_DATA);
				// Fast non-global `$1`..`$9` single-capture replacement (e.g. trim regexes!)
				if (!e.global && repLen == 2 && Mem.getU8(repData, 0) == 36) {
					var g = Mem.getU8(repData, 1) - 48;
					if (g >= 1 && g <= 9 && g <= comp.groups) {
						var jr = findJitLatin1(e, sPtr, 0, e.sticky);
						if (jr == 0) {
							if (e.sticky) setLastIndex(o, 0);
							return Val.ofStr(sPtr);
						}
						if (jr == 1) {
							var st = RegexJit.capAt(0), end = RegexJit.capAt(1);
							if (e.sticky) setLastIndex(o, end);
							var cs = RegexJit.capAt(g * 2), ce = RegexJit.capAt(g * 2 + 1);
							var gl = (cs >= 0 && ce >= cs) ? (ce - cs) : 0;
							var n = Heap.strLen(sPtr);
							if (st == 0 && end == n) return Val.ofStr(gl == 0 ? Heap.allocStr(0) : Heap.strSlice(sPtr, cs, gl));
							var sData = sPtr.add(Val.STR_DATA);
							var outStr = Heap.allocStr(st + gl + (n - end));
							var dst = outStr.add(Val.STR_DATA);
							if (st > 0) hxmc.unsafe.LibC.memcpy(dst, sData, (st : I64));
							if (gl > 0) hxmc.unsafe.LibC.memcpy(dst.add(st), sData.add(cs), (gl : I64));
							if (end < n) hxmc.unsafe.LibC.memcpy(dst.add(st + gl), sData.add(end), ((n - end) : I64));
							return Val.ofStr(outStr);
						}
					}
				}
				var hasDollar = repLen > 0 && hasByte(repData, repLen, 36);
				if (!hasDollar) {
					var n = Heap.strLen(sPtr);
					var sData = sPtr.add(Val.STR_DATA);
					if (e.global) setLastIndex(o, 0);
					// Ultra-fast direct literal global replace (bypasses findJitLatin1 / capsBuf per match!)
					if (e.global && e.litOnlyLen > 0 && !e.litOnlyAnchor && !e.sticky) {
						var ll = e.litOnlyLen;
						var soff = e.litOnlyScanOff;
						var pos = findLitLatin1(sData, n, e.litOnlyPtr, ll, 0, soff);
						if (pos < 0) return Val.ofStr(sPtr);
						var nextPos = findLitLatin1(sData, n, e.litOnlyPtr, ll, pos + ll, soff);
						// Single-match fast path: write directly to outStr (avoids double-copy through repScratch!)
						if (nextPos < 0) {
							var end = pos + ll;
							var outLen = pos + repLen + (n - end);
							if (outLen == 0) return Val.ofStr(Heap.emptyStr);
							var outStr = Heap.allocStr(outLen);
							var dst = outStr.add(Val.STR_DATA);
							if (pos > 0) hxmc.unsafe.LibC.memcpy(dst, sData, (pos : I64));
							if (repLen > 0) hxmc.unsafe.LibC.memcpy(dst.add(pos), repData, (repLen : I64));
							if (end < n) hxmc.unsafe.LibC.memcpy(dst.add(pos + repLen), sData.add(end), ((n - end) : I64));
							return Val.ofStr(outStr);
						}
						var buf = ensureRepScratch(n + repLen + 64);
						var outPos = 0;
						var lastPos = 0;
						while (pos >= 0) {
							var gap = pos - lastPos;
							var need = outPos + gap + repLen;
							if (need > repScratchCap) buf = ensureRepScratch(need);
							if (gap > 0) { hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(lastPos), (gap : I64)); outPos += gap; }
							if (repLen > 0) { hxmc.unsafe.LibC.memcpy(buf.add(outPos), repData, (repLen : I64)); outPos += repLen; }
							lastPos = pos + ll;
							pos = nextPos;
							nextPos = pos >= 0 ? findLitLatin1(sData, n, e.litOnlyPtr, ll, pos + ll, soff) : -1;
						}
						var tail = n - lastPos;
						var outStr = Heap.allocStr(outPos + tail);
						var dst = outStr.add(Val.STR_DATA);
						if (outPos > 0) hxmc.unsafe.LibC.memcpy(dst, buf, (outPos : I64));
						if (tail > 0) hxmc.unsafe.LibC.memcpy(dst.add(outPos), sData.add(lastPos), (tail : I64));
						return Val.ofStr(outStr);
					}
					var jr = findJitLatin1(e, sPtr, 0, e.sticky);
					if (jr == 0) {
						if (e.sticky) setLastIndex(o, 0);
						return Val.ofStr(sPtr);
					}
					if (jr == 1) {
						var st = RegexJit.capAt(0);
						var end = RegexJit.capAt(1);
						if (!e.global) {
							if (e.sticky) setLastIndex(o, end);
							var outLen = st + repLen + (n - end);
							if (outLen == 0) return Val.ofStr(Heap.emptyStr);
							var outStr = Heap.allocStr(outLen);
							var dst = outStr.add(Val.STR_DATA);
							if (st > 0) hxmc.unsafe.LibC.memcpy(dst, sData, (st : I64));
							if (repLen > 0) hxmc.unsafe.LibC.memcpy(dst.add(st), repData, (repLen : I64));
							if (end < n) hxmc.unsafe.LibC.memcpy(dst.add(st + repLen), sData.add(end), ((n - end) : I64));
							return Val.ofStr(outStr);
						}
						// Single-match fast path for global regex replace (avoids double-copy through repScratch!)
						var nextSearch = (end == st) ? (end + 1) : end;
						var jrNext = nextSearch <= n ? findJitLatin1(e, sPtr, nextSearch, e.sticky) : 0;
						if (jrNext == 0) {
							var outLen = st + repLen + (n - end);
							if (outLen == 0) return Val.ofStr(Heap.emptyStr);
							var outStr = Heap.allocStr(outLen);
							var dst = outStr.add(Val.STR_DATA);
							if (st > 0) hxmc.unsafe.LibC.memcpy(dst, sData, (st : I64));
							if (repLen > 0) hxmc.unsafe.LibC.memcpy(dst.add(st), repData, (repLen : I64));
							if (end < n) hxmc.unsafe.LibC.memcpy(dst.add(st + repLen), sData.add(end), ((n - end) : I64));
							return Val.ofStr(outStr);
						}
						// Global Latin-1 replace into scratch buffer
						if (jrNext > 0) {
							var buf = ensureRepScratch(n + repLen + 64);
							var outPos = 0;
							var lastPos = 0;
							var fellBack = false;
							var st2 = RegexJit.capAt(0);
							var end2 = RegexJit.capAt(1);
							// First match
							if (st > 0) { hxmc.unsafe.LibC.memcpy(buf, sData, (st : I64)); outPos = st; }
							if (repLen > 0) { hxmc.unsafe.LibC.memcpy(buf.add(outPos), repData, (repLen : I64)); outPos += repLen; }
							lastPos = end;
							st = st2;
							end = end2;
							while (true) {
								var gap = st - lastPos;
								var need = outPos + gap + repLen;
								if (need > repScratchCap) buf = ensureRepScratch(need);
								if (gap > 0) { hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(lastPos), (gap : I64)); outPos += gap; }
								if (repLen > 0) { hxmc.unsafe.LibC.memcpy(buf.add(outPos), repData, (repLen : I64)); outPos += repLen; }
								lastPos = end;
								var searchPos = (end == st) ? (end + 1) : end;
								if (searchPos > n) break;
								var jr2 = findJitLatin1(e, sPtr, searchPos, e.sticky);
								if (jr2 == 0) break;
								if (jr2 < 0) { fellBack = true; break; }
								st = RegexJit.capAt(0);
								end = RegexJit.capAt(1);
							}
							if (!fellBack) {
								var tail = n - lastPos;
								var outLen = outPos + tail;
								if (outLen == 0) return Val.ofStr(Heap.emptyStr);
								var outStr = Heap.allocStr(outLen);
								var dst = outStr.add(Val.STR_DATA);
								if (outPos > 0) hxmc.unsafe.LibC.memcpy(dst, buf, (outPos : I64));
								if (tail > 0) hxmc.unsafe.LibC.memcpy(dst.add(outPos), sData.add(lastPos), (tail : I64));
								return Val.ofStr(outStr);
							}
						}
					}
				} else {
					// Fast Latin-1 `$`-template replacement (rejects non-matching strings in 1 SIMD memchr!)
					var hasNamed = false;
					var k = 0;
					while (k + 1 < repLen) {
						if (Mem.getU8(repData, k) == 36 && Mem.getU8(repData, k + 1) == 60) { hasNamed = true; break; }
						k++;
					}
					if (!hasNamed) {
						var n = Heap.strLen(sPtr);
						var sData = sPtr.add(Val.STR_DATA);
						if (e.global) setLastIndex(o, 0);
						var jr = findJitLatin1(e, sPtr, 0, e.sticky);
						if (jr == 0) {
							if (e.sticky) setLastIndex(o, 0);
							return Val.ofStr(sPtr);
						}
						if (jr == 1) {
							var st = RegexJit.capAt(0);
							var end = RegexJit.capAt(1);
							ensureRepScratch(n + repLen + 64);
							var outPos = 0;
							var lastPos = 0;
							var fellBack = false;
							if (!e.global) {
								if (e.sticky) setLastIndex(o, end);
								if (st > 0) {
									var buf = ensureRepScratch(st);
									hxmc.unsafe.LibC.memcpy(buf, sData, (st : I64));
									outPos = st;
								}
								outPos = appendRepTemplateLatin1(sData, n, repData, repLen, st, end, comp.groups, outPos);
								lastPos = end;
							} else {
								while (true) {
									var gap = st - lastPos;
									if (gap > 0) {
										var buf = ensureRepScratch(outPos + gap);
										hxmc.unsafe.LibC.memcpy(buf.add(outPos), sData.add(lastPos), (gap : I64));
										outPos += gap;
									}
									outPos = appendRepTemplateLatin1(sData, n, repData, repLen, st, end, comp.groups, outPos);
									lastPos = end;
									var searchPos = (end == st) ? (end + 1) : end;
									if (searchPos > n) break;
									var jr2 = findJitLatin1(e, sPtr, searchPos, e.sticky);
									if (jr2 == 0) break;
									if (jr2 < 0) { fellBack = true; break; }
									st = RegexJit.capAt(0);
									end = RegexJit.capAt(1);
								}
							}
							if (!fellBack) {
								var tail = n - lastPos;
								var outStr = Heap.allocStr(outPos + tail);
								var dst = outStr.add(Val.STR_DATA);
								if (outPos > 0) hxmc.unsafe.LibC.memcpy(dst, repScratch, (outPos : I64));
								if (tail > 0) hxmc.unsafe.LibC.memcpy(dst.add(outPos), sData.add(lastPos), (tail : I64));
								return Val.ofStr(outStr);
							}
						}
					}
				}
			}
		}
		if (u16CanReject(e, sPtr, 0)) {
			if (!isFn && !Val.isStr(repArg)) {
				Rt.toStrPtr(repArg);
				if (Rt.hasExc) return Val.EXC();
			}
			if (e.global) setLastIndex(o, 0);
			return Val.ofStr(sPtr);
		}
		var hs = toHxCached(sPtr);
		var n = hs.length;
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
			var st:Int;
			var end:Int;
			var jr = (!comp.literalOnly && comp.fastSet == null) ? findJitLatin1(e, sPtr, 0, e.sticky) : -1;
			if (jr == 0) {
				if (e.sticky) setLastIndex(o, 0);
				return Val.ofStr(sPtr);
			} else if (jr == 1) {
				st = RegexJit.capAt(0);
				end = RegexJit.capAt(1);
			} else {
				end = findBounds(e, hs, 0, e.sticky);
				if (end < 0) {
					if (e.sticky) setLastIndex(o, 0);
					return Val.ofStr(sPtr);
				}
				st = matchStart;
			}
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
				var jr = findJitLatin1(e, sPtr, searchPos, e.sticky);
				if (jr == 0) break;
				else if (jr == 1) {
					st = RegexJit.capAt(0);
					end = RegexJit.capAt(1);
				} else {
					end = findBounds(e, hs, searchPos, e.sticky);
					if (end < 0) break;
					st = matchStart;
				}
			} else {
				var jr = findJitLatin1(e, sPtr, searchPos, e.sticky);
				if (jr == 0) break;
				else if (jr == 1) {
					st = RegexJit.capAt(0);
					end = RegexJit.capAt(1);
					var ng = comp.groups * 2 + 2;
					caps = [for (ci in 0...ng) RegexJit.capAt(ci)];
				} else {
					caps = findCaps(e, hs, searchPos, e.sticky);
					if (caps == null) break;
					st = caps[0];
					end = caps[1];
				}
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
		sPtr = Heap.flat(sPtr);
		var out = Heap.newArr(0, Val.ARR_INLINE_VAL_CAP, Val.ELEM_VAL, Rt.arrProto);
		if (lim == 0) return Val.ofArr(out);
		var o = Val.asPtr(rxVal);
		var e = getEntryPtr(o);
		var comp = e.compiled;
		var n = Heap.strLen(sPtr);
		var isLat1 = (Mem.getI32(sPtr, Val.STR_FLAGS) & Val.STR_FLAG_UTF16) == 0;
		var hs:String = null;

		if (!isLat1 && u16CanReject(e, sPtr, 0)) {
			Heap.arrPush(out, Val.ofStr(sPtr));
			return Val.ofArr(out);
		}

		if (n == 0) {
			var jr0 = isLat1 ? findJitLatin1(e, sPtr, 0, false) : -1;
			if (jr0 == 0) {
				Heap.arrPush(out, Val.ofStr(sPtr));
			} else if (jr0 < 0) {
				hs = toHxCached(sPtr);
				if (findBounds(e, hs, 0, false) < 0) Heap.arrPush(out, Val.ofStr(sPtr));
			}
			return Val.ofArr(out);
		}

		var p = 0;
		var q = 0;
		var pushed = 0;
		var ng = comp.groups;
		while (q < n && pushed < lim) {
			var st:Int;
			var end:Int;
			var caps:Null<Array<Int>> = null;
			var usedJit = false;
			var jr = isLat1 ? findJitLatin1(e, sPtr, q, false) : -1;
			if (jr == 0) break;
			if (jr == 1) {
				st = RegexJit.capAt(0);
				end = RegexJit.capAt(1);
				usedJit = true;
			} else {
				if (hs == null) hs = toHxCached(sPtr);
				if (ng == 0) {
					end = findBounds(e, hs, q, false);
					if (end < 0) break;
					st = matchStart;
				} else {
					caps = findCaps(e, hs, q, false);
					if (caps == null) break;
					st = caps[0];
					end = caps[1];
				}
			}
			if (end == p) {
				if (isLat1) q++;
				else { if (hs == null) hs = toHxCached(sPtr); q = advanceIndex(hs, q, e.unicode); }
				continue;
			}
			Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, p, st - p)));
			pushed++;
			if (pushed >= lim) return Val.ofArr(out);
			if (ng > 0) {
				if (usedJit) {
					for (gi in 1...(ng + 1)) {
						var cs = RegexJit.capAt(gi * 2), ce = RegexJit.capAt(gi * 2 + 1);
						Heap.arrPush(out, (cs < 0 || ce < 0) ? Val.UNDEF() : Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
						pushed++;
						if (pushed >= lim) return Val.ofArr(out);
					}
				} else if (caps != null) {
					for (gi in 1...(ng + 1)) {
						var cs = caps[gi * 2], ce = caps[gi * 2 + 1];
						Heap.arrPush(out, (cs < 0 || ce < 0) ? Val.UNDEF() : Val.ofStr(Heap.strSlice(sPtr, cs, ce - cs)));
						pushed++;
						if (pushed >= lim) return Val.ofArr(out);
					}
				}
			}
			p = end;
			q = end;
		}
		if (pushed < lim) Heap.arrPush(out, Val.ofStr(Heap.strSlice(sPtr, p, n - p)));
		return Val.ofArr(out);
	}
}
