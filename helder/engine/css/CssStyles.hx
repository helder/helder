package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssValue;

import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import helder.core.css.CssCalc;
import helder.engine.css.CssDisplay;
import helder.core.css.CssFontMetrics;
import helder.engine.css.CssMedia;
import helder.engine.css.CssPages;
import helder.engine.css.CssProperty;
import helder.engine.css.CssResolver;
import helder.engine.css.CssRuleIndex;
import helder.engine.css.CssSelector;
import helder.engine.css.CssSheet;
import helder.engine.css.CssTerm;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.Slots;

using StringTools;

// A document's styles: each element's first a recent sibling's or
// cousin's, before matching (the style-sharing cache, below); else its
// sheets' rules matched through a CssRuleIndex (by their rightmost
// compound, the ancestors' Bloom filter moved to each element matched)
// and the style made before for the same parent style and cascade (rules,
// style attribute, hints, its place: the root, a flex or grid item) taken,
// else worked out (CssResolver) and its groups interned. A rule that can never match (:visited's) is left out;
// :hover's and the like match the element's state, off on a page. And the
// at-rules' data for the later stages (@page, @font-face,
// @counter-style).
class CssStyles extends CssComputing {
	public final document:Document;
	// (the cascade's own viewport: not the media's size)
	var fixedViewport = false;
	// (the elements whose style or a pseudo-element's read a token, and the tokens)
	final readers = new ObjectMap<Element, Array<String>>();
	var themeText:Map<String, String> = new Map();

	// The theme's tokens (name without its "--" to its value's component
	// values; no parser linked): custom properties every element has where
	// none of its ancestors declares them, below every rule. The elements
	// whose styles read a token that changed, to work out again (forget,
	// then computed; what inherits from them is the caller's): none but
	// those.
	public function retheme(tokens:Null<Map<String, Array<CssValue>>>):Array<Element> {
		var changed:Array<String> = [], texts = new Map<String, String>(), values:Null<Map<String, Array<CssValue>>> = null;
		if (tokens != null) for (k in tokens.keys()) {
			var v = tokens.get(k), t = themeKey(v);
			texts.set(k, t);
			if (themeText.get(k) != t) changed.push("--" + k);
			(values ??= new Map()).set("--" + k, v);
		}
		for (k in themeText.keys()) if (!texts.exists(k)) changed.push("--" + k);
		themeText = texts;
		theme = values;
		var out:Array<Element> = [];
		if (changed.length == 0) return out;
		for (el in readers.keys()) {
			var names = readers.get(el);
			for (n in changed) if (names.indexOf(n) >= 0) {
				out.push(el);
				break;
			}
		}
		// (the cascades shared by parent and rules: some read one, all worked out again, a theme changing seldom)
		if (out.length > 0) shared.clear();
		return out;
	}

	// (an element's style or a pseudo-element's that read tokens: their names kept by the element)
	function reader(el:Element, s:CssStyle) {
		var names = readers.get(el);
		if (names == null) readers.set(el, names = []);
		for (n in s.reads) if (names.indexOf(n) < 0) names.push(n);
	}

	// (a token's value as a key, what a theme changed compares: its tokens' kinds and values, no serializer linked;
	// another value each time where it has more than a theme's tokens have)
	static var others = 0;

	// (a number as its bits: no float written out)
	static function bits(out:StringBuf, tag:String, n:Float) {
		var b = haxe.io.FPHelper.doubleToI64(n);
		out.add(tag);
		out.add(b.high);
		out.add(":");
		out.add(b.low);
	}

	static function themeKey(values:Array<CssValue>):String {
		var out = new StringBuf();
		for (v in values) switch v {
			case Token(t):
				switch t.kind {
					case Hash(h, _): out.add("#" + h);
					case Ident(i): out.add("i" + i);
					case Number(n, _, _): bits(out, "n", n);
					case Percentage(n, _, _): bits(out, "%", n);
					case Dimension(n, _, _, u):
						bits(out, "d", n);
						out.add(u);
					case Whitespace: out.add(" ");
					case Comma: out.add(",");
					case _: out.add("?" + others++);
				}
			case _: out.add("?" + others++);
		}
		return out.toString();
	}

	// (the elements a declaration with a viewport unit styled: what another size styles again)
	final viewported = new ObjectMap<Element, Bool>();
	// (the rules each resize found changing that skipped elements: what rematch matches in them)
	final skipped:Array<CssRuleIndex<Bool>> = [];
	public final pages:Array<CssPageRule> = [];
	public final fontFaces:Array<CssFontFace> = [];
	public final counterStyles:Array<CssCounterStyle> = [];
	public final fontPaletteValues:Array<CssFontPaletteValues> = [];
	// the @keyframes rules by name: the last of a name's (Animations 1 §3)
	public final keyframes = new Map<String, CssKeyframes>();

	final hints:Null<Element->Array<CssDeclared>>;
	// (a style attribute's declarations; null: style attributes not read, no parser linked)
	final declarations:Null<String->Array<CssDeclared>>;
	var index = new CssRuleIndex<Rule>();
	final pseudos = new Map<String, CssRuleIndex<Rule>>();
	// (the rules of pseudos that declare content: what can generate a ::before or ::after, generates)
	final generators = new Map<String, CssRuleIndex<Rule>>();
	final bloom = new CssBloom();
	final cache = new ObjectMap<Element, CssStyle>();
	// (a map a pseudo-element, not a map an element: a sheet's *::before matches every element of a long document)
	final pseudoCache = new Map<String, ObjectMap<Element, CssStyle>>();
	final shared = new IntMap<Array<Shared>>();
	var order = 0;
	var ruleCount = 0;
	// (layer names in order of first appearance, per origin)
	final layers = new Map<String, Int>();
	var root:Null<CssStyle>;
	// (the style-sharing cache: a sibling's or cousin's style before matching)
	final sharer = new CssSharing<CssStyle>();
	// (every selector of the rules added, pseudo-elements' too: what a
	// restyle tracker's invalidation sets are made of; the media queries the
	// cascade read, and whether any declaration has a viewport unit: what
	// another viewport size changes)
	final ruleSelectors:Array<CssSelector> = [];
	final queries:Array<CssMedia> = [];
	var viewportUnits = false;
	// (container queries, Conditional 5: the @container conditions around the rules being added; whether a rule
	// is inside one, or has a container unit: else none of it is asked)
	var containing:Null<Array<CssMedia>> = null;
	var containerRules = false;
	var styleQueries = false;
	// (@scope rules, Cascade 6: the document's and, by context, the shadow trees'; the one the rules being added
	// are in; the <style> those are of)
	var scopings:Array<CssScoping<Rule>> = [];
	var shadowScopings:Null<ObjectMap<ShadowRoot, Array<CssScoping<Rule>>>> = null;
	var scoping:Null<CssScoping<Rule>> = null;
	var owner:Null<Element> = null;
	// (an anonymous layer's name is its sheet's alone: which sheet)
	var sheetAt = "";
	var containerUnits = false;
	// (each query container read: its size then, the elements styled by it)
	final measured = new ObjectMap<Element, {size:Null<Array<Float>>, by:ObjectMap<Element, Bool>}>();
	// A query container's content box as laid out (width, height); null where it isn't (the view's, after a
	// layout): what @container rules and container units read.
	public var sizeOf:Null<Element->Null<Array<Float>>> = null;
	static final NO_SELECTORS:Array<CssSelector> = [];
	static final NO_RESULTS:Array<Bool> = [];
	var sharing = true;
	var parallel = true;
	var prematched:Null<ObjectMap<Element, Array<CssIndexed<Rule>>>> = null;
	var prematchedVersion = -1;
	var prematchedDone = false;
	// number of elements pre-matched in parallel on the last pass (0 if none)
	public var parallelMatched(default, null) = 0;
	// (a rule substitutes attr(): styles shared only by elements of the same attributes)
	var attrUses = false;
	// whether a rule makes a cross-reference (target-counter(), target-counters()): what CssCounters keeps each
	// element's counters for (an inline style's not seen: a known limit)
	public var targets(default, null) = false;
	// whether any rule/inline style uses explicit counters (counter-increment, counter-set, counter()/counters())
	// or sets a numeric list-style-type: lets CascadeStyles.counted() skip unnumbered <li> in <ul>
	public var explicitCounters(default, null) = false;
	public var authorListStyle(default, null) = false;
	public var hasTransitions(default, null) = false;
	var transitionIndex:Null<CssRuleIndex<Bool>> = null;
	final transitionScratch:Array<CssRuleIndex.CssIndexed<Bool>> = [];
	public var authorAppearance(default, null) = false;
	public var authorAccentColor(default, null) = false;

	public function mightTransition(el:Element):Bool {
		if (transitionIndex == null) return false;
		transitionScratch.resize(0);
		transitionIndex.matching(el, transitionScratch);
		return transitionScratch.length > 0;
	}
	// bitmask of fast-inline properties (1=transform, 2=opacity, 4=background-color/background) declared !important in any sheet
	var importantFast = 0;
	// (any declaration is)
	var important = false;
	// (how styles came: shared from a sibling or cousin before matching, a
	// cascade seen before, or worked out; distinct styles)
	public var shares(default, null) = 0;
	public var hits(default, null) = 0;
	public var misses(default, null) = 0;

	@:allow(helder.engine.css.CssCascade)
	function new(document:Document, sheets:Array<CssTreeSheet>, media:CssMediaContext, declarations:Null<String->Array<CssDeclared>>,
			hints:Null<Element->Array<CssDeclared>>, ?hintSheet:CssSheet, ?shadowLoader:ShadowRoot->Array<CssTreeSheet>,
			?adoptedLoader:Array<Dynamic>->Array<CssTreeSheet>) {
		this.document = document;
		super(media);
		numbered = false;
		// (its sheets' values computed as each element needs them)
		CssResolver.computes();
		CssComputing.customTerms = customTermsOf;
		this.declarations = declarations;
		this.hints = hints;
		this.sheets = sheets;
		this.hintSheet = hintSheet;
		this.shadowLoader = shadowLoader;
		this.adoptedLoader = adoptedLoader;
		for (x in sheets) if (x.sheet == CssUserAgentParts.sheet) {
			CssUserAgentParts.settle();
			parts = CssUserAgentParts.version;
		}
		lastSheetVersion = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		lastShadowVersion = document.shadowVersion;
		indexRules();
	}

	// (the user agent's parts' version indexed: -1, none of them styles it; CssUserAgentParts)
	var parts = -1;
	var lastSheetVersion = 0;
	var lastShadowVersion = 0;
	final shadowLoader:Null<ShadowRoot->Array<CssTreeSheet>>;
	final adoptedLoader:Null<Array<Dynamic>->Array<CssTreeSheet>>;
	var docPartRules:Null<Array<Rule>> = null;
	var docPartPseudos:Null<Map<String, Array<Rule>>> = null;
	var docPartGenerators:Null<Map<String, Array<Rule>>> = null;
	var uaScope:Null<UaScope> = null;
	var shadowScopes:Null<ObjectMap<ShadowRoot, ScopeRules>> = null;
	// (one shadow tree's rules for each list of sheets and depth: what others of the same take)
	final scopes:Array<ScopeRules> = [];

	static inline var SCOPES = 64;

	function scopeLike(depth:Int, sheets:Array<CssTreeSheet>):Null<ScopeRules> {
		for (sc in scopes) {
			if (sc.depth != depth || sc.sheets.length != sheets.length) continue;
			var same = true;
			for (i => s in sheets) if (s.sheet != sc.sheets[i].sheet || s.media != null || sc.sheets[i].media != null) {
				same = false;
				break;
			}
			if (same) return sc;
		}
		return null;
	}

	function clearCaches() {
		cache.clear();
		origins.clear();
		measured.clear();
		for (m in pseudoCache) m.clear();
		shared.clear();
		sharer.clear();
		bloom.reset();
		sharer.hasCache.clear();
		root = null;
		forgotten = null;
		prematched = null;
		prematchedVersion = -1;
		prematchedDone = false;
		if (shadowScopes != null) for (sc in shadowScopes) {
			sc.sharer.clear();
			sc.bloom.reset();
			sc.sharer.hasCache.clear();
		}
	}

	// (parts installed or adopted/shadow sheets or slot assignments changed since: refresh rules/caches)
	function current() {
		var sv = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		var shv = document.shadowVersion;
		if (parts >= 0 && parts != CssUserAgentParts.version) {
			parts = CssUserAgentParts.version;
			CssUserAgentParts.settle();
			lastSheetVersion = sv;
			lastShadowVersion = shv;
			reindex();
			clearCaches();
		} else if (sv != lastSheetVersion) {
			lastSheetVersion = sv;
			lastShadowVersion = shv;
			reindex();
			clearCaches();
		} else if (shv != lastShadowVersion) shadowed();
	}

	// The shadow trees changed since: each host's rules read again, it and what it holds styled again
	public function shadowed() {
		var hosts = document.shadowsSince(lastShadowVersion);
		lastShadowVersion = document.shadowVersion;
		if (hosts == null) {
			clearCaches();
			shadowScopes = null;
			return;
		}
		var stale:Array<Element> = [], seen = new ObjectMap<Element, Bool>();
		for (h in hosts) {
			if (seen.exists(h)) continue;
			seen.set(h, true);
			var sr = Slots.shadowOf(h);
			if (sr != null && shadowScopes != null) shadowScopes.remove(sr);
			if (styled(h)) CssRestyle.collect(h, stale);
		}
		if (stale.length > 0) forget(stale);
	}

	// (nothing in an element is styled before it is, but for a node in no slot)
	function styled(h:Element):Bool {
		if (cache.exists(h)) return true;
		var c = h.firstElementChild;
		while (c != null) {
			if (cache.exists(c)) return true;
			c = c.nextElementSibling;
		}
		return false;
	}

	final sheets:Array<CssTreeSheet>;
	final hintSheet:Null<CssSheet>;

	// (the rules in effect in the media, indexed)
	function indexRules() {
		// (HTML's hints written as CSS: author rules of specificity zero before the author's own)
		if (hintSheet != null) {
			var start = order;
			// (low enough to go first, high enough that times 4096, a candidate's order, stays an Int)
			order = -100000;
			add(hintSheet.rules, Author, null, true);
			order = start;
		}
		var docSheets = sheets;
		adopted = [];
		if (adoptedLoader != null && document.adoptedStyleSheets.length > 0) {
			var extra = adoptedLoader(document.adoptedStyleSheets);
			adopted = extra;
			if (extra.length > 0) docSheets = sheets.concat(extra);
		}
		// (layers' order first, over every sheet, then the rules)
		for (s in docSheets) if (s.media != null) queries.push(s.media);
		for (i => s in docSheets) if (s.media == null || s.media.matches(media)) {
			sheetAt = "" + i;
			declareLayers(s.sheet.rules, s.sheet.origin);
		}
		rankLayers(layers);
		for (i => s in docSheets) if (s.media == null || s.media.matches(media)) {
			sheetAt = "" + i;
			owner = s.owner;
			add(s.sheet.rules, s.sheet.origin, null);
		}
		owner = null;
	}

	// Whether a rule for the pseudo-element ("first-letter", "first-line",
	// "before", "after", "marker"...) matches the element. The sheets'
	// rules are indexed by pseudo-element as they are added, so a name no
	// sheet uses is false without matching anything.
	public function hasPseudo(el:Element, name:String):Bool {
		if ((scopings.length > 0 || shadowScopings != null) && matchScoped(el, name, [])) return true;
		if (Node.shadows == null) {
			var found = pseudoRules(el, name);
			return found != null && found.length > 0;
		}
		return matchShadowPseudo(el, name, false);
	}

	// Whether the element's ::before or ::after (name) can be generated: a rule for it matches that declares its
	// content (not inherited: none else gives it one), so that one a reset's rule matches (*::before {...}) is
	// not styled whole to find it has none.
	public function generates(el:Element, name:String):Bool {
		if ((scopings.length > 0 || shadowScopings != null) && matchScoped(el, name, [])) return true;
		if (Node.shadows == null) {
			var found = pseudoRules(el, name, generators);
			return found != null && found.length > 0;
		}
		return matchShadowPseudo(el, name, true);
	}

	// (the rules for the element's pseudo-element that match it, of those from, in an array reused; null: none for it)
	function pseudoRules(el:Element, name:String, ?from:Map<String, CssRuleIndex<Rule>>):Null<Array<CssIndexed<Rule>>> {
		current();
		var idx = (from ?? pseudos).get(name);
		if (idx == null) return null;
		var found = pseudoFound;
		found.resize(0);
		bloom.moveTo(el);
		idx.matching(el, found, bloom, null, sharer.hasCache);
		return found;
	}

	function matchShadowPseudo(el:Element, name:String, forGenerators:Bool):Bool {
		current();
		var found = pseudoFound;
		found.resize(0);
		var elShadow = Slots.rootShadow(el);
		if (elShadow == null) {
			var idx = (forGenerators ? generators : pseudos).get(name);
			if (idx != null) {
				bloom.moveTo(el);
				idx.matching(el, found, bloom, null, sharer.hasCache);
				if (found.length > 0) return true;
			}
		} else {
			var elScope = getShadowScope(elShadow);
			var ua = getUaScope();
			var uaIdx = (forGenerators ? ua.generators : ua.pseudos).get(name);
			if (uaIdx != null) {
				elScope.bloom.moveTo(el);
				uaIdx.matching(el, found, elScope.bloom, null, elScope.sharer.hasCache);
				if (found.length > 0) return true;
			}
			var scIdx = (forGenerators ? elScope.generators : elScope.pseudos).get(name);
			if (scIdx != null) {
				elScope.bloom.moveTo(el);
				scIdx.matching(el, found, elScope.bloom, null, elScope.sharer.hasCache, Slots.hostOf(elShadow));
				if (found.length > 0) return true;
			}
		}
		var ownShadow = Slots.shadowOf(el);
		if (ownShadow != null) {
			var hostScope = getShadowScope(ownShadow);
			var hIdx = (forGenerators ? hostScope.hostGenerators : hostScope.hostPseudos).get(name);
			if (hIdx != null) {
				hIdx.matching(el, found, null, null, hostScope.sharer.hasCache, el);
				if (found.length > 0) return true;
			}
		}
		var slot = firstAssignedSlot(el);
		if (slot != null && (!Slots.isSlot(el) || elShadow == null)) {
			matchSlotted(el, slot, name, forGenerators, found);
			if (found.length > 0) return true;
		}
		if (elShadow != null) {
			var partAttr = el.getAttribute("part");
			if (partAttr != null && partAttr != "") {
				matchParts(el, elShadow, partAttr, name, forGenerators, found);
				if (found.length > 0) return true;
			}
		}
		return false;
	}

	final pseudoFound:Array<CssIndexed<Rule>> = [];

	// Pre-match all light-DOM elements under `root` (default: documentElement) in parallel.
	// Returns the number of elements matched (0 if skipped).
	public function matchAll(?rootNode:Node):Int {
		current();
		var start:Null<Node> = rootNode ?? document.documentElement;
		if (start == null || index.hasNamespacedAttr) {
			prematchedDone = true;
			return 0;
		}
		var elements:Array<Element> = [];
		var hasShadows = Node.shadows != null;
		var skipHead = rootNode == null;
		var n:Null<Node> = start.nodeType == Node.ELEMENT_NODE ? start : start.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (skipHead && el.localName == "head" && el.namespaceURI == "http://www.w3.org/1999/xhtml") {
					// Skip <head> metadata elements; if queried, they fall back to lazy serial matching.
					while (n != null && n != start && n.nextSibling == null) n = n.parentNode;
					n = (n == null || n == start) ? null : n.nextSibling;
					continue;
				}
				if (!hasShadows || (Slots.rootShadow(el) == null && Slots.shadowOf(el) == null && firstAssignedSlot(el) == null)) {
					elements.push(el);
				}
				if (el.firstChild != null) {
					n = el.firstChild;
					continue;
				}
			}
			while (n != null && n != start && n.nextSibling == null) n = n.parentNode;
			n = (n == null || n == start) ? null : n.nextSibling;
		}
		prematchedDone = true;
		if (rootNode == null && (elements.length < CssParallel.THRESHOLD || CssParallel.workerCount() <= 1)) {
			return 0;
		}
		return prematch(elements);
	}

	// (the elements forget let go, where they are many: matched together once one is styled again)
	var forgotten:Null<Array<Element>> = null;

	function matchForgotten() {
		var els = forgotten;
		forgotten = null;
		if (els == null || !parallel || index.hasNamespacedAttr || CssParallel.workerCount() <= 1) return;
		if (Node.shadows != null) els = [for (el in els) if (Slots.rootShadow(el) == null && Slots.shadowOf(el) == null && firstAssignedSlot(el) == null) el];
		if (els.length >= CssParallel.THRESHOLD) prematch(els);
	}

	function prematch(elements:Array<Element>):Int {
		var results = CssParallel.matchBatch(index, elements, parallel);
		var map = new ObjectMap<Element, Array<CssIndexed<Rule>>>();
		for (i in 0...elements.length) map.set(elements[i], results[i]);
		prematched = map;
		prematchedVersion = @:privateAccess document.version;
		parallelMatched = elements.length;
		return elements.length;
	}

	// The element's style, or one of its pseudo-elements' ("before", "after", "marker").
	override public function computed(el:Element, ?pseudo:String):CssStyle {
		current();
		if (pseudo != null) {
			var m = pseudoCache.get(pseudo);
			if (m == null) pseudoCache.set(pseudo, m = new ObjectMap());
			var s = m.get(el);
			if (s == null) {
				var parent = switch pseudo {
					case "before::marker": computed(el, "before");
					case "after::marker": computed(el, "after");
					// (on the first line: the ::first-line's child, Pseudo-Elements 4 §2.6)
					case "first-letter" if (hasPseudo(el, "first-line")): computed(el, "first-line");
					case _: computed(el);
				}
				m.set(el, s = style(el, pseudo, parent, false));
				if (s.vars != null) computed(el).readVars(s.vars);
				if (s.reads != null) reader(el, s);
			}
			return s;
		}
		var s = cache.get(el);
		if (s != null) return s;
		if (!prematchedDone && parallel) matchAll() else if (forgotten != null) matchForgotten();
		var p = Node.shadows == null ? el.parentNode : Slots.flatParent(el);
		var parent = p != null && p.nodeType == Node.ELEMENT_NODE ? computed(cast p) : null;
		s = style(el, null, parent, document.documentElement == el);
		cache.set(el, s);
		if (s.reads != null) reader(el, s);
		return s;
	}

	// The element's style under another parent's (a ::first-line's, Pseudo-Elements 4 §2.5): its own rules, that
	// parent's values inherited; not kept, nor shared with its siblings.
	override public function computedUnder(el:Element, parent:CssStyle):CssStyle {
		current();
		return style(el, null, parent, false, true);
	}

	// The element's style if it was worked out and not forgotten since; null: not asked for.
	public function cached(el:Element):Null<CssStyle>
		return cache.get(el);

	// Fast-path inline-style update when only `transform`, `opacity`, and/or `background-color`
	// changed in `style=""`. Bypasses selector matching, CSS tokenization/resolution, and
	// CssIntern/shared table growth. Returns null when full cascade is required.
	public function patchInline(el:Element, oldStyle:CssStyle, oldAttr:String, newAttr:String):Null<CssStyle> {
		if (declarations == null || attrUses || containerRules || scopings.length > 0 || shadowScopings != null) return null;
		if (el == document.documentElement || el == document.body) return null;
		if (Node.shadows != null && Slots.rootShadow(el) != null) return null;
		if (document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion != lastSheetVersion || document.shadowVersion != lastShadowVersion) return null;
		var next = FastInline.patch(this, oldStyle, oldAttr, newAttr, importantFast);
		if (next == null) return null;
		if (next != oldStyle) cache.set(el, next);
		return next;
	}

	// A page's computed style (Paged Media 3 §5): the @page rules that match
	// it (its index for :first, its page type's name, its side, whether
	// it's blank), by their specificity, inheriting from the root element's;
	// with its size, bleed, marks and orientation.
	public function pageStyle(index:Int, name:Null<String>, left:Bool, blank:Bool):CssPage
		return (paged ??= new CssPages(this)).page(index, name, left, blank);

	// One of a page's 16 margin boxes' style ("top-left", ..., "bottom-right-corner"),
	// inheriting from the page's; null for a name that isn't one.
	public function marginBoxStyle(index:Int, name:Null<String>, left:Bool, blank:Bool, box:String):Null<CssStyle>
		return (paged ??= new CssPages(this)).margin(index, name, left, blank, box);

	var paged:Null<CssPages>;

	// The styles of elements a change made stale (CssRestyle's marked) let
	// go, made again when next asked. The sharing cache's candidates and
	// twins go too: what made two elements equivalent may have changed.
	public function forget(elements:Iterable<Element>) {
		var gone:Null<Array<Element>> = null;
		for (el in elements) {
			if (cache.remove(el)) (gone ??= []).push(el);
			for (m in pseudoCache) m.remove(el);
		}
		forgotten = gone != null && gone.length >= CssParallel.THRESHOLD ? gone : null;
		prematched = null;
		prematchedVersion = -1;
		sharer.clear();
		bloom.reset();
		sharer.hasCache.clear();
		if (shadowScopes != null) for (sc in shadowScopes) {
			sc.sharer.clear();
			sc.bloom.reset();
			sc.sharer.hasCache.clear();
		}
	}

	// An element's style let go, made again when next asked, the sharing
	// cache kept: within a restyle that forget began (the document as it
	// was then), what it is styled again with.
	public function drop(el:Element) {
		cache.remove(el);
		viewported.remove(el);
		if (prematched != null) prematched.remove(el);
		for (m in pseudoCache) m.remove(el);
	}

	// An element's style under its parent's as it is now (was: as it was), nothing cascaded: where the custom properties
	// alone changed, and none of them is one it or its pseudo-elements read (a script that moves a variable of a section's
	// each frame: its hundreds of descendants that never read it). False: to be dropped and styled again.
	public function inherit(el:Element, was:CssStyle, now:CssStyle):Bool {
		#if (!macro && target.name == "hxmc")
		var s = cache.get(el);
		if (s == null) return false;
		if (inheritWas != was || inheritNow != now) {
			inheritWas = was;
			inheritNow = now;
			inheritNames = was.customsChanged(now);
		}
		var names = inheritNames;
		if (names == null) return false;
		if (s.vars != null) for (n in names) if (s.vars.indexOf(n) >= 0) return false;
		function under(s:CssStyle):Null<CssStyle> {
			var customs:Null<Map<String, Null<Array<helder.core.css.CssValue>>>> = s.customs == was.customs ? now.customs : CssResolver.LayeredCustomMap.over(s.customs, was.customs, now.customs);
			if (customs == null) return null;
			var n = made([for (g in 0...CssGroups.COUNT) @:privateAccess s.group(g)], customs);
			n.readVars(s.vars);
			if (s.reads != null) {
				n.read(s.reads);
				reader(el, n);
			}
			return n;
		}
		var n = under(s);
		if (n == null) return false;
		cache.set(el, n);
		for (m in pseudoCache) m.remove(el);
		return true;
		#else
		return false;
		#end
	}

	var inheritWas:Null<CssStyle> = null;
	var inheritNow:Null<CssStyle> = null;
	var inheritNames:Null<Array<String>> = null;

	// Every selector of the rules in effect (pseudo-elements' too), for a
	// restyle tracker's invalidation sets (CssInvalidation.of).
	public function selectors():Array<CssSelector>
		return ruleSelectors;

	// (the page's schemes, its first <meta name=color-scheme> with any; null: normal)
	@:allow(helder.engine.css) override function pageScheme():Null<Array<CssTerm>> {
		var head = document.head, m = head == null ? null : head.firstElementChild;
		while (m != null) {
			if (m.localName == "meta" && (m.getAttribute("name") ?? "").toLowerCase() == "color-scheme") {
				var words = [for (w in ~/[\s,]+/g.split((m.getAttribute("content") ?? "").toLowerCase())) if (w == "light" || w == "dark") Keyword(w)];
				if (words.length > 0) return words;
			}
			m = m.nextElementSibling;
		}
		return null;
	}

	// Whether these styles hold in another media context (a window
	// resized): every media query the cascade read matches it as it
	// matched this one's, and, at another size, no declaration has a
	// viewport unit.
	public function holds(other:CssMediaContext):Bool {
		if (schemed && other.scheme != media.scheme) return false;
		if (other.type != media.type || other.resolution != media.resolution || other.color != media.color) return false;
		if (viewportUnits && (other.width != media.width || other.height != media.height)) return false;
		for (q in queries) if (q.matches(other) != q.matches(media)) return false;
		return true;
	}

	// These styles made good for another size (a window resized): the
	// elements whose styles may change there, to work out again (forget,
	// then computed; what inherits from them is the caller's), those whose
	// cascade has a viewport unit and, where a sheet's media query matches
	// it as it didn't this one (or the other way; a sheet's own too), those
	// a rule inside it matches, the rules indexed again for it. Null where
	// it can't be: another media type, the root's font size or line height
	// changed (rem everywhere): a cascade of its own then.
	public function resize(other:CssMediaContext, ?skip:Element->Bool):Null<Array<Element>> {
		if (schemed && other.scheme != media.scheme) return null;
		if (other.type != media.type || other.resolution != media.resolution || other.color != media.color || media.type == "print") return null;
		// (the rules inside the queries that change: what they match is styled again)
		var changed = new CssRuleIndex<Bool>(), n = 0;
		function within(rules:Array<CssSheetRule>, flips:Bool)
			for (r in rules) switch r {
				case Style(selectors, _) if (flips):
					for (sel in selectors) if (!never(sel)) {
						changed.add(sel, true);
						n++;
					}
				case Media(m, inner): within(inner, flips || m.container == null && m.matches(other) != m.matches(media));
				case Layer(_, inner) if (inner != null): within(inner, flips);
				case Import(sheet, m, _, _): within(sheet.rules, flips || m.matches(other) != m.matches(media));
				case _:
			}
		if (hintSheet != null) within(hintSheet.rules, false);
		for (s in sheets) within(s.sheet.rules, s.media != null && s.media.matches(other) != s.media.matches(media));
		if (adoptedLoader != null && document.adoptedStyleSheets.length > 0)
			for (s in adoptedLoader(document.adoptedStyleSheets))
				within(s.sheet.rules, s.media != null && s.media.matches(other) != s.media.matches(media));
		var out = new ObjectMap<Element, Bool>();
		if (n > 0) changed.walk(document, (el, found) -> if (found.length > 0) out.set(el, true), null, skip);
		if (n > 0 && skip != null) skipped.push(changed);
		var shadowFlip = false;
		if (shadowScopes != null && shadowLoader != null) {
			for (sr => _ in shadowScopes) {
				var sn = 0;
				function checkShadow(rules:Array<CssSheetRule>, flips:Bool)
					for (r in rules) switch r {
						case Style(_, _) if (flips): sn++;
						case Media(m, inner): checkShadow(inner, flips || m.container == null && m.matches(other) != m.matches(media));
						case Layer(_, inner) if (inner != null): checkShadow(inner, flips);
						case Import(sheet, m, _, _): checkShadow(sheet.rules, flips || m.matches(other) != m.matches(media));
						case _:
					}
				for (s in shadowLoader(sr)) checkShadow(s.sheet.rules, s.media != null && s.media.matches(other) != s.media.matches(media));
				if (sn > 0) {
					shadowFlip = true;
					var cur:Null<Node> = sr.firstChild;
					while (cur != null) {
						if (cur.nodeType == Node.ELEMENT_NODE) out.set(cast cur, true);
						cur = Slots.nextIn(cur, sr);
					}
					var h = Slots.hostOf(sr);
					if (h != null) out.set(h, true);
				}
			}
		}
		var r = document.documentElement, was = r == null ? null : cache.get(r);
		media = other;
		if (!fixedViewport) viewportSize = null;
		if (n > 0 || shadowFlip) reindex();
		// (the root styled again: its font size and line height what rem and rlh read everywhere, the same or a
		// cascade of its own)
		if (r != null && was != null && (viewported.exists(r) || out.exists(r))) {
			forget([r]);
			root = null;
			var now = computed(r);
			if (now.fontSize() != was.fontSize() || now.lineHeight() != was.lineHeight()) return null;
			cache.set(r, was);
			out.set(r, true);
		}
		// (the cascades seen at the old size whose viewport units resolved against it)
		for (k => bucket in shared) {
			var kept = [for (x in bucket) if (!x.viewport) x];
			if (kept.length != bucket.length) shared.set(k, kept);
		}
		for (el in viewported.keys()) out.set(el, true);
		var list = [for (el in out.keys()) if (cache.exists(el)) el];
		for (el in list) viewported.remove(el);
		return list;
	}

	// Incremental document-sheet update metadata (populated by CssCascade.styles).
	var docSheetStart = -1;
	var docSheetCount = 0;
	var docSheetLoader:Null<() -> Array<CssTreeSheet>> = null;

	// (rules that change more than what their selectors match: a font, a page; a layer or a registered property may not:
	// keeps)
	static function hasComplexAtRule(rules:Array<CssSheetRule>):Bool {
		for (r in rules) switch r {
			case Style(_, _) | Keyframes(_) | Property(_):
			case Layer(name, inner) if (name != null): if (inner != null && hasComplexAtRule(inner)) return true;
			case Media(_, inner): if (hasComplexAtRule(inner)) return true;
			case _: return true;
		}
		return false;
	}

	// (whether the layers there were are in the same order still, and the custom properties registered the same: a
	// chunk of a page's CSS says them again)
	function keeps(was:Map<String, Int>, properties:Map<String, helder.engine.css.CssSyntax.CssPropertyRule>):Bool {
		var names = [for (n in was.keys()) if (layers.exists(n)) n];
		names.sort((a, b) -> was.get(a) - was.get(b));
		for (i in 1...names.length) if (layers.get(names[i - 1]) >= layers.get(names[i])) return false;
		for (n => p in properties) if (!registered.exists(n)) return false;
		for (n => p in registered) {
			var old = properties.get(n);
			if (old == null) return false;
			if (old != p && (old.syntax != p.syntax || old.inherits != p.inherits || (old.initial == null) != (p.initial == null)
				|| p.initial != null && Css.serialize(old.initial) != Css.serialize(p.initial))) return false;
		}
		return true;
	}

	// (a layer among the rules not known yet)
	function layersNew(rules:Array<CssSheetRule>, origin:CssOrigin):Bool {
		for (r in rules) switch r {
			case Layer(name, inner): if (!layers.exists(key(origin, name)) || inner != null && layersNew(inner, origin)) return true;
			case Media(_, inner): if (layersNew(inner, origin)) return true;
			case _:
		}
		return false;
	}

	static function sameMedia(a:Null<CssMedia>, b:Null<CssMedia>, media:CssMediaContext):Bool
		return a == b || a != null && b != null && a.matches(media) == b.matches(media);

	// The document's sheets read again, what changed of their rules made good without styling everything again: a <style>
	// or <link> added or taken, rules put into one (a script's insertRule, its text set again). The elements those rules
	// match, to style again, the rules indexed; null where a full recascade is needed. changedSelectors, the rules' put in.
	public function updateSheets(?skip:Element->Bool):Null<Array<Element>> {
		changedSelectors.resize(0);
		if (docSheetLoader == null || docSheetStart < 0) return null;
		if (lastShadowVersion != document.shadowVersion) shadowed();
		// (only the document's sheets are read here: a shadow root's changed leaves its scope's rules stale)
		if (shadowScopes != null && shadowLoader != null) for (sc in shadowScopes) {
			var now = shadowLoader(sc.root);
			if (now.length != sc.sheets.length) return null;
			for (i in 0...now.length) if (now[i].sheet != sc.sheets[i].sheet || now[i].media != sc.sheets[i].media) return null;
		}
		var nowAdopted = adoptedLoader != null && document.adoptedStyleSheets.length > 0 ? adoptedLoader(document.adoptedStyleSheets) : [];
		if (nowAdopted.length != adopted.length) return null;
		for (i in 0...adopted.length) if (nowAdopted[i].sheet != adopted[i].sheet || !sameMedia(nowAdopted[i].media, adopted[i].media, media)) return null;
		var next = docSheetLoader(), old = sheets.slice(docSheetStart, docSheetStart + docSheetCount);
		inline function same(i:Int, j:Int):Bool
			return old[i].sheet == next[j].sheet && sameMedia(old[i].media, next[j].media, media);
		// (those between the first that differ and the last)
		var from = 0, end = old.length, nextEnd = next.length;
		while (from < end && from < nextEnd && same(from, from)) from++;
		while (end > from && nextEnd > from && same(end - 1, nextEnd - 1)) {
			end--;
			nextEnd--;
		}
		var version = document.sheetVersion + ShadowRoot.StyleSheetData.globalVersion;
		if (from == end && from == nextEnd) {
			lastSheetVersion = version;
			return [];
		}
		var gone:Array<CssSheetRule> = [], come:Array<CssSheetRule> = [];
		function whole(l:Array<CssTreeSheet>, from:Int, to:Int, into:Array<CssSheetRule>)
			for (i in from...to) if (l[i].media == null || l[i].media.matches(media)) for (r in l[i].sheet.rules) into.push(r);
		if (end - from == nextEnd - from) for (i in from...end) {
			if (sameMedia(old[i].media, next[i].media, media)) {
				if (old[i].media == null || old[i].media.matches(media)) ruleDiff(old[i].sheet, next[i].sheet, gone, come);
			} else {
				whole(old, i, i + 1, gone);
				whole(next, i, i + 1, come);
			}
		} else {
			whole(old, from, end, gone);
			whole(next, from, nextEnd, come);
		}
		if (hasComplexAtRule(gone) || hasComplexAtRule(come)) return null;
		var changed = new CssRuleIndex<Bool>();
		var n = 0;
		function collect(rules:Array<CssSheetRule>, put:Bool) {
			for (r in rules) switch r {
				case Style(selectors, _):
					for (sel in selectors) {
						if (put) changedSelectors.push(sel);
						if (!never(sel)) {
							changed.add(sel, true);
							n++;
						}
					}
				case Media(m, inner):
					if (m.container != null || m.matches(media)) collect(inner, put);
				case Layer(_, inner) if (inner != null): collect(inner, put);
				case _:
			}
		}
		collect(gone, false);
		collect(come, true);
		var out = new ObjectMap<Element, Bool>();
		if (n > 0) changed.walk(document, (el, found) -> if (found.length > 0) out.set(el, true), null, skip);
		var rootEl = document.documentElement, rootWas = rootEl != null && out.exists(rootEl) ? cache.get(rootEl) : null;
		if (rootWas == null && rootEl != null && out.exists(rootEl)) return null;
		sheets.splice(docSheetStart, docSheetCount);
		for (i => s in next) sheets.insert(docSheetStart + i, s);
		docSheetCount = next.length;
		lastSheetVersion = version;
		// (sheets after the last: their rules after the others', nothing indexed again)
		var layersWere = layers.copy(), registeredWere = registered.copy();
		if (from == old.length && adopted.length == 0 && !layersNew(come, Author)) {
			for (i in from...next.length) {
				var s = next[i];
				if (s.media != null) queries.push(s.media);
				if (s.media == null || s.media.matches(media)) add(s.sheet.rules, s.sheet.origin, null);
			}
			reindexed++;
		} else reindex();
		if (!keeps(layersWere, registeredWere)) return null;
		if (n > 0 && skip != null) skipped.push(changed);
		shared.clear();
		sharer.clear();
		prematched = null;
		prematchedVersion = -1;
		// (the root matched, a script's `* { transition: none }`: rem and rlh others, everything's; else what it passes down)
		if (rootWas != null) {
			cache.remove(rootEl);
			var now = computed(rootEl);
			if (now.terms(FontSize) != rootWas.terms(FontSize) || now.terms(LineHeight) != rootWas.terms(LineHeight)) return null;
			cache.set(rootEl, rootWas);
		}
		return [for (el in out.keys()) if (cache.exists(el)) el];
	}

	// (the selectors of the rules the last updateSheets put in: a tracker's to add)
	public final changedSelectors:Array<CssSelector> = [];

	// (the sheets indexed of document.adoptedStyleSheets)
	var adopted:Array<CssTreeSheet> = [];

	// (a sheet's rules that differ from another's, between the first and the last that do, each by what it says)
	static function ruleDiff(a:CssSheet, b:CssSheet, gone:Array<CssSheetRule>, come:Array<CssSheetRule>) {
		var x = ruleKeys(a), y = ruleKeys(b), from = 0, i = x.length, j = y.length;
		while (from < i && from < j && x[from] == y[from]) from++;
		while (i > from && j > from && x[i - 1] == y[j - 1]) {
			i--;
			j--;
		}
		for (k in from...i) gone.push(a.rules[k]);
		for (k in from...j) come.push(b.rules[k]);
	}

	static function ruleKeys(s:CssSheet):Array<String> {
		var k = s.keys;
		if (k != null) return k;
		function key(r:CssSheetRule):String
			return switch r {
				case Style(selectors, declarations): [for (x in selectors) x.toString()].join(",") + "{" + [for (d in declarations)
						d.property + (d.important ? "!" : ":") + (d.values != null ? Css.serialize(d.values) : CssIntern.specified(d.value))].join(";");
				case Media(m, inner): "@" + m.toString() + "{" + [for (x in inner) key(x)].join("}") + "}";
				case Keyframes(k): "@keyframes " + k.name;
				// (each its own)
				case _: "@" + keySerial++;
			}
		return s.keys = [for (r in s.rules) key(r)];
	}

	static var keySerial = 0;

	// Of the elements in el, itself too, those a rule the resizes that
	// skipped them (their skip) found changing matches: what they left to
	// style again there, but for what inherits and viewport units (those
	// resize gave).
	public function rematch(el:Element):Array<Element> {
		var out = [];
		for (c in skipped) c.walk(el, (e, found) -> if (found.length > 0) out.push(e));
		return out;
	}

	// (what the resizes skipped styled again: their rules let go)
	public function settle()
		skipped.resize(0);

	// (the rules indexed again for the media: the styles worked out so far kept, those of the elements the
	// changed rules match let go by the caller)
	// how many times the rules in effect were indexed again (a resize's media queries flipping some): a tracker of
	// their selectors made at another count is stale
	public var reindexed(default, null) = 0;

	function reindex() {
		reindexed++;
		index = new CssRuleIndex<Rule>();
		pseudos.clear();
		generators.clear();
		docPartRules = null;
		docPartPseudos = null;
		docPartGenerators = null;
		uaScope = null;
		shadowScopes = null;
		scopes.resize(0);
		order = 0;
		ruleCount = 0;
		layers.clear();
		ruleSelectors.resize(0);
		queries.resize(0);
		viewportUnits = false;
		containerUnits = false;
		containerRules = false;
		styleQueries = false;
		scopings = [];
		shadowScopings = null;
		attrUses = false;
		targets = false;
		explicitCounters = false;
		numbered = false;
		authorListStyle = false;
		hasTransitions = false;
		transitionIndex = null;
		authorAppearance = false;
		authorAccentColor = false;
		importantFast = 0;
		important = false;
		ranks.clear();
		sharer.unwatch();
		pages.resize(0);
		fontFaces.resize(0);
		fontRanks.resize(0);
		counterStyles.resize(0);
		fontPaletteValues.resize(0);
		registered.clear();
		registeredInitials.clear();
		keyframes.clear();
		paged = null;
		forgotten = null;
		prematched = null;
		prematchedVersion = -1;
		prematchedDone = false;
		indexRules();
	}

	// The groups made so far, per group, and the distinct styles.
	public function counts():{groups:Map<String, Int>, styles:Int} {
		var out = new Map<String, Int>();
		for (k in 0...CssGroups.COUNT) out.set(CssProperties.groups[k], intern.counts[k]);
		return {groups: out, styles: distinct};
	}

	// (whether values hold an attr() to substitute: no style shared across attributes then)
	@:allow(helder.engine.css) @:allow(helder.core.css) static function usesAttr(values:Array<CssValue>):Bool
		return calls(values, n -> n == "attr");

	// (whether a declaration makes a cross-reference: target-counter(), target-counters())
	static function targeting(d:CssDeclared):Bool {
		function target(n:String)
			return n == "target-counter" || n == "target-counters";
		function within(t:Array<CssTerm>):Bool {
			for (x in t) switch x {
				case Func(n, args): if (target(n) || within(args)) return true;
				case _:
			}
			return false;
		}
		return switch d.value {
			case Terms(t) | Computed(t): within(t);
			case Unresolved(_): d.values != null && calls(d.values, target);
			case _: false;
		}
	}

	static function usesCounterDecl(d:CssDeclared):Bool {
		if (d.property == "counter-increment" || d.property == "counter-set") return true;
		if (d.property != "content" && d.property != "all") return false;
		function isCounterFn(n:String)
			return n == "counter" || n == "counters" || n == "target-counter" || n == "target-counters";
		function within(t:Array<CssTerm>):Bool {
			for (x in t) switch x {
				case Func(n, args): if (isCounterFn(n) || within(args)) return true;
				case _:
			}
			return false;
		}
		return switch d.value {
			case Terms(t) | Computed(t): within(t);
			case Unresolved(_): d.values != null && calls(d.values, isCounterFn);
			case _: false;
		};
	}

	static function isNumericListStyleDecl(d:CssDeclared):Bool {
		if (d.property != "list-style-type" && d.property != "list-style" && d.property != "all") return false;
		if (d.property != "list-style-type") return true;
		return switch d.value {
			case Terms([Keyword(k)]) | Computed([Keyword(k)]):
				!(k == "none" || k == "disc" || k == "circle" || k == "square" || k == "disclosure-open" || k == "disclosure-closed" || k == "inherit" || k == "initial" || k == "unset");
			case _: true;
		};
	}
	static function calls(values:Array<CssValue>, f:String->Bool):Bool {
		for (v in values) switch v {
			case Function(name, inner, _, _): if (f(Css.lower(name)) || calls(inner, f)) return true;
			case Block(_, inner, _): if (calls(inner, f)) return true;
			case _:
		}
		return false;
	}

	// (hints as a sharing key: once an array, a table's cells' hints one array, CssHints')
	static function keyOf(hinted:Array<CssDeclared>):String {
		var k = hintKeys.get(hinted);
		if (k == null) {
			if (hintKeyCount++ > 512) {
				hintKeys.clear();
				hintKeyCount = 0;
			}
			hintKeys.set(hinted, k = hintText(hinted));
		}
		return k;
	}

	static function hintText(hinted:Array<CssDeclared>):String
		return CssHintKeys.text(hinted);

	static final hintKeys = new ObjectMap<Array<CssDeclared>, String>();
	static var hintKeyCount = 0;

	// ---- an element's style

	function style(el:Element, pseudo:Null<String>, parent:Null<CssStyle>, isRoot:Bool, foreign = false):CssStyle {
		// (the element's again, with an animation's: no other's met on the way)
		var again = again;
		this.again = null;
		var attribute = pseudo == null && declarations != null && el.hasAttributes() ? helder.engine.dom.Policies.style(el, el.getAttribute("style")) : null;
		if (attribute != null && (!containerUnits || !numbered || !authorListStyle)) {
			var low = Css.lower(attribute);
			if (!containerUnits && low.indexOf("cq") >= 0) containerUnits = true;
			if (!numbered && low.indexOf("counter") >= 0) explicitCounters = numbered = true;
			if (!authorListStyle && low.indexOf("list-style") >= 0) authorListStyle = true;
		}
		var hinted = pseudo == null && hints != null ? hints(el) : null;
		var lists = pseudo == null ? CssHints.lists(el) : null;
		if (lists != null) hinted = hinted == null ? lists : hinted.concat(lists);
		// (an SVG element's geometry (x, width, cx, a transform...): each its own, so the rest of its style shared
		// and the geometry put over it, where no rule nor its style attribute declares any; else never shared)
		var isSvgUnique = false, svg = hinted != null && hinted.length > 0 && el.namespaceURI == "http://www.w3.org/2000/svg";
		var full = hinted, geo:Null<Array<CssDeclared>> = null;
		if (svg) {
			for (d in hinted) if (geometric(d.id)) {
				isSvgUnique = true;
				break;
			}
			if (isSvgUnique && sharing && pseudo == null && again == null && !foreign && !attrUses
				&& (attribute == null || declarations == null || !declaresGeometry(declarations(attribute)))) {
				var rest = [];
				geo = [];
				for (d in hinted) if (!geometric(d.id)) rest.push(d) else if (plain(d)) geo.push(d) else {
					geo = null;
					break;
				}
				if (geo != null) {
					hinted = rest;
					isSvgUnique = false;
				}
			}
		}
		var hintKey = hinted == null || hinted.length == 0 || isSvgUnique ? "" : lists != null ? hintText(hinted) : svg ? CssHintKeys.key(hinted) : keyOf(hinted);
		// (a document whose rules substitute attr(): no style shared by elements whose attributes differ)
		if ((attrUses || attribute != null && attribute.indexOf("attr(") >= 0) && el.hasAttributes()) hintKey += "\x01" + [for (n in el.getAttributeNames()) n + "=" + el.getAttribute(n)].join("\x00");
		var hasShadows = Node.shadows != null;
		if (prematched != null && prematchedVersion != @:privateAccess document.version) prematched = null;
		var pre = (pseudo == null && prematched != null) ? prematched.get(el) : null;
		if (pre != null && !foreign) prematched.remove(el);
		var elShadow:Null<ShadowRoot> = pre != null ? null : (hasShadows ? Slots.rootShadow(el) : null);
		var elScope:Null<ScopeRules> = elShadow == null ? null : getShadowScope(elShadow);
		var elContext = elScope == null ? 0 : elScope.depth;
		var ownShadow:Null<ShadowRoot> = pre != null ? null : (hasShadows ? Slots.shadowOf(el) : null);
		var slot:Null<Element> = pre != null ? null : (hasShadows ? firstAssignedSlot(el) : null);
		var partAttr:Null<String> = elShadow != null ? el.getAttribute("part") : null;
		var activeSharer = elScope == null ? sharer : elScope.sharer;
		// (under a query container: its rules and units read that container, no style shared with another's)
		var inside = isSvgUnique || ((containerRules || containerUnits) && insideContainer(el, pseudo != null));
		var canShare = pre == null && sharing && pseudo == null && !isRoot && !foreign && !inside && geo == null
			&& scopings.length == 0 && shadowScopings == null
			&& (!hasShadows || (ownShadow == null && slot == null && (partAttr == null || partAttr == "")));
		// (a sibling's or cousin's style, before matching)
		var sig = canShare ? activeSharer.signature(el) : null;
		if (sig != null) {
			var c = activeSharer.share(el, parent, attribute, hintKey, sig, elShadow == null ? null : Slots.hostOf(elShadow));
			if (c != null) {
				shares++;
				if (c.viewport) viewported.set(el, true);
				return c.style;
			}
		}
		// (before matching: it works out its ancestors' styles, which would use the matches' array)
		var item = item(pseudo == null ? (hasShadows ? Slots.flatParent(el) : el.parentNode) : el);
		var found:Array<CssIndexed<Rule>>;
		var reval = NO_SELECTORS;
		var results = NO_RESULTS;
		var local = true;
		if (pre != null) {
			found = pre;
			local = false;
		} else {
			// (the rules matched in an array reused, but where a style is worked out within another's)
			found = depth++ == 0 ? foundScratch : [];
			found.resize(0);
			if (!hasShadows) {
				var idx = pseudo == null ? index : pseudos.get(pseudo);
				if (idx != null) {
					bloom.moveTo(el);
					idx.matching(el, found, bloom, null, sharer.hasCache);
				}
				var tried = idx == null ? 0 : idx.revalidate.length;
				local = tried <= CssSharing.REVALIDATE;
				if (sig != null && local && tried > 0) {
					reval = idx.revalidate.copy();
					results = idx.revalidated.copy();
				}
			} else {
				if (elScope == null) {
					var idx = pseudo == null ? index : pseudos.get(pseudo);
					if (idx != null) {
						bloom.moveTo(el);
						idx.matching(el, found, bloom, null, sharer.hasCache);
						var tried = idx.revalidate.length;
						local = tried <= CssSharing.REVALIDATE;
						if (sig != null && local && tried > 0) {
							reval = idx.revalidate.copy();
							results = idx.revalidated.copy();
						}
					}
				} else {
					var ua = getUaScope();
					var uaIdx = pseudo == null ? ua.index : ua.pseudos.get(pseudo);
					var scIdx = pseudo == null ? elScope.index : elScope.pseudos.get(pseudo);
					elScope.bloom.moveTo(el);
					if (uaIdx != null) uaIdx.matching(el, found, elScope.bloom, null, elScope.sharer.hasCache);
					if (scIdx != null) scIdx.matching(el, found, elScope.bloom, null, elScope.sharer.hasCache, Slots.hostOf(elShadow));
					var tried = (uaIdx == null ? 0 : uaIdx.revalidate.length) + (scIdx == null ? 0 : scIdx.revalidate.length);
					local = tried <= CssSharing.REVALIDATE;
					if (sig != null && local && tried > 0) {
						reval = [];
						results = [];
						if (uaIdx != null) {
							for (s in uaIdx.revalidate) reval.push(s);
							for (r in uaIdx.revalidated) results.push(r);
						}
						if (scIdx != null) {
							for (s in scIdx.revalidate) reval.push(s);
							for (r in scIdx.revalidated) results.push(r);
						}
					}
				}
				if (ownShadow != null) {
					var hostScope = getShadowScope(ownShadow);
					var hIdx = pseudo == null ? hostScope.hostRules : hostScope.hostPseudos.get(pseudo);
					if (hIdx != null) hIdx.matching(el, found, null, null, hostScope.sharer.hasCache, el);
				}
				if (slot != null && (!Slots.isSlot(el) || elShadow == null)) matchSlotted(el, slot, pseudo, false, found);
				if (elShadow != null && partAttr != null && partAttr != "") matchParts(el, elShadow, partAttr, pseudo, false, found);
			}
			depth--;
		}
		if ((scopings.length > 0 || shadowScopings != null) && matchScoped(el, pseudo, found)) inside = true;
		if (containerRules) found = queried(el, pseudo != null, found);
		if (foreign && again == null && parent != null && origins.get(parent)?.values != null) inside = true;
		if (geo != null) for (m in found) if (m.value.geometric()) {
			inside = true;
			break;
		}
		if (inside || again != null) {
			misses++;
			var s = resolve(el, pseudo, parent, isRoot, item, [for (m in found) m.value], attribute, full, elContext, again);
			if (foreign && again == null) keep({style: s, el: el, pseudo: pseudo, parent: parent});
			return s;
		}
		// (the same parent style and cascade: the same style)
		var h = parent == null ? 1 : parent.id;
		h = h * 31 + (pseudo == null ? 0 : pseudo.length);
		h = h * 31 + (isRoot ? 1 : 0) + (item ? 2 : 0) + (elContext << 2);
		for (m in found) h = h * 31 + m.value.index;
		if (attribute != null) h = h * 31 + hash(attribute);
		if (hintKey != "") h = h * 31 + hash(hintKey);
		var bucket = shared.get(h);
		if (bucket == null) shared.set(h, bucket = []);
		for (x in bucket)
			if (x.parent == parent && x.pseudo == pseudo && x.root == isRoot && x.item == item && x.context == elContext && x.attribute == attribute
				&& x.hints == hintKey && same(x.rules, found)) {
				hits++;
				if (foreign) keep({style: x.style, el: el, pseudo: pseudo, parent: parent});
				if (x.viewport) viewported.set(el, true);
				if (sig != null && local) activeSharer.remember(el, parent, attribute, hintKey, sig, x.style, reval, results, x.viewport);
				return geo == null ? x.style : over(x.style, geo);
			}
		misses++;
		var matched = [for (m in found) m.value];
		var s = resolve(el, pseudo, parent, isRoot, item, matched, attribute, hinted, elContext);
		var viewport = attribute != null && viewportText(attribute);
		for (r in matched) if (r.viewport) viewport = true;
		if (hinted != null) for (d in hinted) if (viewportRelative(d)) viewport = true;
		if (viewport) viewported.set(el, true);
		if (foreign) keep({style: s, el: el, pseudo: pseudo, parent: parent});
		if (sig != null && local) activeSharer.remember(el, parent, attribute, hintKey, sig, s, reval, results, viewport);
		bucket.push({
			viewport: viewport,
			parent: parent,
			pseudo: pseudo,
			root: isRoot,
			item: item,
			context: elContext,
			attribute: attribute,
			hints: hintKey,
			rules: [for (r in matched) r.index],
			style: s
		});
		return geo == null ? s : over(s, geo);
	}

	// (the properties an SVG element's geometry attributes are hints of)
	static function geometric(id:Int):Bool
		return switch id {
			case CssProperty.X | CssProperty.Y | CssProperty.Width | CssProperty.Height | CssProperty.Cx | CssProperty.Cy | CssProperty.R
				| CssProperty.Rx | CssProperty.Ry | CssProperty.Transform: true;
			case _: false;
		}

	// (whether declarations may set one: a logical property mapping to one, or a shorthand kept whole)
	@:allow(helder.engine.css) static function declaresGeometry(ds:Array<CssDeclared>):Bool {
		for (d in ds) if (d.id < -1 || d.id >= 0 && (geometric(d.id) || geometric(CssProperties.physical(cast d.id, false))
			|| geometric(CssProperties.physical(cast d.id, true)))) return true;
		return false;
	}

	// (a hint computed as it is declared: px, a percentage, a transform of numbers, px and degrees)
	static function plain(d:CssDeclared):Bool
		return switch d.value {
			case Terms(t): plainTerms(t);
			case _: false;
		}

	static function plainTerms(t:Array<CssTerm>):Bool {
		for (x in t) if (!switch x {
			case Dimension(_, "px" | "deg") | Number(_, _) | Percentage(_) | Delim(","): true;
			case Func("translate" | "scale" | "rotate" | "matrix" | "skewX" | "skewY", args): plainTerms(args);
			case _: false;
		}) return false;
		return true;
	}

	static function same(a:Array<Int>, b:Array<CssIndexed<Rule>>):Bool {
		if (a.length != b.length) return false;
		for (k in 0...a.length) if (a[k] != b[k].value.index) return false;
		return true;
	}

	// (style's matches, reused: depth, how many styles are being worked out within each other)
	final foundScratch:Array<CssIndexed<Rule>> = [];
	var depth = 0;

	static function hash(s:String):Int {
		var h = 0;
		for (k in 0...s.length) h = h * 31 + StringTools.fastCodeAt(s, k);
		return h;
	}

	// (the box's parent past display: contents is a flex or grid container)
	function item(n:Null<Node>):Bool {
		while (n != null && n.nodeType == Node.ELEMENT_NODE) {
			var d = computed(cast n).box.display;
			if (d.outer != Contents) return d.outer != None && (d.inner == Flex || d.inner == Grid || d.inner == GridLanes);
			n = Node.shadows == null ? n.parentNode : Slots.flatParent(n);
		}
		return false;
	}

	// ---- animations

	// (which element's a style is: what works it out again with an animation's values, custom properties among them)
	final origins = new ObjectMap<CssStyle, Origin>();
	var originCount = 0;
	var again:Null<Again> = null;

	function keep(o:Origin) {
		if (originCount++ > 512) {
			origins.clear();
			originCount = 0;
		}
		origins.set(o.style, o);
	}

	// (parent null: the element's own in the caches, as long as it is there)
	function originOf(s:CssStyle, ?el:Element):Null<Origin> {
		if (el != null && cache.get(el) == s) return {style: s, el: el};
		var o = origins.get(s);
		if (o != null && (o.parent != null || (o.pseudo == null ? cache : pseudoCache.get(o.pseudo)).get(o.el) == s)) return o;
		o = null;
		for (el => x in cache) if (x == s) {
			o = {style: s, el: el};
			break;
		}
		if (o == null) for (name => m in pseudoCache) for (el => x in m) if (x == s) o = {style: s, el: el, pseudo: name};
		if (o != null) keep(o);
		return o;
	}

	// (more: a keyframe's declarations, over the rest; customs: animated custom properties' values)
	function workOut(o:Origin, a:Again):CssStyle {
		var parent = o.parent;
		if (parent == null) {
			if (o.pseudo != null) parent = computed(o.el);
			else {
				var p = parentOf(o.el);
				if (p != null && p.nodeType == Node.ELEMENT_NODE) parent = computed(cast p);
			}
		}
		again = a;
		return style(o.el, o.pseudo, parent, o.pseudo == null && document.documentElement == o.el, true);
	}

	override function animated(s:CssStyle, values:Map<Int, Array<CssTerm>>):CssStyle {
		var o = origins.get(s);
		// (animated already: both's values over the cascade's)
		if (o != null && o.values != null) {
			var all = o.values.copy();
			for (id => t in values) all.set(id, t);
			values = all;
			s = o.base;
		}
		var rest = new Map<Int, Array<CssTerm>>(), customs = new Map<String, Null<Array<CssValue>>>();
		for (id => t in values) {
			if (id < CssProperties.COUNT) rest.set(id, t);
			else customs.set(CssProperties.name(cast id), t.length == 0 ? null : Css.values(CssText.join(t, CssText.term)));
		}
		// (a font size: what em is for the rest)
		var size = values.get(FontSize), more:Null<Array<CssDeclared>> = size == null ? null : [{property: "font-size", id: FontSize, value: Terms(size), important: false}];
		var of = originOf(s), n = of == null ? s : workOut(of, {customs: customs, more: more});
		if (rest.keys().hasNext()) {
			var vars = n.vars;
			n = new CssStyle(this, n.groupsWith(rest), n.customs);
			n.readVars(vars);
		}
		if (of != null && n != s) keep({style: n, el: of.el, pseudo: of.pseudo, parent: of.parent, base: s, values: values});
		return n;
	}

	// (a registered property's of its syntax, what interpolates; any other's as it is; the guaranteed-invalid value none)
	static function customTermsOf(s:CssStyle, name:String):Array<CssTerm> {
		var v = s.customs.get(name), r = s.styles.registered.get(name);
		if (v == null) return [];
		return (r == null || CssSyntax.universal(r.syntax) ? null : CssSyntax.match(r.syntax, v)) ?? [Raw(Css.serialize(v).trim())];
	}

	// An animation's keyframes as el computes them (Animations 1 §3): the
	// last @keyframes rule of the name, each keyframe's declarations computed
	// over el's own style (base: what they inherit, em, var()), by property;
	// at an offset written twice, the later's values. Null where no rule has
	// the name. A property el declares important isn't animated.
	public function keyframed(el:Element, name:String, base:CssStyle):Null<CssAnimation.CssAnimationFrames> {
		current();
		var k = keyframes.get(name);
		if (k == null) return null;
		var rtl = base.keyword(Direction) == "rtl";
		var stops = [], n = 0;
		for (f in k.frames) for (i in 0...f.offsets.length) stops.push({offset: f.offsets[i], range: f.ranges == null ? null : f.ranges[i], order: n++, declarations: f.declarations});
		stops.sort((a, b) -> a.offset < b.offset ? -1 : a.offset > b.offset ? 1 : a.order - b.order);
		var out = new CssAnimation.CssAnimationFrames();
		// (a custom property's keyframes say the animation's own easing themselves: a script's effect has none for them)
		var own:Null<CssEasing> = null;
		for (a in CssAnimation.of(base)) if (a.name == name) own = a.easing;
		var of = originOf(base, el), fixed:Null<Array<CssCandidate>> = null;
		if (of != null && (important || el.getAttribute("style")?.indexOf("!") >= 0)) {
			var a:Again = {};
			workOut(of, a);
			fixed = [for (c in a.out) if (c.d.important) c];
		}
		for (stop in stops) {
			var s = keyframe(stop.declarations, el, base);
			var easing:Null<CssEasing> = null, composite:Null<String> = null, ids:Array<Int> = [];
			for (d in stop.declarations) {
				if (d.id < -1) continue;
				var p = d.id == -1 ? cast CssProperties.custom(d.property, registered.get(d.property)?.inherits ?? true) : CssProperties.physical(cast d.id, rtl);
				if (fixed != null && Lambda.exists(fixed, c -> d.id == -1 ? c.d.property == d.property : c.d.id >= 0 && CssProperties.physical(cast c.d.id, rtl) == p)) continue;
				if (p == AnimationTimingFunction) {
					var layers = CssText.layers(s.terms(p));
					if (layers.length > 0) easing = CssEasing.of(layers[0]);
				} else if (p == AnimationComposition) composite = CssText.join(CssText.layers(s.terms(p))[0], CssText.term);
				else if (CssProperties.animation(p) != 2 && !ids.contains(p)) ids.push(p);
			}
			for (p in ids) {
				var list = out.get(p);
				if (list == null) out.set(p, list = []);
				var frame:CssAnimation.CssAnimationFrame = {offset: stop.offset, value: CssTransition.resolved(s, cast p), easing: p >= CssProperties.COUNT ? easing ?? own : easing, composite: composite, range: stop.range};
				if (list.length > 0 && list[list.length - 1].offset == stop.offset && list[list.length - 1].range == stop.range) list[list.length - 1] = frame else list.push(frame);
			}
		}
		return out;
	}

	// A keyframe's declarations computed over el's own style (one with a CSS-wide keyword or a font size: in el's own
	// cascade, what those roll back to and are relative to).
	public function keyframe(declarations:Array<CssDeclared>, el:Element, base:CssStyle):CssStyle {
		var of = Lambda.exists(declarations, cascades) ? originOf(base, el) : null, j = 0;
		return of != null ? workOut(of, {more: declarations})
			: cascaded([for (d in declarations) candidate(d, Author, false, UNLAYERED, 0, j++)], base, null, false, false, el);
	}

	static function cascades(d:CssDeclared):Bool
		return d.id == (FontSize : Int) || d.value.match(Wide(_)) || d.id == -1 && d.values != null && CssResolver.word(d.values) != null;

	// ---- container queries

	// Whether container queries or container units are in play: the view measures the containers they read
	// after a layout (requery).
	public function containers():Bool
		return containerRules || containerUnits;

	// The elements styled by a container whose size changed since they read it (sizeOf's now): to style again,
	// with the new size. None where nothing reads a container.
	public function requery():Array<Element> {
		if (!containerRules && !containerUnits || sizeOf == null) return [];
		var out = [], gone = [];
		for (c => m in measured) {
			var now = sizeOf(c);
			if (now == null ? m.size == null : m.size != null && now[0] == m.size[0] && now[1] == m.size[1]) continue;
			gone.push(c);
			for (el in m.by.keys()) out.push(el);
		}
		for (c in gone) measured.remove(c);
		return out;
	}

	inline function parentOf(n:Node):Null<Node>
		return Node.shadows == null ? n.parentNode : Slots.flatParent(n);

	// (an ancestor that may be a query container: a container-type or a container-name; a pseudo-element's own
	// element too)
	function insideContainer(el:Element, pseudo:Bool):Bool {
		var n:Null<Node> = pseudo ? el : parentOf(el);
		if (styleQueries) return n != null && n.nodeType == Node.ELEMENT_NODE;
		while (n != null && n.nodeType == Node.ELEMENT_NODE) {
			var s = computed(cast n), t = s.terms(ContainerType), names = s.terms(ContainerName);
			if (!(t.length == 1 && t[0].match(Keyword("normal"))) || !(names.length == 1 && names[0].match(Keyword("none")))) return true;
			n = parentOf(n);
		}
		return false;
	}

	// (the rules whose @container conditions hold for el: each against its query container's size)
	function inScope(start:Null<Array<CssSelector>>, end:Null<Array<CssSelector>>, into:Array<CssScoping<Rule>>, f:() -> Void) {
		var was = scoping, root:Null<Element> = null;
		// (a <style>'s implicit root its parent, the host where that is the shadow root; an adopted sheet's the host)
		if (owner != null) {
			var parent = owner.parentNode;
			root = owner.localName != "style" && owner.localName != "link" ? owner
				: owner.parentElement ?? (parent == null || Node.shadows == null ? null : Slots.hostOf(parent));
		}
		into.push(scoping = new CssScoping(start, end, root, was));
		f();
		scoping = was;
	}

	// (a rule in an @scope, in its index; for invalidation as if after its root's and its end's selectors)
	function scope(s:CssSelector, rule:Rule) {
		var at = scoping;
		while (at != null) {
			for (list in [at.start, at.end]) if (list != null) for (x in list) {
				ruleSelectors.push(x);
				ruleSelectors.push(CssSelector.of(x.compounds.concat(s.compounds), x.combinators.concat([Descendant]).concat(s.combinators), null, s.pseudo));
			}
			at = @:privateAccess at.outer;
		}
		ruleSelectors.push(s);
		if (never(s)) return;
		switch s.pseudo {
			case null: scoping.add(null, s, rule);
			case Slotted(_, _) | Part(_, _, _):
			case p:
				var name = pseudoName(p);
				if (name != null) scoping.add(name, s, rule);
		}
	}

	// (the @scope rules that match el, each as near as its root is; whether any)
	function matchScoped(el:Element, pseudo:Null<String>, out:Array<CssIndexed<Rule>>):Bool {
		var from = out.length;
		function within(all:Null<Array<CssScoping<Rule>>>, cache:CssMatcher.CssHasCache, host:Null<Element>) {
			if (all == null) return;
			for (s in all) s.at(@:privateAccess document.version, document.stateVersion);
			for (s in all) {
				var idx = pseudo == null ? s.rules : s.pseudos.get(pseudo);
				if (idx == null || idx.length == 0) continue;
				var best = new Map<Int, Bool>();
				for (r in s.roots(el, cache, host)) {
					var found = [];
					idx.matching(el, found, null, r.root, cache, host);
					for (m in found) if (!best.exists(m.value.index)) {
						best.set(m.value.index, true);
						var near = m.value.at(r.distance);
						out.push(new CssIndexed(m.selector, near, m.order));
					}
				}
			}
		}
		var sr = Node.shadows == null ? null : Slots.rootShadow(el);
		if (sr == null) within(scopings, sharer.hasCache, null)
		else if (shadowScopings != null) within(shadowScopings.get(sr), getShadowScope(sr).sharer.hasCache, Slots.hostOf(sr));
		var own = Node.shadows == null || shadowScopings == null ? null : Slots.shadowOf(el);
		if (own != null) within(shadowScopings.get(own), getShadowScope(own).sharer.hasCache, el);
		return out.length > from;
	}

	function containerRule(m:CssMedia) {
		if (m.others != null) for (o in m.others) containerRule(o);
		containerRules = true;
		if (m.container.axes & CssContainer.STYLE != 0) styleQueries = true;
		if (m.container.axes & CssContainer.UNITS != 0) containerUnits = true;
		// (a container's attributes style what is in it)
		if (m.container.axes & CssContainer.ATTRIBUTES != 0)
			ruleSelectors.push(CssSelector.of([[Attribute("*", NoNamespace, Exists, "", AsDocument)], [Universal(AnyNamespace)]], [Descendant], null, null));
	}

	function queried(el:Element, pseudo:Bool, found:Array<CssIndexed<Rule>>):Array<CssIndexed<Rule>> {
		var any = false;
		for (m in found) if (m.value.container != null) any = true;
		if (!any) return found;
		return [for (m in found) if (m.value.container == null || inside(el, pseudo, m.value.container)) m];
	}

	function inside(el:Element, pseudo:Bool, conditions:Array<CssMedia>):Bool {
		for (m in conditions) if (!holdsIn(el, pseudo, m) && (m.others == null || !Lambda.exists(m.others, o -> holdsIn(el, pseudo, o)))) return false;
		return true;
	}

	function holdsIn(el:Element, pseudo:Bool, m:CssMedia):Bool {
		var c = containerFor(el, pseudo, m.container);
		if (c == null) return false;
		var s = computed(c), size:Null<Array<Float>> = null;
		if (m.container.axes & (CssContainer.INLINE | CssContainer.BLOCK) != 0) {
			if (!contains(s)) return false;
			size = sized(c, el);
			if (size == null) return false;
		}
		var calc:CssCalcContext = {
			fontSize: s.fontSize(), rootFontSize: rootFontSize(), lineHeight: s.lineHeight(), rootLineHeight: rootLineHeight(),
			metrics: s.fontMetrics(), rootMetrics: rootMetrics(), viewport: viewport(), container: containerBox(c, null)
		};
		// (the container's own custom properties and attributes)
		var r:Null<CssResolver> = null;
		function substitute(v:Array<CssValue>):Null<Array<CssValue>> {
			if (!CssMedia.replaced(v)) return v;
			if (usesAttr(v)) CssResolver.attrs ??= @:privateAccess CssValues.attr;
			return (r ??= resolverOf(c, s)).substitute(v);
		}
		return m.within(size == null ? 0 : size[0], size == null ? 0 : size[1], calc, (name, value) -> declares(c, s, name, value == null ? null : substitute(value) ?? return false),
			v -> numeric(s, substitute(v) ?? return null, calc), substitute);
	}

	// (a box size containment applies to: another's size is not known)
	static function contains(s:CssStyle):Bool
		return switch s.text("display") {
			case "inline" | "contents" | "none" | "table" | "inline-table" | "ruby": false;
			case d: !d.startsWith("table-") || d == "table-caption";
		}

	function resolverOf(c:Element, s:CssStyle):CssResolver {
		var r = new CssResolver(this, s, null, false, false);
		@:privateAccess r.element = c;
		@:privateAccess r.of = s;
		return r;
	}

	// (a style query's: the container's computed custom property the query's value, a var() in it the container's too)
	function declares(c:Element, s:CssStyle, name:String, value:Null<Array<CssValue>>):Bool {
		var v = s.customs.get(name), initial = registered.get(name)?.initial;
		if (value == null) return v != null && (initial == null || trimmed(v) != trimmed(initial));
		var to:Null<Array<CssValue>> = switch value {
			case [Token(_.kind => Ident(Css.lower(_) => "initial"))]: initial;
			case [Token(_.kind => Ident(Css.lower(_) => "inherit" | "unset"))]:
				var p = parentOf(c);
				p == null || p.nodeType != Node.ELEMENT_NODE ? initial : computed(cast p).customs.get(name);
			case _:
				var rule = registered.get(name);
				rule == null ? value : @:privateAccess resolverOf(c, s).registeredValue(rule, value);
		}
		return v == null || to == null ? v == to : trimmed(v) == trimmed(to) || registered.exists(name) && hued(v) == hued(to);
	}

	// (a colour whose hue is powerless, its chroma within the epsilon: the same whatever its hue, Color 4 §12.2)
	static function hued(values:Array<CssValue>):String {
		var t = trimmed(values), e = ~/^(ok)?lch\(([^ ]+) ([^ ]+) [^ \/)]+/;
		return e.match(t) && Math.abs(Std.parseFloat(e.matched(3))) <= (e.matched(1) == null ? 0.0015 : 0.000004) ? e.replace(t, "$1lch($2 0 0") : t;
	}

	static function numeric(s:CssStyle, value:Array<CssValue>, calc:CssCalcContext):Null<CssQuantity>
		return switch [for (v in value) if (!v.match(Token(_.kind => Whitespace))) v] {
			case [Token(_.kind => Ident(name))]:
				var v:Null<Array<CssValue>> = name.startsWith("--") ? s.customs.get(name) : null;
				// (not a name of another's again)
				switch v {
					case null | [Token(_.kind => Ident(_))]: null;
					case _: numeric(s, v, calc);
				}
			case [Token(_.kind => Number(n, _, _))]: {value: n, unit: ""};
			case [Token(_.kind => Percentage(n, _, _))]: {value: n, unit: "%"};
			case [Token(_.kind => Dimension(n, _, _, unit))]: CssCalc.canonical(n, Css.lower(unit), calc);
			case [f = Function(_, _, _, _)]:
				var c = CssCalc.parse(f);
				c == null ? null : switch CssCalc.simplify(c, calc) {
					case Value(x, unit): {value: x, unit: unit};
					case _: null;
				}
			case _: null;
		}

	static function trimmed(values:Array<CssValue>):String
		return Css.serialize(values).trim();

	// (the nearest flat-tree ancestor the condition's container is: its name, the axes its query reads)
	function containerFor(el:Element, pseudo:Bool, c:CssContainer):Null<Element> {
		var n:Null<Node> = pseudo ? el : parentOf(el);
		while (n != null && n.nodeType == Node.ELEMENT_NODE) {
			var s = computed(cast n);
			if (c.accepts(s.terms(ContainerType), s.terms(ContainerName))) return cast n;
			n = parentOf(n);
		}
		return null;
	}

	// (a container's size, read by el: el styled again when it changes)
	function sized(container:Element, by:Element):Null<Array<Float>> {
		var m = measured.get(container);
		if (m == null) measured.set(container, m = {size: sizeOf == null ? null : sizeOf(container), by: new ObjectMap()});
		m.by.set(by, true);
		return m.size;
	}

	// What container units resolve against (Conditional 5 §7): the nearest container of each axis, the viewport's
	// where there is none; null where none is or one isn't laid out yet (the viewport's then, and styled again
	// once it is).
	override function containerBox(el:Null<Element>, pseudo:Null<String>):Null<{width:Float, height:Float}> {
		if (!containerUnits || el == null) return null;
		var n:Null<Node> = pseudo != null ? el : parentOf(el);
		var w:Null<Float> = null, h:Null<Float> = null, unsized = false;
		while (n != null && n.nodeType == Node.ELEMENT_NODE && (w == null || h == null)) {
			var axes = CssContainer.gives(computed(cast n).terms(ContainerType)) & ~((w == null ? 0 : CssContainer.INLINE) | (h == null ? 0 : CssContainer.BLOCK));
			if (axes != 0 && contains(computed(cast n))) {
				var size = sized(cast n, el);
				if (size == null) unsized = true else {
					if (axes & CssContainer.INLINE != 0) w = size[0];
					if (axes & CssContainer.BLOCK != 0) h = size[1];
				}
			}
			n = parentOf(n);
		}
		if (unsized || w == null && h == null) return null;
		var v = viewport();
		return {width: w ?? v.width, height: h ?? v.height};
	}

	// (a declaration with cqw, cqh, cqi, cqb, cqmin or cqmax)
	static function containerRelative(d:CssDeclared):Bool {
		if (d.values != null && Css.serialize(d.values).toLowerCase().indexOf("cq") >= 0) return true;
		return switch d.value {
			case Terms(t): CssIntern.key(t).indexOf("cq") >= 0;
			case _: false;
		}
	}

	function resolve(el:Element, pseudo:Null<String>, parent:Null<CssStyle>, isRoot:Bool, item:Bool, matched:Array<Rule>, attribute:Null<String>,
			hinted:Null<Array<CssDeclared>>, elContext:Int, ?again:Again):CssStyle {
		var out:Array<CssCandidate> = [];
		for (rule in matched) {
			var spec = rule.zero ? 0 : rule.selector.specificity.toInt();
			var ctx = rule.context < 0 ? elContext : rule.context;
			var k = 0;
			for (d in rule.declarations) out.push(candidate(d, rule.origin, false, rule.layer, spec, rule.order * 4096 + k++, ctx, rule.proximity ?? CssResolver.FAR));
		}
		// (presentational hints: author, specificity zero, before the author's rules and layers)
		if (hinted != null) {
			var k = 0;
			// (the body's margins the user agent's: what a revert goes back to)
			var body = el.localName == "body";
			for (d in hinted) out.push(body && d.property.startsWith("margin-") ? candidate(d, UserAgent, false, UNLAYERED, 0, 1 << 30)
				: candidate(d, Author, false, HINT_LAYER, 0, -1000000 + k++, elContext));
		}
		if (attribute != null) {
			var k = 0;
			for (d in declarations(attribute)) out.push(candidate(d, Author, true, UNLAYERED, 0, k++, elContext));
		}
		if (again != null) {
			again.out = out.copy();
			var k = 0;
			for (d in again.more ?? []) {
				var c = candidate(d, Author, false, UNLAYERED, 0, k++ - 4096);
				c.rank = CssResolver.KEYFRAME;
				out.push(c);
			}
		} else if (out.length > MANY) CssResolver.prune(out);
		return cascaded(out, parent, pseudo, isRoot, item, el, again?.customs);
	}

	static inline var MANY = 12;

	override function rootStyle():Null<CssStyle> {
		var r = document.documentElement;
		if (r != null && root == null) root = computed(r);
		return root;
	}

	// ---- building the index

	function key(origin:CssOrigin, name:String):String
		return '${origin.getIndex()} ' + (name.indexOf("#") < 0 ? name : name.split("#").join('#$sheetAt:'));

	// (an @import's sheet's anonymous layers its own)
	function imported(sheet:CssSheet, f:() -> Void) {
		var was = sheetAt, i = importedSheets.indexOf(sheet);
		if (i < 0) i = importedSheets.push(sheet) - 1;
		sheetAt = was + "/" + i;
		f();
		sheetAt = was;
	}

	final importedSheets:Array<CssSheet> = [];

	// (the layers in their order: each after those in it, Cascade 5 §6.4.3)
	static function rankLayers(layers:Map<String, Int>) {
		var names = [for (n in layers.keys()) n];
		if (names.length < 2) return;
		names.sort((a, b) -> layers.get(a) - layers.get(b));
		var inside = new Map<String, Array<String>>(), known = new Map<String, Bool>();
		function place(name:String) {
			if (known.exists(name)) return;
			known.set(name, true);
			var dot = name.lastIndexOf("."), parent = dot < 0 ? "" : name.substr(0, dot);
			if (dot >= 0) place(parent);
			var list = inside.get(parent);
			if (list == null) inside.set(parent, list = []);
			list.push(name);
		}
		for (n in names) place(n);
		var at = 0;
		function rank(name:String) {
			for (n in inside.get(name) ?? []) rank(n);
			if (name != "") layers.set(name, at++);
		}
		rank("");
	}

	function declareLayers(rules:Array<CssSheetRule>, origin:CssOrigin)
		for (r in rules) switch r {
			case Layer(name, inner):
				if (name != null && !layers.exists(key(origin, name))) layers.set(key(origin, name), Lambda.count(layers));
				if (inner != null) declareLayers(inner, origin);
			case Media(m, inner) if (m.container != null || m.matches(media)): declareLayers(inner, origin);
			case Import(sheet, m, layer, _) if (m.matches(media)):
				if (layer != null && !layers.exists(key(origin, layer))) layers.set(key(origin, layer), Lambda.count(layers));
				imported(sheet, () -> declareLayers(sheet.rules, origin));
			case Scope(_, _, inner): declareLayers(inner, origin);
			case _:
		}

	inline function markImportantFast(d:CssDeclared) {
		if (d.important) important = true;
		if (d.important) switch d.property {
			case "transform": importantFast |= 1;
			case "opacity": importantFast |= 2;
			case "background-color" | "background": importantFast |= 4;
			case "all": importantFast |= 7;
			case _:
		}
	}

	function add(rules:Array<CssSheetRule>, origin:CssOrigin, layer:Null<String>, zero = false) {
		for (r in rules) switch r {
			case Style(selectors, declarations):
				var o = order++, viewport = false, content = false, ruleTrans = false;
				for (d in declarations) if (viewportRelative(d)) viewport = true;
				if (viewport && !containerUnits) for (d in declarations) if (containerRelative(d)) containerUnits = true;
				// (content, or all: what generates a ::before or ::after)
				for (d in declarations) if (d.property == "content" || d.property == "all") content = true;
				for (d in declarations) if (!attrUses && d.values != null && usesAttr(d.values)) attrUses = true;
				for (d in declarations) if (!targets && targeting(d)) targets = true;
				for (d in declarations) {
					if ((!explicitCounters || !numbered && origin != UserAgent) && usesCounterDecl(d)) {
						explicitCounters = true;
						if (origin != UserAgent) numbered = true;
					}
					if (origin == Author && !authorListStyle && isNumericListStyleDecl(d)) authorListStyle = true;
					if (d.id == CssProperty.TransitionDuration || d.id == CssProperty.TransitionDelay
						|| d.id == CssProperty.AnimationName || d.id == CssProperty.AnimationDuration || d.property == "all") {
						hasTransitions = true;
						ruleTrans = true;
					}
					if (origin == Author) {
						if (!authorAppearance && (d.id == CssProperty.Appearance || d.property == "all")) authorAppearance = true;
						if (!authorAccentColor && (d.id == CssProperty.AccentColor || d.property == "all")) authorAccentColor = true;
					}
					markImportantFast(d);
				}
				if (viewport) viewportUnits = true;
				var l = zero ? HINT_LAYER : layer == null ? UNLAYERED : layers.get(key(origin, layer));
				for (s in selectors) {
					var rule:Rule = {
						selector: s,
						declarations: declarations,
						origin: origin,
						layer: l,
						order: o,
						zero: zero,
						index: ruleCount++,
						viewport: viewport,
						context: 0,
						container: containing
					};
					if (scoping != null) {
						scope(s, rule);
						sharer.watch(s);
						continue;
					}
					ruleSelectors.push(s);
					switch s.pseudo {
						case _ if (never(s)):
						case null:
							index.add(s, rule);
							if (ruleTrans) (transitionIndex ??= new CssRuleIndex()).add(s, true);
							sharer.watch(s);
						case Slotted(_, _):
						case Part(_, _, sub):
							if (sub == null) {
								(docPartRules ??= []).push(rule);
							} else {
								var name = pseudoName(sub);
								if (name != null) {
									var m = docPartPseudos ??= new Map();
									var list = m.get(name);
									if (list == null) m.set(name, list = []);
									list.push(rule);
									if (content) {
										var gm = docPartGenerators ??= new Map();
										var glist = gm.get(name);
										if (glist == null) gm.set(name, glist = []);
										glist.push(rule);
									}
								}
							}
						case p:
							var name = pseudoName(p);
							if (name == null) continue;
							var i = pseudos.get(name);
							if (i == null) pseudos.set(name, i = new CssRuleIndex());
							i.add(s, rule);
							if (content) {
								var g = generators.get(name);
								if (g == null) generators.set(name, g = new CssRuleIndex());
								g.add(s, rule);
							}
					}
				}
			case Media(m, inner) if (m.container != null):
				var was = containing;
				containerRule(m);
				containing = was == null ? [m] : was.concat([m]);
				add(inner, origin, layer, zero);
				containing = was;
			case Media(m, inner):
				queries.push(m);
				if (m.matches(media)) add(inner, origin, layer, zero) else skip(inner);
			case Layer(name, inner): if (inner != null) add(inner, origin, name, zero);
			case Import(sheet, m, l, _):
				queries.push(m);
				if (m.matches(media)) imported(sheet, () -> add(sheet.rules, origin, l ?? layer, zero)) else skip(sheet.rules);
			case Scope(start, end, inner): inScope(start, end, scopings, () -> add(inner, origin, layer, zero));
			case Page(p):
				p.order = order++;
				pages.push(p);
			case FontFace(f): fontFace(f, rankOf(origin, layer));
			case CounterStyle(c): if (wins(origin, layer, "counter-style " + c.name)) counterStyles.push(c);
			case FontPaletteValues(p): fontPaletteValues.push(p);
			case FontFeatureValues(v): fontFeatureValues.push(v);
			case Property(p): if (CssSyntax.registers(p) && wins(origin, layer, "property " + p.name)) registered.set(p.name, p);
			case Keyframes(k):
				if (!containerUnits) for (f in k.frames) for (d in f.declarations) if (containerRelative(d)) containerUnits = true;
				if (wins(origin, layer, "keyframes " + k.name)) keyframes.set(k.name, k);
		}
	}

	// (the layer of the rule that gives each name: a later rule's of a lower one doesn't)
	final ranks = new Map<String, Int>();

	function wins(origin:CssOrigin, layer:Null<String>, name:String):Bool {
		var rank = rankOf(origin, layer), was = ranks.get(name);
		if (was != null && was > rank) return false;
		ranks.set(name, rank);
		return true;
	}

	function rankOf(origin:CssOrigin, layer:Null<String>):Int
		return origin.getIndex() * 2 * UNLAYERED + (layer == null ? UNLAYERED : layers.get(key(origin, layer)));

	final fontRanks:Array<Int> = [];

	// (a higher layer's after a lower one's, as if it came later)
	function fontFace(f:CssFontFace, rank:Int) {
		var k = fontRanks.length;
		while (k > 0 && fontRanks[k - 1] > rank) k--;
		fontFaces.insert(k, f);
		fontRanks.insert(k, rank);
	}

	// ---- shadow tree scopes (CSS Scoping 1)

	function getUaScope():UaScope {
		if (uaScope != null) return uaScope;
		var ua:UaScope = {
			index: new CssRuleIndex<Rule>(),
			pseudos: new Map(),
			generators: new Map(),
			layers: new Map(),
			watched: []
		};
		uaScope = ua;
		function declLayers(rules:Array<CssSheetRule>, origin:CssOrigin)
			for (r in rules) switch r {
				case Layer(name, inner):
					if (name != null && !ua.layers.exists(key(origin, name))) ua.layers.set(key(origin, name), Lambda.count(ua.layers));
					if (inner != null) declLayers(inner, origin);
				case Media(m, inner) if (m.container != null || m.matches(media)): declLayers(inner, origin);
				case Import(sheet, m, layer, _) if (m.matches(media)):
					if (layer != null && !ua.layers.exists(key(origin, layer))) ua.layers.set(key(origin, layer), Lambda.count(ua.layers));
					declLayers(sheet.rules, origin);
				case _:
			}
		function addUa(rules:Array<CssSheetRule>, origin:CssOrigin, layer:Null<String>, zero:Bool, ctx:Int)
			for (r in rules) switch r {
				case Style(selectors, declarations):
					var o = order++, viewport = false, content = false;
					for (d in declarations) if (viewportRelative(d)) viewport = true;
					for (d in declarations) if (d.property == "content" || d.property == "all") content = true;
					for (d in declarations) if (!attrUses && d.values != null && usesAttr(d.values)) attrUses = true;
					for (d in declarations) if (!targets && targeting(d)) targets = true;
					for (d in declarations) {
						if ((!explicitCounters || !numbered && origin != UserAgent) && usesCounterDecl(d)) {
							explicitCounters = true;
							if (origin != UserAgent) numbered = true;
						}
						if (origin == Author && !authorListStyle && isNumericListStyleDecl(d)) authorListStyle = true;
					if (!hasTransitions && (d.id == CssProperty.TransitionDuration || d.id == CssProperty.TransitionDelay
						|| d.id == CssProperty.AnimationName || d.id == CssProperty.AnimationDuration || d.property == "all")) hasTransitions = true;
					if (origin == Author) {
						if (!authorAppearance && (d.id == CssProperty.Appearance || d.property == "all")) authorAppearance = true;
						if (!authorAccentColor && (d.id == CssProperty.AccentColor || d.property == "all")) authorAccentColor = true;
					}
						markImportantFast(d);
					}
					if (viewport) viewportUnits = true;
					var l = zero ? HINT_LAYER : layer == null ? UNLAYERED : ua.layers.get(key(origin, layer));
					for (s in selectors) {
						var rule:Rule = {
							selector: s,
							declarations: declarations,
							origin: origin,
							layer: l,
							order: o,
							zero: zero,
							index: ruleCount++,
							viewport: viewport,
							context: ctx,
							container: null
						};
						switch s.pseudo {
							case _ if (never(s)):
							case null:
								ua.index.add(s, rule);
								ua.watched.push(s);
							case Slotted(_, _) | Part(_, _, _):
							case p:
								var name = pseudoName(p);
								if (name == null) continue;
								var i = ua.pseudos.get(name);
								if (i == null) ua.pseudos.set(name, i = new CssRuleIndex());
								i.add(s, rule);
								if (content) {
									var g = ua.generators.get(name);
									if (g == null) ua.generators.set(name, g = new CssRuleIndex());
									g.add(s, rule);
								}
						}
					}
				case Media(m, inner): if (m.matches(media)) addUa(inner, origin, layer, zero, ctx) else skip(inner);
				case Layer(name, inner): if (inner != null) addUa(inner, origin, name, zero, ctx);
				case Import(sheet, m, l, _): if (m.matches(media)) addUa(sheet.rules, origin, l ?? layer, zero, ctx) else skip(sheet.rules);
				case _:
			}
		if (hintSheet != null) {
			var start = order;
			order = -100000;
			addUa(hintSheet.rules, Author, null, true, -1);
			order = start;
		}
		for (s in sheets) if (s.sheet.origin != Author && (s.media == null || s.media.matches(media))) declLayers(s.sheet.rules, s.sheet.origin);
		for (s in sheets) if (s.sheet.origin != Author && (s.media == null || s.media.matches(media))) addUa(s.sheet.rules, s.sheet.origin, null, false, 0);
		return ua;
	}

	function getShadowScope(sr:ShadowRoot):ScopeRules {
		if (shadowScopes == null) shadowScopes = new ObjectMap();
		var existing = shadowScopes.get(sr);
		if (existing != null) return existing;
		sr.scoped = true;
		var ua = getUaScope();
		var srSheets = shadowLoader == null ? [] : shadowLoader(sr), depth = Slots.treeDepth(sr);
		var like = scopeLike(depth, srSheets);
		if (like != null) {
			var scope:ScopeRules = {
				root: sr,
				depth: depth,
				index: like.index,
				pseudos: like.pseudos,
				generators: like.generators,
				hostRules: like.hostRules,
				hostPseudos: like.hostPseudos,
				hostGenerators: like.hostGenerators,
				slottedRules: like.slottedRules,
				slottedPseudos: like.slottedPseudos,
				slottedGenerators: like.slottedGenerators,
				partRules: like.partRules,
				partPseudos: like.partPseudos,
				partGenerators: like.partGenerators,
				layers: like.layers,
				sharer: new CssSharing<CssStyle>(like.sharer),
				bloom: like.bloom,
				sheets: srSheets
			};
			shadowScopes.set(sr, scope);
			return scope;
		}
		var scope:ScopeRules = {
			root: sr,
			depth: depth,
			index: new CssRuleIndex<Rule>(),
			pseudos: new Map(),
			generators: new Map(),
			hostRules: new CssRuleIndex<Rule>(),
			hostPseudos: new Map(),
			hostGenerators: new Map(),
			slottedRules: [],
			slottedPseudos: new Map(),
			slottedGenerators: new Map(),
			partRules: [],
			partPseudos: new Map(),
			partGenerators: new Map(),
			layers: new Map(),
			sharer: new CssSharing<CssStyle>(),
			bloom: new CssBloom(),
			sheets: srSheets
		};
		for (s in ua.watched) scope.sharer.watch(s);
		shadowScopes.set(sr, scope);
		if (scopes.length < SCOPES) scopes.push(scope);
		if (srSheets.length == 0) return scope;
		var addedSelectors = false;
		function declLayers(rules:Array<CssSheetRule>, origin:CssOrigin)
			for (r in rules) switch r {
				case Layer(name, inner):
					if (name != null && !scope.layers.exists(key(origin, name))) scope.layers.set(key(origin, name), Lambda.count(scope.layers));
					if (inner != null) declLayers(inner, origin);
				case Media(m, inner) if (m.container != null || m.matches(media)): declLayers(inner, origin);
				case Import(sheet, m, layer, _) if (m.matches(media)):
					if (layer != null && !scope.layers.exists(key(origin, layer))) scope.layers.set(key(origin, layer), Lambda.count(scope.layers));
					declLayers(sheet.rules, origin);
				case _:
			}
		function addScope(rules:Array<CssSheetRule>, origin:CssOrigin, layer:Null<String>)
			for (r in rules) switch r {
				case Style(selectors, declarations):
					var o = order++, viewport = false, content = false;
					for (d in declarations) if (viewportRelative(d)) viewport = true;
					if (viewport && !containerUnits) for (d in declarations) if (containerRelative(d)) containerUnits = true;
					for (d in declarations) if (d.property == "content" || d.property == "all") content = true;
					for (d in declarations) if (!attrUses && d.values != null && usesAttr(d.values)) attrUses = true;
					for (d in declarations) if (!targets && targeting(d)) targets = true;
					for (d in declarations) {
						if ((!explicitCounters || !numbered && origin != UserAgent) && usesCounterDecl(d)) {
							explicitCounters = true;
							if (origin != UserAgent) numbered = true;
						}
						if (origin == Author && !authorListStyle && isNumericListStyleDecl(d)) authorListStyle = true;
					if (!hasTransitions && (d.id == CssProperty.TransitionDuration || d.id == CssProperty.TransitionDelay
						|| d.id == CssProperty.AnimationName || d.id == CssProperty.AnimationDuration || d.property == "all")) hasTransitions = true;
					if (origin == Author) {
						if (!authorAppearance && (d.id == CssProperty.Appearance || d.property == "all")) authorAppearance = true;
						if (!authorAccentColor && (d.id == CssProperty.AccentColor || d.property == "all")) authorAccentColor = true;
					}
						markImportantFast(d);
					}
					if (viewport) viewportUnits = true;
					var l = layer == null ? UNLAYERED : scope.layers.get(key(origin, layer));
					for (s in selectors) {
						var rule:Rule = {
							selector: s,
							declarations: declarations,
							origin: origin,
							layer: l,
							order: o,
							zero: false,
							index: ruleCount++,
							viewport: viewport,
							context: scope.depth,
							container: containing
						};
						addedSelectors = true;
						if (scoping != null) {
							this.scope(s, rule);
							scope.sharer.watch(s);
							continue;
						}
						ruleSelectors.push(s);
						switch s.pseudo {
							case _ if (never(s)):
							case Slotted(_, sub):
								if (sub == null) {
									scope.slottedRules.push(rule);
								} else {
									var name = pseudoName(sub);
									if (name != null) {
										var list = scope.slottedPseudos.get(name);
										if (list == null) scope.slottedPseudos.set(name, list = []);
										list.push(rule);
										if (content) {
											var glist = scope.slottedGenerators.get(name);
											if (glist == null) scope.slottedGenerators.set(name, glist = []);
											glist.push(rule);
										}
									}
								}
							case Part(_, _, sub):
								if (sub == null) {
									scope.partRules.push(rule);
								} else {
									var name = pseudoName(sub);
									if (name != null) {
										var list = scope.partPseudos.get(name);
										if (list == null) scope.partPseudos.set(name, list = []);
										list.push(rule);
										if (content) {
											var glist = scope.partGenerators.get(name);
											if (glist == null) scope.partGenerators.set(name, glist = []);
											glist.push(rule);
										}
									}
								}
							case null:
								if (s.targetsHost()) {
									scope.hostRules.add(s, rule);
									if (!onlyHost(s)) {
										scope.index.add(s, rule);
										scope.sharer.watch(s);
									}
								} else {
									scope.index.add(s, rule);
									scope.sharer.watch(s);
								}
							case p:
								var name = pseudoName(p);
								if (name == null) continue;
								if (s.targetsHost()) {
									var hi = scope.hostPseudos.get(name);
									if (hi == null) scope.hostPseudos.set(name, hi = new CssRuleIndex());
									hi.add(s, rule);
									if (content) {
										var hg = scope.hostGenerators.get(name);
										if (hg == null) scope.hostGenerators.set(name, hg = new CssRuleIndex());
										hg.add(s, rule);
									}
								}
								if (!onlyHost(s)) {
									var i = scope.pseudos.get(name);
									if (i == null) scope.pseudos.set(name, i = new CssRuleIndex());
									i.add(s, rule);
									if (content) {
										var g = scope.generators.get(name);
										if (g == null) scope.generators.set(name, g = new CssRuleIndex());
										g.add(s, rule);
									}
								}
						}
					}
				case Media(m, inner) if (m.container != null):
					var was = containing;
					containerRule(m);
					containing = was == null ? [m] : was.concat([m]);
					addScope(inner, origin, layer);
					containing = was;
				case Media(m, inner):
					queries.push(m);
					if (m.matches(media)) addScope(inner, origin, layer) else skip(inner);
				case Layer(name, inner): if (inner != null) addScope(inner, origin, name);
				case Import(sheet, m, l, _):
					queries.push(m);
					if (m.matches(media)) addScope(sheet.rules, origin, l ?? layer) else skip(sheet.rules);
				case FontFace(f): fontFace(f, rankOf(origin, null));
				case CounterStyle(c): counterStyles.push(c);
				case FontPaletteValues(p): fontPaletteValues.push(p);
				case FontFeatureValues(v): fontFeatureValues.push(v);
				case Property(p): if (CssSyntax.registers(p)) registered.set(p.name, p);
				case Keyframes(k): keyframes.set(k.name, k);
				case Scope(start, end, inner):
					var all = (shadowScopings ??= new ObjectMap()).get(sr);
					if (all == null) shadowScopings.set(sr, all = []);
					inScope(start, end, all, () -> addScope(inner, origin, layer));
				case _:
			}
		var wasAt = sheetAt;
		for (s in srSheets) if (s.media != null) queries.push(s.media);
		for (i => s in srSheets) if (s.media == null || s.media.matches(media)) {
			sheetAt = "" + i;
			declLayers(s.sheet.rules, s.sheet.origin);
		}
		rankLayers(scope.layers);
		for (i => s in srSheets) if (s.media == null || s.media.matches(media)) {
			sheetAt = "" + i;
			owner = s.owner ?? Slots.hostOf(sr);
			addScope(s.sheet.rules, s.sheet.origin, null);
		}
		owner = null;
		sheetAt = wasAt;
		if (addedSelectors) reindexed++;
		return scope;
	}

	static function onlyHost(s:CssSelector):Bool {
		for (p in s.compounds[s.compounds.length - 1])
			if (p.match(Pseudo(Host(_) | HostContext(_)))) return true;
		return false;
	}

	static function firstAssignedSlot(el:Element):Null<Element> {
		var slot = Slots.assignedSlot(el);
		if (slot != null) return slot;
		var p = el.parentElement;
		while (p != null && Slots.isSlot(p) && Slots.rootShadow(p) != null && Slots.flatSlotNodes(p) == null) {
			slot = Slots.assignedSlot(p);
			if (slot != null) return slot;
			p = p.parentElement;
		}
		return null;
	}

	function matchSlotted(el:Element, slot:Element, pseudo:Null<String>, forGenerators:Bool, out:Array<CssIndexed<Rule>>) {
		var s:Null<Element> = slot;
		while (s != null) {
			var sr = Slots.rootShadow(s);
			if (sr != null) {
				var sc = getShadowScope(sr);
				var rules = pseudo == null ? sc.slottedRules : (forGenerators ? sc.slottedGenerators : sc.slottedPseudos).get(pseudo);
				if (rules != null && rules.length > 0) {
					var srHost = Slots.hostOf(sr);
					for (rule in rules) {
						switch rule.selector.pseudo {
							case Slotted(innerSel, _):
								if (CssMatcher.matches(rule.selector, s, null, sc.sharer.hasCache, srHost)
									&& CssMatcher.matches(innerSel, el))
									out.push(new CssIndexed(rule.selector, rule, rule.index));
							default:
						}
					}
				}
			}
			s = Slots.assignedSlot(s);
		}
	}

	function matchParts(el:Element, elShadow:ShadowRoot, partAttr:String, pseudo:Null<String>, forGenerators:Bool, out:Array<CssIndexed<Rule>>) {
		var exposed = splitTokens(partAttr);
		if (exposed.length == 0) return;
		var curSr:Null<ShadowRoot> = elShadow;
		while (curSr != null && exposed.length > 0) {
			var host = Slots.hostOf(curSr);
			if (host == null) break;
			var outerSr = Slots.rootShadow(host);
			var rules:Null<Array<Rule>>;
			var hasCache:CssMatcher.CssHasCache;
			var outerHost:Null<Element>;
			if (outerSr == null) {
				rules = pseudo == null ? docPartRules : (forGenerators ? docPartGenerators : docPartPseudos)?.get(pseudo);
				hasCache = sharer.hasCache;
				outerHost = null;
			} else {
				var outerScope = getShadowScope(outerSr);
				rules = pseudo == null ? outerScope.partRules : (forGenerators ? outerScope.partGenerators : outerScope.partPseudos).get(pseudo);
				hasCache = outerScope.sharer.hasCache;
				outerHost = Slots.hostOf(outerSr);
			}
			if (rules != null && rules.length > 0) {
				for (rule in rules) {
					switch rule.selector.pseudo {
						case Part(names, pseudos, _):
							var allPresent = true;
							for (n in names) if (!exposed.contains(n)) {
								allPresent = false;
								break;
							}
							if (!allPresent) continue;
							if (!CssMatcher.matches(rule.selector, host, null, hasCache, outerHost)) continue;
							if (pseudos != null) {
								var ok = true;
								for (pc in pseudos) if (!CssMatcher.matchesPseudo(pc, el)) {
									ok = false;
									break;
								}
								if (!ok) continue;
							}
							out.push(new CssIndexed(rule.selector, rule, rule.index));
						default:
					}
				}
			}
			if (outerSr == null) break;
			var ep = host.getAttribute("exportparts");
			if (ep == null || ep == "") break;
			exposed = exportParts(ep, exposed);
			curSr = outerSr;
		}
	}

	static inline function isSpace(c:Int):Bool
		return c == 32 || c == 9 || c == 10 || c == 12 || c == 13;

	static function splitTokens(s:String):Array<String> {
		var out:Array<String> = [];
		var i = 0, n = s.length;
		while (i < n) {
			while (i < n && isSpace(StringTools.fastCodeAt(s, i))) i++;
			var start = i;
			while (i < n && !isSpace(StringTools.fastCodeAt(s, i))) i++;
			if (i > start) out.push(s.substring(start, i));
		}
		return out;
	}

	static function trimSpace(s:String):String {
		var a = 0, b = s.length;
		while (a < b && isSpace(StringTools.fastCodeAt(s, a))) a++;
		while (b > a && isSpace(StringTools.fastCodeAt(s, b - 1))) b--;
		return s.substring(a, b);
	}

	static function hasSpace(s:String):Bool {
		for (i in 0...s.length) if (isSpace(StringTools.fastCodeAt(s, i))) return true;
		return false;
	}

	static function exportParts(attr:String, current:Array<String>):Array<String> {
		var out:Array<String> = [];
		for (entry in attr.split(",")) {
			var t = trimSpace(entry);
			if (t == "") continue;
			var colon = t.indexOf(":");
			var from:String, to:String;
			if (colon < 0) {
				if (hasSpace(t)) continue;
				from = t;
				to = t;
			} else {
				if (t.indexOf(":", colon + 1) >= 0) continue;
				from = trimSpace(t.substring(0, colon));
				to = trimSpace(t.substring(colon + 1));
				if (from == "" || to == "" || hasSpace(from) || hasSpace(to)) continue;
			}
			if (current.contains(from) && !out.contains(to)) out.push(to);
		}
		return out;
	}

	// (rules a query leaves out numbered as if they were in: the others' numbers the same at any size, the
	// cascades seen by them still good after resize)
	function skip(rules:Array<CssSheetRule>)
		for (r in rules) switch r {
			case Style(selectors, _):
				order++;
				ruleCount += selectors.length;
			case Media(_, inner): skip(inner);
			case Layer(_, inner) if (inner != null): skip(inner);
			case Scope(_, _, inner): skip(inner);
			case Import(sheet, _, _, _): skip(sheet.rules);
			case Page(_): order++;
			case _:
		}

	static inline var UNLAYERED = 1 << 20;
	static inline var HINT_LAYER = -1;

	// (a declaration with vw, vh, vi, vb, vmin or vmax, of any viewport: s, l, d)
	static function viewportRelative(d:CssDeclared):Bool {
		if (d.values != null && viewportValues(d.values)) return true;
		return switch d.value {
			case Terms(t): viewportTerms(t);
			case _: false;
		}
	}

	// (a style attribute's text that may have a viewport unit: told apart from vw's own letters loosely, more not less)
	static function viewportText(text:String):Bool {
		var t = text.toLowerCase();
		return t.indexOf("vw") >= 0 || t.indexOf("vh") >= 0 || t.indexOf("vi") >= 0 || t.indexOf("vb") >= 0 || t.indexOf("vmin") >= 0
			|| t.indexOf("vmax") >= 0 || t.indexOf("cq") >= 0;
	}

	static function viewportUnit(unit:String):Bool {
		var u = unit.toLowerCase();
		if (u.length > 2 && (u.charAt(0) == "s" || u.charAt(0) == "l" || u.charAt(0) == "d")) u = u.substr(1);
		return u == "vw" || u == "vh" || u == "vi" || u == "vb" || u == "vmin" || u == "vmax"
			|| u == "cqw" || u == "cqh" || u == "cqi" || u == "cqb" || u == "cqmin" || u == "cqmax";
	}

	static function viewportTerms(terms:Array<CssTerm>):Bool {
		for (t in terms) switch t {
			case Dimension(_, unit): if (viewportUnit(unit)) return true;
			case Calc(c, _, _): if (viewportCalc(c)) return true;
			case Func(_, args) | Brackets(_, args) | Part(_, args): if (viewportTerms(args)) return true;
			case _:
		}
		return false;
	}

	static function viewportCalc(c:CssCalcNode):Bool
		return switch c {
			case Value(_, unit): viewportUnit(unit);
			case Sum(items) | Product(items) | Fn(_, items): Lambda.exists(items, viewportCalc);
			case Negate(item) | Invert(item): viewportCalc(item);
			case Word(_): false;
		}

	static function viewportValues(values:Array<CssValue>):Bool {
		for (v in values) switch v {
			case Token(t): switch t.kind {
					case Dimension(_, _, _, unit): if (viewportUnit(unit)) return true;
					case _:
				}
			case Function(_, inner, _, _) | Block(_, inner, _): if (viewportValues(inner)) return true;
			case _:
		}
		return false;
	}

	// (a compound with :visited and the like: never)
	static function never(s:CssSelector):Bool {
		for (c in s.compounds)
			for (x in c)
				if (x.match(Pseudo(Never(_)))) return true;
		return false;
	}

	static function pseudoName(p:CssPseudoElement):Null<String>
		return switch p {
			case Before: "before";
			case After: "after";
			case Marker: "marker";
			case BeforeMarker: "before::marker";
			case AfterMarker: "after::marker";
			case FirstLine: "first-line";
			case FirstLetter: "first-letter";
			case Placeholder: "placeholder";
			case Selection: "selection";
			case Backdrop: "backdrop";
			case FileSelectorButton: "file-selector-button";
			case FootnoteCall: "footnote-call";
			case FootnoteMarker: "footnote-marker";
			case Scrollbar: "-webkit-scrollbar";
			case _: null;
		}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	static inline function candidate(d:CssDeclared, origin:CssOrigin, attached:Bool, layer:Int, specificity:Int, order:Int, context = 0,
			proximity = CssResolver.FAR):CssCandidate
		return CssResolver.candidate(d, origin, attached, layer, specificity, order, context, proximity);
}

@:structInit
private class Rule {
	public var selector:CssSelector;
	public var declarations:Array<CssDeclared>;
	public var origin:CssOrigin;
	public var layer:Int;
	public var order:Int;
	public var zero:Bool;
	public var index:Int;
	public var viewport:Bool;
	public var context:Int;
	public var container:Null<Array<CssMedia>>;
	public var proximity:Null<Int> = null;
	// (whether it declares an SVG geometry property: -1 not yet known)
	var geometry = -1;

	public function geometric():Bool {
		if (geometry < 0) geometry = @:privateAccess CssStyles.declaresGeometry(declarations) ? 1 : 0;
		return geometry == 1;
	}

	public function at(proximity:Int):Rule
		return {
			selector: selector, declarations: declarations, origin: origin, layer: layer, order: order, zero: zero, index: index, viewport: viewport,
			context: context, container: container, proximity: proximity
		};
}

@:structInit
private class UaScope {
	public var index:CssRuleIndex<Rule>;
	public var pseudos:Map<String, CssRuleIndex<Rule>>;
	public var generators:Map<String, CssRuleIndex<Rule>>;
	public var layers:Map<String, Int>;
	public var watched:Array<CssSelector>;
}

@:structInit
private class ScopeRules {
	public var root:ShadowRoot;
	public var depth:Int;
	public var index:CssRuleIndex<Rule>;
	public var pseudos:Map<String, CssRuleIndex<Rule>>;
	public var generators:Map<String, CssRuleIndex<Rule>>;
	public var hostRules:CssRuleIndex<Rule>;
	public var hostPseudos:Map<String, CssRuleIndex<Rule>>;
	public var hostGenerators:Map<String, CssRuleIndex<Rule>>;
	public var slottedRules:Array<Rule>;
	public var slottedPseudos:Map<String, Array<Rule>>;
	public var slottedGenerators:Map<String, Array<Rule>>;
	public var partRules:Array<Rule>;
	public var partPseudos:Map<String, Array<Rule>>;
	public var partGenerators:Map<String, Array<Rule>>;
	public var layers:Map<String, Int>;
	public var sharer:CssSharing<CssStyle>;
	public var bloom:CssBloom;
	public var sheets:Array<CssTreeSheet>;
}

// A style's element, what it was worked out under (null: its own parent's), and for an animated one the cascade's
// and the values over it
@:structInit
private class Origin {
	public var style:CssStyle;
	public var el:Element;
	public var pseudo:Null<String> = null;
	public var parent:Null<CssStyle> = null;
	public var base:Null<CssStyle> = null;
	public var values:Null<Map<Int, Array<CssTerm>>> = null;
}

@:structInit
private class Again {
	public var more:Null<Array<CssDeclared>> = null;
	public var customs:Null<Map<String, Null<Array<CssValue>>>> = null;
	public var out:Null<Array<CssCandidate>> = null;
}

@:structInit
private class Shared {
	public var viewport:Bool;
	public var parent:Null<CssStyle>;
	public var pseudo:Null<String>;
	public var root:Bool;
	public var item:Bool;
	public var context:Int;
	public var attribute:Null<String>;
	public var hints:String;
	public var rules:Array<Int>;
	public var style:CssStyle;
}
