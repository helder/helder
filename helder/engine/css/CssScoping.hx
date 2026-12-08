package helder.engine.css;

import helder.engine.css.CssMatcher.CssHasCache;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;

// An @scope rule in a cascade (Cascade 6 §3.5): its scoping roots are the
// elements its start selects, or root (the style element's parent) where it
// has none, each in the @scope it is nested in; a root's scope ends at the
// elements its end selects. A sheet a document adopts has no element to be
// its root: it is the document, above them all. Its rules by pseudo-element (null: none's).
class CssScoping<T> {
	public final rules = new CssRuleIndex<T>();
	public final pseudos = new Map<String, CssRuleIndex<T>>();

	public final start:Null<Array<CssSelector>>;
	public final end:Null<Array<CssSelector>>;

	final root:Null<Element>;
	final outer:Null<CssScoping<T>>;
	final whole:Bool;

	public function new(start:Null<Array<CssSelector>>, end:Null<Array<CssSelector>>, root:Null<Element>, outer:Null<CssScoping<T>>) {
		whole = start == null && root == null && outer == null;
		this.start = start == null || outer == null || !outer.whole ? start : unrooted(start);
		this.end = end == null || !whole ? end : unrooted(end);
		this.root = root;
		this.outer = outer;
	}

	static function unrooted(list:Array<CssSelector>):Array<CssSelector>
		return [for (s in list) CssNesting.unrooted(s)].filter(s -> s != null);

	public function add(pseudo:Null<String>, s:CssSelector, value:T) {
		if (whole) {
			s = CssNesting.unrooted(s);
			if (s == null) return;
		}
		if (pseudo == null) {
			rules.add(s, value);
			return;
		}
		var i = pseudos.get(pseudo);
		if (i == null) pseudos.set(pseudo, i = new CssRuleIndex());
		i.add(s, value);
	}

	// (while the document stays as it is: an @scope's roots asked once for each element, however deep it is nested, and
	// whether each is one, its descendants')
	final known = new haxe.ds.ObjectMap<Element, Array<{root:Element, distance:Int}>>();
	final tried = new haxe.ds.ObjectMap<Element, Bool>();
	var version = -1;
	var state = -1;

	public function at(version:Int, state:Int) {
		if (version == this.version && state == this.state) return;
		this.version = version;
		this.state = state;
		known.clear();
		tried.clear();
	}

	// The roots whose scope el is in, nearest first, and how far up each is.
	public function roots(el:Element, cache:CssHasCache, host:Null<Element>):Array<{root:Element, distance:Int}> {
		var was = known.get(el);
		if (was != null) return was;
		var out = [], at:Null<Element> = el, distance = 0;
		while (at != null) {
			var parent = up(at, host);
			if ((whole ? parent == null : isRoot(at, cache, host)) && !ends(el, at, cache, host)) out.push({root: at, distance: whole ? distance + 1 : distance});
			distance++;
			at = parent;
		}
		known.set(el, out);
		return out;
	}

	function isRoot(el:Element, cache:CssHasCache, host:Null<Element>):Bool {
		var was = tried.get(el);
		if (was == null) tried.set(el, was = starts(el, cache, host));
		return was;
	}

	function starts(el:Element, cache:CssHasCache, host:Null<Element>):Bool {
		if (outer == null) return start == null ? el == root : CssMatcher.matchesAny(start, el, null, cache, host);
		for (o in outer.roots(el, cache, host)) if (start == null ? el == root : CssMatcher.matchesAny(start, el, o.root, cache, host)) return true;
		return false;
	}

	function ends(el:Element, root:Element, cache:CssHasCache, host:Null<Element>):Bool {
		if (end == null) return false;
		var at:Null<Element> = el;
		while (at != null) {
			if (CssMatcher.matchesAny(end, at, root, cache, host)) return true;
			if (at == root) return false;
			at = up(at, host);
		}
		return false;
	}

	static function up(el:Element, host:Null<Element>):Null<Element> {
		if (el == host) return null;
		return el.parentElement ?? (host != null && el.parentNode != null && Slots.hostOf(el.parentNode) == host ? host : null);
	}
}
