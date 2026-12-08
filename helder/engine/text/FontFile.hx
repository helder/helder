package helder.engine.text;

import haxe.io.Bytes;
import haxe.ds.Vector;

// An OpenType font (an sfnt; one face of a collection, .ttc): its metrics
// in font units, the character map (formats 4 and 12), horizontal
// advances, kerning (GPOS's pair adjustments for the kern feature, else
// the kern table's format 0 pairs) and glyph outlines:
// TrueType's (glyf: simple and composite glyphs, as quadratic contours) or
// CFF's ('OTTO', .otf: Cff, cubic curves). A variable TrueType font's
// axes (axes) give instances (instance: gvar's deltas applied to outlines
// and advances; Variations). CFF2 (variable) outlines are not read:
// FontFile.parse throws. A glyph's points are read into buffers kept for
// the next (outline: nothing allocated but a variable instance's deltas).
@:typescript(opaque)
class FontFile {
	public var data(default, null):Bytes;
	// unique per parsed face (atlas keys)
	public var id(default, null):Int = nextId++;
	static var nextId = 1;
	// bumped by replace (ui's EngineText: its texts laid out again)
	public static var generation(default, null) = 0;

	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static final parallelLock = new sys.thread.Mutex();
	static var parallelDepth = 0;
	static final outlineTls = new sys.thread.Tls<OutlineScratch>();
	final lock = new sys.thread.Mutex();

	@:allow(helder.engine.text, helder.engine.ui)
	static function enterParallel() {
		parallelLock.acquire();
		parallelDepth++;
		parallelLock.release();
	}

	@:allow(helder.engine.text, helder.engine.ui)
	static function leaveParallel() {
		parallelLock.acquire();
		if (parallelDepth > 0) parallelDepth--;
		parallelLock.release();
	}

	@:allow(helder.engine.text, helder.engine.ui)
	static inline function isParallel():Bool
		return parallelDepth > 0;
	#else
	@:allow(helder.engine.text, helder.engine.ui)
	static inline function enterParallel() {}

	@:allow(helder.engine.text, helder.engine.ui)
	static inline function leaveParallel() {}

	@:allow(helder.engine.text, helder.engine.ui)
	static inline function isParallel():Bool
		return false;
	#end
	// where the face's table directory starts (a collection's face)
	var base:Int;
	var index:Int;
	// a variable font's axes and deltas (null: not variable), this instance's
	// normalized coordinates (null: the default instance)
	var vars:Null<Variations> = null;
	var coords:Null<Array<Float>> = null;
	// (an instance's advances, by glyph)
	var variedAdvances:Null<IntTable<Float>> = null;
	var tables = new Map<String, Int>();
	var lengths = new Map<String, Int>();
	// which engine shapes and rasterises it (Shaping: DEFAULT the app's, HELDER, SYSTEM)
	public var engine = Shaping.DEFAULT;
	// the file it was read from (null: bytes given)
	public var path:Null<String> = null;
	// the face's index in its file (a collection's)
	public var faceIndex(get, never):Int;

	inline function get_faceIndex():Int
		return index;

	// a variable font's instance other than the default (the platforms' shapers given the default's: helder's own shapes it)
	public var varied(get, never):Bool;

	inline function get_varied():Bool
		return coords != null;

	// the instance's normalized coordinates (null: the default's): a face and
	// its variation, one PDF font
	public var variation(get, never):Null<Array<Float>>;

	inline function get_variation()
		return coords;

	// a CFF face's table subset to these glyphs (Cff.subset: a PDF's
	// FontFile3), null when its outlines are not CFF's
	public function cffSubset(glyphs:Array<Int>):Null<Bytes>
		return cff == null ? null : cff.subset(glyphs);

	// a CID-keyed CFF face's CID of a glyph (its charset's); any other face's the glyph itself
	public function glyphCid(g:Int):Int
		return cff == null ? g : cff.cid(g);

	public var unitsPerEm(default, null) = 1000;
	public var ascender(default, null) = 0;
	public var descender(default, null) = 0; // negative
	public var lineGap(default, null) = 0;
	public var numGlyphs(default, null) = 0;
	public var weight(default, null) = 400; // OS/2 usWeightClass
	public var width(default, null) = 5; // OS/2 usWidthClass, 1 to 9 (5: normal)
	// the characters an @font-face rule gives the face (inclusive pairs; null: all of its own): has()
	public var unicodeRange:Null<Array<Int>> = null;
	// @font-face's size-adjust: its glyphs and metrics scaled (1: none)
	public var sizeAdjust = 1.0;
	// @font-face's font-feature-settings: its own, under the text's (null: none)
	public var features:Null<Array<FontFeature>> = null;
	// @font-face's font-variation-settings: its axes', under the text's (null: none)
	public var variationSettings:Null<Map<String, Float>> = null;
	// the @font-face family it was added under (FontFaces; null: none, its own name): what @font-palette-values names
	public var alias:Null<String> = null;
	public var italic(default, null) = false;
	public var family(default, null) = "";
	public var subfamily(default, null) = "";
	// the name table's PostScript name (id 6)
	public var postScriptName(default, null) = "";
	// head's yMax: the top of every glyph's box, font units
	public var yMax(default, null) = 0;

	// whether its outlines are TrueType's (glyf), not CFF's or bitmaps
	public var trueType(get, never):Bool;

	// whether the face has a table (its tag: "glyf", "fpgm"...)
	public function hasTable(tag:String):Bool
		return tables.exists(tag);

	// a table's bytes as the file has them (a copy; null: none): what an
	// editor keeps of a font it writes again (its GSUB, GPOS, GDEF)
	public function table(tag:String):Null<Bytes> {
		var at = tables.get(tag), n = lengths.get(tag);
		if (at == null || n == null || at + n > data.length) return null;
		return data.sub(at, n);
	}

	inline function get_trueType():Bool
		return glyf != 0 && cff == null;

	var longLoca = false;
	var numHMetrics = 0;
	var cmap = -1; // the chosen subtable's offset
	var cmapFormat = 0;
	var kernPairs:Null<IntTable<Int>> = null;
	// GPOS's kern lookups' pair adjustment subtables (null: not read; empty: none)
	var pairPos:Null<Array<Int>> = null;
	var kernCache = new IntTable<Int>();
	// the tables read per glyph
	var hmtx = 0;
	var glyf = 0;
	var locaAt = 0;
	// no outlines, colour bitmaps only
	public var bitmapsOnly(default, null) = false;
	// the CFF outlines (null: glyf's)
	var cff:Null<Cff> = null;
	// cmap lookups cached per character: pages of 256 (-1: not looked up)
	var glyphPages:Array<haxe.ds.Vector<Int>> = [];

	// other's face in this one (helder.app.asset's reload of a font: what holds
	// it shapes and draws the new one), under a new id (atlases' keys: its
	// glyphs drawn again)
	public function replace(other:FontFile) {
		generation++;
		data = other.data;
		base = other.base;
		index = other.index;
		vars = other.vars;
		coords = other.coords;
		variedAdvances = other.variedAdvances;
		tables = other.tables;
		lengths = other.lengths;
		unitsPerEm = other.unitsPerEm;
		ascender = other.ascender;
		descender = other.descender;
		lineGap = other.lineGap;
		overridden = other.overridden;
		numGlyphs = other.numGlyphs;
		weight = other.weight;
		italic = other.italic;
		family = other.family;
		subfamily = other.subfamily;
		postScriptName = other.postScriptName;
		yMax = other.yMax;
		longLoca = other.longLoca;
		numHMetrics = other.numHMetrics;
		cmap = other.cmap;
		cmapFormat = other.cmapFormat;
		kernPairs = other.kernPairs;
		pairPos = other.pairPos;
		kernCache = other.kernCache;
		hmtx = other.hmtx;
		glyf = other.glyf;
		locaAt = other.locaAt;
		bitmapsOnly = other.bitmapsOnly;
		cff = other.cff;
		glyphPages = other.glyphPages;
		gsubCache = other.gsubCache;
		gposSubtables = other.gposSubtables;
		gsubSubtableCache = other.gsubSubtableCache;
		glyphClasses = other.glyphClasses;
		gsubCacheFor = other.gsubCacheFor;
		startsCache = other.startsCache;
		gdefClasses = other.gdefClasses;
		markCache = other.markCache;
		hasColor = other.hasColor;
		colrRead = null;
		colrChecked = false;
		id = nextId++;
		// (the page's FontFace too, in a browser: WebFonts)
		#if (target.name == "hxmc") WebFonts.face(this); #end
	}

	// the face at index of a font file's bytes (a collection has several)
	// (unicode false: a face with no Unicode cmap read all the same, its glyph() 0 for every character; a PDF's subset fonts)
	// (a WOFF or WOFF2 file: the sfnt it wraps, Woff)
	// (its metrics @font-face's own: line-height normal their sum rounded, Chromium's)
	public var overridden(default, null) = false;

	// @font-face's ascent-, descent- and line-gap-override, in ems (NaN: the font's own)
	public function overrideMetrics(ascent:Float, descent:Float, gap:Float) {
		overridden = !Math.isNaN(ascent) || !Math.isNaN(descent) || !Math.isNaN(gap);
		if (!Math.isNaN(ascent)) ascender = Math.round(ascent * unitsPerEm);
		if (!Math.isNaN(descent)) descender = -Math.round(descent * unitsPerEm);
		if (!Math.isNaN(gap)) lineGap = Math.round(gap * unitsPerEm);
	}

	public static function parse(data:Bytes, index = 0, unicode = true):FontFile
		return new FontFile(Woff.is(data) ? unwrap(data) : data, index, unicode);

	// (a WOFF or WOFF2 file's sfnt: Woff.use, linked by what loads web fonts, a font asset, @font-face; a
	// program that has only the system's links no WOFF decoder)
	@:noCompletion public static var woff:Null<Bytes->Bytes> = null;

	static function unwrap(data:Bytes):Bytes {
		if (woff == null) throw "FontFile: a WOFF file, and no WOFF decoder linked (Woff.use)";
		return woff(data);
	}

	// the number of faces in the file (1, or a collection's)
	public static function faceCount(data:Bytes):Int {
		// (a damaged one: one face, which parse refuses with its error)
		if (Woff.is(data)) data = try unwrap(data) catch (_:Dynamic) return 1;
		return data.length >= 12 && data.getString(0, 4) == "ttcf" ? u32(data, 8) : 1;
	}

	function new(data:Bytes, index:Int, unicode = true) {
		this.data = data;
		this.index = index;
		if (data.length < 12) throw "FontFile: not an OpenType font";
		var tag = data.getString(0, 4);
		var b = 0;
		if (tag == "ttcf") {
			if (index >= u32(data, 8)) throw "FontFile: no face " + index;
			b = u32(data, 12 + 4 * index);
			tag = data.getString(b, 4);
		}
		if (u32(data, b) != 0x00010000 && tag != "true" && tag != "OTTO") throw "FontFile: not an OpenType font";
		base = b;
		var n = u16(data, b + 4);
		for (i in 0...n) {
			var r = b + 12 + 16 * i;
			tables.set(data.getString(r, 4), u32(data, r + 8));
			lengths.set(data.getString(r, 4), u32(data, r + 12));
		}
		// (a font of colour bitmaps only, as Noto Color Emoji: no outlines)
		bitmapsOnly = tag != "OTTO" && !tables.exists("glyf") && (tables.exists("CBDT") && tables.exists("CBLC") || tables.exists("sbix"));
		var outlines = tag == "OTTO" ? ["CFF "] : bitmapsOnly ? [] : ["loca", "glyf"];
		if (tag == "OTTO" && !tables.exists("CFF ") && tables.exists("CFF2")) throw "FontFile: CFF2 outlines are not supported";
		// (no cmap at all where no Unicode one is asked for: a PDF's TrueType subsets reach their glyphs by
		// CIDToGIDMap and often leave it out)
		for (t in ["head", "hhea", "hmtx", "maxp"].concat(unicode ? ["cmap"] : []).concat(outlines))
			if (!tables.exists(t)) throw "FontFile: no " + t + " table";
		hmtx = tables.get("hmtx");
		var head = tables.get("head");
		unitsPerEm = u16(data, head + 18);
		yMax = s16(data, head + 42);
		if (tag == "OTTO") cff = new Cff(data, tables.get("CFF "), unitsPerEm) else if (!bitmapsOnly) {
			glyf = tables.get("glyf");
			locaAt = tables.get("loca");
		}
		longLoca = s16(data, head + 50) != 0;
		var hhea = tables.get("hhea");
		ascender = s16(data, hhea + 4);
		descender = s16(data, hhea + 6);
		lineGap = s16(data, hhea + 8);
		numHMetrics = u16(data, hhea + 34);
		numGlyphs = u16(data, tables.get("maxp") + 4);
		hasColor = tables.exists("CBLC") && tables.exists("CBDT") || tables.exists("sbix") || tables.exists("COLR") && tables.exists("CPAL");
		if (tables.exists("OS/2")) {
			var os2 = tables.get("OS/2");
			weight = u16(data, os2 + 4);
			var w = u16(data, os2 + 6);
			if (w >= 1 && w <= 9) width = w;
			var fsSelection = u16(data, os2 + 62);
			italic = fsSelection & 1 != 0;
			// (USE_TYPO_METRICS)
			if (fsSelection & 0x80 != 0 && lengths.get("OS/2") >= 74) {
				ascender = s16(data, os2 + 68);
				descender = s16(data, os2 + 70);
				lineGap = s16(data, os2 + 72);
			}
		}
		if (tables.exists("fvar"))
			vars = new Variations(data, tables.get("fvar"), tables.exists("avar") ? tables.get("avar") : -1,
				tables.exists("gvar") ? tables.get("gvar") : -1, tables.exists("HVAR") ? tables.get("HVAR") : -1,
				tables.exists("MVAR") ? tables.get("MVAR") : -1);
		readNames();
		chooseCmap(unicode);
		if (italic == false && subfamily.toLowerCase().indexOf("italic") >= 0 || subfamily.toLowerCase().indexOf("oblique") >= 0) italic = true;
	}

	// --- characters and metrics ---

	// the glyph of a Unicode code point (0: none, the .notdef glyph)
	// whether the face is used for the character: in its unicode-range, and a glyph of it
	public function has(cp:Int):Bool {
		var r = unicodeRange;
		if (r != null) {
			var i = 0, inside = false;
			while (i < r.length) {
				if (cp >= r[i] && cp <= r[i + 1]) {
					inside = true;
					break;
				}
				i += 2;
			}
			if (!inside) return false;
		}
		return glyph(cp) != 0;
	}

	public function glyph(cp:Int):Int {
		if (isParallel()) return lookup(cp);
		var p = cp >> 8;
		if (p < 0 || p > 0x10FF) return 0;
		while (glyphPages.length <= p)
			glyphPages.push(null);
		var page = glyphPages[p];
		if (page == null) {
			page = new haxe.ds.Vector(256, -1);
			glyphPages[p] = page;
		}
		var g = page[cp & 255];
		if (g < 0) {
			g = lookup(cp);
			page[cp & 255] = g;
		}
		return g;
	}

	// a variable font's axes (empty when it is not): each tag ("wght",
	// "wdth"...), range and default, in the axis's own units
	public var axes(get, never):Array<helder.engine.text.Variations.FontAxis>;

	inline function get_axes()
		return vars == null ? [] : vars.axes;

	// Canonical string key for this instance's normalized variation coordinates
	// (empty string for default/non-variable instances).
	public var variationKey(get, never):String;

	function get_variationKey():String {
		if (coords == null || coords.length == 0) return "";
		var buf = new StringBuf();
		for (i in 0...coords.length) {
			if (i > 0) buf.addChar(",".code);
			buf.add(Math.round(coords[i] * 16384));
		}
		return buf.toString();
	}

	// the instance at values by axis tag (["wght" => 700]; the defaults for
	// the others): a face of its own (its own id), the same data
	public function instance(values:Map<String, Float>):FontFile {
		var f = new FontFile(data, index, cmap >= 0);
		f.path = path;
		f.unicodeRange = unicodeRange;
		f.alias = alias;
		f.sizeAdjust = sizeAdjust;
		f.features = features;
		f.variationSettings = variationSettings;
		f.engine = engine;
		if (vars == null) return f;
		var merged = new Map<String, Float>();
		if (variationSettings != null) for (k => v in variationSettings) merged.set(k, v);
		if (values != null) for (k => v in values) merged.set(k, v);
		f.vars = vars;
		f.coords = vars.normalize(merged);
		f.variedAdvances = new IntTable();
		if (merged.exists("wght")) f.weight = Std.int(Math.round(merged.get("wght")));
		if (merged.exists("wdth")) f.width = widthClassOf(merged.get("wdth"));
		if (merged.exists("ital")) f.italic = merged.get("ital") >= 0.5;
		else if (merged.exists("slnt") && merged.get("slnt") != 0) f.italic = true;
		// Apply MVAR font-wide metric deltas when metrics are not @font-face overridden.
		if (!f.overridden) {
			var dAsc = vars.metricDelta("hasc", f.coords);
			var dDesc = vars.metricDelta("hdsc", f.coords);
			var dGap = vars.metricDelta("hlgp", f.coords);
			if (dAsc != 0) f.ascender += Math.round(dAsc);
			if (dDesc != 0) f.descender += Math.round(dDesc);
			if (dGap != 0) f.lineGap += Math.round(dGap);
		}
		return f;
	}

	// Creates a variable instance from CSS font properties (font-weight,
	// font-stretch %, font-style italic / oblique <deg>, optical size) merged
	// under explicit font-variation-settings (CSS Fonts 4 §7.1).
	public function instanceFor(weight:Float, stretch = 100.0, italic = false, obliqueAngle = 0.0, opsz = 0.0, ?settings:Map<String, Float>):FontFile {
		if (vars == null) return this;
		var values = new Map<String, Float>();
		for (a in vars.axes) switch a.tag {
			case "wght": values.set("wght", weight);
			case "wdth": values.set("wdth", stretch);
			case "ital": values.set("ital", italic ? 1.0 : 0.0);
			case "slnt":
				// OpenType slnt is counter-clockwise (negative = forward oblique slant).
				if (obliqueAngle != 0) values.set("slnt", -obliqueAngle);
				else if (italic) values.set("slnt", -14.0);
			case "opsz":
				if (opsz > 0) values.set("opsz", opsz);
			case _:
		}
		if (settings != null) for (k => v in settings) values.set(k, v);
		return instance(values);
	}

	static function widthClassOf(pct:Float):Int {
		return pct <= 56.25 ? 1 : pct <= 68.75 ? 2 : pct <= 81.25 ? 3 : pct <= 93.75 ? 4 : pct <= 106.25 ? 5 : pct <= 118.75 ? 6 : pct <= 137.5 ? 7 : pct <= 175 ? 8 : 9;
	}

	// the horizontal advance of a glyph, in font units (an instance's: HVAR
	// delta when present, else its gvar phantom points' deltas)
	public function advance(g:Int):Float {
		var a:Float = u16(data, hmtx + 4 * (g < numHMetrics ? g : numHMetrics - 1));
		if (coords == null) return a;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			lock.acquire();
			var v = variedAdvances.get(g, Math.NaN);
			lock.release();
			if (!Math.isNaN(v)) return v;
			if (vars.hasHvar()) {
				v = a + Math.round(vars.advanceDelta(g, coords));
			} else {
				var d = phantom(g);
				v = a + d[1] - d[0];
			}
			lock.acquire();
			variedAdvances.set(g, v);
			lock.release();
			return v;
		}
		#end
		var v = variedAdvances.get(g, Math.NaN);
		if (!Math.isNaN(v)) return v;
		if (vars.hasHvar()) {
			v = a + Math.round(vars.advanceDelta(g, coords));
		} else {
			var d = phantom(g);
			v = a + d[1] - d[0];
		}
		variedAdvances.set(g, v);
		return v;
	}

	// (an instance's glyph: its phantom points' x deltas, the origin's and the advance's)
	function phantom(g:Int):Array<Float> {
		var n = 0;
		var start = loca(g), end = loca(g + 1);
		if (end > start) {
			var p = glyf + start, contours = s16(data, p);
			if (contours >= 0) n = contours == 0 ? 0 : u16(data, p + 10 + 2 * (contours - 1)) + 1 else {
				var q = p + 10;
				while (true) {
					var flags = u16(data, q);
					n++;
					q += 4 + (flags & 1 != 0 ? 4 : 2) + (flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0);
					if (flags & 0x20 == 0) break;
				}
			}
		}
		var dx = zeros(n + 4), dy = zeros(n + 4);
		vars.deltas(g, coords, n + 4, null, null, null, dx, dy);
		return [dx[n], dx[n + 1]];
	}

	static function zeros(n:Int):haxe.ds.Vector<Float> {
		var v = new haxe.ds.Vector<Float>(n);
		for (i in 0...n)
			v[i] = 0;
		return v;
	}

	// the kerning between two glyphs, in font units: GPOS's kern feature
	// (pair adjustments: the first glyph's advance), else the kern table
	public function kerning(left:Int, right:Int):Int {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			lock.acquire();
			var r = kerningUnlocked(left, right);
			lock.release();
			return r;
		}
		#end
		return kerningUnlocked(left, right);
	}

	function kerningUnlocked(left:Int, right:Int):Int {
		if (pairPos == null) readGpos();
		var key = (left << 16) | right;
		if (pairPos.length > 0) {
			var c = kernCache.get(key, NONE);
			if (c == NONE) {
				c = 0;
				// (each lookup: its first subtable that covers the pair)
				var i = 0;
				while (i < pairPos.length) {
					var end = pairPos[i];
					i++;
					while (i < end) {
						var v = pairAdjustment(pairPos[i], left, right);
						i++;
						if (v != NONE) {
							c += v;
							i = end;
						}
					}
				}
				kernCache.set(key, c);
			}
			return c;
		}
		if (kernPairs == null) readKern();
		return kernPairs.get(key, 0);
	}

	static inline var NONE = 0x7FFFFFFF;

	// GPOS: the subtables of the lookups the kern feature uses (pair
	// adjustment, type 2; in an extension, type 9), as runs: each lookup's
	// end index, then its subtables' offsets
	function readGpos() {
		pairPos = [];
		if (!tables.exists("GPOS")) return;
		var g = tables.get("GPOS");
		var features = g + u16(data, g + 6), lookups = g + u16(data, g + 8);
		var used = new Map<Int, Bool>();
		for (i in 0...u16(data, features)) {
			var r = features + 2 + 6 * i;
			if (data.getString(r, 4) != "kern") continue;
			var f = features + u16(data, r + 4);
			for (k in 0...u16(data, f + 2))
				used.set(u16(data, f + 4 + 2 * k), true);
		}
		var order = [for (k in used.keys()) k];
		order.sort(Reflect.compare);
		for (l in order) {
			if (l >= u16(data, lookups)) continue;
			var t = lookups + u16(data, lookups + 2 + 2 * l);
			var type = u16(data, t);
			var at = pairPos.length;
			pairPos.push(0);
			for (s in 0...u16(data, t + 4)) {
				var st = t + u16(data, t + 6 + 2 * s);
				var stType = type;
				if (type == 9) {
					stType = u16(data, st + 2);
					st += u32(data, st + 4);
				}
				if (stType == 2) pairPos.push(st);
			}
			if (pairPos.length == at + 1) pairPos.pop() else pairPos[at] = pairPos.length;
		}
	}

	// --- GSUB ---

	// the GSUB lookups of a feature for a script (its default language
	// system, else DFLT's), in the lookup list's order
	public function gsubLookups(script:String, feature:String):Array<Int>
		return featureLookups("GSUB", script, feature);

	// the same in GPOS
	public function gposLookups(script:String, feature:String):Array<Int>
		return featureLookups("GPOS", script, feature);

	function featureLookups(table:String, script:String, feature:String):Array<Int> {
		var key = table + "/" + script + "/" + feature;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		var par = isParallel();
		if (par) {
			lock.acquire();
			var cached = gsubCache.get(key);
			lock.release();
			if (cached != null) return cached;
		} else {
			var cached = gsubCache.get(key);
			if (cached != null) return cached;
		}
		#else
		var cached = gsubCache.get(key);
		if (cached != null) return cached;
		#end
		var out:Array<Int> = [];
		if (tables.exists(table)) {
			var g = tables.get(table);
			var scripts = g + u16(data, g + 4), features = g + u16(data, g + 6);
			var langSys = -1;
			for (want in [script, "DFLT"]) {
				for (i in 0...u16(data, scripts)) {
					var r = scripts + 2 + 6 * i;
					if (data.getString(r, 4) != want) continue;
					var st = scripts + u16(data, r + 4);
					if (u16(data, st) != 0) langSys = st + u16(data, st);
				}
				if (langSys >= 0) break;
			}
			if (langSys >= 0) {
				for (k in 0...u16(data, langSys + 4)) {
					var fi = u16(data, langSys + 6 + 2 * k), r = features + 2 + 6 * fi;
					if (data.getString(r, 4) != feature) continue;
					var ft = features + u16(data, r + 4);
					for (j in 0...u16(data, ft + 2))
						out.push(u16(data, ft + 4 + 2 * j));
				}
				out.sort(Reflect.compare);
			}
		}
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (par) {
			lock.acquire();
			var existing = gsubCache.get(key);
			if (existing != null) {
				lock.release();
				return existing;
			}
			gsubCache.set(key, out);
			lock.release();
			return out;
		}
		#end
		gsubCache.set(key, out);
		return out;
	}

	var gsubCache = new Map<String, Array<Int>>();

	// a GSUB lookup's subtables (offsets) and type, extensions unwrapped
	inline function gsubSubtables(lookup:Int):Lookup
		return subtables("GSUB", lookup, 7);

	// a lookup's subtables in a table (GSUB, GPOS: its extension type)
	function subtables(table:String, lookup:Int, extension:Int):Lookup {
		var cache = extension == 9 ? gposSubtables : gsubSubtableCache;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			lock.acquire();
			var c = cache.get(lookup, null);
			lock.release();
			if (c != null) return c;
			var r = readSubtables(table, lookup, extension);
			lock.acquire();
			var existing = cache.get(lookup, null);
			if (existing != null) {
				lock.release();
				return existing;
			}
			cache.set(lookup, r);
			lock.release();
			return r;
		}
		#end
		var c = cache.get(lookup, null);
		if (c != null) return c;
		var r = readSubtables(table, lookup, extension);
		cache.set(lookup, r);
		return r;
	}

	var gposSubtables = new IntTable<Lookup>();
	var gsubSubtableCache = new IntTable<Lookup>();

	function readSubtables(table:String, lookup:Int, extension:Int):Lookup {
		var g = tables.get(table), list = g + u16(data, g + 8);
		var t = list + u16(data, list + 2 + 2 * lookup);
		var type = u16(data, t), flag = u16(data, t + 2), out = [];
		var ext = type == extension;
		for (s in 0...u16(data, t + 4)) {
			var st = t + u16(data, t + 6 + 2 * s);
			if (ext) {
				type = u16(data, st + 2);
				st += u32(data, st + 4);
			}
			out.push(st);
		}
		return {type: type, flag: flag, subtables: out};
	}

	// a single substitution lookup's glyph for g (g: not covered); an
	// alternate substitution's nth (from 1; g: not that many)
	public function substitute(lookup:Int, g:Int, nth = 1):Int {
		var l = gsubSubtables(lookup);
		if (l.type != 1 && l.type != 3) return g;
		for (st in l.subtables) {
			var ci = coverage(st + u16(data, st + 2), g);
			if (ci < 0) continue;
			if (l.type == 3) {
				var set = st + u16(data, st + 6 + 2 * ci);
				return nth >= 1 && nth <= u16(data, set) ? u16(data, set + 2 * nth) : g;
			}
			return u16(data, st) == 1 ? (g + s16(data, st + 4)) & 0xFFFF : u16(data, st + 6 + 2 * ci);
		}
		return g;
	}

	// a ligature substitution lookup's ligature starting at gs[at]: its glyph
	// and how many glyphs it takes (count 0: none)
	public function ligature(lookup:Int, gs:Array<Int>, at:Int):FontLigature {
		var l = gsubSubtables(lookup);
		if (l.type == 4)
			for (st in l.subtables) {
				var ci = coverage(st + u16(data, st + 2), gs[at]);
				if (ci < 0) continue;
				var set = st + u16(data, st + 6 + 2 * ci);
				for (k in 0...u16(data, set)) {
					var lig = set + u16(data, set + 2 + 2 * k);
					var n = u16(data, lig + 2), ok = at + n <= gs.length;
					var j = 1;
					while (ok && j < n) {
						if (gs[at + j] != u16(data, lig + 4 + 2 * (j - 1))) ok = false;
						j++;
					}
					if (ok) return {glyph: u16(data, lig), count: n};
				}
			}
		return {glyph: 0, count: 0};
	}

	// --- GPOS's marks ---

	// GDEF's class of a glyph: 1 base, 2 ligature, 3 mark, 4 component (0: unclassed, or no GDEF)
	public function glyphClass(g:Int):Int {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			lock.acquire();
			var r = glyphClassUnlocked(g);
			lock.release();
			return r;
		}
		#end
		return glyphClassUnlocked(g);
	}

	function glyphClassUnlocked(g:Int):Int {
		if (gdefClasses == -2) {
			gdefClasses = -1;
			if (tables.exists("GDEF")) {
				var d = tables.get("GDEF"), o = u16(data, d + 4);
				if (o != 0) gdefClasses = d + o;
			}
		}
		if (gdefClasses < 0) return 0;
		// (each glyph's class looked up once)
		if (g < 0 || g >= numGlyphs) return classOf(gdefClasses, g);
		if (glyphClasses == null) {
			glyphClasses = new haxe.ds.Vector(numGlyphs);
			for (i in 0...numGlyphs)
				glyphClasses[i] = -1;
		}
		var c = glyphClasses[g];
		if (c < 0) c = glyphClasses[g] = classOf(gdefClasses, g);
		return c;
	}

	var glyphClasses:Null<haxe.ds.Vector<Int>> = null;

	// the GSUB lookups a segment of text in a script takes, in the lookup
	// list's order, each with its feature's value: Chromium's default ones
	// (liga, clig, calt: not where letters are spaced, as CSS turns them off
	// there) and those asked for (FontSet.features, after: liga 0 turns it
	// off, tnum or ss01 on); single, alternate, ligature and (chained)
	// context substitutions; kept by script and features
	public function gsubLookupsFor(script:String, features:Null<Array<FontFeature>>, key:String, spaced:Bool):Array<{lookup:Int, value:Int}> {
		var k = script + "|" + key + (spaced ? "|s" : "");
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		var par = isParallel();
		if (par) {
			lock.acquire();
			var l = gsubCacheFor.get(k);
			lock.release();
			if (l != null) return l;
		} else {
			var l = gsubCacheFor.get(k);
			if (l != null) return l;
		}
		#else
		var l = gsubCacheFor.get(k);
		if (l != null) return l;
		#end
		var tags:Array<FontFeature> = [for (tag in ["liga", "clig", "calt"]) {tag: tag, value: spaced ? 0 : 1}];
		if (features != null)
			for (f in features) {
				for (t in tags)
					if (t.tag == f.tag) tags.remove(t);
				tags.push(f);
			}
		var out:Array<{lookup:Int, value:Int}> = [];
		for (f in tags) {
			if (f.value == 0) continue;
			for (i in gsubLookups(script, f.tag)) {
				var t = gsubSubtables(i).type;
				if (t != 1 && t != 3 && t != 4 && t != 5 && t != 6) continue;
				var seen = false;
				for (e in out)
					if (e.lookup == i) seen = true;
				if (!seen) out.push({lookup: i, value: f.value});
			}
		}
		out.sort((a, b) -> a.lookup - b.lookup);
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (par) {
			lock.acquire();
			var existing = gsubCacheFor.get(k);
			if (existing != null) {
				lock.release();
				return existing;
			}
			gsubCacheFor.set(k, out);
			lock.release();
			return out;
		}
		#end
		gsubCacheFor.set(k, out);
		return out;
	}

	var gsubCacheFor = new Map<String, Array<{lookup:Int, value:Int}>>();

	// a GSUB lookup's type (1 single, 3 alternate, 4 ligature, 5 context, 6 chained context...)
	public inline function gsubType(lookup:Int):Int
		return gsubSubtables(lookup).type;

	// the glyphs a GSUB lookup may begin at (its subtables' first
	// coverages), a byte by glyph id (1: may); kept by lookup
	public function lookupStarts(lookup:Int):haxe.io.Bytes {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		var par = isParallel();
		if (par) {
			lock.acquire();
			var b = startsCache.get(lookup, null);
			lock.release();
			if (b != null) return b;
		} else {
			var b = startsCache.get(lookup, null);
			if (b != null) return b;
		}
		#else
		var b = startsCache.get(lookup, null);
		if (b != null) return b;
		#end
		var out = haxe.io.Bytes.alloc(numGlyphs + 1);
		var t = gsubSubtables(lookup);
		for (st in t.subtables) {
			var format = u16(data, st);
			// (format 3 of a context: its first input coverage)
			var c = if (t.type == 6 && format == 3) st + u16(data, st + 6 + 2 * u16(data, st + 2)) else if (t.type == 5 && format == 3) st + u16(data, st + 6) else
				st + u16(data, st + 2);
			var n = u16(data, c + 2);
			if (u16(data, c) == 1)
				for (k in 0...n) {
					var g = u16(data, c + 4 + 2 * k);
					if (g < out.length) out.set(g, 1);
				}
			else
				for (k in 0...n) {
					var r = c + 4 + 6 * k, end = u16(data, r + 2);
					for (g in u16(data, r)...end + 1)
						if (g < out.length) out.set(g, 1);
				}
		}
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (par) {
			lock.acquire();
			var existing = startsCache.get(lookup, null);
			if (existing != null) {
				lock.release();
				return existing;
			}
			startsCache.set(lookup, out);
			lock.release();
			return out;
		}
		#end
		startsCache.set(lookup, out);
		return out;
	}

	var startsCache = new IntTable<haxe.io.Bytes>();

	// a (chained) context substitution lookup's match at ids[at] (types 5
	// and 6, each format; what comes before and after from start to end):
	// the input's length and its substitutions (pairs of a position in the
	// input and the lookup to apply there); null: none
	public function context(lookup:Int, ids:Array<Int>, at:Int, start:Int, end:Int):Null<{length:Int, records:Array<Int>}> {
		var l = gsubSubtables(lookup);
		if (l.type != 5 && l.type != 6) return null;
		for (st in l.subtables) {
			var r = l.type == 6 ? chainRule(st, ids, at, start, end) : contextRule(st, ids, at, end);
			if (r != null) return r;
		}
		return null;
	}

	function records(p:Int, n:Int):Array<Int> {
		var out = [];
		for (k in 0...n) {
			out.push(u16(data, p + 4 * k));
			out.push(u16(data, p + 4 * k + 2));
		}
		return out;
	}

	function chainRule(st:Int, ids:Array<Int>, at:Int, start:Int, end:Int):Null<{length:Int, records:Array<Int>}> {
		var format = u16(data, st);
		if (format == 3) {
			var nb = u16(data, st + 2), b = st + 4, p = b + 2 * nb;
			var ni = u16(data, p), inp = p + 2;
			p = inp + 2 * ni;
			var nl = u16(data, p), la = p + 2;
			p = la + 2 * nl;
			if (ni == 0 || at - nb < start || at + ni + nl > end) return null;
			for (k in 0...ni)
				if (coverage(st + u16(data, inp + 2 * k), ids[at + k]) < 0) return null;
			for (k in 0...nb)
				if (coverage(st + u16(data, b + 2 * k), ids[at - 1 - k]) < 0) return null;
			for (k in 0...nl)
				if (coverage(st + u16(data, la + 2 * k), ids[at + ni + k]) < 0) return null;
			return {length: ni, records: records(p + 2, u16(data, p))};
		}
		if (format != 1 && format != 2) return null;
		if (coverage(st + u16(data, st + 2), ids[at]) < 0) return null;
		// (format 1: rules by the first glyph's coverage index, of glyphs; 2: by its class, of classes)
		var bc = 0, ic = 0, lc = 0, index = coverage(st + u16(data, st + 2), ids[at]), sets = st + 4;
		if (format == 2) {
			bc = st + u16(data, st + 4);
			ic = st + u16(data, st + 6);
			lc = st + u16(data, st + 8);
			index = classOf(ic, ids[at]);
			sets = st + 10;
		}
		if (index >= u16(data, sets) || u16(data, sets + 2 + 2 * index) == 0) return null;
		var set = st + u16(data, sets + 2 + 2 * index);
		for (k in 0...u16(data, set)) {
			var p = set + u16(data, set + 2 + 2 * k);
			var nb = u16(data, p), b = p + 2;
			p = b + 2 * nb;
			var ni = u16(data, p), inp = p + 2;
			p = inp + 2 * (ni - 1);
			var nl = u16(data, p), la = p + 2;
			p = la + 2 * nl;
			if (ni == 0 || at - nb < start || at + ni + nl > end) continue;
			var ok = true;
			for (j in 1...ni)
				if (ok && (format == 1 ? ids[at + j] : classOf(ic, ids[at + j])) != u16(data, inp + 2 * (j - 1))) ok = false;
			for (j in 0...nb)
				if (ok && (format == 1 ? ids[at - 1 - j] : classOf(bc, ids[at - 1 - j])) != u16(data, b + 2 * j)) ok = false;
			for (j in 0...nl)
				if (ok && (format == 1 ? ids[at + ni + j] : classOf(lc, ids[at + ni + j])) != u16(data, la + 2 * j)) ok = false;
			if (ok) return {length: ni, records: records(p + 2, u16(data, p))};
		}
		return null;
	}

	function contextRule(st:Int, ids:Array<Int>, at:Int, end:Int):Null<{length:Int, records:Array<Int>}> {
		var format = u16(data, st);
		if (format == 3) {
			var ni = u16(data, st + 2), ns = u16(data, st + 4);
			if (ni == 0 || at + ni > end) return null;
			for (k in 0...ni)
				if (coverage(st + u16(data, st + 6 + 2 * k), ids[at + k]) < 0) return null;
			return {length: ni, records: records(st + 6 + 2 * ni, ns)};
		}
		if (format != 1 && format != 2) return null;
		var index = coverage(st + u16(data, st + 2), ids[at]);
		if (index < 0) return null;
		var cd = 0, sets = st + 4;
		if (format == 2) {
			cd = st + u16(data, st + 4);
			index = classOf(cd, ids[at]);
			sets = st + 6;
		}
		if (index >= u16(data, sets) || u16(data, sets + 2 + 2 * index) == 0) return null;
		var set = st + u16(data, sets + 2 + 2 * index);
		for (k in 0...u16(data, set)) {
			var r = set + u16(data, set + 2 + 2 * k);
			var ni = u16(data, r), ns = u16(data, r + 2);
			if (ni == 0 || at + ni > end) continue;
			var ok = true;
			for (j in 1...ni)
				if (ok && (format == 1 ? ids[at + j] : classOf(cd, ids[at + j])) != u16(data, r + 4 + 2 * (j - 1))) ok = false;
			if (ok) return {length: ni, records: records(r + 4 + 2 * (ni - 1), ns)};
		}
		return null;
	}

	var gdefClasses = -2;

	public var hasGlyphClasses(get, never):Bool;

	function get_hasGlyphClasses():Bool {
		glyphClass(0);
		return gdefClasses >= 0;
	}

	// the lookups of the features mark and mkmk for a script, in the lookup list's order
	public function markLookups(script:String):Array<Int> {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		var par = isParallel();
		if (par) {
			lock.acquire();
			var cached = markCache.get(script);
			lock.release();
			if (cached != null) return cached;
		} else {
			var cached = markCache.get(script);
			if (cached != null) return cached;
		}
		#else
		var cached = markCache.get(script);
		if (cached != null) return cached;
		#end
		var out = gposLookups(script, "mark").concat(gposLookups(script, "mkmk"));
		out.sort(Reflect.compare);
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (par) {
			lock.acquire();
			var existing = markCache.get(script);
			if (existing != null) {
				lock.release();
				return existing;
			}
			markCache.set(script, out);
			lock.release();
			return out;
		}
		#end
		markCache.set(script, out);
		return out;
	}

	var markCache = new Map<String, Array<Int>>();

	// a mark attachment lookup's place for a mark: the offset (font units) from
	// the glyph it attaches to (base: a base glyph, or a ligature with its
	// component; prev: the mark before it) to the mark's origin, and whether
	// it attaches to prev (null: the lookup does not apply)
	public function markAttachment(lookup:Int, base:Int, component:Int, prev:Int, mark:Int):Null<{x:Int, y:Int, toPrev:Bool}> {
		var l = subtables("GPOS", lookup, 9);
		if (l.type < 4 || l.type > 6) return null;
		for (st in l.subtables) {
			if (u16(data, st) != 1) continue;
			var to = l.type == 6 ? prev : base;
			if (to < 0) continue;
			var mi = coverage(st + u16(data, st + 2), mark);
			if (mi < 0) continue;
			var bi = coverage(st + u16(data, st + 4), to);
			if (bi < 0) continue;
			var classes = u16(data, st + 6);
			var marks = st + u16(data, st + 8), bases = st + u16(data, st + 10);
			if (mi >= u16(data, marks) || bi >= u16(data, bases)) continue;
			var mr = marks + 2 + 4 * mi;
			var cls = u16(data, mr), ma = marks + u16(data, mr + 2);
			if (cls >= classes) continue;
			var anchor = 0;
			if (l.type == 5) {
				// (a ligature: its components' anchors, the last one for a component past them)
				var attach = bases + u16(data, bases + 2 + 2 * bi);
				var count = u16(data, attach);
				if (count == 0) continue;
				var c = component < 0 || component >= count ? count - 1 : component;
				var o = u16(data, attach + 2 + 2 * (c * classes + cls));
				if (o != 0) anchor = attach + o;
			} else {
				var o = u16(data, bases + 2 + 2 * (bi * classes + cls));
				if (o != 0) anchor = bases + o;
			}
			if (anchor == 0) continue;
			return {x: s16(data, anchor + 2) - s16(data, ma + 2), y: s16(data, anchor + 4) - s16(data, ma + 4), toPrev: l.type == 6};
		}
		return null;
	}

	// a pair adjustment subtable's change to the first glyph's advance (NONE: it does not cover the pair)
	function pairAdjustment(st:Int, left:Int, right:Int):Int {
		var ci = coverage(st + u16(data, st + 2), left);
		if (ci < 0) return NONE;
		var f1 = u16(data, st + 4), f2 = u16(data, st + 6);
		var s1 = valueSize(f1), s2 = valueSize(f2);
		if (u16(data, st) == 1) {
			if (ci >= u16(data, st + 8)) return NONE;
			var set = st + u16(data, st + 10 + 2 * ci);
			var n = u16(data, set), rec = 2 + s1 + s2;
			var lo = 0, hi = n - 1;
			while (lo <= hi) {
				var mid = (lo + hi) >> 1, r = set + 2 + rec * mid;
				var g = u16(data, r);
				if (g < right) lo = mid + 1 else if (g > right) hi = mid - 1 else return xAdvance(r + 2, f1);
			}
			return NONE;
		}
		if (u16(data, st) != 2) return NONE;
		var c1 = classOf(st + u16(data, st + 8), left), c2 = classOf(st + u16(data, st + 10), right);
		var n1 = u16(data, st + 12), n2 = u16(data, st + 14);
		if (c1 >= n1 || c2 >= n2) return 0;
		return xAdvance(st + 16 + (c1 * n2 + c2) * (s1 + s2), f1);
	}

	// a value record's size (two bytes a field) and its XAdvance (format bit 4: after XPlacement, YPlacement)
	static function valueSize(format:Int):Int {
		var n = 0;
		for (b in 0...8)
			if (format & (1 << b) != 0) n += 2;
		return n;
	}

	function xAdvance(p:Int, format:Int):Int {
		if (format & 4 == 0) return 0;
		return s16(data, p + (format & 1 != 0 ? 2 : 0) + (format & 2 != 0 ? 2 : 0));
	}

	// a coverage table's index of a glyph (-1: not covered)
	function coverage(c:Int, g:Int):Int {
		var n = u16(data, c + 2);
		var lo = 0, hi = n - 1;
		if (u16(data, c) == 1) {
			while (lo <= hi) {
				var mid = (lo + hi) >> 1, v = u16(data, c + 4 + 2 * mid);
				if (v < g) lo = mid + 1 else if (v > g) hi = mid - 1 else return mid;
			}
			return -1;
		}
		while (lo <= hi) {
			var mid = (lo + hi) >> 1, r = c + 4 + 6 * mid;
			if (g < u16(data, r)) hi = mid - 1 else if (g > u16(data, r + 2)) lo = mid + 1 else return u16(data, r + 4) + g - u16(data, r);
		}
		return -1;
	}

	// a class definition table's class of a glyph (0: the rest)
	function classOf(c:Int, g:Int):Int {
		if (u16(data, c) == 1) {
			var start = u16(data, c + 2), n = u16(data, c + 4);
			return g >= start && g < start + n ? u16(data, c + 6 + 2 * (g - start)) : 0;
		}
		var lo = 0, hi = u16(data, c + 2) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1, r = c + 4 + 6 * mid;
			if (g < u16(data, r)) hi = mid - 1 else if (g > u16(data, r + 2)) lo = mid + 1 else return u16(data, r + 4);
		}
		return 0;
	}

	// --- colour glyphs ---

	// whether glyphs have colour: bitmaps (CBDT, sbix) or layers (COLR)
	public var hasColor(default, null) = false;

	// a glyph's colour bitmap for a size in pixels (the strike nearest above,
	// else the largest): a PNG file, its strike's pixels per em, and its
	// place in those pixels (from the glyph's origin: left, top above the
	// baseline; its size); null: none
	public function colorBitmap(g:Int, size:Float):Null<{png:Bytes, ppem:Int, left:Int, top:Int, width:Int, height:Int}> {
		if (tables.exists("CBLC") && tables.exists("CBDT")) return cbdt(g, size, true);
		if (tables.exists("sbix")) return sbix(g, size);
		return null;
	}

	// a glyph's advance at a size, in pixels: a colour bitmap's own (CBDT's
	// metrics, as Skia measures them) in a font of bitmaps only, else hmtx's
	public function advanceAt(g:Int, size:Float):Float {
		if (bitmapsOnly && tables.exists("CBLC")) {
			var b = cbdt(g, size, false);
			if (b != null && b.advance > 0) return b.advance * size / b.ppem;
		}
		return advance(g) * size / unitsPerEm;
	}

	function cbdt(g:Int, size:Float, withPng:Bool):Null<{png:Bytes, ppem:Int, left:Int, top:Int, width:Int, height:Int, advance:Int}> {
		var c = tables.get("CBLC"), d = tables.get("CBDT");
		var n = u32(data, c + 4), best = -1, bestPpem = 0;
		for (i in 0...n) {
			var r = c + 8 + 48 * i;
			if (g < u16(data, r + 40) || g > u16(data, r + 42)) continue;
			var ppem = data.get(r + 45);
			if (best < 0 || (bestPpem < size ? ppem > bestPpem : ppem >= size && ppem < bestPpem)) {
				best = r;
				bestPpem = ppem;
			}
		}
		if (best < 0) return null;
		var array = c + u32(data, best), count = u32(data, best + 8);
		for (k in 0...count) {
			var a = array + 8 * k, first = u16(data, a), last = u16(data, a + 2);
			if (g < first || g > last) continue;
			var sub = array + u32(data, a + 4);
			var indexFormat = u16(data, sub), imageFormat = u16(data, sub + 2), imageData = d + u32(data, sub + 4);
			// (where the glyph's data is, and the metrics the index gives: formats 2 and 5)
			var at = -1, big = -1;
			switch indexFormat {
				case 1:
					var o0 = u32(data, sub + 8 + 4 * (g - first)), o1 = u32(data, sub + 12 + 4 * (g - first));
					if (o1 > o0) at = imageData + o0;
				case 3:
					var o0 = u16(data, sub + 8 + 2 * (g - first)), o1 = u16(data, sub + 10 + 2 * (g - first));
					if (o1 > o0) at = imageData + o0;
				case 2:
					at = imageData + u32(data, sub + 8) * (g - first);
					big = sub + 12;
				case 4:
					var m = u32(data, sub + 8);
					for (j in 0...m)
						if (u16(data, sub + 12 + 4 * j) == g) at = imageData + u16(data, sub + 14 + 4 * j);
				case 5:
					var m = u32(data, sub + 20);
					for (j in 0...m)
						if (u16(data, sub + 24 + 2 * j) == g) at = imageData + u32(data, sub + 8) * j;
					big = sub + 12;
				case _:
			}
			if (at < 0) return null;
			// image formats 17 (small metrics), 18 (big metrics), 19 (the index's): a PNG
			var h = 0, w = 0, bx = 0, by = 0, len = 0, png = 0, adv = 0;
			switch imageFormat {
				case 17:
					h = data.get(at);
					w = data.get(at + 1);
					bx = s8(data.get(at + 2));
					by = s8(data.get(at + 3));
					adv = data.get(at + 4);
					len = u32(data, at + 5);
					png = at + 9;
				case 18:
					h = data.get(at);
					w = data.get(at + 1);
					bx = s8(data.get(at + 2));
					by = s8(data.get(at + 3));
					adv = data.get(at + 4);
					len = u32(data, at + 8);
					png = at + 12;
				case 19 if (big >= 0):
					h = data.get(big);
					w = data.get(big + 1);
					bx = s8(data.get(big + 2));
					by = s8(data.get(big + 3));
					adv = data.get(big + 4);
					len = u32(data, at);
					png = at + 4;
				case _:
					return null;
			}
			return {png: withPng ? data.sub(png, len) : null, ppem: bestPpem, left: bx, top: by, width: w, height: h, advance: adv};
		}
		return null;
	}

	// sbix: per strike, each glyph's PNG with its origin (its bottom left from the glyph's, in the strike's pixels); 'dupe': another glyph's
	function sbix(g:Int, size:Float):Null<{png:Bytes, ppem:Int, left:Int, top:Int, width:Int, height:Int}> {
		if (g < 0 || g >= numGlyphs) return null;
		var t = tables.get("sbix"), n = u32(data, t + 4), best = -1, bestPpem = 0;
		for (i in 0...n) {
			var st = t + u32(data, t + 8 + 4 * i), ppem = u16(data, st);
			if (best < 0 || (bestPpem < size ? ppem > bestPpem : ppem >= size && ppem < bestPpem)) {
				best = st;
				bestPpem = ppem;
			}
		}
		if (best < 0) return null;
		var id = g;
		for (_ in 0...4) {
			var o0 = u32(data, best + 4 + 4 * id), o1 = u32(data, best + 8 + 4 * id);
			if (o1 - o0 < 8) return null;
			var at = best + o0, type = data.getString(at + 4, 4);
			if (type == "dupe") {
				id = u16(data, at + 8);
				continue;
			}
			if (type != "png ") return null;
			var png = data.sub(at + 8, o1 - o0 - 8);
			if (png.length < 24) return null;
			var w = u32(png, 16), h = u32(png, 20);
			return {png: png, ppem: bestPpem, left: s16(data, at), top: s16(data, at + 2) + h, width: w, height: h};
		}
		return null;
	}

	var colrRead:Null<Colr> = null;
	var colrChecked = false;

	// COLR and CPAL read (null: a font without them, or one they don't read in)
	public var colr(get, never):Null<Colr>;

	function get_colr():Null<Colr> {
		if (colrChecked) return colrRead;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			lock.acquire();
			if (!colrChecked) {
				if (tables.exists("COLR")) {
					var cpal = tables.exists("CPAL") ? tables.get("CPAL") : -1;
					colrRead = try new Colr(data, tables.get("COLR"), lengths.get("COLR"), cpal, cpal < 0 ? 0 : lengths.get("CPAL")) catch (_:String) null;
				}
				colrChecked = true;
			}
			var r = colrRead;
			lock.release();
			return r;
		}
		#end
		if (tables.exists("COLR")) {
			var cpal = tables.exists("CPAL") ? tables.get("CPAL") : -1;
			colrRead = try new Colr(data, tables.get("COLR"), lengths.get("COLR"), cpal, cpal < 0 ? 0 : lengths.get("CPAL")) catch (_:String) null;
		}
		colrChecked = true;
		return colrRead;
	}

	// a glyph's colour paint (COLR, version 1's or version 0's layers), null: none
	public function colorPaint(g:Int):Null<ColorPaint> {
		var c = colr;
		return c == null ? null : c.paint(g, coords);
	}

	// a glyph's colour layers (COLR version 0, CPAL's first palette): each a
	// glyph drawn over the ones before in its colour (ARGB; -1: the text's
	// colour); null: none
	public function colorLayers(g:Int):Null<Array<{glyph:Int, color:Int}>> {
		if (!tables.exists("COLR") || !tables.exists("CPAL")) return null;
		var c = tables.get("COLR"), n = u16(data, c + 2), base = c + u32(data, c + 4), layers = c + u32(data, c + 8);
		var lo = 0, hi = n - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1, r = base + 6 * mid, id = u16(data, r);
			if (id < g) lo = mid + 1 else if (id > g) hi = mid - 1 else {
				var first = u16(data, r + 2), count = u16(data, r + 4);
				var cp = tables.get("CPAL"), entries = u16(data, cp + 2), records = cp + u32(data, cp + 8), palette = u16(data, cp + 12);
				return [
					for (k in 0...count) {
						var l = layers + 4 * (first + k), index = u16(data, l + 2);
						var color = -1;
						if (index != 0xFFFF && index < entries) {
							var q = records + 4 * (palette + index);
							// (BGRA bytes)
							color = (data.get(q + 3) << 24) | (data.get(q + 2) << 16) | (data.get(q + 1) << 8) | data.get(q);
						}
						{glyph: u16(data, l), color: color};
					}
				];
			}
		}
		return null;
	}

	// --- outlines ---

	// the glyph's bounding box in font units (xMin, yMin, xMax, yMax; all 0 when empty)
	public function bounds(g:Int):Array<Int> {
		if (g < 0 || g >= numGlyphs || bitmapsOnly) return [0, 0, 0, 0];
		if (cff != null) return cff.bounds(g);
		if (coords != null) {
			// (an instance's: its varied points', control points included)
			var b = new Bounds();
			outline(g, b);
			return b.empty ? [0, 0, 0, 0] : [Math.floor(b.x0), Math.floor(b.y0), Math.ceil(b.x1), Math.ceil(b.y1)];
		}
		var start = loca(g), end = loca(g + 1);
		if (end <= start) return [0, 0, 0, 0];
		var p = glyf + start;
		return [s16(data, p + 2), s16(data, p + 4), s16(data, p + 6), s16(data, p + 8)];
	}

	// the glyph's box in font units, without an Array (GlyphAtlas's): boxX0,
	// boxY0, boxX1, boxY1; false when empty (all 0)
	@:allow(helder.engine.text, helder.platform) var boxX0 = 0;
	@:allow(helder.engine.text, helder.platform) var boxY0 = 0;
	@:allow(helder.engine.text, helder.platform) var boxX1 = 0;
	@:allow(helder.engine.text, helder.platform) var boxY1 = 0;

	@:allow(helder.engine.text, helder.platform) function box(g:Int):Bool {
		boxX0 = boxY0 = boxX1 = boxY1 = 0;
		if (g < 0 || g >= numGlyphs || bitmapsOnly) return false;
		if (cff != null || coords != null) {
			var b = bounds(g);
			boxX0 = b[0];
			boxY0 = b[1];
			boxX1 = b[2];
			boxY1 = b[3];
		} else {
			var start = loca(g), end = loca(g + 1);
			if (end <= start) return false;
			var p = glyf + start;
			boxX0 = s16(data, p + 2);
			boxY0 = s16(data, p + 4);
			boxX1 = s16(data, p + 6);
			boxY1 = s16(data, p + 8);
		}
		return boxX1 > boxX0 && boxY1 > boxY0;
	}

	// the glyph's outline in font units, y up: each contour a closed list of
	// segments (a line, a quadratic curve through a control point, or CFF's
	// cubic curves through two)
	public function outline(g:Int, out:Outline, ?transform:Array<Float>) {
		var s = outlineScratch();
		s.depth = 0;
		s.parts = 0;
		s.points = 0;
		if (transform == null) outlineAt(s, g, out, 1, 0, 0, 1, 0, 0) else
			outlineAt(s, g, out, transform[0], transform[1], transform[2], transform[3], transform[4], transform[5]);
	}

	final mainScratch = new OutlineScratch();

	inline function outlineScratch():OutlineScratch {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (isParallel()) {
			var s = outlineTls.value;
			if (s == null) outlineTls.value = s = new OutlineScratch();
			return s;
		}
		#end
		return mainScratch;
	}

	// (transformed: x' = a x + c y + e, y' = b x + d y + f)
	function outlineAt(s:OutlineScratch, g:Int, out:Outline, a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		if (g < 0 || g >= numGlyphs || bitmapsOnly) return;
		if (cff != null) {
			// (the transform applied to its points: the CFF interpreter's are font units)
			if (a == 1 && b == 0 && c == 0 && d == 1 && e == 0 && f == 0) cff.outline(g, out) else {
				if (s.moved == null) s.moved = new Transformed();
				s.moved.set(out, a, b, c, d, e, f);
				cff.outline(g, s.moved);
			}
			return;
		}
		var start = loca(g), end = loca(g + 1);
		if (end <= start) return; // (an empty glyph: a space)
		var p = glyf + start;
		var contours = s16(data, p);
		s.glyphAt = g;
		if (contours >= 0) simple(s, p, contours, out, a, b, c, d, e, f) else composite(s, p, out, a, b, c, d, e, f);
	}

	function simple(s:OutlineScratch, p:Int, contours:Int, out:Outline, ta:Float, tb:Float, tc:Float, td:Float, te:Float, tf:Float) {
		if (s.ends.length < contours) s.ends = new Vector(contours * 2);
		var ends = s.ends;
		for (i in 0...contours)
			ends[i] = u16(data, p + 10 + 2 * i);
		var n = contours == 0 ? 0 : ends[contours - 1] + 1;
		if ((s.points += n) > MAX_POINTS) return;
		var q = p + 10 + 2 * contours;
		q += 2 + u16(data, q); // (the instructions)
		if (s.flags.length < n) {
			s.flags = new Vector(n * 2);
			s.xs = new Vector(n * 2);
			s.ys = new Vector(n * 2);
		}
		var flags = s.flags, xs = s.xs, ys = s.ys;
		var i = 0;
		while (i < n) {
			var f = data.get(q++);
			flags[i++] = f;
			if (f & 8 != 0) {
				var r = data.get(q++);
				while (r-- > 0 && i < n)
					flags[i++] = f;
			}
		}
		var v = 0;
		for (i in 0...n) {
			var f = flags[i];
			if (f & 2 != 0) {
				var d = data.get(q++);
				v += f & 16 != 0 ? d : -d;
			} else if (f & 16 == 0) {
				v += s16(data, q);
				q += 2;
			}
			xs[i] = v;
		}
		v = 0;
		for (i in 0...n) {
			var f = flags[i];
			if (f & 4 != 0) {
				var d = data.get(q++);
				v += f & 32 != 0 ? d : -d;
			} else if (f & 32 == 0) {
				v += s16(data, q);
				q += 2;
			}
			ys[i] = v;
		}
		// (an instance: the points moved by their deltas, the origin by the first phantom point's)
		if (coords != null) {
			var dx = zeros(n + 4), dy = zeros(n + 4);
			vars.deltas(s.glyphAt, coords, n + 4, xs, ys, [for (i in 0...contours) ends[i]], dx, dy);
			for (i in 0...n) {
				xs[i] += dx[i] - dx[n];
				ys[i] += dy[i];
			}
		}
		// transformed points
		for (i in 0...n) {
			var x = xs[i], y = ys[i];
			xs[i] = ta * x + tc * y + te;
			ys[i] = tb * x + td * y + tf;
		}
		// (a damaged glyph's ends that go back: each contour after drew the
		// points again, hundreds of contours millions of segments; each
		// point drawn once)
		var start = 0;
		for (c in 0...contours) {
			var e = ends[c];
			if (e < start - 1 || e >= n) break;
			var count = e - start + 1;
			if (count >= 2) contour(xs, ys, flags, start, count, out);
			start = e + 1;
		}
	}

	// one contour of on- and off-curve points: implied on-curve points
	// between two off-curve ones
	function contour(xs:Vector<Float>, ys:Vector<Float>, flags:Vector<Int>, s:Int, n:Int, out:Outline) {
		inline function on(i:Int)
			return flags[s + (i % n)] & 1 != 0;
		inline function x(i:Int)
			return xs[s + (i % n)];
		inline function y(i:Int)
			return ys[s + (i % n)];
		// start at an on-curve point (or between two off-curve ones)
		var first = -1;
		for (i in 0...n)
			if (on(i)) {
				first = i;
				break;
			}
		var sx:Float, sy:Float;
		if (first < 0) {
			sx = (x(0) + x(1)) / 2;
			sy = (y(0) + y(1)) / 2;
			first = 0;
		} else {
			sx = x(first);
			sy = y(first);
		}
		out.moveTo(sx, sy);
		var cx = 0.0, cy = 0.0, control = false;
		for (k in 1...n + 1) {
			var i = first + k;
			var px = x(i), py = y(i);
			if (on(i)) {
				if (control) out.quadTo(cx, cy, px, py) else out.lineTo(px, py);
				control = false;
			} else {
				if (control) {
					var mx = (cx + px) / 2, my = (cy + py) / 2;
					out.quadTo(cx, cy, mx, my);
				}
				cx = px;
				cy = py;
				control = true;
			}
		}
		if (control) out.quadTo(cx, cy, sx, sy);
		out.close();
	}

	function composite(s:OutlineScratch, p:Int, out:Outline, ta:Float, tb:Float, tc:Float, td:Float, te:Float, tf:Float) {
		var q = p + 10;
		// (an instance: the components' offsets moved by their deltas)
		var dxs:Null<haxe.ds.Vector<Float>> = null, dys:Null<haxe.ds.Vector<Float>> = null, n = 0;
		if (coords != null) {
			var r = q;
			while (true) {
				var flags = u16(data, r);
				n++;
				r += 4 + (flags & 1 != 0 ? 4 : 2) + (flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0);
				if (flags & 0x20 == 0) break;
			}
			dxs = zeros(n + 4);
			dys = zeros(n + 4);
			vars.deltas(s.glyphAt, coords, n + 4, null, null, null, dxs, dys);
		}
		var k = 0;
		while (true) {
			var flags = u16(data, q), g = u16(data, q + 2);
			q += 4;
			var dx = 0.0, dy = 0.0;
			if (flags & 1 != 0) {
				dx = s16(data, q);
				dy = s16(data, q + 2);
				q += 4;
			} else {
				dx = s8(data.get(q));
				dy = s8(data.get(q + 1));
				q += 2;
			}
			var a = 1.0, b = 0.0, c = 0.0, d = 1.0;
			if (flags & 8 != 0) {
				a = d = f2dot14(q);
				q += 2;
			} else if (flags & 0x40 != 0) {
				a = f2dot14(q);
				d = f2dot14(q + 2);
				q += 4;
			} else if (flags & 0x80 != 0) {
				a = f2dot14(q);
				b = f2dot14(q + 2);
				c = f2dot14(q + 4);
				d = f2dot14(q + 6);
				q += 8;
			}
			if (dxs != null) {
				dx += dxs[k] - dxs[n];
				dy += dys[k];
			}
			k++;
			// (ARGS_ARE_XY_VALUES assumed: point matching is rare)
			if (s.depth >= MAX_DEPTH || ++s.parts > MAX_PARTS) return;
			s.depth++;
			outlineAt(s, g, out, ta * a + tc * b, tb * a + td * b, ta * c + tc * d, tb * c + td * d, ta * dx + tc * dy + te, tb * dx + td * dy + tf);
			s.depth--;
			if (flags & 0x20 == 0) break;
		}
	}

	// (a damaged font's composite glyphs: one that holds itself recursed
	// until the stack ran out, a few that hold each other fanned out to
	// gigabytes of path, each level's scale compounding. Fonts nest a few
	// levels, a glyph of all its components some thousands of points:
	// HarfBuzz's bounds, about)
	static inline var MAX_DEPTH = 6;
	static inline var MAX_PARTS = 256;
	static inline var MAX_POINTS = 20000;

	inline function f2dot14(p:Int):Float
		return s16(data, p) / 16384;

	inline function loca(g:Int):Int {
		var l = locaAt;
		return longLoca ? u32(data, l + 4 * g) : u16(data, l + 2 * g) * 2;
	}

	// --- tables ---

	function chooseCmap(required:Bool) {
		if (!tables.exists("cmap")) {
			if (required) throw "FontFile: no cmap table";
			cmap = -1;
			return;
		}
		var c = tables.get("cmap");
		var n = u16(data, c + 2);
		var best = -1, bestScore = -1;
		for (i in 0...n) {
			var r = c + 4 + 8 * i;
			var platform = u16(data, r), encoding = u16(data, r + 2), off = c + u32(data, r + 4);
			var format = u16(data, off);
			// full Unicode (format 12) over the BMP (format 4)
			var score = switch [platform, encoding, format] {
				case [3, 10, 12] | [0, 4, 12] | [0, 6, 12]: 3;
				case [3, 1, 4] | [0, 3, 4] | [0, 1, 4] | [0, 0, 4]: 2;
				case [3, 0, 4]: 1;
				case _: -1;
			}
			if (score > bestScore) {
				bestScore = score;
				best = off;
			}
		}
		if (best < 0 && !required) {
			cmap = -1;
			return;
		}
		if (best < 0) throw "FontFile: no Unicode character map";
		cmap = best;
		cmapFormat = u16(data, best);
	}

	function lookup(cp:Int):Int {
		var c = cmap;
		if (c < 0) return 0;
		if (cmapFormat == 12) {
			var groups = u32(data, c + 12);
			var lo = 0, hi = groups - 1;
			while (lo <= hi) {
				var mid = (lo + hi) >> 1, g = c + 16 + 12 * mid;
				var start = u32(data, g), end = u32(data, g + 4);
				if (cp < start) hi = mid - 1 else if (cp > end) lo = mid + 1 else return u32(data, g + 8) + cp - start;
			}
			return 0;
		}
		if (cp > 0xFFFF) return 0;
		var segX2 = u16(data, c + 6);
		var ends = c + 14, starts = ends + segX2 + 2, deltas = starts + segX2, ranges = deltas + segX2;
		var lo = 0, hi = (segX2 >> 1) - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var end = u16(data, ends + 2 * mid);
			if (cp > end) {
				lo = mid + 1;
				continue;
			}
			var start = u16(data, starts + 2 * mid);
			if (cp < start) {
				hi = mid - 1;
				continue;
			}
			var delta = u16(data, deltas + 2 * mid), range = u16(data, ranges + 2 * mid);
			if (range == 0) return (cp + delta) & 0xFFFF;
			var g = u16(data, ranges + 2 * mid + range + 2 * (cp - start));
			return g == 0 ? 0 : (g + delta) & 0xFFFF;
		}
		return 0;
	}

	function readKern() {
		kernPairs = new IntTable();
		if (!tables.exists("kern")) return;
		var k = tables.get("kern");
		if (u16(data, k) != 0) return; // (Apple's version 1 table: not read)
		var n = u16(data, k + 2), p = k + 4;
		for (_ in 0...n) {
			var len = u16(data, p + 2), coverage = u16(data, p + 4);
			// format 0, horizontal, not minimum or cross-stream
			if (coverage >> 8 == 0 && coverage & 7 == 1) {
				var pairs = u16(data, p + 6);
				for (i in 0...pairs) {
					var r = p + 14 + 6 * i;
					kernPairs.set((u16(data, r) << 16) | u16(data, r + 2), s16(data, r + 4));
				}
			}
			p += len;
		}
	}

	function readNames() {
		if (!tables.exists("name")) return;
		var t = tables.get("name");
		var count = u16(data, t + 2), strings = t + u16(data, t + 4);
		var fam = new Map<Int, String>(), sub = new Map<Int, String>(), psRank = -1;
		for (i in 0...count) {
			var r = t + 6 + 12 * i;
			var platform = u16(data, r), encoding = u16(data, r + 2), language = u16(data, r + 4), id = u16(data, r + 6);
			if (id != 1 && id != 2 && id != 6 && id != 16 && id != 17) continue;
			var len = u16(data, r + 8), off = strings + u16(data, r + 10);
			var s:String = null;
			if (platform == 3 && (encoding == 1 || encoding == 10) && (language == 0x409 || !fam.exists(id + 100))) s = utf16be(off, len);
			else if (platform == 1 && encoding == 0) s = data.getString(off, len);
			else if (platform == 0) s = utf16be(off, len);
			if (s == null) continue;
			// (English, Windows' names first)
			var rank = platform == 3 && language == 0x409 ? 3 : platform == 3 ? 2 : platform == 0 ? 1 : 0;
			var key = id * 10 + rank;
			if (id == 6) {
				if (rank >= psRank) {
					psRank = rank;
					postScriptName = s;
				}
			} else if (id == 1 || id == 16) fam.set(key, s) else sub.set(key, s);
		}
		function best(m:Map<Int, String>, ids:Array<Int>):String {
			for (id in ids)
				for (rank in [3, 2, 1, 0])
					if (m.exists(id * 10 + rank)) return m.get(id * 10 + rank);
			return "";
		}
		family = best(fam, [16, 1]);
		subfamily = best(sub, [17, 2]);
	}

	function utf16be(off:Int, len:Int):String {
		var b = new StringBuf();
		var i = 0;
		while (i + 1 < len) {
			var c = u16(data, off + i);
			i += 2;
			if (c >= 0xD800 && c < 0xDC00 && i + 1 < len) {
				var d = u16(data, off + i);
				i += 2;
				c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
			}
			b.addChar(c);
		}
		return b.toString();
	}

	public function toString():String
		return '$family $subfamily ($weight' + (italic ? ", italic" : "") + ")";

	static inline function u16(b:Bytes, p:Int):Int
		return (b.get(p) << 8) | b.get(p + 1);

	static inline function s16(b:Bytes, p:Int):Int {
		var v = u16(b, p);
		return v >= 0x8000 ? v - 0x10000 : v;
	}

	static inline function u32(b:Bytes, p:Int):Int
		return (b.get(p) << 24) | (b.get(p + 1) << 16) | (b.get(p + 2) << 8) | b.get(p + 3);

	static inline function s8(v:Int):Int
		return v >= 128 ? v - 256 : v;
}

// (the box of an outline's points, its control points included)
private class Bounds implements Outline {
	public var x0 = Math.POSITIVE_INFINITY;
	public var y0 = Math.POSITIVE_INFINITY;
	public var x1 = Math.NEGATIVE_INFINITY;
	public var y1 = Math.NEGATIVE_INFINITY;
	public var empty(get, never):Bool;

	public function new() {}

	inline function get_empty()
		return x0 > x1;

	inline function add(x:Float, y:Float) {
		if (x < x0) x0 = x;
		if (x > x1) x1 = x;
		if (y < y0) y0 = y;
		if (y > y1) y1 = y;
	}

	public function moveTo(x:Float, y:Float)
		add(x, y);

	public function lineTo(x:Float, y:Float)
		add(x, y);

	public function quadTo(cx:Float, cy:Float, x:Float, y:Float) {
		add(cx, cy);
		add(x, y);
	}

	public function cubicTo(c1x:Float, c1y:Float, c2x:Float, c2y:Float, x:Float, y:Float) {
		add(c1x, c1y);
		add(c2x, c2y);
		add(x, y);
	}

	public function close() {}
}

// an Outline's points through a transform (x' = a x + c y + e, y' = b x + d y + f)
private class Transformed implements Outline {
	var out:Outline;
	var a = 1.0;
	var b = 0.0;
	var c = 0.0;
	var d = 1.0;
	var e = 0.0;
	var f = 0.0;

	public function new() {}

	public function set(out:Outline, a:Float, b:Float, c:Float, d:Float, e:Float, f:Float) {
		this.out = out;
		this.a = a;
		this.b = b;
		this.c = c;
		this.d = d;
		this.e = e;
		this.f = f;
	}

	public function moveTo(x:Float, y:Float)
		out.moveTo(a * x + c * y + e, b * x + d * y + f);

	public function lineTo(x:Float, y:Float)
		out.lineTo(a * x + c * y + e, b * x + d * y + f);

	public function quadTo(cx:Float, cy:Float, x:Float, y:Float)
		out.quadTo(a * cx + c * cy + e, b * cx + d * cy + f, a * x + c * y + e, b * x + d * y + f);

	public function cubicTo(c1x:Float, c1y:Float, c2x:Float, c2y:Float, x:Float, y:Float)
		out.cubicTo(a * c1x + c * c1y + e, b * c1x + d * c1y + f, a * c2x + c * c2y + e, b * c2x + d * c2y + f, a * x + c * y + e, b * x + d * y + f);

	public function close()
		out.close();
}

// Per-thread scratch buffers for lock-free parallel FontFile.outline() reads.
private class OutlineScratch {
	public var moved:Null<Transformed> = null;
	public var ends = new Vector<Int>(16);
	public var flags = new Vector<Int>(128);
	public var xs = new Vector<Float>(128);
	public var ys = new Vector<Float>(128);
	public var glyphAt = 0;
	public var depth = 0;
	public var parts = 0;
	public var points = 0;

	public function new() {}
}

@:structInit
private class Lookup {
	public var type:Int;
	public var flag:Int;
	public var subtables:Array<Int>;
}

@:structInit class FontLigature {
	public var glyph:Int;
	public var count:Int;
}
