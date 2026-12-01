package helder.ui.box;

import haxe.ds.ObjectMap;
import helder.css.CssEasing;
import helder.css.CssInterpolate;
import helder.css.CssProperties;
import helder.css.CssProperty;
import helder.css.CssSheet.CssKeyframes;
import helder.css.CssStyle;
import helder.css.CssStyles;
import helder.css.CssTerm;
import helder.css.CssText;
import helder.css.CssTransition;
import helder.dom.AnimationEvent;
import helder.dom.Element;
import helder.ui.Clock;

private typedef Frame = {offset:Float, values:Map<Int, Array<CssTerm>>, easing:Null<CssEasing>};

private typedef Playing = {
	name:String,
	rule:CssKeyframes,
	// (its keyframes computed on the element, for the style they were computed on)
	frames:Array<Frame>,
	on:Null<CssStyle>,
	duration:Float,
	delay:Float,
	count:Float,
	direction:String,
	fill:String,
	easing:CssEasing,
	begin:Float,
	// (the local time it holds while paused)
	held:Null<Float>,
	started:Bool,
	iteration:Int,
	done:Bool
}

// CSS animations (CSS Animations 1) on helder's motion clock, over a view's
// other motion (its transitions): an element whose style's animation-name
// names an @keyframes rule runs it from when it is first styled with it,
// by the timing model of Web Animations 1 §4 (its delay, iteration count,
// direction, fill mode, play state; each keyframe's segment eased by its
// own animation-timing-function, else the animation's), its keyframes'
// values (computed on the element, CssStyles.keyframe) interpolated over
// the style the cascade and its transitions give, a keyframe left out at
// 0% or 100% that style's value; animationstart, animationiteration,
// animationend and animationcancel fired at it. Not yet: pseudo-elements'
// animations, animation-composition (each animation replaces), timelines.
@:access(helder.dom.EventTarget)
@:access(helder.dom.Event)
class Animations implements DocumentView.DocumentMotion {
	final view:DocumentView;
	final next:Null<DocumentView.DocumentMotion>;
	final running = new ObjectMap<Element, Array<Playing>>();
	final showing = new ObjectMap<Element, BoxStyle>();
	// (each element's style without its animations: what its transitions saw)
	final under = new ObjectMap<Element, BoxStyle>();
	var ticking = false;

	public function new(view:DocumentView, ?next:DocumentView.DocumentMotion) {
		this.view = view;
		this.next = next;
	}

	public function shown(el:Element):Null<BoxStyle>
		return showing.get(el) ?? next?.shown(el);

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var base = next == null ? now : next.restyled(el, under.get(el) ?? next.shown(el) ?? old, now);
		return show(el, base);
	}

	public function styled(el:Element, now:BoxStyle):BoxStyle
		return show(el, next == null ? now : next.styled(el, now));

	function show(el:Element, base:BoxStyle):BoxStyle {
		var s = animate(el, base);
		if (s != base) {
			showing.set(el, s);
			under.set(el, base);
		} else {
			showing.remove(el);
			under.remove(el);
		}
		return s;
	}

	function animate(el:Element, s:BoxStyle):BoxStyle {
		var css = s.css;
		if (css == null || s.anonymous) return s;
		var cascade = Std.downcast((view.styles : Dynamic), CascadeStyles.CascadeBoxStyles)?.css;
		var list = running.get(el);
		var names = CssText.layers(css.terms(AnimationName));
		if (cascade == null || list == null && names.length == 1 && names[0].length == 1 && names[0][0].match(Keyword("none"))) return s;
		var t = Clock.now;
		var lists = {
			durations: CssText.layers(css.terms(AnimationDuration)),
			easings: CssText.layers(css.terms(AnimationTimingFunction)),
			delays: CssText.layers(css.terms(AnimationDelay)),
			counts: CssText.layers(css.terms(AnimationIterationCount)),
			directions: CssText.layers(css.terms(AnimationDirection)),
			fills: CssText.layers(css.terms(AnimationFillMode)),
			states: CssText.layers(css.terms(AnimationPlayState))
		};
		var was = list ?? [], now:Array<Playing> = [];
		for (k in 0...names.length) {
			var name = switch names[k] {
				case [Ident(n)] | [Str(n)]: n;
				case _: null;
			}
			var rule = name == null ? null : cascade.keyframes.get(name);
			if (rule == null) continue;
			inline function at<T>(l:Array<T>):T
				return l[k % l.length];
			// (the same name runs on, its timing as now given; another starts)
			var p = Lambda.find(was, x -> x.name == name && now.indexOf(x) < 0);
			if (p == null || p.rule != rule) p = {
				name: name,
				rule: rule,
				frames: [],
				on: null,
				duration: 0,
				delay: 0,
				count: 1,
				direction: "normal",
				fill: "none",
				easing: CssEasing.of([Keyword("ease")]),
				begin: t,
				held: null,
				started: false,
				iteration: 0,
				done: false
			};
			p.duration = seconds(at(lists.durations));
			p.delay = seconds(at(lists.delays));
			p.count = switch at(lists.counts) {
				case [Number(n, _)]: n;
				case _: Math.POSITIVE_INFINITY;
			}
			p.direction = word(at(lists.directions), "normal");
			p.fill = word(at(lists.fills), "none");
			p.easing = CssEasing.of(at(lists.easings));
			var paused = word(at(lists.states), "running") == "paused";
			if (paused && p.held == null) p.held = t - p.begin else if (!paused && p.held != null) {
				p.begin = t - p.held;
				p.held = null;
			}
			if (p.on != css) {
				p.frames = frames(cascade, el, rule);
				p.on = css;
			}
			now.push(p);
		}
		for (x in was) if (now.indexOf(x) < 0 && x.started && !x.done) fire(el, "animationcancel", x, Math.max(0, t - x.begin - x.delay));
		if (now.length == 0) {
			running.remove(el);
			return s;
		}
		running.set(el, now);
		var values = new Map<Int, Array<CssTerm>>(), active = false;
		for (p in now) {
			var at = sample(el, p, t);
			if (!p.done && p.held == null) active = true;
			if (at == null) continue;
			var at = at.progress;
			for (prop in props(p)) {
				var v = value(css, p, prop, at);
				if (v != null) values.set(prop, v);
			}
		}
		if (active) tick();
		return values.keys().hasNext() ? new CssBoxStyle(css.with(values)) : s;
	}

	// (where it is now: its progress in its iteration and its direction there; null: no effect, before or after it
	// and not filling; its events fired as it gets there)
	function sample(el:Element, p:Playing, t:Float):Null<{progress:Float}> {
		var local = p.held ?? t - p.begin, since = local - p.delay;
		var active = p.duration * p.count;
		if (p.duration == 0 || p.count == 0) active = 0;
		var phase = since < 0 ? -1 : since >= active ? 1 : 0;
		if (phase >= 0 && !p.started) {
			p.started = true;
			fire(el, "animationstart", p, p.delay < 0 ? -p.delay : 0.0);
		}
		var overall:Float, iteration:Int;
		switch phase {
			case -1:
				if (p.fill != "backwards" && p.fill != "both") return null;
				overall = 0;
				iteration = 0;
			case 0:
				overall = since / p.duration;
				iteration = Std.int(Math.ffloor(overall));
				if (iteration > p.iteration) {
					p.iteration = iteration;
					fire(el, "animationiteration", p, iteration * p.duration);
				}
			case _:
				if (!p.done) {
					p.done = true;
					fire(el, "animationend", p, active);
				}
				if (p.fill != "forwards" && p.fill != "both") return null;
				overall = p.count == Math.POSITIVE_INFINITY ? 1 : p.count;
				iteration = Std.int(Math.ffloor(overall));
				// (ending at a whole iteration: that iteration's end)
				if (overall == iteration && iteration > 0) iteration--;
		}
		var progress = Math.min(1, overall - iteration);
		var forwards = switch p.direction {
			case "reverse": false;
			case "alternate": iteration % 2 == 0;
			case "alternate-reverse": iteration % 2 == 1;
			case _: true;
		}
		return {progress: forwards ? progress : 1 - progress};
	}

	// (a property's value at a progress: between the keyframes around it, those left out at 0% and 100% the style's)
	function value(css:CssStyle, p:Playing, prop:Int, at:Float):Null<Array<CssTerm>> {
		var property:CssProperty = cast prop;
		var own = [for (f in p.frames) if (f.values.exists(prop)) f];
		if (own.length == 0) return null;
		var underlying = CssTransition.resolved(css, property);
		inline function of(f:Frame):Array<CssTerm>
			return CssTransition.resolve(css, property, f.values.get(prop));
		var stops:Array<{offset:Float, value:Array<CssTerm>, easing:CssEasing}> = [];
		if (own[0].offset > 0) stops.push({offset: 0, value: underlying, easing: p.easing});
		for (f in own) stops.push({offset: f.offset, value: of(f), easing: f.easing ?? p.easing});
		if (own[own.length - 1].offset < 1) stops.push({offset: 1, value: underlying, easing: p.easing});
		if (at >= 1) return stops[stops.length - 1].value;
		var k = 0;
		while (k + 2 < stops.length && stops[k + 1].offset <= at) k++;
		var a = stops[k], b = stops[k + 1];
		var local = b.offset == a.offset ? 1.0 : (at - a.offset) / (b.offset - a.offset);
		var eased = a.easing.at(local);
		return CssInterpolate.values(property, a.value, b.value, eased) ?? (eased < 0.5 ? a.value : b.value);
	}

	// (the properties its keyframes animate)
	static function props(p:Playing):Array<Int> {
		var out = [];
		for (f in p.frames) for (k in f.values.keys()) if (out.indexOf(k) < 0) out.push(k);
		return out;
	}

	// (its keyframes on the element, by offset: a keyframe at several offsets one at each; its
	// animation-timing-function the easing from it; properties that don't animate left out)
	static function frames(cascade:CssStyles, el:Element, rule:CssKeyframes):Array<Frame> {
		var out:Array<Frame> = [];
		for (f in rule.frames) {
			var values = helder.css.CssResolver.keyframe(cascade, el, f.declarations);
			var easing = values.exists(AnimationTimingFunction) ? CssEasing.of(CssText.layers(values.get(AnimationTimingFunction))[0]) : null;
			for (k in [for (k in values.keys()) k]) if (CssProperties.animation(cast k) == 2) values.remove(k);
			for (o in f.offsets) out.push({offset: o, values: values, easing: easing});
		}
		haxe.ds.ArraySort.sort(out, (a, b) -> a.offset < b.offset ? -1 : a.offset > b.offset ? 1 : 0);
		return out;
	}

	// (while any runs: its elements styled again each tick)
	function tick() {
		if (ticking) return;
		ticking = true;
		Clock.add(_ -> {
			var any = false;
			for (el in running.keys()) for (p in running.get(el)) if (!p.done && p.held == null) {
				view.restyleLater(el);
				any = true;
				break;
			}
			ticking = any;
			return any;
		});
	}

	static function word(t:Array<CssTerm>, otherwise:String):String
		return switch t {
			case [Keyword(k)]: k;
			case _: otherwise;
		}

	static function seconds(t:Array<CssTerm>):Float
		return switch t {
			case [Dimension(v, "s")]: v;
			case [Dimension(v, "ms")]: v / 1000;
			case _: 0;
		}

	function fire(el:Element, type:String, p:Playing, elapsed:Float) {
		var e = new AnimationEvent(type, {bubbles: true, cancelable: false, animationName: p.name, elapsedTime: elapsed});
		e.isTrusted = true;
		el.dispatch(e);
	}
}
