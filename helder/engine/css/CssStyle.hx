package helder.engine.css;

import helder.core.Color;
import helder.core.css.Css;
import helder.core.css.CssColors;
import helder.core.css.CssFontMetrics;
import helder.core.css.CssValue;

import helder.engine.css.CssComputed;
import helder.engine.css.CssDisplay;
import helder.engine.css.CssProperties.CssImpact;
import helder.engine.css.CssGroups;
import helder.engine.css.CssKeywords;
import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;

// An element's (or a pseudo-element's) computed style: a pointer per group
// of properties (CssGroups), typed values in each, the inherited groups its
// parent's unless something in them is set, every group interned. Shared
// by the elements whose cascade and parent style are the same, and never
// changed. Read typed (style.box.display, style.length(Width)) or as text
// (getComputedStyle's, for tests and tools).
//
//   var s = styles.computed(el);
//   s.spacing.marginTop.value;          // px
//   s.box.position == Absolute;
//   s.text("margin");                   // "8px 0px"
class CssStyle extends CssStyleGroups {
	// the custom properties: name to value, null for the guaranteed-invalid one
	public var customs(default, null):Map<String, Null<Array<CssValue>>>;
	@:allow(helder.engine.css) @:allow(helder.core.css) var styles:CssComputing;
	@:allow(helder.engine.css) @:allow(helder.core.css) var id = -1;
	// the theme's tokens it read (CssStyles.theme: custom properties no element declared; null: none)
	public var reads(default, null):Null<Array<String>> = null;

	// the custom properties its values and its pseudo-elements' read by var() (null: none)
	@:allow(helder.engine.css) var vars:Null<Array<String>> = null;

	@:allow(helder.engine.css) function readVars(names:Null<Array<String>>) {
		if (names == null || names == vars) return;
		var r = vars ??= [];
		for (n in names) if (r.indexOf(n) < 0) r.push(n);
	}

	// the custom properties alone that a child of it as other would inherit otherwise; null: more than them changed
	@:allow(helder.engine.css) function customsChanged(other:CssStyle):Null<Array<String>> {
		#if (!macro && target.name == "hxmc")
		if (font != other.font || inheritedText != other.inheritedText || list != other.list || table != other.table || ui != other.ui) return null;
		if (box != other.box && display != other.display) return null;
		return helder.engine.css.CssResolver.LayeredCustomMap.changed(customs, other.customs);
		#else
		return null;
		#end
	}

	@:allow(helder.engine.css) @:allow(helder.core.css) function read(names:Array<String>) {
		var r = reads ??= [];
		for (n in names) if (r.indexOf(n) < 0) r.push(n);
	}

	@:allow(helder.engine.css) @:allow(helder.core.css) @:allow(helder.engine.ui.box)
	function new(styles:CssComputing, groups:Array<CssGroup>, customs:Map<String, Null<Array<CssValue>>>) {
		this.styles = styles;
		this.customs = customs;
		for (k in 0...groups.length) setGroup(k, groups[k]);
	}

	// Reinitialize a pooled CssStyle with zero stale fields or group pointers.
	@:allow(helder.engine.css) @:allow(helder.core.css) @:allow(helder.engine.ui.box)
	function reset(styles:CssComputing, groups:Array<CssGroup>, customs:Map<String, Null<Array<CssValue>>>) {
		this.styles = styles;
		this.customs = customs;
		this.id = -1;
		this.reads = null;
		this.vars = null;
		this.metrics = null;
		for (k in 0...CssGroups.COUNT) setGroup(k, k < groups.length ? groups[k] : null);
	}

	// Clear all outbound references before returning this CssStyle to a free-list.
	@:allow(helder.engine.css) @:allow(helder.core.css) @:allow(helder.engine.ui.box)
	function clear() {
		this.styles = null;
		this.customs = null;
		this.id = -1;
		this.reads = null;
		this.vars = null;
		this.metrics = null;
		for (k in 0...CssGroups.COUNT) setGroup(k, null);
	}

	// This style with some longhands' computed values replaced (a transition's
	// or an animation's values at a time), its groups interned as the cascade's
	public function with(values:Map<Int, Array<CssTerm>>):CssStyle {
		for (p in values.keys()) if (p >= CssProperties.COUNT || p == (FontSize : Int)) return styles.animated(this, values);
		return plainWith(values);
	}

	@:allow(helder.engine.css) function plainWith(values:Map<Int, Array<CssTerm>>):CssStyle {
		var s = @:privateAccess styles.made(groupsWith(values), customs);
		s.readVars(vars);
		return s;
	}

	@:allow(helder.engine.css) function groupsWith(values:Map<Int, Array<CssTerm>>):Array<CssGroup> {
		var groups = [for (g in 0...CssGroups.COUNT) group(g)];
		var copies = new Map<Int, CssGroup>();
		for (p => t in values) if (p < CssProperties.COUNT) {
			var g = CssProperties.groupOf(cast p);
			var c = copies.get(g);
			if (c == null) copies.set(g, c = @:privateAccess groups[g].copy());
			@:privateAccess c.set(cast p, t, styles.intern);
		}
		for (g => c in copies) groups[g] = @:privateAccess styles.intern.group(g, c);
		return groups;
	}

	// An element's style with this as its parent's: a ::first-line's descendants on that line (CssStyles.computedUnder).
	public function under(el:helder.engine.dom.Element):CssStyle
		return styles.computedUnder(el, this);

	// ---- typed

	// The property's computed value as terms (a logical one's physical one's).
	public function terms(p:CssProperty):Array<CssTerm> {
		if ((p : Int) >= CssProperties.COUNT) return CssComputing.customTerms == null ? [] : CssComputing.customTerms(this, CssProperties.name(p));
		p = physical(p);
		return group(CssProperties.groupOf(p)).terms(p);
	}

	inline function physical(p:CssProperty):CssProperty
		return CssProperties.logical(p) ? CssProperties.physical(p, inheritedText.direction == Rtl) : p;

	// The typed reads below return what the group holds, no allocation, for
	// a property of their kind (a length's, a colour's...); one kept as terms
	// (text-indent) is read from its terms.

	// A length, percentage, number or keyword property's value (a margin, a
	// size, line-height...); OTHER (kind Other) for anything else.
	public function length(p:CssProperty):CssLength {
		p = physical(p);
		var g = group(CssProperties.groupOf(p));
		var l = g.lengthOf(p);
		if (l != null) return l;
		// (a value kept as terms, text-indent's: its one term read, interned)
		return switch g.terms(p) {
			case [t]: styles.intern.length([t]) ?? CssLength.OTHER;
			case _: CssLength.OTHER;
		}
	}

	// The length in px against what a percentage refers to (NaN for a keyword).
	public inline function resolve(p:CssProperty, basis:Float):Float
		return length(p).resolve(basis);

	// A value that is always absolute (border widths, spacing), in px; NaN otherwise.
	public function px(p:CssProperty):Float {
		var l = length(p);
		return l.kind == Px ? l.value : Math.NaN;
	}

	// A colour property's value, currentcolor as the element's color.
	public function color(p:CssProperty):CssRgba {
		p = physical(p);
		var g = group(CssProperties.groupOf(p));
		var c = g.rgbaOf(p) ?? switch g.terms(p) {
			case [t]: styles.intern.rgba([t]) ?? CssRgba.OTHER;
			case _: CssRgba.OTHER;
		}
		return c.resolve(inheritedText.color);
	}

	// A number property's value (opacity, z-index, flex-grow...); NaN for a keyword.
	public function number(p:CssProperty):Float {
		p = physical(p);
		var g = group(CssProperties.groupOf(p));
		var n = g.numberOf(p);
		if (n == n) return n;
		var l = g.lengthOf(p);
		if (l != null) return l.kind == Plain ? l.value : Math.NaN;
		return switch g.terms(p) {
			case [Number(v, _)]: v;
			case _: Math.NaN;
		}
	}

	// A value that is one keyword: it; else null.
	public function keyword(p:CssProperty):Null<String> {
		p = physical(p);
		var g = group(CssProperties.groupOf(p));
		var k = g.keywordOf(p);
		if (k >= 0) return CssProperties.keywords(p)[k];
		var l = g.lengthOf(p);
		if (l != null) return l.keyword;
		var c = g.rgbaOf(p);
		if (c != null) return c.keyword;
		// (a keyword the field can't hold, or a value kept as terms: read there)
		if (k != -2 && CssProperties.kindOf(p) != 5 && CssProperties.kindOf(p) != 4) return null;
		return switch g.terms(p) {
			case [Keyword(w)]: w;
			case _: null;
		}
	}

	// The background layers, each list repeated to background-image's length.
	public inline function backgrounds():Array<CssItems.CssBackgroundLayer>
		return CssItems.backgrounds(this);

	// The generated content as items; null for normal and none.
	public inline function generated():Null<Array<CssItems.CssContentItem>>
		return CssItems.content(terms(Content));

	// whether a rule of the page's counts (CssComputing.numbered)
	public inline function numbered():Bool
		return styles.numbered;

	public inline function generatedAlt():Null<Array<CssItems.CssContentItem>>
		return CssItems.altContent(terms(Content));

	// counter-reset's, counter-increment's or counter-set's counters.
	public inline function counters(p:CssProperty):Array<CssItems.CssCounter>
		return CssItems.counters(terms(p));

	// The font families, generics as their keywords.
	public inline function families():Array<String>
		return CssItems.families(font.fontFamily);

	// An @font-feature-values name's values for a feature type (stylistic, styleset...): the first of the
	// font families that has it, the last rule's (null: none).
	public function featureValues(type:String, name:String):Null<Array<Int>> {
		var rules = styles.fontFeatureValues;
		if (rules.length == 0) return null;
		for (family in families()) {
			var f = Css.lower(family);
			var k = rules.length;
			while (k-- > 0) {
				var r = rules[k];
				if (!Lambda.exists(r.families, x -> Css.lower(x) == f)) continue;
				var v = r.values.get(type)?.get(name);
				if (v != null) return v;
			}
		}
		return null;
	}

	public var display(get, never):CssDisplay;

	inline function get_display():CssDisplay
		return box.display;

	// The containment that applies to the element (contain, content-visibility, its box: CssContain).
	public function containment(replaced = false):CssContain
		return CssContain.of(terms(Contain), keyword(ContentVisibility), box.display, replaced, terms(ContainerType));

	// position: running(name)'s name (GCPM 3 §2.1: the element leaves the
	// flow for the margin boxes that name it in element()); else null.
	public function running():Null<String>
		return switch terms(Position) {
			case [Func("running", [Ident(name)])]: name;
			case _: null;
		}

	// The display before blockification (an absolutely positioned or
	// floated box's, a flex or grid item's, the root's), else display.
	public var originalDisplay(get, never):CssDisplay;

	inline function get_originalDisplay():CssDisplay
		return box.display.original;

	// The font size in px (em's for every property but font-size).
	public inline function fontSize():Float
		return font.fontSize.kind == Px ? font.fontSize.value : 16;

	// The line height in px (lh's); normal's the first available font's
	// (CssStyles.metrics), null without fonts.
	public function lineHeight():Null<Float> {
		var l = font.lineHeight;
		return l.kind == Px ? l.value : l.kind == Plain ? l.value * fontSize() : fontMetrics()?.lineHeight;
	}

	var metrics:Null<CssFontMetrics> = null;

	// The first available font's metrics (CssStyles.metrics: null when no
	// engine gives them), asked once.
	public function fontMetrics():Null<CssFontMetrics> {
		if (metrics != null) return metrics;
		return metrics = styles.fontMetrics(terms, fontSize());
	}

	// ---- as text

	// The computed value as getComputedStyle writes it (a shorthand's from
	// its longhands; a custom property's as substituted).
	public function get(property:String):Array<CssTerm> {
		var p = CssProperties.of(Css.lower(property));
		return p == null ? [] : terms(p);
	}

	// A longhand's computed value as text (text's, without its shorthands,
	// aliases and custom properties: no grammar or shorthand linked for it)
	public function written(p:CssProperty):String
		return CssValues.written(CssProperties.name(p), terms(p), context());

	public function text(property:String):String {
		if (StringTools.startsWith(property, "--")) {
			var v = customs.get(property);
			if (v == null) return "";
			// (an empty value a space: told from none, Variables 1 §2.4)
			var t = StringTools.trim(Css.serialize(v));
			return t == "" ? " " : t;
		}
		var name = Css.lower(property);
		var d = CssGrammars.property(name);
		if (d == null) return "";
		if (d.alias != null) name = d.alias;
		if (CssShorthands.isShorthand(name)) {
			var ls = CssShorthands.longhands(name);
			var texts = [for (l in ls) l => text(l)];
			var initials = [for (l in ls) l => styles.initialText(l, this)];
			return CssShorthands.serialize(name, texts, true, initials);
		}
		// (page-break-* as Break 3 §3.4 maps break-*'s values)
		if (StringTools.startsWith(name, "page-break-")) return switch text("break-" + name.substr(11)) {
			case "page": "always";
			case v = "left" | "right" | "avoid": v;
			case _: "auto";
		}
		var p = CssProperties.of(name);
		if (p == AnimationDuration && keyword(AnimationTimeline) != "auto" && keyword(p) == "auto") return "auto";
		return p == null ? "" : CssValues.written(name, terms(p), context());
	}

	// What changing from this style to another redoes (a live document's
	// restyle): the most any property that differs does, by its impact
	// (CssProperties.impact: Layout the most, then Text, Paint, Composite,
	// None); None when nothing differs.
	public function impact(other:CssStyle):CssImpact {
		var most = (cast CssImpact.None : Int);
		for (g in 0...CssProperties.members.length) {
			var a = group(g), b = other.group(g);
			if (a == b) continue;
			for (p in CssProperties.members[g]) {
				var i:Int = cast CssProperties.impact(cast p);
				if (i >= most) continue;
				if (a.terms(cast p) != b.terms(cast p) && CssIntern.key(a.terms(cast p)) != CssIntern.key(b.terms(cast p))) most = i;
			}
		}
		return cast most;
	}

	// its used colour scheme is dark
	public function dark():Bool
		return CssScheme.dark(terms(ColorScheme), styles.media.scheme == "dark");

	// Whether its children may compute differently from another style in
	// its place: an inherited group, a custom property or display (which
	// blockifies flex and grid items) differs.
	public function passesDown(other:CssStyle):Bool {
		if (font != other.font || inheritedText != other.inheritedText || list != other.list || table != other.table || ui != other.ui) return true;
		if (box != other.box && display != other.display) return true;
		if (customs == other.customs) return false;
		return !CssResolver.equalCustoms(customs, other.customs);
	}

	// (what writing needs: currentcolor's colour, and em for colours' math)
	@:allow(helder.engine.css) @:allow(helder.core.css)
	function context():CssComputeContext {
		var media = styles.media;
		return {
			fontSize: fontSize(),
			parentFontSize: fontSize(),
			rootFontSize: styles.rootFontSize(),
			viewport: {width: media.width, height: media.height},
			color: CssValues.written("color", terms(Color), {}),
			currentColor: switch terms(Color) {
				case [Color(c)]: CssColors.absolute(c);
				case _: null;
			}
		};
	}
}
