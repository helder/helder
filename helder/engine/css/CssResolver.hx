package helder.engine.css;

import helder.core.Color;
import helder.core.css.Css;
import helder.core.css.CssColors.CssColorValue;
import helder.core.css.CssFontMetrics;
import helder.core.css.CssToken;
import helder.core.css.CssValue;

import haxe.ds.IntMap;
import helder.core.css.CssColors;
import helder.engine.css.CssComputed;
import helder.engine.css.CssProperty;
import helder.engine.css.CssSheet;
import helder.engine.css.CssTerm;

// A declaration in an element's cascade: what it sets, and where it
// stands (Cascade 5 §6): rank (origin and importance: UA, user, author
// normal, then author, user, UA important), context (encapsulation
// context depth: outer wins normal, inner wins !important), attached
// (a style attribute's), layer (its order, reversed for important ones),
// specificity, order (the rule's, then the declaration's).
@:structInit
class CssCandidate {
	public var d:CssDeclared;
	public var rank:Int;
	public var context:Int;
	public var attached:Bool;
	public var layer:Int;
	public var specificity:Int;
	public var order:Int;
	// (how far up its @scope's root is: none's the farthest)
	public var proximity:Int;
}

// One element's computed values worked out from its cascade (Cascade 5
// §4), as terms, each when first asked: a CSS-wide keyword resolved
// (revert to the origin below, revert-layer to the layer below), var()
// substituted (Variables 1: a cycle and a missing name without a fallback
// make the value invalid at computed-value time, as unset), then computed
// as CssComputed does, with the element's font size and colour; unset
// properties inherit (the parent style's) or take their initial value.
// CssStyles makes one when no style made before fits, and keeps what it
// works out in the element's groups.
@:hxmc.memo
class CssResolver {
	// A declaration as a candidate in its element's cascade: its origin and
	// importance's rank (important: author, user, UA), encapsulation context
	// depth (outer beats inner for normal; inner beats outer for !important),
	// and its layer (reversed for important ones; unlayered: UNLAYERED, last).
	public static function candidate(d:CssDeclared, origin:CssOrigin, attached:Bool, layer:Int, specificity:Int, order:Int,
			context = 0, proximity = FAR):CssCandidate {
		var o = switch origin {
			case UserAgent: 0;
			case User: 1;
			case Author: 2;
		}
		var ctx = origin == Author ? (d.important ? context : -context) : 0;
		return {
			d: d,
			rank: d.important ? 5 - o : o,
			context: ctx,
			attached: attached,
			layer: d.important ? -layer : layer,
			specificity: specificity,
			order: order,
			proximity: proximity
		};
	}

	public static inline var UNLAYERED = 1 << 20;
	// (a keyframe's declarations' rank, over every origin's: an important declaration's property isn't animated at all)
	public static inline var KEYFRAME = 6;
	public static inline var FAR = 1 << 20;

	// candidates best first: rank, then context, attached, layer, specificity, proximity, order
	public static function rank(out:Array<CssCandidate>) {
		if (out.length > FEW) {
			out.sort(compare);
			return;
		}
		// (as they come, the later first: mostly in order)
		out.reverse();
		for (i in 1...out.length) {
			var c = out[i], j = i;
			while (j > 0 && compare(out[j - 1], c) > 0) {
				out[j] = out[j - 1];
				j--;
			}
			out[j] = c;
		}
	}

	static inline var FEW = 32;

	// (each property's best alone, where none reverts or may to one under it: an element many rules match of a
	// property or two)
	@:allow(helder.engine.css) static function prune(out:Array<CssCandidate>) {
		for (c in out) if (c.d.id < 0 || !settled(c.d.value)) return;
		var best = bests ??= new haxe.ds.Vector<Int>(CssProperties.COUNT, 0), n = 0;
		for (i in 0...out.length) {
			var c = out[i], at = best[c.d.id];
			if (at == 0) {
				out[n++] = c;
				best[c.d.id] = n;
			} else if (compare(c, out[at - 1]) < 0) out[at - 1] = c;
		}
		out.resize(n);
		for (c in out) best[c.d.id] = 0;
	}

	static var bests:Null<haxe.ds.Vector<Int>> = null;

	static function settled(v:CssSpecified):Bool
		return switch v {
			case Terms(_) | Computed(_): true;
			case Wide(k): k == "inherit" || k == "initial" || k == "unset";
			case Unresolved(_): false;
		}

	static function compare(a:CssCandidate, b:CssCandidate):Int {
		if (a.rank != b.rank) return b.rank - a.rank;
		if (a.context != b.context) return b.context - a.context;
		if (a.attached != b.attached) return a.attached ? -1 : 1;
		if (a.layer != b.layer) return b.layer - a.layer;
		if (a.specificity != b.specificity) return b.specificity > a.specificity ? 1 : -1;
		if (a.proximity != b.proximity) return a.proximity - b.proximity;
		return b.order - a.order;
	}

	final styles:CssComputing;
	final parent:Null<CssStyle>;
	final pseudo:Null<String>;
	// (the element whose style it is: attr()'s, CssStyles sets it)
	@:allow(helder.engine.css.CssComputing) var element:Null<helder.engine.dom.Element> = null;
	// (container units' sizes, looked up once: CssComputing.containerBox)
	var box:Null<{width:Float, height:Float}> = null;
	var boxed = false;
	// (attr()'s substitution, Values 5 §7.7, from its arguments and the element, null where nothing substitutes:
	// CssValues installs it where it reads an attr(), so that otherwise none of it is linked)
	@:allow(helder.engine.css) @:allow(helder.core.css) static var attrs:Null<(args:Array<CssValue>, el:Null<helder.engine.dom.Element>, fallback:Array<CssValue>->Null<Array<CssValue>>) -> Null<Array<CssValue>>> = null;
	final root:Bool;
	// (a flex or grid container's child, its parent box past display: contents: CssStyles knows)
	final item:Bool;
	// (by physical property: logical ones mapped once direction is known)
	public final cascaded = new IntMap<Array<CssCandidate>>();
	public final customCandidates = new Map<String, Array<CssCandidate>>();
	final cache = new IntMap<Array<CssTerm>>();
	final customs = new Map<String, Null<Array<CssValue>>>();
	// (outermost first)
	final resolving:Array<String> = [];
	final cyclic = new Map<String, Bool>();
	var pairing = false;

	public function new(styles:CssComputing, parent:Null<CssStyle>, pseudo:Null<String>, root:Bool, item:Bool) {
		this.styles = styles;
		this.parent = parent;
		this.pseudo = pseudo;
		this.root = root;
		this.item = item;
	}

	// The property's computed value.
	public function get(p:CssProperty):Array<CssTerm> {
		var v = cache.get(p);
		if (v == null) cache.set(p, v = adjust(p, value(p, 0)));
		return v;
	}

	// (every value worked out but direction's, before the rest of the cascade is in)
	public function forget() {
		var d = cache.get(Direction);
		cache.clear();
		if (d != null) cache.set(Direction, d);
	}

	public inline function declares(p:CssProperty):Bool
		return cascaded.exists(p);

	// (computed values that read other properties: float position's,
	// display the box's place, CSS 2.1 §9.7, Display 3 §2.7; content the
	// pseudo-element's. A border's width under a none style is its own:
	// Borders 4 zeroes the used one, not the computed one)
	function adjust(p:CssProperty, v:Array<CssTerm>):Array<CssTerm> {
		return switch p {
			case Float: positioned() ? NONE : v;
			case Display: blockify(v);
			// (normal on ::before and ::after is none, Content 3 §1, and on a page's margin boxes, Paged Media 3 §4.2)
			case Content if (pseudo == "before" || pseudo == "after" || pseudo != null && pseudo.charAt(0) == "@" && pseudo != "@page"): v.length == 1 && v[0].match(Keyword("normal")) ? NONE : v;
			case _: v;
		}
	}

	static final NONE = [Keyword("none")];

	public function positioned():Bool {
		var p = keyword(Position);
		return p == "absolute" || p == "fixed";
	}

	// (a value that is one keyword: it; else null)
	public function keyword(p:CssProperty):Null<String>
		return switch get(p) {
			case [Keyword(k)]: k;
			case _: null;
		}

	// (display before blockification, or -webkit-line-clamp, when blockify changed it)
	public var unblockified(default, null):Null<Array<CssTerm>>;

	// (Overflow 4 §4.1.1: a vertical -webkit-box whose lines -webkit-line-clamp cuts is a block container)
	public static function clamped(v:Array<CssTerm>, goesOn:Null<String>, orient:Null<String>):Null<Array<CssTerm>>
		return goesOn != "-webkit-legacy" || orient != "vertical" && orient != "block-axis" ? null : switch v {
			case [Keyword("-webkit-box")]: [Keyword("flow-root")];
			case [Keyword("-webkit-inline-box")]: [Keyword("inline-block")];
			case _: null;
		}

	function blockify(v:Array<CssTerm>):Array<CssTerm> {
		unblockified = null;
		if (pseudo == "marker" || pseudo == "before::marker" || pseudo == "after::marker") return v;
		var to = legacyBox(v) ? clamped(v, keyword(Continue), keyword(WebkitBoxOrient)) : null;
		if (root || positioned() || keyword(Float) != "none" || item) to = blockOf(to ?? v, root) ?? to;
		if (to == null) return v;
		unblockified = v;
		return to;
	}

	public static function legacyBox(v:Array<CssTerm>):Bool
		return v.length == 1 && v[0].match(Keyword("-webkit-box" | "-webkit-inline-box"));

	// A display blockified (Display 3 §2.7): a flex or grid item's, an
	// absolutely positioned or floated box's, the root's; null where it is
	// block-level already.
	public static function blockOf(v:Array<CssTerm>, root:Bool):Null<Array<CssTerm>> {
		// (its keywords: display has nothing else)
		var text = [for (x in v) switch x {
			case Keyword(k) | Ident(k): k;
			case _: "?";
		}].join(" ");
		var to = root && text == "contents" ? "block" : BLOCKIFIED.get(text);
		return to == null ? null : [for (w in to.split(" ")) Keyword(w)];
	}

	// (inline-level displays as block-level, layout-internal ones as block;
	// inline-block as block, as CSS 2.1's table and browsers have it)
	static final BLOCKIFIED = [
		"inline" => "block", "inline-block" => "block", "inline-table" => "table", "inline-flex" => "flex", "-webkit-inline-box" => "-webkit-box", "inline-grid" => "grid",
		"inline-grid-lanes" => "grid-lanes", "inline grid-lanes" => "grid-lanes", "inline list-item" => "list-item",
		"inline flow-root list-item" => "flow-root list-item", "ruby" => "block ruby", "run-in" => "block", "run-in flow-root" => "flow-root",
		"run-in flex" => "flex", "run-in grid" => "grid", "run-in table" => "table", "run-in ruby" => "block ruby", "run-in list-item" => "list-item",
		"run-in flow-root list-item" => "flow-root list-item", "table-row-group" => "block", "table-header-group" => "block",
		"table-footer-group" => "block", "table-row" => "block", "table-cell" => "block", "table-column-group" => "block",
		"table-column" => "block", "table-caption" => "block", "ruby-base" => "block", "ruby-text" => "block",
		"ruby-base-container" => "block", "ruby-text-container" => "block"
	];

	// The line height in px (lh's); normal's the first available font's, null without fonts.
	// (the parent's while it is worked out: a registered custom property it reads is computed with it)
	function lineHeight():Null<Float> {
		if (lining) return parent?.lineHeight();
		lining = true;
		var v = get(LineHeight);
		lining = false;
		return switch v {
			case [Dimension(v, "px")]: v;
			case [Number(n, _)]: n * fontSize();
			case _: fontMetrics()?.lineHeight;
		}
	}

	var lining = false;
	var sizing = false;

	function fontSize():Float {
		if (sizing) return parent == null ? 16 : parent.fontSize();
		sizing = true;
		var v = get(FontSize);
		sizing = false;
		return switch v {
			case [Dimension(v, "px")]: v;
			case _: 16;
		}
	}

	var metrics:Null<CssFontMetrics> = null;
	var measuring = false;

	// (the element's first available font's metrics, from its font properties;
	// none while they are worked out: their initial values are computed too)
	function fontMetrics():Null<CssFontMetrics> {
		if (metrics != null || measuring) return metrics;
		measuring = true;
		metrics = try styles.fontMetrics(get, fontSize()) catch (e:haxe.Exception) {
			measuring = false;
			throw e;
		}
		measuring = false;
		return metrics;
	}

	// ---- the cascade's value

	function value(p:CssProperty, from:Int):Array<CssTerm> {
		var cands = cascaded.get(p);
		if (cands == null || from >= cands.length) return defaulted(p);
		var c = cands[from];
		return wide(p, c.d.value, cands, from) ?? switch c.d.value {
			case Unresolved(_):
				var v = substitute(c.d.values ?? []);
				// (invalid at computed-value time: as unset)
				if (v == null || attrs != null && tainted(v, true)) return defaulted(p);
				// (a logical longhand's value read as it was declared)
				if (rereader != null) v = CssScheme.values(v, dark);
				var spec = rereader == null ? null : rereader(c.d.property, c.d.shorthand, v);
				switch spec {
					case null: defaulted(p);
					// (a CSS-wide keyword substituted is that keyword where the declaration stands)
					case Wide(_): wide(p, spec, cands, from) ?? defaulted(p);
					case Terms(t) | Computed(t): compute(p, t);
					case Unresolved(_): defaulted(p);
				}
			case Terms(t): compute(p, t);
			case Computed(t): p == OverflowX || p == OverflowY ? special(p, t) ?? t : t;
			case Wide(_): defaulted(p);
		}
	}

	// (a CSS-wide keyword's value; null for another value)
	function wide(p:CssProperty, v:CssSpecified, cands:Array<CssCandidate>, from:Int):Null<Array<CssTerm>> {
		var c = cands[from];
		return switch v {
			case Wide("initial"): initial(p);
			case Wide("inherit"): inherit(p);
			case Wide("unset"): defaulted(p);
			case Wide(k):
				var next = reverted(cands, from, k);
				next < 0 ? defaulted(p) : value(p, next);
			case _: null;
		}
	}

	// (the candidate a revert, revert-layer or revert-rule at from rolls back to; -1: none, as unset)
	static function reverted(cands:Array<CssCandidate>, from:Int, keyword:String):Int {
		var c = cands[from];
		// (a layer rolled back to from an !important revert-rule of another: that one wins again, a cycle)
		if (keyword == "revert-layer") for (k in 0...from) {
			var x = cands[k];
			if (x.rank != c.rank && x.layer != -c.layer && rolls(x)) return -1;
		}
		for (k in from + 1...cands.length) {
			var x = cands[k];
			if (switch keyword {
				case "revert": origin(x.rank) != origin(c.rank == KEYFRAME ? 2 : c.rank);
				case "revert-layer": x.rank != c.rank || x.context != c.context || x.layer != c.layer;
				// (a rule's declarations are numbered together)
				case _: x.attached != c.attached || x.order >> 12 != c.order >> 12;
			}) return k;
		}
		return -1;
	}

	static function rolls(c:CssCandidate):Bool
		return c.d.value.match(Wide("revert-rule")) || c.d.id < 0 && c.d.values != null && word(c.d.values) == "revert-rule";

	// (a value that is one CSS-wide keyword: it)
	@:allow(helder.engine.css) static function word(values:Array<CssValue>):Null<String> {
		var one:Null<String> = null;
		for (v in values) switch v {
			case Token(_.kind => Whitespace):
			case Token(_.kind => Ident(w)) if (one == null):
				one = Css.lower(w);
				if (!CssKeyword.wide(one)) return null;
			case _: return null;
		}
		return one;
	}

	// (0 UA, 1 user, 2 author, whatever the importance)
	static function origin(rank:Int):Int
		return rank <= 2 ? rank : 5 - rank;

	// (a value with var() read again by its grammar once substituted:
	// installed where such values can be, CssCascade.styles and a compiled
	// sheet that has one (CssTheme, CssModule), so that a program whose
	// sheets have none links no grammar matcher)
	static var rereader:Null<(property:String, shorthand:Null<String>, values:Array<CssValue>) -> Null<CssSpecified>> = null;

	public static function rereads() {
		rereader = (p, shorthand, v) -> shorthand != null ? fromShorthand(shorthand, p, v) : read(p, v);
		CssValues.reading = CssValues.read;
	}

	// (a substituted value read once for every element that has it)
	static function read(p:String, v:Array<CssValue>):Null<CssSpecified> {
		var key = p + ":" + Css.serialize(v);
		if (READS.exists(key)) return READS.get(key);
		var s = CssValues.read(p, v);
		READS.set(key, s);
		return s;
	}

	static final READS = new Map<String, Null<CssSpecified>>();

	static function fromShorthand(shorthand:String, p:String, v:Array<CssValue>):Null<CssSpecified> {
		var s = read(shorthand, v);
		return switch s {
			case Terms(t):
				var parts = CssShorthands.expand(shorthand, t);
				parts == null || !parts.exists(p) ? null : Terms(parts[p]);
			case Wide(_): s;
			case _: null;
		}
	}

	function defaulted(p:CssProperty):Array<CssTerm>
		return CssProperties.inherits(p) ? inherit(p) : initial(p);

	function inherit(p:CssProperty):Array<CssTerm> {
		if (parent == null) return initial(p);
		var t = parent.terms(p);
		// (an element's content other than an image replaces nothing, Chromium's: a ::before or ::after inherits normal)
		if (p == Content && (pseudo == "before" || pseudo == "after") && !Lambda.exists(t, x -> x.match(Url(_, _) | Func("image-set" | "linear-gradient"
			| "radial-gradient" | "conic-gradient", _)))) return [Keyword("normal")];
		return t;
	}

	function initial(p:CssProperty):Array<CssTerm> {
		var t = styles.initialTerms(p);
		if (t == null) return [];
		// (the text's, a dark page's: CanvasText)
		if (p == Color && parent == null && dark()) return [Color({space: "rgb", c: [255, 255, 255], alpha: 1})];
		return special(p, t) ?? #if macro null #else CssInitial.computed(CssProperties.name(p)) #end ?? compute(p, t);
	}

	// (the element's used colour scheme: the styles made again where the user's preference, read for it, changes)
	function dark():Bool {
		var t = get(ColorScheme);
		if (t.length > 1) styles.schemed = true;
		return CssScheme.dark(t, styles.media.scheme == "dark");
	}

	function compute(p:CssProperty, t:Array<CssTerm>):Array<CssTerm> {
		if (CssScheme.reads(t)) t = CssScheme.terms(t, dark());
		var s = special(p, t);
		if (s != null) return s;
		var c = computing;
		return c == null ? t : c(this, p, t);
	}

	// (a value's computing, CssComputed's: installed where a value can need
	// it when the program runs (CssStyles; a closed world's, by the kinds
	// its values have), so that a world whose values were computed when it
	// was built links none of it)
	static var computing:Null<(r:CssResolver, p:CssProperty, t:Array<CssTerm>) -> Array<CssTerm>> = null;
	@:noCompletion public static var computeDefault:Null<(name:String, t:Array<CssTerm>) -> Array<CssTerm>> = null;

	public static function computes() {
		computing = (r, p, t) -> r.computed(p, t);
		computeDefault = (name, t) -> CssComputed.terms(name, CssCanonical.terms(name, t), CssValues.DEFAULT);
		registers = (r, rule, v) -> CssSyntax.computed(rule, CssScheme.values(v, r.dark), r.context(Width));
	}

	// (a registered custom property's value of its syntax, computed (CssSyntax's), with the rest)
	static var registers:Null<(r:CssResolver, rule:CssSyntax.CssPropertyRule, v:Array<CssValue>) -> Null<Array<CssValue>>> = null;

	function registeredValue(rule:CssSyntax.CssPropertyRule, v:Array<CssValue>):Null<Array<CssValue>> {
		var c = registers;
		return c == null ? v : c(this, rule, v);
	}

	// (computed values that read the parent's or another property's: null for the rest)
	function special(p:CssProperty, t:Array<CssTerm>):Null<Array<CssTerm>> {
		// (normal at the root: the page's own, its <meta name=color-scheme>'s, HTML §4.2.5.1)
		if (p == ColorScheme && parent == null && t.length == 1 && t[0].match(Keyword("normal"))) return styles.pageScheme();
		// (visible beside a scrolling axis computes to auto, Overflow 3 §3; browsers keep clip)
		if ((p == OverflowX || p == OverflowY) && !pairing && t.length == 1 && t[0].match(Keyword("visible"))) {
			// (the other axis's own value, before its pairing)
			pairing = true;
			var other = value(p == OverflowX ? OverflowY : OverflowX, 0);
			pairing = false;
			return paired(t, other);
		}
		return fromParent(p, t, parent == null ? null : parent.terms);
	}

	// (overflow's visible beside a scrolling axis: auto; null, as it is)
	public static function paired(own:Array<CssTerm>, other:Array<CssTerm>):Null<Array<CssTerm>>
		return own.length == 1 && own[0].match(Keyword("visible")) && other.length == 1 && !other[0].match(Keyword("visible" | "clip")) ? [Keyword("auto")] : null;

	// The computed values that read the parent's (its terms; null at the
	// root): justify-items' legacy, match-parent, bolder and lighter,
	// currentcolor in color; null for any other value, which reads nothing
	// of it.
	public static function fromParent(p:CssProperty, t:Array<CssTerm>, parent:Null<CssProperty->Array<CssTerm>>):Null<Array<CssTerm>> {
		switch [p, t] {
			// (legacy alone: the parent's legacy with a direction, else normal, Align 3 §6.1)
			case [JustifyItems, [Keyword("legacy")]]:
				var from = parent == null ? [] : parent(p);
				return from.length == 2 && from[0].match(Keyword("legacy")) ? from : [Keyword("normal")];
			// (match-parent: the parent's, start and end as its direction's sides)
			case [TextAlignAll, [Keyword("match-parent")]]:
				if (parent == null) return [Keyword("start")];
				var from = parent(p);
				var rtl = parent(Direction).length == 1 && parent(Direction)[0].match(Keyword("rtl"));
				return switch from {
					case [Keyword("start")]: [Keyword(rtl ? "right" : "left")];
					case [Keyword("end")]: [Keyword(rtl ? "left" : "right")];
					case _: from;
				}
			// (bolder and lighter: from the parent's weight, Fonts 4 §2.2's table)
			case [FontWeight, [Keyword(k = "bolder" | "lighter")]]:
				var w = parent == null ? 400.0 : switch parent(FontWeight) {
					case [Number(v, _)]: v;
					case _: 400.0;
				}
				return [Number(k == "bolder" ? bolder(w) : lighter(w), false)];
			case _:
		}
		// (currentcolor in color itself is the inherited colour, Color 4 §3.3)
		if (p == Color && Lambda.exists(t, x -> switch x {
			case Color(c): c.keyword == "currentcolor";
			case _: false;
		})) return parent == null ? null : parent(Color);
		return null;
	}

	// A value's computed terms where they read nothing of the element (no
	// font size, line height, viewport, parent or other property): what a
	// closed world's sheets keep, computed when the program is built; null
	// for the rest.
	public static function contextFree(p:CssProperty, t:Array<CssTerm>, allowSystem = false):Null<Array<CssTerm>> {
		if (fromParent(p, t, _ -> []) != null || (!allowSystem && CssScheme.reads(t))) return null;
		if (allowSystem && hasLightDark(t)) return null;
		if (p == Color && Lambda.exists(t, x -> switch x {
			case Color(c): CssColors.deferred(c);
			case _: false;
		})) return null;
		var name = CssProperties.name(p), canonical = CssCanonical.terms(name, t);
		var a = CssComputed.terms(name, canonical, CONTEXTS[0]), b = CssComputed.terms(name, canonical, CONTEXTS[1]);
		return CssIntern.key(a) == CssIntern.key(b) ? a : null;
	}

	static function hasLightDark(t:Array<CssTerm>):Bool {
		for (x in t) switch x {
			case Func(n, args): if (n == "light-dark" || hasLightDark(args)) return true;
			case _:
		}
		return false;
	}

	// (two elements as unlike as can be: a value computed the same in both reads nothing of either)
	static final CONTEXTS:Array<CssComputed.CssComputeContext> = [
		{fontSize: 16, parentFontSize: 16, rootFontSize: 16, lineHeight: 20, rootLineHeight: 20, viewport: {width: 800, height: 600}},
		{fontSize: 23, parentFontSize: 29, rootFontSize: 31, lineHeight: 37, rootLineHeight: 41, viewport: {width: 1117, height: 773}}
	];

	static final STATIC_CTX:CssComputed.CssComputeContext = {
		fontSize: 16,
		parentFontSize: 16,
		rootFontSize: 16,
		lineHeight: null,
		rootLineHeight: null,
		viewport: {width: 0, height: 0},
		color: null,
		metrics: null,
		rootMetrics: null,
		container: null
	};

	static function termNeedsContext(t:CssTerm):Bool {
		return switch t {
			case Dimension(_, u):
				!(u == "px" || u == "deg" || u == "rad" || u == "grad" || u == "turn" || u == "s" || u == "ms" || u == "pt" || u == "pc" || u == "in" || u == "cm" || u == "mm" || u == "q" || u == "fr" || u == "hz" || u == "khz" || u == "dpi" || u == "dpcm" || u == "dppx" || u == "x");
			case Calc(_, _, _): true;
			case Color(c): CssColors.deferred(c);
			case Func(name, args):
				if (name == "light-dark" || name == "env" || name == "attr") return true;
				for (a in args) if (termNeedsContext(a)) return true;
				false;
			case Brackets(_, args) | Part(_, args):
				for (a in args) if (termNeedsContext(a)) return true;
				false;
			case _: false;
		};
	}

	static function termsNeedContext(p:CssProperty, ts:Array<CssTerm>):Bool {
		if (p == FontSize || p == LineHeight) return true;
		for (t in ts) if (termNeedsContext(t)) return true;
		return false;
	}

	// Fast bypass for already-computed single-term values that CssCanonical/CssComputed leave unchanged.
	static inline function fastComputed(p:CssProperty, t:Array<CssTerm>):Null<Array<CssTerm>> {
		if (t.length != 1) return null;
		return switch t[0] {
			case Dimension(_, "px"):
				switch p {
					case X | Y | Width | Height | Cx | Cy | R | Rx | Ry | Top | Right | Bottom | Left
						| MarginTop | MarginRight | MarginBottom | MarginLeft
						| PaddingTop | PaddingRight | PaddingBottom | PaddingLeft
						| MinWidth | MaxWidth | MinHeight | MaxHeight
						| FlexBasis | RowGap | ColumnGap | StrokeWidth | FontSize
						| BorderTopWidth | BorderRightWidth | BorderBottomWidth | BorderLeftWidth
						| OutlineWidth: t;
					case _: null;
				}
			case Number(v, _):
				switch p {
					case Opacity:
						v >= 0 && v <= 1 ? t : [Number(v < 0 ? 0 : 1, false)];
					case FillOpacity | StrokeOpacity | StopOpacity | StrokeMiterlimit | FlexGrow | FlexShrink:
						t;
					case _: null;
				}
			case Keyword(_):
				switch p {
					case Display | Position | BoxSizing | OverflowX | OverflowY | Visibility | PointerEvents
						| FlexDirection | FlexWrap | TextAlignAll | WhiteSpaceCollapse | Cursor | Float | Clear
						| Fill | Stroke | FillRule | StrokeLinecap | StrokeLinejoin | TextAnchor
						| Appearance | BorderTopStyle | BorderRightStyle | BorderBottomStyle | BorderLeftStyle
						| BorderCollapse | TableLayout | TextTransform | FontStyle
						| UserSelect | Direction | UnicodeBidi | MixBlendMode | Isolation: t;
					case _: null;
				}
			case Color(c) if (!CssColors.deferred(c)):
				switch p {
					case Color | BackgroundColor | BorderTopColor | BorderRightColor | BorderBottomColor | BorderLeftColor
						| OutlineColor | Fill | Stroke | StopColor | TextDecorationColor | AccentColor: t;
					case _: null;
				}
			case Func("translate", args) if (p == Transform):
				switch args {
					case [Dimension(_, "px")] | [Dimension(_, "px"), Delim(","), Dimension(_, "px")]: t;
					case _: null;
				}
			case _: null;
		};
	}

	var cachedNormalCtx:Null<CssComputeContext> = null;

	// (the rest: a relative colour of currentcolor in color against the parent's, Color 5 §4)
	function computed(p:CssProperty, t:Array<CssTerm>):Array<CssTerm> {
		var fast = fastComputed(p, t);
		if (fast != null) return fast;
		if (p == Color && t.length == 1) switch t[0] {
			case Color(c) if (CssColors.deferred(c) && CssColors.absolute(c) == null):
				var pc = parent?.color(Color);
				var inherited:CssColorValue = pc == null || pc.keyword != null ? {space: "rgb", c: [0, 0, 0], alpha: 1} : {space: "srgb", c: [pc.r, pc.g, pc.b], alpha: pc.a};
				t = [Color(CssColors.current(c, inherited))];
			case _:
		}
		var name = CssProperties.name(p);
		var ctx = termsNeedContext(p, t) ? context(p) : STATIC_CTX;
		return CssComputed.terms(name, CssCanonical.terms(name, t), ctx);
	}

	static function bolder(w:Float):Float
		return w < 350 ? 400 : w < 550 ? 700 : w < 900 ? 900 : w;

	static function lighter(w:Float):Float
		return w < 100 ? w : w < 550 ? 100 : w < 750 ? 400 : 700;

	function context(p:CssProperty):CssComputeContext {
		var own = p != FontSize && p != Color;
		var metric = p == FontSize || p == LineHeight;
		var name = CssProperties.name(p);
		var isNormal = own && !metric && !StringTools.startsWith(name, "font-");
		if (isNormal && cachedNormalCtx != null) return cachedNormalCtx;
		var parentSize = parent != null ? parent.fontSize() : 16;
		// (the root's rem and rlh are its own, but in font-size, initial's)
		var top = parent == null;
		var ctx:CssComputeContext = {
			fontSize: own && !StringTools.startsWith(name, "font-") ? fontSize() : parentSize,
			parentFontSize: parentSize,
			rootFontSize: !top ? styles.rootFontSize() : p == FontSize ? 16 : fontSize(),
			lineHeight: !metric && p != Color ? lineHeight() : parent?.lineHeight(),
			rootLineHeight: !top ? styles.rootLineHeight() : metric ? null : lineHeight(),
			// (in @page, the default page box's: the media's, not the page area it sizes, css-page issue 5437, Chromium's)
			viewport: pseudo == "@page" ? {width: styles.media.width, height: styles.media.height} : styles.viewport(),
			color: null,
			// (the font properties' ex and ch the parent's font's, as their em)
			metrics: own && !StringTools.startsWith(name, "font-") ? fontMetrics() : parent?.fontMetrics(),
			rootMetrics: !top ? styles.rootMetrics() : own && !StringTools.startsWith(name, "font-") ? fontMetrics() : null,
			container: boxed ? box : {
				boxed = true;
				box = @:privateAccess styles.containerBox(element, pseudo);
			}
		};
		if (isNormal) cachedNormalCtx = ctx;
		return ctx;
	}

	// ---- custom properties

	// (the style whose custom properties var() is: a query container's, what its queries read)
	var of:Null<CssStyle> = null;

	// (custom properties an animation gives their values)
	var animated:Null<Map<String, Null<Array<CssValue>>>> = null;

	@:allow(helder.engine.css) function animate(values:Map<String, Null<Array<CssValue>>>) {
		animated = values;
		for (name => v in values) customs.set(name, v);
	}

	// Every custom property this element declares, computed; the parent's
	// map when it declares none. Uses a layered parent-chain IMap so
	// elements and ::before/::after pseudo-elements that declare a few
	// custom properties don't clone thousands of inherited :root entries.
	public function allCustoms():Map<String, Null<Array<CssValue>>> {
		var inherited = parent?.customs;
		if (animated != null) for (name in animated.keys()) if (!customCandidates.exists(name)) customCandidates.set(name, []);
		var hasCand = customCandidates.keys().hasNext();
		// (registered properties: each one's value, initial where no one declares it, not inherited where it isn't)
		var registered = styles.registered.keys().hasNext();
		if (!hasCand) {
			if (!registered) return inherited ?? EMPTY;
			if (inherited != null) {
				var diffKeys:Null<Array<String>> = null;
				var diffVals:Null<Array<Null<Array<CssValue>>>> = null;
				for (name => r in styles.registered) {
					if (!r.inherits || !inherited.exists(name)) {
						var v = custom(name);
						if (!inherited.exists(name) || inherited.get(name) != v) {
							if (diffKeys == null) {
								diffKeys = [];
								diffVals = [];
							}
							diffKeys.push(name);
							diffVals.push(v);
						}
					}
				}
				return diffKeys == null ? inherited : makeCustomMap(inherited, diffKeys, diffVals);
			}
		}
		var ownKeys:Array<String> = [];
		var ownVals:Array<Null<Array<CssValue>>> = [];
		for (name in customCandidates.keys()) {
			var v = custom(name);
			if (inherited != null && inherited.exists(name) && inherited.get(name) == v) continue;
			ownKeys.push(name);
			ownVals.push(v);
		}
		if (registered) {
			for (name => r in styles.registered) {
				if (!customCandidates.exists(name) && (!r.inherits || inherited == null || !inherited.exists(name))) {
					var v = custom(name);
					if (inherited != null && inherited.exists(name) && inherited.get(name) == v) continue;
					ownKeys.push(name);
					ownVals.push(v);
				}
			}
		}
		if (ownKeys.length == 0) return inherited ?? EMPTY;
		return makeCustomMap(inherited, ownKeys, ownVals);
	}

	static function makeCustomMap(inherited:Null<Map<String, Null<Array<CssValue>>>>, keys:Array<String>,
			vals:Array<Null<Array<CssValue>>>):Map<String, Null<Array<CssValue>>> {
		#if (!macro && target.name == "hxmc")
		return LayeredCustomMap.layer(inherited, keys, vals);
		#else
		var out = inherited == null ? new Map<String, Null<Array<CssValue>>>() : inherited.copy();
		for (i in 0...keys.length) out.set(keys[i], vals[i]);
		return out;
		#end
	}

	static final EMPTY:Map<String, Null<Array<CssValue>>> = new haxe.ds.StringMap<Null<Array<CssValue>>>();

	// A custom property's computed value: its tokens, var() substituted;
	// null for the guaranteed-invalid value (unset, a cycle's, a missing name's).
	public function custom(name:String):Null<Array<CssValue>> {
		if (of != null) return of.customs.get(name);
		if (customs.exists(name)) return customs.get(name);
		var at = resolving.indexOf(name);
		if (at >= 0) {
			// (a cycle: every property in it invalid)
			for (k in resolving.slice(at)) cyclic.set(k, true);
			return null;
		}
		resolving.push(name);
		declared = false;
		var v = customValue(name, 0);
		if (v != null && declared && room(v, MOST) < 0) v = null;
		resolving.pop();
		// (a registered property's declared value of its syntax, computed; one that isn't, a cycle's or one with
		// nothing to substitute invalid at computed-value time: as unset, Properties and Values API 1 §2.4)
		var r = styles.registered.get(name);
		if (r != null && (declared || cyclic.exists(name))) {
			var c = v == null || cyclic.exists(name) || attrs != null && !CssSyntax.universal(r.syntax) && tainted(v, true) ? null : registeredValue(r, v);
			v = c ?? unsetCustom(name);
		} else if (cyclic.exists(name)) v = null;
		customs.set(name, v);
		return v;
	}

	// (whether the value customValue gave is a declaration's, to compute: not an inherited or initial one)
	var declared = false;

	// (a registered property's initial value, computed: none for the universal syntax's without one)
	function initialCustom(name:String):Null<Array<CssValue>> {
		if (styles.registeredInitials.exists(name)) return styles.registeredInitials.get(name);
		var r = styles.registered.get(name);
		var v = (r == null || r.initial == null) ? null : registeredValue(r, r.initial);
		styles.registeredInitials.set(name, v);
		return v;
	}

	// (unset: the parent's, or a registered property that doesn't inherit its initial value)
	function unsetCustom(name:String):Null<Array<CssValue>> {
		var r = styles.registered.get(name);
		return r != null && !r.inherits ? initialCustom(name) : inheritedCustom(name);
	}

	// (the parent's; where no ancestor declares it, the theme's token of the name, below every rule, as a registered
	// property's initial value, the read kept, found or not: what a theme changed styles again)
	function inheritedCustom(name:String):Null<Array<CssValue>> {
		if (parent != null && parent.customs.exists(name)) return parent.customs.get(name);
		if (styles.registered.exists(name)) return initialCustom(name);
		// (read with no token of the name too: one given later styles it again)
		(themeReads ??= []).push(name);
		return styles.theme?.get(name);
	}

	// (the theme's tokens this element's values read)
	@:allow(helder.engine.css) @:allow(helder.core.css) var themeReads:Null<Array<String>> = null;

	// (the custom properties var() read)
	@:allow(helder.engine.css) @:allow(helder.core.css) var varReads:Null<Array<String>> = null;

	function customValue(name:String, from:Int):Null<Array<CssValue>> {
		var cands = customCandidates.get(name);
		if (cands == null || from >= cands.length) return unsetCustom(name);
		var c = cands[from];
		var values = c.d.values ?? [], v:Null<Array<CssValue>> = values, keyword = word(values);
		if (keyword == null) {
			// (the same value the same array, an element styled again: what its variables changed compared by them)
			if (Lambda.exists(values, x -> !x.match(Token(_)))) {
				v = substitute(values);
				if (attrs == null || v == null || !tainted(v, false)) v = styles.sameValue(v);
			}
			// (a CSS-wide keyword substituted: that keyword where the declaration stands)
			if (v != null && v != values) keyword = word(v);
		}
		return switch keyword {
			case null:
				declared = true;
				v;
			case "initial": initialCustom(name);
			case "inherit": inheritedCustom(name);
			case "unset": unsetCustom(name);
			case _:
				var next = reverted(cands, from, keyword);
				next < 0 ? unsetCustom(name) : customValue(name, next);
		}
	}

	// (a value this long is invalid: var()s that double each other would be past any memory, Variables 1 §3.3)
	static inline var MOST = 1 << 16;

	// (what's left of a number of tokens past these, below 0 once there are more)
	static function room(values:Array<CssValue>, left:Int):Int {
		left -= values.length;
		for (v in values) {
			if (left < 0) return left;
			switch v {
				case Function(_, inner, _, _) | Block(_, inner, _): left = room(inner, left);
				case _:
			}
		}
		return left;
	}

	// Values with var() and env() replaced (Variables 1 §3); null when one
	// can't be: a missing name without a fallback, a cycle.
	public function substitute(values:Array<CssValue>):Null<Array<CssValue>> {
		// (what comes after one that can't be is read too: the cycles there found)
		var out = [], bad = false;
		for (v in values) switch v {
			case Function(name, args, open, close):
				var n = Css.lower(name);
				if (n == "var" || n == "env") {
					var items = args;
					var comma = -1;
					for (k in 0...items.length) if (comma < 0 && items[k].match(Token(_.kind => Comma))) comma = k;
					// (the name is substituted too, Variables 2 §3)
					var head = solid(comma < 0 ? items : items.slice(0, comma)), named = false;
					if (head.length == 1 && !head[0].match(Token(_))) {
						head = solid(substitute(solid(unwrapped(head))) ?? []);
						named = attrs != null && tainted(head, false);
					}
					var fallback = comma < 0 ? null : unwrapped(items.slice(comma + 1));
					var got:Null<Array<CssValue>> = null;
					if (head.length == 1) switch head[0] {
						case Token(_.kind => Ident(w)) if (n == "var" && w.length > 2 && StringTools.startsWith(w, "--")):
							if (varReads == null) varReads = [w] else if (varReads.indexOf(w) < 0) varReads.push(w);
							got = custom(w);
						case Token(_.kind => Ident(w)) if (n == "env"): got = env(w);
						case _:
					}
					if (got == null && fallback != null) got = substitute(fallback);
					if (got == null) {
						bad = true;
						continue;
					}
					if (out.length + got.length > MOST) return null;
					for (x in (named ? taint(got) : got)) out.push(x);
				} else if (n == "attr" && attrs != null) {
					var got = attrs(args, element, substitute);
					if (got == null) return null;
					if (out.length + got.length > MOST) return null;
					for (x in taint(got)) out.push(x);
				} else {
					var inner = substitute(args);
					if (inner == null) bad = true else out.push(Function(name, inner, open, close));
				}
			case Block(open, inner, close):
				var s = substitute(inner);
				if (s == null) bad = true else out.push(Block(open, s, close));
			case _: out.push(v);
		}
		return bad ? null : out;
	}

	// (an attribute's value, and what it named, kept out of URLs, Values 5 §7.7.1: its tokens are nowhere in a text)
	static function taint(values:Array<CssValue>):Array<CssValue> {
		inline function mark(t:CssToken):CssToken
			return t == null ? null : new CssToken(t.kind, -1, -1);
		return [for (v in values) switch v {
			case Token(t): Token(mark(t));
			case Function(name, inner, open, close): Function(name, taint(inner), mark(open), close);
			case Block(open, inner, close): Block(mark(open), taint(inner), close);
		}];
	}

	// (url: only one in a URL)
	static function tainted(values:Array<CssValue>, url:Bool):Bool
		return Lambda.exists(values, v -> switch v {
			case Token(t): t.start == -1 && (!url || t.kind.match(Url(_)));
			case Function(name, inner, open, _):
				var any = !url || switch Css.lower(name) {
					case "url" | "src" | "image" | "image-set" | "-webkit-image-set": true;
					case _: false;
				}
				any && open != null && open.start == -1 || tainted(inner, !any);
			case Block(open, inner, _): !url && open.start == -1 || tainted(inner, url);
		});

	static function solid(values:Array<CssValue>):Array<CssValue>
		return [for (x in values) if (!x.match(Token(_.kind => Whitespace))) x];

	// (an argument that is a {} block alone is its contents, Values 5 §3)
	static function unwrapped(values:Array<CssValue>):Array<CssValue>
		return switch solid(values) {
			case [Block(_.kind => OpenCurly, inner, _)]: inner;
			case _: values;
		}

	// (a page's environment: no insets)
	static function env(name:String):Null<Array<CssValue>>
		return StringTools.startsWith(name, "safe-area-") ? [Token(new CssToken(Dimension(0, true, "0", "px"), 0, 3))] : null;

	@:allow(helder.engine.css)
	static function equalCustoms(a:Map<String, Null<Array<CssValue>>>, b:Map<String, Null<Array<CssValue>>>):Bool {
		#if (!macro && target.name == "hxmc")
		return LayeredCustomMap.equal(a, b);
		#else
		if (a == b) return true;
		var n = 0;
		for (k => v in a) {
			n++;
			if (!b.exists(k) || b.get(k) != v) return false;
		}
		for (_ in b.keys()) n--;
		return n == 0;
		#end
	}
}

#if (!macro && target.name == "hxmc")
// Persistent/layered custom-property map extending StringMap<Null<Array<CssValue>>>.
// Each style that declares custom properties stores only its own delta in `super`
// (StringMap uses a compact 1..8-slot array without a hash index for small deltas),
// avoiding O(N) full-map clones per element / ::before / ::after pseudo-element.
@:allow(helder.engine.css) class LayeredCustomMap extends haxe.ds.StringMap<Null<Array<CssValue>>> {
	static inline var MAX_DEPTH = 24;

	var parentLayer:Null<LayeredCustomMap>;
	var fallbackParent:Null<haxe.Constraints.IMap<String, Null<Array<CssValue>>>>;
	var depth:Int;

	public function new(parentLayer:Null<LayeredCustomMap>, fallbackParent:Null<haxe.Constraints.IMap<String, Null<Array<CssValue>>>>, depth:Int) {
		super();
		this.parentLayer = parentLayer;
		this.fallbackParent = fallbackParent;
		this.depth = depth;
	}

	public static function layer(inherited:Null<Map<String, Null<Array<CssValue>>>>, keys:Array<String>,
			vals:Array<Null<Array<CssValue>>>):Map<String, Null<Array<CssValue>>> {
		var pLayer:Null<LayeredCustomMap> = null;
		var pFallback:Null<haxe.Constraints.IMap<String, Null<Array<CssValue>>>> = null;
		var d = 0;
		if (inherited != null) {
			var raw:haxe.Constraints.IMap<String, Null<Array<CssValue>>> = inherited;
			if (Std.isOfType(raw, LayeredCustomMap)) {
				var lm:LayeredCustomMap = cast raw;
				pLayer = lm;
				d = lm.depth + 1;
			} else if (raw.keys().hasNext()) {
				pFallback = raw;
				d = 1;
			}
		}
		if (d >= MAX_DEPTH) {
			var flat = new LayeredCustomMap(null, null, 0);
			if (pLayer != null) {
				for (k => v in pLayer.keyValueIterator()) flat.setOwn(k, v);
			} else if (pFallback != null) {
				for (k => v in pFallback.keyValueIterator()) flat.setOwn(k, v);
			}
			for (i in 0...keys.length) flat.setOwn(keys[i], vals[i]);
			return flat;
		}
		var m = new LayeredCustomMap(pLayer, pFallback, d);
		for (i in 0...keys.length) m.setOwn(keys[i], vals[i]);
		return m;
	}

	// the names two maps differ in; null where they share no layer (what is above the one they share compared alone: an
	// element's and its last's, a thousand variables of :root's under both)
	public static function changed(a:haxe.Constraints.IMap<String, Null<Array<CssValue>>>, b:haxe.Constraints.IMap<String, Null<Array<CssValue>>>):Null<Array<String>> {
		var x = Std.downcast(a, LayeredCustomMap), y = Std.downcast(b, LayeredCustomMap);
		if (x == null || y == null) return null;
		var shared:Null<LayeredCustomMap> = x;
		while (shared != null) {
			var q:Null<LayeredCustomMap> = y;
			while (q != null && q != shared) q = q.parentLayer;
			if (q != null) break;
			shared = shared.parentLayer;
		}
		// (both over one map not layered)
		if (shared == null) {
			var p = x, q = y;
			while (p.parentLayer != null) p = p.parentLayer;
			while (q.parentLayer != null) q = q.parentLayer;
			if (p.fallbackParent == null || p.fallbackParent != q.fallbackParent) return null;
		}
		var out = [], seen = new Map<String, Bool>();
		for (side in [x, y]) {
			var cur:Null<LayeredCustomMap> = side;
			while (cur != null && cur != shared) {
				for (k in cur.ownKeys()) if (!seen.exists(k)) {
					seen.set(k, true);
					if (x.get(k) != y.get(k) || x.exists(k) != y.exists(k)) out.push(k);
				}
				cur = cur.parentLayer;
			}
		}
		return out;
	}

	// what a layer over from has of its own, over to; null where it isn't one
	public static function over(map:haxe.Constraints.IMap<String, Null<Array<CssValue>>>, from:haxe.Constraints.IMap<String, Null<Array<CssValue>>>,
			to:haxe.Constraints.IMap<String, Null<Array<CssValue>>>):Null<LayeredCustomMap> {
		var m = Std.downcast(map, LayeredCustomMap), p = Std.downcast(to, LayeredCustomMap);
		if (m == null || p == null || m.parentLayer == null || (m.parentLayer : Dynamic) != (from : Dynamic) || p.depth + 1 >= MAX_DEPTH) return null;
		var out = new LayeredCustomMap(p, null, p.depth + 1);
		for (k in m.ownKeys()) out.setOwn(k, m.ownGet(k));
		return out;
	}

	// Fast equality check between two custom-property maps that short-circuits at shared parent layers.
	public static function equal(a:Map<String, Null<Array<CssValue>>>, b:Map<String, Null<Array<CssValue>>>):Bool {
		if (a == b) return true;
		var ra:haxe.Constraints.IMap<String, Null<Array<CssValue>>> = a;
		var rb:haxe.Constraints.IMap<String, Null<Array<CssValue>>> = b;
		if (Std.isOfType(ra, LayeredCustomMap) && Std.isOfType(rb, LayeredCustomMap)) {
			var la:LayeredCustomMap = cast ra;
			var lb:LayeredCustomMap = cast rb;
			// Fast path: identical parent layer -> only compare own delta keys.
			if (la.parentLayer == lb.parentLayer && la.fallbackParent == lb.fallbackParent) {
				var n = 0;
				for (k in la.ownKeys()) {
					n++;
					if (!lb.ownExists(k) || lb.ownGet(k) != la.ownGet(k)) return false;
				}
				for (_ in lb.ownKeys()) n--;
				return n == 0;
			}
			// Walk down to lowest common ancestor layer and compare only keys touched above it.
			var ca:Null<LayeredCustomMap> = la, cb:Null<LayeredCustomMap> = lb;
			while (ca != null && cb != null && ca != cb) {
				if (ca.depth > cb.depth) ca = ca.parentLayer
				else if (cb.depth > ca.depth) cb = cb.parentLayer
				else {
					ca = ca.parentLayer;
					cb = cb.parentLayer;
				}
			}
			var common = ca == cb ? ca : null;
			if (common != null) {
				var cur:Null<LayeredCustomMap> = la;
				while (cur != common) {
					for (k in cur.ownKeys())
						if (la.get(k) != lb.get(k) || la.exists(k) != lb.exists(k)) return false;
					cur = cur.parentLayer;
				}
				cur = lb;
				while (cur != common) {
					for (k in cur.ownKeys())
						if (la.get(k) != lb.get(k) || la.exists(k) != lb.exists(k)) return false;
					cur = cur.parentLayer;
				}
				return true;
			}
		}
		var n = 0;
		for (k => v in a) {
			n++;
			if (!b.exists(k) || b.get(k) != v) return false;
		}
		for (_ in b.keys()) n--;
		return n == 0;
	}

	function setOwn(k:String, v:Null<Array<CssValue>>):Void
		super.set(k, v);

	function ownExists(k:String):Bool
		return super.exists(k);

	function ownGet(k:String):Null<Array<CssValue>>
		return super.get(k);

	override public function get(k:String):Null<Array<CssValue>> {
		var cur:Null<LayeredCustomMap> = this;
		while (cur != null) {
			if (cur.ownExists(k)) return cur.ownGet(k);
			if (cur.parentLayer != null) {
				cur = cur.parentLayer;
			} else {
				return cur.fallbackParent != null ? cur.fallbackParent.get(k) : null;
			}
		}
		return null;
	}

	override public function exists(k:String):Bool {
		var cur:Null<LayeredCustomMap> = this;
		while (cur != null) {
			if (cur.ownExists(k)) return true;
			if (cur.parentLayer != null) {
				cur = cur.parentLayer;
			} else {
				return cur.fallbackParent != null && cur.fallbackParent.exists(k);
			}
		}
		return false;
	}

	function flattenToSelf():Void {
		if (parentLayer == null && fallbackParent == null) return;
		var e = collectEntries();
		super.clear();
		for (i in 0...e.keys.length) super.set(e.keys[i], e.vals[i]);
		parentLayer = null;
		fallbackParent = null;
		depth = 0;
	}

	override public function remove(k:String):Bool {
		if (!exists(k)) return false;
		flattenToSelf();
		return super.remove(k);
	}

	override public function clear():Void {
		parentLayer = null;
		fallbackParent = null;
		depth = 0;
		super.clear();
	}

	override public function copy():haxe.ds.StringMap<Null<Array<CssValue>>> {
		if (parentLayer == null && fallbackParent == null) {
			var out = new LayeredCustomMap(null, null, 0);
			for (k => v in super.keyValueIterator()) out.setOwn(k, v);
			return out;
		}
		var out = new LayeredCustomMap(null, null, 0);
		for (k => v in keyValueIterator()) out.setOwn(k, v);
		return out;
	}

	function collectEntries():{keys:Array<String>, vals:Array<Null<Array<CssValue>>>} {
		var keys:Array<String> = [];
		var vals:Array<Null<Array<CssValue>>> = [];
		var seen = new haxe.ds.StringMap<Bool>();
		var cur:Null<LayeredCustomMap> = this;
		while (cur != null) {
			for (k in cur.ownKeys()) {
				if (!seen.exists(k)) {
					seen.set(k, true);
					keys.push(k);
					vals.push(cur.ownGet(k));
				}
			}
			if (cur.parentLayer != null) {
				cur = cur.parentLayer;
			} else {
				if (cur.fallbackParent != null) {
					for (k => v in cur.fallbackParent.keyValueIterator()) {
						if (!seen.exists(k)) {
							seen.set(k, true);
							keys.push(k);
							vals.push(v);
						}
					}
				}
				break;
			}
		}
		return {keys: keys, vals: vals};
	}

	function ownKeys():Iterator<String>
		return super.keys();

	override public function keys():Iterator<String> {
		if (parentLayer == null && fallbackParent == null) return super.keys();
		return collectEntries().keys.iterator();
	}

	override public function iterator():Iterator<Null<Array<CssValue>>> {
		if (parentLayer == null && fallbackParent == null) return super.iterator();
		return collectEntries().vals.iterator();
	}

	#if (target.name == "hxmc")
	override public function size():Int {
		if (parentLayer == null && fallbackParent == null) return super.size();
		return collectEntries().keys.length;
	}
	#end

	override public function toString():String {
		if (parentLayer == null && fallbackParent == null) return super.toString();
		var flat = new haxe.ds.StringMap<Null<Array<CssValue>>>();
		for (k => v in keyValueIterator()) flat.set(k, v);
		return flat.toString();
	}
}
#end
