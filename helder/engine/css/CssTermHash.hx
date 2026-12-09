package helder.engine.css;

import helder.engine.css.CssTerm;

// Terms hashed and compared by value without writing them out as text
// (CssIntern.key): the simple ones, keywords, numbers, dimensions, strings,
// delimiters and functions of those. Equal here exactly where their keys
// are: -0 apart from 0, NaN the same as itself.
class CssTermHash {
	// (whether all are simple)
	public static function simple(t:Array<CssTerm>):Bool {
		for (x in t) if (!switch x {
			case Keyword(_) | Ident(_) | Number(_, _) | Percentage(_) | Dimension(_, _) | Str(_) | Delim(_): true;
			case Func(_, args): simple(args);
			case _: false;
		}) return false;
		return true;
	}

	public static function list(t:Array<CssTerm>):Int {
		var h = t.length;
		for (x in t) h = h * 31 + hash(x);
		return h;
	}

	// (any term; one not simple all of its kind alike)
	public static function hash(t:CssTerm):Int
		return switch t {
			case Keyword(n) | Ident(n) | Str(n) | Delim(n): string(n);
			case Number(v, _) | Percentage(v): number(v);
			case Dimension(v, u): number(v) * 31 + string(u);
			case Func(n, args): string(n) * 31 + list(args);
			case _: 7;
		}

	public static function same(a:Array<CssTerm>, b:Array<CssTerm>):Bool {
		if (a == b) return true;
		if (a.length != b.length) return false;
		for (k in 0...a.length) if (!term(a[k], b[k])) return false;
		return true;
	}

	// (simple terms by value; any other the same only as one object)
	public static function term(a:CssTerm, b:CssTerm):Bool
		return switch a {
			case Keyword(n): switch b {
					case Keyword(m): n == m;
					case _: false;
				}
			case Ident(n): switch b {
					case Ident(m): n == m;
					case _: false;
				}
			case Number(v, i): switch b {
					case Number(w, j): equal(v, w) && i == j;
					case _: false;
				}
			case Percentage(v): switch b {
					case Percentage(w): equal(v, w);
					case _: false;
				}
			case Dimension(v, u): switch b {
					case Dimension(w, t): equal(v, w) && u == t;
					case _: false;
				}
			case Str(v): switch b {
					case Str(w): v == w;
					case _: false;
				}
			case Delim(v): switch b {
					case Delim(w): v == w;
					case _: false;
				}
			case Func(n, x): switch b {
					case Func(m, y): n == m && same(x, y);
					case _: false;
				}
			case _: a == b;
		}

	static inline function equal(v:Float, w:Float):Bool
		return v == w ? v != 0 || 1 / v == 1 / w : v != v && w != w;

	static inline function number(v:Float):Int
		return v != v || v > 1e7 || v < -1e7 ? 3 : Std.int(v * 64);

	static function string(s:String):Int {
		var h = s.length;
		for (k in 0...s.length) h = h * 31 + StringTools.fastCodeAt(s, k);
		return h;
	}
}
