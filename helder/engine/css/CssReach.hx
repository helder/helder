package helder.engine.css;

import helder.core.css.Css;
import helder.engine.css.CssSelector;
import helder.engine.dom.Element;

// The elements some selectors' subjects may be, by what each subject
// compound asks of one: an id, else a class, a tag or an attribute (one is
// enough: without it the selector matches neither before nor after), else
// a state (`:focus`: the elements in it now; one that left it is restyled by
// that change); all, where one asks none (`*`, another pseudo-class
// alone). CssInvalidation's, for
// what a change restyles past its element: a bit a name, numbered by its
// CssKeys, so that joining many is cheap.
class CssReach {
	public var all(default, null) = false;
	public var empty(default, null) = true;

	final keys:CssKeys;
	final words:Array<Int> = [];

	public function new(keys:CssKeys)
		this.keys = keys;

	// what a compound asks of its element, the rarest first: one of these (:is()'s selectors one each; null: nothing
	// that is)
	public static function subject(c:CssCompound):Null<Array<CssSimple>> {
		var best:Null<Array<CssSimple>> = null, rank = 0, state:Null<CssSimple> = null;
		for (x in c) {
			switch x {
				case Pseudo(State(_, _)):
					state = x;
					continue;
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
		return best == null && state != null ? [state] : best;
	}

	// (the subjects' numbers; null: any element)
	public function add(subjects:Null<Array<Int>>) {
		empty = false;
		if (all) return;
		if (subjects == null) {
			all = true;
			return;
		}
		for (k in subjects) {
			var w = k >> 5;
			while (words.length <= w) words.push(0);
			words[w] |= 1 << (k & 31);
		}
	}

	public function join(r:CssReach) {
		if (r.empty || all) return;
		empty = false;
		if (r.all) {
			all = true;
			return;
		}
		while (words.length < r.words.length) words.push(0);
		for (i in 0...r.words.length) words[i] |= r.words[i];
	}

	public function copy():CssReach {
		var r = new CssReach(keys);
		r.join(this);
		return r;
	}

	public function clear() {
		if (empty) return;
		all = false;
		empty = true;
		for (i in 0...words.length) words[i] = 0;
	}

	inline function at(k:Null<Int>):Bool
		return k != null && k >> 5 < words.length && words[k >> 5] & (1 << (k & 31)) != 0;

	public function has(el:Element):Bool {
		if (all) return true;
		if (empty) return false;
		if (at(keys.tags.get(Css.lower(el.localName)))) return true;
		var id = CssReads.id(el);
		if (id != null && id.length > 0 && at(keys.ids.get(Css.lower(id)))) return true;
		for (c in CssReads.tokens(el)) if (at(keys.classes.get(c))) return true;
		if (keys.attributes.length > 0 && el.hasAttributes())
			for (i in 0...keys.attributes.length) if (at(keys.numbers[i]) && el.hasAttribute(keys.attributes[i])) return true;
		if (el.state != 0) for (i in 0...keys.states.length) if (el.state & keys.states[i] != 0 && at(keys.stateNumbers[i])) return true;
		return false;
	}
}

// The names subjects ask for, each a number (lowercased, as a quirks
// document matches ids and classes).
class CssKeys {
	public final classes = new Map<String, Int>();
	public final ids = new Map<String, Int>();
	public final tags = new Map<String, Int>();
	public final attributes:Array<String> = [];
	public final numbers:Array<Int> = [];
	// (the state bits a subject asks, each a number)
	public final states:Array<Int> = [];
	public final stateNumbers:Array<Int> = [];

	var count = 0;

	public function new() {}

	// (CssReach.subject's as numbers; null: any element)
	public function of(subject:Null<Array<CssSimple>>):Null<Array<Int>> {
		if (subject == null) return null;
		var out = [];
		for (x in subject) switch x {
			case Id(n): out.push(number(ids, n));
			case Class(n): out.push(number(classes, n));
			case Type(n, _): out.push(number(tags, n));
			case Attribute(n, _, _, _, _):
				var k = Css.lower(n), i = attributes.indexOf(k);
				if (i < 0) {
					i = attributes.push(k) - 1;
					numbers.push(count++);
				}
				out.push(numbers[i]);
			case Pseudo(State(bits, _)):
				var i = states.indexOf(bits);
				if (i < 0) {
					i = states.push(bits) - 1;
					stateNumbers.push(count++);
				}
				out.push(stateNumbers[i]);
			case _: return null;
		}
		return out;
	}

	function number(m:Map<String, Int>, name:String):Int {
		var k = Css.lower(name), n = m.get(k);
		if (n == null) m.set(k, n = count++);
		return n;
	}
}
