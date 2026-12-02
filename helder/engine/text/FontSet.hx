package helder.engine.text;

// A face and the faces tried after it for characters it lacks (SystemFonts'
// fallbacks, then a lookup of more: SystemFonts' fallbackFor, which loads
// a face when a character first needs it), at a size in pixels: what
// TextLayout shapes with.
class FontSet {
	public final primary:FontFile;
	public final fallbacks:Array<FontFile>;
	public final size:Float;
	// italic asked of a face that is not: drawn slanted (GlyphAtlas's oblique)
	public var oblique = false;
	// bold asked of a face that is not (font-synthesis-weight): drawn emboldened, its outlines stroked
	public var bold = false;
	// font-variant-emoji: NORMAL, TEXT, EMOJI or UNICODE (TextLayout's choice of a face for an emoji character)
	public var presentation = NORMAL;

	public static inline var NORMAL = 0;
	public static inline var TEXT = 1;
	public static inline var EMOJI = 2;
	public static inline var UNICODE = 3;
	// the first available font (CSS Fonts 4 §5): the first face whose
	// unicode-range has the space, its metrics the set's (primary: by default)
	public var first:FontFile;
	// OpenType features asked for (FontFeature.parse; null: the default ones)
	public var features(default, set):Null<Array<FontFeature>> = null;
	// (the features as one string: FontFeature.key)
	public var featuresKey(default, null) = "";
	public final more:Null<Int->Null<FontFile>>;
	// colour emoji faces (SystemFonts' emojiFor)
	public final emoji:Null<Int->Null<FontFile>>;

	public function new(primary:FontFile, ?fallbacks:Array<FontFile>, size:Float, ?more:Int->Null<FontFile>, ?emoji:Int->Null<FontFile>) {
		this.primary = primary;
		this.more = more;
		this.emoji = emoji;
		this.fallbacks = fallbacks == null ? [] : [for (f in fallbacks) if (f != primary) f];
		this.size = size;
		first = primary;
	}

	function set_features(v:Null<Array<FontFeature>>):Null<Array<FontFeature>> {
		featuresKey = v == null ? "" : FontFeature.key(v);
		return features = v == null || v.length == 0 ? null : v;
	}

	// a feature's value asked for (-1: not asked, its default)
	public function feature(tag:String):Int {
		if (features != null)
			for (f in features)
				if (f.tag == tag) return f.value;
		return -1;
	}

	// a face's size over size (font-size-adjust's, each face its own; null: 1)
	public var adjust:Null<FontFile->Float> = null;

	// pixels per font unit of a face
	public inline function scale(f:FontFile):Float
		return sizeOf(f) / f.unitsPerEm;

	// a face's size in pixels (@font-face's size-adjust its own)
	public inline function sizeOf(f:FontFile):Float
		return (adjust == null ? size : size * adjust(f)) * f.sizeAdjust;

	// the face that has the character (the primary's .notdef when none does)
	public function faceFor(cp:Int):FontFile {
		if (primary.has(cp)) return primary;
		for (f in fallbacks)
			if (f.has(cp)) return f;
		// (a pictograph shown as an emoji by default: a colour face before the system's other fallbacks)
		if (emoji != null && cp >= 0x1F300 && cp <= 0x1FAFF) {
			var f = emoji(cp);
			if (f != null) return f;
		}
		if (more != null) {
			var f = more(cp);
			if (f != null) return f;
		}
		if (emoji != null) {
			var f = emoji(cp);
			if (f != null) return f;
		}
		return primary;
	}

	// the face for a character in text presentation: a face without colour that
	// has it first (the set's, then the system's fallback), else faceFor's
	public function textFaceFor(cp:Int):FontFile {
		if (!primary.hasColor && primary.has(cp)) return primary;
		for (f in fallbacks)
			if (!f.hasColor && f.has(cp)) return f;
		if (more != null) {
			var f = more(cp);
			if (f != null && !f.hasColor) return f;
		}
		return faceFor(cp);
	}

	// the face for a character of an emoji's sequence (with VS16, a modifier,
	// a joiner, a flag): a colour face that has it first
	public function emojiFaceFor(cp:Int):FontFile {
		if (primary.hasColor && primary.has(cp)) return primary;
		for (f in fallbacks)
			if (f.hasColor && f.has(cp)) return f;
		if (emoji != null) {
			var f = emoji(cp);
			if (f != null) return f;
		}
		return faceFor(cp);
	}

	public var ascent(get, never):Float;
	public var descent(get, never):Float;

	inline function get_ascent()
		return first.ascender * scale(first);

	// (positive, below the baseline)
	inline function get_descent()
		return -first.descender * scale(first);
}
