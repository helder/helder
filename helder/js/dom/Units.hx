package helder.js.dom;

import helder.engine.css.CssTerm;
import helder.engine.css.CssText;
import helder.engine.dom.DOMException;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// A number with its unit as a script sees it (CSSUnitValue: percent, number, px), or a calculation of them by its
// text (CSSMathSum, CSSMathNegate; unit "").
class Unit {
	public var value:Float;
	public final unit:String;
	final text:Null<String>;

	public function new(value, unit, ?text) {
		this.value = value;
		this.unit = unit;
		this.text = text;
	}

	public function toString():String
		return text ?? short() + (unit == "percent" ? "%" : unit == "number" ? "" : unit);

	function short():String
		return CssText.term(Number(value, false));
}

// What of CSS Typed OM scroll-driven animations' times and offsets are: CSSUnitValue, the sums and negations of it,
// CSSKeywordValue, CSS.percent(), CSS.px() and the other lengths'. No CSS.number(): pages take it for a sign of
// attributeStyleMap, not here.
@:access(helder.js.Builtins)
class Units {
	static final LENGTHS = helder.core.Embed.words(["percent", "px", "em", "rem", "ex", "ch", "lh", "rlh", "vw", "vh", "vi", "vb", "vmin", "vmax", "cm", "mm", "Q", "in", "pt", "pc", "deg", "rad", "grad", "turn", "s", "ms", "Hz", "kHz", "fr"]);
	static final FORM = ~/^\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)(%|[a-zA-Z]+)?\s*$/;

	public static function setup() {
		var css:JsObject = Builtins.globals.get("CSS");
		iface("CSSStyleValue", null);
		op(proto("CSSStyleValue"), "toString", 0, (t, _) -> Std.string((t : JsDom).target));
		var numeric = iface("CSSNumericValue", "CSSStyleValue");
		(numeric.getOwn("constructor") : JsObject).setOwn("parse", Builtins.native("parse", 1, (_, a, _) -> guard(() -> wrapped(parse(str(arg(a, 0)))))), 0);
		var unit = iface("CSSUnitValue", "CSSNumericValue", 2, (a, nt) -> {
			var u = str(a[1]), n = num(a[0]);
			if (u != "number" && !LENGTHS.contains(u)) throw new DOMException("Invalid unit: " + u, "TypeError");
			return new JsDom(protoFor(nt, "CSSUnitValue"), new Unit(finite(n), u));
		});
		attr(unit, "value", t -> self(t, Unit).value, (t, v) -> self(t, Unit).value = finite(num(v)));
		attr(unit, "unit", t -> self(t, Unit).unit);
		iface("CSSMathValue", "CSSNumericValue");
		iface("CSSMathSum", "CSSMathValue", 0, (a, nt) -> {
			if (a.length == 0) throw new DOMException("Arguments can't be empty", "SyntaxError");
			return new JsDom(protoFor(nt, "CSSMathSum"), new Unit(0, "", "calc(" + [for (x in a) operand(x)].join(" + ") + ")"));
		});
		iface("CSSMathNegate", "CSSMathValue", 1, (a, nt) -> new JsDom(protoFor(nt, "CSSMathNegate"), new Unit(0, "", "calc(-1 * " + operand(a[0]) + ")")));
		var word = iface("CSSKeywordValue", "CSSStyleValue", 1, (a, nt) -> new JsDom(protoFor(nt, "CSSKeywordValue"), str(a[0])));
		attr(word, "value", t -> (t : JsDom).target);
		for (u in LENGTHS) css.setOwn(u, Builtins.native(u, 1, (_, a, _) -> guard(() -> make(finite(num(arg(a, 0))), u))), 0);
	}

	static function finite(n:Float):Float {
		if (!Math.isFinite(n)) throw new DOMException("The provided double value is non-finite.", "TypeError");
		return n;
	}

	static function operand(v:Dynamic):String {
		var u = of(v);
		return u != null ? u.toString() : CssText.term(Number(finite(num(v)), false));
	}

	static function parse(s:String):Unit {
		if (FORM.match(s)) return new Unit(Std.parseFloat(FORM.matched(1)), switch FORM.matched(2) {
			case null | "": "number";
			case "%": "percent";
			case u: u.toLowerCase();
		});
		if (!StringTools.startsWith(StringTools.trim(s), "calc(")) throw new DOMException("Invalid math expression", "SyntaxError");
		return new Unit(0, "", StringTools.trim(s));
	}

	static function wrapped(u:Unit):Dynamic
		return new JsDom(proto(u.unit == "" ? "CSSMathSum" : "CSSUnitValue"), u);

	public static function make(value:Float, unit:String):Dynamic
		return wrapped(new Unit(value, unit));

	// a numeric value a script gave (null: not one)
	public static function of(v:Dynamic):Null<Unit>
		return Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, Unit) ? (v : JsDom).target : null;

	// the CSS text of a numeric or keyword value (null: neither)
	public static function text(v:Dynamic):Null<String>
		return of(v)?.toString() ?? (Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, String) ? (v : JsDom).target : null);

	public static function term(t:CssTerm):Dynamic
		return switch t {
			case Percentage(v): make(v, "percent");
			case Dimension(v, u): make(v, u);
			case _: wrapped(new Unit(0, "", CssText.term(t)));
		}
}
