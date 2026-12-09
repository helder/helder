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

// What a cascade's styles are worked out by, once each element's
// declarations are known (CssStyles, which finds them by matching its
// sheets' rules; a closed world's compiled styles, whose rules were matched
// when the program was built): the candidates cascaded and their values
// computed (CssResolver), the groups interned and shared, the initial
// values, the root's font for rem and rlh, the viewport, the media, the
// theme's tokens and registered custom properties. It links no selector
// matching and no parsing.
class CssComputing {
	public var media(default, null):CssMediaContext;
	var viewportSize:Null<{width:Float, height:Float}> = null;
	// (the theme's tokens, custom properties by name ("--surface"), each element's where no ancestor declares it;
	// their values serialized, what a theme changed compares)
	@:allow(helder.engine.css) @:allow(helder.core.css) var theme:Null<Map<String, Array<CssValue>>> = null;

	// (the custom properties' substituted values met, by their text)
	final values = new Map<String, Array<CssValue>>();
	var valueCount = 0;

	@:allow(helder.engine.css) function sameValue(v:Null<Array<CssValue>>):Null<Array<CssValue>> {
		if (v == null || v.length > 64) return v;
		var key = Css.serialize(v), was = values.get(key);
		if (was != null) return was;
		if (valueCount++ > 16384) {
			values.clear();
			valueCount = 0;
		}
		values.set(key, v);
		return v;
	}

	// (a color-scheme of both schemes was read: the preferred one's)
	@:allow(helder.engine.css) var schemed = false;

	// (the page's own color-scheme, its <meta>'s; null: normal)
	@:allow(helder.engine.css) function pageScheme():Null<Array<CssTerm>>
		return null;

	// What viewport units resolve against: the cascade's `viewport`, else
	// on print the first page's area (its @page size less its margins),
	// else the media's size.
	public function viewport():{width:Float, height:Float} {
		if (viewportSize != null) return viewportSize;
		viewportSize = {width: media.width, height: media.height};
		if (media.type != "print" || printArea == null) return viewportSize;
		// (the first page, index 0, :first's; its style inherits the root's, worked out meanwhile at the media's size)
		return viewportSize = printArea(this);
	}

	// (a printed viewport's: the first page's area, CssPages'; installed by
	// CssCascade.styles, so that an app's themed cascade links no @page
	// cascade; without it, the media's size)
	@:allow(helder.engine.css) @:allow(helder.core.css) static var printArea:Null<CssComputing->{width:Float, height:Float}> = null;
	public final fontFeatureValues:Array<CssFontFeatureValues> = [];
	// the custom properties registered by @property, by name: the last valid rule of a name's
	public final registered = new Map<String, helder.engine.css.CssSyntax.CssPropertyRule>();
	@:allow(helder.engine.css) final registeredInitials = new Map<String, Null<Array<CssValue>>>();
	// the first available font's metrics for a style (ex, ch, cap, ic, line-height: normal):
	// what an engine with fonts installs; null, they stay as written
	public var metrics:Null<CssFontQuery->CssFontMetrics> = null;

	// whether the page's own rules count (counter-increment, counter()): a box more or less may change others' text
	@:allow(helder.engine.css) var numbered = true;

	// (the metrics of a font's computed values: an element's, a resolver's on the way)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function fontMetrics(get:CssProperty->Array<CssTerm>, size:Float):Null<CssFontMetrics> {
		var m = metrics;
		return m == null ? null : m({
			family: get(FontFamily),
			size: size,
			weight: get(FontWeight),
			style: get(FontStyle),
			stretch: get(FontWidth),
			variations: get(FontVariationSettings),
			opticalSizing: get(FontOpticalSizing),
			sizeAdjust: get(FontSizeAdjust)
		});
	}
	@:allow(helder.engine.css) @:allow(helder.core.css) final intern = new CssIntern();
	final styleTable = new IntMap<Array<CssStyle>>();
	var initials:Null<Array<CssGroup>>;
	final initialValues = new IntMap<Null<Array<CssTerm>>>();
	final initialComputed = new IntMap<Array<CssTerm>>();
	public var distinct(default, null) = 0;

	// (a style of these candidates: sorted, mapped, worked out, its groups interned)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function cascaded(out:Array<CssCandidate>, parent:Null<CssStyle>, pseudo:Null<String>, isRoot:Bool, item:Bool, ?el:Element, ?animated:Map<String, Null<Array<CssValue>>>):CssStyle {
		CssResolver.rank(out);
		var r = new CssResolver(this, parent, pseudo, isRoot, item);
		r.element = el;
		if (animated != null) r.animate(animated);
		// (direction first, with the custom properties it may use: the logical
		// properties map by it, Logical 1 §4; what working it out computed
		// before the rest was there, forgotten)
		for (c in out) {
			var id = c.d.id;
			if (id == -1) {
				var l = r.customCandidates.get(c.d.property);
				if (l == null) r.customCandidates.set(c.d.property, l = []);
				l.push(c);
			} else if (id == (Direction : Int)) push(r.cascaded, id, c);
		}
		var rtl = r.keyword(Direction) == "rtl";
		r.forget();
		var declared = new haxe.ds.Vector<Bool>(CssGroups.COUNT, false), groupOf = groupsOf();
		for (c in out) {
			var id = c.d.id;
			if (id < 0) continue;
			if (id != (Direction : Int)) push(r.cascaded, id = CssProperties.physical(cast id, rtl), c);
			if (groupOf[id] >= 0) declared[groupOf[id]] = true;
		}
		var groups = [];
		var base = initialGroups();
		for (g in 0...CssGroups.COUNT) {
			var from = CssGroups.inherited(g) && parent != null ? @:privateAccess parent.group(g) : base[g];
			var members = CssProperties.members[g];
			if (!declared[g] && !extra(g, r, parent, pseudo, isRoot, item)) {
				groups.push(from);
				continue;
			}
			var copy = @:privateAccess from.copy();
			for (i in members) {
				var p:CssProperty = cast i;
				if (r.declares(p) || dependent(p)) @:privateAccess copy.set(p, r.get(p), intern);
			}
			if (g == BOX && r.unblockified != null) @:privateAccess (cast copy : CssGroups.CssBoxGroup).display = intern.display(r.get(Display), r.unblockified);
			groups.push(intern.group(g, copy));
		}
		// (one frame's: not kept for others)
		var s = animated != null ? new CssStyle(this, groups, r.allCustoms()) : made(groups, r.allCustoms());
		if (r.themeReads != null) s.read(r.themeReads);
		s.readVars(r.varReads);
		return s;
	}

	// (base with these declarations' terms over it as its computed values: CssStyles' SVG geometry hints, the rest
	// of the style shared; the style the cascade would make of them all)
	function over(base:CssStyle, ds:Array<CssDeclared>):CssStyle {
		var groupOf = groupsOf(), groups = [for (g in 0...CssGroups.COUNT) @:privateAccess base.group(g)];
		for (d in ds) {
			var g = groupOf[d.id];
			if (g < 0) continue;
			if (groups[g] == @:privateAccess base.group(g)) groups[g] = @:privateAccess groups[g].copy();
			switch d.value {
				case Terms(t): @:privateAccess groups[g].set(cast d.id, t, intern);
				case _:
			}
		}
		for (g in 0...CssGroups.COUNT) if (groups[g] != @:privateAccess base.group(g)) groups[g] = intern.group(g, groups[g]);
		var s = made(groups, base.customs);
		s.readVars(base.vars);
		if (base.reads != null) s.read(base.reads);
		return s;
	}

	// (each property's group, -1: none)
	static function groupsOf():haxe.ds.Vector<Int> {
		if (groupOf != null) return groupOf;
		var v = new haxe.ds.Vector<Int>(CssProperties.COUNT, -1);
		for (g => m in CssProperties.members) for (p in m) v[p] = g;
		return groupOf = v;
	}

	static var groupOf:Null<haxe.ds.Vector<Int>> = null;

	static inline function push(m:IntMap<Array<CssCandidate>>, id:Int, c:CssCandidate) {
		var l = m.get(id);
		if (l == null) m.set(id, l = []);
		l.push(c);
	}

	// (a group whose values depend on more than its declarations: box's
	// display, at the root, in a flex or grid container, beside a float or
	// absolute position; ::before's and ::after's content; justify-items'
	// legacy, the parent's)
	function extra(g:Int, r:CssResolver, parent:Null<CssStyle>, pseudo:Null<String>, isRoot:Bool, item:Bool):Bool {
		if (g == BOX) return isRoot || item || r.declares(Position) && r.positioned();
		if (g == CONTENT) return pseudo == "before" || pseudo == "after" || pseudo != null && pseudo.charAt(0) == "@" && pseudo != "@page";
		if (g == CONTAINER) return parent != null && parent.container.justifyItems.length == 2;
		return false;
	}

	static final BOX = CssProperties.groups.indexOf("box");
	static final CONTENT = CssProperties.groups.indexOf("content");
	static final CONTAINER = CssProperties.groups.indexOf("container");

	// (values another property changes: worked out again whenever their group is)
	static function dependent(p:CssProperty):Bool
		return switch p {
			case Float | Display | Content | JustifyItems | OverflowX |
				OverflowY: true;
			case _: false;
		}

	// (a style of these groups made before: it, else a new one)
	function made(groups:Array<CssGroup>, customs:Map<String, Null<Array<CssValue>>>):CssStyle {
		var h = 17;
		for (g in groups) h = h * 31 + g.id;
		var bucket = styleTable.get(h);
		if (bucket == null) styleTable.set(h, bucket = []);
		for (s in bucket) {
			if (s.customs != customs) continue;
			var ok = true;
			for (k in 0...groups.length) if (@:privateAccess s.group(k) != groups[k]) {
				ok = false;
				break;
			}
			if (ok) return s;
		}
		var s = new CssStyle(this, groups, customs);
		s.id = distinct++;
		bucket.push(s);
		return s;
	}

	// A style with animated values others read (the font size, custom properties: ids past CssProperties.COUNT): the
	// cascade works those out again (CssStyles).
	@:allow(helder.engine.css) function animated(s:CssStyle, values:Map<Int, Array<CssTerm>>):CssStyle
		return s.plainWith(values);

	// (a custom property's computed value as terms, what animates: installed with the cascade's, CssStyles)
	@:allow(helder.engine.css) static var customTerms:Null<(s:CssStyle, name:String) -> Array<CssTerm>> = null;

	// (every group's initial values, as an element with nothing declared has them)
	function initialGroups():Array<CssGroup> {
		if (initials != null) return initials;
		var r = new CssResolver(this, null, null, false, false);
		var out = [];
		for (g in 0...CssGroups.COUNT) {
			var group = CssGroups.make(g);
			for (i in CssProperties.members[g]) {
				var p:CssProperty = cast i;
				@:privateAccess group.set(p, r.get(p), intern);
			}
			out.push(intern.group(g, group));
		}
		return initials = out;
	}

	// The property's initial value, as specified.
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function initialTerms(p:CssProperty):Null<Array<CssTerm>> {
		if (initialValues.exists(p)) return initialValues.get(p);
		var t = CssShorthands.initialTerms(CssProperties.name(p));
		initialValues.set(p, t);
		return t;
	}

	// (a shorthand's longhand's initial value, written as the style writes
	// its values: what serializing the shorthand leaves out)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function initialText(longhand:String, style:CssStyle):String {
		var p = CssProperties.of(longhand);
		if (p == null) return "";
		var t = initialComputed.get(p);
		if (t == null) {
			var r = new CssResolver(this, null, null, false, false);
			initialComputed.set(p, t = @:privateAccess r.initial(p));
		}
		return CssValues.written(longhand, t, style.context());
	}

	// (rem's and rlh's: the root element's font size and line height)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function rootFontSize():Float {
		var r = rootStyle();
		return r == null ? 16 : r.fontSize();
	}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	function rootLineHeight():Null<Float> {
		var r = rootStyle();
		return r == null ? null : r.lineHeight();
	}

	@:allow(helder.engine.css) @:allow(helder.core.css)
	function rootMetrics():Null<CssFontMetrics> {
		var r = rootStyle();
		return r == null ? null : r.fontMetrics();
	}

	function new(media:CssMediaContext)
		this.media = media;

	// (what container units resolve against: the nearest query containers' sizes; null, the viewport's)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function containerBox(el:Null<Element>, pseudo:Null<String>):Null<{width:Float, height:Float}>
		return null;

	// (the root element's style: rem's and rlh's; null, none known)
	function rootStyle():Null<CssStyle>
		return null;

	// an element's style (and a pseudo-element's), and one under another parent's: the cascade's own
	public function computed(el:Element, ?pseudo:String):CssStyle
		throw "CssComputing: no elements";

	public function computedUnder(el:Element, parent:CssStyle):CssStyle
		throw "CssComputing: no elements";
}
