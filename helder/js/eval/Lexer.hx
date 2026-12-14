/*
 * The tokens of JavaScript source, after QuickJS's next_token, js_parse_string,
 * js_parse_template_part and js_parse_regexp (quickjs.c).
 *
 * QuickJS Javascript Engine
 *
 * Copyright (c) 2017-2025 Fabrice Bellard
 * Copyright (c) 2017-2025 Charlie Gordon
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
package helder.js.eval;

#if !helder_jit3
import helder.js.Lib;
#end
#if (target.name == "hxmc")
import hxmc.rt.StrView;
import hxmc.simd.U16x8;
import hxmc.simd.U8x16;
#end

// SIMD / fast-path string and comment scanners for the JS lexer: scans 16 bytes
// (or 8 UTF-16 code units) per iteration on hxmc, with a scalar fallback elsewhere.
@:noCompletion class LexScan {
	public static inline function stopString(s:String, from:Int, to:Int, quote:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == quote || c == 92 || c == 10 || c == 13) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : find4(s, i, to, quote, 92, 10, 13) #end;
	}

	public static inline function stopTemplate(s:String, from:Int, to:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 96 || c == 36 || c == 92 || c == 13) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : find4(s, i, to, 96, 36, 92, 13) #end;
	}

	public static inline function stopLineComment(s:String, from:Int, to:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 10 || c == 13 || c == 0x2028 || c == 0x2029) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : findLine(s, i, to) #end;
	}

	public static inline function stopBlockComment(s:String, from:Int, to:Int):Int {
		var i = from;
		var end = #if (target.name != "hxmc") to #else from + 16 < to ? from + 16 : to #end;
		while (i < end) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 42 || c == 10 || c == 13 || c == 0x2028 || c == 0x2029) break;
			i++;
		}
		return #if (target.name != "hxmc") i #else i < end || i == to ? i : findBlock(s, i, to) #end;
	}

	#if (target.name == "hxmc")
	@:hxmc.kernel static function find4(s:String, from:Int, to:Int, a:Int, b:Int, d:Int, e:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var va = U8x16.splat(a), vb = U8x16.splat(b), vd = U8x16.splat(d), ve = U8x16.splat(e);
			while (i + 16 <= to) {
				var v = U8x16.loadSpan(u, i);
				var m = (v.eq(va) | v.eq(vb) | v.eq(vd) | v.eq(ve)).bitmask();
				if (m != 0) return i + ctz16(m);
				i += 16;
			}
			while (i < to) {
				var c:Int = u[i];
				if (c == a || c == b || c == d || c == e) return i;
				i++;
			}
			return to;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var va = U16x8.splat(a), vb = U16x8.splat(b), vd = U16x8.splat(d), ve = U16x8.splat(e);
		while (i + 8 <= to) {
			var v = U16x8.loadSpan(bytes, 2 * i);
			var m = (v.eq(va) | v.eq(vb) | v.eq(vd) | v.eq(ve)).asI8x16().bitmask();
			if (m != 0) return i + (ctz16(m) >> 1);
			i += 8;
		}
		while (i < to) {
			var c:Int = w[i];
			if (c == a || c == b || c == d || c == e) return i;
			i++;
		}
		return to;
	}

	@:hxmc.kernel static function findLine(s:String, from:Int, to:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var vlf = U8x16.splat(10), vcr = U8x16.splat(13);
			while (i + 16 <= to) {
				var v = U8x16.loadSpan(u, i);
				var m = (v.eq(vlf) | v.eq(vcr)).bitmask();
				if (m != 0) return i + ctz16(m);
				i += 16;
			}
			while (i < to) {
				var c:Int = u[i];
				if (c == 10 || c == 13) return i;
				i++;
			}
			return to;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var vlf = U16x8.splat(10), vcr = U16x8.splat(13), vls = U16x8.splat(0x2028), vps = U16x8.splat(0x2029);
		while (i + 8 <= to) {
			var v = U16x8.loadSpan(bytes, 2 * i);
			var m = (v.eq(vlf) | v.eq(vcr) | v.eq(vls) | v.eq(vps)).asI8x16().bitmask();
			if (m != 0) return i + (ctz16(m) >> 1);
			i += 8;
		}
		while (i < to) {
			var c:Int = w[i];
			if (c == 10 || c == 13 || c == 0x2028 || c == 0x2029) return i;
			i++;
		}
		return to;
	}

	@:hxmc.kernel static function findBlock(s:String, from:Int, to:Int):Int {
		var i = from;
		if (StrView.isOne(s)) {
			var u = StrView.units1(s);
			var vst = U8x16.splat(42), vlf = U8x16.splat(10), vcr = U8x16.splat(13);
			while (i + 16 <= to) {
				var v = U8x16.loadSpan(u, i);
				var m = (v.eq(vst) | v.eq(vlf) | v.eq(vcr)).bitmask();
				if (m != 0) return i + ctz16(m);
				i += 16;
			}
			while (i < to) {
				var c:Int = u[i];
				if (c == 42 || c == 10 || c == 13) return i;
				i++;
			}
			return to;
		}
		var w = StrView.units2(s);
		var bytes = w.reinterpret();
		var vst = U16x8.splat(42), vlf = U16x8.splat(10), vcr = U16x8.splat(13), vls = U16x8.splat(0x2028), vps = U16x8.splat(0x2029);
		while (i + 8 <= to) {
			var v = U16x8.loadSpan(bytes, 2 * i);
			var m = (v.eq(vst) | v.eq(vlf) | v.eq(vcr) | v.eq(vls) | v.eq(vps)).asI8x16().bitmask();
			if (m != 0) return i + (ctz16(m) >> 1);
			i += 8;
		}
		while (i < to) {
			var c:Int = w[i];
			if (c == 42 || c == 10 || c == 13 || c == 0x2028 || c == 0x2029) return i;
			i++;
		}
		return to;
	}

	static inline function ctz16(m:Int):Int {
		var k = 0;
		if ((m & 0xFF) == 0) {
			m >>>= 8;
			k += 8;
		}
		if ((m & 0x0F) == 0) {
			m >>>= 4;
			k += 4;
		}
		if ((m & 0x03) == 0) {
			m >>>= 2;
			k += 2;
		}
		if ((m & 0x01) == 0) k += 1;
		return k;
	}
	#end
}

// A token's kind: a punctuator of one character is its code, the others
// are below.
class Tok {
	public static inline var EOF = 0;
	public static inline var NUMBER = 256;
	public static inline var STRING = 257;
	public static inline var TEMPLATE = 258;
	public static inline var IDENT = 259;
	public static inline var REGEXP = 260;
	public static inline var PRIVATE_NAME = 261;
	// (two characters and more)
	public static inline var MUL_ASSIGN = 262;
	public static inline var DIV_ASSIGN = 263;
	public static inline var MOD_ASSIGN = 264;
	public static inline var PLUS_ASSIGN = 265;
	public static inline var MINUS_ASSIGN = 266;
	public static inline var SHL_ASSIGN = 267;
	public static inline var SAR_ASSIGN = 268;
	public static inline var SHR_ASSIGN = 269;
	public static inline var AND_ASSIGN = 270;
	public static inline var XOR_ASSIGN = 271;
	public static inline var OR_ASSIGN = 272;
	public static inline var POW_ASSIGN = 273;
	public static inline var LAND_ASSIGN = 274;
	public static inline var LOR_ASSIGN = 275;
	public static inline var DOUBLE_QUESTION_MARK_ASSIGN = 276;
	public static inline var DEC = 277;
	public static inline var INC = 278;
	public static inline var SHL = 279;
	public static inline var SAR = 280;
	public static inline var SHR = 281;
	public static inline var LT = 282;
	public static inline var LTE = 283;
	public static inline var GT = 284;
	public static inline var GTE = 285;
	public static inline var EQ = 286;
	public static inline var STRICT_EQ = 287;
	public static inline var NEQ = 288;
	public static inline var STRICT_NEQ = 289;
	public static inline var LAND = 290;
	public static inline var LOR = 291;
	public static inline var POW = 292;
	public static inline var ARROW = 293;
	public static inline var ELLIPSIS = 294;
	public static inline var DOUBLE_QUESTION_MARK = 295;
	public static inline var QUESTION_MARK_DOT = 296;
	// the keywords, in KEYWORDS' order
	public static inline var NULL = 300;
	public static inline var FALSE = 301;
	public static inline var TRUE = 302;
	public static inline var IF = 303;
	public static inline var ELSE = 304;
	public static inline var RETURN = 305;
	public static inline var VAR = 306;
	public static inline var THIS = 307;
	public static inline var DELETE = 308;
	public static inline var VOID = 309;
	public static inline var TYPEOF = 310;
	public static inline var NEW = 311;
	public static inline var IN = 312;
	public static inline var INSTANCEOF = 313;
	public static inline var DO = 314;
	public static inline var WHILE = 315;
	public static inline var FOR = 316;
	public static inline var BREAK = 317;
	public static inline var CONTINUE = 318;
	public static inline var SWITCH = 319;
	public static inline var CASE = 320;
	public static inline var DEFAULT = 321;
	public static inline var THROW = 322;
	public static inline var TRY = 323;
	public static inline var CATCH = 324;
	public static inline var FINALLY = 325;
	public static inline var FUNCTION = 326;
	public static inline var DEBUGGER = 327;
	public static inline var WITH = 328;
	public static inline var CLASS = 329;
	public static inline var CONST = 330;
	public static inline var ENUM = 331;
	public static inline var EXPORT = 332;
	public static inline var EXTENDS = 333;
	public static inline var IMPORT = 334;
	public static inline var SUPER = 335;
	// (reserved in strict code)
	public static inline var IMPLEMENTS = 336;
	public static inline var INTERFACE = 337;
	public static inline var LET = 338;
	public static inline var PACKAGE = 339;
	public static inline var PRIVATE = 340;
	public static inline var PROTECTED = 341;
	public static inline var PUBLIC = 342;
	public static inline var STATIC = 343;
	public static inline var YIELD = 344;
	// (reserved in async functions and modules)
	public static inline var AWAIT = 345;

	public static inline var FIRST_KEYWORD = 300;
	public static inline var LAST_KEYWORD = 335;
	public static inline var LAST_STRICT_KEYWORD = 344;
	public static inline var LAST_ANY_KEYWORD = 345;

	public static final KEYWORDS = ["null", "false", "true", "if", "else", "return", "var", "this", "delete", "void", "typeof", "new", "in",
		"instanceof", "do", "while", "for", "break", "continue", "switch", "case", "default", "throw", "try", "catch", "finally", "function", "debugger",
		"with", "class", "const", "enum", "export", "extends", "import", "super", "implements", "interface", "let", "package", "private", "protected",
		"public", "static", "yield", "await"];
}

// (a place in the source to come back to: js_parse_get_pos)
class LexPos {
	public var pos:Int;
	public var lastPos:Int;
	public var gotLf:Bool;
	public function new(pos:Int, lastPos:Int, gotLf:Bool) {
		this.pos = pos;
		this.lastPos = lastPos;
		this.gotLf = gotLf;
	}
}

class Lexer {
	static inline var C_IDENT_PART = 1;
	static inline var C_WS = 2;
	static inline var C_WS_OR_LF = 4;

	static var keywords:Map<String, Int> = null;
	static var ascii1:haxe.ds.Vector<String> = null;
	static var charClass:haxe.ds.Vector<Int> = null;
	static inline var INTERN_MASK = 4095;
	static var internHash:haxe.ds.Vector<Int> = null;
	static var internStr:haxe.ds.Vector<String> = null;

	var src:String;
	var end:Int;
	// (the next character to read; the end of the token before)
	var pos = 0;
	var lastPos = 0;
	// the token: its kind, where it starts, its text (an identifier's name,
	// a string's value, a template part's cooked text or null, a regular
	// expression's body), its number, and what the parser asks of it
	var tok = 0;
	var tokPos = 0;
	var str:String = null;
	var raw:String = null;
	var num = 0.0;
	var gotLf = false;
	var hasEscape = false;
	var reservedIdent = false;
	// (a string's quote; a template part's end: '`' or '{')
	var sep = 0;

	function new(src:String) {
		this.src = src;
		end = src.length;
		if (keywords == null) {
			keywords = new Map();
			for (i in 0...Tok.KEYWORDS.length) keywords.set(Tok.KEYWORDS[i], Tok.FIRST_KEYWORD + i);
			ascii1 = new haxe.ds.Vector(128);
			charClass = new haxe.ds.Vector(128);
			for (i in 0...128) {
				ascii1[i] = String.fromCharCode(i);
				var f = 0;
				if ((i >= 97 && i <= 122) || (i >= 65 && i <= 90) || (i >= 48 && i <= 57) || i == 95 || i == 36) f |= C_IDENT_PART;
				if (i == 32 || i == 9 || i == 11 || i == 12) f |= C_WS | C_WS_OR_LF;
				if (i == 10 || i == 13) f |= C_WS_OR_LF;
				charClass[i] = f;
			}
			internHash = new haxe.ds.Vector(INTERN_MASK + 1);
			internStr = new haxe.ds.Vector(INTERN_MASK + 1);
		}
	}

	// (a name no binding in module code may have)
	public static function keywordOf(name:String):Bool {
		var k = keywords.get(name);
		return k != null && k <= Tok.LAST_ANY_KEYWORD;
	}

	// whether a keyword's token is reserved where the parser is (token_is_reserved)
	function reserved(k:Int):Bool return k <= Tok.LAST_KEYWORD;

	function fail(message:String, at = -1):Dynamic {
		var p = at < 0 ? tokPos : at, line = 1, start = 0;
		for (i in 0...(p < end ? p : end)) if (StringTools.fastCodeAt(src, i) == 10) {
			line++;
			start = i + 1;
		}
		#if helder_jit3
		throw "SyntaxError: " + message + " (line " + line + ", column " + (p - start + 1) + ")";
		#else
		return Lib.error("SyntaxError", message + " (line " + line + ", column " + (p - start + 1) + ")");
		#end
	}

	inline function at(i:Int):Int return i < end ? StringTools.fastCodeAt(src, i) : 0;

	function getPos():LexPos return new LexPos(tokPos, lastPos, gotLf);

	function seek(p:LexPos) {
		pos = p.pos;
		lastPos = p.lastPos;
		gotLf = p.gotLf;
		nextToken();
	}

	inline function seekPos(tp:Int, lp:Int, lf:Bool) {
		pos = tp;
		lastPos = lp;
		gotLf = lf;
		nextToken();
	}

	static inline function digit(c:Int):Bool return c >= 48 && c <= 57;

	static function hex(c:Int):Int return c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : c >= 65 && c <= 70 ? c - 55 : -1;

	public static function lineTerminator(c:Int):Bool return c == 10 || c == 13 || c == 0x2028 || c == 0x2029;

	static function space(c:Int):Bool
		return c == 32 || c == 9 || c == 11 || c == 12 || c == 0xa0 || c == 0xfeff || c == 0x1680 || c >= 0x2000 && c <= 0x200a || c == 0x202f || c == 0x205f
			|| c == 0x3000;

	// (ID_Start and ID_Continue outside ASCII: whatever is no space, line
	// terminator or punctuation of the general block; Unicode's tables are
	// helder.js.UnicodeProperties', not linked for this)
	static function identStart(c:Int):Bool
		return c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 36 || c == 95 || c >= 0x80 && !space(c) && !lineTerminator(c) && !(c >= 0x2000 && c <= 0x206f)
			&& c != 0xd7 && c != 0xf7 && !(c > 0xa0 && c < 0xaa) && c != 0xab && c != 0xbb && c != 0xac && c != 0xae && c != 0xb1 && c != 0xb6 && c != 0xbf;

	static function identPart(c:Int):Bool return identStart(c) || digit(c) || c == 0x200c || c == 0x200d;

	// a code point at i (a surrogate pair as one), its length in `width`
	var width = 1;
	function codePoint(i:Int):Int {
		var c = at(i);
		width = 1;
		if (c >= 0xd800 && c < 0xdc00) {
			var d = at(i + 1);
			if (d >= 0xdc00 && d < 0xe000) {
				width = 2;
				return 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
			}
		}
		return c;
	}

	static function addCodePoint(b:StringBuf, c:Int) {
		if (c < 0x10000) b.addChar(c);
		else {
			c -= 0x10000;
			b.addChar(0xd800 + (c >> 10));
			b.addChar(0xdc00 + (c & 0x3ff));
		}
	}

	// \uXXXX or \u{X...} at i (after the backslash, at the u): its code point
	// or -1, `width` its length
	function unicodeEscape(i:Int):Int {
		if (at(i) != 117) return -1;
		var p = i + 1, v = 0;
		if (at(p) == 123) {
			p++;
			var n = 0;
			while (true) {
				var h = hex(at(p));
				if (h < 0) break;
				v = v * 16 + h;
				if (v > 0x10ffff) return -1;
				p++;
				n++;
			}
			if (n == 0 || at(p) != 125) return -1;
			p++;
		} else {
			for (_ in 0...4) {
				var h = hex(at(p));
				if (h < 0) return -1;
				v = v * 16 + h;
				p++;
			}
		}
		width = p - i;
		return v;
	}

	function eqSub(start:Int, word:String):Bool {
		var n = word.length;
		var i = 1;
		while (i < n) {
			if (StringTools.fastCodeAt(src, start + i) != StringTools.fastCodeAt(word, i)) return false;
			i++;
		}
		return true;
	}

	function matchKeyword(start:Int, len:Int, first:Int):Int {
		switch len {
			case 2:
				if (first == 105) { // i
					var c1 = StringTools.fastCodeAt(src, start + 1);
					if (c1 == 102) return Tok.IF;
					if (c1 == 110) return Tok.IN;
				} else if (first == 100 && StringTools.fastCodeAt(src, start + 1) == 111) return Tok.DO;
			case 3:
				switch first {
					case 118: if (eqSub(start, "var")) return Tok.VAR;
					case 110: if (eqSub(start, "new")) return Tok.NEW;
					case 102: if (eqSub(start, "for")) return Tok.FOR;
					case 116: if (eqSub(start, "try")) return Tok.TRY;
					case 108: if (eqSub(start, "let")) return Tok.LET;
					case _:
				}
			case 4:
				switch first {
					case 110: if (eqSub(start, "null")) return Tok.NULL;
					case 116:
						if (eqSub(start, "this")) return Tok.THIS;
						if (eqSub(start, "true")) return Tok.TRUE;
					case 101:
						if (eqSub(start, "else")) return Tok.ELSE;
						if (eqSub(start, "enum")) return Tok.ENUM;
					case 118: if (eqSub(start, "void")) return Tok.VOID;
					case 99: if (eqSub(start, "case")) return Tok.CASE;
					case 119: if (eqSub(start, "with")) return Tok.WITH;
					case _:
				}
			case 5:
				switch first {
					case 99:
						if (eqSub(start, "const")) return Tok.CONST;
						if (eqSub(start, "class")) return Tok.CLASS;
						if (eqSub(start, "catch")) return Tok.CATCH;
					case 102: if (eqSub(start, "false")) return Tok.FALSE;
					case 119: if (eqSub(start, "while")) return Tok.WHILE;
					case 98: if (eqSub(start, "break")) return Tok.BREAK;
					case 116: if (eqSub(start, "throw")) return Tok.THROW;
					case 115: if (eqSub(start, "super")) return Tok.SUPER;
					case 121: if (eqSub(start, "yield")) return Tok.YIELD;
					case 97: if (eqSub(start, "await")) return Tok.AWAIT;
					case _:
				}
			case 6:
				switch first {
					case 114: if (eqSub(start, "return")) return Tok.RETURN;
					case 116: if (eqSub(start, "typeof")) return Tok.TYPEOF;
					case 100: if (eqSub(start, "delete")) return Tok.DELETE;
					case 115:
						if (eqSub(start, "switch")) return Tok.SWITCH;
						if (eqSub(start, "static")) return Tok.STATIC;
					case 101: if (eqSub(start, "export")) return Tok.EXPORT;
					case 105: if (eqSub(start, "import")) return Tok.IMPORT;
					case 112: if (eqSub(start, "public")) return Tok.PUBLIC;
					case _:
				}
			case 7:
				switch first {
					case 100: if (eqSub(start, "default")) return Tok.DEFAULT;
					case 102: if (eqSub(start, "finally")) return Tok.FINALLY;
					case 101: if (eqSub(start, "extends")) return Tok.EXTENDS;
					case 112:
						if (eqSub(start, "private")) return Tok.PRIVATE;
						if (eqSub(start, "package")) return Tok.PACKAGE;
					case _:
				}
			case 8:
				switch first {
					case 102: if (eqSub(start, "function")) return Tok.FUNCTION;
					case 99: if (eqSub(start, "continue")) return Tok.CONTINUE;
					case 100: if (eqSub(start, "debugger")) return Tok.DEBUGGER;
					case _:
				}
			case 9:
				switch first {
					case 105: if (eqSub(start, "interface")) return Tok.INTERFACE;
					case 112: if (eqSub(start, "protected")) return Tok.PROTECTED;
					case _:
				}
			case 10:
				if (first == 105) {
					if (eqSub(start, "instanceof")) return Tok.INSTANCEOF;
					if (eqSub(start, "implements")) return Tok.IMPLEMENTS;
				}
			case _:
		}
		return -1;
	}

	function internIdent(start:Int, len:Int):String {
		if (len == 1) {
			var fc = StringTools.fastCodeAt(src, start);
			return fc < 128 ? ascii1[fc] : src.substring(start, start + 1);
		}
		var endP = start + len;
		if (len > 32) return src.substring(start, endP);
		var h = -2128831035;
		var i = start;
		while (i < endP) {
			h = (h ^ StringTools.fastCodeAt(src, i)) * 16777619;
			i++;
		}
		var slot = h & INTERN_MASK;
		var cached = internStr[slot];
		if (cached != null && internHash[slot] == h && cached.length == len) {
			var eq = true;
			var j = 0;
			while (j < len) {
				if (StringTools.fastCodeAt(cached, j) != StringTools.fastCodeAt(src, start + j)) {
					eq = false;
					break;
				}
				j++;
			}
			if (eq) return cached;
		}
		var s = src.substring(start, endP);
		internHash[slot] = h;
		internStr[slot] = s;
		return s;
	}

	// fast ASCII identifier or keyword starting at pos with first char `first`
	function asciiIdentToken(first:Int) {
		var start = pos;
		var p = start + 1;
		var cc = charClass;
		while (p < end) {
			var c = StringTools.fastCodeAt(src, p);
			if (c < 128) {
				if ((cc[c] & C_IDENT_PART) != 0) {
					p++;
					continue;
				}
				if (c == 92) {
					identToken(ident(first, false));
					return;
				}
				break;
			}
			identToken(ident(first, false));
			return;
		}
		pos = p;
		hasEscape = false;
		reservedIdent = false;
		var len = p - start;
		if (len == 1) {
			str = ascii1[first];
			tok = Tok.IDENT;
			return;
		}
		if (first >= 97 && first <= 122 && len <= 10) {
			var k = matchKeyword(start, len, first);
			if (k >= 0) {
				str = Tok.KEYWORDS[k - Tok.FIRST_KEYWORD];
				tok = reserved(k) ? k : Tok.IDENT;
				return;
			}
		}
		if (skipIdents) {
			// (but `of`, no keyword: skipParens tells a for-of head by it)
			str = len == 2 && first == 111 && StringTools.fastCodeAt(src, start + 1) == 102 ? "of" : "";
			tok = Tok.IDENT;
			return;
		}
		str = internIdent(start, len);
		tok = Tok.IDENT;
	}

	// an identifier from pos (its first character read as c already): parse_ident
	function ident(first:Int, isPrivate:Bool):String {
		var b:StringBuf = null, start = pos, c = first;
		hasEscape = false;
		var p = pos, cc = charClass;
		// (ASCII without escapes: a slice of the source)
		while (p < end) {
			c = StringTools.fastCodeAt(src, p);
			if (c < 128) {
				if ((cc[c] & C_IDENT_PART) != 0) {
					p++;
					continue;
				}
				if (c == 92) break;
				pos = p;
				return internIdent(start, p - start);
			}
			break;
		}
		if (p >= end) {
			pos = p;
			return internIdent(start, p - start);
		}
		b = new StringBuf();
		b.add(src.substring(start, p));
		var begin = p == start;
		while (true) {
			c = codePoint(p);
			var w = width;
			if (c == 92) {
				c = unicodeEscape(p + 1);
				if (c < 0) fail("invalid unicode escape in identifier", p);
				w = width + 1;
				hasEscape = true;
			}
			if (!(begin ? identStart(c) : identPart(c))) {
				if (hasEscape && w > 1 && at(p) == 92) fail("invalid escaped character in identifier", p);
				break;
			}
			begin = false;
			addCodePoint(b, c);
			p += w;
		}
		pos = p;
		return b.toString();
	}

	function identToken(name:String) {
		str = name;
		reservedIdent = false;
		tok = Tok.IDENT;
		var len = name.length;
		if (len >= 2 && len <= 10) {
			var k = keywords.get(name);
			if (k != null && reserved(k)) {
				// (a keyword written with an escape is no keyword, and no identifier either)
				if (hasEscape) reservedIdent = true;
				else tok = k;
			}
		}
	}

	var plainString = false;
	var skipMode = false;
	var skipIdents = false;

	// a string's contents from pos to its quote (js_parse_string), or a
	// template part's cooked text (strict: no octal); null where a template
	// has an escape that is none
	function string(quote:Int, template:Bool):String {
		var p = pos, start = p;
		plainString = false;
		if (skipMode) {
			if (template) {
				while (true) {
					p = LexScan.stopTemplate(src, p, end);
					if (p >= end) fail("unexpected end of template", p);
					var c = StringTools.fastCodeAt(src, p);
					if (c == 96 || (c == 36 && at(p + 1) == 123)) {
						pos = p;
						plainString = true;
						return "";
					}
					if (c == 92) {
						p += 2;
						if (p - 1 < end && at(p - 1) == 13 && at(p) == 10) p++;
						continue;
					}
					p++;
				}
			} else {
				while (true) {
					p = LexScan.stopString(src, p, end, quote);
					if (p >= end) fail("unexpected end of string", p);
					var c = StringTools.fastCodeAt(src, p);
					if (c == quote) {
						pos = p;
						plainString = true;
						return "";
					}
					if (c == 10 || c == 13) fail("unexpected end of string", p);
					p += 2;
					if (p - 1 < end && at(p - 1) == 13 && at(p) == 10) p++;
				}
			}
		}
		// fast path: plain string/template part with no escapes (or CR in template)
		if (template) {
			while (true) {
				p = LexScan.stopTemplate(src, p, end);
				if (p >= end) fail("unexpected end of template", p);
				var c = StringTools.fastCodeAt(src, p);
				if (c == 96 || (c == 36 && at(p + 1) == 123)) {
					pos = p;
					plainString = true;
					var len = p - start;
					if (len == 0) return "";
					if (len == 1) {
						var fc = StringTools.fastCodeAt(src, start);
						if (fc < 128) return ascii1[fc];
					}
					return src.substring(start, p);
				}
				if (c == 13 || c == 92) break;
				p++;
			}
		} else {
			p = LexScan.stopString(src, p, end, quote);
			if (p >= end) fail("unexpected end of string", p);
			var c = StringTools.fastCodeAt(src, p);
			if (c == quote) {
				pos = p;
				plainString = true;
				var len = p - start;
				if (len == 0) return "";
				if (len == 1) {
					var fc = StringTools.fastCodeAt(src, start);
					return fc < 128 ? ascii1[fc] : src.substring(start, p);
				}
				if (len <= 24) return internIdent(start, len);
				return src.substring(start, p);
			}
			if (c == 10 || c == 13) fail("unexpected end of string", p);
		}
		var b = new StringBuf();
		if (p > start) b.addSub(src, start, p - start);
		while (true) {
			var runStart = p;
			p = template ? LexScan.stopTemplate(src, p, end) : LexScan.stopString(src, p, end, quote);
			if (p > runStart) b.addSub(src, runStart, p - runStart);
			if (p >= end) {
				fail(template ? "unexpected end of template" : "unexpected end of string", p);
			}
			var c = StringTools.fastCodeAt(src, p);
			if (template) {
				if (c == 96 || (c == 36 && at(p + 1) == 123)) break;
				if (c == 13) {
					// (CR and CRLF are LF in a template)
					if (at(p + 1) == 10) p++;
					b.addChar(10);
					p++;
					continue;
				}
			} else {
				if (c == quote) break;
				if (c == 10 || c == 13) fail("unexpected end of string", p);
			}
			p++;
			if (c != 92) {
				b.addChar(c);
				continue;
			}
			c = at(p);
			switch c {
				case 110: c = 10;
				case 116: c = 9;
				case 114: c = 13;
				case 98: c = 8;
				case 102: c = 12;
				case 118: c = 11;
				case 13 | 10 | 0x2028 | 0x2029:
					// (a line continuation)
					if (c == 13 && at(p + 1) == 10) p++;
					p++;
					continue;
				case 120:
					var h1 = hex(at(p + 1)), h2 = hex(at(p + 2));
					if (h1 < 0 || h2 < 0) {
						if (template) return invalidTemplate(p);
						fail("invalid hexadecimal escape sequence", p);
					}
					c = h1 * 16 + h2;
					p += 2;
				case 117:
					var v = unicodeEscape(p);
					if (v < 0) {
						if (template) return invalidTemplate(p);
						fail("invalid unicode escape sequence", p);
					}
					addCodePoint(b, v);
					p += width;
					continue;
				case _:
					if (c >= 48 && c <= 57) {
						if (c == 48 && !digit(at(p + 1))) c = 0;
						else {
							if (template) return invalidTemplate(p);
							// (strict code: \1 to \9 and \0 before a digit)
							if (strict()) fail(c >= 56 ? "\\8 and \\9 are not allowed in strict mode" : "octal escape sequences are not allowed in strict mode", p);
							if (c < 56) {
								var v = c - 48;
								if (at(p + 1) >= 48 && at(p + 1) <= 55) {
									v = v * 8 + at(++p) - 48;
									if (v < 32 && at(p + 1) >= 48 && at(p + 1) <= 55) v = v * 8 + at(++p) - 48;
								}
								c = v;
							}
						}
					} else if (p >= end) fail("unexpected end of string", p);
			}
			b.addChar(c);
			p++;
		}
		pos = p;
		return b.toString();
	}

	function strict():Bool return true;

	// (a template part with an escape that is none: its end found, no cooked text)
	function invalidTemplate(p:Int):String {
		while (p < end) {
			var c = at(p);
			if (c == 92) p++;
			else if (c == 96 || c == 36 && at(p + 1) == 123) break;
			p++;
		}
		if (p >= end) fail("unexpected end of template", p);
		pos = p;
		return null;
	}

	// a template's part from pos (after ` or }): the token TEMPLATE, its
	// cooked text (null: an invalid escape), raw text and what ends it
	function templatePart() {
		var start = pos;
		str = string(96, true);
		if (plainString) raw = str;
		else {
			var r = src.substring(start, pos);
			raw = r.indexOf("\r") < 0 ? r : StringTools.replace(StringTools.replace(r, "\r\n", "\n"), "\r", "\n");
		}
		if (at(pos) == 96) {
			sep = 96;
			pos++;
		} else {
			sep = 123;
			pos += 2;
		}
		tok = Tok.TEMPLATE;
	}

	// a regular expression literal from tokPos (its /): body in str, flags in raw
	function regexp() {
		var p = tokPos + 1, inClass = false;
		while (true) {
			if (p >= end) fail("unexpected end of regexp", p);
			var c = at(p);
			if (lineTerminator(c)) fail("unexpected line terminator in regexp", p);
			if (c == 92) {
				p++;
				if (p >= end || lineTerminator(at(p))) fail("unexpected line terminator in regexp", p);
			} else if (c == 91) inClass = true;
			else if (c == 93) inClass = false;
			else if (c == 47 && !inClass) break;
			p++;
		}
		str = skipMode ? "" : src.substring(tokPos + 1, p);
		p++;
		var f = p;
		while (p < end) {
			var c = codePoint(p);
			if (c == 92) fail("invalid regular expression flags", p);
			if (!identPart(c)) break;
			p += width;
		}
		raw = src.substring(f, p);
		pos = p;
		tok = Tok.REGEXP;
	}

	function number() {
		var p = pos, c = at(p), radix = 10, start = p;
		var underscore = false;
		if (c == 48) {
			var d = at(p + 1) | 32;
			radix = d == 120 ? 16 : d == 111 ? 8 : d == 98 ? 2 : 10;
			if (radix != 10) {
				p += 2;
				var v = 0.0, n = 0, sepOk = false;
				while (true) {
					c = at(p);
					if (c == 95) {
						if (!sepOk) fail("numeric separators are not allowed here", p);
						sepOk = false;
						p++;
						continue;
					}
					var h = hex(c);
					if (h < 0 || h >= radix) break;
					v = v * radix + h;
					n++;
					sepOk = true;
					p++;
				}
				if (n == 0) fail("invalid number literal", p);
				if (!sepOk) fail("numeric separators are not allowed at the end of numeric literals", p);
				num = v;
				return finishNumber(p, true);
			}
			if (digit(at(p + 1))) {
				// (a legacy octal or a decimal with a leading zero)
				if (strict()) fail("octal literals are not allowed in strict mode", p);
				var q = p + 1, octal = true;
				while (digit(at(q))) {
					if (at(q) >= 56) octal = false;
					q++;
				}
				if (octal) {
					var v = 0.0;
					for (i in p + 1...q) v = v * 8 + at(i) - 48;
					num = v;
					return finishNumber(q, false);
				}
			} else if (at(p + 1) == 95) fail("numeric separator can not be used after leading 0", p + 1);
		}
		var leadingZero = c == 48 && digit(at(p + 1));
		inline function digits() {
			var any = false, last = false;
			while (true) {
				c = at(p);
				if (c == 95) {
					if (!last) fail("numeric separators are not allowed here", p);
					underscore = true;
					last = false;
					p++;
					continue;
				}
				if (!digit(c)) break;
				any = true;
				last = true;
				p++;
			}
			if (any && !last) fail("numeric separators are not allowed at the end of numeric literals", p);
			return any;
		}
		var whole = digits();
		var hasFracOrExp = false;
		if (at(p) == 46) {
			hasFracOrExp = true;
			p++;
			if (at(p) == 95) fail("numeric separators are not allowed here", p);
			var frac = digits();
			if (!whole && !frac) fail("invalid number literal", p);
		}
		if ((at(p) | 32) == 101) {
			hasFracOrExp = true;
			var q = p + 1;
			if (at(q) == 43 || at(q) == 45) q++;
			if (!digit(at(q))) fail("invalid number literal", q);
			p = q;
			digits();
		}
		if (skipMode) {
			num = 0.0;
		} else if (!hasFracOrExp && !underscore && p - start <= 15) {
			var v = 0.0;
			for (i in start...p) v = v * 10 + (at(i) - 48);
			num = v;
		} else {
			var text = src.substring(start, p);
			if (underscore) text = StringTools.replace(text, "_", "");
			num = #if helder_jit3 Std.parseFloat(text) #else Seed.numeric(text) #end;
		}
		finishNumber(p, !hasFracOrExp && !leadingZero);
	}

	// (a BigInt literal's text: null for a number's)
	var big:Null<String> = null;

	function finishNumber(p:Int, allowBigInt:Bool) {
		var c = codePoint(p);
		big = null;
		if (c == 110) {
			if (!allowBigInt) fail("invalid BigInt literal", p);
			big = StringTools.replace(src.substring(tokPos, p), "_", "");
			p++;
			c = codePoint(p);
		}
		// (a number is not followed by an identifier or a digit)
		if (identStart(c) || digit(c) || c == 92) fail("invalid number literal", p);
		pos = p;
		tok = Tok.NUMBER;
	}

	// (a module has none)
	function htmlComments():Bool return true;

	function nextToken() {
		lastPos = pos;
		gotLf = false;
		var p = pos;
		while (true) {
			tokPos = p;
			var c = at(p);
			if (c < 0x80) switch c {
				case 0:
					if (p >= end) {
						tok = Tok.EOF;
						pos = p;
						return;
					}
					fail("unexpected character", p);
				case 96:
					pos = p + 1;
					templatePart();
					return;
				case 39 | 34:
					pos = p + 1;
					str = string(c, false);
					sep = c;
					raw = null;
					pos++;
					tok = Tok.STRING;
					return;
				case 13 | 10:
					gotLf = true;
					p++;
					var cc = charClass;
					while (p < end) {
						var d = StringTools.fastCodeAt(src, p);
						if (d < 128 && (cc[d] & C_WS_OR_LF) != 0) p++ else break;
					}
					continue;
				case 12 | 11 | 32 | 9:
					p++;
					var cc = charClass;
					while (p < end) {
						var d = StringTools.fastCodeAt(src, p);
						if (d < 128 && (cc[d] & C_WS) != 0) p++ else break;
					}
					continue;
				case 47:
					var d = at(p + 1);
					if (d == 42) {
						p += 2;
						if (gotLf) {
							var e = src.indexOf("*/", p);
							if (e < 0 || e + 2 > end) fail("unexpected end of comment", end);
							p = e + 2;
						} else {
							while (true) {
								p = LexScan.stopBlockComment(src, p, end);
								if (p >= end) fail("unexpected end of comment", p);
								c = StringTools.fastCodeAt(src, p);
								if (c == 42) {
									if (at(p + 1) == 47) {
										p += 2;
										break;
									}
									p++;
								} else {
									gotLf = true;
									var e = src.indexOf("*/", p + 1);
									if (e < 0 || e + 2 > end) fail("unexpected end of comment", end);
									p = e + 2;
									break;
								}
							}
						}
						continue;
					}
					if (d == 47) {
						p = LexScan.stopLineComment(src, p + 2, end);
						continue;
					}
					if (d == 61) return punct(Tok.DIV_ASSIGN, p + 2);
					return punct(47, p + 1);
				case 92:
					pos = p;
					identToken(ident(c, false));
					hasEscape = true;
					if (keywords.exists(str) && reserved(keywords.get(str))) reservedIdent = true;
					return;
				case 35:
					// (a hashbang: the source's first line)
					if (p == 0 && at(1) == 33) {
						p = LexScan.stopLineComment(src, 2, end);
						continue;
					}
					// (a private name)
					pos = p + 1;
					var d = codePoint(pos);
					if (!identStart(d) && d != 92) fail("invalid first character of private name", p);
					str = "#" + ident(d, true);
					tok = Tok.PRIVATE_NAME;
					return;
				case 46:
					var d = at(p + 1);
					if (d == 46 && at(p + 2) == 46) return punct(Tok.ELLIPSIS, p + 3);
					if (digit(d)) {
						pos = p;
						number();
						return;
					}
					return punct(46, p + 1);
				case 42:
					if (at(p + 1) == 61) return punct(Tok.MUL_ASSIGN, p + 2);
					if (at(p + 1) == 42) return at(p + 2) == 61 ? punct(Tok.POW_ASSIGN, p + 3) : punct(Tok.POW, p + 2);
					return punct(42, p + 1);
				case 37:
					return at(p + 1) == 61 ? punct(Tok.MOD_ASSIGN, p + 2) : punct(37, p + 1);
				case 43:
					return at(p + 1) == 61 ? punct(Tok.PLUS_ASSIGN, p + 2) : at(p + 1) == 43 ? punct(Tok.INC, p + 2) : punct(43, p + 1);
				case 45:
					// (Annex B's -->: a comment where a line, or the source, starts)
					if (at(p + 1) == 45 && at(p + 2) == 62 && (gotLf || lastPos == 0) && htmlComments()) {
						p = LexScan.stopLineComment(src, p + 3, end);
						continue;
					}
					return at(p + 1) == 61 ? punct(Tok.MINUS_ASSIGN, p + 2) : at(p + 1) == 45 ? punct(Tok.DEC, p + 2) : punct(45, p + 1);
				case 60:
					if (at(p + 1) == 33 && at(p + 2) == 45 && at(p + 3) == 45 && htmlComments()) {
						p = LexScan.stopLineComment(src, p + 4, end);
						continue;
					}
					if (at(p + 1) == 61) return punct(Tok.LTE, p + 2);
					if (at(p + 1) == 60) return at(p + 2) == 61 ? punct(Tok.SHL_ASSIGN, p + 3) : punct(Tok.SHL, p + 2);
					return punct(Tok.LT, p + 1);
				case 62:
					if (at(p + 1) == 61) return punct(Tok.GTE, p + 2);
					if (at(p + 1) == 62) {
						if (at(p + 2) == 62) return at(p + 3) == 61 ? punct(Tok.SHR_ASSIGN, p + 4) : punct(Tok.SHR, p + 3);
						return at(p + 2) == 61 ? punct(Tok.SAR_ASSIGN, p + 3) : punct(Tok.SAR, p + 2);
					}
					return punct(Tok.GT, p + 1);
				case 61:
					if (at(p + 1) == 61) return at(p + 2) == 61 ? punct(Tok.STRICT_EQ, p + 3) : punct(Tok.EQ, p + 2);
					return at(p + 1) == 62 ? punct(Tok.ARROW, p + 2) : punct(61, p + 1);
				case 33:
					if (at(p + 1) == 61) return at(p + 2) == 61 ? punct(Tok.STRICT_NEQ, p + 3) : punct(Tok.NEQ, p + 2);
					return punct(33, p + 1);
				case 38:
					if (at(p + 1) == 61) return punct(Tok.AND_ASSIGN, p + 2);
					if (at(p + 1) == 38) return at(p + 2) == 61 ? punct(Tok.LAND_ASSIGN, p + 3) : punct(Tok.LAND, p + 2);
					return punct(38, p + 1);
				case 94:
					return at(p + 1) == 61 ? punct(Tok.XOR_ASSIGN, p + 2) : punct(94, p + 1);
				case 124:
					if (at(p + 1) == 61) return punct(Tok.OR_ASSIGN, p + 2);
					if (at(p + 1) == 124) return at(p + 2) == 61 ? punct(Tok.LOR_ASSIGN, p + 3) : punct(Tok.LOR, p + 2);
					return punct(124, p + 1);
				case 63:
					if (at(p + 1) == 63) return at(p + 2) == 61 ? punct(Tok.DOUBLE_QUESTION_MARK_ASSIGN, p + 3) : punct(Tok.DOUBLE_QUESTION_MARK, p + 2);
					// (?. but not before a digit: a ? b : .5)
					if (at(p + 1) == 46 && !digit(at(p + 2))) return punct(Tok.QUESTION_MARK_DOT, p + 2);
					return punct(63, p + 1);
				case _:
					if (digit(c)) {
						pos = p;
						number();
						return;
					}
					if (c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 36 || c == 95) {
						pos = p;
						asciiIdentToken(c);
						return;
					}
					if (c < 32 || c == 64 || c == 127) fail("unexpected character", p);
					return punct(c, p + 1);
			} else {
				if (c == 0x2028 || c == 0x2029) {
					gotLf = true;
					p++;
					continue;
				}
				if (space(c)) {
					p++;
					continue;
				}
				var d = codePoint(p);
				if (identStart(d)) {
					pos = p;
					identToken(ident(d, false));
					return;
				}
				fail("unexpected character", p);
			}
		}
	}

	inline function punct(t:Int, next:Int) {
		tok = t;
		pos = next;
	}

	// the token after this one, without taking it (peek_token): its kind,
	// a line break before it in peekLf
	var peekLf = false;
	function peek():Int {
		var t = tok, s = str, r = raw, n = num, tp = tokPos, he = hasEscape, ri = reservedIdent, sp = sep, lf = gotLf, pp = pos, lp = lastPos;
		nextToken();
		var out = tok;
		peekLf = gotLf;
		tok = t;
		str = s;
		raw = r;
		num = n;
		tokPos = tp;
		hasEscape = he;
		reservedIdent = ri;
		sep = sp;
		gotLf = lf;
		pos = pp;
		lastPos = lp;
		return out;
	}
}
