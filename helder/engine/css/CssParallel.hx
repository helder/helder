package helder.engine.css;

import haxe.ds.Vector;
import helder.engine.css.CssRuleIndex.CssIndexed;
import helder.engine.dom.Element;

// Work-stealing parallel CSS selector matching across tree-order element chunks.
// Workers read only immutable CssRuleIndex buckets and DOM structure, maintaining
// per-worker CssBloom, CssHasCache, scratch buffers, and TLS CssReads caches.
// Matched rule lists are written to disjoint slots of a pre-allocated Vector,
// with zero shared mutable style tables touched during matching.
// Cleanly falls back to single-threaded execution on WASM/JS, small trees,
// or when Jobs.workers == 0.
class CssParallel {
	// Minimum element count to engage multi-threaded selector matching.
	public static inline var THRESHOLD = 256;
	// Elements per work-stealing chunk (contiguous in tree order so CssBloom.moveTo stays O(1) amortized).
	static inline var CHUNK = 64;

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

	// Match `elements` (in tree order) against `index`, returning one matched-rule array per element.
	public static function matchBatch<T>(index:CssRuleIndex<T>, elements:Array<Element>, parallel = true):Vector<Array<CssIndexed<T>>> {
		var n = elements.length;
		var results = new Vector<Array<CssIndexed<T>>>(n);
		if (n == 0) return results;
		#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
		if (parallel && !index.hasNamespacedAttr && n >= THRESHOLD) {
			var workers = workerCount();
			if (workers > 1) {
				var chunks = Std.int((n + CHUNK - 1) / CHUNK);
				var helpers = workers - 1;
				if (helpers > chunks - 1) helpers = chunks - 1;
				if (helpers > 0) {
					runParallel(index, elements, results, chunks, helpers);
					return results;
				}
			}
		}
		#end
		runSerial(index, elements, results);
		return results;
	}

	static function runSerial<T>(index:CssRuleIndex<T>, elements:Array<Element>, results:Vector<Array<CssIndexed<T>>>) {
		var bloom = new CssBloom();
		var scratch:Array<CssIndexed<T>> = [];
		var hasCache = new CssMatcher.CssHasCache();
		var empty:Array<CssIndexed<T>> = [];
		var outScratch:Array<CssIndexed<T>> = [];
		var tokBuf:Array<String> = [];
		for (i in 0...elements.length) {
			var el = elements[i];
			bloom.moveTo(el);
			outScratch.resize(0);
			index.matchReadOnly(el, outScratch, scratch, bloom, null, hasCache, null, tokBuf);
			results[i] = outScratch.length == 0 ? empty : outScratch.copy();
		}
	}

	#if (!macro && target.threaded && hxmc.target != "wasm32-wasi")
	static final parallelLock = new sys.thread.Mutex();
	static var inParallel = false;

	static function runParallel<T>(index:CssRuleIndex<T>, elements:Array<Element>, results:Vector<Array<CssIndexed<T>>>, chunks:Int, helpers:Int) {
		parallelLock.acquire();
		if (inParallel) {
			parallelLock.release();
			runSerial(index, elements, results);
			return;
		}
		inParallel = true;
		parallelLock.release();

		var n = elements.length;
		// Pre-sync dirty parsed Element id/class caches on the main thread before workers start,
		// so worker threads perform pure read-only field loads with zero races.
		for (i in 0...n) {
			var el = elements[i];
			if ((el._icState & Element.IC_DIRTY) != 0) el.syncIdClass();
		}
		var p = elements[0].parentElement;
		while (p != null) {
			if ((p._icState & Element.IC_DIRTY) != 0) p.syncIdClass();
			p = p.parentElement;
		}

		CssReads.enterParallel();
		var nextChunk = 0;
		var chunkLock = new sys.thread.Mutex();
		var done = new sys.thread.Lock();
		var failure:Null<haxe.Exception> = null;
		var empty:Array<CssIndexed<T>> = [];

		inline function claim():Int {
			chunkLock.acquire();
			var c = nextChunk++;
			chunkLock.release();
			return c;
		}

		function workerLoop() {
			var bloom = new CssBloom();
			var scratch:Array<CssIndexed<T>> = [];
			var outScratch:Array<CssIndexed<T>> = [];
			var tokBuf:Array<String> = [];
			var hasCache = new CssMatcher.CssHasCache();
			while (true) {
				var c = claim();
				if (c >= chunks) break;
				var from = c * CHUNK;
				var to = from + CHUNK;
				if (to > n) to = n;
				for (i in from...to) {
					var el = elements[i];
					bloom.moveTo(el);
					outScratch.resize(0);
					index.matchReadOnly(el, outScratch, scratch, bloom, null, hasCache, null, tokBuf);
					results[i] = outScratch.length == 0 ? empty : outScratch.copy();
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

		// Caller participates in work-stealing too.
		try workerLoop() catch (e:haxe.Exception) {
			chunkLock.acquire();
			if (failure == null) failure = e;
			chunkLock.release();
		}

		for (_ in 0...dispatched) done.wait();

		CssReads.leaveParallel();
		parallelLock.acquire();
		inParallel = false;
		parallelLock.release();

		if (failure != null) throw failure;
	}
	#end
}
