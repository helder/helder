package helder.engine.ui.flow;

import helder.engine.text.FontFile;
import helder.engine.text.FontSet;
import helder.engine.text.SystemFonts;

// Numbered font sets with their metrics and the words shaped in them.
// Documents without @font-face faces share one, so the next page's or
// frame's text is found shaped; past its limits the documents made later
// start another, and it goes with the last of its own.
class FontSets {
	// (36 bytes each: 9 MB, for a page of a book's text)
	static inline var MAX_GLYPHS = 1 << 18;
	static inline var MAX_SETS = 1024;
	// (no number given by two: a shaper asked for another's set finds no word of its own)
	static inline var NUMBERS = 1 << 12;
	static var next = 0;
	static var current:Null<FontSets> = null;

	public final base:Int;
	public final shaper:InlineShaper;
	public final byKey = new Map<String, Int>();
	public final sets:Array<FontSet> = [];
	public final ascents:Array<Float> = [];
	public final descents:Array<Float> = [];
	// (what Blink adds to a set's rounded ascent: FontMatch.taller)
	public final talls:Array<Float> = [];
	public final gaps:Array<Float> = [];
	public final xHeights:Array<Float> = [];
	public final fallbacks = new Map<String, Array<FontFile>>();

	final fonts:SystemFonts;
	final added:Int;
	final generation = FontFile.generation;

	public function new(fonts:SystemFonts, shaper:InlineShaper) {
		this.fonts = fonts;
		this.shaper = shaper;
		added = fonts.added;
		base = next;
		next += NUMBERS;
	}

	public static function shared(fonts:SystemFonts):FontSets {
		var c = current;
		if (c != null && c.fonts == fonts && c.added == fonts.added && c.generation == FontFile.generation && c.shaper.glyphs < MAX_GLYPHS
			&& c.sets.length < MAX_SETS) return c;
		return current = new FontSets(fonts, new InlineShaper());
	}

	public function add(key:String, set:FontSet):Int {
		var f = set.first, s = set.scale(f), id = base + sets.length;
		byKey.set(key, id);
		sets.push(set);
		ascents.push(f.ascender * s);
		descents.push(-f.descender * s);
		talls.push(helder.engine.ui.box.FontMatch.taller(f, Math.round(f.ascender * s), Math.round(-f.descender * s)));
		gaps.push(f.lineGap * s);
		xHeights.push(InlineFonts.xHeightOf(f) * s);
		return id;
	}
}
