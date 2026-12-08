package helder.engine.css;

import helder.core.css.Css;

import haxe.ds.ObjectMap;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Slots;

// The style-sharing cache, as Stylo's and WebKit's: recent elements whose
// style (T: a cascade's CssStyle, a closed world's compiled one) a
// sibling or cousin may take before matching, most recent first; each
// element that took one's equivalent, for its children's cousins (a
// twin); the attributes a local selector reads, and the ids a selector
// names (watch).
class CssSharing<T> {
	final candidates:Array<CssShared<T>> = [];
	final twins = new ObjectMap<Element, Element>();
	// (true: a selector reads its value; false: its presence alone)
	final watched:Map<String, Bool>;
	// (watched as lists, signature's: its names and whether each is read by value)
	final watchNames:Array<String>;
	final watchValues:Array<Bool>;
	// (the ids some selector names: an element with another id may share)
	final ids:Map<String, Bool>;

	public static inline var CANDIDATES = 32;
	// (a candidate with more selectors to match again is not kept: cheaper to match)
	public static inline var REVALIDATE = 16;

	// (like: another whose selectors are the same, what they read kept once)
	public function new(?like:CssSharing<T>) {
		watched = like == null ? new Map() : like.watched;
		watchNames = like == null ? [] : like.watchNames;
		watchValues = like == null ? [] : like.watchValues;
		ids = like == null ? new Map() : like.ids;
	}

	// the candidates and twins let go (the elements restyled, the rules changed)
	public function clear() {
		candidates.resize(0);
		twins.clear();
	}

	// the candidates and twins of these elements let go (them restyled): the others' styles hold
	public function forget(els:Array<Element>) {
		if (els.length == 0) return;
		var gone = new ObjectMap<Element, Bool>();
		for (el in els) gone.set(el, true);
		var kept = [for (c in candidates) if (!gone.exists(c.el)) c];
		candidates.resize(0);
		for (c in kept) candidates.push(c);
		for (el in [for (k in twins.keys()) k]) if (gone.exists(el) || gone.exists(twins.get(el))) twins.remove(el);
	}

	// what the selectors read let go (the rules indexed again)
	public function unwatch() {
		watched.clear();
		watchNames.resize(0);
		watchValues.resize(0);
		ids.clear();
	}

	// (the style-sharing cache, as Stylo's and WebKit's: an element takes a
	// recent element's style when its parent is that element's parent or
	// that parent's equivalent (a twin: an element that took its style from
	// the cache, the same way, so their ancestors match alike), and its tag,
	// namespace, classes, style attribute, hints, state and the attributes
	// local selectors read are the same, it has no id a selector names, and
	// the selectors that are not local (CssSelector.local) the recent element
	// tried match it alike (Stylo's revalidation): every rule then matches
	// both alike)
	public function share(el:Element, parent:Null<T>, attribute:Null<String>, hintKey:String, sig:String, ?host:Element):Null<CssShared<T>> {
		var p = Node.shadows == null ? el.parentElement : Slots.flatParentElement(el);
		var cls = CssReads.className(el), state = el.state;
		var rp = p == null ? null : twins.get(p) ?? p;
		memo.resize(0);
		memoed.resize(0);
		for (k in 0...candidates.length) {
			var c = candidates[k];
			if (c.parent != parent || c.tag != el.localName || c.ns != el.namespaceURI || c.cls != cls || c.attribute != attribute || c.state != state
				|| c.sig != sig || c.hints != hintKey) continue;
			var cp = Node.shadows == null ? c.el.parentElement : Slots.flatParentElement(c.el);
			if (cp != p && (cp == null ? null : twins.get(cp) ?? cp) != rp) continue;
			if (!revalidates(c, el, host)) continue;
			if (k > 0) {
				candidates.splice(k, 1);
				candidates.unshift(c);
			}
			// (a twin is for its children's cousins: a leaf needs none; one given children later shares less, never wrongly)
			if (Node.shadows == null ? el.firstElementChild != null : (Slots.flatFirstChild(el) != null || Slots.flatSlotNodes(el) != null))
				twins.set(el, twins.get(c.el) ?? c.el);
			return c;
		}
		return null;
	}

	// (the candidate's selectors that are not local match el as they matched
	// it; each matched once on el however many candidates ask, those with
	// :has() last, the costliest)
	function revalidates(c:CssShared<T>, el:Element, host:Null<Element>):Bool {
		for (pass in 0...2)
			for (k in 0...c.reval.length) {
				var sel = c.reval[k];
				if ((pass == 1) != heavy(sel)) continue;
				var i = memo.indexOf(sel), yes;
				if (i >= 0) yes = memoed[i] else {
					yes = CssMatcher.matches(sel, el, null, hasCache, host);
					memo.push(sel);
					memoed.push(yes);
				}
				if (yes != c.results[k]) return false;
			}
		return true;
	}

	final memo:Array<CssSelector> = [];
	public final hasCache = new CssMatcher.CssHasCache();
	final memoed:Array<Bool> = [];

	// (whether a selector has :has(), anywhere)
	static function heavy(s:CssSelector):Bool {
		for (c in s.compounds)
			for (x in c)
				switch x {
					case Pseudo(Has(_)): return true;
					case Pseudo(Is(l) | Where(l) | Not(l)): for (i in l) if (heavy(i)) return true;
					case Pseudo(NthChild(_, l) | NthLastChild(_, l)) if (l != null): for (i in l) if (heavy(i)) return true;
					default:
				}
		return false;
	}

	public function remember(el:Element, parent:Null<T>, attribute:Null<String>, hintKey:String, sig:String, style:T, reval:Array<CssSelector>,
			results:Array<Bool>, viewport:Bool) {
		candidates.unshift({
			viewport: viewport,
			reval: reval,
			results: results,
			el: el,
			parent: parent,
			tag: el.localName,
			ns: el.namespaceURI,
			cls: CssReads.className(el),
			attribute: attribute,
			state: el.state,
			sig: sig,
			hints: hintKey,
			style: style
		});
		if (candidates.length > CANDIDATES) candidates.pop();
	}

	// (the attributes local selectors read, as one string: their values, or
	// their presence where no selector reads a value; null: no sharing, an id
	// some selector names, as WebKit's)
	public function signature(el:Element):Null<String> {
		var id = CssReads.id(el);
		if (id != null && id.length > 0) {
			var key = (el._icState & (Element.IC_DIRTY | Element.IC_ID_LOWER)) == Element.IC_ID_LOWER ? id : Css.lower(id);
			if (ids.exists(key)) return null;
		}
		if (watchNames.length == 0 || !el.hasAttributes()) return "";
		var b:Null<StringBuf> = null;
		// (an HTML element's, its attributes' names lowercase: the watched ones asked for by name, none of its others
		// read)
		if (el.namespaceURI == "http://www.w3.org/1999/xhtml" && el.ownerDocument != null && @:privateAccess el.ownerDocument.isHTML) {
			for (k in 0...watchNames.length) {
				var n = watchNames[k];
				if (watchValues[k]) {
					var v = el.getAttributeNS(null, n);
					if (v == null) continue;
					if (b == null) b = new StringBuf();
					b.add(n);
					b.add("=");
					b.add(v);
				} else {
					if (!el.hasAttributeNS(null, n)) continue;
					if (b == null) b = new StringBuf();
					b.add(n);
				}
				b.add("\x00");
			}
			return b == null ? "" : b.toString();
		}
		for (n in el.getAttributeNames()) {
			var k = Css.lower(n), value = watched.get(k);
			if (value == null) continue;
			if (b == null) b = new StringBuf();
			b.add(k);
			if (value) {
				b.add("=");
				b.add(el.getAttribute(n));
			}
			b.add("\x00");
		}
		return b == null ? "" : b.toString();
	}

	// (the attributes a selector reads, into watched; the ids it names, into ids)
	public function watch(s:CssSelector)
		for (c in s.compounds)
			for (x in c)
				switch x {
					case Id(n): ids.set(Css.lower(n), true);
					case Attribute(n, _, Exists, _, _): mark(n, false);
					case Attribute(n, _, _, _, _): mark(n, true);
					case Pseudo(Is(l) | Where(l) | Not(l) | Has(l)): for (i in l) watch(i);
					case Pseudo(NthChild(_, l) | NthLastChild(_, l)) if (l != null): for (i in l) watch(i);
					case Pseudo(Link | AnyLink): mark("href", false);
					case Pseudo(Lang(_)):
						mark("lang", true);
						mark("xml:lang", true);
					case Pseudo(Dir(_)): mark("dir", true);
					case Pseudo(Default):
						for (n in ["selected", "checked"]) mark(n, false);
						mark("type", true);
					case Pseudo(Required | Optional): mark("required", false);
					case Pseudo(Indeterminate): mark("value", false);
					default:
				}

	// (an attribute read, by its value or its presence: its value wins)
	function mark(name:String, value:Bool) {
		var k = Css.lower(name);
		if (value || !watched.exists(k)) watched.set(k, value || watched.get(k) == true);
		var i = watchNames.indexOf(k);
		if (i < 0) {
			watchNames.push(k);
			watchValues.push(watched.get(k));
		} else watchValues[i] = watched.get(k);
	}
}

@:structInit
class CssShared<T> {
	public var viewport:Bool;
	public var el:Element;
	public var reval:Array<CssSelector>;
	public var results:Array<Bool>;
	public var parent:Null<T>;
	public var tag:String;
	public var ns:Null<String>;
	public var cls:Null<String>;
	public var attribute:Null<String>;
	public var state:Int;
	public var sig:String;
	public var hints:String;
	public var style:T;
}
