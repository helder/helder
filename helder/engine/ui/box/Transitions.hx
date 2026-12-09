package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import helder.engine.css.CssProperties;
import helder.engine.css.CssStyle;
import helder.engine.css.CssTerm;
import helder.engine.css.CssTransition;
import helder.engine.dom.Element;
import helder.engine.dom.TransitionEvent;
import helder.engine.ui.Clock;

@:structInit private class Running {
	public var start:CssTransitionStart;
	public var begin:Float;
	public var started:Bool;
}

// CSS transitions (CSS Transitions 1) on helder's motion clock: an element
// styled again eases the properties its new style's transition-* name from
// their values then (CssTransition) to the new ones, its style each tick
// the new one with those values (CssStyle.with); transitionrun,
// transitionstart, transitionend and transitioncancel fired at it at the
// next tick. A view's (DocumentView.motion), for the cascade's styles.
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
class Transitions implements DocumentView.DocumentMotion {
	final view:DocumentView;
	final running = new ObjectMap<Element, {base:CssStyle, items:Array<Running>}>();
	var runningCount = 0;
	// (each running element's eased values now, of the properties its descendants inherit)
	final passing = new ObjectMap<Element, Map<Int, Array<CssTerm>>>();
	var passingCount = 0;
	var ticking = false;
	final events:Array<{el:Element, event:TransitionEvent}> = [];

	public function new(view:DocumentView)
		this.view = view;

	final showing = new ObjectMap<Element, BoxStyle>();
	var showingCount = 0;
	// (bounded cache of CssTransition.starts(from, target): identical restyles across many elements skip re-matching)
	final startsCache = new ObjectMap<CssStyle, ObjectMap<CssStyle, Array<CssTransitionStart>>>();
	var startsCacheCount = 0;

	function cachedStarts(from:CssStyle, target:CssStyle):Array<CssTransitionStart> {
		var inner = startsCache.get(from);
		if (inner != null) {
			var hit = inner.get(target);
			if (hit != null) return hit;
		}
		var res = CssTransition.starts(from, target);
		if (startsCacheCount >= 64) {
			startsCache.clear();
			startsCacheCount = 0;
			inner = null;
		}
		if (inner == null) startsCache.set(from, inner = new ObjectMap());
		inner.set(target, res);
		startsCacheCount++;
		return res;
	}

	public function shown(el:Element):Null<BoxStyle>
		return showingCount == 0 ? null : showing.get(el);

	public function styled(el:Element, now:BoxStyle):BoxStyle
		return now;

	public function promoted(el:Element):Bool {
		if (runningCount == 0) return false;
		var r = running.get(el);
		if (r != null) for (x in r.items) if (composited(x)) return true;
		return false;
	}

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var s = inherit(el, ease(el, old, now));
		if (s != now) {
			if (!showing.exists(el)) showingCount++;
			showing.set(el, s);
		} else if (showingCount > 0 && showing.remove(el)) showingCount--;
		return s;
	}

	public function laidOut() {}

	public function list():Array<Motions.Motion>
		return runningCount == 0 ? [] : [for (el => r in running) for (x in r.items) {key: x, el: el, base: r.base, begin: x.begin, paused: -1.0, transition: x.start}];

	function ease(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var target = now.css;
		if (target == null || now.anonymous) return now;
		var r = runningCount == 0 ? null : running.get(el);
		// (the clock's tick: the same style asked again, sampled)
		if (r != null && r.base == target) return sample(el, r);
		var from = old.css;
		if (r == null && from == target) return now;
		var starts = from == null ? NO_STARTS : cachedStarts(from, target);
		if (starts.length == 0 && r == null) return now;
		var items:Array<Running> = [];
		var t = Clock.now;
		if (r != null) for (x in r.items) {
			var again = Lambda.exists(starts, s -> s.property == x.start.property);
			// (one still heading where the new style is, and not started again: it runs on)
			if (!again && same(x.start.to, CssTransition.resolved(target, x.start.property))) items.push(x);
			else if (!again) fire(el, "transitioncancel", x, t);
		}
		for (s in starts) {
			for (x in (r == null ? [] : r.items)) if (x.start.property == s.property) fire(el, "transitioncancel", x, t);
			var x:Running = {start: s, begin: t, started: false};
			items.push(x);
			fire(el, "transitionrun", x, t);
		}
		if (items.length == 0) {
			if (running.remove(el)) runningCount--;
			if (passing.remove(el)) passingCount--;
			return now;
		}
		if (r == null) runningCount++;
		r = {base: target, items: items};
		running.set(el, r);
		tick();
		return sample(el, r);
	}

	// (an element under one whose inherited properties ease: those it inherits, its parent's eased values)
	function inherit(el:Element, s:BoxStyle):BoxStyle {
		if (passingCount == 0) return s;
		var css = s.css;
		if (css == null || s.anonymous) return s;
		var p = helder.engine.dom.Node.shadows == null ? el.parentElement : helder.engine.dom.Slots.flatParentElement(el);
		while (p != null && !passing.exists(p)) p = helder.engine.dom.Node.shadows == null ? p.parentElement : helder.engine.dom.Slots.flatParentElement(p);
		if (p == null) return s;
		var from = passing.get(p), target = running.get(p);
		if (target == null) return s;
		var values = new Map<Int, Array<CssTerm>>();
		for (k => v in from) if (same(css.terms(cast k), target.base.terms(cast k))) values.set(k, v);
		return values.keys().hasNext() ? new CssBoxStyle(css.with(values)) : s;
	}

	function sample(el:Element, r:{base:CssStyle, items:Array<Running>}):BoxStyle {
		var t = Clock.now, values = new Map<Int, Array<CssTerm>>();
		for (x in r.items.copy()) {
			var since = t - x.begin;
			if (!x.started && since >= x.start.delay) {
				x.started = true;
				fire(el, "transitionstart", x, t);
			}
			if (since >= x.start.delay + x.start.duration) {
				r.items.remove(x);
				fire(el, "transitionend", x, t);
				continue;
			}
			if (since < x.start.delay || (since == x.start.delay && x.start.duration > 0 && x.start.easing.at(0) == 0)) {
				values.set(x.start.property, x.start.from);
			} else {
				values.set(x.start.property, CssTransition.value(x.start, since));
			}
		}
		var down:Null<Map<Int, Array<CssTerm>>> = null;
		for (k => v in values) if (CssProperties.inherits(cast k)) {
			if (down == null) down = new Map<Int, Array<CssTerm>>();
			down.set(k, v);
		}
		if (down != null) {
			if (!passing.exists(el)) passingCount++;
			passing.set(el, down);
		} else if (passing.remove(el)) {
			passingCount--;
		}
		if (r.items.length == 0) {
			if (running.remove(el)) runningCount--;
			if (passing.remove(el)) passingCount--;
			return new CssBoxStyle(r.base);
		}
		return new CssBoxStyle(r.base.with(values));
	}

	// (while any runs: its elements styled again each tick, or where only
	// opacity and transforms run, their layers moved alone: DocumentView.composite)
	function tick() {
		if (ticking) return;
		ticking = true;
		Clock.add(_ -> {
			if (view.closed) return false;
			dispatch();
			for (el in [for (el in running.keys()) el]) if (!moved(el)) view.restyleLater(el);
			ticking = running.keys().hasNext() || events.length > 0;
			return ticking;
		});
	}

	// (el's values now shown by the compositor: its transitions all of
	// opacity and transforms, none ending this tick (the last restyle lets
	// its layer go), its style already shown)
	function moved(el:Element):Bool {
		var r = running.get(el);
		if (r == null || !showing.exists(el) || passing.exists(el)) return false;
		var t = Clock.now, ends = true;
		for (x in r.items) {
			if (!composited(x)) return false;
			if (t - x.begin < x.start.delay + x.start.duration) ends = false;
		}
		if (ends) return false;
		var now = sample(el, r);
		// (shown either way: a restyle where it can't be samples again at this time, the same values, no event twice)
		showing.set(el, now);
		return view.composite(el, now);
	}

	static inline function composited(x:Running):Bool
		return (cast CssProperties.impact(x.start.property) : Int) == (cast CssProperties.CssImpact.Composite : Int);

	static final NO_STARTS:Array<CssTransitionStart> = [];

	static function same(a:Array<CssTerm>, b:Array<CssTerm>):Bool
		return a == b || helder.engine.css.CssIntern.key(a) == helder.engine.css.CssIntern.key(b);

	function fire(el:Element, type:String, x:Running, t:Float) {
		var elapsed = type == "transitionend" ? x.start.duration : type == "transitioncancel" ? Math.max(0, t - x.begin - x.start.delay) : 0.0;
		var e = new TransitionEvent(type, {bubbles: true, cancelable: false, propertyName: CssProperties.name(x.start.property), elapsedTime: elapsed});
		e.isTrusted = true;
		events.push({el: el, event: e});
		tick();
	}

	// (the events queued since the last tick, fired: a listener's changes made good at the next update, not lost in
	// the middle of styling, as Google's sign-in's, which removes the view it slid away from at its transitionend)
	function dispatch() {
		if (events.length == 0) return;
		var due = events.copy();
		events.resize(0);
		for (e in due) e.el.dispatch(e.event);
	}
}
