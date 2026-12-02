package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssValue;

import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import helder.core.css.CssCalc.CssCalcNode;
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
	static final NO_SELECTORS:Array<CssSelector> = [];
	static final NO_RESULTS:Array<Bool> = [];
	var sharing = true;
	// (a rule substitutes attr(): styles shared only by elements of the same attributes)
	var attrUses = false;
	// whether a rule makes a cross-reference (target-counter(), target-counters()): what CssCounters keeps each
	// element's counters for (an inline style's not seen: a known limit)
	public var targets(default, null) = false;
	// (how styles came: shared from a sibling or cousin before matching, a
	// cascade seen before, or worked out; distinct styles)
	public var shares(default, null) = 0;
	public var hits(default, null) = 0;
	public var misses(default, null) = 0;

	@:allow(helder.engine.css.CssCascade)
	function new(document:Document, sheets:Array<{sheet:CssSheet, media:Null<CssMedia>}>, media:CssMediaContext, declarations:Null<String->Array<CssDeclared>>,
			hints:Null<Element->Array<CssDeclared>>, ?hintSheet:CssSheet) {
		this.document = document;
		super(media);
		// (its sheets' values computed as each element needs them)
		CssResolver.computes();
		this.declarations = declarations;
		this.hints = hints;
		this.sheets = sheets;
		this.hintSheet = hintSheet;
		for (x in sheets) if (x.sheet == CssUserAgentParts.sheet) {
			CssUserAgentParts.settle();
			parts = CssUserAgentParts.version;
		}
		indexRules();
	}

	// (the user agent's parts' version indexed: -1, none of them styles it; CssUserAgentParts)
	var parts = -1;

	// (parts installed since: the rules indexed again, what shared a style by the rules it matched let go)
	inline function current()
		if (parts >= 0 && parts != CssUserAgentParts.version) {
			parts = CssUserAgentParts.version;
			CssUserAgentParts.settle();
			reindex();
			shared.clear();
			sharer.clear();
		}

	final sheets:Array<{sheet:CssSheet, media:Null<CssMedia>}>;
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
		// (layers' order first, over every sheet, then the rules)
		for (s in sheets) if (s.media != null) queries.push(s.media);
		for (s in sheets) if (s.media == null || s.media.matches(media)) declareLayers(s.sheet.rules, s.sheet.origin);
		for (s in sheets) if (s.media == null || s.media.matches(media)) add(s.sheet.rules, s.sheet.origin, null);
	}

	// Whether a rule for the pseudo-element ("first-letter", "first-line",
	// "before", "after", "marker"...) matches the element. The sheets'
	// rules are indexed by pseudo-element as they are added, so a name no
	// sheet uses is false without matching anything.
	public function hasPseudo(el:Element, name:String):Bool {
		var found = pseudoRules(el, name);
		return found != null && found.length > 0;
	}

	// Whether the element's ::before or ::after (name) can be generated: a rule for it matches that declares its
	// content (not inherited: none else gives it one), so that one a reset's rule matches (*::before {...}) is
	// not styled whole to find it has none.
	public function generates(el:Element, name:String):Bool {
		var found = pseudoRules(el, name, generators);
		return found != null && found.length > 0;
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

	final pseudoFound:Array<CssIndexed<Rule>> = [];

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
				if (s.reads != null) reader(el, s);
			}
			return s;
		}
		var s = cache.get(el);
		if (s != null) return s;
		var p = el.parentNode;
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
		for (el in elements) {
			cache.remove(el);
			for (m in pseudoCache) m.remove(el);
		}
		sharer.clear();
		bloom.reset();
		sharer.hasCache.clear();
	}

	// An element's style let go, made again when next asked, the sharing
	// cache kept: within a restyle that forget began (the document as it
	// was then), what it is styled again with.
	public function drop(el:Element) {
		cache.remove(el);
		for (m in pseudoCache) m.remove(el);
	}

	// Every selector of the rules in effect (pseudo-elements' too), for a
	// restyle tracker's invalidation sets (CssInvalidation.of).
	public function selectors():Array<CssSelector>
		return ruleSelectors;

	// Whether these styles hold in another media context (a window
	// resized): every media query the cascade read matches it as it
	// matched this one's, and, at another size, no declaration has a
	// viewport unit.
	public function holds(other:CssMediaContext):Bool {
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
				case Media(m, inner): within(inner, flips || m.matches(other) != m.matches(media));
				case Layer(_, inner) if (inner != null): within(inner, flips);
				case Import(sheet, m, _, _): within(sheet.rules, flips || m.matches(other) != m.matches(media));
				case _:
			}
		if (hintSheet != null) within(hintSheet.rules, false);
		for (s in sheets) within(s.sheet.rules, s.media != null && s.media.matches(other) != s.media.matches(media));
		var out = new ObjectMap<Element, Bool>();
		if (n > 0) changed.walk(document, (el, found) -> if (found.length > 0) out.set(el, true), null, skip);
		if (n > 0 && skip != null) skipped.push(changed);
		var r = document.documentElement, was = r == null ? null : cache.get(r);
		media = other;
		if (!fixedViewport) viewportSize = null;
		if (n > 0) reindex();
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
		order = 0;
		ruleCount = 0;
		layers.clear();
		ruleSelectors.resize(0);
		queries.resize(0);
		viewportUnits = false;
		attrUses = false;
		targets = false;
		sharer.unwatch();
		pages.resize(0);
		fontFaces.resize(0);
		counterStyles.resize(0);
		fontPaletteValues.resize(0);
		registered.clear();
		keyframes.clear();
		paged = null;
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

	// (whether values call a function of a name f says yes to, lowercase, inside others too)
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
			hintKeys.set(hinted, k = Std.string([for (d in hinted) [d.property, Std.string(d.value)]]));
		}
		return k;
	}

	static final hintKeys = new ObjectMap<Array<CssDeclared>, String>();
	static var hintKeyCount = 0;

	// ---- an element's style

	function style(el:Element, pseudo:Null<String>, parent:Null<CssStyle>, isRoot:Bool, foreign = false):CssStyle {
		var attribute = pseudo == null && declarations != null ? el.getAttribute("style") : null;
		var hinted = pseudo == null && hints != null ? hints(el) : null;
		var lists = pseudo == null ? CssHints.lists(el) : null;
		if (lists != null) hinted = hinted == null ? lists : hinted.concat(lists);
		var hintKey = hinted == null || hinted.length == 0 ? "" : lists == null ? keyOf(hinted) : Std.string([for (d in hinted) [d.property, Std.string(d.value)]]);
		// (a document whose rules substitute attr(): no style shared by elements whose attributes differ)
		if ((attrUses || attribute != null && attribute.indexOf("attr(") >= 0) && el.hasAttributes()) hintKey += "\x01" + [for (n in el.getAttributeNames()) n + "=" + el.getAttribute(n)].join("\x00");
		// (a sibling's or cousin's style, before matching)
		var sig = sharing && pseudo == null && !isRoot && !foreign ? sharer.signature(el) : null;
		if (sig != null) {
			var c = sharer.share(el, parent, attribute, hintKey, sig);
			if (c != null) {
				shares++;
				if (c.viewport) viewported.set(el, true);
				return c.style;
			}
		}
		// (before matching: it works out its ancestors' styles, which would use the matches' array)
		var item = item(pseudo == null ? el.parentNode : el);
		var idx = pseudo == null ? index : pseudos.get(pseudo);
		// (the rules matched in an array reused, but where a style is worked out within another's)
		var found = depth++ == 0 ? foundScratch : [];
		found.resize(0);
		if (idx != null) {
			bloom.moveTo(el);
			idx.matching(el, found, bloom, null, sharer.hasCache);
		}
		depth--;
		// (what a sharer must match alike: the selectors that are not local this element tried, and their results;
		// copied where one keeps them)
		var tried = idx == null ? 0 : idx.revalidate.length, local = tried <= CssSharing.REVALIDATE;
		var keep = sig != null && local && tried > 0;
		var reval = keep ? idx.revalidate.copy() : NO_SELECTORS;
		var results = keep ? idx.revalidated.copy() : NO_RESULTS;
		// (the same parent style and cascade: the same style)
		var h = parent == null ? 1 : parent.id;
		h = h * 31 + (pseudo == null ? 0 : pseudo.length);
		h = h * 31 + (isRoot ? 1 : 0) + (item ? 2 : 0);
		for (m in found) h = h * 31 + m.value.index;
		if (attribute != null) h = h * 31 + hash(attribute);
		if (hintKey != "") h = h * 31 + hash(hintKey);
		var bucket = shared.get(h);
		if (bucket == null) shared.set(h, bucket = []);
		for (x in bucket)
			if (x.parent == parent && x.pseudo == pseudo && x.root == isRoot && x.item == item && x.attribute == attribute && x.hints == hintKey
				&& same(x.rules, found)) {
				hits++;
				if (x.viewport) viewported.set(el, true);
				if (sig != null && local) sharer.remember(el, parent, attribute, hintKey, sig, x.style, reval, results, x.viewport);
				return x.style;
			}
		misses++;
		var matched = [for (m in found) m.value];
		var s = resolve(el, pseudo, parent, isRoot, item, matched, attribute, hinted);
		var viewport = attribute != null && viewportText(attribute);
		for (r in matched) if (r.viewport) viewport = true;
		if (hinted != null) for (d in hinted) if (viewportRelative(d)) viewport = true;
		if (viewport) viewported.set(el, true);
		if (sig != null && local) sharer.remember(el, parent, attribute, hintKey, sig, s, reval, results, viewport);
		bucket.push({
			viewport: viewport,
			parent: parent,
			pseudo: pseudo,
			root: isRoot,
			item: item,
			attribute: attribute,
			hints: hintKey,
			rules: [for (r in matched) r.index],
			style: s
		});
		return s;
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
			n = n.parentNode;
		}
		return false;
	}

	function resolve(el:Element, pseudo:Null<String>, parent:Null<CssStyle>, isRoot:Bool, item:Bool, matched:Array<Rule>, attribute:Null<String>,
			hinted:Null<Array<CssDeclared>>):CssStyle {
		var out:Array<CssCandidate> = [];
		for (rule in matched) {
			var spec = rule.zero ? 0 : rule.selector.specificity.toInt();
			var k = 0;
			for (d in rule.declarations) out.push(candidate(d, rule.origin, false, rule.layer, spec, rule.order * 4096 + k++));
		}
		// (presentational hints: author, specificity zero, before the author's rules)
		if (hinted != null) {
			var k = 0;
			for (d in hinted) out.push(candidate(d, Author, false, UNLAYERED, 0, -1000000 + k++));
		}
		if (attribute != null) {
			var k = 0;
			for (d in declarations(attribute)) out.push(candidate(d, Author, true, UNLAYERED, 0, k++));
		}
		return cascaded(out, parent, pseudo, isRoot, item, el);
	}

	override function rootStyle():Null<CssStyle> {
		var r = document.documentElement;
		if (r != null && root == null) root = computed(r);
		return root;
	}

	// ---- building the index

	function key(origin:CssOrigin, name:String):String
		return '${origin.getIndex()} $name';

	function declareLayers(rules:Array<CssSheetRule>, origin:CssOrigin)
		for (r in rules) switch r {
			case Layer(name, inner):
				if (name != null && !layers.exists(key(origin, name))) layers.set(key(origin, name), Lambda.count(layers));
				if (inner != null) declareLayers(inner, origin);
			case Media(m, inner) if (m.matches(media)): declareLayers(inner, origin);
			case Import(sheet, m, layer, _) if (m.matches(media)):
				if (layer != null && !layers.exists(key(origin, layer))) layers.set(key(origin, layer), Lambda.count(layers));
				declareLayers(sheet.rules, origin);
			case _:
		}

	function add(rules:Array<CssSheetRule>, origin:CssOrigin, layer:Null<String>, zero = false) {
		for (r in rules) switch r {
			case Style(selectors, declarations):
				var o = order++, viewport = false, content = false;
				for (d in declarations) if (viewportRelative(d)) viewport = true;
				// (content, or all: what generates a ::before or ::after)
				for (d in declarations) if (d.property == "content" || d.property == "all") content = true;
				for (d in declarations) if (!attrUses && d.values != null && usesAttr(d.values)) attrUses = true;
				for (d in declarations) if (!targets && targeting(d)) targets = true;
				if (viewport) viewportUnits = true;
				var l = layer == null ? UNLAYERED : layers.get(key(origin, layer));
				for (s in selectors) {
					var rule = {
						selector: s,
						declarations: declarations,
						origin: origin,
						layer: l,
						order: o,
						zero: zero,
						index: ruleCount++,
						viewport: viewport
					};
					ruleSelectors.push(s);
					switch s.pseudo {
						case _ if (never(s)):
						case null:
							index.add(s, rule);
							sharer.watch(s);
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
			case Media(m, inner):
				queries.push(m);
				if (m.matches(media)) add(inner, origin, layer, zero) else skip(inner);
			case Layer(name, inner): if (inner != null) add(inner, origin, name, zero);
			case Import(sheet, m, l, _):
				queries.push(m);
				if (m.matches(media)) add(sheet.rules, origin, l ?? layer, zero) else skip(sheet.rules);
			case Page(p):
				p.order = order++;
				pages.push(p);
			case FontFace(f): fontFaces.push(f);
			case CounterStyle(c): counterStyles.push(c);
			case FontPaletteValues(p): fontPaletteValues.push(p);
			case FontFeatureValues(v): fontFeatureValues.push(v);
			case Property(p): if (CssSyntax.registers(p)) registered.set(p.name, p);
			case Keyframes(k): keyframes.set(k.name, k);
		}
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
			case Import(sheet, _, _, _): skip(sheet.rules);
			case Page(_): order++;
			case _:
		}

	static inline var UNLAYERED = 1 << 20;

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
			|| t.indexOf("vmax") >= 0;
	}

	static function viewportUnit(unit:String):Bool {
		var u = unit.toLowerCase();
		if (u.length > 2 && (u.charAt(0) == "s" || u.charAt(0) == "l" || u.charAt(0) == "d")) u = u.substr(1);
		return u == "vw" || u == "vh" || u == "vi" || u == "vb" || u == "vmin" || u == "vmax";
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
			case FootnoteCall: "footnote-call";
			case FootnoteMarker: "footnote-marker";
			case _: null;
		}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	static inline function candidate(d:CssDeclared, origin:CssOrigin, attached:Bool, layer:Int, specificity:Int, order:Int):CssCandidate
		return CssResolver.candidate(d, origin, attached, layer, specificity, order);
}

private typedef Rule = {selector:CssSelector, declarations:Array<CssDeclared>, origin:CssOrigin, layer:Int, order:Int, zero:Bool, index:Int, viewport:Bool}

private typedef Shared = {
	viewport:Bool,
	parent:Null<CssStyle>,
	pseudo:Null<String>,
	root:Bool,
	item:Bool,
	attribute:Null<String>,
	hints:String,
	rules:Array<Int>,
	style:CssStyle
}
