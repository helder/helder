package helder.engine.ui.box;

import helder.engine.ui.draw.DisplayList;

// What a paint recorded of each stacking context into a display list (a
// span of the list's calls: Chromium's subsequences), kept for the next
// paint: a context the next paint order copied from this one, nothing in
// it restyled since, in the same area and the same scrolls, is copied from
// the list's recording before (DisplayList.copySpan) instead of painted
// again. Flat contexts alone (their steps all in the state they start in:
// no clip or layer of their own), so a copy leaves the painter's state as
// painting would. A span none of whose steps were culled holds them all:
// copied in another area or at other scrolls too (what is in a scroller
// is drawn in its own coordinates, its scroll a translation before it),
// as a window is resized and a list scrolled. A view keeps one;
// BoxPainter fills it.
class PaintSpans {
	// (the paint's: its order's number, its area, its scroll offsets' sum, its list and its take; by context
	// record its span, the list's ints, floats and resources from...to and whether no step was culled, 7 a
	// record, -1 none; the paint before's the same, what this one copies from)
	var order = -1;
	var area = [0.0, 0.0, 0.0, 0.0];
	var scroll = 0.0;
	var list:Null<DisplayList> = null;
	var take = -1;
	var spans:Array<Int> = [];
	var lastOrder = -1;
	var lastArea = [0.0, 0.0, 0.0, 0.0];
	var lastScroll = 0.0;
	var lastList:Null<DisplayList> = null;
	var lastTake = -1;
	var lastSpans:Array<Int> = [];
	// a paint restyled since (a colour, a background): nothing copied by the next
	public var fresh = false;
	// how many contexts the last paint copied, and recorded a span for
	public var copied(default, null) = 0;
	public var recorded(default, null) = 0;

	// (spans neither kept nor copied, anywhere: a check's, the same frame painted whole)
	public static var off = false;

	// Runs, within any context: steps of one state between context edges
	// and the steps never copied (replaced content, collapsed borders), cut
	// where a fragment's id says (so a change moves few cuts), each kept
	// with what it painted (fragment, kind, place, size, style) and copied
	// when a run of the next paint painted the same: a restyled box's
	// style is another (one that decorates others restyled makes the runs
	// stale), a layout keeps the fragments it did not lay out again.
	// Stale: none copied by the next paint (an image shown, a layout let
	// go of).
	public var stale = true;
	// how many runs the last paint copied, and recorded
	public var runsCopied(default, null) = 0;
	public var runsRecorded(default, null) = 0;
	var runs = new Runs();
	var lastRuns = new Runs();
	var epoch = -1;
	var lastEpoch = -1;
	var frags:Null<Fragments> = null;
	var lastFrags:Null<Fragments> = null;

	public function new() {}

	// (a paint of o begins into l: what the one before kept is what this one copies from)
	@:allow(helder.engine.ui.box.BoxPainter) function begin(o:PaintOrder, l:DisplayList, a:Null<Array<Float>>, s:Float, fr:Fragments) {
		var t = lastSpans;
		lastSpans = spans;
		spans = t;
		var ta = lastArea;
		lastArea = area;
		area = ta;
		lastOrder = order;
		lastScroll = scroll;
		lastList = list;
		lastTake = take;
		order = o.id;
		for (k in 0...4) area[k] = a == null ? Math.NaN : a[k];
		scroll = s;
		list = l;
		take = l.take;
		spans.resize(STRIDE * o.contexts);
		for (k in 0...spans.length) spans[k] = -1;
		copied = recorded = 0;
		var r = lastRuns;
		lastRuns = runs;
		runs = r;
		runs.clear();
		lastEpoch = epoch;
		epoch = fr.epoch;
		lastFrags = frags;
		frags = fr;
		if (stale || lastList != list || lastFrags != frags || lastEpoch != epoch) lastRuns.clear();
		stale = false;
		runsCopied = runsRecorded = 0;
	}

	// (the paint before's run that o's steps from k to e paint the same as: -1 where none)
	@:allow(helder.engine.ui.box.BoxPainter) function match(o:PaintOrder, k:Int, e:Int):Int {
		var last = lastRuns, q = last.find(hash(o, k, e));
		if (q < 0) return -1;
		var at = last.at[q], n = e - k;
		if (last.at[q + 1] != n) return -1;
		var f = frags;
		for (i in 0...n) {
			var id = o.fragments[k + i], j = at + i;
			if (last.frags[j] != id || last.kinds[j] != o.steps[k + i] || last.xs[j] != o.xs[k + i] || last.ys[j] != o.ys[k + i]
				|| last.ws[j] != f.width(id) || last.hs[j] != f.height(id) || last.styles[j] != f.box(id).style) return -1;
		}
		if (last.at[q + 8] == 1) return q;
		// (some of its steps culled: in the same area at the same scrolls alone)
		if (lastScroll != scroll) return -1;
		for (i in 0...4) if (lastArea[i] != area[i] && !(lastArea[i] != lastArea[i] && area[i] != area[i])) return -1;
		return q;
	}

	// (whether run q entered its state: not where all its steps were culled)
	@:allow(helder.engine.ui.box.BoxPainter) inline function entered(q:Int):Bool
		return lastRuns.at[q + 9] == 1;

	// (run q of the paint before copied as o's steps from k to e: whether it was)
	@:allow(helder.engine.ui.box.BoxPainter) function copyRun(q:Int, o:PaintOrder, k:Int, e:Int):Bool {
		var at = lastRuns.at, l = list, i0 = l.markInts(), f0 = l.markFloats(), r0 = l.markResources();
		if (!l.copySpan(lastTake, at[q + 2], at[q + 3], at[q + 4], at[q + 5], at[q + 6], at[q + 7])) return false;
		keepRun(o, k, e, i0, f0, r0, at[q + 8] == 1, at[q + 9] == 1);
		runsCopied++;
		return true;
	}

	// (the run from k to e of o, painted from the marks given to where the list records now: kept for the next)
	@:allow(helder.engine.ui.box.BoxPainter) function keepRun(o:PaintOrder, k:Int, e:Int, i0:Int, f0:Int, r0:Int, whole:Bool, entered:Bool) {
		var l = list, f = frags, rs = runs, at = rs.frags.length;
		for (i in k...e) {
			var id = o.fragments[i];
			rs.frags.push(id);
			rs.kinds.push(o.steps[i]);
			rs.xs.push(o.xs[i]);
			rs.ys.push(o.ys[i]);
			rs.ws.push(f.width(id));
			rs.hs.push(f.height(id));
			rs.styles.push(f.box(id).style);
		}
		rs.add(hash(o, k, e), at, e - k, i0, l.markInts(), f0, l.markFloats(), r0, l.markResources(), whole, entered);
	}

	@:allow(helder.engine.ui.box.BoxPainter) inline function markRun()
		runsRecorded++;

	static function hash(o:PaintOrder, k:Int, e:Int):Int {
		var h = e - k;
		for (i in k...e) h = ((h * 31 + o.fragments[i]) * 31 + o.steps[i]) * 31 + Std.int(o.xs[i] * 4) * 7 + Std.int(o.ys[i] * 4);
		return h;
	}

	// (the record of the paint before that context r of o was: -1 where none can be copied)
	@:allow(helder.engine.ui.box.BoxPainter) function before(o:PaintOrder, r:Int):Int {
		if (fresh || lastList != list) return -1;
		var q = o.id == lastOrder ? r : o.basis == lastOrder ? o.ctxFrom[r] : -1;
		if (q < 0 || STRIDE * q >= lastSpans.length || lastSpans[STRIDE * q] < 0) return -1;
		if (lastSpans[STRIDE * q + 6] == 1) return q;
		// (some of its steps culled: in the same area at the same scrolls alone)
		if (lastScroll != scroll) return -1;
		for (k in 0...4) if (lastArea[k] != area[k] && !(lastArea[k] != lastArea[k] && area[k] != area[k])) return -1;
		return q;
	}

	static inline var STRIDE = 7;

	// (r's span of the paint before, q's, copied into the list: whether it was)
	@:allow(helder.engine.ui.box.BoxPainter) function copy(r:Int, q:Int):Bool {
		var l = list, s = lastSpans, k = STRIDE * q;
		var i0 = l.markInts(), f0 = l.markFloats(), r0 = l.markResources();
		if (!l.copySpan(lastTake, s[k], s[k + 1], s[k + 2], s[k + 3], s[k + 4], s[k + 5])) return false;
		keep(r, i0, f0, r0, s[k + 6] == 1);
		copied++;
		return true;
	}

	// (r's span: from the marks given to where the list records now)
	@:allow(helder.engine.ui.box.BoxPainter) function keep(r:Int, i0:Int, f0:Int, r0:Int, whole:Bool) {
		var l = list, k = STRIDE * r;
		spans[k] = i0;
		spans[k + 1] = l.markInts();
		spans[k + 2] = f0;
		spans[k + 3] = l.markFloats();
		spans[k + 4] = r0;
		spans[k + 5] = l.markResources();
		spans[k + 6] = whole ? 1 : 0;
	}

	@:allow(helder.engine.ui.box.BoxPainter) inline function mark()
		recorded++;

	// (a paint that recorded no spans: none kept, none copied by the next)
	@:allow(helder.engine.ui.box.BoxPainter) function none() {
		order = -1;
		list = null;
		spans.resize(0);
		runs.clear();
		stale = true;
	}
}

// (a paint's runs: each one's steps as painted, from at, and the run by its hash: at, length, the list's ints,
// floats and resources from...to, whether no step was culled, whether its state was entered)
private class Runs {
	public final frags:Array<Int> = [];
	public final kinds:Array<Int> = [];
	public final xs:Array<Float> = [];
	public final ys:Array<Float> = [];
	public final ws:Array<Float> = [];
	public final hs:Array<Float> = [];
	public final styles:Array<BoxStyle> = [];
	public final at:Array<Int> = [];
	final byHash = new haxe.ds.IntMap<Int>();

	public function new() {}

	public function clear() {
		frags.resize(0);
		kinds.resize(0);
		xs.resize(0);
		ys.resize(0);
		ws.resize(0);
		hs.resize(0);
		styles.resize(0);
		at.resize(0);
		byHash.clear();
	}

	public inline function find(h:Int):Int
		return byHash.exists(h) ? byHash.get(h) : -1;

	public function add(h:Int, start:Int, n:Int, i0:Int, i1:Int, f0:Int, f1:Int, r0:Int, r1:Int, whole:Bool, entered:Bool) {
		byHash.set(h, at.length);
		at.push(start);
		at.push(n);
		at.push(i0);
		at.push(i1);
		at.push(f0);
		at.push(f1);
		at.push(r0);
		at.push(r1);
		at.push(whole ? 1 : 0);
		at.push(entered ? 1 : 0);
	}
}
