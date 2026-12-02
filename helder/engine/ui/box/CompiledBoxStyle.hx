package helder.engine.ui.box;

import haxe.ds.IntMap;
import helder.engine.css.CssProperties;
import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;

// A box's style in a closed world (CompiledStyles): each property's
// computed terms the element's own where its rules set them (computed
// when the program was built, or when it ran where they read the
// element), its parent's for the rest that inherit, the initial ones for
// the rest (CssInitial's, computed when built); read into the box's parts
// by ComputedBoxStyle, as the cascade's are. One for each distinct set of
// rules under each parent's.
class CompiledBoxStyle extends ComputedBoxStyle {
	final own:IntMap<Array<CssTerm>>;
	final parent:Null<CompiledBoxStyle>;
	// (display before blockification, where it was: CompiledStyles')
	@:allow(helder.engine.ui, helder.platform) var original:Null<Array<CssTerm>> = null;

	public function new(own:IntMap<Array<CssTerm>>, parent:Null<CompiledBoxStyle>, anonymous = false) {
		super(anonymous);
		this.own = own;
		this.parent = parent;
	}

	// a property's computed terms
	public function get(p:CssProperty):Array<CssTerm> {
		var v = own.get(p);
		if (v != null) return v;
		if (parent != null && CssProperties.inherits(p)) return parent.get(p);
		return initial(p);
	}

	// (CssInitial's, once each)
	static final initials = new IntMap<Array<CssTerm>>();

	public static function initial(p:CssProperty):Array<CssTerm> {
		var v = initials.get(p);
		if (v == null) initials.set(p, v = helder.engine.css.CssInitial.computed(CssProperties.name(p)) ?? []);
		return v;
	}

	override function value(id:Int):Array<CssTerm>
		return get(cast id);

	public inline function fontSize():Float
		return fontSizePx();

	public inline function lineHeight():Null<Float>
		return lineHeightPx();

	override function originalDisplayValue():helder.engine.css.CssDisplay
		return original == null ? displayValue() : @:privateAccess helder.engine.css.CssDisplay.of(original);

	override function fontSizePx():Float
		return switch get(FontSize) {
			case [Dimension(v, _)]: v;
			case _: 16;
		}

	override function lineHeightPx():Null<Float>
		return switch get(LineHeight) {
			case [Dimension(v, _)]: v;
			case [Number(n, _)]: n * fontSizePx();
			case _: null;
		}

	// (an anonymous box's: from the same values)
	public function sameAs(other:CompiledBoxStyle):Bool
		return own == other.own && parent == other.parent;

	// (an anonymous box's style from its parent's next one, a table part's display kept)
	public function restyled(next:CompiledBoxStyle):CompiledBoxStyle {
		var s = new CompiledBoxStyle(next.own, next.parent, true);
		if (displayRead) {
			s.displayRead = true;
			s.displayNone = displayNone;
			s.displayContents = displayContents;
			s.displayList = displayList;
			s.displayOuter = displayOuter;
			s.displayInner = displayInner;
			s.displayPart = displayPart;
		}
		return s;
	}

	// (one for all its anonymous children: its parts read once)
	var child:Null<CompiledBoxStyle> = null;

	override public function anonymousChild():BoxStyle
		return child ??= new CompiledBoxStyle(own, parent, true);

	override public function anonymousTable(inner:Int, part:Int, outer = BoxStyle.BLOCK):BoxStyle {
		var s = new CompiledBoxStyle(own, parent, true);
		s.displayRead = true;
		s.displayInner = inner;
		s.displayPart = part;
		s.displayOuter = outer;
		return s;
	}
}
