package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import helder.engine.css.CssAnimation;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.css.CssTransition;
import helder.engine.dom.Element;

// One of an element's that runs (a transition, or an animation): begin, the clock's time at its local time 0;
// paused, the local time it stopped at, else -1; key, the same while it runs
@:structInit class Motion {
	public var key:{};
	public var el:Element;
	public var base:CssStyle;
	public var begin:Float;
	public var paused:Float;
	public var transition:Null<CssTransitionStart> = null;
	public var animation:Null<CssAnimationTiming> = null;
}

// The cascade's styles in motion: CSS transitions (Transitions) eased from
// the cascade's style, CSS animations (Animations) over what they give, as
// the cascade sorts them (animations above the declarations, transitions
// above both: an animation's values start no transition), a script's own
// animations (scripted) over them. A view's (DocumentView.motions, the open
// world's: HtmlOpen).
class Motions implements DocumentView.DocumentMotion {
	// a script's animations (Element.animate: helder.js.dom's Animations): an element's values now, over its style
	// (null: none)
	public static var scripted:Null<(Element, CssStyle) -> Null<Map<Int, Array<CssTerm>>>> = null;
	// (a document laid out again: where a script's scroll timelines are)
	public static var laid:Null<helder.engine.dom.Document->Void> = null;

	final view:DocumentView;
	final transitions:Transitions;
	final animations:Animations;
	// (what an animating element's transitions were given last: its style before its animations)
	final under = new ObjectMap<Element, BoxStyle>();
	var underCount = 0;
	// (what a script animates: its style under it, the one shown, whether only opacity and transforms move)
	final scripts = new ObjectMap<Element, {base:BoxStyle, now:BoxStyle, alone:Bool}>();
	var scriptsCount = 0;

	public function new(view:DocumentView) {
		this.view = view;
		transitions = new Transitions(view);
		animations = new Animations(view);
	}

	public function shown(el:Element):Null<BoxStyle> {
		var s = scriptsCount == 0 ? null : scripts.get(el);
		return s != null ? s.now : animations.shown(el) ?? transitions.shown(el);
	}

	public function styled(el:Element, now:BoxStyle):BoxStyle
		return animated(el, now, script(el, animations.styled(el, now)));

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var prev = transitions.shown(el) ?? (underCount == 0 ? null : under.get(el)) ?? old;
		var eased = transitions.restyled(el, prev, now);
		return animated(el, eased, script(el, animations.restyled(el, old, eased)));
	}

	public function promoted(el:Element):Bool {
		var s = scriptsCount == 0 ? null : scripts.get(el);
		return s != null && s.alone || transitions.promoted(el) || animations.promoted(el);
	}

	public function laidOut() {
		animations.laidOut();
		if (laid != null) laid(view.document);
	}

	// every transition and animation that runs
	public function running():Array<Motion>
		return transitions.list().concat(animations.list());

	public function styles():CssStyles
		return (cast view.styles : CascadeStyles).css;

	// el's scripted values changed (a frame of theirs, or their end): its layer moved alone, else styled again
	public function move(el:Element) {
		if (!el.isConnected) {
			if (scriptsCount > 0 && scripts.remove(el)) scriptsCount--;
			return;
		}
		var s = scriptsCount == 0 ? null : scripts.get(el);
		if (s == null) {
			// (not styled yet: asked as its boxes are made)
			var now = shown(el) ?? view.styles?.cached(el);
			if (now == null) return;
			scriptsCount++;
			scripts.set(el, {base: now, now: now, alone: false});
		} else if (s.alone) {
			var values = scripted(el, s.base.css);
			if (values != null && composited(values)) {
				s.now = new CssBoxStyle(s.base.css.with(values));
				if (view.composite(el, s.now)) return;
			}
		}
		view.restyleLater(el);
	}

	function script(el:Element, s:BoxStyle):BoxStyle {
		if (scripted == null || s.css == null || s.anonymous) return s;
		var values = scripted(el, s.css);
		if (values == null) {
			if (scriptsCount > 0 && scripts.remove(el)) scriptsCount--;
			return s;
		}
		var now = new CssBoxStyle(s.css.with(values));
		if (!scripts.exists(el)) scriptsCount++;
		scripts.set(el, {base: s, now: now, alone: composited(values)});
		return now;
	}

	static function composited(values:Map<Int, Array<CssTerm>>):Bool {
		for (id in values.keys()) if ((cast helder.engine.css.CssProperties.impact(cast id) : Int) != (cast helder.engine.css.CssProperties.CssImpact.Composite : Int)) return false;
		return true;
	}

	function animated(el:Element, under:BoxStyle, shown:BoxStyle):BoxStyle {
		if (shown != under) {
			if (!this.under.exists(el)) underCount++;
			this.under.set(el, under);
		} else if (underCount > 0 && this.under.remove(el)) underCount--;
		return shown;
	}
}
