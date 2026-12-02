package helder.app.view.graph;

import helder.core.async.Errors;

// When writes are committed and effects run (view's README,
// Holds). A write queues its node; a flush stages the pending
// writes in a transaction, runs what they make stale for it (owned memos,
// then render effects' computes, then the others', parents first), and
// settles it: committed when nothing it renders waits (its effects'
// applies then, render effects first), else parked until its async lands.
// An async answer lands into the transaction that asked, the same way. A
// flush comes from flush(), or, after a write outside one, from `later`
// (helder.core.async's loop: when the task running ends, as Solid 2's
// microtask; unset, nothing flushes until flush() is called).
@:allow(helder.app.view.graph)
class Scheduler {
	// how a flush is asked for after a write (the loop's: at the end of its task)
	public static var later:Null<(Void->Void)->Void> = null;

	// (each queue's spare: the queue taken by swapping them, nothing copied)
	static var writes:Array<Node<Dynamic>> = [];
	static var writesTaken:Array<Node<Dynamic>> = [];
	static var landings:Array<Node<Dynamic>> = [];
	static var landingsTaken:Array<Node<Dynamic>> = [];
	static final memos:Array<Node<Dynamic>> = [];
	static final renders:Array<Node<Dynamic>> = [];
	static final effects:Array<Node<Dynamic>> = [];
	// (applies on the screen: effects whose run joined no transaction)
	static var applies:Array<Node<Dynamic>> = [];
	static var appliesTaken:Array<Node<Dynamic>> = [];
	// (the transactions done with, nothing pointing at them: reused)
	static final spareTx:Array<Tx> = [];
	// (the applies being run, a list per nesting)
	static final batches:Array<Array<Node<Dynamic>>> = [];
	static var batchDepth = 0;
	// (transactions parked: waiting on async something they render reads)
	static final held:Array<Tx> = [];
	// the transaction whose computations run now (null: the screen)
	static var world:Null<Tx> = null;
	static var running = false;
	// (inside flush(fn): its writes wait for its own flush)
	static var holding = 0;
	static var asked = false;
	static var failure:Null<haxe.Exception> = null;
	static var hasFailure = false;
	// (the default store's flushes of writes: an unowned memo's freshness; a store's its own)
	static var ticks = 0;

	public static function flush()
		if (!running) run();

	static function run() {
		running = true;
		asked = false;
		// (the loop in a function of its own: locals inside a try are boxed)
		try loop() catch (e:haxe.Exception) resetThrowing(e);
		running = false;
		world = null;
		if (hasFailure) rethrow();
	}

	// (a throw out of the flush: the queues emptied first)
	static function resetThrowing(e:haxe.Exception) {
		reset();
		throw Errors.kept(e);
	}

	// (the first error a flush met, after it ran what it could)
	static function rethrow() {
		var e = failure;
		reset();
		throw Errors.carried(e);
	}

	static function loop() {
		while (writes.length > 0 || landings.length > 0 || memos.length > 0 || renders.length > 0 || effects.length > 0
			|| applies.length > 0 || releases.length > 0) {
			if (landings.length > 0) {
				var ls = landings;
				landings = landingsTaken;
				landingsTaken = ls;
				for (n in ls) {
					// (an answer to a run superseded since it was queued: dropped, the new run's wait kept)
					if (n.answerOf != n.asked) {
						n.answer = null;
						continue;
					}
					var tx = n.pendingIn != null ? n.pendingIn.find() : null;
					if (tx == null || tx.committed) tx = newTx(n.home);
					n.pendingIn = null;
					world = tx;
					n.land();
					// (what waits in it runs again in its world: a mount over what it staged can show now)
					var bs = tx.find().blocked;
					for (i in 0...bs.length)
						if (i < bs.length && !bs[i].disposed) bs[i].mark(Node.DIRTY);
					drain();
					settle();
				}
				ls.resize(0);
			}
			if (writes.length > 0) {
				var ws = writes;
				writes = writesTaken;
				writesTaken = ws;
				// (a transaction a store: what one screen waits on never holds
				// another's commit; the default store's first, then each screen's
				// in the order of their first writes)
				while (ws.length > 0) {
					var store = ws[0].home, rest = 0;
					if (store != null) for (n in ws)
						if (n.home == null) {
							store = null;
							break;
						}
					var tx = world = newTx(store);
					if (store == null) ticks++ else store.ticks++;
					for (n in ws)
						if (n.home == store) n.stageWrite(tx) else ws[rest++] = n;
					ws.resize(rest);
					drain();
					settle();
					// (what its commit made stale, outside a transaction: never in the next store's)
					drain();
				}
			}
			// (what is stale outside a transaction: verdict readers after a commit)
			drain();
			if (applies.length > 0) {
				// (those a commit has not applied since)
				var as = applies;
				applies = appliesTaken;
				appliesTaken = as;
				var batch = takeBatch();
				for (n in as)
					if (n.toApply) batch.push(n);
				as.resize(0);
				runApplies(batch);
				giveBatch(batch);
			}
			// (free memos nothing read again by the flush's end let go of their
			// sources: one dropped and read again within a run, a component's
			// memo made anew, keeps them and its value)
			if (releases.length > 0 && writes.length == 0 && landings.length == 0 && memos.length == 0 && renders.length == 0
				&& effects.length == 0 && applies.length == 0) {
				var rs = releases, first:Null<haxe.Exception> = null;
				releases = releasesTaken;
				releasesTaken = rs;
				for (n in rs)
					try n.unlinkSources() catch (e:haxe.Exception) if (first == null) first = e;
				rs.resize(0);
				if (first != null) throw first;
			}
		}
	}

	// (a free memo that lost its last reader: let go at the flush's end, unless read again)
	static var releases:Array<Node<Dynamic>> = [];
	static var releasesTaken:Array<Node<Dynamic>> = [];

	static function enqueueRelease(n:Node<Dynamic>)
		if (!releases.contains(n)) releases.push(n);

	public static function flushWith<T>(fn:Void->T):T {
		holding++;
		var r = try fn() catch (e:haxe.Exception) {
			holding--;
			throw Errors.kept(e);
		}
		holding--;
		flush();
		return r;
	}

	static function drain() {
		runQueue(memos);
		runQueue(renders);
		runQueue(effects);
	}

	// (parents first: a parent running again disposes its old children before
	// they run; each batch the queue's nodes so far, sorted in place by depth,
	// then height (stable: the rest in the order they were queued), then run,
	// those it queues the next batch)
	static function runQueue(q:Array<Node<Dynamic>>) {
		var start = 0;
		try {
			while (start < q.length) {
				var end = q.length;
				sortByDepth(q, start, end);
				for (i in start...end) {
					var n = q[i];
					n.queued = false;
					n.updateIfNecessary();
				}
				start = end;
			}
		} catch (e:haxe.Exception) {
			q.resize(0);
			throw Errors.kept(e);
		}
		q.resize(0);
	}

	// (an insertion sort: a queue is mostly in order already)
	static function sortByDepth(q:Array<Node<Dynamic>>, start:Int, end:Int) {
		for (i in start + 1...end) {
			var n = q[i];
			if (!before(n, q[i - 1])) continue;
			var j = i;
			while (j > start && before(n, q[j - 1])) {
				q[j] = q[j - 1];
				j--;
			}
			q[j] = n;
		}
	}

	// (owners first; of one depth, the lower in the graph: Solid 2's height order)
	static inline function before(a:Node<Dynamic>, b:Node<Dynamic>):Bool
		return a.depth < b.depth || a.depth == b.depth && @:privateAccess a.height < @:privateAccess b.height;

	// (a transaction: a spare one, else new)
	// (a transaction of a store's nodes: a spare one, else new)
	static function newTx(store:Null<Atoms>):Tx {
		var t = spareTx.length > 0 ? spareTx.pop() : new Tx();
		t.store = store;
		return t;
	}

	// (a list for applies to run: reused, one per nesting)
	static function takeBatch():Array<Node<Dynamic>> {
		if (batchDepth == batches.length) batches.push([]);
		return batches[batchDepth++];
	}

	static function giveBatch(b:Array<Node<Dynamic>>) {
		b.resize(0);
		batchDepth--;
	}

	// (render effects' applies before the others')
	static function runApplies(ns:Array<Node<Dynamic>>) {
		for (n in ns)
			if (n.kind == Node.RENDER && !n.disposed) n.runApply();
		for (n in ns)
			if (n.kind != Node.RENDER && !n.disposed) n.runApply();
	}

	// (the world's transaction: parked while a render effect waits in it, else committed)
	static function settle() {
		var t = world.find();
		world = null;
		if (t.blocked.length > 0) t.park();
		if (t.blocked.length > 0 || t.waiting()) {
			if (!held.contains(t)) held.push(t);
			// (its readers, served the screen, see it held now: isPending)
			for (n in t.readers)
				if (!n.disposed && !t.effects.contains(n)) n.mark(Node.DIRTY);
			return;
		}
		held.remove(t);
		commit(t);
	}

	static function commit(t:Tx) {
		t.committed = true;
		for (n in t.nodes)
			if (n.stagedIn != null && n.stagedIn.find() == t) n.commitStaged();
		for (n in t.effects)
			n.toApply = false;
		runApplies(t.effects);
		// (its frame readers, served the committed values, run again on the screen)
		for (n in t.readers)
			if (!n.disposed && !t.effects.contains(n)) n.mark(Node.DIRTY);
		// (one nothing else points at: reused)
		if (!t.shared && t.into == null) {
			t.reset();
			spareTx.push(t);
		}
	}

	// the world joins other (a computation read what other stages): one transaction
	static function join(other:Tx):Tx {
		if (world == null) return other.find();
		world = Tx.merge(world, other);
		return world;
	}

	// (b merged into a: a parked if either was)
	static function merged(a:Tx, b:Tx) {
		if (held.remove(b) && !held.contains(a)) held.push(a);
	}

	// (a store let go or cleared: its writes not flushed yet, its answers not
	// landed and its transactions parked dropped, nothing of it kept here)
	static function forget(store:Atoms) {
		var rest = 0;
		for (n in writes)
			if (n.home == store) n.hasPending = false else writes[rest++] = n;
		writes.resize(rest);
		rest = 0;
		for (n in landings)
			if (n.home != store) landings[rest++] = n;
		landings.resize(rest);
		rest = 0;
		for (t in held)
			if (t.store != store) held[rest++] = t;
		held.resize(rest);
	}

	static function enqueueWrite(n:Node<Dynamic>) {
		writes.push(n);
		ask();
	}

	static function landing(n:Node<Dynamic>) {
		landings.push(n);
		ask();
	}

	// a stale computation: to run
	static function enqueue(n:Node<Dynamic>) {
		if (n.queued) return;
		n.queued = true;
		(n.kind == Node.RENDER ? renders : n.kind == Node.EFFECT ? effects : memos).push(n);
		ask();
	}

	// an effect computed on the screen: its apply to run
	static function enqueueApply(n:Node<Dynamic>) {
		if (n.toApply) return;
		n.toApply = true;
		applies.push(n);
		ask();
	}

	// an error in a cleanup or an apply: in a flush, thrown at its end; else now
	static function report(e:haxe.Exception) {
		if (running) failed(e) else throw Errors.carried(e);
	}

	// (an effect's error nothing handled: the flush throws it, after the others ran)
	static function failed(e:haxe.Exception) {
		if (hasFailure) return;
		failure = e;
		hasFailure = true;
	}

	static function ask() {
		if (running || holding > 0 || asked || later == null) return;
		asked = true;
		later(flush);
	}

	static function reset() {
		running = false;
		world = null;
		batchDepth = 0;
		for (b in batches)
			b.resize(0);
		for (q in [writes, landings, memos, renders, effects, applies]) {
			for (n in q) {
				n.queued = false;
				n.toApply = false;
				n.hasPending = false;
				n.state = Node.CLEAN;
			}
			q.resize(0);
		}
		failure = null;
		hasFailure = false;
	}
}
