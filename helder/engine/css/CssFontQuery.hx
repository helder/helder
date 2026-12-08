package helder.engine.css;

// An element's font, as its computed values: what CssStyles.metrics is asked
@:structInit
class CssFontQuery {
	public var family:Array<CssTerm>;
	// px
	public var size:Float;
	public var weight:Array<CssTerm>;
	public var style:Array<CssTerm>;
	public var stretch:Array<CssTerm>;
	public var variations:Array<CssTerm>;
	public var opticalSizing:Array<CssTerm>;
	// font-size-adjust's: the size its metric makes of the font's
	public var sizeAdjust:Null<Array<CssTerm>> = null;
}
