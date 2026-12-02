package helder.engine.css;

// An element's font, as its computed values: what CssStyles.metrics is asked
typedef CssFontQuery = {
	family:Array<CssTerm>,
	// px
	size:Float,
	weight:Array<CssTerm>,
	style:Array<CssTerm>,
	stretch:Array<CssTerm>,
	variations:Array<CssTerm>,
	opticalSizing:Array<CssTerm>,
	// font-size-adjust's: the size its metric makes of the font's
	?sizeAdjust:Array<CssTerm>
}
