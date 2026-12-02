package helder.app.view.graph;

import helder.tools.test.Test;
import helder.app.view.graph.Awaitable;
import helder.app.view.graph.Graph.*;

// (made at the module's top level: the default store their home)
final count = signal(0);
final double = memo(() -> count() * 2);
// (an answer each store asks for: the first answered by hand, the next never)
final loads:Array<Later<Int>> = [];
final slow = memo(() -> {
	var l = new Later<Int>();
	if (count() == 0) l.resolve(0) else loads.push(l);
	l;
});

// (f with top-level effects recorded for the stores made in it, let go after)
function recording(f:Void->Void) {
	Atoms.record = true;
	try f() catch (e:haxe.Exception) {
		Atoms.forget();
		throw e;
	}
	Atoms.forget();
}

// (stores a and b, let go after f)
function two(f:(Atoms, Atoms) -> Void) {
	var a = new Atoms("a"), b = new Atoms("b");
	f(a, b);
	a.dispose();
	b.dispose();
	flush();
}

// (what f returns, or the message it throws)
function attempt(f:Void->Dynamic):Dynamic
	return try f() catch (e:haxe.Exception) e.message;

// atoms in stores (Jotai's): each store its own nodes of them, the default
// the atoms themselves; one graph, a flush's transactions a store each
function tests() {
	afterEach(() -> {
		count(0);
		flush();
	});
	test("a store's writes, unseen by another and the default", () -> two((a, b) -> {
		a.run(() -> count(3));
		flush();
		equals([a.run(() -> count()), b.run(() -> count()), count()], [3, 0, 0]);
		count(1);
		flush();
		equals([a.run(() -> count()), b.run(() -> count()), count()], [3, 0, 1]);
	}));
	test("update reads what was written before it in the store", () -> two((a, b) -> {
		a.run(() -> {
			count(c -> c + 1);
			count(c -> c + 1);
		});
		flush();
		equals([a.run(() -> count()), b.run(() -> count())], [2, 0]);
	}));
	test("a memo a store's, computed from its nodes", () -> two((a, b) -> {
		var shown = [];
		a.run(() -> root(_ -> renderEffect(() -> double(), v -> shown.push(v))));
		flush();
		a.run(() -> count(5));
		flush();
		equals(shown, [0, 10]);
		equals([a.run(() -> double()), b.run(() -> double()), double()], [10, 0, 0]);
	}));
	test("one store held on its async, another's write in the same flush committed", () -> two((a, b) -> {
		var inA = [], inB = [];
		a.run(() -> root(_ -> renderEffect(() -> '${count()}:${slow()}', v -> inA.push(v))));
		b.run(() -> root(_ -> renderEffect(() -> count(), v -> inB.push(v))));
		flush();
		a.run(() -> count(1));
		b.run(() -> count(1));
		flush();
		equals(inA, ["0:0"]);
		equals(inB, [0, 1]);
		equals([a.run(() -> count.peek()), b.run(() -> count.peek())], [0, 1]);
	}));
	test("isPending and latest per store", () -> two((a, b) -> {
		a.run(() -> root(_ -> renderEffect(() -> slow(), _ -> {})));
		b.run(() -> root(_ -> renderEffect(() -> slow(), _ -> {})));
		flush();
		a.run(() -> count(1));
		flush();
		equals([a.run(() -> isPending(() -> slow())), b.run(() -> isPending(() -> slow()))], [true, false]);
		equals([a.run(() -> latest(() -> count())), b.run(() -> latest(() -> count()))], [1, 0]);
	}));
	test("two stores' answers land each in its own, out of order", () -> two((a, b) -> {
		loads.resize(0);
		var inA = [], inB = [];
		a.run(() -> root(_ -> renderEffect(() -> slow(), v -> inA.push(v))));
		b.run(() -> root(_ -> renderEffect(() -> slow(), v -> inB.push(v))));
		flush();
		a.run(() -> count(1));
		b.run(() -> count(2));
		flush();
		equals(loads.length, 2);
		loads[1].resolve(20);
		flush();
		equals([inA, inB], [[0], [0, 20]]);
		loads[0].resolve(10);
		flush();
		equals([inA, inB], [[0, 10], [0, 20]]);
		equals([a.run(() -> count()), b.run(() -> count())], [1, 2]);
	}));
	test("a loading boundary per store", () -> two((a, b) -> {
		loads.resize(0);
		var shown = [[], []];
		for (k => s in [a, b])
			s.run(() -> root(_ -> {
				var l = loadingBoundary(() -> 'v${slow()}', () -> "loading");
				renderEffect(() -> l(), v -> shown[k].push(v));
			}));
		flush();
		a.run(() -> count(1));
		flush();
		equals(shown, [["loading", "v0"], ["loading", "v0"]]);
		loads[0].resolve(5);
		flush();
		equals(shown, [["loading", "v0", "v5"], ["loading", "v0"]]);
	}));
	test("an error in one store's memo never reaches another's boundary", () -> two((a, b) -> {
		var bad = signal(false);
		var risky = memo(() -> bad() ? throw "boom" : "fine");
		var shown = ["", ""];
		for (k => s in [a, b])
			s.run(() -> root(_ -> {
				var e = errorBoundary(() -> risky(), (error, _) -> 'caught ${error()}');
				renderEffect(() -> e(), v -> shown[k] = v);
			}));
		flush();
		a.run(() -> bad(true));
		flush();
		equals(shown, ["caught boom", "fine"]);
	}));
	test("equals and unobserved carried to a store's nodes", () -> two((a, b) -> {
		var runs = 0, gone = [];
		var same = signalOf(1, {equals: (x, y) -> true});
		var watched = memo(() -> same() + 1, {unobserved: () -> gone.push(Atoms.current?.name)});
		a.run(() -> {
			var d = root(dispose -> {
				effect(() -> watched(), (_, _) -> {
					runs++;
					null;
				});
				dispose;
			});
			flush();
			same(2);
			flush();
			equals([same(), runs], [1, 1]);
			d();
			flush();
		});
		equals(gone, ["a"]);
	}));
	test("a derived signal written in a store, then its source changing there", () -> two((a, b) -> {
		var src = signal(1);
		var d = signalOf((_ -> src() * 10 : Null<Int>->Int));
		a.run(() -> d(5));
		flush();
		equals([a.run(() -> d()), b.run(() -> d())], [5, 10]);
		a.run(() -> src(2));
		flush();
		equals([a.run(() -> d()), b.run(() -> d())], [20, 10]);
	}));
	test("ownedWrite carried: written in a computation in a store", () -> two((a, b) -> {
		var log = signalOf(0, {ownedWrite: true});
		a.run(() -> root(_ -> renderEffect(() -> {
			log(7);
			0;
		}, _ -> {})));
		flush();
		equals([a.run(() -> log()), b.run(() -> log()), log()], [7, 0, 0]);
	}));
	test("clear: values back to their start, top-level effects made again once, their cleanups run", () -> recording(() -> {
		var runs = [], cleaned = 0;
		effect(() -> count(), (v, _) -> {
			runs.push(v);
			() -> cleaned++;
		});
		flush();
		var a = new Atoms("a");
		flush();
		a.run(() -> count(4));
		flush();
		equals(runs, [0, 0, 4]);
		a.clear();
		flush();
		equals([cleaned, a.run(() -> count())], [2, 0]);
		equals(runs, [0, 0, 4, 0]);
		a.dispose();
		flush();
		equals(cleaned, 3);
	}));
	test("stores made and let go: the atoms keep nothing of them, their effects never run again", () -> recording(() -> {
		var seen = 0;
		effect(() -> double(), (_, _) -> {
			seen++;
			null;
		});
		flush();
		var node = @:privateAccess count.node(), observers = @:privateAccess node.observers?.length ?? 0;
		for (k in 0...200) {
			var a = new Atoms("a" + k);
			a.run(() -> root(_ -> renderEffect(() -> double(), _ -> {})));
			a.run(() -> count(k));
			flush();
			a.dispose();
		}
		equals(@:privateAccess node.observers?.length ?? 0, observers);
		var runs = seen;
		count(1000);
		flush();
		equals(seen, runs + 1);
	}));
	test("a store let go: running, reading or writing in it is an error", () -> {
		var a = new Atoms("gone");
		a.dispose();
		equals(attempt(() -> a.run(() -> 1)), "a store let go (gone) run");
		var was = Atoms.current;
		Atoms.current = a;
		var read = attempt(() -> count());
		var wrote = attempt(() -> {
			count(1);
			0;
		});
		Atoms.current = was;
		equals([read, wrote], ["a store let go (gone) read or written", "a store let go (gone) read or written"]);
	});
	test("two stores' transactions never merge: the guard names it", () -> two((a, b) -> {
		var y = signal(0), x = a.run(() -> signal(0));
		var waits = memo(() -> {
			var l = new Later<Int>();
			if (y() == 0) l.resolve(0);
			l;
		});
		var both = memo(() -> x() + y());
		root(_ -> {
			renderEffect(() -> waits(), _ -> {});
			renderEffect(() -> both(), _ -> {});
		});
		flush();
		y(1);
		flush();
		a.run(() -> x(1));
		equals(attempt(() -> {
			flush();
			0;
		}), "two screens' transactions merged: a node of one store read another's (helder.app.view.graph.Atoms)");
	}));
	test("an effect's error handler runs in its store", () -> two((a, b) -> {
		var bad = signal(false), seen = [];
		a.run(() -> root(_ -> effect(() -> bad() ? throw "boom" : 0, (_, _) -> null, e -> seen.push(Atoms.current?.name))));
		flush();
		a.run(() -> bad(true));
		flush();
		equals(seen, ["a"]);
	}));
	test("an effect's cleanup runs in its store, again and as it is let go", () -> two((a, b) -> {
		var seen = [];
		var d = a.run(() -> root(dispose -> {
			effect(() -> count(), (_, _) -> () -> seen.push(Atoms.current?.name));
			dispose;
		}));
		flush();
		a.run(() -> count(1));
		flush();
		d();
		equals(seen, ["a", "a"]);
	}));
	test("boundaries made at the top level: each store's its own, its error its own", () -> two((a, b) -> {
		var bad = signal(0);
		var caught = errorBoundary(() -> bad() > 0 ? throw 'bad ${bad()}' : "fine", (error, _) -> 'caught ${error()}');
		var loaded = loadingBoundary(() -> 'v${slow()}', () -> "loading");
		a.run(() -> bad(2));
		flush();
		equals([a.run(() -> caught()), b.run(() -> caught()), caught()], ["caught bad 2", "fine", "fine"]);
		equals([a.run(() -> loaded()), b.run(() -> loaded())], ["loading", "loading"]);
		flush();
		equals([a.run(() -> loaded()), b.run(() -> loaded())], ["v0", "v0"]);
	}));
	test("a write in one store does not make another's unobserved memo run again", () -> two((a, b) -> {
		var asks = 0, later:Later<Int> = null;
		var async = memo(() -> {
			asks++;
			later = new Later<Int>();
			(later : Dynamic);
		});
		// (a memo made in each run reads it: for a moment nothing observes it)
		var reader = memo(() -> {
			var inner = memo(() -> async() + 1);
			inner();
		});
		var shown = [];
		b.run(() -> root(_ -> effect(() -> reader(), (v, _) -> {
			shown.push(v);
			null;
		})));
		flush();
		a.run(() -> count(5));
		flush();
		later.resolve(1);
		flush();
		// (once as it was made, in the default store; once in b)
		equals(asks, 2);
		equals(shown, [2]);
	}));
	test("a write not flushed when its store is cleared is let go with it", () -> two((a, b) -> {
		var asks = 0;
		var async = memo(() -> {
			asks++;
			count();
			(new Later<Int>() : Dynamic);
		});
		a.run(() -> count(5));
		a.clear();
		a.run(() -> try async() catch (_:Dynamic) null);
		var made = asks;
		flush();
		a.run(() -> try async() catch (_:Dynamic) null);
		equals([asks - made, a.run(() -> count())], [0, 0]);
	}));
	test("a store let go keeps nothing parked in the scheduler", () -> two((a, b) -> {
		var held = @:privateAccess Scheduler.held.length;
		a.run(() -> root(_ -> renderEffect(() -> '${count()}:${slow()}', _ -> {})));
		flush();
		a.run(() -> count(1));
		flush();
		equals(@:privateAccess Scheduler.held.length, held + 1);
		a.dispose();
		equals(@:privateAccess Scheduler.held.length, held);
	}));
	test("a signal made in a store: its home there, the default seeing through to it", () -> two((a, b) -> {
		var local = a.run(() -> signal(1));
		local(2);
		flush();
		equals([local(), a.run(() -> local()), b.run(() -> local())], [2, 2, 1]);
	}));
	// (a live literal's slot, helder.app.dev.Literals: code, not state)
	test("a shared signal: one node every store reads, a write seen by all, a store made later too", () -> two((a, b) -> {
		var literal:Signal<String> = new Signal(Node.signal("#3b82f6", {shared: true}));
		var inA = [], inB = [];
		a.run(() -> root(_ -> renderEffect(() -> literal(), v -> inA.push(v))));
		b.run(() -> root(_ -> renderEffect(() -> '${count()}:${literal()}', v -> inB.push(v))));
		flush();
		// (written outside the stores, as Hot.literals patches it, beside a store's own write)
		literal("#ef4444");
		b.run(() -> count(1));
		flush();
		equals([inA, inB], [["#3b82f6", "#ef4444"], ["0:#3b82f6", "1:#ef4444"]]);
		var c = new Atoms("c");
		equals([a.run(() -> literal()), c.run(() -> literal()), literal()], ["#ef4444", "#ef4444", "#ef4444"]);
		// (written in a store: the same node)
		c.run(() -> literal("#22c55e"));
		flush();
		equals([a.run(() -> literal()), b.run(() -> literal())], ["#22c55e", "#22c55e"]);
		equals(inA, ["#3b82f6", "#ef4444", "#22c55e"]);
		c.dispose();
	}));
	test("a shared signal first read in a store is the default store's", () -> two((a, b) -> {
		var literal:Null<Signal<Int>> = null;
		a.run(() -> literal = new Signal(Node.signal(1, {shared: true})));
		literal(2);
		flush();
		equals([a.run(() -> literal()), b.run(() -> literal()), literal()], [2, 2, 2]);
	}));
	// (a run that joins a transaction staged ahead reads its value, whichever
	// of the two merged was kept as the root; found by AtomsModel's settled
	// property: a store's memo kept its old sum for good)
	test("a memo read in a held transaction's world after its async answer sees the store's write", () -> recording(() -> {
		var asks:Array<{l:Later<Int>, v:Int}> = [], shown = [];
		var s0 = signal(0), s1 = signal(1);
		function async()
			return memo(() -> {
				var l = new Later<Int>();
				asks.push({l: l, v: s1()});
				(l : Dynamic);
			});
		var a4 = async();
		var n12 = memo(() -> s0() + (a4() : Int));
		var a13 = async();
		var n24 = memo(() -> (a13() : Int) + s0());
		effect(_ -> n24(), (v, _) -> if (Atoms.current != null) shown.push(v));
		renderEffect(_ -> n12(), _ -> {});
		flush();
		var st = new Atoms("1");
		st.run(() -> for (n in [a4, n12, a13, n24]) attempt(() -> untrack(() -> n())));
		flush();
		st.run(() -> s0(1));
		flush();
		var rounds = 0;
		while (asks.length > 0 && rounds < 20) {
			for (x in asks.splice(0, asks.length))
				x.l.resolve(x.v * 10);
			flush();
			rounds++;
		}
		equals([st.run(() -> untrack(() -> n24())), st.run(() -> untrack(() -> n12()))], [11, 11]);
		equals(shown, [11]);
		st.dispose();
	}));
	// (its answer dropped while its source was pending, the source settling
	// unchanged: the wait ended without a run, nothing shown for good; found by
	// AtomsModel's settled property, a store's asks landing in their order)
	test("an async memo whose source settles unchanged after a wait asks again and shows", () -> recording(() -> {
		var asks:Array<{l:Later<Int>, v:Int}> = [], shown = [];
		var s0 = signal(0), s2 = signal(2);
		var n5 = memo(() -> {
			var l = new Later<Int>();
			asks.push({l: l, v: s0()});
			(l : Dynamic);
		});
		var n12 = memo(() -> s0() + (n5() : Int));
		var n31 = memo(() -> s2() % 2 == 0 ? s0() : n12());
		var n32 = memo(() -> {
			var v = n31();
			var l = new Later<Int>();
			asks.push({l: l, v: v});
			(l : Dynamic);
		});
		effect(_ -> n32(), (v, _) -> if (Atoms.current != null) shown.push(v));
		flush();
		var st = new Atoms("4");
		st.run(() -> for (n in [n31, n32, n5, n12]) attempt(() -> untrack(() -> n())));
		flush();
		st.run(() -> s2(1));
		flush();
		var rounds = 0;
		while (asks.length > 0 && rounds < 20) {
			for (x in asks.splice(0, asks.length))
				x.l.resolve(x.v * 10);
			flush();
			rounds++;
		}
		equals(st.run(() -> attempt(() -> untrack(() -> n32()))), 0);
		equals(shown, [0]);
		st.dispose();
	}));
	// (marked pending through a chain from an async memo asked again, whose
	// answer leaves the chain unchanged: the wait ended by the transaction that
	// marked each, a store's another; found by AtomsModel's settled property)
	test("a chain pending through an async memo, its answer changing nothing, waits no more", () -> recording(() -> {
		var asks:Array<{l:Later<Int>, v:Int}> = [], shown = [];
		var s0 = signal(0);
		function async()
			return memo(() -> {
				var l = new Later<Int>();
				asks.push({l: l, v: s0()});
				(l : Dynamic);
			});
		var n2 = async(), n3 = async();
		var n8 = memo(() -> Std.int(Math.min((n2() : Int), 0)));
		var n4 = memo(() -> (n2() : Int) == 3 ? throw "three" : (n2() : Int));
		var n9 = memo(() -> n8() == 3 ? throw "three" : n8());
		var n10 = memo(() -> (n3() : Int) + n9());
		var sink = signalOf(0, {ownedWrite: true});
		effect(_ -> n10(), (v, _) -> if (Atoms.current != null) shown.push(v));
		// (an effect writing what nothing reads: its write a transaction of its own)
		effect(_ -> n4(), (v:Int, _) -> sink(x -> x > v ? x : v));
		flush();
		var st = new Atoms("1");
		st.run(() -> for (n in [n2, n3, n4, n8, n9, n10]) attempt(() -> untrack(() -> n())));
		flush();
		st.run(() -> s0(5));
		var rounds = 0;
		while (rounds < 20) {
			for (x in asks.splice(0, asks.length))
				if (!x.l.cancelled) x.l.resolve(x.v * 10);
			flush();
			rounds++;
			if (!Lambda.exists(asks, x -> !x.l.cancelled)) break;
		}
		equals([st.run(() -> untrack(() -> n10())), st.run(() -> untrack(() -> isPending(() -> n10())) ? 1 : 0)], [50, 0]);
		equals(shown, [0, 50]);
		st.dispose();
	}));
}
