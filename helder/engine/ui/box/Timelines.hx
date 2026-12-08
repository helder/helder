package helder.engine.ui.box;

import helder.engine.css.CssAnimation;
import helder.engine.css.CssLength;
import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;
import helder.engine.css.CssText;
import helder.engine.dom.DocumentHost;
import helder.engine.dom.Element;
import helder.engine.dom.Node;

using Lambda;

// Scroll-driven animations' timelines (Scroll Animations 1): scroll()'s and
// view()'s, those scroll-timeline-name and view-timeline-name name on an
// element around (or anywhere in a timeline-scope that has the name), read
// from the layout as it is. The horizontal axis is the inline one.
@:access(helder.engine.css.CssLength)
class Timelines {
	// Where el's animation is in its animation-range, 0 to 1 (below, past it); null: no timeline, or one that does
	// not scroll.
	public static function progress(view:DocumentView, el:Element, a:CssAnimationTiming):Null<Float> {
		var host = view.document.host;
		if (host == null) return null;
		return switch a.timeline {
			case [Func("scroll", args)]:
				var source = args.exists(is("root")) ? null : args.exists(is("self")) ? el : nearest(view, el);
				scroll(host, source, across(args), a);
			case [Func("view", args)]: seen(host, el, nearest(view, el), across(args), args.filter(t -> !t.match(Keyword("block" | "inline" | "x" | "y"))), a);
			case [Ident(name)]: named(view, host, el, name, a);
			case _: null;
		}
	}

	static function is(word:String):CssTerm->Bool
		return t -> switch t {
			case Keyword(k): k == word;
			case _: false;
		}

	static function across(terms:Array<CssTerm>):Bool
		return terms.exists(t -> t.match(Keyword("inline" | "x")));

	static function named(view:DocumentView, host:DocumentHost, el:Element, name:String, a:CssAnimationTiming):Null<Float> {
		var at = el;
		while (at != null) {
			var found = declares(view, at, name) ? at : terms(view, at, TimelineScope).exists(t -> t.match(Keyword("all")) || said(t, name)) ? within(view, at, name) : null;
			if (found != null) {
				var k = index(view, found, ScrollTimelineName, name);
				if (k >= 0) return scroll(host, found, across(layer(view, found, ScrollTimelineAxis, k)), a);
				k = index(view, found, ViewTimelineName, name);
				return seen(host, found, nearest(view, found), across(layer(view, found, ViewTimelineAxis, k)), layer(view, found, ViewTimelineInset, k), a);
			}
			at = at.parentElement;
		}
		return null;
	}

	// (the one element in el that declares name: more than one, none)
	static function within(view:DocumentView, el:Element, name:String):Null<Element> {
		var found = null;
		for (x in el.getElementsByTagName("*")) if (declares(view, x, name)) {
			if (found != null) return null;
			found = x;
		}
		return found;
	}

	static function declares(view:DocumentView, el:Element, name:String):Bool
		return index(view, el, ScrollTimelineName, name) >= 0 || index(view, el, ViewTimelineName, name) >= 0;

	static function index(view:DocumentView, el:Element, p:CssProperty, name:String):Int {
		var list = CssText.layers(terms(view, el, p)), k = list.length;
		while (--k >= 0) if (said(list[k][0], name)) return k;
		return -1;
	}

	static function said(t:CssTerm, name:String):Bool
		return switch t {
			case Ident(n): n == name;
			case _: false;
		}

	static function terms(view:DocumentView, el:Element, p:CssProperty):Array<CssTerm> {
		var css = view.styles.cached(el)?.css;
		return css == null ? [] : css.terms(p);
	}

	static function layer(view:DocumentView, el:Element, p:CssProperty, k:Int):Array<CssTerm> {
		var list = CssText.layers(terms(view, el, p));
		return list.length == 0 ? [] : list[k % list.length];
	}

	// (the scroll container around el; null: the viewport)
	static function nearest(view:DocumentView, el:Element):Null<Element> {
		var d = view.document, at = el.parentElement;
		while (at != null && at != d.body && at != d.documentElement) {
			for (b in view.boxesOf(at)) if (b.pseudo == null && b.style.scrolls) return at;
			at = at.parentElement;
		}
		return null;
	}

	static function scroll(host:DocumentHost, source:Null<Element>, across:Bool, a:CssAnimationTiming):Null<Float> {
		if (source == source?.ownerDocument.documentElement) source = null;
		var area = host.scrollArea(source), k = across ? 0 : 1;
		if (area == null || area[6] == 0) return null;
		var max = area[2 + k] - area[k];
		return max <= 0 ? null : between(area[4 + k], a, _ -> [0, max]);
	}

	static function seen(host:DocumentHost, subject:Element, source:Null<Element>, across:Bool, inset:Array<CssTerm>, a:CssAnimationTiming):Null<Float> {
		var area = host.scrollArea(source), box = host.layout(subject), k = across ? 0 : 1;
		if (area == null || box == null || area[2 + k] <= area[k]) return null;
		var from = box[k], size = box[2 + k], port = area[k];
		if (source != null) {
			var s = host.layout(source);
			if (s == null) return null;
			from -= s[k] + s[across ? 7 : 4];
		}
		// (where the subject's start and end meet the port's end, and its start)
		var top = inset.length == 0 ? 0.0 : length(inset[0], port), bottom = inset.length < 2 ? top : length(inset[1], port);
		var enters = from - port + bottom, entered = enters + size, leaves = from - top, left = leaves + size;
		return between(area[4 + k], a, range -> switch range {
			case "contain": [Math.min(entered, leaves), Math.max(entered, leaves)];
			case "entry": [enters, Math.min(entered, leaves)];
			case "exit": [Math.max(entered, leaves), left];
			case "entry-crossing": [enters, entered];
			case "exit-crossing": [leaves, left];
			case _: [enters, left];
		});
	}

	static function between(offset:Float, a:CssAnimationTiming, range:String->Array<Float>):Float {
		inline function edge(terms:Array<CssTerm>, otherwise:Int):Float {
			var name = "cover", at:Null<CssTerm> = null;
			for (t in terms) switch t {
				case Keyword(k): name = k;
				case _: at = t;
			}
			var r = range(name);
			return r[0] + (at == null ? (r[1] - r[0]) * otherwise : length(at, r[1] - r[0]));
		}
		var start = edge(a.start, 0), end = edge(a.end, 1);
		return end <= start ? (offset < start ? -1 : 2) : (offset - start) / (end - start);
	}

	static function length(t:CssTerm, basis:Float):Float {
		var v = CssLength.of([t])?.resolve(basis);
		return v == null || Math.isNaN(v) ? 0 : v;
	}
}
