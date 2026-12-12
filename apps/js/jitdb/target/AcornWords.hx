// acorn-words.c's optimizing tier (TIER 2), line for line, in Haxe on raw
// memory: compiled by hxmc, its code is what hxmc's back end (MirBuild, Opt,
// Regalloc, x64) makes of the same operations a JIT would hand it. The same
// layouts, checks, allocation and barrier as the C; where Haxe lacks C's
// overflow builtins, the check is written out (a compare). See acorn-words.c
// for what each part stands for.
import hxmc.I64;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.Mem;
import hxmc.unsafe.LibC;

@:hxmc.unsafe(gc)
class AcornWords {
	// ---- values (NaN-boxed: JavaScriptCore's layout) ----
	static inline function TAG_INT():I64 return (0xfffe : I64) << 48;
	static inline function NOT_CELL():I64 return ((0xfffe : I64) << 48) | 2;
	static inline var V_NULL:I64 = 2;
	static inline var V_FALSE:I64 = 6;
	static inline var V_TRUE:I64 = 7;
	static inline var V_UNDEF:I64 = 10;
	static inline function isCell(v:I64):Bool return (v & NOT_CELL()) == 0;
	static inline function isInt(v:I64):Bool return (v & TAG_INT()) == TAG_INT();
	static inline function fromInt(i:Int):I64 return TAG_INT() | ((i : I64) & (((1 : I64) << 32) - 1));
	static inline function fromBool(b:Bool):I64 return b ? V_TRUE : V_FALSE;
	static inline function toInt(v:I64):Int {
		if (!isInt(v)) deopt(1);
		return v.toInt();
	}
	// a deopt never comes back (the JIT's exit to the interpreter): a throw, so the code after a check knows it held
	static inline function deopt(why:Int):Void
		throw why;
	static inline function deoptB(why:Int):Bool
		throw why;

	// ---- heap ----
	// a shape: [kind:i32][nslots:i32]; an object: [shape][flags][slots...]; a string: [shape][len:i32][hash:i32][bytes]
	static inline var K_OBJ = 0;
	static inline var K_STR = 1;
	static inline var K_ARR = 2;
	static inline var K_REGEXP = 3;
	static inline var K_MAP = 4;
	static inline function slot(i:Int):Int return 16 + 8 * i;
	static inline var F_REMEMBERED = 1;

	// the shapes, at fixed addresses: what a JIT's code holds as constants
	@:hxmc.bss(96) static var SHAPES:Ptr;
	static var STR_SHAPE(get, never):Ptr;
	static inline function get_STR_SHAPE():Ptr return SHAPES.add(0);
	static var TOKTYPE(get, never):Ptr;
	static inline function get_TOKTYPE():Ptr return SHAPES.add(8);
	static var TOKTYPE_U(get, never):Ptr;
	static inline function get_TOKTYPE_U():Ptr return SHAPES.add(16);
	static var TOKCTX(get, never):Ptr;
	static inline function get_TOKCTX():Ptr return SHAPES.add(24);
	static var OPTIONS(get, never):Ptr;
	static inline function get_OPTIONS():Ptr return SHAPES.add(32);
	static var ARRAY(get, never):Ptr;
	static inline function get_ARRAY():Ptr return SHAPES.add(40);
	static var PARSER(get, never):Ptr;
	static inline function get_PARSER():Ptr return SHAPES.add(48);
	static var POSITION(get, never):Ptr;
	static inline function get_POSITION():Ptr return SHAPES.add(56);
	static var SOURCELOC(get, never):Ptr;
	static inline function get_SOURCELOC():Ptr return SHAPES.add(64);
	static var TOKEN(get, never):Ptr;
	static inline function get_TOKEN():Ptr return SHAPES.add(72);
	static var REGEXP(get, never):Ptr;
	static inline function get_REGEXP():Ptr return SHAPES.add(80);
	static var MAP(get, never):Ptr;
	static inline function get_MAP():Ptr return SHAPES.add(88);

	static inline var NURSERY = 8 << 20;
	static var nursery:I64;
	static var top:I64;
	static var limit:I64;
	static var oldTop:I64;
	static var remset:Ptr;
	static var nremset:Int;
	// (the young value readWord holds across finishToken's allocation: what a stack map would give the collector)
	static var root:Ptr;

	static inline function isYoung(p:I64):Bool return Mem.ult(p - nursery, NURSERY);
	static inline function shapeOf(v:I64):Ptr return Mem.fieldPtr(new Ptr(v), 0);
	static inline function kind(s:Ptr):Int return Mem.constI32(s, 0);
	static inline function nslots(s:Ptr):Int return Mem.constI32(s, 4);

	static function initShape(s:Ptr, k:Int, n:Int):Void {
		Mem.setI32(s, 0, k);
		Mem.setI32(s, 4, n);
	}
	static function oldAlloc(n:Int):I64 {
		var p = oldTop;
		oldTop = oldTop + ((n + 7) & ~7);
		return p;
	}
	static function sizeOf(p:I64):Int {
		var s = shapeOf(p);
		return kind(s) == K_STR ? ((16 + Mem.getI32(new Ptr(p), 8) + 7) & ~7) : 16 + 8 * nslots(s);
	}
	static function forward(v:I64):I64 {
		if (!isCell(v) || v == 0 || !isYoung(v)) return v;
		var sh = Mem.getI64(new Ptr(v), 0);
		if ((sh & (1 : I64)) != (0 : I64)) return sh - 1;
		var n = sizeOf(v);
		var to = oldAlloc(n);
		LibC.memcpy(new Ptr(to), new Ptr(v), n);
		Mem.setI64(new Ptr(v), 0, to | 1);
		return to;
	}
	static function collectYoung():Void {
		var scan = oldTop;
		Mem.setI64(root, 0, forward(Mem.getI64(root, 0)));
		for (i in 0...nremset) {
			var o = Mem.getI64(remset, 8 * i);
			var op = new Ptr(o);
			for (j in 0...nslots(shapeOf(o))) Mem.setI64(op, slot(j), forward(Mem.getI64(op, slot(j))));
			Mem.setI64(op, 8, Mem.getI64(op, 8) & ~F_REMEMBERED);
		}
		nremset = 0;
		while (scan < oldTop) {
			var s = shapeOf(scan);
			if (kind(s) != K_STR) {
				var op = new Ptr(scan);
				for (j in 0...nslots(s)) Mem.setI64(op, slot(j), forward(Mem.getI64(op, slot(j))));
			}
			scan = scan + sizeOf(scan);
		}
		top = nursery;
	}
	static inline function alloc(n:Int):I64 {
		var p = top;
		top = p + n;
		if (top > limit) {
			top = p;
			collectYoung();
			p = top;
			top = p + n;
		}
		return p;
	}
	static function remember(o:I64):Void {
		Mem.setElemI64At(remset, 0, nremset, o);
		nremset++;
		Mem.setFieldI64(new Ptr(o), 8, Mem.fieldI64(new Ptr(o), 8) | F_REMEMBERED);
	}
	static inline function barrier(o:I64, v:I64):Void {
		if (isCell(v) && isYoung(v) && !isYoung(o) && (Mem.fieldI64(new Ptr(o), 8) & F_REMEMBERED) == 0) remember(o);
	}

	// ---- property access: feedback's shape and slot as constants ----
	static inline function asObj(v:I64):I64 {
		if (!isCell(v)) deopt(2);
		return v;
	}
	static inline function check(v:I64, s:Ptr):I64 {
		var o = asObj(v);
		if (shapeOf(o) != s) deopt(3);
		return o;
	}
	static inline function get(v:I64, s:Ptr, i:Int):I64 return Mem.fieldI64(new Ptr(check(v, s)), slot(i));
	static inline function set(v:I64, s:Ptr, i:Int, x:I64):Void {
		var o = check(v, s);
		Mem.setFieldI64(new Ptr(o), slot(i), x);
		barrier(o, x);
	}
	static inline function setN(v:I64, s:Ptr, i:Int, x:I64):Void Mem.setFieldI64(new Ptr(check(v, s)), slot(i), x);
	// a token type: either of its two shapes, the same slot; its updateContext only on the one
	static inline function checkTokType(v:I64):I64 {
		var o = asObj(v);
		var s = shapeOf(o);
		if (s != TOKTYPE && s != TOKTYPE_U) deopt(3);
		return o;
	}
	static inline function getTT(v:I64, i:Int):I64 return Mem.fieldI64(new Ptr(checkTokType(v)), slot(i));
	static inline function getTTUpdate(v:I64):I64 {
		var o = checkTokType(v);
		return shapeOf(o) == TOKTYPE_U ? Mem.fieldI64(new Ptr(o), slot(TT_updateContext)) : V_UNDEF;
	}
	static inline function truthy(v:I64):Bool
		return v == V_TRUE ? true
			: (v == V_FALSE || v == V_UNDEF || v == V_NULL) ? false
			: isInt(v) ? v.toInt() != 0
			: isCell(v) ? (shapeOf(v) != STR_SHAPE || Mem.constI32(new Ptr(v), 8) != 0)
			: deoptB(4);

	// slots
	static inline var TT_label = 0;
	static inline var TT_keyword = 1;
	static inline var TT_beforeExpr = 2;
	static inline var TT_updateContext = 9;
	static inline var CTX_preserveSpace = 2;
	static inline var CTX_override = 3;
	static inline var O_ecmaVersion = 0;
	static inline var O_onToken = 2;
	static inline var O_locations = 4;
	static inline var O_ranges = 5;
	static inline var A_length = 0;
	static inline var A_elements = 1;
	static inline var P_options = 0;
	static inline var P_sourceFile = 1;
	static inline var P_keywords = 2;
	static inline var P_input = 3;
	static inline var P_containsEsc = 4;
	static inline var P_pos = 5;
	static inline var P_curLine = 6;
	static inline var P_lineStart = 7;
	static inline var P_type = 8;
	static inline var P_value = 9;
	static inline var P_start = 10;
	static inline var P_end = 11;
	static inline var P_startLoc = 12;
	static inline var P_endLoc = 13;
	static inline var P_lastTokEndLoc = 14;
	static inline var P_lastTokStartLoc = 15;
	static inline var P_lastTokStart = 16;
	static inline var P_lastTokEnd = 17;
	static inline var P_context = 18;
	static inline var P_exprAllowed = 19;

	// ---- strings ----
	static inline function asStr(v:I64):I64 {
		if (!isCell(v) || shapeOf(v) != STR_SHAPE) deopt(5);
		return v;
	}
	static inline function strLen(v:I64):Int return Mem.constI32(new Ptr(asStr(v)), 8);
	static inline function charCodeAt(s:I64, i:Int):Int {
		var p = new Ptr(asStr(s));
		return Mem.spanUlt(i, Mem.constI32(p, 8)) ? Mem.constU8(p, 16 + i) : -1;
	}
	static function newStrOld(t:String):I64 {
		var s = oldAlloc(16 + t.length);
		var p = new Ptr(s);
		Mem.setFieldPtr(p, 0, STR_SHAPE);
		Mem.setI32(p, 8, t.length);
		Mem.setFieldI32(p, 12, 0);
		for (i in 0...t.length) Mem.setI8(p, 16 + i, StringTools.fastCodeAt(t, i));
		return s;
	}
	static inline function strSlice(s:I64, a:Int, b:Int):I64 {
		var src = new Ptr(asStr(s));
		var n = b - a;
		var r = alloc((16 + n + 7) & ~7);
		var rp = new Ptr(r);
		Mem.setFieldPtr(rp, 0, STR_SHAPE);
		Mem.setI32(rp, 8, n);
		Mem.setFieldI32(rp, 12, 0);
		LibC.memcpy(rp.add(16), src.add(16 + a), n);
		return r;
	}
	static inline function eqBytes(a:Ptr, b:Ptr, n:Int):Bool {
		var i = 0;
		while (i < n && Mem.constU8(a, i) == Mem.constU8(b, i)) i++;
		return i == n;
	}
	static inline function strEqConst(v:I64, c:Ptr, n:Int):Bool
		return isCell(v) && shapeOf(v) == STR_SHAPE && Mem.constI32(new Ptr(v), 8) == n && eqBytes(new Ptr(v).add(16), c, n);
	static function strHash(s:I64):Int {
		var p = new Ptr(s);
		var h = Mem.fieldI32(p, 12);
		if (h != 0) return h;
		var n = Mem.constI32(p, 8);
		for (i in 0...n) {
			h += Mem.constU8(p, 16 + i);
			h += h << 10;
			h ^= h >>> 6;
		}
		h += h << 3;
		h ^= h >>> 11;
		h += h << 15;
		h |= 1;
		Mem.setFieldI32(p, 12, h);
		return h;
	}

	// ---- RegExp test on ^(?:a|b|...)$: each alternative in order ----
	static var reAlts:Ptr; // (a raw string per alternative, in order)
	static var reN:Int;
	static inline function regexpTest(re:I64, s:I64):Bool {
		var r = asObj(re);
		if (shapeOf(r) != REGEXP) deopt(6);
		toInt(Mem.fieldI64(new Ptr(r), slot(0)));
		var str = new Ptr(asStr(s));
		var len = Mem.constI32(str, 8);
		var found = false;
		var i = 0;
		while (i < reN) {
			var alt = new Ptr(Mem.getI64At(reAlts, 0, i));
			if (Mem.constI32(alt, 8) == len && eqBytes(str.add(16), alt.add(16), len)) {
				found = true;
				break;
			}
			i++;
		}
		return found;
	}

	// ---- Map get on a string key: buckets of chains [key][value][next:i32] ----
	static inline var MAP_BUCKETS = 32;
	static inline function mapGet(m:I64, key:I64):I64 {
		var mo = asObj(m);
		if (shapeOf(mo) != MAP) deopt(7);
		var buckets = Mem.fieldPtr(new Ptr(mo), 16);
		var entries = Mem.fieldPtr(new Ptr(mo), 24);
		var k = new Ptr(asStr(key));
		var h = strHash(key);
		var e = Mem.getI32(buckets, 4 * (h & (MAP_BUCKETS - 1)));
		var r:I64 = V_UNDEF;
		while (e >= 0) {
			var ek = Mem.getI64(entries, 24 * e);
			if (ek == key) {
				r = Mem.getI64(entries, 24 * e + 8);
				break;
			}
			var es = new Ptr(ek);
			var n = Mem.constI32(k, 8);
			if (Mem.constI32(es, 8) == n && Mem.fieldI32(es, 12) == h && eqBytes(es.add(16), k.add(16), n)) {
				r = Mem.getI64(entries, 24 * e + 8);
				break;
			}
			e = Mem.getI32(entries, 24 * e + 16);
		}
		return r;
	}

	// module-level bindings
	static var ttName:I64;
	static var ttEof:I64;
	static var ttDot:I64;
	static var ttQuestionDot:I64;
	static var ttIn:I64;
	static var ttInstanceof:I64;
	static var keywordMap:I64;
	static var nameUpdateContext:I64;
	static var OF:Ptr;
	static var YIELD:Ptr;

	// ---- acorn, as compiled (inlined, as the optimizing tier may) ----
	static inline function isIdentifierStart(code:Int):Bool
		return code < 65 ? code == 36 : code < 91 ? true : code < 97 ? code == 95 : code < 123 ? true : deoptB(8);
	static inline function isIdentifierChar(code:Int):Bool
		return code < 48 ? code == 36 : code < 58 ? true : code < 65 ? false : code < 91 ? true : code < 97 ? code == 95
			: code < 123 ? true : deoptB(9);
	static inline function fullCharCodeAt(p:I64, pos:Int):Int {
		var code = charCodeAt(get(p, PARSER, P_input), pos);
		if (code > 0xd7ff && code < 0xdc00) deopt(10);
		return code;
	}
	static inline function addOne(a:Int):Int {
		var r = a + 1;
		if (r < a) deopt(11);
		return r;
	}
	static inline function curPosition(p:I64):I64 {
		var r:I64 = V_UNDEF;
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_locations))) {
			var line = toInt(get(p, PARSER, P_curLine));
			var pos = toInt(get(p, PARSER, P_pos));
			var ls = toInt(get(p, PARSER, P_lineStart));
			var col = pos - ls;
			if (((pos ^ ls) & (pos ^ col)) < 0) deopt(11);
			var o = alloc(16 + 16);
			var op = new Ptr(o);
			Mem.setFieldPtr(op, 0, POSITION);
			Mem.setFieldI64(op, 8, 0);
			Mem.setFieldI64(op, 16, fromInt(line));
			Mem.setFieldI64(op, 24, fromInt(col));
			r = o;
		}
		return r;
	}
	static inline function incPos(p:I64):Void setN(p, PARSER, P_pos, fromInt(addOne(toInt(get(p, PARSER, P_pos)))));
	static function skipSpace(p:I64):Void {
		while (toInt(get(p, PARSER, P_pos)) < strLen(get(p, PARSER, P_input))) {
			var ch = charCodeAt(get(p, PARSER, P_input), toInt(get(p, PARSER, P_pos)));
			if (ch == 32 || ch == 160) {
				incPos(p);
			} else if (ch == 13 || ch == 10 || ch == 8232 || ch == 8233) {
				if (ch == 13 && charCodeAt(get(p, PARSER, P_input), toInt(get(p, PARSER, P_pos)) + 1) == 10) incPos(p);
				incPos(p);
				if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_locations))) {
					setN(p, PARSER, P_curLine, fromInt(addOne(toInt(get(p, PARSER, P_curLine)))));
					setN(p, PARSER, P_lineStart, get(p, PARSER, P_pos));
				}
			} else if (ch == 47) {
				var next = charCodeAt(get(p, PARSER, P_input), toInt(get(p, PARSER, P_pos)) + 1);
				if (next == 42 || next == 47) deopt(12); // (comments: not in this input)
				return;
			} else {
				if ((ch > 8 && ch < 14) || ch >= 5760) {
					if (ch >= 5760) deopt(13);
					incPos(p);
				} else return;
			}
		}
	}
	static inline function inGeneratorContext(p:I64):Bool {
		var ctx = get(p, PARSER, P_context);
		if (toInt(get(ctx, ARRAY, A_length)) - 1 >= 1) deopt(14);
		return false;
	}
	static inline function nameUpdate(p:I64, prevType:I64):Void {
		var allowed = false;
		if (toInt(get(get(p, PARSER, P_options), OPTIONS, O_ecmaVersion)) >= 6 && prevType != ttDot && prevType != ttQuestionDot) {
			var v = get(p, PARSER, P_value);
			if ((strEqConst(v, OF, 2) && !truthy(get(p, PARSER, P_exprAllowed))) || (strEqConst(v, YIELD, 5) && inGeneratorContext(p)))
				allowed = true;
		}
		setN(p, PARSER, P_exprAllowed, fromBool(allowed));
	}
	static inline function updateContext(p:I64, prevType:I64):Void {
		var type = get(p, PARSER, P_type);
		var update:I64;
		if (truthy(getTT(type, TT_keyword)) && (prevType == ttDot || prevType == ttQuestionDot))
			setN(p, PARSER, P_exprAllowed, V_FALSE);
		else if (truthy(update = getTTUpdate(type))) {
			if (update != nameUpdateContext) deopt(15);
			nameUpdate(p, prevType);
		} else
			set(p, PARSER, P_exprAllowed, getTT(type, TT_beforeExpr));
	}
	// (the token's value: from the root slot, as the collector may move it at endLoc's allocation)
	static function finishToken(p:I64, type:I64):Void {
		setN(p, PARSER, P_end, get(p, PARSER, P_pos));
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_locations))) set(p, PARSER, P_endLoc, curPosition(p));
		var prevType = get(p, PARSER, P_type);
		set(p, PARSER, P_type, type);
		set(p, PARSER, P_value, Mem.getI64(root, 0));
		updateContext(p, prevType);
	}
	static inline function readWord1(p:I64):I64 {
		setN(p, PARSER, P_containsEsc, V_FALSE);
		var chunkStart = toInt(get(p, PARSER, P_pos));
		var astral = toInt(get(get(p, PARSER, P_options), OPTIONS, O_ecmaVersion)) >= 6;
		while (toInt(get(p, PARSER, P_pos)) < strLen(get(p, PARSER, P_input))) {
			var ch = fullCharCodeAt(p, toInt(get(p, PARSER, P_pos)));
			if (isIdentifierChar(ch)) {
				var pos = toInt(get(p, PARSER, P_pos));
				var np = pos + (ch <= 0xffff ? 1 : 2);
				if (np < pos) deopt(11);
				setN(p, PARSER, P_pos, fromInt(np));
			} else if (ch == 92) {
				deopt(16);
			} else break;
		}
		return strSlice(get(p, PARSER, P_input), chunkStart, toInt(get(p, PARSER, P_pos)));
	}
	static inline function readWord(p:I64):Void {
		var word = readWord1(p);
		var type = ttName;
		if (regexpTest(get(p, PARSER, P_keywords), word)) {
			var kw = mapGet(keywordMap, word);
			if (!truthy(get(p, PARSER, P_containsEsc)) || (kw != ttIn && kw != ttInstanceof)) type = kw;
		}
		Mem.setI64(root, 0, word);
		finishToken(p, type);
		Mem.setI64(root, 0, V_UNDEF);
	}
	static inline function readToken(p:I64, code:Int):Void {
		if (isIdentifierStart(code) || code == 92) readWord(p);
		else deopt(17); // (punctuation: not in this input)
	}
	static inline function curContext(p:I64):I64 {
		var ctx = get(p, PARSER, P_context);
		var i = toInt(get(ctx, ARRAY, A_length)) - 1;
		if (!Mem.spanUlt(i, toInt(Mem.fieldI64(new Ptr(ctx), slot(A_length))))) deopt(18);
		return Mem.getI64At(Mem.fieldPtr(new Ptr(ctx), slot(A_elements)), 0, i);
	}
	static inline function nextToken(p:I64):Void {
		var cc = curContext(p);
		if (!truthy(cc) || !truthy(get(cc, TOKCTX, CTX_preserveSpace))) skipSpace(p);
		setN(p, PARSER, P_start, get(p, PARSER, P_pos));
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_locations))) set(p, PARSER, P_startLoc, curPosition(p));
		if (toInt(get(p, PARSER, P_pos)) >= strLen(get(p, PARSER, P_input))) {
			Mem.setI64(root, 0, V_UNDEF);
			finishToken(p, ttEof);
		} else {
			if (truthy(get(cc, TOKCTX, CTX_override))) deopt(19);
			readToken(p, fullCharCodeAt(p, toInt(get(p, PARSER, P_pos))));
		}
	}
	static inline function next(p:I64):Void {
		if (truthy(getTT(get(p, PARSER, P_type), TT_keyword)) && truthy(get(p, PARSER, P_containsEsc))) deopt(20);
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_onToken))) deopt(21);
		setN(p, PARSER, P_lastTokEnd, get(p, PARSER, P_end));
		setN(p, PARSER, P_lastTokStart, get(p, PARSER, P_start));
		set(p, PARSER, P_lastTokEndLoc, get(p, PARSER, P_endLoc));
		set(p, PARSER, P_lastTokStartLoc, get(p, PARSER, P_startLoc));
		nextToken(p);
	}
	static inline function getToken(p:I64):I64 {
		next(p);
		// new Token(p) and its SourceLocation, one allocation
		var t = alloc(16 + 40 + 16 + 16);
		var tp = new Ptr(t);
		var loc = t + 56;
		Mem.setFieldPtr(tp, 0, TOKEN);
		Mem.setFieldI64(tp, 8, 0);
		Mem.setFieldI64(tp, slot(0), get(p, PARSER, P_type));
		Mem.setFieldI64(tp, slot(1), get(p, PARSER, P_value));
		Mem.setFieldI64(tp, slot(2), get(p, PARSER, P_start));
		Mem.setFieldI64(tp, slot(3), get(p, PARSER, P_end));
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_locations))) {
			var lp = new Ptr(loc);
			Mem.setFieldPtr(lp, 0, SOURCELOC);
			Mem.setFieldI64(lp, 8, 0);
			Mem.setFieldI64(lp, slot(0), get(p, PARSER, P_startLoc));
			Mem.setFieldI64(lp, slot(1), get(p, PARSER, P_endLoc));
			if (get(p, PARSER, P_sourceFile) != V_NULL) deopt(22);
			Mem.setFieldI64(tp, slot(4), loc);
		} else
			Mem.setFieldI64(tp, slot(4), V_UNDEF);
		if (truthy(get(get(p, PARSER, P_options), OPTIONS, O_ranges))) deopt(23);
		return t;
	}

	// ---- setup ----
	static var OPTS:I64;
	static var CTX_ARRAY:I64;
	static var INPUT:I64;

	static function newOld(s:Ptr):I64 {
		var n = nslots(s);
		var o = oldAlloc(16 + 8 * n);
		var op = new Ptr(o);
		Mem.setFieldPtr(op, 0, s);
		Mem.setFieldI64(op, 8, 0);
		for (i in 0...n) Mem.setFieldI64(op, slot(i), V_UNDEF);
		return o;
	}
	static function tokType(label:String, keyword:I64, beforeExpr:Bool, update:I64):I64 {
		var t = newOld(update != V_UNDEF ? TOKTYPE_U : TOKTYPE);
		var tp = new Ptr(t);
		Mem.setI64(tp, slot(0), newStrOld(label));
		Mem.setI64(tp, slot(1), keyword);
		Mem.setI64(tp, slot(2), fromBool(beforeExpr));
		for (i in 3...9) Mem.setI64(tp, slot(i), V_FALSE);
		if (update != V_UNDEF) Mem.setI64(tp, slot(9), update);
		return t;
	}
	static function setup(input:haxe.io.Bytes):Void {
		initShape(STR_SHAPE, K_STR, 0);
		initShape(TOKTYPE, K_OBJ, 9);
		initShape(TOKTYPE_U, K_OBJ, 10);
		initShape(TOKCTX, K_OBJ, 5);
		initShape(OPTIONS, K_OBJ, 7);
		initShape(ARRAY, K_ARR, 2);
		initShape(PARSER, K_OBJ, 20);
		initShape(POSITION, K_OBJ, 2);
		initShape(SOURCELOC, K_OBJ, 2);
		initShape(TOKEN, K_OBJ, 5);
		initShape(REGEXP, K_REGEXP, 1);
		initShape(MAP, K_MAP, 0);
		oldTop = LibC.malloc((1 : I64) << 30).toI64();
		nursery = LibC.malloc(NURSERY).toI64();
		top = nursery;
		limit = nursery + NURSERY;
		remset = LibC.malloc(8 << 16);
		nremset = 0;
		root = LibC.malloc(8);
		Mem.setI64(root, 0, V_UNDEF);
		var n = input.length;
		INPUT = oldAlloc(16 + n);
		var ip = new Ptr(INPUT);
		Mem.setPtr(ip, 0, STR_SHAPE);
		Mem.setI32(ip, 8, n);
		Mem.setI32(ip, 12, 0);
		for (i in 0...n) Mem.setI8(ip, 16 + i, input.get(i));
		OF = new Ptr(newStrOld("of")).add(16);
		YIELD = new Ptr(newStrOld("yield")).add(16);
		nameUpdateContext = newOld(TOKCTX);
		ttName = tokType("name", V_UNDEF, false, nameUpdateContext);
		ttEof = tokType("eof", V_UNDEF, false, V_UNDEF);
		ttDot = tokType(".", V_UNDEF, false, V_UNDEF);
		ttQuestionDot = tokType("?.", V_UNDEF, false, V_UNDEF);
		var kws = "break case catch continue debugger default do else finally for function if return switch throw try var while with null true false instanceof typeof void delete new in this const class extends export import super".split(" ");
		var before = "case default do else return throw instanceof typeof void delete new in extends".split(" ");
		var m = oldAlloc(32);
		var mp = new Ptr(m);
		Mem.setPtr(mp, 0, MAP);
		Mem.setI64(mp, 8, 0);
		var buckets = LibC.malloc(4 * MAP_BUCKETS);
		for (i in 0...MAP_BUCKETS) Mem.setI32(buckets, 4 * i, -1);
		var entries = LibC.malloc(24 * 64);
		Mem.setPtr(mp, 16, buckets);
		Mem.setPtr(mp, 24, entries);
		reAlts = LibC.malloc(8 * 64);
		reN = 0;
		for (i in 0...kws.length) {
			var w = kws[i];
			var k = newStrOld(w);
			var t = tokType(w, k, before.indexOf(w) >= 0, V_UNDEF);
			if (w == "in") ttIn = t;
			if (w == "instanceof") ttInstanceof = t;
			var b = strHash(k) & (MAP_BUCKETS - 1);
			Mem.setI64(entries, 24 * i, k);
			Mem.setI64(entries, 24 * i + 8, t);
			Mem.setI32(entries, 24 * i + 16, Mem.getI32(buckets, 4 * b));
			Mem.setI32(buckets, 4 * b, i);
			Mem.setI64(reAlts, 8 * reN, k);
			reN++;
		}
		keywordMap = m;
		OPTS = newOld(OPTIONS);
		var op = new Ptr(OPTS);
		Mem.setI64(op, slot(0), fromInt(100000000));
		Mem.setI64(op, slot(1), newStrOld("script"));
		Mem.setI64(op, slot(2), V_NULL);
		Mem.setI64(op, slot(3), V_NULL);
		Mem.setI64(op, slot(4), V_TRUE);
		Mem.setI64(op, slot(5), V_FALSE);
		Mem.setI64(op, slot(6), V_NULL);
		var bStat = newOld(TOKCTX);
		Mem.setI64(new Ptr(bStat), slot(0), newStrOld("{"));
		Mem.setI64(new Ptr(bStat), slot(1), V_FALSE);
		Mem.setI64(new Ptr(bStat), slot(2), V_FALSE);
		CTX_ARRAY = newOld(ARRAY);
		var els = oldAlloc(32);
		Mem.setI64(new Ptr(els), 0, bStat);
		Mem.setI64(new Ptr(CTX_ARRAY), slot(0), fromInt(1));
		Mem.setI64(new Ptr(CTX_ARRAY), slot(1), els);
	}
	static function newParser():I64 {
		var p = newOld(PARSER);
		var pp = new Ptr(p);
		var re = newOld(REGEXP);
		Mem.setI64(new Ptr(re), slot(0), fromInt(0));
		Mem.setI64(pp, slot(0), OPTS);
		Mem.setI64(pp, slot(1), V_NULL);
		Mem.setI64(pp, slot(2), re);
		Mem.setI64(pp, slot(3), INPUT);
		Mem.setI64(pp, slot(4), V_FALSE);
		Mem.setI64(pp, slot(5), fromInt(0));
		Mem.setI64(pp, slot(6), fromInt(1));
		Mem.setI64(pp, slot(7), fromInt(0));
		Mem.setI64(pp, slot(8), ttEof);
		Mem.setI64(pp, slot(9), V_NULL);
		Mem.setI64(pp, slot(10), fromInt(0));
		Mem.setI64(pp, slot(11), fromInt(0));
		var loc = curPosition(p);
		Mem.setI64(pp, slot(12), loc);
		Mem.setI64(pp, slot(13), loc);
		barrier(p, loc);
		Mem.setI64(pp, slot(14), V_NULL);
		Mem.setI64(pp, slot(15), V_NULL);
		Mem.setI64(pp, slot(16), fromInt(0));
		Mem.setI64(pp, slot(17), fromInt(0));
		Mem.setI64(pp, slot(18), CTX_ARRAY);
		Mem.setI64(pp, slot(19), V_TRUE);
		return p;
	}

	// the workload, as target.mjs's work() is written
	static function work():String {
		var t = newParser();
		var n = 0;
		var sum = 0;
		while (true) {
			var tok = getToken(t);
			var type = get(tok, TOKEN, 0);
			if (type == ttEof) break;
			n++;
			var loc = get(tok, TOKEN, 4);
			sum = sum + toInt(get(tok, TOKEN, 3)) + toInt(get(get(loc, SOURCELOC, 0), POSITION, 0)) + toInt(get(get(loc, SOURCELOC, 1), POSITION, 1))
				+ strLen(get(tok, TOKEN, 1)) + (truthy(getTT(type, TT_keyword)) ? 7 : 0);
		}
		return n + ":" + sum;
	}

	static function main() {
		try run() catch (e:Int) {
			Sys.println("deopt: " + e);
			Sys.exit(2);
		}
	}
	static function run() {
		var args = Sys.args();
		setup(sys.io.File.getBytes(args[0]));
		var rounds = Std.parseInt(args[1]);
		var out = "";
		for (i in 0...rounds) out = work();
		Sys.println("target acorn-words " + rounds + " " + out);
	}
}
