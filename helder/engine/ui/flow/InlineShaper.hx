package helder.engine.ui.flow;

import haxe.ds.Vector;
import helder.engine.text.FontFile;
import helder.engine.text.FontSet;
import helder.engine.text.TextLayout;
import helder.engine.text.TextShaper;

// The shaped-word cache: a word (a run of text between break opportunities
// in one font, direction and spacing) shaped once and kept by its font's
// number (InlineFonts), direction, letter and word spacing and text, as
// Blink's CachingWordShaper keeps them. TextLayout shapes a word it has not
// seen (helder's shaping, or the platform's for the complex scripts), its
// glyphs copied into flat columns: an entry is its glyphStart to
// glyphStart + glyphCount, in visual order (a right-to-left word's from
// its left), each glyph's cluster its first UTF-16 unit in the word.
// Looked up without allocating: a hash of the key, then the entries' text
// compared in place. Past MAX_GLYPHS it is emptied (generation counts:
// InlineContent shapes again what it shaped before).
class InlineShaper {
	public static final shared = new InlineShaper();
	public static inline var MAX_GLYPHS = 1 << 20;
	public static inline var RTL = 1;
	// (a word in a left-to-right override, unicode-bidi: bidi-override: its letters in their order, right to left
	// ones too)
	public static inline var OVERRIDE = 2;
	// Minimum pieces in a paragraph to pre-scan for parallel word shaping.
	public static inline var PARALLEL_PIECE_THRESHOLD = 64;
	// Minimum unique cache-miss words to engage worker threads.
	// (a word takes a microsecond or two, its lookups in FontFile's caches a lock each where threads share them: 2x
	// slower on 8 threads than on one, on a long text's few thousand words)
	public static inline var PARALLEL_MISS_THRESHOLD = 65536;
	static inline var WORD_CHUNK = 16;

	public var generation(default, null) = 0;
	public var entries(default, null) = 0;
	public var glyphs(default, null) = 0;

	// (entries: the key, then the glyphs and width)
	var eFont = new Vector<Int>(256);
	var eFlags = new Vector<Int>(256);
	var eLetter = new Vector<Float>(256);
	var eWord = new Vector<Float>(256);
	var eHash = new Vector<Int>(256);
	var eText = new Vector<String>(256);
	var eStart = new Vector<Int>(256);
	var eCount = new Vector<Int>(256);
	var eWidth = new Vector<Float>(256);
	// (whether its glyphs are all in its set's first available face, their clusters in order: a line's text
	// of such words is placed from them alone, BlockLines' lazy runs)
	var ePlain = new Vector<Int>(256);
	// (glyphs)
	var gFace = new Vector<Int>(1024);
	var gId = new Vector<Int>(1024);
	var gAdvance = new Vector<Float>(1024);
	var gDx = new Vector<Float>(1024);
	var gDy = new Vector<Float>(1024);
	var gCluster = new Vector<Int>(1024);
	public final faces:Array<FontFile> = [];
	// (the open-addressed table: an entry + 1, 0 empty)
	var slots = new Vector<Int>(1024);
	// (direct-mapped kerning pair cache: (faceIndex << 24) | (left << 12) | right -> font units)
	static inline var KERN_SIZE = 4096;
	static inline var KERN_MASK = KERN_SIZE - 1;
	final kernKeys = new Vector<Int>(KERN_SIZE);
	final kernVals = new Vector<Int>(KERN_SIZE);
	var layout:Null<TextLayout> = null;
	var fontGeneration = FontFile.generation;

	public function new() {
		for (i in 0...slots.length)
			slots[i] = 0;
		for (i in 0...KERN_SIZE)
			kernKeys[i] = -1;
	}

	public inline function kerning(fi:Int, left:Int, right:Int):Int {
		if (left < 0 || right < 0) return 0;
		if (fi < 128 && left < 4096 && right < 4096) {
			var key = (fi << 24) | (left << 12) | right;
			var slot = ((key * 0x9E3779B1) >>> 20) & KERN_MASK;
			if (kernKeys[slot] == key) return kernVals[slot];
			var v = faces[fi].kerning(left, right);
			kernKeys[slot] = key;
			kernVals[slot] = v;
			return v;
		}
		return faces[fi].kerning(left, right);
	}

	// the entry of text[start...end] in fonts (InlineFonts' set id), rtl,
	// with letter and word spacing (pixels)
	public function shape(fonts:FontSet, id:Int, text:String, start:Int, end:Int, flags:Int, letter:Float, word:Float):Int {
		if (fontGeneration != FontFile.generation) clear();
		var h = hash(id, flags, letter, word, text, start, end), mask = slots.length - 1, s = h & mask;
		while (true) {
			var e = slots[s] - 1;
			if (e < 0) break;
			if (eHash[e] == h && eFont[e] == id && eFlags[e] == flags && eLetter[e] == letter && eWord[e] == word && same(eText[e], text, start, end)) return e;
			s = (s + 1) & mask;
		}
		if (glyphs > MAX_GLYPHS) {
			clear();
			return shape(fonts, id, text, start, end, flags, letter, word);
		}
		var e = add(fonts, id, text.substring(start, end), flags, letter, word, h);
		slots[s] = e + 1;
		if (entries * 2 > slots.length) rehash();
		return e;
	}

	public inline function glyphStart(e:Int):Int
		return eStart[e];

	public inline function glyphCount(e:Int):Int
		return eCount[e];

	public inline function width(e:Int):Float
		return eWidth[e];

	public inline function plain(e:Int):Bool
		return ePlain[e] != 0;

	public inline function font(e:Int):Int
		return eFont[e];

	public inline function rtl(e:Int):Bool
		return eFlags[e] & RTL != 0;

	public inline function face(g:Int):FontFile
		return faces[gFace[g]];

	public inline function faceIndex(g:Int):Int
		return gFace[g];

	public inline function id(g:Int):Int
		return gId[g];

	public inline function advance(g:Int):Float
		return gAdvance[g];

	public inline function dx(g:Int):Float
		return gDx[g];

	public inline function dy(g:Int):Float
		return gDy[g];

	public inline function cluster(g:Int):Int
		return gCluster[g];

	// the advance of the word's units from..to (its clusters there: a
	// ligature's by its characters' equal parts)
	public function advanceOf(e:Int, from:Int, to:Int):Float {
		var s = eStart[e], n = eCount[e], w = 0.0;
		var len = eText[e].length;
		for (g in s...s + n) {
			var c = gCluster[g];
			// (the cluster's end: the next cluster above it, in either direction)
			var next = len;
			for (k in s...s + n)
				if (gCluster[k] > c && gCluster[k] < next) next = gCluster[k];
			var a = gAdvance[g];
			if (c >= from && next <= to) w += a else if (next > from && c < to) {
				var lo = c > from ? c : from, hi = next < to ? next : to;
				w += a * (hi - lo) / (next - c);
			}
		}
		return w;
	}

	public function clear() {
		generation++;
		entries = 0;
		glyphs = 0;
		faces.resize(0);
		for (i in 0...slots.length)
			slots[i] = 0;
		for (i in 0...KERN_SIZE)
			kernKeys[i] = -1;
		fontGeneration = FontFile.generation;
	}

	static inline function same(a:String, text:String, start:Int, end:Int):Bool {
		if (a.length != end - start) return false;
		var ok = true;
		for (i in 0...a.length)
			if (StringTools.fastCodeAt(a, i) != StringTools.fastCodeAt(text, start + i)) {
				ok = false;
				break;
			}
		return ok;
	}

	// (FNV-1a over the key)
	static function hash(id:Int, flags:Int, letter:Float, word:Float, text:String, start:Int, end:Int):Int {
		var h = 0x811C9DC5;
		inline function mix(v:Int)
			h = (h ^ v) * 0x01000193;
		mix(id);
		mix(flags);
		mix(Std.int(letter * 64));
		mix(Std.int(word * 64));
		for (i in start...end)
			mix(StringTools.fastCodeAt(text, i));
		return h & 0x3FFFFFFF;
	}

	function rehash() {
		var n = slots.length * 2, w = new Vector<Int>(n), mask = n - 1;
		for (i in 0...n)
			w[i] = 0;
		for (e in 0...entries) {
			var s = eHash[e] & mask;
			while (w[s] != 0)
				s = (s + 1) & mask;
			w[s] = e + 1;
		}
		slots = w;
	}

	function add(fonts:FontSet, id:Int, word:String, flags:Int, letter:Float, space:Float, h:Int):Int {
		var base = flags & RTL != 0 ? 1 : 0;
		// (a left-to-right override's right-to-left letters: its code points reversed, shaped right to left, as
		// Chromium draws them; from: each reversed unit's in the word)
		// (and a right-to-left override's left-to-right letters: reversed, shaped left to right, kerned as they stand)
		var shaped = word, from:Null<Array<Int>> = null;
		var rtlLetters = flags & OVERRIDE != 0 && helder.engine.text.Bidi.hasRtl([for (k in 0...word.length) StringTools.fastCodeAt(word, k)]);
		if (flags & OVERRIDE != 0 && (flags & RTL == 0) == rtlLetters) {
			var units = [], map = [], k = word.length;
			while (k > 0) {
				var len = k >= 2 && StringTools.fastCodeAt(word, k - 1) >= 0xDC00 && StringTools.fastCodeAt(word, k - 1) < 0xE000 ? 2 : 1;
				for (j in k - len...k) {
					units.push(String.fromCharCode(StringTools.fastCodeAt(word, j)));
					map.push(k - len);
				}
				k -= len;
			}
			shaped = units.join("");
			from = map;
			base = rtlLetters ? 1 : 0;
		}
		if (layout == null) layout = new TextLayout(shaped, fonts, 1, Math.NaN, null, 0, letter, space, base) else layout.reset(shaped, fonts, 1, Math.NaN, null,
			0, letter, space, base);
		var l = layout;
		var e = entries++;
		if (e == eFont.length) growEntries();
		var n = l.glyphCount;
		if (glyphs + n > gId.length) growGlyphs(glyphs + n);
		var w = 0.0, at = glyphs;
		for (i in 0...n) {
			var g = at + i, f = l.glyphFont(i);
			var k = faces.indexOf(f);
			if (k < 0) {
				k = faces.length;
				faces.push(f);
			}
			gFace[g] = k;
			gId[g] = l.glyphHidden(i) ? -1 : l.glyphId(i);
			gAdvance[g] = l.glyphAdvance(i);
			gDx[g] = l.glyphOffsetX(i);
			gDy[g] = l.glyphOffsetY(i);
			gCluster[g] = from == null ? l.glyphCluster(i) : from[l.glyphCluster(i)];
			w += gAdvance[g];
		}
		// (a right-to-left word's glyphs from its left: its clusters descending,
		// what TextLayout did not reorder (an override's letters) reversed)
		if (flags & RTL != 0) {
			var g = at;
			while (g < at + n) {
				// (a run of ascending clusters: reversed by cluster, each cluster's glyphs kept in order)
				var e = g + 1;
				while (e < at + n && gCluster[e] >= gCluster[e - 1])
					e++;
				if (e - g > 1 && gCluster[e - 1] > gCluster[g]) reverseClusters(g, e);
				g = e;
			}
		}
		var plain = flags & RTL == 0;
		for (g in at...at + n)
			if (faces[gFace[g]] != fonts.first || g > at && gCluster[g] < gCluster[g - 1]) plain = false;
		ePlain[e] = plain ? 1 : 0;
		glyphs += n;
		eFont[e] = id;
		eFlags[e] = flags;
		eLetter[e] = letter;
		eWord[e] = space;
		eHash[e] = h;
		eText[e] = word;
		eStart[e] = at;
		eCount[e] = n;
		eWidth[e] = w;
		return e;
	}

	// (the glyphs from...to in reverse order of their clusters, those of one cluster in theirs)
	function reverseClusters(from:Int, to:Int) {
		inline function swap(a:Int, b:Int) {
			var i = gFace[a];
			gFace[a] = gFace[b];
			gFace[b] = i;
			i = gId[a];
			gId[a] = gId[b];
			gId[b] = i;
			i = gCluster[a];
			gCluster[a] = gCluster[b];
			gCluster[b] = i;
			var f = gAdvance[a];
			gAdvance[a] = gAdvance[b];
			gAdvance[b] = f;
			f = gDx[a];
			gDx[a] = gDx[b];
			gDx[b] = f;
			f = gDy[a];
			gDy[a] = gDy[b];
			gDy[b] = f;
		}
		inline function reverse(a:Int, b:Int) {
			b--;
			while (a < b)
				swap(a++, b--);
		}
		// (all reversed, then each cluster's own glyphs back in order)
		reverse(from, to);
		var g = from;
		while (g < to) {
			var e = g + 1;
			while (e < to && gCluster[e] == gCluster[g])
				e++;
			reverse(g, e);
			g = e;
		}
	}

	function growEntries() {
		var n = eFont.length * 2;
		eFont = ints(eFont, n);
		eFlags = ints(eFlags, n);
		eHash = ints(eHash, n);
		eStart = ints(eStart, n);
		eCount = ints(eCount, n);
		eLetter = floats(eLetter, n);
		eWord = floats(eWord, n);
		eWidth = floats(eWidth, n);
		ePlain = ints(ePlain, n);
		var t = new Vector<String>(n);
		Vector.blit(eText, 0, t, 0, eText.length);
		eText = t;
	}

	function growGlyphs(need:Int) {
		var n = gId.length * 2;
		while (n < need)
			n *= 2;
		gFace = ints(gFace, n);
		gId = ints(gId, n);
		gCluster = ints(gCluster, n);
		gAdvance = floats(gAdvance, n);
		gDx = floats(gDx, n);
		gDy = floats(gDy, n);
	}

	// Pre-shape any cache-miss words in `requests`, using worker threads when
	// there are at least `threshold` unique misses. Commits results on the
	// caller thread in deterministic first-seen order so entry IDs and glyphs
	// are bit-identical to serial shape() calls.
	public function preShapeBatch(requests:Array<InlineShapeRequest>, parallel = true, threshold = PARALLEL_MISS_THRESHOLD) {
		if (requests.length == 0) return;
		if (fontGeneration != FontFile.generation) clear();

		// Deduplicate unique cache misses while preserving first-seen order.
		var misses:Array<InlineShapeRequest> = [];
		var missHashes:Array<Int> = [];
		var missWords:Array<String> = [];
		var seen = new Map<Int, Array<Int>>();
		var mask = slots.length - 1;
		for (r in requests) {
			var h = hash(r.id, r.flags, r.letter, r.word, r.text, r.start, r.end);
			var s = h & mask;
			var hit = false;
			while (true) {
				var e = slots[s] - 1;
				if (e < 0) break;
				if (eHash[e] == h && eFont[e] == r.id && eFlags[e] == r.flags && eLetter[e] == r.letter && eWord[e] == r.word
					&& same(eText[e], r.text, r.start, r.end)) {
					hit = true;
					break;
				}
				s = (s + 1) & mask;
			}
			if (hit) continue;
			var bucket = seen.get(h);
			var dup = false;
			if (bucket != null) {
				for (idx in bucket) {
					var prev = misses[idx];
					if (prev.id == r.id && prev.flags == r.flags && prev.letter == r.letter && prev.word == r.word
						&& same(missWords[idx], r.text, r.start, r.end)) {
						dup = true;
						break;
					}
				}
			}
			if (dup) continue;
			var idx = misses.length;
			misses.push(r);
			missHashes.push(h);
			missWords.push(r.text.substring(r.start, r.end));
			if (bucket == null) seen.set(h, [idx]) else bucket.push(idx);
		}

		var m = misses.length;
		if (m == 0) return;

		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel && m >= threshold) {
			var workers = TextShaper.workerCount();
			if (workers > 1) {
				var chunks = Std.int((m + WORD_CHUNK - 1) / WORD_CHUNK);
				var helpers = workers - 1;
				if (helpers > chunks - 1) helpers = chunks - 1;
				if (helpers > 0) {
					var results = new Vector<ShapedWord>(m);
					shapeWordsParallel(misses, missWords, results, chunks, helpers);
					for (i in 0...m)
						commitShapedWord(misses[i], missWords[i], missHashes[i], results[i]);
					return;
				}
			}
		}
		#end
		for (i in 0...m) {
			var r = misses[i];
			shape(r.fonts, r.id, r.text, r.start, r.end, r.flags, r.letter, r.word);
		}
	}

	// Shape every request in `requests` and return its entry ID.
	public function shapeBatch(requests:Array<InlineShapeRequest>, parallel = true, threshold = PARALLEL_MISS_THRESHOLD):Vector<Int> {
		preShapeBatch(requests, parallel, threshold);
		var out = new Vector<Int>(requests.length);
		for (i in 0...requests.length) {
			var r = requests[i];
			out[i] = shape(r.fonts, r.id, r.text, r.start, r.end, r.flags, r.letter, r.word);
		}
		return out;
	}

	static function shapeWordInto(workerLayout:Null<TextLayout>, r:InlineShapeRequest, word:String):{layout:TextLayout, shaped:ShapedWord} {
		var flags = r.flags;
		var base = flags & RTL != 0 ? 1 : 0;
		var shaped = word, from:Null<Array<Int>> = null;
		var rtlLetters = flags & OVERRIDE != 0 && helder.engine.text.Bidi.hasRtl([for (k in 0...word.length) StringTools.fastCodeAt(word, k)]);
		if (flags & OVERRIDE != 0 && (flags & RTL == 0) == rtlLetters) {
			var units = [], map = [], k = word.length;
			while (k > 0) {
				var len = k >= 2 && StringTools.fastCodeAt(word, k - 1) >= 0xDC00 && StringTools.fastCodeAt(word, k - 1) < 0xE000 ? 2 : 1;
				for (j in k - len...k) {
					units.push(String.fromCharCode(StringTools.fastCodeAt(word, j)));
					map.push(k - len);
				}
				k -= len;
			}
			shaped = units.join("");
			from = map;
			base = rtlLetters ? 1 : 0;
		}
		if (workerLayout == null) workerLayout = new TextLayout(shaped, r.fonts, 1, Math.NaN, null, 0, r.letter, r.word, base)
		else workerLayout.reset(shaped, r.fonts, 1, Math.NaN, null, 0, r.letter, r.word, base);
		var n = workerLayout.glyphCount;
		var w = new ShapedWord(n);
		var width = 0.0;
		for (i in 0...n) {
			w.faces[i] = workerLayout.glyphFont(i);
			w.ids[i] = workerLayout.glyphHidden(i) ? -1 : workerLayout.glyphId(i);
			var adv = workerLayout.glyphAdvance(i);
			w.advances[i] = adv;
			w.dx[i] = workerLayout.glyphOffsetX(i);
			w.dy[i] = workerLayout.glyphOffsetY(i);
			w.clusters[i] = from == null ? workerLayout.glyphCluster(i) : from[workerLayout.glyphCluster(i)];
			width += adv;
		}
		w.width = width;
		return {layout: workerLayout, shaped: w};
	}

	function commitShapedWord(r:InlineShapeRequest, word:String, h:Int, sw:ShapedWord) {
		if (glyphs > MAX_GLYPHS) clear();
		var mask = slots.length - 1, s = h & mask;
		while (true) {
			var e = slots[s] - 1;
			if (e < 0) break;
			if (eHash[e] == h && eFont[e] == r.id && eFlags[e] == r.flags && eLetter[e] == r.letter && eWord[e] == r.word && eText[e] == word) return;
			s = (s + 1) & mask;
		}
		var e = entries++;
		if (e == eFont.length) growEntries();
		var n = sw.count;
		if (glyphs + n > gId.length) growGlyphs(glyphs + n);
		var at = glyphs;
		for (i in 0...n) {
			var g = at + i, f = sw.faces[i];
			var k = faces.indexOf(f);
			if (k < 0) {
				k = faces.length;
				faces.push(f);
			}
			gFace[g] = k;
			gId[g] = sw.ids[i];
			gAdvance[g] = sw.advances[i];
			gDx[g] = sw.dx[i];
			gDy[g] = sw.dy[i];
			gCluster[g] = sw.clusters[i];
		}
		if (r.flags & RTL != 0) {
			var g = at;
			while (g < at + n) {
				var end = g + 1;
				while (end < at + n && gCluster[end] >= gCluster[end - 1])
					end++;
				if (end - g > 1 && gCluster[end - 1] > gCluster[g]) reverseClusters(g, end);
				g = end;
			}
		}
		var plain = r.flags & RTL == 0;
		for (g in at...at + n)
			if (faces[gFace[g]] != r.fonts.first || g > at && gCluster[g] < gCluster[g - 1]) plain = false;
		ePlain[e] = plain ? 1 : 0;
		glyphs += n;
		eFont[e] = r.id;
		eFlags[e] = r.flags;
		eLetter[e] = r.letter;
		eWord[e] = r.word;
		eHash[e] = h;
		eText[e] = word;
		eStart[e] = at;
		eCount[e] = n;
		eWidth[e] = sw.width;
		slots[s] = e + 1;
		if (entries * 2 > slots.length) rehash();
	}

	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static final parallelLock = new sys.thread.Mutex();
	static var inParallel = false;

	static function shapeWordsParallel(misses:Array<InlineShapeRequest>, missWords:Array<String>, results:Vector<ShapedWord>, chunks:Int, helpers:Int) {
		parallelLock.acquire();
		if (inParallel) {
			parallelLock.release();
			var wl:Null<TextLayout> = null;
			for (i in 0...misses.length) {
				var res = shapeWordInto(wl, misses[i], missWords[i]);
				wl = res.layout;
				results[i] = res.shaped;
			}
			return;
		}
		inParallel = true;
		parallelLock.release();

		FontFile.enterParallel();
		var nextChunk = 0;
		var chunkLock = new sys.thread.Mutex();
		var done = new sys.thread.Lock();
		var failure:Null<haxe.Exception> = null;
		var m = misses.length;

		inline function claim():Int {
			chunkLock.acquire();
			var c = nextChunk++;
			chunkLock.release();
			return c;
		}

		function workerLoop() {
			var wl:Null<TextLayout> = null;
			while (true) {
				var c = claim();
				if (c >= chunks) break;
				var from = c * WORD_CHUNK;
				var to = from + WORD_CHUNK;
				if (to > m) to = m;
				for (i in from...to) {
					var res = shapeWordInto(wl, misses[i], missWords[i]);
					wl = res.layout;
					results[i] = res.shaped;
				}
			}
		}

		var dispatched = 0;
		for (_ in 0...helpers) {
			var ok = helder.core.jobs.Pool.dispatch(() -> {
				try workerLoop() catch (e:haxe.Exception) {
					chunkLock.acquire();
					if (failure == null) failure = e;
					chunkLock.release();
				}
				done.release();
			});
			if (ok) dispatched++;
		}

		try workerLoop() catch (e:haxe.Exception) {
			chunkLock.acquire();
			if (failure == null) failure = e;
			chunkLock.release();
		}

		for (_ in 0...dispatched)
			done.wait();

		FontFile.leaveParallel();
		parallelLock.acquire();
		inParallel = false;
		parallelLock.release();

		if (failure != null) throw failure;
	}
	#end

	static function ints(v:Vector<Int>, n:Int):Vector<Int> {
		var w = new Vector<Int>(n);
		Vector.blit(v, 0, w, 0, v.length);
		return w;
	}

	static function floats(v:Vector<Float>, n:Int):Vector<Float> {
		var w = new Vector<Float>(n);
		Vector.blit(v, 0, w, 0, v.length);
		return w;
	}
}

// A word-shaping request for InlineShaper.preShapeBatch() / shapeBatch().
class InlineShapeRequest {
	public final fonts:FontSet;
	public final id:Int;
	public final text:String;
	public final start:Int;
	public final end:Int;
	public final flags:Int;
	public final letter:Float;
	public final word:Float;

	public function new(fonts:FontSet, id:Int, text:String, start:Int, end:Int, flags:Int, letter:Float, word:Float) {
		this.fonts = fonts;
		this.id = id;
		this.text = text;
		this.start = start;
		this.end = end;
		this.flags = flags;
		this.letter = letter;
		this.word = word;
	}
}

private class ShapedWord {
	public final count:Int;
	public final faces:Vector<FontFile>;
	public final ids:Vector<Int>;
	public final advances:Vector<Float>;
	public final dx:Vector<Float>;
	public final dy:Vector<Float>;
	public final clusters:Vector<Int>;
	public var width = 0.0;

	public function new(count:Int) {
		this.count = count;
		faces = new Vector(count);
		ids = new Vector(count);
		advances = new Vector(count);
		dx = new Vector(count);
		dy = new Vector(count);
		clusters = new Vector(count);
	}
}
