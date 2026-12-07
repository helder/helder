package helder.engine.css;

import helder.core.css.Css;
import helder.engine.css.CssSelector;
import helder.engine.dom.Element;

using StringTools;

// The elements some selectors' subjects may be, by what each subject
// compound asks of one: an id, else a class, a tag or an attribute (one is
// enough: without it the selector matches neither before nor after); all,
// where one asks none (`*`, a pseudo-class alone). CssInvalidation's, for
// what a change restyles past its element.
class CssReach {
	public var all(default, null) = false;
	public var empty(default, null) = true;

	// (lowercased, as a quirks document matches ids and classes)
	final classes = new Map<String, Bool>();
	final ids = new Map<String, Bool>();
	final tags = new Map<String, Bool>();
	final attributes:Array<String> = [];
	var classed = false;
	var named = false;
	var tagged = false;

	public function new() {}

	// what a compound asks of its element, the rarest first: one of these (:is()'s selectors one each; null: nothing
	// that is)
	public static function subject(c:CssCompound):Null<Array<CssSimple>> {
		var best:Null<Array<CssSimple>> = null, rank = 0;
		for (x in c) {
			switch x {
				case Pseudo(Is(l) | Where(l)) if (rank < 2):
					var any:Null<Array<CssSimple>> = [];
					for (s in l) {
						var one = s.pseudo != null ? null : subject(s.compounds[s.compounds.length - 1]);
						any = any == null || one == null ? null : any.concat(one);
					}
					if (any != null && any.length > 0) {
						best = any;
						rank = 2;
					}
					continue;
				case _:
			}
			var r = switch x {
				case Id(_): 4;
				case Class(_): 3;
				case Attribute(_, _, _, _, _): 2;
				case Type(_, _): 1;
				case _: 0;
			}
			if (r > rank) {
				best = [x];
				rank = r;
			}
		}
		return best;
	}

	public function add(subject:Null<Array<CssSimple>>) {
		empty = false;
		if (subject == null) whole() else for (x in subject) if (!all) one(x);
	}

	function one(x:CssSimple)
		switch x {
			case Id(n):
				ids.set(Css.lower(n), true);
				named = true;
			case Class(n):
				classes.set(Css.lower(n), true);
				classed = true;
			case Type(n, _):
				tags.set(Css.lower(n), true);
				tagged = true;
			case Attribute(n, _, _, _, _):
				var k = Css.lower(n);
				if (attributes.indexOf(k) < 0) attributes.push(k);
			case _: whole();
		}

	function whole() {
		clear();
		empty = false;
		all = true;
	}

	public function join(r:CssReach) {
		if (r.empty || all) return;
		if (r.all) {
			whole();
			return;
		}
		empty = false;
		for (k in r.classes.keys()) classes.set(k, true);
		for (k in r.ids.keys()) ids.set(k, true);
		for (k in r.tags.keys()) tags.set(k, true);
		for (k in r.attributes) if (attributes.indexOf(k) < 0) attributes.push(k);
		classed = classed || r.classed;
		named = named || r.named;
		tagged = tagged || r.tagged;
	}

	public function copy():CssReach {
		var r = new CssReach();
		r.join(this);
		return r;
	}

	public function clear() {
		all = classed = named = tagged = false;
		empty = true;
		classes.clear();
		ids.clear();
		tags.clear();
		attributes.resize(0);
	}

	public function has(el:Element):Bool {
		if (all) return true;
		if (tagged && tags.exists(Css.lower(el.localName))) return true;
		if (named) {
			var id = el.getAttributeNS(null, "id");
			if (id != null && ids.exists(Css.lower(id))) return true;
		}
		if (classed) {
			var list = el.getAttributeNS(null, "class");
			if (list != null) {
				list = Css.lower(list);
				var start = -1, n = list.length;
				for (k in 0...n + 1) {
					var c = k < n ? list.fastCodeAt(k) : 32;
					if (c == 32 || c == 9 || c == 10 || c == 12 || c == 13) {
						if (start >= 0 && classes.exists(list.substring(start, k))) return true;
						start = -1;
					} else if (start < 0) start = k;
				}
			}
		}
		for (a in attributes) if (el.hasAttribute(a)) return true;
		return false;
	}
}
