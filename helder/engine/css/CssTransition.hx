package helder.engine.css;

import helder.core.Color;

import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;
using StringTools;

// A transition that starts (Transitions 1 §3): its property, its ends
// (computed, currentcolor resolved), its duration and delay in seconds,
// its easing; discrete: a property that doesn't interpolate, its value
// flipping halfway (transition-behavior: allow-discrete).
@:structInit class CssTransitionStart {
	public var property:CssProperty;
	public var from:Array<CssTerm>;
	public var to:Array<CssTerm>;
	public var duration:Float;
	public var delay:Float;
	public var easing:CssEasing;
	public var discrete:Bool;
}

// Which properties of an element start transitions when its style
// changes (Transitions 1 §3, §4): the new style's transition-property
// list (all: every animatable longhand; a shorthand: its longhands; a
// name later in the list over one earlier), each with the duration,
// delay, timing function and behavior at its index (each list repeated),
// those whose combined duration is above 0, whose value changed, and that
// interpolate (or are discrete, with allow-discrete). No clock: what
// drives them (helder.engine.ui's motion) asks `value` at a time.
//
//   for (t in CssTransition.starts(before, after)) motion.start(t);
//   CssTransition.value(t, 0.25);  // the terms a quarter second in
class CssTransition {
	// (all's custom properties: the registered ones, what interpolates, and every one that differs where one may be discrete)
	static function customs(before:CssStyle, after:CssStyle, discrete:Bool):Array<Int> {
		if (before.customs == after.customs) return [];
		var names = [for (n in after.styles.registered.keys()) n];
		if (discrete) for (m in [before.customs, after.customs]) for (n in m.keys()) if (!names.contains(n)) names.push(n);
		return [for (n in names) if (before.customs.get(n) != after.customs.get(n)) CssProperties.custom(n, after.styles.registered.get(n)?.inherits ?? true)];
	}

	static var allAnimatable:Null<Array<Int>> = null;

	public static function starts(before:CssStyle, after:CssStyle):Array<CssTransitionStart> {
		if (before == after) return [];
		var names = after.terms(TransitionProperty);
		if (names.length == 1 && names[0].match(Keyword("none"))) return [];
		var durations = CssText.layers(after.terms(TransitionDuration)), delays = CssText.layers(after.terms(TransitionDelay));
		// (none lasts, as the initial 0s: no longhand looked at, every element restyled pays this)
		var longest = 0.0, latest = Math.NEGATIVE_INFINITY;
		for (d in durations) longest = Math.max(longest, seconds(d));
		for (d in delays) latest = Math.max(latest, seconds(d));
		if (longest + latest <= 0) return [];
		var lists = {
			names: CssText.layers(names),
			durations: durations,
			delays: delays,
			easings: CssText.layers(after.terms(TransitionTimingFunction)),
			behaviors: CssText.layers(after.terms(TransitionBehavior))
		};
		var sameColor = before.terms(Color) == after.terms(Color);
		var out:Array<CssTransitionStart> = [];
		inline function checkProp(p:CssProperty, duration:Float, delay:Float, k:Int) {
			if (Math.max(duration, 0) + delay <= 0) return;
			var rawBefore = before.terms(p), rawAfter = after.terms(p);
			if (rawBefore == rawAfter && (sameColor || (!usesCurrentColor(rawBefore) && p != OutlineColor))) return;
			var from = resolved(before, p), to = resolved(after, p);
			if (from == to || CssIntern.key(from) == CssIntern.key(to)) return;
			var discrete = CssInterpolate.values(p, from, to, 0.5) == null;
			var behavior = lists.behaviors[k % lists.behaviors.length];
			if (discrete && !(behavior.length == 1 && behavior[0].match(Keyword("allow-discrete")))) return;
			out.push({
				property: p,
				from: from,
				to: to,
				duration: Math.max(duration, 0),
				delay: delay,
				easing: CssEasing.of(lists.easings[k % lists.easings.length]),
				discrete: discrete
			});
		}
		if (lists.names.length == 1 && !word(lists.names[0])?.startsWith("--")) {
			var duration = seconds(lists.durations[0]), delay = seconds(lists.delays[0]);
			if (Math.max(duration, 0) + delay > 0) {
				for (id in longhands(lists.names[0])) checkProp(cast id, duration, delay, 0);
				if (word(lists.names[0]) == "all") for (id in customs(before, after, word(lists.behaviors[0]) == "allow-discrete")) checkProp(cast id, duration, delay, 0);
			}
			return out;
		}
		// (each longhand's index in the lists, the last naming it)
		var chosen = new Map<Int, Int>(), order = [];
		for (k in 0...lists.names.length) {
			var ids = longhands(lists.names[k]), name = word(lists.names[k]);
			if (name == "all") ids = ids.concat(customs(before, after, word(lists.behaviors[k % lists.behaviors.length]) == "allow-discrete"));
			else if (name != null && name.startsWith("--")) ids = [CssProperties.custom(name, after.styles.registered.get(name)?.inherits ?? true)];
			for (p in ids) {
				if (!chosen.exists(p)) order.push(p);
				chosen.set(p, k);
			}
		}
		for (id in order) {
			var p:CssProperty = cast id, k = chosen[id];
			checkProp(p, seconds(lists.durations[k % lists.durations.length]), seconds(lists.delays[k % lists.delays.length]), k);
		}
		return out;
	}

	static function usesCurrentColor(t:Array<CssTerm>):Bool {
		for (x in t) switch x {
			case Color(c) if (c.keyword == "currentcolor"): return true;
			case Func(_, args): if (usesCurrentColor(args)) return true;
			case _:
		}
		return false;
	}

	// The transition's value at a time since it started, in seconds: the
	// easing's output for its progress, interpolated (a discrete one's ends
	// flipping halfway).
	public static function value(t:CssTransitionStart, time:Float):Array<CssTerm> {
		var x = t.duration == 0 ? (time >= t.delay ? 1.0 : 0.0) : (time - t.delay) / t.duration;
		if (x < 0) return t.from;
		if (x >= 1) return t.to;
		var p = t.easing.at(x);
		if (t.discrete) return CssInterpolate.discrete(t.property, t.from, t.to, p);
		return CssInterpolate.values(t.property, t.from, t.to, p) ?? (p < 0.5 ? t.from : t.to);
	}

	// (a list item's longhands: all's animatable ones, a shorthand's, a name's own; none or a name not known, none)
	static function longhands(item:Array<CssTerm>):Array<Int> {
		var name = word(item);
		if (name == null || name == "none") return [];
		if (name == "all")
			return allAnimatable ?? (allAnimatable = [for (k in 0...CssProperties.COUNT) if (!CssProperties.logical(cast k) && CssProperties.animation(cast k) != 2) k]);
		var p = CssProperties.of(name);
		if (p != null) return CssProperties.animation(p) == 2 ? [] : [p];
		var d = CssGrammars.property(name);
		if (d == null) return [];
		if (d.alias != null) return longhands([Ident(d.alias)]);
		return [
			for (l in CssShorthands.longhands(name)) {
				var q = CssProperties.of(l);
				if (q != null && !CssProperties.logical(q) && CssProperties.animation(q) != 2) (q : Int);
			}
		];
	}

	static function word(item:Array<CssTerm>):Null<String>
		return switch item {
			case [Keyword(k)] | [Ident(k)]: k;
			case _: null;
		}

	// (a time in seconds)
	static function seconds(t:Array<CssTerm>):Float
		return switch t {
			case [Dimension(v, "s")]: v;
			case [Dimension(v, "ms")]: v / 1000;
			case _: 0;
		}

	// (the value as it transitions: currentcolor as the element's colour, a
	// logical property's physical one's)
	public static function resolved(s:CssStyle, p:CssProperty):Array<CssTerm> {
		var t = s.terms(p);
		// (outline-color's auto is currentcolor's, to interpolate)
		if (p == OutlineColor && t.length == 1 && t[0].match(Keyword("auto"))) return s.terms(Color);
		if (!usesCurrentColor(t)) return t;
		var current = s.terms(Color);
		var color = current.length == 1 ? current[0] : null;
		if (color == null) return t;
		return [for (x in t) switch x {
			case Color(c) if (c.keyword == "currentcolor"): color;
			case Func(f, args): Func(f, [for (a in args) switch a {
					case Color(c) if (c.keyword == "currentcolor"): color;
					case _: a;
				}]);
			case _: x;
		}];
	}
}
