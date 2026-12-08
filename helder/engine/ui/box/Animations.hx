package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import helder.engine.css.CssAnimation;
import helder.engine.css.CssStyle;
import helder.engine.css.CssTerm;
import helder.engine.dom.AnimationEvent;
import helder.engine.dom.Element;
import helder.engine.ui.Clock;

@:structInit private class Running {
	public var timing:CssAnimationTiming;
	// (the clock's time at its local time 0; paused: the local time it stopped at, else -1)
	public var begin:Float;
	public var paused:Float;
	public var frames:Null<CssAnimationFrames>;
	// (the phase and iteration it was last seen in: -1 not yet)
	public var phase:Int;
	public var iteration:Int;
	// (one a timeline drives: its local time there; null: no effect, the timeline not active or not read yet)
	public var at:Null<Float> = null;
	// (its keyframes where some are in a timeline's range: frames has them where it is now)
	public var ranged:Null<CssAnimationFrames> = null;
}

@:structInit private class Animated {
	public var base:CssStyle;
	public var items:Array<Running>;
}

// CSS animations (CSS Animations 1) on helder's motion clock: the
// animations an element's style names (CssAnimation) run from when it is
// first styled with them, by name (one named again keeps its time, its
// timing taken anew; play-state pauses its time), their keyframes computed
// over its style (CssStyles.keyframed) and its style each tick that style
// with their values (later names over earlier ones); fill-mode holding them
// before and after. Where they move only opacity and transforms, the
// compositor moves its layer alone (DocumentView.composite), nothing
// styled, laid out or ordered again. animationstart, animationiteration,
// animationend and animationcancel are fired at the next tick. Those a
// scroll timeline drives (Timelines) are asked where they are after a
// scroll or a layout, not each tick.
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
class Animations implements DocumentView.DocumentMotion {
	final view:DocumentView;
	final running = new ObjectMap<Element, Animated>();
	final showing = new ObjectMap<Element, BoxStyle>();
	final events:Array<{el:Element, event:AnimationEvent}> = [];
	var runningCount = 0;
	var showingCount = 0;
	var ticking = false;

	public function new(view:DocumentView)
		this.view = view;

	public function shown(el:Element):Null<BoxStyle>
		return showingCount == 0 ? null : showing.get(el);

	public function styled(el:Element, now:BoxStyle):BoxStyle
		return animate(el, now);

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle
		return animate(el, now);

	public function promoted(el:Element):Bool {
		if (runningCount == 0) return false;
		var a = running.get(el);
		if (a == null) return false;
		var any = false;
		for (x in a.items) if (moving(x) || x.timing.timeline != null && x.at != null) {
			if (!CssAnimation.composited(x.frames)) return false;
			any = true;
		}
		return any;
	}

	public function list():Array<Motions.Motion>
		return runningCount == 0 ? [] : [for (el => a in running) for (x in a.items) if (x.frames != null && el.isConnected) {key: x, el: el, base: a.base, begin: x.begin, paused: x.paused, animation: x.timing}];

	function animate(el:Element, now:BoxStyle):BoxStyle {
		var css = now.css;
		if (css == null || now.anonymous) return now;
		var a = runningCount == 0 ? null : running.get(el);
		// (none named, none running: what nearly every element is, nothing more asked)
		if (a == null) {
			var cb = Std.downcast(now, CssBoxStyle);
			if (cb != null && cb.counterFlags >= 0 && (cb.counterFlags & 16) == 0) return now;
			var names = css.terms(AnimationName);
			if (names.length == 1 && names[0].match(Keyword("none"))) return now;
		}
		var t = Clock.now;
		if (a == null || a.base != css) a = named(el, a, css, t);
		if (a == null) {
			if (showingCount > 0 && showing.remove(el)) showingCount--;
			return now;
		}
		var s = sample(el, a, now, t);
		if (s != now) {
			if (!showing.exists(el)) showingCount++;
			showing.set(el, s);
		} else if (showingCount > 0 && showing.remove(el)) showingCount--;
		if (Lambda.exists(a.items, moving)) tick();
		if (Lambda.exists(a.items, x -> x.timing.timeline != null)) drive();
		return s;
	}

	var driven = false;
	var asked = false;
	var epoch = -1;

	// (from the first element a timeline drives: where each is read again after a scroll)
	function drive() {
		if (!driven) {
			driven = true;
			view.document.addEventListener("scroll", _ -> scrolled(), {capture: true, passive: true});
		}
		if (epoch != view.layoutEpoch) scrolled();
	}

	// the layout made again
	public function laidOut()
		if (driven && epoch != view.layoutEpoch) scrolled();

	function scrolled() {
		if (asked || view.closed) return;
		asked = true;
		Clock.add(_ -> {
			asked = false;
			if (view.closed || view.styles == null) return false;
			epoch = view.layoutEpoch;
			for (el in [for (el in running.keys()) el]) {
				var a = running.get(el), changed = false;
				if (!el.isConnected) continue;
				for (x in a.items) if (x.timing.timeline != null && x.paused < 0) {
					var s = Timelines.of(view, el, x.timing), p = s == null ? null : Timelines.progress(s, x.timing), all = x.timing.delay + CssAnimation.active(x.timing);
					// (at its very end still in it)
					var at = p == null ? null : p == 1 ? all * (1 - 1e-9) : p * (all <= 0 ? 1 : all);
					if (at != x.at) changed = true;
					if (x.ranged != null && s != null) x.frames = Timelines.resolve(x.ranged, s, s.at(x.timing.start, 0), s.at(x.timing.end, 1));
					x.at = at;
				}
				if (changed && !moved(el, a)) view.restyleLater(el);
			}
			return false;
		});
	}

	// (the animations css names, those running already by their name: their time kept, their timing and keyframes
	// taken anew; those no longer named cancelled)
	function named(el:Element, a:Null<Animated>, css:CssStyle, t:Float):Null<Animated> {
		var was = a == null ? [] : a.items.copy(), items = [];
		var cascade = Std.downcast(view.styles, CascadeStyles);
		for (timing in CssAnimation.of(css)) {
			var k = 0;
			while (k < was.length && was[k].timing.name != timing.name) k++;
			var x:Running = k < was.length ? was.splice(k, 1)[0] : {timing: timing, begin: t, paused: -1, frames: null, phase: -1, iteration: 0};
			if ((timing.timeline == null) != (x.timing.timeline == null)) {
				x.begin = t;
				x.at = null;
			}
			if (timing.paused && x.paused < 0) x.paused = t - x.begin;
			else if (!timing.paused && x.paused >= 0) {
				x.begin = t - x.paused;
				x.paused = -1;
			}
			x.timing = timing;
			x.frames = cascade == null ? null : cascade.css.keyframed(el, timing.name, css);
			x.ranged = x.frames != null && Lambda.exists(x.frames, l -> Lambda.exists(l, f -> f.range != null)) ? x.frames : null;
			if (x.ranged != null) {
				var s = timing.timeline == null || epoch < 0 ? null : Timelines.of(view, el, timing);
				x.frames = Timelines.resolve(x.ranged, s, s == null ? 0 : s.at(timing.start, 0), s == null ? 0 : s.at(timing.end, 1));
			}
			items.push(x);
		}
		for (x in was) if (x.phase == CssAnimation.ACTIVE || x.phase == CssAnimation.BEFORE) fire(el, "animationcancel", x, t);
		if (items.length == 0) {
			if (running.remove(el)) runningCount--;
			return null;
		}
		var made:Animated = {base: css, items: items};
		if (!running.exists(el)) runningCount++;
		running.set(el, made);
		return made;
	}

	// (its style at time t: the base with every animation's values, events for the phases and iterations entered)
	function sample(el:Element, a:Animated, now:BoxStyle, t:Float):BoxStyle {
		var values = new Map<Int, Array<CssTerm>>();
		for (x in a.items) {
			if (x.frames == null || x.timing.timeline != null && x.at == null) continue;
			var local = local(x, t);
			seen(el, x, local, t);
			var p = CssAnimation.progress(x.timing, local);
			if (p != null) CssAnimation.apply(x.frames, a.base, p, x.timing.easing, values, x.timing.composite);
		}
		if (!values.keys().hasNext()) return now.css == a.base ? now : new CssBoxStyle(a.base);
		return new CssBoxStyle(a.base.with(values));
	}

	static inline function local(x:Running, t:Float):Float
		return x.timing.timeline != null ? x.at ?? 0.0 : x.paused >= 0 ? x.paused : t - x.begin;

	// (one whose values change with time: keyframes, not paused, not settled after its end)
	static function moving(x:Running):Bool
		return x.frames != null && x.timing.timeline == null && x.paused < 0 && x.phase != CssAnimation.AFTER;

	// (the events for the phase and iteration it is in now, against those it was last seen in)
	function seen(el:Element, x:Running, local:Float, t:Float) {
		var phase = CssAnimation.phase(x.timing, local), it = CssAnimation.iteration(x.timing, local);
		var was = x.phase;
		if (phase == was && it == x.iteration) return;
		if (phase != CssAnimation.BEFORE && (was == -1 || was == CssAnimation.BEFORE)) fire(el, "animationstart", x, t);
		if (phase == CssAnimation.ACTIVE && was == CssAnimation.ACTIVE && it != x.iteration) fire(el, "animationiteration", x, t, it);
		if (phase == CssAnimation.AFTER && was != CssAnimation.AFTER) fire(el, "animationend", x, t);
		x.phase = phase;
		x.iteration = it;
	}

	// (while any moves: its elements styled again each tick, or where only opacity and transforms move, their
	// layers moved alone: DocumentView.composite)
	function tick() {
		if (ticking) return;
		ticking = true;
		Clock.add(_ -> {
			if (view.closed) return false;
			dispatch();
			var any = false;
			for (el in [for (el in running.keys()) el]) {
				var a = running.get(el);
				if (!el.isConnected) {
					for (x in a.items) if (moving(x)) fire(el, "animationcancel", x, Clock.now);
					if (running.remove(el)) runningCount--;
					if (showing.remove(el)) showingCount--;
					continue;
				}
				if (!Lambda.exists(a.items, moving)) continue;
				any = true;
				if (!moved(el, a)) view.restyleLater(el);
			}
			ticking = any;
			if (!any && events.length > 0) dispatch();
			return ticking;
		});
	}

	// (el's values now shown by the compositor: its moving animations all of opacity and transforms, none entering
	// another phase or iteration this tick (a restyle fires their events, lets its layer go at the end), its style
	// already shown)
	function moved(el:Element, a:Animated):Bool {
		if (!promoted(el)) return false;
		var t = Clock.now, shown = showing.get(el);
		// (no box of its own, an inline <svg>'s shapes, drawn as the cascade styled them: nothing to draw again,
		// its values kept for what asks)
		if (view.boxesOf(el).length == 0) {
			var base = new CssBoxStyle(a.base), now = sample(el, a, base, t);
			if (now != base) {
				if (!showing.exists(el)) showingCount++;
				showing.set(el, now);
			} else if (showing.remove(el)) showingCount--;
			return true;
		}
		if (shown == null) return false;
		for (x in a.items) if (x.frames != null) {
			var local = local(x, t);
			if (CssAnimation.phase(x.timing, local) != x.phase || CssAnimation.iteration(x.timing, local) != x.iteration) return false;
		}
		var now = sample(el, a, shown, t);
		showing.set(el, now);
		return view.composite(el, now);
	}

	function fire(el:Element, type:String, x:Running, t:Float, ?iteration:Int) {
		var d = x.timing.duration, active = CssAnimation.active(x.timing);
		var elapsed = switch type {
			case "animationstart": Math.min(Math.max(-x.timing.delay, 0), active);
			case "animationiteration": (iteration ?? 0) * d;
			case "animationend": active;
			case _: Math.max(0, Math.min(local(x, t) - x.timing.delay, active));
		}
		var e = new AnimationEvent(type, {bubbles: true, cancelable: false, animationName: x.timing.name, elapsedTime: elapsed});
		e.isTrusted = true;
		events.push({el: el, event: e});
		tick();
	}

	// (the events queued since the last tick, fired: a listener's changes made good at the next update, not in the
	// middle of styling or of making boxes)
	function dispatch() {
		if (events.length == 0) return;
		var due = events.copy();
		events.resize(0);
		for (e in due) e.el.dispatch(e.event);
	}
}
