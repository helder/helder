package helder.engine.css;

import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;

// An animation an element's style names (Animations 1 §4): its @keyframes
// name and the animation-* values at its index (each list repeated as the
// names' is long); duration and delay in seconds, iterations infinity for
// infinite.
@:structInit class CssAnimationTiming {
	public var name:String;
	public var duration:Float;
	public var auto:Bool;
	public var delay:Float;
	public var iterations:Float;
	public var direction:String;
	public var fill:String;
	public var paused:Bool;
	public var easing:CssEasing;
	public var composite:String;
	// (what drives it instead of time, animation-timeline's value, and where its range starts and ends there: null:
	// the document's. Its times are then shares of the range, an auto duration all of it)
	public var timeline:Null<Array<CssTerm>>;
	public var start:Array<CssTerm>;
	public var end:Array<CssTerm>;
}

// An animation's keyframes as an element computes them (CssStyles.keyframed):
// the properties they animate and, for each, its keyframes in offset order,
// each one's computed value and the easing from it (null: the animation's).
typedef CssAnimationFrames = Map<Int, Array<CssAnimationFrame>>;

@:structInit class CssAnimationFrame {
	public var offset:Float;
	public var value:Array<CssTerm>;
	public var easing:Null<CssEasing>;
	public var composite:Null<String> = null;
	// (the timeline's range its offset is in: "entry"; null: the animation's own)
	public var range:Null<String> = null;
}

// CSS animations' model (Animations 1, Web Animations 1 §4): the
// animations a style names, where one is at a local time (its phase,
// iteration and directed progress, fill-mode holding it before and after
// its active interval) and the values its keyframes give there, a missing
// 0% or 100% the underlying style's. No clock: what drives them
// (helder.engine.ui's Animations) asks at a time.
//
//   for (a in CssAnimation.of(style)) {
//     var p = CssAnimation.progress(a, 0.5);  // half a second in; null: no effect
//     if (p != null) CssAnimation.apply(frames, style, p, a.easing, values);
//   }
class CssAnimation {
	public static inline var BEFORE = 0;
	public static inline var ACTIVE = 1;
	public static inline var AFTER = 2;

	public static function of(style:CssStyle):Array<CssAnimationTiming> {
		var names = CssText.layers(style.terms(AnimationName));
		if (names.length == 1 && names[0].length == 1 && names[0][0].match(Keyword("none"))) return [];
		var durations = CssText.layers(style.terms(AnimationDuration)), delays = CssText.layers(style.terms(AnimationDelay)),
			counts = CssText.layers(style.terms(AnimationIterationCount)), directions = CssText.layers(style.terms(AnimationDirection)),
			fills = CssText.layers(style.terms(AnimationFillMode)), states = CssText.layers(style.terms(AnimationPlayState)),
			easings = CssText.layers(style.terms(AnimationTimingFunction)), composites = CssText.layers(style.terms(AnimationComposition)),
			timelines = CssText.layers(style.terms(AnimationTimeline)), starts = CssText.layers(style.terms(AnimationRangeStart)),
			ends = CssText.layers(style.terms(AnimationRangeEnd));
		var out:Array<CssAnimationTiming> = [];
		for (k in 0...names.length) {
			var name = switch names[k] {
				case [Ident(n)] | [Str(n)]: n;
				case [Keyword(n)] if (n != "none"): n;
				case _: null;
			}
			if (name == null) continue;
			var timeline = at(timelines, k), driven = word(timeline, timeline.length == 0 ? "auto" : "") != "auto", auto = driven && word(at(durations, k), "") == "auto";
			var iterations = switch at(counts, k) {
				case [Keyword("infinite")]: driven ? 1 : Math.POSITIVE_INFINITY;
				case [Number(n, _)]: Math.max(0, n);
				case _: 1;
			}
			out.push({
				name: name,
				duration: auto ? (iterations == 0 ? 0 : 1 / iterations) : Math.max(0, seconds(at(durations, k))),
				auto: auto,
				delay: auto ? 0 : seconds(at(delays, k)),
				iterations: iterations,
				direction: word(at(directions, k), "normal"),
				fill: word(at(fills, k), "none"),
				paused: word(at(states, k), "running") == "paused",
				easing: CssEasing.of(at(easings, k)),
				composite: word(at(composites, k), "replace"),
				timeline: driven ? timeline : null,
				start: at(starts, k),
				end: at(ends, k)
			});
		}
		return out;
	}

	// Its phase at a local time (seconds since it started).
	public static function phase(a:CssAnimationTiming, time:Float):Int {
		if (time < a.delay) return BEFORE;
		return time >= a.delay + active(a) ? AFTER : ACTIVE;
	}

	// The iteration it is in at a local time (the last one after its end).
	public static function iteration(a:CssAnimationTiming, time:Float):Int {
		return switch phase(a, time) {
			case BEFORE: 0;
			case ACTIVE: Std.int(Math.min(Math.floor((time - a.delay) / a.duration), a.iterations - 1e-9));
			case _: a.iterations == Math.POSITIVE_INFINITY ? 0 : Std.int(Math.max(0, Math.ceil(a.iterations) - 1));
		}
	}

	// Its directed progress at a local time, 0 to 1 (Web Animations 1 §4.8): null where it has no effect, before or
	// after its active interval without a fill that holds it.
	public static function progress(a:CssAnimationTiming, time:Float):Null<Float> {
		var simple:Float;
		var it = iteration(a, time);
		switch phase(a, time) {
			case BEFORE:
				if (a.fill != "backwards" && a.fill != "both") return null;
				simple = 0;
			case ACTIVE:
				var overall = (time - a.delay) / a.duration;
				simple = overall - it;
			case _:
				if (a.fill != "forwards" && a.fill != "both") return null;
				var rest = a.iterations % 1;
				simple = a.iterations == Math.POSITIVE_INFINITY || rest == 0 && a.iterations > 0 ? 1 : rest;
		}
		var forwards = switch a.direction {
			case "reverse": false;
			case "alternate": it % 2 == 0;
			case "alternate-reverse": it % 2 != 0;
			case _: true;
		}
		return forwards ? simple : 1 - simple;
	}

	// Its active duration: every iteration's (infinity for infinite, 0 when its duration is).
	public static function active(a:CssAnimationTiming):Float
		return a.duration == 0 ? 0 : a.duration * a.iterations;

	// Its keyframes' values at a directed progress into values (later animations over earlier: the caller's
	// order): each property between the keyframes around it, eased by the first's easing (else easing),
	// interpolated, a discrete one flipping halfway; a missing 0% or 100% is the value under it (values' so far, else
	// base's), what a keyframe's composite (else composite) adds to or accumulates on.
	public static function apply(frames:CssAnimationFrames, base:CssStyle, progress:Float, easing:CssEasing, values:Map<Int, Array<CssTerm>>, composite = "replace") {
		for (id => list in frames) {
			var p:CssProperty = cast id, under = values.get(id) ?? CssTransition.resolved(base, p);
			function value(f:CssAnimationFrame):Array<CssTerm> {
				var c = f.composite ?? composite;
				return c == "replace" ? f.value : CssAdd.values(p, under, f.value, c == "accumulate");
			}
			var k = 0;
			while (k < list.length && list[k].offset <= progress) k++;
			var from = k == 0 ? null : list[k - 1], to = k == list.length ? null : list[k];
			var start = from == null ? 0 : from.offset, span = (to == null ? 1 : to.offset) - start;
			// (at a keyframe its own value, but where its easing has jumped already)
			var eased = to == null && start >= 1 ? 0 : (from?.easing ?? easing).at(span <= 0 ? 1 : (progress - start) / span);
			if (from != null && eased == 0 && (progress == start || start >= 1)) {
				values.set(id, value(from));
				continue;
			}
			var a = from == null ? under : value(from), b = to == null ? under : value(to);
			values.set(id, CssInterpolate.values(p, a, b, eased) ?? CssInterpolate.discrete(p, a, b, eased, true));
		}
	}

	// (whether keyframes animate only opacity and transforms: what the compositor moves alone)
	public static function composited(frames:CssAnimationFrames):Bool {
		for (id in frames.keys()) if ((cast CssProperties.impact(cast id) : Int) != (cast CssProperties.CssImpact.Composite : Int)) return false;
		return true;
	}

	static function at(list:Array<Array<CssTerm>>, k:Int):Array<CssTerm>
		return list.length == 0 ? [] : list[k % list.length];

	static function word(t:Array<CssTerm>, otherwise:String):String
		return switch t {
			case [Keyword(w)] | [Ident(w)]: w;
			case _: otherwise;
		}

	static function seconds(t:Array<CssTerm>):Float
		return switch t {
			case [Dimension(v, "s")]: v;
			case [Dimension(v, "ms")]: v / 1000;
			case _: 0;
		}
}
