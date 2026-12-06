package helder.engine.ui.box;

import haxe.ds.ObjectMap;
import helder.engine.dom.Element;

// The cascade's styles in motion: CSS transitions (Transitions) eased from
// the cascade's style, CSS animations (Animations) over what they give, as
// the cascade sorts them (animations above the declarations, transitions
// above both: an animation's values start no transition). A view's
// (DocumentView.motions, the open world's: HtmlOpen).
class Motions implements DocumentView.DocumentMotion {
	final transitions:Transitions;
	final animations:Animations;
	// (what an animating element's transitions were given last: its style before its animations)
	final under = new ObjectMap<Element, BoxStyle>();

	public function new(view:DocumentView) {
		transitions = new Transitions(view);
		animations = new Animations(view);
	}

	public function shown(el:Element):Null<BoxStyle>
		return animations.shown(el) ?? transitions.shown(el);

	public function styled(el:Element, now:BoxStyle):BoxStyle
		return animated(el, now, animations.styled(el, now));

	public function restyled(el:Element, old:BoxStyle, now:BoxStyle):BoxStyle {
		var eased = transitions.restyled(el, transitions.shown(el) ?? under.get(el) ?? old, now);
		return animated(el, eased, animations.restyled(el, old, eased));
	}

	public function promoted(el:Element):Bool
		return transitions.promoted(el) || animations.promoted(el);

	function animated(el:Element, under:BoxStyle, shown:BoxStyle):BoxStyle {
		if (shown != under) this.under.set(el, under) else this.under.remove(el);
		return shown;
	}
}
