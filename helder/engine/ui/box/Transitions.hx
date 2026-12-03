package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import helder.engine.css.CssProperties;
import helder.engine.css.CssStyle;
import helder.engine.css.CssTerm;
import helder.engine.css.CssTransition;
import helder.engine.dom.Element;
import helder.engine.dom.TransitionEvent;
import helder.engine.ui.Clock;

private typedef Running = {start:CssTransitionStart, begin:Float, started:Bool};

// CSS transitions (CSS Transitions 1) on helder's motion clock: an element
// styled again eases the properties its new style's transition-* name from
// their values then (CssTransition) to the new ones, its style each tick
// the new one with those values (CssStyle.with); transitionrun,
// transitionstart, transitionend and transitioncancel fired at it. A
// view's (DocumentView.motion), for the cascade's styles.
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
class Transitions implements DocumentView.DocumentMotion {
	final view:DocumentView;
	final running = new ObjectMap<Element, {base:CssStyle, items:Array<Running>}>();
	// (each running element's eased values now, of the properties its descendants inherit)
	final passing = new ObjectMap<Element, Map<Int, Array<CssTerm>>>();
	var ticking = false;

	public function new(view:DocumentView)
		this.view = view;

	final showing = new ObjectMap<Element, BoxStyle>();

	public function shown(el:Element):Null<BoxStyle>
		return showing.get(el);

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var s = inherit(el, ease(el, old, now));
		if (s != now) showing.set(el, s) else showing.remove(el);
		return s;
	}

	function ease(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var target = now.css;
		if (target == null || now.anonymous) return now;
		var r = running.get(el);
		// (the clock's tick: the same style asked again, sampled)
		if (r != null && r.base == target) return sample(el, r);
		var from = old.css;
		var starts = from == null ? [] : CssTransition.starts(from, target);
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
			var x = {start: s, begin: t, started: false};
			items.push(x);
			fire(el, "transitionrun", x, t);
		}
		if (items.length == 0) {
			running.remove(el);
			passing.remove(el);
			return now;
		}
		r = {base: target, items: items};
		running.set(el, r);
		tick();
		return sample(el, r);
	}

	// (an element under one whose inherited properties ease: those it inherits, its parent's eased values)
	function inherit(el:Element, s:BoxStyle):BoxStyle {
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
			values.set(x.start.property, CssTransition.value(x.start, since));
		}
		var down = new Map<Int, Array<CssTerm>>();
		for (k => v in values) if (CssProperties.inherits(cast k)) down.set(k, v);
		if (down.keys().hasNext()) passing.set(el, down) else passing.remove(el);
		if (r.items.length == 0) {
			running.remove(el);
			passing.remove(el);
			return new CssBoxStyle(r.base);
		}
		return new CssBoxStyle(r.base.with(values));
	}

	// (while any runs: its elements styled again each tick)
	function tick() {
		if (ticking) return;
		ticking = true;
		Clock.add(_ -> {
			for (el in running.keys()) view.restyleLater(el);
			ticking = running.keys().hasNext();
			return ticking;
		});
	}

	static function same(a:Array<CssTerm>, b:Array<CssTerm>):Bool
		return Std.string(a) == Std.string(b);

	function fire(el:Element, type:String, x:Running, t:Float) {
		var elapsed = type == "transitionend" ? x.start.duration : type == "transitioncancel" ? Math.max(0, t - x.begin - x.start.delay) : 0.0;
		var e = new TransitionEvent(type, {bubbles: true, cancelable: false, propertyName: CssProperties.name(x.start.property), elapsedTime: elapsed});
		e.isTrusted = true;
		el.dispatch(e);
	}
}
