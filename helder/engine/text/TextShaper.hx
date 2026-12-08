package helder.engine.text;

import haxe.ds.Vector;

// Work-stealing parallel text shaping across independent paragraphs or runs.
// Workers read immutable font tables (with thread-safe FontFile caches and
// thread-local outline scratch buffers) and write completed TextLayout objects
// to disjoint slots of a pre-allocated Vector, producing bit-identical glyph
// IDs, positions, offsets, and line breaks to single-threaded shaping.
// Cleanly falls back to single-threaded execution on WASM, small batches, or
// when Jobs.workers == 0.
class TextShaper {
	// Minimum paragraph/job count to engage multi-threaded shaping.
	public static inline var THRESHOLD = 16;
	// Paragraphs per work-stealing chunk.
	static inline var CHUNK = 4;

	// Total threads available (workers + caller); 1 on single-threaded / WASM targets.
	public static function workerCount():Int {
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (helder.core.jobs.Jobs.workers == 0) return 1;
		var cores = helder.core.jobs.Jobs.workers > 0 ? helder.core.jobs.Jobs.workers + 1 : helder.core.jobs.Pool.Cores.count();
		return cores > 1 ? cores : 1;
		#else
		return 1;
		#end
	}

	// Shape `requests` into one TextLayout per request, in parallel when beneficial.
	public static function shapeBatch(requests:Array<ShapeRequest>, parallel = true, threshold = THRESHOLD):Vector<TextLayout> {
		var n = requests.length;
		var results = new Vector<TextLayout>(n);
		if (n == 0) return results;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel && n >= threshold) {
			var workers = workerCount();
			if (workers > 1) {
				var chunks = Std.int((n + CHUNK - 1) / CHUNK);
				var helpers = workers - 1;
				if (helpers > chunks - 1) helpers = chunks - 1;
				if (helpers > 0) {
					runParallel(requests, results, chunks, helpers);
					return results;
				}
			}
		}
		#end
		runSerial(requests, results);
		return results;
	}

	static inline function shapeOne(r:ShapeRequest):TextLayout {
		return new TextLayout(r.text, r.fonts, r.lineHeight, r.maxWidth, r.runs, r.maxLines, r.letterSpacing, r.wordSpacing, r.base, r.cut, r.breaking,
			r.hyphenator);
	}

	static function runSerial(requests:Array<ShapeRequest>, results:Vector<TextLayout>) {
		for (i in 0...requests.length)
			results[i] = shapeOne(requests[i]);
	}

	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static final parallelLock = new sys.thread.Mutex();
	static var inParallel = false;

	static function runParallel(requests:Array<ShapeRequest>, results:Vector<TextLayout>, chunks:Int, helpers:Int) {
		parallelLock.acquire();
		if (inParallel) {
			parallelLock.release();
			runSerial(requests, results);
			return;
		}
		inParallel = true;
		parallelLock.release();

		FontFile.enterParallel();
		var nextChunk = 0;
		var chunkLock = new sys.thread.Mutex();
		var done = new sys.thread.Lock();
		var failure:Null<haxe.Exception> = null;
		var n = requests.length;

		inline function claim():Int {
			chunkLock.acquire();
			var c = nextChunk++;
			chunkLock.release();
			return c;
		}

		function workerLoop() {
			while (true) {
				var c = claim();
				if (c >= chunks) break;
				var from = c * CHUNK;
				var to = from + CHUNK;
				if (to > n) to = n;
				for (i in from...to)
					results[i] = shapeOne(requests[i]);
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

		// Caller participates in work-stealing too.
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
}

// A single paragraph/run shaping job for TextShaper.shapeBatch().
class ShapeRequest {
	public final text:String;
	public final fonts:FontSet;
	public final lineHeight:Float;
	public final maxWidth:Float;
	public final runs:Null<Array<TextRun>>;
	public final maxLines:Int;
	public final letterSpacing:Float;
	public final wordSpacing:Float;
	public final base:Int;
	public final cut:Float;
	public final breaking:Int;
	public final hyphenator:Null<Hyphenator>;

	public function new(text:String, fonts:FontSet, lineHeight:Float, maxWidth:Float, ?runs:Array<TextRun>, maxLines = 0, letterSpacing = 0.0,
			wordSpacing = 0.0, base = -1, cut = Math.NaN, breaking = TextLayout.BREAK_WORD, ?hyphenator:Hyphenator) {
		this.text = text;
		this.fonts = fonts;
		this.lineHeight = lineHeight;
		this.maxWidth = maxWidth;
		this.runs = runs;
		this.maxLines = maxLines;
		this.letterSpacing = letterSpacing;
		this.wordSpacing = wordSpacing;
		this.base = base;
		this.cut = cut;
		this.breaking = breaking;
		this.hyphenator = hyphenator;
	}
}
