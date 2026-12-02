package helder.engine.ui;

// A node's resolved text properties (Node.font()): what a TextEngine lays out with
class Font {
	public final family:String;
	public final size:Float;
	public final weight:Int;
	public final italic:Bool;
	// a multiple of size
	public final lineHeight:Float;
	// pixels after each character, and on each space
	public final letterSpacing:Float;
	public final wordSpacing:Float;
	// where its lines may break inside words (Style.overflowWrap, wordBreak)
	public final overflowWrap:OverflowWrap;
	public final wordBreak:WordBreak;
	// whether its words are hyphenated (Style.hyphens), and its language (Node.lang: a BCP 47 tag, null none)
	public final hyphens:Hyphens;
	public final lang:Null<String>;
	// OpenType features asked for (Style.fontFeatureSettings; "": the default ones)
	public final features:String;
	// (its text as a key, made once: EngineText's)
	@:allow(helder.engine.ui, helder.platform) var key:Null<String> = null;

	public function new(family:String, size:Float, weight:Int, italic:Bool, lineHeight:Float, letterSpacing = 0.0, wordSpacing = 0.0,
			?overflowWrap:OverflowWrap, ?wordBreak:WordBreak, features = "", ?hyphens:Hyphens, ?lang:String) {
		this.family = family;
		this.size = size;
		this.weight = weight;
		this.italic = italic;
		this.lineHeight = lineHeight;
		this.letterSpacing = letterSpacing;
		this.wordSpacing = wordSpacing;
		this.overflowWrap = overflowWrap == null ? BreakWord : overflowWrap;
		this.wordBreak = wordBreak == null ? WordBreak.Normal : wordBreak;
		this.features = features;
		this.hyphens = hyphens == null ? Manual : hyphens;
		this.lang = lang;
	}

	public function equals(f:Font):Bool
		return f != null && family == f.family && size == f.size && weight == f.weight && italic == f.italic && lineHeight == f.lineHeight
			&& letterSpacing == f.letterSpacing && wordSpacing == f.wordSpacing && overflowWrap == f.overflowWrap && wordBreak == f.wordBreak && features == f.features
			&& hyphens == f.hyphens && lang == f.lang;

	public function toString():String
		return '$family ${size}px $weight' + (italic ? " italic" : "");
}
