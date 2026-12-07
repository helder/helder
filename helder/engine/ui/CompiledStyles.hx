package helder.engine.ui;

import helder.core.Color;

#if macro
import haxe.macro.Expr;
#else
import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import helder.engine.css.CssComputed.CssComputeContext;
import helder.engine.css.CssResolver.CssCandidate;
import helder.engine.css.CssSheet.CssDeclared;
import helder.engine.css.CssTerm.CssSpecified;
import helder.engine.css.CssSelector.CssPseudoElement;
import helder.engine.css.CssRuleIndex.CssIndexed;
import helder.engine.css.CssCounting;
import helder.engine.css.CssDisplay;
import helder.engine.css.CssMedia;
import helder.engine.css.CssMedia.CssMediaContext;
import helder.engine.css.CssProperties;
import helder.engine.css.CssProperty;
import helder.engine.css.CssResolver;
import helder.engine.css.CssRuleIndex;
import helder.engine.css.CssSelector;
import helder.engine.css.CssSharing;
import helder.engine.css.CssSheet;
import helder.engine.css.CssSheetData;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.CompiledBoxStyle;
import helder.engine.ui.box.ComputedBoxStyle;
import helder.engine.ui.box.DocumentStyles;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.FontMatch;
#end

// A closed world's styles (DocumentStyles): its sheets compiled when the
// program was built (CompiledSheet: HTML's user agent sheet in parts by
// tag, each installed with what makes its tag, the CSS modules, literal
// style attributes), their values computed then where they read nothing
// of the element. When it runs, an element's rules are matched (helder.engine.css's
// CssRuleIndex and CssMatcher, no parser), cascaded per property (CssResolver's
// ranking), what reads the element computed by the kinds its sheets have
// (CompiledValues), and read as a box's style (CompiledBoxStyle,
// ComputedBoxStyle's mapping): once for each distinct set of rules under
// each parent's style, a thousand like rows one style. Restyled by
// helder.engine.css's invalidation sets (CssRestyle).
class CompiledStyles #if !macro implements DocumentStyles #end {
	#if macro
	// a tag's part of HTML's user agent sheet, compiled: installed with what makes the tag
	public static function partOf(tag:String):Expr {
		var p = helder.engine.css.CssUserAgentParts.split().get(tag);
		if (p == null) return macro null;
		var c = CompiledSheet.compile(@:privateAccess new helder.engine.css.CssSheet(UserAgent, null, p.rules));
		// (its @page rules and the like left out: a screen's; every tag's part's fixed boxes popovers' and their
		// backdrops', which hold as the page scrolls only where something else links movers: a program's own fixed or
		// sticky CSS, the open world; its scrollers the same, the document's layer kept as tiles under them only so)
		var kinds = tag == "" ? [for (k in c.kinds) if (k != "movers" && k != "scrollers") k] : c.kinds;
		return macro {
			$b{CompiledValues.links(kinds)};
			helder.engine.ui.CompiledStyles.sheet($v{"ua:" + tag}, $v{c.data}, $v{p.order});
		}
	}
	#end

	public static macro function part(tag:String):Expr
		return partOf(tag);

	#if !macro
	// (every compiled sheet's rules, the program's)
	static var index = new CssRuleIndex<Entry>();
	// (the pseudo-elements' rules apart, by name: an element asked for one no rule styles matches nothing)
	static final pseudos = new Map<String, CssRuleIndex<Entry>>();
	static final selectors:Array<CssSelector> = [];
	static final installed = new Map<String, Bool>();
	static final layers = new Map<String, Int>();
	static final literals = new Map<String, Literal>();
	static var count = 0;
	static var entries = 0;
	// (rules added since an instance last watched their selectors: CssSharing's)
	static var version = 0;
	var watched = 0;

	// (the kinds of values computed when the program runs, each installed where a sheet has one: CompiledValues)
	@:allow(helder.engine.ui, helder.platform) static var lengths = false;
	@:allow(helder.engine.ui, helder.platform) static var computing:Null<(p:CssProperty, t:Array<CssTerm>, ctx:CssComputeContext) -> Array<CssTerm>> = null;
	@:allow(helder.engine.ui, helder.platform) static var mediaMatches:Null<(m:CssMedia, ctx:CssMediaContext) -> Bool> = null;

	// (sheets and literals given before the statics are made, a module's __init__'s: taken in when first needed)
	static var queue:Null<Array<() -> Void>>;

	// a compiled sheet's rules (CompiledSheet's data), once by its key; order: each rule's place (a user agent part's in html.css)
	public static function sheet(key:String, data:String, ?order:Array<Int>)
		(queue ??= []).push(() -> add(key, data, order));

	static function take() {
		var q = queue;
		if (q == null) return;
		queue = null;
		for (f in q) f();
	}

	static function add(key:String, data:String, order:Null<Array<Int>>) {
		if (installed.exists(key)) return;
		installed.set(key, true);
		#if hxmc.dev
		sheets.push({key: key, data: data, order: order});
		helder.engine.css.CssModule.swapped = swap;
		#end
		install(data, order);
	}

	#if hxmc.dev
	// (helder dev: the sheets in the order they came, a CSS module's swapped for its edit)
	static final sheets:Array<{key:String, data:String, order:Null<Array<Int>>}> = [];

	// a CSS module's sheet edited (CssModule.reload): compiled, its rules in
	// its place, every page styled again; what a closed world can't hold
	// needs a build, said so
	static function swap(key:String, sheet:CssSheet):Null<String> {
		take();
		var c = CompiledSheet.compile(sheet);
		if (c.why != null) return '${c.why}: the cascade needs a build';
		for (s in sheets) if (s.key == key) s.data = c.data;
		index = new CssRuleIndex();
		pseudos.clear();
		selectors.resize(0);
		layers.clear();
		count = 0;
		for (s in sheets) install(s.data, s.order);
		version++;
		helder.engine.ui.Page.restyleAll();
		return null;
	}
	#end

	static function install(data:String, order:Null<Array<Int>>) {
		var s = CssSheetData.decodeCompiled(data), k = 0;
		function add(list:Array<CssSheetRule>, layer:Null<String>, media:Array<CssMedia>)
			for (r in list) switch r {
				case Style(sels, declarations):
					var at = order == null ? 1000000 + count : order[k];
					k++;
					count++;
					var rule = new Rule(s.origin, declarations, layerOf(s.origin, layer), at, media.length == 0 ? null : media);
					for (sel in sels) {
						var name = switch sel.pseudo {
							case null: null;
							case Before: "before";
							case After: "after";
							case Marker: "marker";
							case _: continue;
						}
						var idx = name == null ? index : pseudos.get(name);
						if (idx == null) pseudos.set(name, idx = new CssRuleIndex());
						idx.add(sel, new Entry(rule, cast sel.specificity, entries++));
						selectors.push(sel);
					}
					version++;
				case Media(m, inner): add(inner, layer, media.concat([m]));
				case Layer(name, inner):
					var full = name ?? 'anonymous ${count++}';
					var l = layer == null ? full : '$layer.$full';
					layerOf(s.origin, l);
					if (inner != null) add(inner, l, media);
				case _:
			}
		add(s.rules, null, []);
	}

	// (a layer's order by its first appearance; unlayered: last)
	static function layerOf(origin:CssOrigin, name:Null<String>):Int {
		if (name == null) return CssResolver.UNLAYERED;
		var key = origin.getIndex() + name, l = layers.get(key);
		if (l == null) layers.set(key, l = Lambda.count(layers));
		return l;
	}

	// a literal style attribute's declarations (CompiledSheet's data of `*{...}`), by its text
	public static function literal(text:String, data:String)
		(queue ??= []).push(() -> literalNow(text, data));

	static function literalNow(text:String, data:String) {
		if (literals.exists(text)) return;
		var s = CssSheetData.decodeCompiled(data);
		var ds = [for (r in s.rules) switch r {
			case Style(_, d): d;
			case _: continue;
		}];
		declare(text, ds.length == 0 ? [] : ds[0]);
	}

	// a style attribute's declarations made by code, values computed (Computed), by its text
	public static function declare(text:String, declarations:Array<CssDeclared>)
		(queue ??= []).push(() -> if (!literals.exists(text)) literals.set(text, new Literal(Lambda.count(literals), declarations)));

	final made = new ObjectMap<Element, CompiledBoxStyle>();
	// (each parent's children's styles by their rules: a parent's NONE at the root)
	final kept = new ObjectMap<CompiledBoxStyle, Map<String, CompiledBoxStyle>>();
	var media:Null<CssMediaContext>;
	var rootSize = 16.0;
	final matched:Array<CssIndexed<Entry>> = [];
	final sharer = new CssSharing<CompiledBoxStyle>();
	final bloom = new helder.engine.css.CssBloom();

	static final NONE = new CompiledBoxStyle(new IntMap(), null);
	static var based = false;

	public function new(?media:CssMediaContext) {
		this.media = media;
		if (!based) {
			based = true;
			// (what any element matches; a document's own: its root, head and body)
			part("");
			part("html");
			part("head");
			part("body");
		}
	}

	public function style(el:Element):BoxStyle
		return of(el);

	function of(el:Element):CompiledBoxStyle {
		take();
		if (watched != version) {
			watched = version;
			sharer.unwatch();
			sharer.clear();
			for (sel in selectors) sharer.watch(sel);
		}
		var s = made.get(el);
		if (s != null) return s;
		var p = el.parentElement;
		s = compute(el, null, p == null ? null : of(p));
		if (p == null) rootSize = s.fontSize();
		made.set(el, s);
		return s;
	}

	static function pseudoOf(which:Null<String>):Null<CssPseudoElement>
		return switch which {
			case null: null;
			case "before": Before;
			case "after": After;
			case "marker": Marker;
			case _: Backdrop;
		}

	function under(list:Array<CssMedia>):Bool {
		var m = mediaMatches;
		if (m == null || media == null) return true;
		for (q in list) if (!m(q, media)) return false;
		return true;
	}

	// (el's style, or a pseudo-element's: a sibling's or cousin's taken
	// before matching (CssSharing), else its rules matched, its style the one
	// made before for them under this parent)
	function compute(el:Element, pseudo:Null<String>, parent:Null<CompiledBoxStyle>):CompiledBoxStyle {
		var root = el.parentElement == null && pseudo == null;
		var attribute = pseudo == null ? el.getAttribute("style") : null;
		var sig = pseudo == null && !root ? sharer.signature(el) : null;
		if (sig != null) {
			var c = sharer.share(el, parent, attribute, "", sig);
			if (c != null) return c.style;
		}
		matched.resize(0);
		var idx = pseudo == null ? index : pseudos.get(pseudo);
		if (pseudo == null) bloom.moveTo(el);
		if (idx != null) idx.matching(el, matched, pseudo == null ? bloom : null, null, sharer.hasCache);
		var reval = idx == null ? [] : idx.revalidate.copy(), results = idx == null ? [] : idx.revalidated.copy();
		var want = pseudoOf(pseudo);
		var key = new StringBuf();
		if (root) key.add("r");
		if (pseudo != null) key.add(pseudo);
		var mine:Array<CssIndexed<Entry>> = [];
		for (e in matched) {
			if (e.selector.pseudo != want) continue;
			var m = e.value.rule.media;
			if (m != null && !under(m)) continue;
			mine.push(e);
			key.addChar(",".code);
			key.add(e.value.id);
		}
		var lit = attribute == null ? null : literals.get(attribute);
		if (lit != null) {
			key.addChar("|".code);
			key.add(lit.id);
		}
		var byRules = kept.get(parent ?? NONE);
		if (byRules == null) kept.set(parent ?? NONE, byRules = new Map());
		var k = key.toString(), s = byRules.get(k);
		if (s == null) byRules.set(k, s = make(mine, lit, parent, root, pseudo));
		if (sig != null && reval.length <= CssSharing.REVALIDATE) sharer.remember(el, parent, attribute, "", sig, s, reval, results, false);
		return s;
	}

	// (a style of these rules: cascaded per property, computed, display blockified, overflow paired)
	function make(mine:Array<CssIndexed<Entry>>, lit:Null<Literal>, parent:Null<CompiledBoxStyle>, root:Bool, pseudo:Null<String>):CompiledBoxStyle {
		var out:Array<CssCandidate> = [], n = 0;
		for (e in mine) {
			var r = e.value.rule;
			for (d in r.declarations) out.push(CssResolver.candidate(d, r.origin, false, r.layer, e.value.specificity, r.order * 4096 + n++));
		}
		if (lit != null) for (d in lit.declarations) out.push(CssResolver.candidate(d, Author, true, CssResolver.UNLAYERED, 0, n++));
		CssResolver.rank(out);
		var own = new IntMap<Array<CssTerm>>(), s = new CompiledBoxStyle(own, parent);
		var parentOf:Null<CssProperty->Array<CssTerm>> = parent == null ? null : parent.get;
		// (each property's winner, revert and revert-layer to the origin below)
		var won = new IntMap<CssSpecified>(), below = new IntMap<Int>();
		function take(c:CssCandidate, id:Int) {
			if (won.exists(id)) return;
			var o = c.rank <= 2 ? c.rank : 5 - c.rank;
			if (below.exists(id) && o >= below.get(id)) return;
			switch c.d.value {
				case Wide("revert" | "revert-layer"): below.set(id, o);
				case v: won.set(id, v);
			}
		}
		for (c in out) if (c.d.id == (Direction : Int)) take(c, c.d.id);
		var dir = won.exists(Direction) ? resolve(Direction, won.get(Direction), s, parent, parentOf) : parent == null ? [] : parent.get(Direction);
		var rtl = dir.length == 1 && dir[0].match(Keyword("rtl"));
		for (c in out) if (c.d.id >= 0 && c.d.id != (Direction : Int)) take(c, CssProperties.physical(cast c.d.id, rtl));
		// (font-size first, line-height next: what the rest's em and lh read)
		for (p in [FontSize, LineHeight]) if (won.exists(p)) own.set(p, resolve(p, won.get(p), s, parent, parentOf));
		for (id => v in won) if (!own.exists(id)) own.set(id, resolve(cast id, v, s, parent, parentOf));
		// (float under an absolute position: none; display blockified, CSS 2.1 §9.7, Display 3 §2.7)
		var position = s.keyword("position"), positioned = position == "absolute" || position == "fixed";
		if (positioned && s.keyword("float") != "none") own.set(CssProperty.Float, [Keyword("none")]);
		if (pseudo != "marker") {
			var inner = parent == null ? null : @:privateAccess CssDisplay.of(parent.get(Display)).inner;
			if (root || positioned || s.keyword("float") != "none" || inner == Flex || inner == Grid || inner == GridLanes) {
				var d = s.get(Display), b = CssResolver.blockOf(d, root);
				if (b != null) {
					own.set(Display, b);
					s.original = d;
				}
			}
		}
		var x = s.get(OverflowX), y = s.get(OverflowY);
		var px = CssResolver.paired(x, y), py = CssResolver.paired(y, x);
		if (px != null) own.set(OverflowX, px);
		if (py != null) own.set(OverflowY, py);
		if ((pseudo == "before" || pseudo == "after") && s.keyword("content") == "normal") own.set(Content, [Keyword("none")]);
		return s;
	}

	// (a winner's computed terms)
	function resolve(p:CssProperty, v:CssSpecified, s:CompiledBoxStyle, parent:Null<CompiledBoxStyle>, parentOf:Null<CssProperty->Array<CssTerm>>):Array<CssTerm>
		return switch v {
			case Computed(t): t;
			case Terms(t): CssResolver.fromParent(p, t, parentOf) ?? computed(p, t, s, parent);
			case Wide("initial"): CompiledBoxStyle.initial(p);
			case Wide("inherit"): parent == null ? CompiledBoxStyle.initial(p) : parent.get(p);
			case _: parent != null && CssProperties.inherits(p) ? parent.get(p) : CompiledBoxStyle.initial(p);
		}

	// (a value that reads the element, computed by its kind: CompiledValues')
	function computed(p:CssProperty, t:Array<CssTerm>, s:CompiledBoxStyle, parent:Null<CompiledBoxStyle>):Array<CssTerm> {
		var parentSize = parent == null ? 16 : parent.fontSize();
		var ctx:CssComputeContext = {
			fontSize: p == FontSize ? parentSize : s.fontSize(),
			parentFontSize: parentSize,
			rootFontSize: parent == null ? (p == FontSize ? 16 : s.fontSize()) : rootSize,
			lineHeight: p == FontSize || p == LineHeight ? (parent == null ? null : parent.lineHeight()) : s.lineHeight(),
			viewport: media == null ? {width: 800, height: 600} : {width: media.width, height: media.height}
		};
		var c = computing;
		if (c != null) return c(p, t, ctx);
		return lengths ? CompiledValues.lengths(t, ctx) : t;
	}

	public function pseudo(el:Element, which:String):Null<BoxStyle> {
		if (which != "marker" && which != "before" && which != "after") return null;
		// (no rule for it: no ::before or ::after)
		if (which != "marker" && !pseudos.exists(which)) return null;
		var own = of(el);
		// (a list item's marker: none where its type and image are none, as the cascade's counters make none)
		if (which == "marker" && (!own.listItem || own.keyword("list-style-type") == "none" && own.keyword("list-style-image") == "none")) return null;
		var s = compute(el, which, own);
		return which != "marker" && s.keyword("content") == "none" ? null : s;
	}

	public function word(s:BoxStyle, name:String):String
		return (cast s : ComputedBoxStyle).keyword(name);

	public function keyword(el:Element, property:CssProperty):Null<String> {
		var k = of(el).keyword(CssProperties.name(property));
		return k == "" ? null : k;
	}

	public function generated(el:Element, which:String):String {
		var s = pseudo(el, which);
		if (s == null) return "";
		var out = new StringBuf();
		for (t in (cast s : CompiledBoxStyle).get(Content)) switch t {
			case Str(v): out.add(v);
			case Func("attr", [Ident(n)]) | Func("attr", [Keyword(n)]): out.add(el.getAttribute(n) ?? "");
			case _:
		}
		return out.toString();
	}

	// (the page's: a closed world's lists, ListCounters, which read no styles)
	public function counting(make:Null<CssStyles->CssCounting>):CssCounting
		return make == null ? new helder.engine.css.CssNoCounters() : make(null);

	public function crossReferences():Bool
		return false;

	public function counted(el:Element, limit:Int):Bool
		return false;

	public function running(el:Element):Null<String>
		return null;

	public function svg(el:Element):Null<helder.engine.ui.svg.Svg>
		return null;

	public function prepare(fonts:FontMatch, theme:Null<Map<String, Array<helder.core.css.CssValue>>>, font:Null<(url:String) -> Null<haxe.io.Bytes>>) {}

	// (whether its rules' media queries hold in another context alike)
	public function holds(next:CssMediaContext):Bool {
		var m = mediaMatches;
		if (m == null || media == null) return true;
		for (q in queries()) if (m(q, media) != m(q, next)) return false;
		return true;
	}

	// (every media query its rules are under)
	static function queries():Array<CssMedia> {
		var out = [];
		for (e in Entry.every) if (e.rule.media != null) for (q in e.rule.media) if (!out.contains(q)) out.push(q);
		return out;
	}

	public function updateSheets(?later:Element->Bool):Null<Array<Element>>
		return null;

	public function resize(next:CssMediaContext, ?later:Element->Bool):Null<Array<Element>> {
		var same = holds(next);
		media = next;
		if (same) return [];
		kept.clear();
		sharer.clear();
		var out = [for (el in made.keys()) el];
		made.clear();
		return out;
	}

	public function retheme(tokens:Null<Map<String, Array<helder.core.css.CssValue>>>):Array<Element>
		return [];

	public function rematch(el:Element):Array<Element>
		return [el];

	public function settle() {}

	public function measure(size:Element->Null<Array<Float>>):Bool
		return false;

	public function requery():Array<Element>
		return [];

	public function cached(el:Element):Null<BoxStyle>
		return made.get(el);

	public function forget(els:Array<Element>) {
		for (el in els) made.remove(el);
		sharer.forget(els);
		sharer.hasCache.clear();
	}

	public function drop(el:Element) {
		made.remove(el);
		sharer.clear();
	}

	// (whether its children may style differently: what they inherit, or its
	// display, which blockifies flex and grid items; under the same parent
	// only what either sets)
	public function passesDown(old:BoxStyle, now:BoxStyle):Bool {
		if (old == now) return false;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		if (@:privateAccess a.parent != @:privateAccess b.parent) return true;
		function differs(k:Int):Bool
			return (k == (Display : Int) || CssProperties.inherits(cast k)) && !alike(a.get(cast k), b.get(cast k));
		for (k in @:privateAccess a.own.keys()) if (differs(k)) return true;
		for (k in @:privateAccess b.own.keys()) if (differs(k)) return true;
		return false;
	}

	public function level(old:BoxStyle, now:BoxStyle):Int {
		if (old == now) return DocumentView.NOTHING;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		var most:Int = cast helder.engine.css.CssProperties.CssImpact.None, tree = false, reach = false;
		function compare(p:CssProperty) {
			var x = a.get(p), y = b.get(p);
			if (x == y || alike(x, y)) return;
			var i:Int = cast CssProperties.impact(p);
			if (i < most) most = i;
			if (STRUCTURAL.contains(p)) tree = true;
			// (a clip-path or a mask where there was none, or none now: its layer in the order)
			if (REACH.contains(p) || (p == ClipPath || p == MaskImage) && (x[0].match(Keyword("none")) || y[0].match(Keyword("none")))) reach = true;
		}
		// (under the same parent only what either sets differs: a state's, a class's change)
		if (@:privateAccess a.parent == @:privateAccess b.parent) {
			for (k in @:privateAccess a.own.keys()) compare(cast k);
			for (k in @:privateAccess b.own.keys()) if (!@:privateAccess a.own.exists(k)) compare(cast k);
		} else for (k in 0...CssProperties.COUNT) compare(cast k);
		if (most == (cast helder.engine.css.CssProperties.CssImpact.None : Int)) return DocumentView.NOTHING;
		if (most <= (cast helder.engine.css.CssProperties.CssImpact.Text : Int)) return tree ? DocumentView.TREE : DocumentView.LAYOUT;
		if (most == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int)) return DocumentView.ORDER;
		return reach ? DocumentView.ORDER : DocumentView.PAINT;
	}

	public function compositeOnly(old:BoxStyle, now:BoxStyle):Bool {
		if (old == now) return false;
		var a:CompiledBoxStyle = cast old, b:CompiledBoxStyle = cast now;
		var most:Int = cast helder.engine.css.CssProperties.CssImpact.None;
		function compare(p:CssProperty) {
			var x = a.get(p), y = b.get(p);
			if (x == y || alike(x, y)) return;
			var i:Int = cast CssProperties.impact(p);
			if (i < most) most = i;
		}
		for (k in @:privateAccess a.own.keys()) compare(cast k);
		for (k in @:privateAccess b.own.keys()) if (!@:privateAccess a.own.exists(k)) compare(cast k);
		return most == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int);
	}

	// (alike terms; another kind of term, or a colour from another, unlike: styled again)
	static function alike(a:Array<CssTerm>, b:Array<CssTerm>):Bool {
		if (a.length != b.length) return false;
		for (k in 0...a.length) if (!term(a[k], b[k])) return false;
		return true;
	}

	static function term(x:CssTerm, y:CssTerm):Bool
		return switch [x, y] {
			case [Keyword(a), Keyword(b)] | [Ident(a), Ident(b)] | [Str(a), Str(b)] | [Raw(a), Raw(b)]: a == b;
			case [Number(a, i), Number(b, j)]: a == b && i == j;
			case [Percentage(a), Percentage(b)]: a == b;
			case [Dimension(a, u), Dimension(b, v)]: a == b && u == v;
			case [Delim(a), Delim(b)]: a == b;
			case [Color(a), Color(b)]: a.keyword == b.keyword && a.space == b.space && a.alpha == b.alpha && a.c.join(",") == b.c.join(",") && a.parts == null
				&& b.parts == null && a.from == null && b.from == null && a.mix == null && b.mix == null;
			case [Func(n, a), Func(m, b)] | [Part(n, a), Part(m, b)]: n == m && alike(a, b);
			case _: false;
		}

	// (a change of these remakes boxes: their kind, generated content, counters; these reach past the box)
	static final STRUCTURAL:Array<CssProperty> = [Display, CssProperty.Float, Position, Content, ListStyleType, ListStyleImage, ListStylePosition, CounterReset,
		CounterIncrement, CounterSet, Quotes, StringSet];
	static final REACH:Array<CssProperty> = [OutlineStyle, OutlineWidth, OutlineOffset, BoxShadow];

	public function same(box:BoxStyle, old:BoxStyle):Bool
		return box == old || box.anonymous && (cast box : CompiledBoxStyle).sameAs(cast old);

	public function restyled(box:BoxStyle, now:BoxStyle):BoxStyle
		return box.anonymous ? (cast box : CompiledBoxStyle).restyled(cast now) : now;

	public function tracker(document:Document):DocumentRestyle {
		take();
		return new CompiledRestyle(document, helder.engine.css.CssInvalidation.of(selectors));
	}

	// (its selectors compiled: the same at any size)
	public function rules():Int
		return 0;
	#end
}

#if !macro
// (a compiled style rule: its origin, declarations, layer, order, media queries)
private class Rule {
	public final origin:CssOrigin;
	public final declarations:Array<CssDeclared>;
	public final layer:Int;
	public final order:Int;
	public final media:Null<Array<CssMedia>>;

	public function new(origin, declarations, layer, order, media) {
		this.origin = origin;
		this.declarations = declarations;
		this.layer = layer;
		this.order = order;
		this.media = media;
	}
}

// (a rule under one of its selectors: that selector's specificity)
private class Entry {
	public static final every:Array<Entry> = [];
	public final rule:Rule;
	public final specificity:Int;
	public final id:Int;

	public function new(rule, specificity, id) {
		this.rule = rule;
		this.specificity = specificity;
		this.id = id;
		every.push(this);
	}
}

private class Literal {
	public final id:Int;
	public final declarations:Array<CssDeclared>;

	public function new(id, declarations) {
		this.id = id;
		this.declarations = declarations;
	}
}

private class CompiledRestyle extends helder.engine.css.CssRestyle implements DocumentRestyle {}
#end
