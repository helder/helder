package helder.ui;

import haxe.ds.ObjectMap;
import helder.dom.Element;
import helder.dom.TransitionEvent;
import helder.ui.box.BoxStyle;
import helder.ui.box.DocumentView;
import helder.ui.box.DocumentView.DocumentMotion;

private typedef Easing = {property:String, begin:Float, duration:Float, delay:Float, easing:Array<Float>, started:Bool};

// CSS transitions in a closed world (compiled Styles: a CSS module's
// transition): an element restyled eases the properties Transition eases
// (colours, opacity, transform) from the style it showed to its new one
// on helder's motion clock (Resolve.eased); transitionrun, transitionstart,
// transitionend and transitioncancel fired at it. The cascade's are Transitions'.
@:access(helder.dom.EventTarget)
@:access(helder.dom.Event)
class CompiledTransitions implements DocumentMotion {
	final view:DocumentView;
	final running = new ObjectMap<Element, {from:BoxStyle, to:BoxStyle, items:Array<Easing>}>();
	final showing = new ObjectMap<Element, BoxStyle>();
	var ticking = false;

	public function new(view:DocumentView)
		this.view = view;

	public function shown(el:Element):Null<BoxStyle>
		return showing.get(el);

	// (its boxes made again: the style its transitions show)
	public function styled(el:Element, now:BoxStyle):BoxStyle
		return showing.get(el) ?? now;

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var s = ease(el, old, now);
		if (s != now) showing.set(el, s) else showing.remove(el);
		return s;
	}

	function ease(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		if (now.anonymous) return now;
		var r = running.get(el);
		if (r != null && r.to == now) return sample(el, r);
		var t = Clock.now, tr = Resolve.transitionOf(now);
		var items:Array<Easing> = [];
		if (tr != null) for (p in Transition.EASED) {
			if (!Resolve.differs(old, now, p)) continue;
			var timing = tr.timing(p);
			if (timing == null) continue;
			if (Clock.reducedMotion && !Transition.fades(p)) continue;
			items.push({property: p, begin: t, duration: timing.duration, delay: timing.delay, easing: timing.easing, started: false});
		}
		if (r != null) for (x in r.items) if (!Lambda.exists(items, i -> i.property == x.property)) fire(el, "transitioncancel", x, t);
		if (items.length == 0) {
			running.remove(el);
			return now;
		}
		for (x in items) fire(el, "transitionrun", x, t);
		r = {from: old, to: now, items: items};
		running.set(el, r);
		tick();
		return sample(el, r);
	}

	function sample(el:Element, r:{from:BoxStyle, to:BoxStyle, items:Array<Easing>}):BoxStyle {
		var t = Clock.now, at = new Map<String, Float>();
		for (x in r.items.copy()) {
			var since = t - x.begin;
			if (!x.started && since >= x.delay) {
				x.started = true;
				fire(el, "transitionstart", x, t);
			}
			if (since >= x.delay + x.duration) {
				r.items.remove(x);
				fire(el, "transitionend", x, t);
				continue;
			}
			at.set(x.property, since < x.delay ? 0.0 : Transition.ease(x.easing, (since - x.delay) / x.duration));
		}
		if (r.items.length == 0) {
			running.remove(el);
			return r.to;
		}
		return Resolve.eased(r.from, r.to, p -> at.get(p));
	}

	function tick() {
		if (ticking) return;
		ticking = true;
		Clock.add(_ -> {
			for (el in running.keys()) view.restyleLater(el);
			ticking = running.keys().hasNext();
			return ticking;
		});
	}

	static final NAMES = ["background" => "background-color", "color" => "color", "borderColor" => "border-color", "opacity" => "opacity",
		"transform" => "transform", "boxShadow" => "box-shadow"];

	function fire(el:Element, type:String, x:Easing, t:Float) {
		var e = new TransitionEvent(type, {bubbles: true, propertyName: NAMES.get(x.property) ?? x.property, elapsedTime: type == "transitionend" ? x.duration : 0.0});
		e.isTrusted = true;
		el.dispatch(e);
	}
}
