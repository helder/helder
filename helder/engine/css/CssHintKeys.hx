package helder.engine.css;

import haxe.ds.IntMap;
import helder.engine.css.CssSheet.CssDeclared;
import helder.engine.css.CssTerm;

// Presentational hints' sharing keys by what the hints are: an SVG
// element's hints are made again each time it is styled, so their key is
// found by a hash of their terms and compared term by term, its text
// written once per distinct list, not per element.
class CssHintKeys {
	static final table = new IntMap<Array<{hints:Array<CssDeclared>, key:String}>>();
	static var count = 0;

	public static function key(hints:Array<CssDeclared>):String {
		var h = 17;
		for (d in hints) h = (h * 31 + d.id) * 31 + specified(d.value) + (d.important ? 1 : 0);
		var bucket = table.get(h);
		if (bucket == null) {
			if (count > 4096) {
				table.clear();
				count = 0;
			}
			table.set(h, bucket = []);
		}
		for (e in bucket) if (same(e.hints, hints)) return e.key;
		var k = text(hints);
		bucket.push({hints: hints, key: k});
		count++;
		return k;
	}

	public static function text(hints:Array<CssDeclared>):String
		return [for (d in hints) d.property + ":" + CssIntern.specified(d.value)].join(";");

	static function same(a:Array<CssDeclared>, b:Array<CssDeclared>):Bool {
		if (a.length != b.length) return false;
		for (k in 0...a.length) {
			var x = a[k], y = b[k];
			if (x == y) continue;
			if (x.id != y.id || x.important != y.important || x.property != y.property) return false;
			var equal = switch x.value {
				case Terms(t): switch y.value {
						case Terms(u): CssTermHash.same(t, u);
						case _: false;
					}
				case Computed(t): switch y.value {
						case Computed(u): CssTermHash.same(t, u);
						case _: false;
					}
				case Wide(w): switch y.value {
						case Wide(v): w == v;
						case _: false;
					}
				case Unresolved(w): switch y.value {
						case Unresolved(v): w == v;
						case _: false;
					}
			}
			if (!equal) return false;
		}
		return true;
	}

	static function specified(v:CssSpecified):Int
		return switch v {
			case Terms(t) | Computed(t): CssTermHash.list(t);
			case Wide(w) | Unresolved(w): w.length;
		}
}
