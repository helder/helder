package helder.engine.ui.box;

import helder.engine.css.CssAnimation;
import helder.engine.css.CssLength;
import helder.engine.css.CssProperty;
import helder.engine.css.CssStyle;
import helder.engine.css.CssTerm;
import helder.engine.css.CssText;
import helder.engine.dom.Element;

using Lambda;

// What a scroll timeline follows: source's offset (null: the viewport's) on axis (block, inline, x or y), or where
// subject is in source's port, its edges moved in by inset
@:structInit class Timeline {
	public var source:Null<Element>;
	public var axis:String;
	public var subject:Null<Element> = null;
	public var inset:Array<CssTerm> = [];
	// (a script's without a source: false)
	public var given = true;

	public function is(t:Timeline):Bool
		return t.source == source && t.axis == axis && t.subject == subject && CssText.join(t.inset, CssText.term) == CssText.join(inset, CssText.term);
}

// A timeline in its scroller's pixels: the offset now and the furthest one, where a subject's start and end meet the
// port's end (enters, entered) and its start (leaves, left; none: the scroller's own range)
@:structInit class Span {
	public var offset:Float;
	public var max:Float;
	public var enters:Float;
	public var entered:Float;
	public var leaves:Float;
	public var left:Float;

	// a named range's start and end
	public function range(name:String):Array<Float>
		return switch name {
			case _ if (Math.isNaN(entered)): [enters, left];
			case "scroll": [0, max];
			case "contain": [Math.min(entered, leaves), Math.max(entered, leaves)];
			case "entry": [enters, Math.min(entered, leaves)];
			case "exit": [Math.max(entered, leaves), left];
			case "entry-crossing": [enters, entered];
			case "exit-crossing": [leaves, left];
			case _: [enters, left];
		}

	// a keyframe's offset in a range of it (entry 20%) as a share from start to end; NaN: no subject, or nothing between
	public function share(terms:Array<CssTerm>, start:Float, end:Float):Float
		return Math.isNaN(entered) || start == end ? Math.NaN : (at(terms, 0) - start) / (end - start);

	// animation-range-start's value (edge 0) or animation-range-end's (1)
	public function at(terms:Array<CssTerm>, edge:Int):Float {
		var name = "cover", at:Null<CssTerm> = null;
		for (t in terms) switch t {
			case Keyword(k): name = k;
			case _: at = t;
		}
		var r = range(name);
		return r[0] + (at == null ? (r[1] - r[0]) * edge : Timelines.length(at, r[1] - r[0]));
	}
}

// Scroll-driven animations' timelines (Scroll Animations 1): scroll()'s and
// view()'s, those scroll-timeline-name and view-timeline-name name on an
// element around (or anywhere in a timeline-scope that has the name), read
// from the layout as it is. Elements' styles come from css, so that a
// document without a page has them too (helder.js.dom's Animations).
@:access(helder.engine.css.CssLength)
class Timelines {
	// el's animation's timeline as it is laid out; null: none, or one that does not scroll
	public static function of(view:DocumentView, el:Element, a:CssAnimationTiming):Null<Span> {
		var host = view.document.host, t = host == null ? null : find(el, false, a.timeline, e -> view.styles.cached(e)?.css);
		if (t == null) return null;
		return span(t, t.axis == "inline" || t.axis == "x", host.scrollArea(t.source), t.subject == null ? null : host.layout(t.subject), t.source == null ? null : host.layout(t.source));
	}

	// Where an animation is in its animation-range there, 0 to 1 (below, past it).
	public static function progress(s:Span, a:CssAnimationTiming):Float {
		var start = s.at(a.start, 0), end = s.at(a.end, 1);
		return end <= start ? (s.offset < start ? -1 : 2) : (s.offset - start) / (end - start);
	}

	// What animation-timeline's value is on el (pseudo: its ::before's or ::after's); null: none of that name.
	public static function find(el:Element, pseudo:Bool, terms:Array<CssTerm>, css:Element->Null<CssStyle>):Null<Timeline>
		return switch terms {
			case [Func("scroll", args)]:
				{source: args.exists(is("root")) ? null : args.exists(is("self")) ? root(el) : nearest(el, pseudo, axis(args), css), axis: axis(args)};
			case [Func("view", args)]: {source: nearest(el, false, axis(args), css), axis: axis(args), subject: el, inset: args.filter(t -> !t.match(Keyword("block" | "inline" | "x" | "y")))};
			case [Ident(name)]: named(el, name, css);
			case _: null;
		}

	static function is(word:String):CssTerm->Bool
		return t -> switch t {
			case Keyword(k): k == word;
			case _: false;
		}

	static function axis(terms:Array<CssTerm>):String {
		for (t in terms) switch t {
			case Keyword(k = "inline" | "x" | "y"): return k;
			case _:
		}
		return "block";
	}

	static function root(el:Element):Null<Element>
		return el == el.ownerDocument.documentElement ? null : el;

	static function named(el:Element, name:String, css:Element->Null<CssStyle>):Null<Timeline> {
		var at = el, found:Null<Element> = null;
		while (at != null) {
			if (declares(at, name, css)) {
				found = at;
				break;
			}
			// (a scope's own, or no other's; the document's where none is around)
			var up = helder.engine.dom.Slots.flatParentElement(at), scope = scopes(at, name, css);
			if (scope || up == null) {
				found = within(at, name, css);
				break;
			}
			at = up;
		}
		if (found == null) return null;
		var k = index(found, ScrollTimelineName, name, css);
		if (k >= 0) return {source: root(found), axis: axis(layer(found, ScrollTimelineAxis, k, css))};
		k = index(found, ViewTimelineName, name, css);
		var along = axis(layer(found, ViewTimelineAxis, k, css));
		return {source: nearest(found, false, along, css), axis: along, subject: found, inset: layer(found, ViewTimelineInset, k, css)};
	}

	static function scopes(el:Element, name:String, css:Element->Null<CssStyle>):Bool
		return terms(el, TimelineScope, css).exists(t -> t.match(Keyword("all")) || said(t, name));

	// (the last element in el that declares name, those in a scope of it aside)
	static function within(el:Element, name:String, css:Element->Null<CssStyle>):Null<Element> {
		var c = el.lastElementChild;
		while (c != null) {
			var scope = scopes(c, name, css), found = scope ? null : within(c, name, css) ?? (declares(c, name, css) ? c : null);
			if (found != null) return found;
			c = c.previousElementSibling;
		}
		return null;
	}

	static function declares(el:Element, name:String, css:Element->Null<CssStyle>):Bool
		return index(el, ScrollTimelineName, name, css) >= 0 || index(el, ViewTimelineName, name, css) >= 0;

	static function index(el:Element, p:CssProperty, name:String, css:Element->Null<CssStyle>):Int {
		var list = CssText.layers(terms(el, p, css)), k = list.length;
		while (--k >= 0) if (said(list[k][0], name)) return k;
		return -1;
	}

	static function said(t:CssTerm, name:String):Bool
		return switch t {
			case Ident(n): n == name;
			case _: false;
		}

	static function terms(el:Element, p:CssProperty, css:Element->Null<CssStyle>):Array<CssTerm> {
		var s = css(el);
		return s == null ? [] : s.terms(p);
	}

	static function layer(el:Element, p:CssProperty, k:Int, css:Element->Null<CssStyle>):Array<CssTerm> {
		var list = CssText.layers(terms(el, p, css));
		return list.length == 0 ? [] : list[k % list.length];
	}

	// the container around el that scrolls on axis, by its containing blocks (null: the viewport; self: el may be it)
	public static function nearest(el:Element, self:Bool, axis:String, css:Element->Null<CssStyle>):Null<Element> {
		var d = el.ownerDocument, at:Null<Element> = el, out = false;
		while (at != null && at != d.documentElement) {
			var s = css(at);
			if (s != null) {
				var position = s.keyword(Position), held = position != "static" || !s.terms(Transform)[0].match(Keyword("none"));
				// (body's overflow is the viewport's, unless the root has its own)
				if ((at != el || self) && (!out || held) && scrolls(s, axis) && (at != d.body || scrolls(css(d.documentElement), axis))) return at;
				if (at != el || !self) {
					if (held) out = false;
					if (position == "fixed") return null;
					if (position == "absolute") out = true;
				}
			}
			at = helder.engine.dom.Slots.flatParentElement(at);
		}
		return null;
	}

	static function scrolls(s:Null<CssStyle>, axis:String):Bool {
		if (s == null || s.text("display") == "inline" || s.text("display") == "contents") return false;
		var o = s.keyword(axis == "x" || axis == "inline" ? OverflowX : OverflowY);
		return o != "visible" && o != "clip";
	}

	// A timeline in pixels from its scroller's area (DocumentHost.scrollArea), its subject's layout and its source's
	// (DocumentHost.layout; the viewport's null); null: nothing to scroll, or no boxes.
	public static function span(t:Timeline, across:Bool, area:Null<Array<Float>>, box:Null<Array<Float>>, port:Null<Array<Float>>):Null<Span> {
		var k = across ? 0 : 1;
		if (area == null || t.subject == null && area[6] == 0) return null;
		var max = area[2 + k] - area[k], size = area[k], offset = Math.abs(area[4 + k]);
		if (max <= 0) return null;
		if (t.subject == null) return {offset: offset, max: max, enters: 0, entered: Math.NaN, leaves: max, left: max};
		if (box == null || t.source != null && port == null) return null;
		var from = box[k] - (port == null ? 0 : port[k] + port[across ? 7 : 4]);
		var top = t.inset.length == 0 ? 0.0 : length(t.inset[0], size), bottom = t.inset.length < 2 ? top : length(t.inset[1], size);
		var enters = from - size + bottom, leaves = from - top;
		return {offset: offset, max: max, enters: enters, entered: enters + box[2 + k], leaves: leaves, left: leaves + box[2 + k]};
	}

	// Keyframes with those in a timeline's range at their offsets from start to end (s null: those left out).
	public static function resolve(frames:CssAnimationFrames, s:Null<Span>, start:Float, end:Float):CssAnimationFrames {
		var out = new CssAnimationFrames();
		for (id => list in frames) {
			var made:Array<CssAnimationFrame> = [];
			for (f in list) {
				var at = f.range == null ? f.offset : s == null ? Math.NaN : s.share([Keyword(f.range), Percentage(f.offset * 100)], start, end);
				if (Math.isNaN(at)) continue;
				var k = made.length;
				while (k > 0 && made[k - 1].offset > at) k--;
				made.insert(k, {offset: at, value: f.value, easing: f.easing, composite: f.composite});
			}
			if (made.length > 0) out.set(id, made);
		}
		return out;
	}

	public static function length(t:CssTerm, basis:Float):Float {
		var v = CssLength.of([t])?.resolve(basis);
		return v == null || Math.isNaN(v) ? 0 : v;
	}
}
