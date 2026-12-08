package helder.engine.ui;

#if macro
import haxe.macro.Expr;
#else
import helder.engine.css.CssComputed.CssComputeContext;
import helder.engine.css.CssTerm;
#end

// What a closed world computes when it runs (CompiledStyles), each kind
// linked where a compiled sheet has a value of it (CompiledSheet's kinds):
// lengths in font or viewport units, scaled; any other value that reads
// the element (a percentage of the font, calc() over them, currentcolor
// in color, larger), helder.engine.css's own computing (CssComputed); media
// queries, helder.engine.css's (CssMedia). A world whose values read nothing of
// its elements links none of them.
class CompiledValues {
	#if macro
	// (the calls that link a compiled sheet's kinds)
	public static function links(kinds:Array<String>):Array<Expr>
		return [for (k in kinds) switch k {
			case "lengths": macro helder.engine.ui.CompiledValues.useLengths();
			case "media": macro helder.engine.ui.CompiledValues.useMedia();
			case "calc": macro helder.core.css.CssCalc.use();
			case "grid": macro helder.engine.ui.flow.GridFlow.use();
			case "table": macro helder.engine.ui.flow.TableFlow.use();
			case "markers": macro helder.engine.ui.ListCounters.use();
			case "movers": macro helder.engine.ui.Page.useMovers();
			case "masks": macro helder.engine.ui.box.ClipMask.use();
			case "scrollers": macro helder.engine.ui.Page.useSplit();
			case _: macro helder.engine.ui.CompiledValues.useValues();
		}];
	#else
	@:world.links("computed values: relative lengths")
	public static function useLengths()
		CompiledStyles.lengths = true;

	@:world.links("computed values: helder.engine.css's computing")
	public static function useValues() {
		@:privateAccess helder.engine.ui.box.BoxStyle.colours = @:privateAccess helder.engine.ui.box.BoxStyle.anyColour;
		CompiledStyles.computing = (p, t, ctx) -> {
			var name = helder.engine.css.CssProperties.name(p);
			helder.engine.css.CssComputed.terms(name, helder.engine.css.CssCanonical.terms(name, t), ctx);
		};
	}

	@:world.links("media queries")
	public static function useMedia()
		CompiledStyles.mediaMatches = (m, ctx) -> m.matches(ctx);

	// (lengths in font or viewport units as px; the rest as they are)
	public static function lengths(t:Array<CssTerm>, ctx:CssComputeContext):Array<CssTerm>
		return [for (x in t) switch x {
			case Dimension(v, unit):
				var em = ctx.fontSize ?? 16, vp = ctx.viewport ?? {width: 800.0, height: 600.0};
				var k = switch unit {
					case "em" | "ic": em;
					case "rem": ctx.rootFontSize ?? 16;
					case "ex" | "ch": em / 2;
					case "cap": em * 0.7;
					case "lh": ctx.lineHeight ?? em * 1.2;
					case "rlh": ctx.rootLineHeight ?? (ctx.rootFontSize ?? 16) * 1.2;
					case "vw" | "svw" | "lvw" | "dvw" | "vi" | "svi" | "lvi" | "dvi": vp.width / 100;
					case "vh" | "svh" | "lvh" | "dvh" | "vb" | "svb" | "lvb" | "dvb": vp.height / 100;
					case "vmin" | "svmin" | "lvmin" | "dvmin": Math.min(vp.width, vp.height) / 100;
					case "vmax" | "svmax" | "lvmax" | "dvmax": Math.max(vp.width, vp.height) / 100;
					case _: Math.NaN;
				}
				Math.isNaN(k) ? x : Dimension(v * k, "px");
			case _: x;
		}];
	#end
}
