package helder.engine.css;

import haxe.ds.Vector;
import helder.core.css.Css;

import helder.engine.css.CssSelector;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.Tags;

using StringTools;

// Selectors (each with the caller's value: a rule, a declaration block)
// indexed by their rightmost compound, as browsers do: by its id, else a
// class, else its type, else an attribute's name, else in the universal
// bucket. Matching an element visits its own buckets alone (its id's, its
// classes', its tag's, those of the attributes it has, the universal one),
// rejects with the ancestors' Bloom filter what cannot match, and matches
// the rest. :is() of types alone and :link go by their types, :root
// apart. Keys are ASCII-lowercased, so quirks mode's classes and IDs
// and HTML's tags find their rules; CssMatcher decides the case. An
// attribute selector with a namespace goes to the universal bucket.
class CssRuleIndex<T> {
	final ids = new Map<String, Array<CssIndexed<T>>>();
	final classes = new Map<String, Array<CssIndexed<T>>>();
	final tags = new Map<String, Array<CssIndexed<T>>>();
	final tagBuckets = new Vector<Null<Array<CssIndexed<T>>>>(Tags.DESC + 1);
	final attributes = new Map<String, Array<CssIndexed<T>>>();
	// (each attribute bucket's names and entries, for hasAttributeNS without anonymous-struct reads or map lookups)
	final attrBuckets:Array<CssAttrBucket<T>> = [];
	final universal:Array<CssIndexed<T>> = [];
	final roots:Array<CssIndexed<T>> = [];
	var count = 0;
	// (whether any entry is in an id, class, or tag bucket)
	var hasIds = false;
	var classed = false;
	var hasTags = false;
	// (whether any selector reads a namespaced attribute via Element.attributes, which lazily creates NamedNodeMap)
	public var hasNamespacedAttr(default, null) = false;

	// what matching did since made or reset: entries visited, rejected by the Bloom filter, matched
	public var visited(default, null) = 0;
	public var rejected(default, null) = 0;
	public var matched(default, null) = 0;
	// the selectors that are not local (CssSelector.local) the last matching
	// tried past the Bloom filter, and whether each matched: what a style
	// shared with another element must match there alike (Stylo's revalidation)
	public final revalidate:Array<CssSelector> = [];
	public final revalidated:Array<Bool> = [];

	public function new() {}

	public var length(get, never):Int;

	inline function get_length():Int
		return count;

	// order: the cascade's order of appearance (the order added)
	public function add(selector:CssSelector, value:T) {
		if (!hasNamespacedAttr && selectorHasNamespacedAttr(selector)) hasNamespacedAttr = true;
		var e = new CssIndexed(selector, value, count++);
		switch selector.bucket {
			case ById(k):
				push(ids, k, e);
				hasIds = true;
			case ByClass(k):
				push(classes, k, e);
				classed = true;
			case ByTag(keys):
				hasTags = true;
				for (k in keys) {
					var arr = push(tags, k, e);
					var tid = Tags.id(k);
					if (tid > 0 && tid != Tags.FOREIGN_OBJECT) tagBuckets[tid] = arr;
				}
			case ByRoot: roots.push(e);
			case ByAttribute(name):
				var k = Css.lower(name);
				var arr = attributes.get(k);
				if (arr == null) {
					arr = [e];
					attributes.set(k, arr);
					attrBuckets.push(new CssAttrBucket(name, k, arr));
				} else {
					arr.push(e);
				}
			case Anywhere: universal.push(e);
		}
	}

	static function push<T>(m:Map<String, Array<CssIndexed<T>>>, k:String, e:CssIndexed<T>):Array<CssIndexed<T>> {
		var a = m.get(k);
		if (a == null) m.set(k, a = []);
		a.push(e);
		return a;
	}

	// the entries el's buckets hold, into out (not matched)
	public function candidates(el:Element, out:Array<CssIndexed<T>>) {
		if (hasIds) {
			var id = CssReads.id(el);
			if (id != null && id.length > 0) {
				var key = (el._icState & (Element.IC_DIRTY | Element.IC_ID_LOWER)) == Element.IC_ID_LOWER ? id : Css.lower(id);
				append(ids.get(key), out);
			}
		}
		// (class="a a": its bucket once)
		if (classed) {
			var cls = CssReads.className(el);
			if (cls != null && cls.length > 0) {
				var st = el._icState;
				if ((st & (Element.IC_DIRTY | Element.IC_SINGLE_CLASS)) == Element.IC_SINGLE_CLASS) {
					var key = (st & Element.IC_CLASS_LOWER) != 0 ? cls : Css.lower(cls);
					append(classes.get(key), out);
				} else {
					var toks = CssReads.tokens(el);
					var i = 0, n = toks.length;
					while (i < n) {
						append(classes.get(toks[i]), out);
						i++;
					}
				}
			}
		}
		if (hasTags) {
			var tid = @:privateAccess el.tag;
			if (tid > 0 && tid != Tags.FOREIGN_OBJECT) append(tagBuckets[tid], out);
			else append(tags.get(Css.lower(el.localName)), out);
		}
		if (attrBuckets.length > 0 && el.hasAttributes()) {
			var i = 0, n = attrBuckets.length;
			while (i < n) {
				var a = attrBuckets[i++];
				if (el.hasAttributeNS(null, a.written) || (!a.sameCase && el.hasAttributeNS(null, a.lower))) append(a.entries, out);
			}
		}
		if (roots.length > 0 && el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE) append(roots, out);
		if (universal.length > 0) append(universal, out);
	}

	static inline function append<T>(a:Null<Array<CssIndexed<T>>>, out:Array<CssIndexed<T>>)
		if (a != null) for (e in a) out.push(e);

	function matchBucket(bucket:Null<Array<CssIndexed<T>>>, el:Element, out:Array<CssIndexed<T>>, bloom:Null<CssBloom>, scope:Null<Element>,
			cache:Null<CssMatcher.CssHasCache>, host:Null<Element>, fastType:Int) {
		if (bucket == null) return;
		var state = el.state;
		var i = 0, n = bucket.length;
		while (i < n) {
			var e = bucket[i++];
			visited++;
			var sel = e.selector;
			if (fastType != 0 && sel.fastBucket == fastType) {
				matched++;
				out.push(e);
				continue;
			}
			if (bloom != null && !bloom.mightMatch(sel)) {
				rejected++;
				continue;
			}
			var req = sel.subjectState;
			var yes = (req != 0 && (state & req) != req) ? false : CssMatcher.matches(sel, el, scope, cache, host);
			if (!sel.local) {
				revalidate.push(sel);
				revalidated.push(yes);
			}
			if (yes) {
				matched++;
				out.push(e);
			}
		}
	}

	static function matchBucketReadOnly<T>(bucket:Null<Array<CssIndexed<T>>>, el:Element, out:Array<CssIndexed<T>>, bloom:Null<CssBloom>,
			scope:Null<Element>, cache:Null<CssMatcher.CssHasCache>, host:Null<Element>, fastType:Int) {
		if (bucket == null) return;
		var state = el.state;
		var i = 0, n = bucket.length;
		while (i < n) {
			var e = bucket[i++];
			var sel = e.selector;
			if (fastType != 0 && sel.fastBucket == fastType) {
				out.push(e);
				continue;
			}
			var req = sel.subjectState;
			if (req != 0 && (state & req) != req) continue;
			if (bloom != null && !bloom.mightMatch(sel)) continue;
			if (CssMatcher.matches(sel, el, scope, cache, host)) out.push(e);
		}
	}

	// the entries whose selector matches el, in the order added, into out;
	// bloom: el's ancestors (null: none checked); scope: :scope's element; host: shadow host when matching a shadow tree
	public function matching(el:Element, out:Array<CssIndexed<T>>, ?bloom:CssBloom, ?scope:Element, ?cache:CssMatcher.CssHasCache, ?host:Element) {
		var from = out.length;
		revalidate.resize(0);
		revalidated.resize(0);
		if (hasIds) {
			var id = CssReads.id(el);
			if (id != null && id.length > 0) {
				var exactId = (el._icState & (Element.IC_DIRTY | Element.IC_ID_LOWER)) == Element.IC_ID_LOWER;
				var key = exactId ? id : Css.lower(id);
				matchBucket(ids.get(key), el, out, bloom, scope, cache, host, host == null && exactId ? CssSelector.FAST_ID : 0);
			}
		}
		if (classed) {
			var cls = CssReads.className(el);
			if (cls != null && cls.length > 0) {
				var st = el._icState;
				var exactCls = (st & (Element.IC_DIRTY | Element.IC_CLASS_LOWER)) == Element.IC_CLASS_LOWER;
				var fast = host == null && exactCls ? CssSelector.FAST_CLASS : 0;
				if ((st & (Element.IC_DIRTY | Element.IC_SINGLE_CLASS)) == Element.IC_SINGLE_CLASS) {
					var key = exactCls ? cls : Css.lower(cls);
					matchBucket(classes.get(key), el, out, bloom, scope, cache, host, fast);
				} else {
					var toks = CssReads.tokens(el);
					var i = 0, n = toks.length;
					while (i < n) {
						matchBucket(classes.get(toks[i]), el, out, bloom, scope, cache, host, fast);
						i++;
					}
				}
			}
		}
		if (hasTags) {
			var tid = @:privateAccess el.tag;
			if (tid > 0 && tid != Tags.FOREIGN_OBJECT) {
				matchBucket(tagBuckets[tid], el, out, bloom, scope, cache, host, host == null ? CssSelector.FAST_TAG : 0);
			} else {
				var ln = el.localName;
				var key = Css.lower(ln);
				matchBucket(tags.get(key), el, out, bloom, scope, cache, host, host == null && key == ln ? CssSelector.FAST_TAG : 0);
			}
		}
		if (attrBuckets.length > 0 && el.hasAttributes()) {
			var i = 0, n = attrBuckets.length;
			while (i < n) {
				var a = attrBuckets[i++];
				if (el.hasAttributeNS(null, a.written) || (!a.sameCase && el.hasAttributeNS(null, a.lower)))
					matchBucket(a.entries, el, out, bloom, scope, cache, host, 0);
			}
		}
		if (roots.length > 0 && el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE)
			matchBucket(roots, el, out, bloom, scope, cache, host, 0);
		if (universal.length > 0)
			matchBucket(universal, el, out, bloom, scope, cache, host, 0);
		// (each entry in one bucket: sorted by order, no duplicates)
		// (in place: few, mostly in order already)
		for (i in from + 1...out.length) {
			var e = out[i], j = i;
			while (j > from && out[j - 1].order > e.order) {
				out[j] = out[j - 1];
				j--;
			}
			out[j] = e;
		}
	}

	// Thread-safe read-only selector matching using caller-owned scratch, bloom, and :has() cache.
	// Does not mutate any state on this CssRuleIndex.
	public function matchReadOnly(el:Element, out:Array<CssIndexed<T>>, scratchBuf:Array<CssIndexed<T>>, ?bloom:CssBloom, ?scope:Element,
			?cache:CssMatcher.CssHasCache, ?host:Element, ?tokBuf:Array<String>) {
		var from = out.length;
		if (hasIds) {
			var id = CssReads.id(el);
			if (id != null && id.length > 0) {
				var exactId = (el._icState & (Element.IC_DIRTY | Element.IC_ID_LOWER)) == Element.IC_ID_LOWER;
				var key = exactId ? id : Css.lower(id);
				matchBucketReadOnly(ids.get(key), el, out, bloom, scope, cache, host, host == null && exactId ? CssSelector.FAST_ID : 0);
			}
		}
		if (classed) {
			var cls = CssReads.className(el);
			if (cls != null && cls.length > 0) {
				var st = el._icState;
				var exactCls = (st & (Element.IC_DIRTY | Element.IC_CLASS_LOWER)) == Element.IC_CLASS_LOWER;
				var fast = host == null && exactCls ? CssSelector.FAST_CLASS : 0;
				if ((st & (Element.IC_DIRTY | Element.IC_SINGLE_CLASS)) == Element.IC_SINGLE_CLASS) {
					var key = exactCls ? cls : Css.lower(cls);
					matchBucketReadOnly(classes.get(key), el, out, bloom, scope, cache, host, fast);
				} else if ((st & (Element.IC_DIRTY | Element.IC_TOKENS_READY)) == Element.IC_TOKENS_READY) {
					var toks = el._cachedClassLowerTokens;
					if (toks != null) {
						var i = 0, n = toks.length;
						while (i < n) {
							matchBucketReadOnly(classes.get(toks[i]), el, out, bloom, scope, cache, host, fast);
							i++;
						}
					}
				} else if (tokBuf != null) {
					CssReads.fillLowerTokens(cls, exactCls, tokBuf);
					var i = 0, n = tokBuf.length;
					while (i < n) {
						matchBucketReadOnly(classes.get(tokBuf[i]), el, out, bloom, scope, cache, host, fast);
						i++;
					}
				} else {
					var toks = CssReads.tokens(el);
					var i = 0, n = toks.length;
					while (i < n) {
						matchBucketReadOnly(classes.get(toks[i]), el, out, bloom, scope, cache, host, fast);
						i++;
					}
				}
			}
		}
		if (hasTags) {
			var tid = @:privateAccess el.tag;
			if (tid > 0 && tid != Tags.FOREIGN_OBJECT) {
				matchBucketReadOnly(tagBuckets[tid], el, out, bloom, scope, cache, host, host == null ? CssSelector.FAST_TAG : 0);
			} else {
				var ln = el.localName;
				var key = Css.lower(ln);
				matchBucketReadOnly(tags.get(key), el, out, bloom, scope, cache, host, host == null && key == ln ? CssSelector.FAST_TAG : 0);
			}
		}
		if (attrBuckets.length > 0 && el.hasAttributes()) {
			var i = 0, n = attrBuckets.length;
			while (i < n) {
				var a = attrBuckets[i++];
				if (el.hasAttributeNS(null, a.written) || (!a.sameCase && el.hasAttributeNS(null, a.lower)))
					matchBucketReadOnly(a.entries, el, out, bloom, scope, cache, host, 0);
			}
		}
		if (roots.length > 0 && el.parentNode != null && el.parentNode.nodeType == Node.DOCUMENT_NODE)
			matchBucketReadOnly(roots, el, out, bloom, scope, cache, host, 0);
		if (universal.length > 0)
			matchBucketReadOnly(universal, el, out, bloom, scope, cache, host, 0);
		for (i in from + 1...out.length) {
			var e = out[i], j = i;
			while (j > from && out[j - 1].order > e.order) {
				out[j] = out[j - 1];
				j--;
			}
			out[j] = e;
		}
	}

	static function selectorHasNamespacedAttr(s:CssSelector):Bool {
		for (c in s.compounds)
			for (x in c)
				switch x {
					case Attribute(_, ns, _, _, _) if (ns != NoNamespace): return true;
					case Pseudo(Is(l) | Where(l) | Not(l) | Has(l)):
						for (i in l)
							if (selectorHasNamespacedAttr(i)) return true;
					case Pseudo(NthChild(_, l) | NthLastChild(_, l)) if (l != null):
						for (i in l)
							if (selectorHasNamespacedAttr(i)) return true;
					default:
				}
		return false;
	}

	// every element under root (itself not, unless an element) in tree
	// order with the entries it matches, the Bloom filter kept as it goes:
	// f's array is reused, copy what is kept; those skip is true of left
	// out, and what is in them
	public function walk(root:Node, f:(Element, Array<CssIndexed<T>>) -> Void, ?scope:Element, ?skip:Element->Bool) {
		var bloom = CssBloom.of(root.nodeType == Node.ELEMENT_NODE ? cast root : null), out = [];
		function visit(el:Element) {
			out.resize(0);
			matching(el, out, bloom, scope);
			f(el, out);
		}
		// (an explicit stack: a tree as deep as its markup)
		var n = root.nodeType == Node.ELEMENT_NODE ? root : root.firstChild;
		var entered:Array<Element> = [];
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && (skip == null || !skip(cast n))) {
				var el:Element = cast n;
				visit(el);
				if (el.firstChild != null) {
					bloom.push(el);
					entered.push(el);
					n = el.firstChild;
					continue;
				}
			}
			// (to the next node: up past finished elements, popping them)
			while (n != null && n != root && n.nextSibling == null) {
				n = n.parentNode;
				if (n != null && entered.length > 0 && entered[entered.length - 1] == n) {
					entered.pop();
					bloom.pop();
				}
			}
			n = n == null || n == root ? null : n.nextSibling;
		}
	}

	public function resetStats() {
		visited = rejected = matched = 0;
	}

	static inline function space(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 12 || c == 13;
}

// an indexed selector: its value and its order of appearance
class CssIndexed<T> {
	public final selector:CssSelector;
	public final value:T;
	public final order:Int;

	public function new(selector:CssSelector, value:T, order:Int) {
		this.selector = selector;
		this.value = value;
		this.order = order;
	}
}

private class CssAttrBucket<T> {
	public final written:String;
	public final lower:String;
	public final sameCase:Bool;
	public final entries:Array<CssIndexed<T>>;

	public function new(written:String, lower:String, entries:Array<CssIndexed<T>>) {
		this.written = written;
		this.lower = lower;
		this.sameCase = written == lower;
		this.entries = entries;
	}
}
