package helder.engine.ui.flow;

import helder.engine.text.FontFaces;
import helder.engine.text.FontFaces.FontFaceDescriptors;
import helder.engine.text.FontFaces.FontFaceStyle;
import helder.engine.text.FontFaces.FontStyle;
import helder.engine.text.FontFaces.Range;
import helder.engine.text.FontFeature;
import helder.engine.text.FontFile;
import helder.engine.text.FontSet;
import helder.engine.text.SystemFonts;
import helder.engine.ui.flow.InlineValues;

// The fonts of InlineStyles: font-family's list matched, a family the
// document's @font-face rules name by FontFaces (CSS Fonts 4 §5.2: its
// descriptors' ranges, unicode-range's composite faces), the others by
// SystemFonts (the first family there is, the others' faces tried after it
// for characters it lacks, then the system's fallbacks). A variable face
// is the instance the style asks for: wght, wdth, slnt or ital and opsz (at
// the size, font-optical-sizing: auto) from font-weight, font-stretch,
// font-style and font-size, font-variation-settings over them. A weight or
// style the face lacks is synthesized as font-synthesis allows: bold
// emboldened, italic or oblique slanted. font-feature-settings,
// font-kerning and font-variant-ligatures as OpenType features. Each set
// is made once and numbered (id: the shaped-word cache's key), with its
// metrics as Blink rounds them (ascent, descent and line gap to whole
// pixels), what line-height: normal and vertical-align read.
class InlineFonts {
	public static final shared = new InlineFonts(null, null, InlineShaper.shared);

	// (what a program with no font at all meets: out of a frame, through
	// App.onError (helder.core.async.Errors) and, in a browser, the page's error)
	public static final NO_FONT = "helder.engine.ui: no font to draw text with: none was found on this system and the program added none. "
		+ "Add one with Asset.font (a font file in the project), or SystemFonts.add its bytes. "
		+ "In a browser there are no system fonts: the page has helder's Inter (a page helder built) and the program's Asset.font fonts";

	final fonts:SystemFonts;
	final faces:Null<FontFaces>;
	// the shaper of these sets
	public var shaper(get, never):InlineShaper;
	// (the sets and their words: every document's without @font-face faces one, its own for another)
	var store:FontSets;
	final own:Null<InlineShaper>;
	var byStyle = new haxe.ds.ObjectMap<InlineStyle, Int>();
	var bySource = new haxe.ds.ObjectMap<{}, Int>();
	// (the lookups before the last restyle: one asked for again moved back, the rest let go at the next)
	var olderStyle = new haxe.ds.ObjectMap<InlineStyle, Int>();
	var olderSource = new haxe.ds.ObjectMap<{}, Int>();
	// (the last style asked for, and its set: runs of one style)
	var lastStyle:Null<InlineStyle> = null;
	var lastId = -1;
	var generation = FontFile.generation;
	var facesGeneration = 0;

	public function new(?fonts:SystemFonts, ?faces:FontFaces, ?shaper:InlineShaper) {
		this.fonts = fonts == null ? SystemFonts.get() : fonts;
		this.faces = faces;
		own = shaper;
		if (faces != null) facesGeneration = faces.generation;
		store = stored();
	}

	function stored():FontSets
		return own != null || faces != null && faces.size > 0 ? new FontSets(fonts, own ?? new InlineShaper()) : FontSets.shared(fonts);

	inline function refresh()
		if (generation != FontFile.generation || faces != null && facesGeneration != faces.generation) clear();

	function get_shaper():InlineShaper {
		refresh();
		return store.shaper;
	}

	// the number of a style's FontSet (set(id) is the set)
	public function idOf(style:InlineStyle):Int {
		refresh();
		if (style == lastStyle) return lastId;
		// (each style object once: styles are interned, so most are seen again; the key only for a style not seen)
		var known = byStyle.get(style);
		if (known == null) {
			// (another style of the same font's: a box's in a block of another width; or one asked for before the
			// last restyle)
			var source = style.fontSource();
			var sameSrc = (source : Dynamic) == (style : Dynamic);
			known = sameSrc ? olderStyle.get(style) : (bySource.get(source) ?? olderStyle.get(style) ?? olderSource.get(source));
			if (known != null) {
				byStyle.set(style, known);
				if (!sameSrc && !bySource.exists(source)) bySource.set(source, known);
			}
		}
		if (known != null) {
			lastStyle = style;
			return lastId = known;
		}
		var r:Request = {
			families: style.fontFamilies(),
			size: style.fontSize(),
			weight: style.fontWeight(),
			stretch: style.fontStretch(),
			style: switch style.fontStyle() {
				case InlineFontStyle.Italic: FontStyle.Italic;
				case InlineFontStyle.Oblique: FontStyle.Oblique(style.fontStyleAngle());
				case _: FontStyle.Normal;
			},
			synthesis: style.fontSynthesis(),
			optical: style.fontOpticalSizing(),
			features: featuresOf(style),
			variations: style.fontVariations(),
			emoji: style.fontEmoji(),
			adjust: style.fontSizeAdjust()
		};
		var key = r.families.join(",") + "|" + r.size + "|" + r.weight + "|" + r.stretch + "|" + Std.string(r.style) + "|" + (r.synthesis : Int) + "|"
			+ r.optical + "|" + (r.emoji : Int) + "|" + (r.features == null ? "" : FontFeature.key(r.features)) + "|"
			+ (r.variations == null ? "" : [for (k => v in r.variations) k + "=" + v].join(",")) + "|"
			+ (r.adjust == null ? "" : r.adjust.metric + "=" + r.adjust.value);
		var id = store.byKey.get(key) ?? store.add(key, make(r));
		byStyle.set(style, id);
		bySource.set(style.fontSource(), id);
		lastStyle = style;
		return lastId = id;
	}

	public inline function set(id:Int):FontSet
		return store.sets[id - store.base];

	// the metrics of a set, pixels: above the baseline, below it, the line
	// gap (each rounded, as Blink rounds them; exact: the font's own, as
	// print wants them), the x-height
	public inline function ascent(id:Int, exact = false):Float
		return exact ? store.ascents[id - store.base] : Math.round(store.ascents[id - store.base]) + store.talls[id - store.base];

	public inline function descent(id:Int, exact = false):Float
		return exact ? store.descents[id - store.base] : Math.round(store.descents[id - store.base]);

	public inline function lineGap(id:Int, exact = false):Float
		return exact ? store.gaps[id - store.base] : Math.round(store.gaps[id - store.base]);

	public inline function xHeight(id:Int):Float
		return store.xHeights[id - store.base];

	// line-height: normal's
	// (a face whose metrics @font-face overrides: their sum rounded, not each, as Chromium's)
	public function normalLineHeight(id:Int, exact = false):Float {
		var k = id - store.base;
		return !exact && store.sets[k].first.overridden ? Math.round(store.ascents[k] + store.descents[k] + store.gaps[k]) : ascent(id, exact)
			+ descent(id, exact) + lineGap(id, exact);
	}

	// The styles asked for let go (a box tree made again: its styles are
	// new objects, the old ones' kept would keep the old tree); their sets
	// stay, by their key.
	public function forget() {
		byStyle.clear();
		bySource.clear();
		olderStyle.clear();
		olderSource.clear();
		lastStyle = null;
	}

	// Styles swapped for others (a restyle): the lookups made since the last one older, those before it let go,
	// so the styles swapped out are not kept (a window resized across its sheets' media queries kept each one's,
	// 9 MB a resize of the HTML Standard's); one still in use moved back when asked for, its key not made again.
	public function restyled() {
		var s = olderStyle, o = olderSource;
		olderStyle = byStyle;
		olderSource = bySource;
		s.clear();
		o.clear();
		byStyle = s;
		bySource = o;
		lastStyle = null;
	}

	// (a font replaced since, or the document's faces changed: every set made again)
	function clear() {
		forget();
		store = stored();
		generation = FontFile.generation;
		if (faces != null) facesGeneration = faces.generation;
	}

	// (a generic family's keyword; a name in quotes, "serif", is a family's)
	public static function generic(name:String):Bool
		return switch name.toLowerCase() {
			case "serif" | "sans-serif" | "monospace" | "cursive" | "fantasy" | "system-ui" | "ui-sans-serif" | "ui-serif" | "ui-monospace" | "ui-rounded" | "math"
				| "emoji" | "fangsong":
				true;
			case _: false;
		}

	function make(r:Request):FontSet {
		// (each family there is, in order: the document's, else the system's; a named one neither has left out)
		var faces:Array<FontFile> = [], italic = !r.style.match(FontStyle.Normal);
		// (what the first family's face lacks: synthesized)
		var lacks:Null<{weight:Float, slanted:Bool}> = null;
		for (family in r.families) {
			var quoted = family.length > 1 && family.charAt(0) == '"' && family.charAt(family.length - 1) == '"';
			var name = quoted ? family.substr(1, family.length - 2) : family;
			var g = !quoted && generic(name);
			if (!g && this.faces != null && this.faces.has(name)) {
				var s:Int = r.synthesis;
				var matched = this.faces.match(name, r.weight, r.stretch, r.style, s & InlineSynthesis.Style != 0 || s & InlineSynthesis.Oblique == 0);
				for (k in 0...matched.length) {
					var m = matched[k], v = vary(m.file, m.weight, m.stretch, m.angle, m.style, r);
					if (!faces.contains(v.face)) faces.push(v.face);
					// (a face of a slanted style, whatever its axes give, or slanted by them: none synthesized)
					if (k == 0 && lacks == null) lacks = {weight: clamp(r.weight, m.weight), slanted: m.style != FontFaceStyle.Normal || v.slanted};
				}
				continue;
			}
			var f = g ? fonts.match(standIn(name), r.weight, italic) : fonts.named(name, r.weight, italic);
			if (f == null) continue;
			if (!g && f.family.toLowerCase() != name.toLowerCase()) continue;
			var own = FontFaceDescriptors.of(f), v = vary(f, own.weight, own.stretch, own.angle, own.style, r);
			f = v.face;
			if (!faces.contains(f)) faces.push(f);
			if (lacks == null) lacks = {weight: f.weight, slanted: f.italic && f.axes.length == 0 || v.slanted};
		}
		if (faces.length == 0) {
			var f = fonts.match("sans-serif", r.weight, italic);
			if (f == null) throw new haxe.Exception(NO_FONT);
			faces.push(f);
			lacks = {weight: f.weight, slanted: f.italic};
		}
		// (the first available font: the first whose unicode-range has the space)
		var first = faces[0];
		for (f in faces)
			if (inRange(f, " ".code)) {
				first = f;
				break;
			}
		var set = new FontSet(faces[0], faces.slice(1).concat(fallbacksAt(r.weight, italic)), r.size, fonts.fallbackFor, fonts.emojiFor);
		set.first = first;
		// (font-size-adjust, Fonts 5 §2.5: each face at the size that gives its metric that many ems; from-font, the
		// first available font's)
		var a = r.adjust;
		if (a != null) {
			var value = Math.isNaN(a.value) ? aspectOf(first, a.metric) : a.value, known = new Map<FontFile, Float>();
			set.adjust = f -> {
				var k = known.get(f);
				if (k == null) {
					var aspect = aspectOf(f, a.metric);
					known.set(f, k = aspect > 0 ? value / aspect : 1);
				}
				k;
			}
		}
		var s:Int = r.synthesis;
		set.bold = r.weight >= 600 && lacks.weight < 600 && s & InlineSynthesis.Weight != 0;
		set.oblique = italic && !lacks.slanted && (s & InlineSynthesis.Style != 0 || r.style.match(FontStyle.Oblique(_)) && s & InlineSynthesis.Oblique != 0);
		// (the face's own features, @font-face's, under the text's)
		var own = first.features;
		if (own != null) set.features = r.features == null ? own : [for (f in own) if (!Lambda.exists(r.features, x -> x.tag == f.tag)) f].concat(r.features);
		else if (r.features != null) set.features = r.features;
		set.presentation = r.emoji;
		return set;
	}

	// (a variable face's instance for the request: its axes the style's, as
	// far as its descriptors' ranges go (a face whose font-style is normal
	// is not slanted by its axes), font-variation-settings over them; the
	// face when that is its default. slanted: its slnt or ital set)
	static function vary(f:FontFile, weight:Range, stretch:Range, angle:Range, style:FontFaceStyle, r:Request):{face:FontFile, slanted:Bool} {
		var axes = f.axes;
		if (axes.length == 0) return {face: f, slanted: false};
		var v = new Map<String, Float>(), plain = true, slanted = false;
		for (a in axes) {
			var x = switch a.tag {
				case "wght": clamp(r.weight, weight);
				case "wdth": clamp(r.stretch, stretch);
				case "slnt": switch r.style {
						case FontStyle.Oblique(deg): -clamp(deg, angle);
						case FontStyle.Italic if (!hasAxis(f, "ital")): -clamp(14, angle);
						case _: 0;
					}
				case "ital": r.style.match(FontStyle.Italic) && style != FontFaceStyle.Normal ? 1 : 0;
				case "opsz": r.optical ? r.size : a.def;
				case _: a.def;
			}
			// (the face's own settings, @font-face's, then the text's)
			if (f.variationSettings != null && f.variationSettings.exists(a.tag)) x = f.variationSettings.get(a.tag);
			if (r.variations != null && r.variations.exists(a.tag)) x = r.variations.get(a.tag);
			x = Math.max(a.min, Math.min(a.max, x));
			if (x != a.def) plain = false;
			if (a.tag == "slnt" && x != 0 || a.tag == "ital" && x >= 1) slanted = true;
			v.set(a.tag, x);
		}
		// (SystemFonts' instance at a weight: the base face's default asked for again)
		return {face: plain && !f.varied ? f : f.instance(v), slanted: slanted};
	}

	static function hasAxis(f:FontFile, tag:String):Bool {
		for (a in f.axes) if (a.tag == tag) return true;
		return false;
	}

	static function inRange(f:FontFile, cp:Int):Bool {
		var r = f.unicodeRange, i = 0;
		while (r != null && i < r.length) {
			if (cp >= r[i] && cp <= r[i + 1]) return true;
			i += 2;
		}
		return r == null;
	}

	static inline function clamp(v:Float, r:Range):Float
		return v < r.min ? r.min : v > r.max ? r.max : v;

	// (the system's fallback faces at a weight and style: each fallback
	// family's face closest to them, as a browser's fallback keeps the text's
	// weight and style (bold Arabic in DejaVu Sans Bold), its regular face
	// where it has no other)
	function fallbacksAt(weight:Int, italic:Bool):Array<FontFile> {
		var key = weight + (italic ? "i" : "");
		var out = store.fallbacks.get(key);
		if (out != null) return out;
		out = [];
		for (f in fonts.fallbacks()) {
			var g = weight == 400 && !italic ? f : fonts.named(f.family, weight, italic);
			if (g == null || g.family.toLowerCase() != f.family.toLowerCase()) g = f;
			if (!out.contains(g)) out.push(g);
		}
		store.fallbacks.set(key, out);
		return out;
	}

	// (the generic families SystemFonts has no list for, as FontMatch takes them)
	static function standIn(name:String):String
		return switch name.toLowerCase() {
			case "cursive" | "fantasy" | "math" | "fangsong" | "ui-serif": "serif";
			case "system-ui" | "ui-sans-serif" | "ui-rounded": "sans-serif";
			case "ui-monospace": "monospace";
			case n: n;
		}

	// font-feature-settings with font-kerning and font-variant-ligatures as features
	static function featuresOf(style:InlineStyle):Null<Array<FontFeature>> {
		var out:Array<FontFeature> = [];
		if (style.fontKerning() == None) out.push({tag: "kern", value: 0});
		var l:Int = style.fontLigatures();
		if (l & (InlineLigatures.NoCommon | InlineLigatures.None) != 0) {
			out.push({tag: "liga", value: 0});
			out.push({tag: "clig", value: 0});
		}
		if (l & (InlineLigatures.NoContextual | InlineLigatures.None) != 0) out.push({tag: "calt", value: 0});
		if (l & InlineLigatures.Discretionary != 0 && l & InlineLigatures.None == 0) out.push({tag: "dlig", value: 1});
		if (l & InlineLigatures.Historical != 0 && l & InlineLigatures.None == 0) out.push({tag: "hlig", value: 1});
		var asked = style.fontFeatures();
		if (asked != null)
			for (f in asked) {
				for (o in out.copy())
					if (o.tag == f.tag) out.remove(o);
				out.push(f);
			}
		return out.length == 0 ? null : out;
	}

	// (OS/2's sxHeight, else the top of x's glyph, else half the em: font units)
	// (a font's metric for font-size-adjust, in ems)
	static function aspectOf(f:FontFile, metric:String):Float {
		inline function advance(c:Int):Float {
			var g = f.glyph(c);
			return g == 0 ? Math.NaN : f.advance(g);
		}
		var v = switch metric {
			case "cap-height": capHeightOf(f);
			case "ch-width": advance("0".code);
			case "ic-width" | "ic-height": advance(0x6C34);
			case _: xHeightOf(f);
		}
		if (Math.isNaN(v)) v = metric == "ch-width" ? f.unitsPerEm / 2 : f.unitsPerEm;
		return v * f.sizeAdjust / f.unitsPerEm;
	}

	static function capHeightOf(f:FontFile):Float {
		var os2 = f.table("OS/2");
		if (os2 != null && os2.length >= 90 && (os2.get(0) << 8 | os2.get(1)) >= 2) {
			var v = os2.get(88) << 8 | os2.get(89);
			if (v > 0 && v < 0x8000) return v;
		}
		var g = f.glyph("H".code);
		if (g != 0) {
			var b = f.bounds(g);
			if (b != null && b.length >= 4 && b[3] > 0) return b[3];
		}
		return f.ascender;
	}

	@:allow(helder.engine.ui.flow.FontSets) static function xHeightOf(f:FontFile):Float {
		var os2 = f.table("OS/2");
		if (os2 != null && os2.length >= 90 && (os2.get(0) << 8 | os2.get(1)) >= 2) {
			var v = os2.get(86) << 8 | os2.get(87);
			if (v > 0 && v < 0x8000) return v;
		}
		var g = f.glyph("x".code);
		if (g != 0) {
			var b = f.bounds(g);
			if (b != null && b.length >= 4 && b[3] > 0) return b[3];
		}
		return f.unitsPerEm / 2;
	}
}

@:structInit
private class Request {
	public var families:Array<String>;
	public var size:Float;
	public var weight:Int;
	public var stretch:Float;
	public var style:FontStyle;
	public var synthesis:InlineSynthesis;
	public var optical:Bool;
	public var features:Null<Array<FontFeature>>;
	public var variations:Null<Map<String, Float>>;
	public var emoji:InlineEmoji;
	public var adjust:Null<InlineSizeAdjust>;
}
