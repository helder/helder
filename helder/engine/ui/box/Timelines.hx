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

	// a named range's start and end (null: unknown range name)
	public function range(name:String):Null<Array<Float>>
		return switch name {
			case "cover" | "normal": [enters, left];
			case "scroll": Math.isNaN(entered) ? [enters, left] : [0, max];
			case "contain": Math.isNaN(entered) ? null : [Math.min(entered, leaves), Math.max(entered, leaves)];
			case "entry": Math.isNaN(entered) ? null : [enters, Math.min(entered, leaves)];
			case "exit": Math.isNaN(entered) ? null : [Math.max(entered, leaves), left];
			case "entry-crossing": Math.isNaN(entered) ? null : [enters, entered];
			case "exit-crossing": Math.isNaN(entered) ? null : [leaves, left];
			case _: null;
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
		var r = range(name) ?? [enters, left];
		return r[0] + (at == null ? (r[1] - r[0]) * edge : Timelines.length(at, r[1] - r[0]));
	}
}

// Scroll-driven animations' timelines (Scroll Animations 1): scroll()'s and
// view()'s, those scroll-timeline-name and view-timeline-name name on an
// element around (or anywhere in a timeline-scope that has the name), read
// from the layout as it is. Elements' styles come from css, so that a
// document without a page has them too (helder.js.dom's Animations).
@:access(helder.engine.css.CssLength)
@:access(helder.engine.ui.PageHost)
@:access(helder.engine.ui.box.DocumentView)
class Timelines {
	// (headless DOM layout & style hooks for sticky view timelines when doc.host == null)
	public static var headlessLayout:Null<Element->Null<Array<Float>>> = null;
	public static var headlessStyle:Null<Element->Null<CssStyle>> = null;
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
		var sticks = stickyData(t.subject, t.source, k, port, size);
		if (sticks.length == 0) {
			var enters = from - size + bottom, leaves = from - top;
			return {offset: offset, max: max, enters: enters, entered: enters + box[2 + k], leaves: leaves, left: leaves + box[2 + k]};
		}
		// (undo layout's scroll=0 sticky shift to recover the subject's static flow position, then solve s - stuck(s) = target)
		var d0 = 0.0, maxPos = 0.0, maxNeg = 0.0;
		for (a in sticks) {
			d0 += helder.engine.ui.flow.Sticky.stuck(a, k, 0);
			var o = k * 8;
			maxNeg += Math.max(0, a[o] - a[o + 4]);
			maxPos += Math.max(0, a[o + 5] - (a[o] + a[o + 1]));
		}
		from -= d0;
		inline function stuck(s:Float):Float {
			var sum = 0.0;
			for (a in sticks) sum += helder.engine.ui.flow.Sticky.stuck(a, k, s);
			return sum;
		}
		function solve(target:Float, first:Bool):Float {
			var lo = target - maxNeg - 1, hi = target + maxPos + 1;
			for (_ in 0...60) {
				var mid = (lo + hi) * 0.5;
				if (first ? mid - stuck(mid) >= target : mid - stuck(mid) > target) hi = mid else lo = mid;
			}
			return first ? hi : lo;
		}
		var tEnters = from - size + bottom, tEntered = tEnters + box[2 + k], tLeaves = from - top, tLeft = tLeaves + box[2 + k];
		return {
			offset: offset,
			max: max,
			enters: solve(tEnters, true),
			entered: solve(tEntered, true),
			leaves: solve(tLeaves, false),
			left: solve(tLeft, false)
		};
	}

	// Sticky boxes along subject's ancestor chain whose scrollport is source (null: viewport) with a sticky inset on axis k.
	static function stickyData(subject:Element, source:Null<Element>, k:Int, port:Null<Array<Float>>, size:Float):Array<Array<Float>> {
		var host = subject.ownerDocument?.host;
		if (host != null && Std.isOfType(host, helder.engine.ui.PageHost)) {
			var ph:helder.engine.ui.PageHost = cast host;
			var view = ph.page.view;
			if (view == null || !view.sticky) return [];
			var sourceBox = source == null ? null : ph.firstBox(source);
			var out:Array<Array<Float>> = [], o = k * 8;
			var at:Null<Element> = subject;
			while (at != null && at != source) {
				var b = ph.firstBox(at);
				if (b != null) {
					var st = view.sticks.get(b);
					if (st != null && st.port == sourceBox && (!Math.isNaN(st.data[o + 6]) || !Math.isNaN(st.data[o + 7]))) out.push(st.data);
				}
				at = helder.engine.dom.Slots.flatParentElement(at);
			}
			return out;
		}
		if (headlessLayout == null || headlessStyle == null) return [];
		var startSide = k == 0 ? 3 : 0, endSide = k == 0 ? 1 : 2;
		var v0 = 0.0, v1 = size;
		if (source != null) {
			var sl = headlessLayout(source);
			if (sl != null) {
				v0 = sl[k] + sl[4 + startSide] + sl[8 + startSide];
				v1 = sl[k] + sl[2 + k] - sl[4 + endSide] - sl[8 + endSide];
			} else if (port != null) {
				v0 = port[k] + port[4 + startSide];
				v1 = v0 + size;
			}
		}
		var out:Array<Array<Float>> = [], at:Null<Element> = subject;
		while (at != null && at != source) {
			var cs = headlessStyle(at);
			if (cs != null && cs.keyword(Position) == "sticky") {
				var sStart = insetPx(cs, k == 0 ? Left : Top, v1 - v0);
				var sEnd = insetPx(cs, k == 0 ? Right : Bottom, v1 - v0);
				if (!Math.isNaN(sStart) || !Math.isNaN(sEnd)) {
					var elL = headlessLayout(at), par = helder.engine.dom.Slots.flatParentElement(at), parL = par == null ? null : headlessLayout(par);
					if (elL != null && parL != null) {
						var c0 = parL[k] + parL[4 + startSide] + parL[8 + startSide] + elL[12 + startSide];
						var c1 = parL[k] + parL[2 + k] - parL[4 + endSide] - parL[8 + endSide] - elL[12 + endSide];
						var cand = c0;
						var prev = at.previousElementSibling;
						while (prev != null) {
							var pcs = headlessStyle(prev);
							var ppos = pcs == null ? "static" : pcs.keyword(Position);
							var pdisp = pcs == null ? "block" : pcs.text("display");
							if (pdisp != "none" && ppos != "absolute" && ppos != "fixed") {
								var pl = headlessLayout(prev);
								if (pl != null) {
									cand = pl[k] + pl[2 + k] + pl[12 + endSide] + elL[12 + startSide];
									break;
								}
							}
							prev = prev.previousElementSibling;
						}
						var data = [for (_ in 0...16) 0.0], o = k * 8;
						data[o] = cand;
						data[o + 1] = elL[2 + k];
						data[o + 2] = v0;
						data[o + 3] = v1;
						data[o + 4] = c0;
						data[o + 5] = c1;
						data[o + 6] = sStart;
						data[o + 7] = sEnd;
						var d0 = helder.engine.ui.flow.Sticky.stuck(data, k, 0);
						if (Math.abs((cand + d0) - elL[k]) > 1.0) data[o] = elL[k];
						out.push(data);
					}
				}
			}
			at = helder.engine.dom.Slots.flatParentElement(at);
		}
		return out;
	}

	static function insetPx(s:CssStyle, p:CssProperty, basis:Float):Float {
		var l = CssLength.of(s.terms(p));
		if (l == null || l.is("auto")) return Math.NaN;
		return l.resolve(basis);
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
