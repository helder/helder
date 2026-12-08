package helder.engine.ui.box;

import helder.engine.css.CssCounting;
import helder.engine.css.CssIntern;
import helder.engine.css.CssMedia.CssMediaContext;
import helder.engine.css.CssProperty;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.css.CssValues;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.box.DocumentStyles.DocumentRestyle;

// A document's styles from the cascade (helder.engine.css's CssStyles): selectors
// matched when the program runs, each computed style one box style
// (CssBoxStyle), what a change takes by the properties it changed
// (CssProperties.impact), the elements its changes style again by the
// selectors' invalidation sets (CssRestyle).
class CascadeBoxStyles implements DocumentStyles.BoxStyles {
	public final css:CssStyles;
	final arena:Null<LayoutArena>;
	// (one BoxStyle a computed style: helder.engine.css shares styles between like elements)
	@:allow(helder.engine.ui.box) final boxes = new haxe.ds.ObjectMap<CssStyle, CssBoxStyle>();
	// (un-interned fast-inline BoxStyles keyed by Element so per-frame inline mutations never grow `boxes`)
	final inlineBox = new haxe.ds.ObjectMap<Element, CssBoxStyle>();
	var inlineBoxCount = 0;

	// the documents are web pages, their viewports a Page's that reads the root's and body's overflow (Page.browsing)
	public static var viewports = false;
	// (theirs, apart: another element may have the same computed style)
	final propagated = new haxe.ds.ObjectMap<CssStyle, CssBoxStyle>();

	// (the body's where the root's is visible; one of a root that changed since stays until the body is styled again)
	function propagates(el:Element):Bool {
		var p = el.parentNode;
		if (p == null) return false;
		if (p.nodeType == helder.engine.dom.Node.ELEMENT_NODE) {
			var gp = p.parentNode;
			if (gp == null || gp.nodeType != helder.engine.dom.Node.DOCUMENT_NODE) return false;
		} else if (p.nodeType != helder.engine.dom.Node.DOCUMENT_NODE) return false;
		var d = el.ownerDocument, root = d == null ? null : d.documentElement;
		if (root == null) return false;
		if (el == root) return true;
		if (p != root || el != d.body) return false;
		var c = css.computed(root);
		return c.keyword(OverflowX) == "visible" && c.keyword(OverflowY) == "visible";
	}

	function boxOf(el:Element, c:CssStyle):CssBoxStyle {
		if (!viewports || !propagates(el)) return box(c);
		var s = propagated.get(c);
		if (s == null) {
			propagated.set(c, s = new CssBoxStyle(c));
			s.propagated = true;
		}
		return s;
	}

	public function new(css:CssStyles, ?arena:LayoutArena) {
		this.css = css;
		this.arena = arena;
		BoxTree.checkExplicit = explicitCountersOf;
		BoxTree.checkCounterFlags = counterFlagsOf;
		BoxTree.checkListItem = listItemNeedsOf;
		BoxTree.checkExplicitReads = explicitReadsOf;
		BoxTree.checkPseudoReads = pseudoReadsOf;
		BoxTree.otherResets = otherResetsOf;
	}

	static function explicitCountersOf(styles:DocumentStyles.BoxStyles):Int {
		var cs = Std.downcast(styles, CascadeBoxStyles);
		return cs == null ? -1 : (cs.css.explicitCounters ? 1 : 0);
	}

	static function counterFlagsOf(styles:DocumentStyles.BoxStyles, s:BoxStyle):Int {
		var cb = Std.downcast(s, CssBoxStyle);
		if (cb == null) return 0;
		var cached = cb.counterFlags;
		if (cached >= 0) return cached;
		var c = cb.css;
		if (c == null) return cb.counterFlags = 0;
		var flags = 0;
		var cr = c.terms(CounterReset);
		if (cr.length > 0 && !(cr.length == 1 && cr[0].match(Keyword("none")))) {
			for (t in cr) switch t {
				case Ident("list-item"): flags |= 1;
				case Ident(_): flags |= 2;
				case _:
			}
		}
		var cs = Std.downcast(styles, CascadeBoxStyles);
		if (cs != null && cs.css.explicitCounters) {
			var ci = c.terms(CounterIncrement);
			if (ci.length > 0 && !(ci.length == 1 && ci[0].match(Keyword("none")))) {
				for (t in ci) switch t {
					case Ident(_):
						flags |= 4;
						break;
					case _:
				}
			}
			if ((flags & 4) == 0) {
				var cset = c.terms(CounterSet);
				if (cset.length > 0 && !(cset.length == 1 && cset[0].match(Keyword("none")))) {
					for (t in cset) switch t {
						case Ident(_):
							flags |= 4;
							break;
						case _:
					}
				}
			}
			for (t in c.terms(Content)) switch t {
				case Func("counter" | "counters" | "target-counter" | "target-counters", _):
					flags |= 8;
					break;
				case _:
			}
		}
		var anim = c.terms(AnimationName);
		if (!(anim.length == 1 && anim[0].match(Keyword("none")))) flags |= 16;
		return cb.counterFlags = flags;
	}

	static function otherResetsOf(s:BoxStyle):Array<String> {
		var c = s.css;
		if (c == null) return [];
		var out:Array<String> = [];
		for (t in c.terms(CounterReset)) switch t {
			case Ident(n) if (n != "list-item"): out.push(n);
			case _:
		}
		return out;
	}

	static inline function isUnreset(n:String, listReset:Bool, resets:Null<Map<String, Int>>):Bool
		return n == "list-item" ? !listReset : (resets == null || !resets.exists(n) || resets.get(n) == 0);

	static function explicitReadsOf(s:BoxStyle, listReset:Bool, resets:Null<Map<String, Int>>):Bool {
		var c = s.css;
		if (c == null) return false;
		for (t in c.terms(CounterIncrement)) switch t {
			case Ident(n): if (isUnreset(n, listReset, resets)) return true;
			case _:
		}
		for (t in c.terms(CounterSet)) switch t {
			case Ident(n): if (isUnreset(n, listReset, resets)) return true;
			case _:
		}
		return false;
	}

	static function pseudoReadsOf(s:BoxStyle, listReset:Bool, resets:Null<Map<String, Int>>):Bool {
		var c = s.css;
		if (c == null) return false;
		for (t in c.terms(Content)) switch t {
			case Func("counter" | "counters", args):
				for (a in args) switch a {
					case Ident(n): if (isUnreset(n, listReset, resets)) return true;
					case _:
				}
			case Func("target-counter" | "target-counters", _):
				return true;
			case _:
		}
		return false;
	}

	static function listItemNeedsOf(styles:DocumentStyles.BoxStyles, e:Element, s:BoxStyle):Bool {
		var cs = Std.downcast(styles, CascadeBoxStyles);
		if (cs == null) return true;
		var c = s.css;
		if (c == null) return true;
		return cs.listItemNeedsCounter(e, c);
	}

	@:allow(helder.engine.ui.box) function box(c:CssStyle):CssBoxStyle {
		var s = boxes.get(c);
		if (s == null) boxes.set(c, s = arena != null ? arena.allocBoxStyle(c) : new CssBoxStyle(c));
		return s;
	}

	public function style(el:Element):BoxStyle {
		var c = css.computed(el);
		if (inlineBoxCount > 0) {
			var ib = inlineBox.get(el);
			if (ib != null && ib.css == c) return ib;
		}
		return boxOf(el, c);
	}

	public function pseudo(el:Element, which:String):Null<BoxStyle> {
		if (which == "before" || which == "after" ? !css.generates(el, which) : which != "marker" && which.indexOf("::") < 0 && !css.hasPseudo(el, which))
			return null;
		var c = css.computed(el, which);
		if ((which == "before" || which == "after") && c.generated() == null) return null;
		return box(c);
	}

	public function word(s:BoxStyle, name:String):String
		return CssBoxStyle.of(s).keyword(name);

	public function counting(make:Null<CssStyles->CssCounting>):CssCounting
		return make != null ? make(css) : throw "BoxTree: no counters (CssCounters, or an app's: DocumentApp)";

	public function crossReferences():Bool
		return css.targets;

	static inline function unnumberedMarker(k:Null<String>):Bool
		return k == null || k == "" || k == "none" || k == "disc" || k == "circle" || k == "square" || k == "disclosure-open" || k == "disclosure-closed";

	function listItemNeedsCounter(e:Element, c:CssStyle):Bool {
		if (css.explicitCounters) return true;
		if (!unnumberedMarker(c.keyword(ListStyleType))) return true;
		var p = e.parentElement;
		while (p != null) {
			if (p.localName == "ol") return true;
			if (p.localName == "ul" || p.localName == "menu") {
				var pc = css.computed(p);
				if (!unnumberedMarker(pc.keyword(ListStyleType))) return true;
				if (!css.authorListStyle) return false;
				// Ensure p still resets list-item and no following element in p's scope uses a numbered marker.
				var cr = pc.terms(CounterReset);
				var resets = false;
				for (t in cr) switch t {
					case Ident("list-item"):
						resets = true;
						break;
					case _:
				}
				if (!resets) return true;
				var budget = 64;
				function hasNumbered(el:Element):Bool {
					if (budget-- <= 0) return true;
					var sc = css.computed(el);
					if (box(sc).listItem && !unnumberedMarker(sc.keyword(ListStyleType))) return true;
					if (el.localName == "ol" || el.localName == "ul" || el.localName == "menu") return false;
					var ch = el.firstElementChild;
					while (ch != null) {
						if (hasNumbered(ch)) return true;
						ch = ch.nextElementSibling;
					}
					return false;
				}
				var s = e.nextElementSibling;
				while (s != null) {
					if (hasNumbered(s)) return true;
					s = s.nextElementSibling;
				}
				return false;
			}
			p = p.parentElement;
		}
		return true;
	}

	public function counted(el:Element, limit:Int):Bool {
		var reset:Null<Map<String, Int>> = null, left = limit;
		inline function reads(n:String):Bool
			return reset == null || !reset.exists(n) || reset.get(n) == 0;
		function termsReadCounter(terms:Array<CssTerm>):Bool {
			for (t in terms) switch t {
				case Ident(n): if (reads(n)) return true;
				case _:
			}
			return false;
		}
		function checkPseudo(e:Element, which:String):Bool {
			if (!css.generates(e, which)) return false;
			var pseudo = css.computed(e, which);
			if (pseudo.generated() == null) return false;
			if (pseudo.box.display.listItem && reads("list-item")) return true;
			if (css.explicitCounters) {
				for (t in pseudo.terms(Content)) switch t {
					case Func("counter" | "counters", args):
						if (termsReadCounter(args)) return true;
					case Func("target-counter" | "target-counters", _):
						return true;
					case _:
				}
			}
			return false;
		}
		function walk(e:Element):Bool {
			if (left-- <= 0) return true;
			var c = css.computed(e);
			var bx = box(c);
			if (bx.none) return false;
			var cr = c.terms(CounterReset);
			var own:Null<Array<String>> = null;
			if (cr.length > 0 && !(cr.length == 1 && cr[0].match(Keyword("none")))) {
				for (t in cr) switch t {
					case Ident(n):
						if (own == null) own = [];
						own.push(n);
						if (reset == null) reset = new Map<String, Int>();
						reset.set(n, (reset.get(n) ?? 0) + 1);
					case _:
				}
			}
			var outside = bx.listItem && reads("list-item") && listItemNeedsCounter(e, c);
			if (!outside && css.explicitCounters) {
				if (termsReadCounter(c.terms(CounterIncrement)) || termsReadCounter(c.terms(CounterSet))) outside = true;
			}
			if (!outside && (css.explicitCounters || reads("list-item")) && (checkPseudo(e, "before") || checkPseudo(e, "after"))) outside = true;
			// (inline <svg> is a replaced leaf in BoxTree: never traverse SVG descendants)
			if (!outside && e.namespaceURI != DocumentChanges.SVG) {
				if (helder.engine.dom.Node.shadows == null) {
					var ch = e.firstElementChild;
					while (ch != null && !outside) {
						if (walk(ch)) outside = true;
						ch = ch.nextElementSibling;
					}
				} else {
					helder.engine.dom.Slots.eachFlatChild(e, c -> if (!outside && c.nodeType == helder.engine.dom.Node.ELEMENT_NODE && walk(cast c)) outside = true);
				}
			}
			if (own != null) for (n in own) reset.set(n, reset.get(n) - 1);
			return outside;
		}
		return walk(el);
	}

	public function running(el:Element):Null<String>
		return css.computed(el).running();

	public function svg(el:Element):Null<helder.engine.ui.svg.Svg> {
		// (drawn, not read: an inline one links no SVG image reading)
		DocumentView.useSvg();
		return try helder.engine.ui.svg.Svg.of(el, css) catch (_:Dynamic) null;
	}

}

// The same, live (DocumentView's): restyles, media, themes, what assistive
// technology reads.
class CascadeStyles extends CascadeBoxStyles implements DocumentStyles {
	public function keyword(el:Element, property:CssProperty):Null<String>
		return css.computed(el).keyword(property);

	public function generated(el:Element, which:String):String {
		if (which == "before" || which == "after" ? !css.generates(el, which) : !css.hasPseudo(el, which)) return "";
		var c = css.computed(el, which);
		var vis = c.generated();
		if (vis == null) return "";
		var items = c.generatedAlt() ?? vis;
		var s = new StringBuf();
		for (i in items) switch i {
			case Text(t): s.add(t);
			case Attribute(n): s.add(CssValues.attribute(el, n) ?? "");
			case AttributeOr(n, f): s.add(CssValues.attribute(el, n) ?? f);
			case _:
		}
		return s.toString();
	}

	public function prepare(fonts:FontMatch, theme:Null<Map<String, Array<helder.core.css.CssValue>>>, font:Null<(url:String) -> Null<haxe.io.Bytes>>) {
		if (theme != null) css.retheme(theme);
		// (ex, ch, cap, ic and line-height: normal from the first available font, as styles compute)
		css.metrics = fonts.metrics;
		if (font != null) fonts.fontFaces(css.fontFaces, font);
		fonts.fontPalettes(css.fontPaletteValues);
	}

	public function holds(media:CssMediaContext):Bool
		return css.holds(media);

	public function resize(media:CssMediaContext, ?later:Element->Bool):Null<Array<Element>>
		return css.resize(media, later);

	var sheetsEpoch = 0;

	public function updateSheets(?later:Element->Bool):Null<Array<Element>> {
		sheetsEpoch++;
		return css.updateSheets(later);
	}

	public function shadowed()
		css.shadowed();

	public function retheme(tokens:Null<Map<String, Array<helder.core.css.CssValue>>>):Array<Element>
		return css.retheme(tokens);

	public function rematch(el:Element):Array<Element>
		return css.rematch(el);

	public function settle()
		css.settle();

	public function measure(size:Element->Null<Array<Float>>):Bool {
		if (!css.containers()) return false;
		css.sizeOf = size;
		return true;
	}

	public function requery():Array<Element>
		return css.requery();

	public function cached(el:Element):Null<BoxStyle> {
		var c = css.cached(el);
		if (c == null) return null;
		if (inlineBoxCount > 0) {
			var ib = inlineBox.get(el);
			if (ib != null && ib.css == c) return ib;
		}
		return boxOf(el, c);
	}

	public function forget(els:Array<Element>) {
		if (inlineBoxCount > 0) for (el in els) if (inlineBox.remove(el)) inlineBoxCount--;
		css.forget(els);
	}

	public function drop(el:Element) {
		if (inlineBoxCount > 0 && inlineBox.remove(el)) inlineBoxCount--;
		css.drop(el);
	}

	public function fastInlineMask():Int
		return helder.engine.css.FastInline.lastMask;

	public function fastReady(tracker:DocumentRestyle):Bool {
		var t = Std.downcast(tracker, CascadeRestyle);
		return t != null && t.onlySelf() && !t.watchesStyle();
	}

	public function fastInline(el:Element, old:BoxStyle, oldAttr:String, newAttr:String):Null<BoxStyle> {
		var oc = old.css;
		if (oc == null || old.anonymous || CssBoxStyle.of(old).propagated) return null;
		var nextCss = css.patchInline(el, oc, oldAttr, newAttr);
		if (nextCss == null) return null;
		if (nextCss == oc) return old;
		var nextBox = CssBoxStyle.of(old).fastPatch(nextCss, helder.engine.css.FastInline.lastMask);
		if (!inlineBox.exists(el)) inlineBoxCount++;
		inlineBox.set(el, nextBox);
		return nextBox;
	}

	public function inherit(el:Element, old:BoxStyle, now:BoxStyle):Bool
		return css.inherit(el, old.css, now.css);

	public function passesDown(old:BoxStyle, now:BoxStyle):Bool
		return old.css.passesDown(now.css);

	// (a change of these remakes boxes: their kind, generated content, counters)
	static final STRUCTURAL:Array<CssProperty> = [Display, CssProperty.Float, Position, Content, ListStyleType, ListStyleImage, ListStylePosition, CounterReset,
		CounterIncrement, CounterSet, Quotes, StringSet];

	static function structural(a:CssStyle, b:CssStyle):Bool {
		for (p in STRUCTURAL) if (a.terms(p) != b.terms(p) && CssIntern.key(a.terms(p)) != CssIntern.key(b.terms(p))) return true;
		return a.display != b.display;
	}

	// (how far it paints past its box changed: an outline, a shadow; the paint order's bounds made again)
	static final REACH:Array<CssProperty> = [OutlineStyle, OutlineWidth, OutlineOffset, BoxShadow];

	static final SHAPED:Array<CssProperty> = [ClipPath, MaskImage];

	static function reaches(a:CssStyle, b:CssStyle):Bool {
		// (a clip-path or a mask where there was none, or none now: its layer in the order)
		if (a.masking != b.masking) for (p in SHAPED) if (a.keyword(p) == "none" != (b.keyword(p) == "none")) return true;
		for (p in REACH) if (a.terms(p) != b.terms(p) && CssIntern.key(a.terms(p)) != CssIntern.key(b.terms(p))) return true;
		return false;
	}

	public function level(old:BoxStyle, now:BoxStyle):Int {
		var a = old.css, b = now.css;
		var impact:Int = cast a.impact(b);
		if (impact == (cast helder.engine.css.CssProperties.CssImpact.None : Int)) return DocumentView.NOTHING;
		if (impact <= (cast helder.engine.css.CssProperties.CssImpact.Text : Int)) return structural(a, b) ? DocumentView.TREE : DocumentView.LAYOUT;
		if (impact == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int)) return DocumentView.ORDER;
		return reaches(a, b) ? DocumentView.ORDER : DocumentView.PAINT;
	}

	public function compositeOnly(old:BoxStyle, now:BoxStyle):Bool {
		var a = old.css, b = now.css;
		return a != null && b != null && (cast a.impact(b) : Int) == (cast helder.engine.css.CssProperties.CssImpact.Composite : Int);
	}

	public function same(box:BoxStyle, old:BoxStyle):Bool
		return box.css == old.css;

	public function restyled(box:BoxStyle, now:BoxStyle):BoxStyle {
		if (!box.anonymous) return now;
		var s = CssBoxStyle.of(box).restyled(now.css);
		s.propagated = CssBoxStyle.of(now).propagated;
		return s;
	}

	public function tracker(document:Document):DocumentRestyle {
		var sels = css.selectors();
		return new CascadeRestyle(document, helder.engine.css.CssInvalidation.of(sels), sels.length, sheetsEpoch);
	}

	public function extend(tracker:DocumentRestyle):Bool {
		var t = Std.downcast(tracker, CascadeRestyle);
		if (t == null) return false;
		var sels = css.selectors();
		var n = sels.length;
		if (t.sheetsEpoch != sheetsEpoch) {
			t.sheetsEpoch = sheetsEpoch;
			if (css.changedSelectors.length > 0) t.extend(css.changedSelectors);
			t.seenCount = n;
			return true;
		}
		if (n < t.seenCount) return false;
		if (n > t.seenCount) {
			var added = new Array<helder.engine.css.CssSelector>();
			for (i in t.seenCount...n) added.push(sels[i]);
			t.extend(added);
			t.seenCount = n;
		}
		return true;
	}

	public function rules():Int
		return css.reindexed;
}

private class CascadeRestyle extends helder.engine.css.CssRestyle implements DocumentRestyle {
	public var seenCount:Int;
	public var sheetsEpoch:Int;

	public function new(document:Document, invalidation:helder.engine.css.CssInvalidation, seenCount:Int, sheetsEpoch:Int) {
		super(document, invalidation);
		this.seenCount = seenCount;
		this.sheetsEpoch = sheetsEpoch;
	}
}
