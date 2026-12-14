import Jit.K;
import Jit.Exit;
import Jit.Fn;
import Rt.*;
import Rt.W;
import haxe.ds.Vector;
import helder.js.eval.Def;
import helder.js.eval.Op as B;
import hxmc.I64;
import hxmc.Mir;
import hxmc.Opt;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Graph (E35, --graph2): the optimizing tier's MIR for one function in two
// passes over its bytecode blocks, in place of the walker's versions where it
// can (null otherwise, and Jit.build compiles it as before).
//
// Pass 1, the abstract interpretation: the emitter run dry, into a MIR
// function thrown away, over the bytecode blocks in pc order (every forward
// edge before its target; back edges only into loop headers). Its domain is
// a kind per frame slot (K: INT, NUM, BOOL, WORD, REF; feedback from the
// outcome cells chooses them where a WORD is used as a number) and, per loop
// header, which slots the loop changes. A block's entry kinds are the join of
// its arrivals; a header's are its entry's, sharpened by the header cell (the
// kinds the baseline's back edges saw) and widened by what the back edges
// bring, to a fixpoint (a few rounds). Header phis start on every live slot;
// a phi every back edge feeds itself is dropped and the round run again.
//
// Pass 2, the emit: the same walk, once, with the entry kinds known, so that
// every edge converts its values to its target's kinds before it jumps: one
// MIR block (and its guards' blocks) per bytecode block, phis only where the
// values differ, a dedicated preheader per loop (where loop-invariant checks
// are made once: the number checks of the header cell, array proofs of the
// locals the loop reads as arrays), guards to exit tails shared per frame
// state (the boxed live slots stored home, jit2_exit with the Exit's index,
// the baseline resumed at that pc: --base-any-pc).
//
// Values: one MIR value per slot, its kind's representation (Jit.K); facts
// per value: a shape or layout word (Jit.facts, killed by calls and
// transitions), and "below 2^31 - 1" (lt) for ints a compare bounded.
// An op with no feedback (an empty outcome cell or cache) is an exit, an op
// outside the subset or a feedback mix not handled is a bail: null.
@:access(Jit)
@:access(Jit.K)
@:hxmc.unsafe(gc)
class Graph {
	public static var on = false;
	// (--graph2-inline: small monomorphic callees inlined, by the walker's code)
	public static var inlines = false;
	public static var built = 0;
	public static var bails = 0;
	public static var exits = 0;
	public static var reasons:Map<String, Int> = new Map();
	static var trace = Sys.getEnv("JIT2_GRAPH_TRACE") != null;
	static var only = Sys.getEnv("JIT2_GRAPH_ONLY");
	static var nth = Sys.getEnv("JIT2_GRAPH_NTH");
	static var calls = 0;

	public static function build(j:Jit):MFunc {
		if (j.fn.top) return fail("top level");
		if (only != null && only != j.fn.code.name) return fail("JIT2_GRAPH_ONLY");
		// (diagnosis: JIT2_GRAPH_NTH=k builds only the k-th function it is asked for)
		calls++;
		if (nth != null && Std.parseInt(nth) != calls) return fail("JIT2_GRAPH_NTH");
		var g = new Graph(j);
		var mf:MFunc = null, t0 = haxe.Timer.stamp();
		var extra0 = j.stackExtra, calls0 = j.calls, trans0 = j.transitions, this0 = j.thisLive;
		g.inl0 = Jit.inlSteps;
		g.all0 = Jit.allSteps;
		var msg = try {
			mf = g.run();
			null;
		} catch (x:Dynamic) Std.string(x);
		if (msg != null) {
			// (the walker's state as it was: it compiles from here)
			j.sp = 0;
			j.pc = 0;
			j.icOrd = 0;
			j.facts = new Map();
			j.fnFacts = new Map();
			j.stackExtra = extra0;
			j.calls = calls0;
			j.transitions = trans0;
			j.thisLive = this0;
			j.mf = null;
			Jit.inlSteps = g.inl0;
			Jit.allSteps = g.all0;
			if (Jit.rethrow && !StringTools.startsWith(msg, "graph2: ")) throw msg;
			return fail(msg);
		}
		built++;
		if (trace) Sys.stderr().writeString('graph2 built ${j.fn.code.name}${j.osr != null ? " osr " + j.osr.pc : ""}: ${mf.vals.length} MIR, ${g.rounds} rounds, ${Math.round((haxe.Timer.stamp() - t0) * 1e4) / 10} ms\n');
		return mf;
	}

	static function fail(msg:String):MFunc {
		bails++;
		if (StringTools.startsWith(msg, "graph2: ")) msg = msg.substr(8);
		reasons.set(msg, (reasons.exists(msg) ? reasons.get(msg) : 0) + 1);
		if (trace) Sys.stderr().writeString('graph2 bail: $msg\n');
		return null;
	}

	public static function summary():String {
		var rs = [for (k => v in reasons) '$k: $v'];
		rs.sort(Reflect.compare);
		return 'graph2 built $built bails $bails exits $exits' + (rs.length > 0 ? ' (' + rs.join("; ") + ')' : '');
	}

	var j:Jit;
	var fn:Jit.Fn;
	var code:Vector<Int>;
	var nloc:Int;
	// bytecode blocks: by start pc, in pc order; the block of each pc
	var starts:Array<Int> = [];
	var blockEnd:Map<Int, Int> = new Map(); // (start -> pc past its last op)
	var loopEnd:Map<Int, Int> = new Map(); // (header -> its last back edge's pc)
	// pass state
	var dry = true;
	var arrivals:Map<Int, Array<Arrival>> = new Map(); // (by target: start pc; a header's are its preheader's)
	var entryOf:Map<Int, MBlock> = new Map();
	var entryKinds:Map<Int, Array<Int>> = new Map(); // (pass 1's join at each block, preheaders under -1 - pc)
	// headers: their phis (slot -> phi id, -1 none), the values the header has,
	// what was learned of their kinds and phis
	var hdrBlock:Map<Int, MBlock> = new Map();
	var hdrKinds:Map<Int, Array<Int>> = new Map();
	var hdrVals:Map<Int, Array<Int>> = new Map();
	var hdrPhis:Map<Int, Array<Int>> = new Map();
	var widen:Map<Int, Array<Int>> = new Map();
	// (pass 1: the kinds the back edges brought, joined over rounds: a header
	// slot the entry brings as a word and no back edge of the baseline saw
	// is made what the loop's own back edges bring, checked once on the way in)
	var sharp:Map<Int, Array<Int>> = new Map();
	// (this block's: words proved numbers or objects, by value; own fields
	// read, by object value, offset and overflow, valid while the facts keep
	// FC: a call clears them)
	var rcache:Map<Int, {k:Int, v:Int}> = new Map();
	var fcache:Map<String, {k:Int, v:Int}> = new Map();
	static inline var FC = -77;
	var noPhi:Map<Int, Array<Bool>> = new Map();
	var kills:Map<Int, Bool> = new Map(); // (loops with a call or a transition: no facts across their back edges)
	var killsSeen:Map<Int, Bool> = new Map();
	var nontriv:Map<Int, Array<Bool>> = new Map(); // (pass 1: header phis a back edge fed with another value)
	var changed = false;
	var rounds = 0;
	// the op: its pc, its state on entry (exits leave from there)
	var pc = 0;
	var snapKinds:Array<Int>;
	var snapVals:Array<Int>;
	var snapSp = 0;
	var lt:Map<Int, Bool> = new Map();
	// exit tails, by frame state; their exits, by what they record
	var tails:Map<String, Tail> = new Map();
	var tailList:Array<Tail> = [];
	var lim = -1;

	function new(j:Jit) {
		this.j = j;
		fn = j.fn;
		code = j.code;
		nloc = j.nloc;
	}

	static inline function bail(why:String):Dynamic throw "graph2: " + why;

	function run():MFunc {
		j.prepare();
		blocks();
		var osr = j.osr;
		if (osr != null && (!j.headers[osr.pc] || osr.generic)) bail("osr not at a header");
		// pass 1 to a fixpoint
		var round = 0;
		do {
			changed = false;
			emit(true);
			if (++round > 8) bail("no fixpoint");
		} while (changed);
		rounds = round;
		// pass 2
		var mf = emit(false);
		return mf;
	}

	// ---- the bytecode's blocks and loops
	function blocks() {
		var lead = new Map<Int, Bool>(), p = 0;
		lead.set(0, true);
		while (p < code.length) {
			var op = code[p], next = p + 1 + B.SIZE[op];
			var ss = j.succs(p);
			if (ss.length != 1 || ss[0] != next) {
				for (t in ss) lead.set(t, true);
				if (next < code.length) lead.set(next, true);
			}
			for (t in ss) if (t <= p && (!loopEnd.exists(t) || loopEnd.get(t) < p)) loopEnd.set(t, p);
			p = next;
		}
		starts = [for (s in lead.keys()) if (s < code.length) s];
		starts.sort((a, b) -> a - b);
		for (i in 0...starts.length) blockEnd.set(starts[i], i + 1 < starts.length ? starts[i + 1] : code.length);
		// (a loop is entered at its header only: else not one this compiles)
		for (h => e in loopEnd) {
			var q = 0;
			while (q < code.length) {
				for (t in j.succs(q)) if (t > h && t <= e && (q < h || q > e)) bail("a loop entered past its header");
				q += 1 + B.SIZE[code[q]];
			}
		}
	}

	function loopsAt(at:Int):Array<Int> return [for (h => e in loopEnd) if (at >= h && at <= e) h];

	// ---- one pass
	// (the compile's inlining and step budgets as they were before the first
	// pass: each pass starts from them, so that every pass inlines the same)
	var inl0 = 0;
	var all0 = 0;

	function emit(dryRun:Bool):MFunc {
		dry = dryRun;
		Jit.inlSteps = inl0;
		Jit.allSteps = all0;
		arrivals = new Map();
		entryOf = new Map();
		hdrBlock = new Map();
		hdrVals = new Map();
		hdrPhis = new Map();
		killsSeen = new Map();
		nontriv = new Map();
		tails = new Map();
		tailList = [];
		lt = new Map();
		var mf = j.mf = new MFunc("g2_" + fn.id + "_" + fn.code.name);
		j.facts = new Map();
		j.fnFacts = new Map();
		j.stackExtra = 0;
		mf.params = Vector.fromArrayCopy([MTy.I64, MTy.I32]);
		mf.ret = I64;
		mf.entry = j.cur = j.block();
		var p0 = j.ins(Param, I64);
		p0.imm = 0;
		j.fp = p0.id;
		var p1 = j.ins(Param, I32);
		p1.imm = 1;
		j.argc = p1.id;
		// (frames past the limit: RangeError; rt_sp_hw raised to the frame's
		// extent before it is written: Jit.entryCheck)
		lim = j.i64((j.frameWords + 64) * 8);
		j.entryCheck(j.op2(Add, I64, j.fp, lim));
		var osr = j.osr;
		pc = -1;
		if (osr != null) {
			// (argc -1: the exit's state, boxed in the slots' homes)
			var resume = j.block(), normal = j.block();
			j.br(j.cmp(CLt, j.argc, j.i32(0)), resume, normal);
			j.cur = resume;
			var ks = osr.kinds;
			clearState();
			for (s in 0...ks.length) {
				var k = ks[s];
				if (k == K.DEAD) continue;
				if (k >= K.MARK) bail("marks");
				var w = j.load(j.fp, (2 + s) * 8, Opt.MFrame);
				j.set(s, k == K.IDX ? K.INT : k, j.unbox(k, w));
				j.homed[s] = k == K.WORD || k == K.REF;
			}
			j.sp = ks.length - nloc;
			goto(osr.pc);
			j.cur = normal;
		}
		genCheck();
		// (every parameter passed: plain loads; fewer, cold)
		clearState();
		var undef = j.i64(UNDEF);
		var params:Array<Int> = null;
		if (j.argsSlot >= 0 || j.ntSlot >= 0) bail("arguments object or new.target");
		if (fn.code.argCount > 0) {
			var full = j.block(), part = j.block(true), join = j.block();
			j.br(j.cmp(CGe, j.argc, j.i32(fn.code.argCount)), full, part);
			j.cur = full;
			var l1 = [for (s in 0...fn.code.argCount) j.load(j.fp, (2 + s) * 8, Opt.MFrame)];
			j.jmp(join);
			j.cur = part;
			var l2 = [for (s in 0...fn.code.argCount) j.select(I64, j.cmp(CGt, j.argc, j.i32(s)), j.load(j.fp, (2 + s) * 8, Opt.MFrame), undef)];
			j.jmp(join);
			j.cur = join;
			params = [for (s in 0...fn.code.argCount) j.phi(I64, [l1[s], l2[s]])];
		}
		for (s in 0...nloc) {
			j.set(s, K.WORD, s < fn.code.argCount ? params[s] : undef);
			j.homed[s] = false;
		}
		j.sp = 0;
		goto(0);
		// the blocks, in pc order
		for (s in starts) block(s);
		fillTails();
		if (!dry) thread(mf);
		mf.vals[lim].imm = (j.frameWords + 64 + j.stackExtra) * 8;
		if (!dry) shareConsts(mf);
		if (!dry) {
			for (b in mf.blocks) if (b.ins.length > 0 && b.ins[0].op == Phi) for (i in b.ins) if (i.op == Phi && i.args.length != b.preds.length) bail("phi arity");
		}
		// (what pass 1 found about loops' kills and phis: the next round's)
		if (dry) {
			for (h => hp in hdrPhis) {
				var nt = nontriv.get(h), np = noPhi.get(h);
				for (s in 0...hp.length) if (hp[s] >= 0 && (nt == null || !nt[s])) {
					np[s] = true;
					changed = true;
				}
			}
			for (h in loopEnd.keys()) {
				var k = killsSeen.exists(h);
				if (!kills.exists(h) || kills.get(h) != k) {
					kills.set(h, k);
					changed = true;
				}
			}
		}
		return mf;
	}

	function clearState() {
		for (s in 0...j.kind.length) {
			j.kind[s] = K.DEAD;
			j.val[s] = -1;
			j.homed[s] = false;
			j.idx[s] = false;
		}
		j.sp = 0;
	}

	// (code a newer compilation replaced, reached through a function object
	// that still holds it: on to the newer; Jit.build's)
	function genCheck() {
		if (!Jit.lazyVers) return;
		if (fn.genRoot < 0) fn.genRoot = root(W.of(HOLE));
		var stale = j.block(true), fresh = j.block();
		j.br(j.cmp(CNe, j.load(j.rtRoot(fn.genRoot), 0, Opt.MCallOnly), j.i64(fn.gen)), stale, fresh);
		j.cur = stale;
		j.ret(j.helper("jit2_redirect", [j.fp, j.argc], [I64, I32], I64, false));
		j.cur = fresh;
	}

	// ---- control flow
	function save():State
		return {kind: j.kind.copy(), val: j.val.copy(), sp: j.sp, facts: j.facts.copy(), lt: lt.copy()};

	function restore(st:State) {
		j.kind = st.kind.copy();
		j.val = st.val.copy();
		for (s in 0...j.homed.length) {
			j.homed[s] = false;
			j.idx[s] = false;
		}
		j.sp = st.sp;
		j.facts = st.facts.copy();
		lt = st.lt.copy();
	}

	// (the slots live at pc t: dead locals dropped)
	function liveN():Int return nloc + j.sp;

	inline function liveAt(t:Int, s:Int):Bool return s >= nloc || j.live[t][s];

	// the state on to pc t; ends the block
	function goto(t:Int, ?from:Int) {
		if (j.headers[t] && (from == null ? pc : from) >= t) return backEdge(t);
		var key = j.headers[t] ? -1 - t : t;
		var n = liveN();
		// (the target's kinds, known in pass 2: each value converted to its slot's)
		var want = dry ? null : entryKinds.get(key);
		if (!dry && want == null) bail("an edge pass 1 did not see");
		if (!dry && want.length != n) bail("stack depth at a join");
		var ks = [], vs = [];
		for (s in 0...n) {
			if (!liveAt(t, s) || j.kind[s] == K.DEAD) {
				if (liveAt(t, s)) bail("a live slot without a value");
				ks.push(K.DEAD);
				vs.push(-1);
				continue;
			}
			if (j.kind[s] >= K.MARK) bail("marks");
			if (dry) {
				ks.push(j.kind[s]);
				vs.push(j.val[s]);
			} else {
				ks.push(want[s]);
				vs.push(convert(s, want[s]));
			}
		}
		var to = entryOf.get(key);
		if (to == null) entryOf.set(key, to = j.block());
		var list = arrivals.get(key);
		if (list == null) arrivals.set(key, list = []);
		list.push({from: j.cur, kinds: ks, vals: vs, facts: j.facts.copy(), lt: lt.copy()});
		j.jmp(to);
	}

	// the value of slot s as kind k, which it fits (a join's)
	function convert(s:Int, k:Int):Int {
		var have = j.kind[s];
		if (have == k || (have == K.REF && k == K.WORD)) return j.val[s];
		if (k == K.NUM && have == K.INT) return j.op1(I2F, F64, j.val[s]);
		if (k == K.WORD) return j.box(have, j.val[s]);
		return bail('no conversion $have to $k');
	}

	// (a header's back edge: values converted to the header's kinds, a WORD by
	// a check to an INT or NUM the header cell has, the phis fed)
	function backEdge(h:Int) {
		var hk = hdrKinds.get(h), hv = hdrVals.get(h), hp = hdrPhis.get(h);
		if (hk == null) {
			// (a header this compile never reached, as its way in exits: the
			// loop continued in code compiled for an entry there, as from the
			// baseline's back edge)
			snap();
			var t = exitTail(h, -1, 0, -1, false, 4);
			var n0 = t.block.preds.length;
			j.jmp(t.block);
			tailEdges(t, n0);
			return;
		}
		var n = liveN();
		if (n != hk.length) bail("stack depth at a loop header");
		var w = widen.get(h), np = noPhi.get(h);
		var nt = nontriv.get(h);
		if (nt == null) nontriv.set(h, nt = [for (_ in 0...n) false]);
		var vs = [];
		snap();
		for (s in 0...n) {
			if (hk[s] == K.DEAD) {
				vs.push(-1);
				continue;
			}
			var k = j.kind[s], want = hk[s];
			if (k == K.DEAD) bail("a live slot without a value at a back edge");
			if (dry) {
				var sh = sharp.get(h);
				if (sh == null) sharp.set(h, sh = [for (_ in 0...n) K.DEAD]);
				var nk = sh[s] == K.DEAD ? k : K.join(sh[s], k);
				if (nk == K.REF || nk < 0) nk = K.WORD;
				if (nk != sh[s]) {
					sh[s] = nk;
					// (another round where the header could be sharpened by it)
					if (want == K.WORD && s < nloc && (nk == K.INT || nk == K.NUM)) changed = true;
				}
			}
			var v:Int;
			if (k == want || k == K.REF && want == K.WORD) v = j.val[s];
			else if (want == K.NUM && k == K.INT) v = j.op1(I2F, F64, j.val[s]);
			else if (want == K.WORD) v = j.box(k, j.val[s]);
			else if ((k == K.WORD || k == K.REF) && (want == K.INT || want == K.NUM)) {
				numberCheck(s, want, h);
				v = j.val[s];
			} else {
				// (pass 1: the header widened for the next round)
				if (!dry) bail("a back edge misfit in pass 2");
				var nk = K.join(want, k);
				if (nk < 0) bail("marks at a header");
				if (w[s] != nk) {
					w[s] = nk;
					changed = true;
				}
				v = -1;
			}
			vs.push(v);
		}
		var from = j.cur;
		j.jmp(hdrBlock.get(h));
		for (s in 0...n) {
			if (hk[s] == K.DEAD) continue;
			if (hp[s] >= 0) {
				if (vs[s] >= 0) j.mf.vals[hp[s]].addArg(vs[s]);
				else j.mf.vals[hp[s]].addArg(hv[s]);
				if (vs[s] != hp[s]) nt[s] = true;
			} else if (vs[s] != hv[s]) {
				if (!dry) bail("a loop-invariant slot changed in pass 2");
				// (not invariant: a phi next round)
				if (np[s]) {
					np[s] = false;
					changed = true;
				}
			}
		}
	}

	// slot s (a WORD) checked to be kind k (INT: an int word; NUM: either
	// number encoding), and made that kind; else an exit at pc `at` (a loop
	// header's, for a header's checks)
	function numberCheck(s:Int, k:Int, at:Int):Bool {
		var w = j.val[s], ok = j.block();
		// (what the word was, recorded in the header cell: the next compile's kind)
		var c = s < nloc ? j.headerCell(at, s) : null;
		var t = c == null ? exitTail(at, -1, 0, -1) : exitTail(at, c, 0, s);
		guard(j.cmp(CUGe, w, j.i64(k == K.INT ? INT_TAG : DBL_OFF)), ok, t, at);
		j.cur = ok;
		if (k == K.INT) j.set(s, K.INT, j.op1(Trunc, I32, w));
		else j.set(s, K.NUM, decode(w));
		return true;
	}

	// (a number word, either encoding, as a double)
	function decode(w:Int):Int
		return j.op1(BitsToF, F64, j.select(I64, j.cmp(CUGe, w, j.i64(INT_TAG)), j.op1(FToBits, I64, j.op1(I2F, F64, j.op1(Trunc, I32, w))), j.op2(Sub, I64, w, j.i64(DBL_OFF))));

	// a bytecode block: its arrivals joined, its ops
	function block(start:Int) {
		var isHdr = j.headers[start];
		var key = isHdr ? -1 - start : start;
		var list = arrivals.get(key);
		if (list == null) return; // (unreachable)
		j.cur = entryOf.get(key);
		rcache = new Map();
		fcache = new Map();
		join(key, start, list);
		pc = start;
		if (isHdr) header(start);
		var end = blockEnd.get(start);
		while (true) {
			if (!step()) return;
			if (pc >= end) {
				goto(pc, pc - 1);
				return;
			}
		}
	}

	// the state at a block's start, from its arrivals: a phi where they differ
	function join(key:Int, at:Int, list:Array<Arrival>) {
		var n = list[0].kinds.length;
		for (a in list) if (a.kinds.length != n) bail("stack depth at a join");
		clearState();
		j.sp = n - nloc;
		if (j.sp < 0) bail("a join below the locals");
		var ks = [];
		for (s in 0...n) {
			var k = list[0].kinds[s];
			for (a in list) {
				k = K.join(k, a.kinds[s]);
				if (k < 0) bail("marks at a join");
			}
			ks.push(k);
		}
		if (dry) entryKinds.set(key, ks);
		else {
			var want = entryKinds.get(key);
			for (s in 0...n) if (want[s] != ks[s]) bail("a join's kinds changed in pass 2");
		}
		// (preds of the entry block in the arrivals' order)
		var b = j.cur;
		if (b.preds.length != list.length) bail("preds");
		for (i in 0...list.length) if (b.preds[i] != list[i].from) bail("pred order");
		var phis = [];
		for (s in 0...n) {
			if (ks[s] == K.DEAD) continue;
			var v0 = list[0].vals[s], same = true;
			for (a in list) if (a.vals[s] != v0 || a.kinds[s] != ks[s]) same = false;
			if (same) j.set(s, ks[s], v0) else phis.push(s);
		}
		for (s in phis) {
			// (pass 1: kinds differing; the phi's arguments any value, its type the join's)
			j.set(s, ks[s], j.phi(K.ty(ks[s]), [for (a in list) a.vals[s] < 0 ? list[0].vals[s] : a.vals[s]]));
		}
		// facts: what every arrival knows of the value (of each of its phi's arguments)
		var facts = new Map<Int, I64>(), lts = new Map<Int, Bool>();
		for (s in 0...n) {
			if (ks[s] == K.DEAD) continue;
			var f:Null<I64> = null, l = true;
			for (i in 0...list.length) {
				var a = list[i], v = a.vals[s];
				var af = a.facts.get(v);
				if (i == 0) f = af else if (af == null || f == null || af != f) f = null;
				if (!a.lt.exists(v)) l = false;
			}
			if (f != null) facts.set(j.val[s], f);
			if (l && ks[s] == K.INT) lts.set(j.val[s], true);
		}
		j.facts = facts;
		lt = lts;
	}

	// a loop header: its entry (the preheader, the block joined so far) made the
	// header's kinds, its loop-invariant proofs made, then the header with a phi
	// for each slot the loop changes
	function header(h:Int) {
		var n = liveN();
		var w = widen.get(h);
		if (w == null) {
			widen.set(h, w = [for (_ in 0...n) K.DEAD]);
			noPhi.set(h, [for (_ in 0...n) false]);
		}
		if (w.length != n) bail("stack depth at a loop header");
		var np = noPhi.get(h);
		var hk = [];
		for (s in 0...n) {
			var k = j.kind[s];
			if (k == K.DEAD) {
				hk.push(K.DEAD);
				continue;
			}
			// (the header cell: what the baseline's back edges saw)
			var c = s < nloc ? fn.headerCells.get(h * 1024 + s) : null;
			var bits = c == null ? 0 : (Mem.getI64(rootAddr(c), 0) & (7 : I64)).toInt();
			var ck = bits == 1 ? K.INT : bits == 2 || bits == 3 ? K.NUM : -1;
			if ((k == K.WORD || k == K.REF) && ck >= 0 && !fn.noSpec.exists(h)) k = ck;
			else if ((k == K.WORD || k == K.REF) && bits == 0 && s < nloc && !fn.noSpec.exists(h) && sharp.exists(h)) {
				var sk = sharp.get(h)[s];
				if (sk == K.INT || sk == K.NUM) k = sk;
			}
			else if (k == K.INT && ck == K.NUM) k = K.NUM;
			if (w[s] != K.DEAD) k = K.join(k, w[s]);
			if (k == K.REF) k = K.WORD;
			hk.push(k);
		}
		if (trace && !dry) Sys.stderr().writeString('header $h: in ${j.kind.slice(0, n)} widen $w hk $hk\n');
		// (the preheader: the entry's values made the header's kinds, checked)
		var kill = !kills.exists(h) || kills.get(h);
		pc = h;
		snap();
		for (s in 0...n) {
			if (hk[s] == K.DEAD) continue;
			var k = j.kind[s];
			if (k == hk[s] || k == K.REF && hk[s] == K.WORD) continue;
			if ((k == K.WORD || k == K.REF) && (hk[s] == K.INT || hk[s] == K.NUM)) numberCheck(s, hk[s], h);
			else j.set(s, hk[s], convert(s, hk[s]));
		}
		// (array proofs: the locals the loop reads as arrays and never assigns,
		// tested once here where nothing in the loop can change them)
		if (!kill && !fn.noProof.exists(h)) for (a in j.arrLoops) if (a.head == h) for (l in a.inv) {
			if (l >= n || hk[l] != K.WORD || !np[l] || j.facts.get(j.val[l]) == Obj.arrayRoot.word()) continue;
			if (j.unproved(a, l)) {
				// (--dbl-arrays: one only met as a double array, proved one here
				// alike, nothing in the loop changing it; not one met new)
				var c = fn.sites.get(-1 - (h * 1024 + 512 + (l & 511)));
				if (c != null && j.cellBits(c) & 4 != 0 || !dblOnly(a.sites.get(l)) || j.facts.get(j.val[l]) == Obj.arrayDblRoot.word()) continue;
				snap();
				var t = exitTail(h, -1, 0, -1, false, 3);
				var n0 = t.block.preds.length;
				j.shapeTest(j.val[l], Obj.arrayDblRoot.word(), t.block);
				tailEdges(t, n0);
				continue;
			}
			snap();
			var t = exitTail(h, -1, 0, -1, false, 3);
			if (!j.dblLearns()) {
				var n0 = t.block.preds.length;
				j.shapeTest(j.val[l], Obj.arrayRoot.word(), t.block);
				tailEdges(t, n0);
				continue;
			}
			// (--dbl-arrays, as the walker's: a double array told to the loop's
			// element ops' cells, by one exit; a new empty array by its own; the
			// loop's proof kept for the others)
			var v = j.val[l], fail = j.block(true), ok:MBlock;
			j.shapeTest(v, Obj.arrayRoot.word(), fail);
			ok = j.cur;
			j.cur = fail;
			var ss = a.sites.get(l);
			if (ss != null && ss.length > 0) {
				var obj = j.block(true), isD = j.block(true), notD = j.block(true);
				j.ifObject(v, obj, notD);
				j.cur = obj;
				j.br(j.cmp(CEq, j.load(v, 0, Opt.MField), j.i64(Obj.arrayDblRoot.word())), isD, notD);
				j.cur = isD;
				var cells = [for (p in ss) for (k in [1018, 1019]) j.cellAt(p, k)];
				for (c in cells.slice(1)) {
					var r = j.rtRoot(c);
					j.store(r, 0, j.op2(Or, I64, j.load(r, 0, Opt.MCallOnly), j.i64(INT_TAG | 2)), Opt.MOther);
				}
				exitNow2(exitTail(h, cells[0], 2, -1));
				j.cur = notD;
			}
			var obj = j.block(true), isN = j.block(true), notN = j.block(true);
			j.ifObject(v, obj, notN);
			j.cur = obj;
			j.br(j.cmp(CEq, j.load(v, 0, Opt.MField), j.i64(Obj.arrayNewRoot.word())), isN, notN);
			j.cur = isN;
			exitNow2(exitTail(h, j.cellAt(h, 512 + (l & 511)), 4, -1));
			j.cur = notN;
			exitNow2(t);
			j.cur = ok;
		}
		var hb = j.block();
		j.jmp(hb);
		hdrBlock.set(h, hb);
		j.cur = hb;
		rcache = new Map();
		fcache = new Map();
		var hv = [], hp = [];
		var facts = new Map<Int, I64>(), lts = new Map<Int, Bool>();
		for (s in 0...n) {
			if (hk[s] == K.DEAD) {
				hv.push(-1);
				hp.push(-1);
				continue;
			}
			if (np[s]) {
				hv.push(j.val[s]);
				hp.push(-1);
				var f = j.facts.get(j.val[s]);
				if (f != null && !kill) facts.set(j.val[s], f);
				if (lt.exists(j.val[s])) lts.set(j.val[s], true);
			} else {
				var p = j.phi(K.ty(hk[s]), [j.val[s]]);
				hv.push(p);
				hp.push(p);
				j.set(s, hk[s], p);
			}
		}
		j.facts = facts;
		lt = lts;
		hdrKinds.set(h, hk);
		hdrVals.set(h, hv);
		hdrPhis.set(h, hp);
	}


	// ---- exits
	// the op's state on entry, where its exits leave from
	function snap() {
		snapKinds = j.kind.copy();
		snapVals = j.val.copy();
		snapSp = j.sp;
	}

	// the exit tail for the op's state at pc `at` (the snapshot's), and the
	// exit recording (cell, bit, slot) that a guard about to branch to it takes.
	// Two levels: the stack's slots stored by a tail per state, then on to the
	// locals' tail, shared by every exit (at any pc) whose live locals hold the
	// same values; it calls jit2_exit with the exit its arrival took
	function exitTail(at:Int, cell:Int, bit:Int, slot:Int, generic = false, learned = 0):Tail {
		var n = nloc + snapSp;
		var lkey = new StringBuf(), sks = [];
		var ks = [];
		for (s in 0...n) {
			var live = liveAt(at, s) && snapKinds[s] != K.DEAD;
			if (liveAt(at, s) && snapKinds[s] == K.DEAD) bail("an exit with a live slot without a value");
			if (snapKinds[s] >= K.MARK) bail("marks");
			ks.push(live ? K.WORD : K.DEAD);
			// (the locals' tail by kinds alone: values that differ meet in phis)
			var vk = snapKinds[s] == K.REF ? K.WORD : snapKinds[s];
			if (s < nloc) lkey.add(live ? "," + vk : ",-") else sks.push(live ? "" + vk : "-");
		}
		var lk = "L" + lkey.toString();
		var l = tails.get(lk);
		if (l == null) {
			l = newTail(0, nloc, ks);
			tails.set(lk, l);
		}
		// (the stack's tails, one per live slot: by the locals' kinds and the
		// stack's up to that slot, which it stores, the values met in phis as
		// the locals'; each on to the one below, the last to the locals')
		var next = l;
		for (d in 0...snapSp) {
			if (ks[nloc + d] == K.DEAD) continue;
			var sk0 = "S" + lk + "|" + sks.slice(0, d + 1).join(",");
			var st = tails.get(sk0);
			if (st == null) {
				st = newTail(nloc + d, nloc + d + 1, ks);
				st.next = next;
				st.predLocals = [];
				tails.set(sk0, st);
			}
			next = st;
		}
		// (the exit's own tail: its index; then the stack's, then the locals')
		var ek = at + ":" + cell + ":" + bit + ":" + slot + ":" + generic + ":" + learned + ":" + ks.join("");
		var lv = new StringBuf();
		for (s in 0...n) lv.add(ks[s] == K.DEAD ? ",-" : "," + snapVals[s]);
		var sk = "E" + lk + lv.toString() + "|" + ek;
		var t = tails.get(sk);
		if (t == null) {
			t = newTail(n, n, ks);
			t.next = next;
			tails.set(sk, t);
			var id = -1;
			if (!dry) {
				var e = new Exit(fn.id, at, ks, generic);
				e.learned = learned;
				e.gen = fn.gen;
				if (cell >= 0) {
					e.cell = cell;
					e.bit = bit;
					e.known = Mem.getI64(rootAddr(cell), 0);
					if (slot >= 0 && slot < ks.length && ks[slot] == K.WORD) e.slot = slot;
					if (bit == 0 && e.slot < 0) e.cell = -1;
				}
				id = Exit.all.length;
				Exit.all.push(e);
			}
			t.cur = id;
		}
		return t;
	}

	function newTail(from:Int, to:Int, ks:Array<Int>):Tail {
		var t:Tail = {block: j.block(true), from: from, to: to, kinds: ks.copy(), vals: [for (s in 0...to) ks[s] == K.DEAD ? -1 : snapVals[s]],
			vkinds: [for (s in 0...to) snapKinds[s]], idOf: new Map(), predId: [], predVal: [], next: null};
		tailList.push(t);
		return t;
	}

	// (a branch to a tail made since it had n0 preds: those edges take its current exit)
	function tailEdges(t:Tail, n0:Int) {
		for (i in n0...t.block.preds.length) {
			t.predId.push(t.cur);
			t.predVal.push(-1);
		}
	}

	// to `ok` where c, else to the tail's current exit
	function guard(c:Int, ok:MBlock, t:Tail, at:Int) {
		var n0 = t.block.preds.length;
		j.br(c, ok, t.block);
		tailEdges(t, n0);
	}

	// (element ops at these pcs that met double arrays and no other)
	function dblOnly(pcs:Null<Array<Int>>):Bool {
		if (pcs == null || pcs.length == 0) return false;
		var any = false;
		for (p in pcs) for (k in [1018, 1019]) {
			var at = fn.sites.get(-1 - (p * 1024 + k));
			if (at == null) continue;
			var b = j.cellBits(at);
			if (b & 1 != 0) return false;
			if (b & 2 != 0) any = true;
		}
		return any;
	}

	// (a jump to tail t: ends the block)
	function exitNow2(t:Tail) {
		var n0 = t.block.preds.length;
		j.jmp(t.block);
		tailEdges(t, n0);
	}

	// (an OSR compile's op past the loop it is entered in: its site empty
	// because the run has not got there yet, not because it is cold)
	function notYetRun():Bool {
		var osr = j.osr;
		if (osr == null) return false;
		var end = loopEnd.get(osr.pc);
		return end != null && pc > end;
	}

	// an exit taken here, always: ends the block
	function exitNow(cell:Int, bit:Int, slot:Int, generic = false) {
		var t = exitTail(pc, cell, bit, slot, generic);
		var n0 = t.block.preds.length;
		j.jmp(t.block);
		tailEdges(t, n0);
	}

	// the tails' code, the stacks' first (they feed the locals')
	function fillTails() {
		// (exits' own tails, then the stacks', which their arrivals feed)
		for (t in tailList) if (t.next != null && t.predLocals == null) fillTail(t);
		var sts = [for (t in tailList) if (t.next != null && t.predLocals != null) t];
		sts.sort((a, b) -> b.to - a.to);
		for (t in sts) fillTail(t);
		// (the locals every locals' tail stores with the same kind: stored once,
		// in one last tail that exits, the values met in phis there)
		// (a local dead in some of them: stored there too, a constant of its
		// kind, where that saves more than it costs; the slot's word is not
		// read where it is dead)
		var ls = [for (t in tailList) if (t.next == null && t.block.preds.length > 0) t];
		// (a tail whose kind for a local differs from the kind most tails
		// have, there being 3 or more of those, exits on its own: the entry's
		// tail, its arguments still words, would keep them from the rest)
		inline function vk(t:Tail, s:Int) return t.vkinds[s] == K.REF ? K.WORD : t.vkinds[s];
		var solo = [];
		if (ls.length >= 4) {
			var mk = [for (s in 0...nloc) K.DEAD];
			for (s in 0...nloc) {
				var counts = new Map<Int, Int>(), best = 0;
				for (t in ls) if (t.kinds[s] != K.DEAD) {
					var c = (counts.exists(vk(t, s)) ? counts.get(vk(t, s)) : 0) + 1;
					counts.set(vk(t, s), c);
					if (c > best) { best = c; mk[s] = vk(t, s); }
				}
				if (best < 3) mk[s] = K.DEAD;
			}
			for (t in ls) {
				var off = false;
				for (s in 0...nloc) if (mk[s] != K.DEAD && t.kinds[s] != K.DEAD && vk(t, s) != mk[s]) off = true;
				if (off) solo.push(t);
			}
			if (solo.length * 4 > ls.length) solo = [];
			for (t in solo) ls.remove(t);
		}
		var common = [for (s in 0...nloc) false], ck = [for (s in 0...nloc) K.DEAD];
		if (ls.length >= 2) for (s in 0...nloc) {
			var k = K.DEAD, live = 0, ok = true;
			for (t in ls) if (t.kinds[s] != K.DEAD) {
				var tk = vk(t, s);
				if (k != K.DEAD && tk != k) ok = false;
				k = tk;
				live++;
			}
			var cost = k == K.NUM ? 6 : k == K.INT ? 3 : k == K.BOOL ? 4 : 1;
			if (ok && live >= 2 && live * cost > (ls.length - live) + cost) {
				common[s] = true;
				ck[s] = k;
			}
		}
		var last:Tail = null;
		if (ls.length >= 2) {
			last = newTail(0, nloc, [for (s in 0...nloc) common[s] ? K.WORD : K.DEAD]);
			last.vkinds = ck;
			last.predLocals = [];
		}
		for (t in solo) fillTail(t);
		for (t in ls) fillTail(t, last == null ? null : common, last);
		if (last != null) fillTail(last);
	}

	// a tail's code: its slots boxed home, then on to the locals' tail, or
	// jit2_exit with the exit taken
	function fillTail(t:Tail, ?common:Array<Bool>, ?last:Tail) {
		var b = t.block;
		if (b.preds.length != t.predId.length) bail("tail preds");
		if (b.preds.length == 0) return;
		j.cur = b;
		var id:Int;
		var merged = t.predLocals != null;
		if (!merged) id = j.i32(t.cur);
		else {
			var uniform = true;
			for (i in 0...t.predVal.length) {
				var a = j.mf.vals[t.predVal[i]], a0 = j.mf.vals[t.predVal[0]];
				if (a.op != Const || a0.op != Const || a.imm != a0.imm) uniform = false;
			}
			id = uniform ? j.i32(j.mf.vals[t.predVal[0]].imm) : j.phi(I32, t.predVal);
		}
		var vals = t.vals;
		if (merged) {
			// (each slot: the value every exit brings, else their phi)
			vals = vals.copy();
			while (vals.length < t.predLocals[0].length) vals.push(-1);
			for (s in 0...t.predLocals[0].length) {
				if (t.kinds[s] == K.DEAD) continue;
				var v0 = t.predLocals[0][s], same = true;
				for (pl in t.predLocals) if (pl[s] != v0) same = false;
				vals[s] = same ? v0 : j.phi(K.ty(t.vkinds[s]), [for (pl in t.predLocals) pl[s]]);
			}
		}
		tconst = new Map();
		var boxed = new Map<Int, Int>();
		for (s in t.from...t.to) {
			if (t.kinds[s] == K.DEAD || common != null && common[s]) continue;
			var k = t.vkinds[s], v = vals[s];
			var w = k == K.WORD || k == K.REF ? v : boxed.get(v);
			if (w == null) boxed.set(v, w = tbox(k, v));
			j.store(j.fp, (2 + s) * 8, w, Opt.MFrame);
		}
		if (t.next != null) {
			j.jmp(t.next.block);
			t.next.predId.push(-1);
			t.next.predVal.push(id);
			if (t.next.predLocals == null) t.next.predLocals = [];
			t.next.predLocals.push([for (s in 0...t.next.to) vals[s]]);
			return;
		}
		if (!dry) exits++;
		if (last != null) {
			var pv = vals.copy();
			for (s in 0...nloc) if (common[s] && t.kinds[s] == K.DEAD)
				pv[s] = switch last.vkinds[s] {
					case K.INT | K.BOOL: j.i32(0);
					case K.NUM: j.f64(0);
					case _: j.i64(UNDEF);
				};
			j.jmp(last.block);
			last.predId.push(-1);
			last.predVal.push(id);
			last.predLocals.push(pv);
			return;
		}
		j.store(j.rtVar("sp"), 0, j.op2(Add, I64, j.fp, j.i64(j.frameWords * 8)), Opt.MOther);
		var fa = j.rtHelper("jit2_exit");
		var r = j.ins(Call, I64);
		r.a = fa;
		r.args = Vector.fromArrayCopy([j.fp, id]);
		r.argTys = Vector.fromArrayCopy([MTy.I64, MTy.I32]);
		j.ret(r.id);
	}

	// (Jit.box's words, NaN made the canonical NaN as there, with the tail
	// block's constants made once: a tail boxes many values)
	var tconst:Map<String, Int> = new Map();

	function tk(c:I64):Int {
		var key = haxe.Int64.toStr(c);
		var v = tconst.get(key);
		if (v == null) tconst.set(key, v = j.i64(c));
		return v;
	}

	function tbox(k:Int, v:Int):Int {
		return switch k {
			case K.INT: j.op2(Or, I64, j.op1(ZExt, I64, v), tk(INT_TAG));
			case K.NUM: j.select(I64, j.cmp(FNe, v, v), tk(NAN_WORD), j.op2(Add, I64, j.op1(FToBits, I64, v), tk(DBL_OFF)));
			case K.BOOL: j.select(I64, v, tk(TRUE), tk(FALSE));
			case _: j.box(k, v);
		}
	}

	// (pass 2: a constant made again, the first one used instead, and the
	// values numbered again without the copies)
	// (constants made once for the function, in its entry block: isel folds
	// them into their uses as before, code and Ir unchanged; JIT2_GRAPH_BCONST
	// keeps them per block)
	static var gconst = Sys.getEnv("JIT2_GRAPH_BCONST") == null;

	function shareConsts(mf:MFunc) {
		var n = mf.vals.length, rep = [for (i in 0...n) i], any = false;
		var gseen = new Map<String, Int>(), hoisted = [];
		for (b in mf.blocks) {
			var seen = gconst ? gseen : new Map<String, Int>(), keep = [];
			for (i in b.ins) {
				var key = i.op == Const ? (i.ty == I32 ? "i" : "l") + i.imm + ":" + i.imm2
					: i.op == ConstF ? "f" + haxe.Int64.toStr(haxe.io.FPHelper.doubleToI64(i.f)) : null;
				if (key != null) {
					var f = seen.get(key);
					if (f != null) {
						rep[i.id] = f;
						any = true;
						continue;
					}
					seen.set(key, i.id);
					if (gconst && b != mf.entry) {
						hoisted.push(i);
						any = true;
						continue;
					}
				}
				keep.push(i);
			}
			if (keep.length != b.ins.length) b.ins = keep;
		}
		if (hoisted.length > 0) {
			// (after the entry block's parameters)
			var e = mf.entry.ins, at = 0;
			while (at < e.length && e[at].op == Param) at++;
			for (i in hoisted) i.block = mf.entry;
			mf.entry.ins = e.slice(0, at).concat(hoisted).concat(e.slice(at));
		}
		if (!any) return;
		var ids = [for (_ in 0...n) -1], next = 0;
		for (b in mf.blocks) for (i in b.ins) ids[i.id] = 0;
		var vals = [];
		for (old in 0...n) if (ids[old] == 0) {
			ids[old] = next++;
			vals.push(mf.vals[old]);
		}
		inline function operand(v:Int):Int {
			var k = ids[rep[v]];
			if (k < 0) throw "graph2: a live instruction uses a removed value";
			return k;
		}
		for (i in vals) {
			i.id = ids[i.id];
			if (i.a >= 0) i.a = operand(i.a);
			if (i.b >= 0) i.b = operand(i.b);
			if (i.c >= 0) i.c = operand(i.c);
			var args = i.args;
			if (args.length > 0) {
				i.args = new Vector<Int>(args.length);
				for (k in 0...args.length) i.args[k] = operand(args[k]);
			}
		}
		mf.vals.resize(0);
		for (v in vals) mf.vals.push(v);
	}

	// (pass 2's last step: a block that only jumps on, reached from one block,
	// skipped: its pred goes straight to its target, in its place among the
	// target's preds, so that phis keep their order)
	function thread(mf:MFunc) {
		var dead = new Map<Int, Bool>();
		for (b in mf.blocks) {
			if (b == mf.entry || b.ins.length != 1 || b.ins[0].op != Jmp || b.preds.length != 1) continue;
			var p = b.preds[0], x = b.ins[0].targets[0];
			if (x == b || p == b || x.preds.indexOf(p) >= 0) continue;
			var term = p.term();
			if (term == null) continue;
			var ts = term.targets.copy();
			for (i in 0...ts.length) if (ts[i] == b) ts[i] = x;
			term.targets = ts;
			p.succs[p.succs.indexOf(b)] = x;
			x.preds[x.preds.indexOf(b)] = p;
			b.preds = [];
			b.succs = [];
			dead.set(b.id, true);
		}
		if (dead.keys().hasNext()) {
			mf.blocks = [for (b in mf.blocks) if (!dead.exists(b.id)) b];
			for (i in 0...mf.blocks.length) mf.blocks[i].id = i;
			mf.edited();
		}
	}

	// ---- kills: a call or a transition in a loop
	function killed() {
		for (h in loopsAt(pc)) killsSeen.set(h, true);
	}

	// (a call that changes no shape and moves nothing, on a path that rejoins:
	// the facts kept)
	function pure<T>(f:Void->T):T {
		var fs = j.facts.copy();
		var r = f();
		j.facts = fs;
		return r;
	}

	// ---- refining: a WORD slot made the kind its outcome cell saw (a check, an
	// exit otherwise); false where the code ends here (never reached: an exit)
	function refine(s:Int):Bool {
		var cell = j.outcomeCell(s);
		var k = j.kind[s];
		if (k != K.WORD) return true;
		// (no speculation here: left a word, for the runtime's operators)
		if (fn.noSpec.exists(pc)) return true;
		// (a constant null, undefined or boolean: nothing to test, and left a
		// word, which === compares as one)
		if (immediate(s)) return true;
		// (a word this block already proved a number or an object: that)
		var c = rcache.get(j.val[s]);
		if (c != null) {
			j.set(s, c.k, c.v);
			return true;
		}
		var m = (Mem.getI64(rootAddr(cell), 0) & (7 : I64)).toInt();
		if (m == 0) {
			exitNow(cell, 0, s);
			return false;
		}
		var w = j.val[s], ok = j.block();
		var t = exitTail(pc, cell, 0, s);
		if (m == 4) {
			guard(j.cmp(CULt, w, j.i64(DBL_OFF)), ok, t, pc);
			j.cur = ok;
			j.set(s, K.REF, w);
			rcache.set(w, {k: K.REF, v: w});
			return true;
		}
		// (numbers and others: left a word, for the runtime's operators)
		if ((m & 4) != 0) return true;
		if (m == 2) {
			// (only doubles seen: the double encoding alone, [DBL_OFF, INT_TAG),
			// decoded by the subtraction the test made; an int is an exit, which
			// records it)
			var d = j.op2(Sub, I64, w, j.i64(DBL_OFF));
			guard(j.cmp(CULt, d, j.i64(INT_TAG - DBL_OFF)), ok, t, pc);
			j.cur = ok;
			j.set(s, K.NUM, j.op1(BitsToF, F64, d));
			rcache.set(w, {k: K.NUM, v: j.val[s]});
			return true;
		}
		guard(j.cmp(CUGe, w, j.i64(m == 1 ? INT_TAG : DBL_OFF)), ok, t, pc);
		j.cur = ok;
		if (m == 1) j.set(s, K.INT, j.op1(Trunc, I32, w));
		else j.set(s, K.NUM, decode(w));
		rcache.set(w, {k: j.kind[s], v: j.val[s]});
		return true;
	}

	// a op b of slots a, b, not both numbers, by the runtime (the operators of
	// ECMAScript 13.15.3 and 7.2.13-15, as the walker's), both popped
	function generic(op:Int, a:Int, b:Int):Bool {
		var wa = j.word(a), wb = j.word(b);
		if (op == Jit.SEQ || op == Jit.SNE) {
			var c = immediate(a) || immediate(b) ? j.cmp(CEq, wa, wb) : pure(() -> j.helper("jit2_strict_eq", [wa, wb], [I64, I64], I32, false));
			j.sp -= 2;
			j.push(K.BOOL, op == Jit.SEQ ? c : j.op2(Xor, I32, c, j.i32(1)));
			return true;
		}
		// (it may run user code: valueOf, toString)
		var r = j.helper("jit2_binary", [j.i32(op), wa, wb], [I32, I64, I64], I64, true, 2);
		killed();
		j.sp -= 2;
		j.check(r);
		if (op >= Jit.LT && op <= Jit.GE || op == Jit.EQ || op == Jit.NE) j.push(K.BOOL, j.cmp(CEq, r, j.i64(TRUE)));
		else j.push(K.WORD, r);
		return true;
	}

	// (a slot known a boolean, null or undefined)
	function immediate(s:Int):Bool {
		if (j.kind[s] == K.BOOL) return true;
		if (j.kind[s] != K.WORD) return false;
		var i = j.mf.vals[j.val[s]];
		return i.op == Const && i.imm2 == 0 && (i.imm == NULL || i.imm == UNDEF || i.imm == TRUE || i.imm == FALSE);
	}

	inline function isNum(k:Int):Bool return k == K.INT || k == K.NUM;

	function nums(a:Int, b:Int):Bool {
		if (!refine(a)) return false;
		if (!refine(b)) return false;
		return true;
	}

	// (an op's pseudo-slot cell: set once the case it guards against happened)
	function seen(slot:Int):{cell:Int, set:Bool} {
		var c = j.outcomeCell(slot);
		return {cell: c, set: Mem.getI64(rootAddr(c), 0) != (HOLE : I64)};
	}

	// a op b of slots a, b (numbers), both popped, the result pushed; false: ended
	function binary(op:Int, a:Int, b:Int):Bool {
		var ka = j.kind[a], kb = j.kind[b], va = j.val[a], vb = j.val[b];
		if (!isNum(ka) || !isNum(kb)) {
			if ((op == Jit.SEQ || op == Jit.SNE || op == Jit.EQ || op == Jit.NE) && ka == K.BOOL && kb == K.BOOL) {
				j.sp -= 2;
				j.push(K.BOOL, j.cmp(op == Jit.SEQ || op == Jit.EQ ? CEq : CNe, va, vb));
				return true;
			}
			return generic(op, a, b);
		}
		// (== of two numbers is ===)
		if (op == Jit.EQ) op = Jit.SEQ;
		if (op == Jit.NE) op = Jit.SNE;
		j.sp -= 2;
		inline function fa():Int return j.toF(ka, va);
		inline function fb():Int return j.toF(kb, vb);
		if (ka == K.INT && kb == K.INT && op <= Jit.MUL) {
			var o = seen(1023);
			if (o.set) {
				j.push(K.NUM, j.fop(op, fa(), fb()));
				return true;
			}
			var cb = j.constOf(vb), t:Int, ok:Int;
			if (op == Jit.MUL) {
				var w = j.op2(Mul, I64, j.op1(SExt, I64, va), j.op1(SExt, I64, vb));
				t = j.op1(Trunc, I32, w);
				ok = j.cmp(CEq, j.op1(SExt, I64, t), w);
				if (cb == null || cb <= 0) ok = j.op2(And, I32, ok, j.op2(Or, I32, j.cmp(CNe, t, j.i32(0)), j.cmp(CGe, j.op2(Or, I32, va, vb), j.i32(0))));
			} else {
				t = j.op2(op == Jit.ADD ? Add : Sub, I32, va, vb);
				if (j.truncated(pc + 1 + B.SIZE[code[pc]])) {
					j.push(K.INT, t);
					return true;
				}
				if (op == Jit.ADD && cb != null && cb > 0 && cb <= 1 && lt.exists(va)) {
					// (below 2^31 - 1 plus at most 1)
					j.push(K.INT, t);
					return true;
				}
				if (cb != null && cb != 0x80000000) {
					var c = op == Jit.ADD ? cb : -cb;
					ok = c > 0 ? j.cmp(CLe, va, j.i32(0x7FFFFFFF - c)) : j.cmp(CGe, va, j.i32(0x80000000 - c));
				} else {
					var x = op == Jit.ADD ? j.op2(And, I32, j.op2(Xor, I32, va, t), j.op2(Xor, I32, vb, t)) : j.op2(And, I32, j.op2(Xor, I32, va, vb), j.op2(Xor, I32, va, t));
					ok = j.cmp(CGe, x, j.i32(0));
				}
			}
			var okB = j.block();
			guard(ok, okB, exitTail(pc, o.cell, 1, -1), pc);
			j.cur = okB;
			j.push(K.INT, t);
			return true;
		}
		if (op <= Jit.DIV) {
			j.push(K.NUM, j.fop(op, fa(), fb()));
			return true;
		}
		if (op == Jit.MOD) {
			if (ka == K.INT && kb == K.INT) {
				var o = seen(1019);
				if (!o.set) {
					var cb = j.constOf(vb);
					var ok = cb != null && cb > 0 ? j.cmp(CGe, va, j.i32(0)) : j.op2(And, I32, j.cmp(CGe, va, j.i32(0)), j.cmp(CGt, vb, j.i32(0)));
					var okB = j.block();
					guard(ok, okB, exitTail(pc, o.cell, 1, -1), pc);
					j.cur = okB;
					j.push(K.INT, cb != null && cb > 0 && cb & (cb - 1) == 0 ? j.op2(And, I32, va, j.i32(cb - 1)) : j.op2(Rem, I32, va, vb));
					return true;
				}
			}
			j.push(K.NUM, pure(() -> j.fmod(fa(), fb())));
			return true;
		}
		if (op <= Jit.SHR) {
			var ia = ka == K.INT ? va : pure(() -> j.int32(fa())), ib = kb == K.INT ? vb : pure(() -> j.int32(fb()));
			switch op {
				case Jit.AND: j.push(K.INT, j.op2(And, I32, ia, ib));
				case Jit.OR: j.push(K.INT, j.op2(Or, I32, ia, ib));
				case Jit.XOR: j.push(K.INT, j.op2(Xor, I32, ia, ib));
				case Jit.SHL: j.push(K.INT, j.op2(Shl, I32, ia, ib));
				case Jit.SAR: j.push(K.INT, j.op2(Sar, I32, ia, ib));
				case _:
					var r = j.op2(Shr, I32, ia, ib);
					var cs = j.constOf(ib);
					if (cs != null && cs & 31 != 0) j.push(K.INT, r);
					else {
						var o = seen(1019);
						if (o.set) j.push(K.NUM, j.op1(I2F, F64, j.op1(ZExt, I64, r)));
						else {
							var okB = j.block();
							guard(j.cmp(CGe, r, j.i32(0)), okB, exitTail(pc, o.cell, 1, -1), pc);
							j.cur = okB;
							j.push(K.INT, r);
						}
					}
			}
			return true;
		}
		if (ka == K.INT && kb == K.INT) j.push(K.BOOL, j.cmp(Jit.icond(op), va, vb));
		else j.push(K.BOOL, j.cmp(Jit.fcond(op), fa(), fb()));
		return true;
	}

	// a two-way branch on c (an I32) to target where it is jumpIf, else to next;
	// lo: the value known below 2^31 - 1 where c holds (-1 none). Ends the block
	function branch(c:Int, jumpIf:Bool, target:Int, next:Int, lo = -1) {
		var st = save();
		var t = j.block(), f = j.block();
		j.br(c, t, f);
		j.cur = t;
		if (lo >= 0) lt.set(lo, true);
		goto(jumpIf ? target : next);
		restore(st);
		j.cur = f;
		goto(jumpIf ? next : target);
	}

	// a comparison of slots a and b then a branch; pop: the operands on the stack
	function compare(kindOp:Int, a:Int, b:Int, pop:Int, jumpIf:Bool, target:Int, next:Int) {
		var o = [Jit.LT, Jit.LE, Jit.GT, Jit.GE, Jit.SEQ, Jit.SNE][kindOp];
		var lo = -1;
		if (j.kind[a] == K.INT && j.kind[b] == K.INT) {
			var cb = j.constOf(j.val[b]);
			if (o == Jit.LT || (o == Jit.LE && cb != null && cb < 0x7FFFFFFF)) lo = j.val[a];
			else if (o == Jit.GT) lo = j.val[b];
		}
		// (binary pops two: the operands put on top where locals)
		var ka = j.kind[a], va = j.val[a], kb = j.kind[b], vb = j.val[b];
		j.sp -= pop;
		j.push(ka, va);
		j.push(kb, vb);
		if (!binary(o, j.top(1), j.top())) return;
		var c = truth(j.top());
		j.sp--;
		branch(c, jumpIf, target, next, lo);
	}

	function truth(s:Int):Int {
		var v = j.val[s];
		return switch j.kind[s] {
			case K.BOOL: v;
			case K.INT: j.cmp(CNe, v, j.i32(0));
			case K.NUM: j.op2(And, I32, j.cmp(FNe, v, j.f64(0)), j.cmp(FEq, v, v));
			case _: pure(() -> j.helper("jit2_truthy", [v], [I64], I32, false));
		}
	}

	// ---- one op; false where the block ended
	function step():Bool {
		var op = code[pc], next = pc + 1 + B.SIZE[op];
		var a = code[pc + 1];
		j.pc = pc;
		j.icOrd = 0;
		snap();
		switch op {
			case B.nop | B.line_num | B.set_name:
			case B.push_num:
				j.num(fn.code.numConsts[a]);
			case B.push_const:
				j.push(K.WORD, j.constWord(a));
			case B.undefined:
				j.push(K.WORD, j.i64(UNDEF));
			case B.null_:
				j.push(K.WORD, j.i64(NULL));
			case B.push_true:
				j.push(K.BOOL, j.i32(1));
			case B.push_false:
				j.push(K.BOOL, j.i32(0));
			case B.drop:
				j.sp--;
			case B.dup:
				j.push(j.kind[j.top()], j.val[j.top()]);
			case B.nip:
				var t = j.top();
				j.set(t - 1, j.kind[t], j.val[t]);
				j.sp--;
			case B.swap:
				var x = j.top(), y = j.top(1), k = j.kind[x], v = j.val[x];
				j.set(x, j.kind[y], j.val[y]);
				j.set(y, k, v);
			case B.get_loc | B.get_loc_check:
				if (op == B.get_loc_check && (j.kind[a] == K.WORD || j.kind[a] == K.REF)) {
					var ok = j.block();
					guard(j.cmp(CNe, j.val[a], j.i64(HOLE)), ok, exitTail(pc, -1, 0, -1), pc);
					j.cur = ok;
				}
				j.push(j.kind[a], j.val[a]);
			case B.put_loc | B.put_loc_check | B.put_loc_check_init:
				if (op == B.put_loc_check && (j.kind[a] == K.WORD || j.kind[a] == K.REF)) {
					var ok = j.block();
					guard(j.cmp(CNe, j.val[a], j.i64(HOLE)), ok, exitTail(pc, -1, 0, -1), pc);
					j.cur = ok;
				}
				var t = j.top();
				j.set(a, j.kind[t], j.val[t]);
				j.sp--;
			case B.set_loc:
				var t = j.top();
				j.set(a, j.kind[t], j.val[t]);
			case B.set_loc_uninitialized:
				j.set(a, K.WORD, j.i64(HOLE));
			case B.inc | B.dec | B.post_inc | B.post_dec:
				// (numbers only: a post form leaves the old value under the new one)
				var t = j.top();
				if (!refine(t)) return false;
				if (!isNum(j.kind[t])) return bail("inc of a non-number");
				if (op == B.post_inc || op == B.post_dec) j.push(j.kind[t], j.val[t]);
				j.num(op == B.inc || op == B.post_inc ? 1 : -1);
				if (!binary(Jit.ADD, j.top(1), j.top())) return false;
			case B.inc_loc | B.dec_loc:
				if (!refine(a)) return false;
				if (!isNum(j.kind[a])) bail("inc of a non-number");
				j.push(j.kind[a], j.val[a]);
				j.num(op == B.inc_loc ? 1 : -1);
				if (!binary(Jit.ADD, j.top(1), j.top())) return false;
				j.putLoc(a);
			case B.add_loc_loc:
				var b = code[pc + 2];
				if (!nums(a, b)) return false;
				j.push(j.kind[a], j.val[a]);
				j.push(j.kind[b], j.val[b]);
				if (!binary(Jit.ADD, j.top(1), j.top())) return false;
				j.putLoc(a);
			case B.get_loc_sub_num | B.get_loc_add_num:
				if (!refine(a)) return false;
				j.push(j.kind[a], j.val[a]);
				j.num(fn.code.numConsts[code[pc + 2]]);
				if (!binary(op == B.get_loc_sub_num ? Jit.SUB : Jit.ADD, j.top(1), j.top())) return false;
			case B.add | B.sub | B.mul | B.div | B.mod | B.and | B.or | B.xor | B.shl | B.sar | B.shr | B.lt | B.lte | B.gt | B.gte
				| B.strict_eq | B.strict_neq | B.eq | B.neq:
				// (== of two numbers or two booleans is ===: IsLooselyEqual step 1;
				// any other pair ends in binary's bail)
				var o = switch op {
					case B.add: Jit.ADD;
					case B.sub: Jit.SUB;
					case B.mul: Jit.MUL;
					case B.div: Jit.DIV;
					case B.mod: Jit.MOD;
					case B.and: Jit.AND;
					case B.or: Jit.OR;
					case B.xor: Jit.XOR;
					case B.shl: Jit.SHL;
					case B.sar: Jit.SAR;
					case B.shr: Jit.SHR;
					case B.lt: Jit.LT;
					case B.lte: Jit.LE;
					case B.gt: Jit.GT;
					case B.gte: Jit.GE;
					case B.strict_eq: Jit.SEQ;
					case B.eq: Jit.EQ;
					case B.neq: Jit.NE;
					case _: Jit.SNE;
				}
				if ((op == B.strict_eq || op == B.strict_neq) && (immediate(j.top()) || immediate(j.top(1)))) {
					// (=== with a boolean, null or undefined: the words the same, as no
					// number's or string's word is one of those: IsStrictlyEqual)
					var c = j.cmp(o == Jit.SEQ ? CEq : CNe, j.word(j.top(1)), j.word(j.top()));
					j.sp -= 2;
					j.push(K.BOOL, c);
					pc = next;
					return true;
				}
				if (!nums(j.top(1), j.top())) return false;
				if (!binary(o, j.top(1), j.top())) return false;
			case B.neg:
				var t = j.top();
				if (!refine(t)) return false;
				if (j.kind[t] == K.INT) {
					var o = seen(1019), v = j.val[t];
					if (o.set) j.set(t, K.NUM, j.op1(FNeg, F64, j.op1(I2F, F64, v)));
					else {
						var okB = j.block();
						guard(j.op2(And, I32, j.cmp(CNe, v, j.i32(0)), j.cmp(CNe, v, j.i32(0x80000000))), okB, exitTail(pc, o.cell, 1, -1), pc);
						j.cur = okB;
						j.set(t, K.INT, j.op2(Sub, I32, j.i32(0), v));
					}
				} else if (j.kind[t] == K.NUM) j.set(t, K.NUM, j.op1(FNeg, F64, j.val[t]));
				else bail("neg of a non-number");
			case B.lnot:
				var t = j.top();
				j.set(t, K.BOOL, j.op2(Xor, I32, truth(t), j.i32(1)));
			case B.if_false | B.if_true:
				var t = j.top();
				var c = truth(t);
				j.sp--;
				branch(c, op == B.if_true, a, next);
				return false;
			case B.goto_:
				goto(a);
				return false;
			case B.cmp_jump:
				if (!nums(j.top(1), j.top())) return false;
				compare(a, j.top(1), j.top(), 2, code[pc + 2] != 0, code[pc + 3], next);
				return false;
			case B.cmp_loc_num_jump:
				if (!refine(a)) return false;
				j.num(fn.code.numConsts[code[pc + 2]]);
				var t = j.top(), kt = j.kind[t], vt = j.val[t];
				j.sp--;
				// (the constant as the right operand, on the stack after the local)
				var ka = j.kind[a], va = j.val[a];
				j.push(ka, va);
				j.push(kt, vt);
				var ct:Null<Int> = kt == K.INT ? j.constOf(vt) : null;
				var lo = ka == K.INT && kt == K.INT && (code[pc + 3] == 0 || code[pc + 3] == 1 && ct != null && ct < 0x7FFFFFFF) ? va : -1;
				if (!binary([Jit.LT, Jit.LE, Jit.GT, Jit.GE, Jit.SEQ, Jit.SNE][code[pc + 3]], j.top(1), j.top())) return false;
				var c = truth(j.top());
				j.sp--;
				branch(c, code[pc + 4] != 0, code[pc + 5], next, lo);
				return false;
			case B.cmp_loc_loc_jump:
				var b = code[pc + 2];
				if (!nums(a, b)) return false;
				compare(code[pc + 3], a, b, 0, code[pc + 4] != 0, code[pc + 5], next);
				return false;
			case B.return_:
				j.ret(j.word(j.top()));
				return false;
			case B.return_undef:
				j.ret(j.i64(UNDEF));
				return false;
			case B.get_var | B.get_var_undef:
				var cell = j.rtRoot(Jit.global(j.key(a)));
				var v = j.load(cell, 0, Opt.MGlobal);
				if (op == B.get_var) {
					var ok = j.block();
					guard(j.cmp(CNe, v, j.i64(HOLE)), ok, exitTail(pc, -1, 0, -1), pc);
					j.cur = ok;
				} else v = j.select(I64, j.cmp(CEq, v, j.i64(HOLE)), j.i64(UNDEF), v);
				j.push(K.WORD, v);
			case B.get_loc_array_el | B.get_array_el:
				var arr = op == B.get_loc_array_el ? a : j.top(1), ix = op == B.get_loc_array_el ? code[pc + 2] : j.top();
				if (!refine(ix)) return false;
				if (!getElem(arr, ix, op == B.get_array_el ? 2 : 0)) return false;
			case B.put_array_el:
				if (!refine(j.top(1))) return false;
				if (!putElem(j.top(2), j.top(1), j.top())) return false;
			case B.get_field | B.get_field2 | B.get_loc_field | B.get_length | B.get_loc_length:
				var ci = op == B.get_loc_field ? code[pc + 2] : a;
				var o = op == B.get_loc_field || op == B.get_loc_length ? a : j.top();
				var name = op == B.get_loc_length || op == B.get_length ? "length" : j.key(ci);
				if (!getField(o, name, op == B.get_field || op == B.get_length)) return false;
			case B.push_this:
				// (the frame's this word, as the walker reads it after a call)
				j.push(K.WORD, j.load(j.fp, 8, Opt.MFrame));
			case B.object:
				j.push(K.REF, j.helper("jit2_new_object", [], [], I64, true));
			case B.array_from:
				// (as the walker: the elements stored home, copied by the runtime)
				var r = j.helper("jit2_array_of", [j.homes(a), j.i32(a)], [I64, I32], I64, true, a);
				r = j.helper("jit2_new_array", [r], [I64], I64, true, a);
				j.sp -= a;
				j.push(K.REF, r);
			case B.typeof_:
				var t = j.top();
				j.set(t, K.WORD, pure(() -> j.helper("jit2_typeof", [j.word(t)], [I64], I64, false)));
			case B.put_field | B.define_field:
				// (define_field: an object literal's, the object left on the stack)
				if (!putField(j.top(1), j.top(), a, op == B.define_field)) return false;
			case B.call | B.call_method:
				if (!call(op, a)) return false;
			case B.call_constructor:
				// (the walker's: this from the site's cache, else the runtime's;
				// the call; an object it returns, else this. A constructor the
				// walker would inline is left to it)
				if (ctorInlinable()) return bail("an inlinable constructor");
				var fnSlot = j.top(a + 1);
				var thisV = j.newThis(j.word(fnSlot), j.word(fnSlot + 1));
				j.callJs(a, fnSlot, thisV, j.word(fnSlot + 1));
				j.ctorResult();
				killed();
			case B.instanceof_ | B.in_:
				// (the walker's: a boolean, or HOLE: an exception)
				var r = j.helper(op == B.in_ ? "jit2_in" : "jit2_instanceof", [j.word(j.top(1)), j.word(j.top())], [I64, I64], I64, true, 2);
				j.check(r);
				killed();
				j.sp -= 2;
				j.push(K.BOOL, j.cmp(CEq, r, j.i64(TRUE)));
			case B.throw_:
				j.throwing("jit2_throw", [j.word(j.top())], [I64]);
				return false;
			// (cells and closures: the walker's code for each)
			case B.new_cell:
				j.set(a, K.REF, j.helper("jit2_cell", [j.word(a)], [I64], I64, true));
			case B.new_cell_uninit:
				j.set(a, K.REF, j.helper("jit2_cell", [j.i64(HOLE)], [I64], I64, true));
			case B.close_loc:
				j.set(a, K.REF, j.helper("jit2_cell", [j.load(j.val[a], 0, Opt.MField)], [I64], I64, true));
			case B.get_cell | B.get_cell_check:
				var v = j.load(j.val[a], 0, Opt.MField);
				if (op == B.get_cell_check) j.holeCheck(v);
				j.push(K.WORD, v);
			case B.put_cell | B.set_cell | B.put_cell_check:
				if (op == B.put_cell_check) j.holeCheck(j.load(j.val[a], 0, Opt.MField));
				j.storeWord(j.val[a], 0, j.top());
				if (op != B.set_cell) j.sp--;
			case B.get_var_ref | B.get_var_ref_check:
				var v = j.load(j.load(j.envOf(), a * 8, Opt.MField), 0, Opt.MField);
				if (op == B.get_var_ref_check) j.holeCheck(v);
				j.push(K.WORD, v);
			case B.put_var_ref | B.set_var_ref | B.put_var_ref_check:
				var cell = j.load(j.envOf(), a * 8, Opt.MField);
				if (op == B.put_var_ref_check) j.holeCheck(j.load(cell, 0, Opt.MField));
				j.storeWord(cell, 0, j.top());
				if (op != B.set_var_ref) j.sp--;
			case B.fclosure:
				var c:Code = fn.code.consts[a];
				var f = Fn.of(c);
				j.push(K.WORD, j.envFor(c));
				j.set(j.top(), K.WORD, j.helper("jit2_new_fn", [j.i32(f.id), j.word(j.top())], [I32, I64], I64, true, 1));
			default:
				return bail("op " + B.NAMES[op]);
		}
		pc = next;
		return true;
	}

	// ---- elements
	// arr[ix] (mode 2: both popped; 0: locals): an array's element in its length,
	// no hole; else an exit, which records it (and the next compile bails)
	function getElem(arrS:Int, ixS:Int, mode:Int):Bool {
		var miss = seen(1021);
		if (miss.set || j.kind[ixS] != K.INT) {
			// (it missed before, or the index is no int: the array's element
			// inline where it can be, else the runtime's read)
			var av = j.word(arrS), iv = j.val[ixS];
			function slowRead():Int {
				var r = j.helper("jit2_get_elem", [av, j.word(ixS)], [I64, I64], I64, true, mode);
				killed();
				j.check(r);
				return r;
			}
			var r = j.kind[ixS] != K.INT || (j.kind[arrS] != K.WORD && j.kind[arrS] != K.REF) ? slowRead() : withSlow(slow -> {
				j.shapeTest(av, Obj.arrayRoot.word(), slow);
				var inLen = j.block(), hit = j.block();
				j.br(j.cmp(CULt, iv, j.load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), inLen, slow);
				j.cur = inLen;
				var base = j.load(av, Obj.W_ELEMS * 8, Opt.MField), ix = j.op1(ZExt, I64, iv);
				var el = j.ins(Load, I64);
				el.a = base;
				el.b = ix;
				el.imm2 = 8;
				el.size = 8;
				el.mem = Opt.MElem;
				j.br(j.cmp(CNe, el.id, j.i64(HOLE)), hit, slow);
				j.cur = hit;
				return el.id;
			}, slowRead);
			j.sp -= mode;
			j.push(K.WORD, r);
			return true;
		}
		if (j.kind[arrS] != K.WORD && j.kind[arrS] != K.REF) return bail("an element of a non-object");
		var av = j.val[arrS], iv = j.val[ixS];
		// (--dbl-arrays, as the walker's: where only double arrays were met, the
		// element a number, any other array an exit that tells the cell so)
		var dc = j.dblCell(1019), dseen = dc >= 0 ? j.cellBits(dc) : 0;
		if (dseen & 2 != 0 && dseen & 1 != 0) return bail("both kinds of array at an element read");
		if (dseen & 2 != 0) {
			var td = exitTail(pc, dc, 1, -1);
			var n0 = td.block.preds.length;
			j.shapeTest(av, Obj.arrayDblRoot.word(), td.block);
			tailEdges(td, n0);
			var inLen = j.block();
			guard(j.cmp(CULt, iv, j.load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), inLen, td, pc);
			j.cur = inLen;
			var f = j.dblLoad(av, iv);
			j.sp -= mode;
			j.push(K.NUM, f);
			return true;
		}
		var t = exitTail(pc, miss.cell, 1, -1);
		dblShapeTest(av, t, dc);
		var inLen = j.block(), hit = j.block();
		guard(j.cmp(CULt, iv, j.load(av, Obj.W_LEN * 8, Opt.MField, I32, 4)), inLen, t, pc);
		j.cur = inLen;
		var base = j.load(av, Obj.W_ELEMS * 8, Opt.MField), ix = j.op1(ZExt, I64, iv);
		var el = j.ins(Load, I64);
		el.a = base;
		el.b = ix;
		el.imm2 = 8;
		el.size = 8;
		el.mem = Opt.MElem;
		guard(j.cmp(CNe, el.id, j.i64(HOLE)), hit, t, pc);
		j.cur = hit;
		j.sp -= mode;
		j.push(K.WORD, el.id);
		return true;
	}

	// a read gone generic, as the walker's genericRead: the receiver's shape
	// word (a string's, String.prototype's sentinel) looked up in the site's
	// entries inline, then by the runtime's probe (which neither allocates
	// nor throws), or in the megamorphic cache; a hit's value loaded at its
	// offset, own or from the holder while the epoch holds; else the
	// runtime's read. The result pushed
	function genericRead(ov:Int, name:String, at:Int, replace:Bool) {
		var kid = Jit.mega ? Obj.megaKey(name) : 0;
		var r = withSlow(slow -> {
			var ref = j.block(), isObj = j.block(), notWords = j.block(), strRecv = j.block(), lookup = j.block();
			var same = j.block(), own = j.block(), proto = j.block(), proto2 = j.block(), hit = j.block();
			j.br(j.cmp(CULt, j.op2(Sub, I64, ov, j.i64(UNDEF + 1)), j.i64(((1 : I64) << 48) - UNDEF - 1)), ref, slow);
			j.cur = ref;
			var ty = j.load(ov, -8, Opt.MConst, I32, 2);
			j.br(j.cmp(CEq, ty, j.i32(Obj.T_WORDS)), isObj, notWords);
			j.cur = notWords;
			j.br(j.cmp(CEq, j.op2(Or, I32, ty, j.i32(1)), j.i32(17)), strRecv, slow);
			j.cur = isObj;
			var sw1 = j.load(ov, 0, Opt.MField);
			j.jmp(lookup);
			j.cur = strRecv;
			var sw2 = j.i64(Obj.strShape.word());
			j.jmp(lookup);
			j.cur = lookup;
			var sw = j.phi(I64, [sw1, sw2]), entries = [];
			var icp = j.rtRoot(at);
			var inl = Jit.probe < Jit.ways ? Jit.probe : Jit.ways;
			if (inl > 0) {
				for (k in 0...inl) {
					entries.push(k == 0 ? icp : j.rtRoot(at + 4 * k));
					var miss = j.block(k == inl - 1);
					j.br(j.cmp(CEq, sw, j.load(entries[k], 0, Opt.MCallOnly)), same, miss);
					j.cur = miss;
				}
				var found = j.block();
				j.store(j.rtVar("sp"), 0, j.op2(Add, I64, j.fp, j.i64(j.frameWords * 8)), Opt.MOther);
				var pe = j.call(j.rtHelper("jit2_ic_probe"), [j.i32(at), sw, j.i32(kid), j.i32(inl)], [I32, I64, I32, I32], I64);
				j.br(j.cmp(CNe, pe, j.i64(0)), found, slow);
				j.cur = found;
				j.jmp(same);
				entries.push(pe);
			} else {
				for (k in 0...Jit.ways) {
					var miss = k == Jit.ways - 1 && kid == 0 ? slow : j.block();
					entries.push(k == 0 ? icp : j.rtRoot(at + 4 * k));
					j.br(j.cmp(CEq, sw, j.load(entries[k], 0, Opt.MCallOnly)), same, miss);
					if (miss != slow) j.cur = miss;
				}
				if (kid != 0) {
					var keyOk = j.block();
					var h = j.op2(Shr, I32, j.op2(Add, I32, j.op2(Mul, I32, j.op1(Trunc, I32, sw), j.i32(0x9E3779B1)), j.i32(kid * 0x85EBCA77)), j.i32(22));
					var me = j.op2(Add, I64, j.rtRoot(Obj.megaRoot), j.op2(Shl, I64, j.op1(ZExt, I64, h), j.i64(5)));
					j.br(j.cmp(CEq, j.load(me, 12, Opt.MCallOnly, I32, 4), j.i32(Obj.KEY_TAG | kid)), keyOk, slow);
					j.cur = keyOk;
					entries.push(me);
					j.br(j.cmp(CEq, sw, j.load(me, 0, Opt.MCallOnly)), same, slow);
				}
			}
			j.cur = same;
			var e = entries.length == 1 ? icp : j.phi(I64, entries);
			var holder = j.load(e, 16, Opt.MCallOnly);
			var off = j.op1(SExt, I64, j.load(e, 8, Opt.MCallOnly, I32, 4));
			j.br(j.cmp(CEq, holder, j.i64(0)), own, proto);
			j.cur = own;
			var v1 = j.fieldLoad(j.op2(Add, I64, ov, off), 0, null);
			j.jmp(hit);
			j.cur = proto;
			var v3 = -1;
			if (Obj.Shape.rawFields) {
				// (RAW_OWN, an own raw field (--raw-fields): its box's double, as a
				// word, NaN canonical; as the walker's generic read)
				var raw = j.block(), proto1 = j.block();
				j.br(j.cmp(CEq, holder, j.i64(Obj.RAW_OWN)), raw, proto1);
				j.cur = raw;
				v3 = j.box(K.NUM, j.load(j.load(j.op2(Add, I64, ov, off), 0, Opt.MField), 0, Opt.MElem, F64));
				j.jmp(hit);
				j.cur = proto1;
			}
			j.br(j.cmp(CEq, j.load(e, 24, Opt.MCallOnly), j.load(j.rtRoot(Obj.epochRoot), 0, Opt.MCallOnly)), proto2, slow);
			j.cur = proto2;
			var v2 = j.fieldLoad(j.op2(Add, I64, holder, off), 0, null);
			j.jmp(hit);
			j.cur = hit;
			return j.phi(I64, v3 < 0 ? [v1, v2] : [v1, v3, v2]);
		}, () -> {
			var r = j.helper("jit2_get_ic", [ov, j.str(name), j.i32(at), j.i32(kid)], [I64, I64, I32, I32], I64, true, replace ? 1 : 0);
			j.check(r);
			return r;
		});
		killed();
		if (replace) j.sp--;
		j.push(K.WORD, r);
	}

	// (av's shape arrayRoot's, else an exit to t; where double arrays are
	// learned (cell dc), a double array's exit tells its cell)
	function dblShapeTest(av:Int, t:Tail, dc:Int) {
		if (dc < 0) {
			var n0 = t.block.preds.length;
			j.shapeTest(av, Obj.arrayRoot.word(), t.block);
			tailEdges(t, n0);
			return;
		}
		var fail = j.block(true);
		j.shapeTest(av, Obj.arrayRoot.word(), fail);
		var ok = j.cur;
		j.cur = fail;
		var obj = j.block(true), isD = j.block(true), notD = j.block(true);
		j.ifObject(av, obj, notD);
		j.cur = obj;
		j.br(j.cmp(CEq, j.load(av, 0, Opt.MField), j.i64(Obj.arrayDblRoot.word())), isD, notD);
		j.cur = isD;
		exitNow2(exitTail(pc, dc, 2, -1));
		j.cur = notD;
		exitNow2(t);
		j.cur = ok;
	}

	// fast's value where it gets one, else (its branches to the cold block it
	// is given) slow's, the runtime's: the two ways met in phis, the slots the
	// call reloaded included; no facts after (the call may run code)
	function withSlow(fast:MBlock->Int, slow:Void->Int):Int {
		var st0 = save(), slowB = j.block(true);
		var rF = fast(slowB);
		var stF = save(), bF = j.cur, homedF = j.homed.copy();
		var done = j.block();
		j.jmp(done);
		j.cur = slowB;
		restore(st0);
		var rS = slow();
		var stS = save(), homedS = j.homed.copy();
		j.jmp(done);
		j.cur = done;
		restore(stF);
		for (s in 0...stF.kind.length) {
			if (stF.val[s] == stS.val[s] || stF.kind[s] == K.DEAD) continue;
			if (stF.kind[s] != stS.kind[s]) bail("kinds that differ after a slow path");
			j.set(s, stF.kind[s], j.phi(K.ty(stF.kind[s]), [stF.val[s], stS.val[s]]));
		}
		// (a slot whose frame word both paths left holding its value, the
		// phi's where they differ: still home, not stored again)
		for (s in 0...j.homed.length) j.homed[s] = homedF[s] && homedS[s];
		j.facts = new Map();
		lt = st0.lt.copy();
		return j.phi(I64, [rF, rS]);
	}

	// arr[ix] = v, the three popped: in an array's length, or at its end where its
	// storage has room; else an exit
	function putElem(arrS:Int, ixS:Int, vS:Int):Bool {
		var miss = seen(1021);
		if (miss.set || j.kind[ixS] != K.INT || (j.kind[arrS] != K.WORD && j.kind[arrS] != K.REF)) {
			// (it missed before, or the index is no int: the runtime's write)
			var r = j.helper("jit2_put_elem", [j.word(arrS), j.word(ixS), j.word(vS)], [I64, I64, I64], I64, true, 3);
			killed();
			j.check(r);
			j.sp -= 3;
			return true;
		}
		if (j.kind[arrS] != K.WORD && j.kind[arrS] != K.REF) return bail("an element of a non-object");
		var av = j.val[arrS], iv = j.val[ixS], numeric = isNum(j.kind[vS]) || j.kind[vS] == K.BOOL;
		var dc = isNum(j.kind[vS]) ? j.dblCell(1018) : -1, dseen = dc >= 0 ? j.cellBits(dc) : 0;
		if (dseen & 2 != 0) {
			// (--dbl-arrays: a number into a double array, as the walker's: in its
			// length or at its end where there is room, NaN normalized; else exit)
			var td = exitTail(pc, dc, 1, -1);
			var n0 = td.block.preds.length;
			j.shapeTest(av, Obj.arrayDblRoot.word(), td.block);
			tailEdges(td, n0);
			var atEnd = j.block(), room = j.block(), grow = j.block(), put = j.block();
			var len = j.load(av, Obj.W_LEN * 8, Opt.MField, I32, 4);
			var elems = j.load(av, Obj.W_ELEMS * 8, Opt.MField);
			j.br(j.cmp(CULt, iv, len), put, atEnd);
			j.cur = atEnd;
			guard(j.cmp(CEq, iv, len), room, td, pc);
			j.cur = room;
			guard(j.cmp(CULt, iv, j.load(elems, -4, Opt.MHdr, I32, 4)), grow, td, pc);
			j.cur = grow;
			j.store(av, Obj.W_LEN * 8, j.op2(Add, I32, len, j.i32(1)), Opt.MField, 4);
			j.jmp(put);
			j.cur = put;
			var v = j.val[vS];
			var bits = j.kind[vS] == K.INT ? j.op1(FToBits, I64, j.op1(I2F, F64, v))
				: j.select(I64, j.cmp(FNe, v, v), j.i64(NAN_WORD - DBL_OFF), j.op1(FToBits, I64, v));
			pure(() -> {
				j.store(j.op2(Add, I64, elems, j.op2(Shl, I64, j.op1(ZExt, I64, iv), j.i64(3))), 0, bits, Opt.MElem);
				0;
			});
			j.sp -= 3;
			return true;
		}
		var vv = j.word(vS);
		var t = exitTail(pc, miss.cell, 1, -1);
		dblShapeTest(av, t, dc);
		var atEnd = j.block(), room = j.block(), grow = j.block(), put = j.block();
		var len = j.load(av, Obj.W_LEN * 8, Opt.MField, I32, 4);
		var elems = j.load(av, Obj.W_ELEMS * 8, Opt.MField);
		j.br(j.cmp(CULt, iv, len), put, atEnd);
		j.cur = atEnd;
		guard(j.cmp(CEq, iv, len), room, t, pc);
		j.cur = room;
		guard(j.cmp(CULt, iv, j.load(elems, -4, Opt.MHdr, I32, 4)), grow, t, pc);
		j.cur = grow;
		j.store(av, Obj.W_LEN * 8, j.op2(Add, I32, len, j.i32(1)), Opt.MField, 4);
		j.jmp(put);
		j.cur = put;
		pure(() -> {
			j.storeRaw(j.op2(Add, I64, elems, j.op2(Shl, I64, j.op1(ZExt, I64, iv), j.i64(3))), 0, vv, numeric);
			0;
		});
		j.sp -= 3;
		return true;
	}

	// ---- fields
	// o.name (o a slot), by its cache: an own property of the one layout it saw,
	// a guard on that layout (a miss: an exit that makes the op generic), or the
	// runtime's read where the op went generic; replace: o popped
	function getField(o:Int, name:String, replace:Bool):Bool {
		if (j.kind[o] != K.WORD && j.kind[o] != K.REF) return bail("a property of a non-object");
		var ov = j.val[o];
		if (name == "length") {
			if (j.facts.get(ov) == Obj.arrayRoot.word()) {
				if (replace) j.sp--;
				j.push(K.INT, j.load(ov, Obj.W_LEN * 8, Opt.MField, I32, 4));
				return true;
			}
			if (j.facts.get(ov) == Obj.strShape.word()) {
				if (replace) j.sp--;
				j.push(K.INT, j.load(ov, 0, Opt.MConst, I32, 4));
				return true;
			}
			if (fn.noSpec.exists(pc)) return bail("a generic length");
			if (fn.unspec.exists(pc)) {
				// (an array's or a string's, inline as the walker's: anything
				// else an exit)
				var t = exitTail(pc, -1, 0, -1, true);
				var n0 = t.block.preds.length;
				var ref = j.block(), words = j.block(), arr = j.block(), notWords = j.block(), isStr = j.block(), done = j.block();
				j.br(j.cmp(CULt, j.op2(Sub, I64, ov, j.i64(UNDEF + 1)), j.i64(((1 : I64) << 48) - UNDEF - 1)), ref, t.block);
				j.cur = ref;
				var ty = j.load(ov, -8, Opt.MConst, I32, 2);
				j.br(j.cmp(CEq, ty, j.i32(Obj.T_WORDS)), words, notWords);
				j.cur = words;
				j.br(j.cmp(CEq, j.op2(And, I32, j.op2(Shr, I32, j.load(ov, 0, Opt.MField, I32, 4), j.i32(24)), j.i32(0xFF)), j.i32(Obj.ARRAY)), arr, t.block);
				j.cur = arr;
				var la = j.load(ov, Obj.W_LEN * 8, Opt.MField, I32, 4);
				j.jmp(done);
				j.cur = notWords;
				// (hxmc's strings: type 16 or 17, the length the first int32)
				j.br(j.cmp(CEq, j.op2(Or, I32, ty, j.i32(1)), j.i32(17)), isStr, t.block);
				tailEdges(t, n0);
				j.cur = isStr;
				var ls = j.load(ov, 0, Opt.MConst, I32, 4);
				j.jmp(done);
				j.cur = done;
				if (replace) j.sp--;
				j.push(K.INT, j.phi(I32, [la, ls]));
				return true;
			}
			var t = exitTail(pc, -1, 0, -1, true);
			var n0 = t.block.preds.length;
			j.shapeTest(ov, Obj.arrayRoot.word(), t.block);
			tailEdges(t, n0);
			if (replace) j.sp--;
			j.push(K.INT, j.load(ov, Obj.W_LEN * 8, Opt.MField, I32, 4));
			return true;
		}
		var at = j.ic(4 * Jit.ways);
		if (fn.unspec.exists(pc)) {
			genericRead(ov, name, at, replace);
			return true;
		}
		var e = Mem.getI64(rootAddr(at), 0);
		if (e == (HOLE : I64)) {
			// (never run in the baseline: an exit, which runs it there; but where
			// the run has not got there yet, the read IC's runtime call, as the
			// walker's generic read: an exit there spends one of the function's
			// compiles on what the next compile learns anyway)
			if (!notYetRun()) {
				exitNow(-1, 0, -1);
				return false;
			}
			var r = j.helper("jit2_ic_read", [ov, j.str(name), j.i32(at), j.i32(Jit.mega ? Obj.megaKey(name) : 0)], [I64, I64, I32, I32], I64, true, replace ? 1 : 0);
			killed();
			j.check(r);
			if (replace) j.sp--;
			j.push(K.WORD, r);
			return true;
		}
		if (Jit.ways >= 2 && Mem.getI64(rootAddr(at + 4), 0) != (HOLE : I64)) {
			// (a way that is a prototype's or a string's: the generic read, its
			// probe of the cache's entries inline, as the walker's)
			for (w in 0...Jit.ways) {
				var ew = Mem.getI64(rootAddr(at + 4 * w), 0);
				if (ew == (HOLE : I64)) break;
				var hw = Mem.getI64(rootAddr(at + 4 * w), 16);
				if (ew == Obj.strShape.word() || !Obj.ownHolder(hw)) {
					genericRead(ov, name, at, replace);
					return true;
				}
			}
			return polyRead(ov, at, replace);
		}
		var holder = Mem.getI64(rootAddr(at), 16);
		var own = Obj.ownHolder(holder);
		if (e == Obj.strShape.word() && own) return bail("a string's property");
		var off = Mem.getI32(rootAddr(at), 8);
		if (!own) {
			// (a prototype's, as the walker: the receiver's shape, the epoch (held
			// until a call), the holder loaded from its cache entry, which
			// collections update)
			var epoch = Mem.getI64(rootAddr(at), 24);
			var t = exitTail(pc, -1, 0, -1, true);
			var n0 = t.block.preds.length;
			if (e != Obj.strShape.word()) j.shapeTest(ov, e, t.block);
			else if (j.facts.get(ov) != e) {
				// (a string's method, String.prototype's: the receiver a string,
				// hxmc's type 16 or 17, as the generic length's test)
				var ref = j.block(), isStr = j.block();
				j.br(j.cmp(CULt, j.op2(Sub, I64, ov, j.i64(UNDEF + 1)), j.i64(((1 : I64) << 48) - UNDEF - 1)), ref, t.block);
				j.cur = ref;
				j.br(j.cmp(CEq, j.op2(Or, I32, j.load(ov, -8, Opt.MConst, I32, 2), j.i32(1)), j.i32(17)), isStr, t.block);
				j.cur = isStr;
				j.facts.set(ov, e);
			}
			if (j.facts.get(Jit.EPOCH) != epoch) {
				var ok = j.block();
				j.br(j.cmp(CEq, j.load(j.rtRoot(Obj.epochRoot), 0, Opt.MCallOnly), j.i64(epoch)), ok, t.block);
				j.cur = ok;
				if (Jit.epochFacts) j.facts.set(Jit.EPOCH, epoch);
			}
			tailEdges(t, n0);
			var pv = j.fieldLoad(j.load(j.rtRoot(at + 2), 0, Opt.MCallOnly), off, null);
			var m = W.of(Mem.getI64(Ptr.ofI64(Mem.getI64(rootAddr(at), 16)), off));
			if (Obj.isFn(m)) j.fnFacts.set(pv, Mem.getI64(m.ptr(), Obj.W_FN * 8));
			if (replace) j.sp--;
			j.push(K.WORD, pv);
			return true;
		}
		// (read before in this block, no store to the field's offset since, no
		// call: that value)
		var fk = ov + ":" + off + ":" + (holder == Obj.OVF_OWN);
		if (!j.facts.exists(FC)) fcache = new Map();
		var c = fcache.get(fk);
		if (c != null) {
			if (replace) j.sp--;
			j.push(c.k, c.v);
			return true;
		}
		var t = exitTail(pc, -1, 0, -1, true);
		var n0 = t.block.preds.length;
		j.layoutTest(ov, e, t.block);
		tailEdges(t, n0);
		var v = holder != Obj.OVF_OWN ? j.fieldLoad(ov, off, e) : j.fieldLoad(j.load(ov, 8, Opt.MField), off, e, true);
		if (replace) j.sp--;
		j.push(j.fieldKind(e, off, holder == Obj.OVF_OWN), v);
		j.facts.set(FC, 1);
		fcache.set(fk, {k: j.fieldKind(e, off, holder == Obj.OVF_OWN), v: v});
		return true;
	}

	// (a read whose cache has 2 to 4 ways, each an own property: a layout test
	// per way in the cache's order, the last one's failure an exit; the ways'
	// values met in a phi, boxed where their kinds differ)
	function polyRead(ov:Int, at:Int, replace:Bool):Bool {
		var ws = [];
		for (w in 0...Jit.ways) {
			var e = Mem.getI64(rootAddr(at + 4 * w), 0);
			if (e == (HOLE : I64)) break;
			var holder = Mem.getI64(rootAddr(at + 4 * w), 16);
			if (e == Obj.strShape.word() || !Obj.ownHolder(holder)) return bail("a polymorphic read of a prototype's or a string's property");
			var off = Mem.getI32(rootAddr(at + 4 * w), 8);
			ws.push({e: e, off: off, holder: holder, k: j.fieldKind(e, off, holder == Obj.OVF_OWN)});
		}
		var k = ws[0].k;
		for (w in ws) if (w.k != k) k = K.WORD;
		var t = exitTail(pc, -1, 0, -1, true);
		// (every way tested, also where the value's layout is known: no
		// unreachable tests)
		j.facts.remove(ov);
		var facts0 = j.facts.copy();
		var done = j.block(), vs = [];
		for (i in 0...ws.length) {
			var w = ws[i], n0 = t.block.preds.length;
			var next = i == ws.length - 1 ? t.block : j.block();
			j.layoutTest(ov, w.e, next);
			if (next == t.block) tailEdges(t, n0);
			var v = w.holder != Obj.OVF_OWN ? j.fieldLoad(ov, w.off, w.e) : j.fieldLoad(j.load(ov, 8, Opt.MField), w.off, w.e, true);
			if (w.k != k) v = j.box(w.k, v);
			vs.push(v);
			j.jmp(done);
			j.facts = facts0.copy();
			if (next != t.block) j.cur = next;
		}
		j.cur = done;
		j.facts = facts0;
		j.facts.remove(ov);
		var r = j.phi(K.ty(k), vs);
		if (replace) j.sp--;
		j.push(k, r);
		return true;
	}

	// o.name = v (slots), both popped
	function putField(oS:Int, vS:Int, ci:Int, define = false):Bool {
		var at = j.ic(4);
		var name = j.key(ci);
		if (j.kind[oS] != K.WORD && j.kind[oS] != K.REF) return bail("a property of a non-object");
		var ov = j.val[oS], vv = j.word(vS), vk = j.kind[vS], vr = j.val[vS];
		if (fn.unspec.exists(pc)) {
			var r = j.helper("jit2_ic_write", [ov, j.str(name), vv, j.i32(at), j.i32(define ? 1 : 0)], [I64, I64, I64, I32, I32], I64, true, define ? 1 : 2);
			killed();
			j.check(r);
			j.sp -= define ? 1 : 2;
			return true;
		}
		var e = Mem.getI64(rootAddr(at), 0);
		if (e == (HOLE : I64)) {
			// (never run in the baseline: an exit; where the run has not got
			// there yet, the write IC's runtime call, as for a read)
			if (!notYetRun()) {
				exitNow(-1, 0, -1);
				return false;
			}
			var r = j.helper("jit2_ic_write", [ov, j.str(name), vv, j.i32(at), j.i32(define ? 1 : 0)], [I64, I64, I64, I32, I32], I64, true, define ? 1 : 2);
			killed();
			j.check(r);
			j.sp -= define ? 1 : 2;
			return true;
		}
		var off = Mem.getI32(rootAddr(at), 8), ns = Mem.getI64(rootAddr(at), 16);
		var ovfOwn = ns == Obj.OVF_OWN;
		// (what was read at this offset, of any object, no longer known)
		var suffix = ":" + off + ":" + ovfOwn;
		for (key in [for (key in fcache.keys()) key]) if (StringTools.endsWith(key, suffix)) fcache.remove(key);
		var t = exitTail(pc, -1, 0, -1, true);
		var n0 = t.block.preds.length;
		if (ns == 0 || ovfOwn) j.layoutTest(ov, e, t.block) else j.shapeTest(ov, e, t.block);
		tailEdges(t, n0);
		if (ovfOwn) {
			n0 = t.block.preds.length;
			var fv = j.fieldValue(vv, vk, vr, e, off, t.block, true);
			tailEdges(t, n0);
			pure(() -> {
				j.fieldStore(j.load(ov, 8, Opt.MField), off, fv, vk, e, true);
				0;
			});
		} else {
			n0 = t.block.preds.length;
			var fv = j.fieldValue(vv, vk, vr, ns != 0 ? ns : e, off, t.block);
			tailEdges(t, n0);
			if (ns != 0 && Jit.rawAdds(ns, off)) {
				// (a transition adding a raw field (--raw-fields): its box made by
				// the runtime, which collects, as the write cache's call above)
				j.helper("jit2_raw_add", [ov, j.i64(ns), j.i32(off), fv], [I64, I64, I32, I64], I64, true, define ? 1 : 2);
				killed();
				j.sp -= define ? 1 : 2;
				return true;
			}
			if (ns != 0) {
				// (a transition: what was known of shapes through other values no longer is)
				j.store(ov, 0, j.i64(ns), Opt.MField);
				killed();
				j.facts.clear();
				j.facts.set(ov, ns);
			}
			pure(() -> {
				j.fieldStore(ov, off, fv, vk, ns != 0 ? ns : e);
				0;
			});
		}
		j.sp -= define ? 1 : 2;
		return true;
	}

	// the callee the site saw inlined where the walker would inline it: its
	// body by a walker of its own (Jit.inlineBody, as Jit.inlineCall), its
	// exits the walker's inlined ones (they run the callee on in its
	// baseline and come back with its result), a guard on the callee's code
	// to the call otherwise; the two met as a slow path's (withSlow). The
	// result pushed; false: not inlined, nothing emitted
	function inlineCall(op:Int, a:Int, fnSlot:Int, thisV:Int, site:Int):Bool {
		if (!Jit.inlining || j.inl != null || !j.inlineRoom()) return false;
		var w = Mem.getI64(rootAddr(site), 0);
		if (Mem.ult(w, INT_TAG)) return false;
		var fi = (w & 0xFFFFFFFF).toInt();
		if (fi < 0 || fi >= Fn.all.length || fi == fn.id) return false;
		var cf = Fn.all[fi], cj = new Jit(cf);
		if (!Jit.inlinable(cf, cj)) return false;
		// (pass 1 sees the call: the kinds after it are the same, a word pushed
		// and the locals' kinds kept, and the body's MIR is not needed there)
		if (dry) {
			j.callJs(a, fnSlot, thisV, -1, site);
			return true;
		}
		var f = j.word(fnSlot);
		var known = j.fnFacts.get(f) == w;
		var consumed = nloc + j.sp - fnSlot;
		var body = (slow:MBlock) -> {
			if (!known) {
				var g1 = j.block(), g2 = j.block(), body = j.block();
				j.br(j.cmp(CULt, j.op2(Sub, I64, f, j.i64(UNDEF + 1)), j.i64(((1 : I64) << 48) - UNDEF - 1)), g1, slow);
				j.cur = g1;
				j.br(j.cmp(CEq, j.load(f, 3, Opt.MField, I32, 1), j.i32(Obj.FUNCTION)), g2, slow);
				j.cur = g2;
				j.br(j.cmp(CEq, j.load(f, Obj.W_FN * 8, Opt.MField), j.i64(w)), body, slow);
				j.cur = body;
			}
			Jit.inlined++;
			j.fnFacts.set(f, w);
			var args = [for (i in 0...a) {k: j.kind[j.top(a - 1 - i)], v: j.val[j.top(a - 1 - i)]}];
			j.spill(consumed);
			var out = j.op2(Add, I64, j.fp, j.i64(j.frameWords * 8));
			j.store(out, 0, f, Opt.MFrame);
			j.store(out, 8, thisV, Opt.MFrame);
			cj.inl = j;
			cj.thisVal = thisV;
			cj.thisFact = j.facts.get(thisV);
			cj.epochIn = j.facts.get(Jit.EPOCH);
			var res = cj.inlineBody(j.mf, j.cur, out, args, false);
			j.afterInline(cj);
			j.stackExtra = Std.int(Math.max(j.stackExtra, cj.frameWords + cj.stackExtra));
			if (res.exc != null) {
				j.cur = res.exc;
				j.raise();
			}
			// (E32-A5: the body's exits, its baseline's result, leave this code
			// too, at the pc after the call, as the walker's: learned 5)
			// (the frame words the spill above stored stay home past the exits'
			// blocks, which restore the state but not where values live)
			var homed = j.homed.copy();
			for (o in res.outs) {
				var st = save();
				j.cur = o.b;
				j.sp -= consumed;
				j.reload(0);
				j.push(K.WORD, o.v);
				if (op == B.call_method) {
					var t = j.top();
					j.sp--;
					j.set(j.top(), j.kind[t], j.val[t]);
				}
				snap();
				exitNow2(exitTail(pc + 1 + B.SIZE[op], -1, 0, -1, false, 5));
				restore(st);
				for (s in 0...homed.length) j.homed[s] = homed[s];
			}
			j.cur = res.join;
			j.sp -= consumed;
			if (cj.calls || !Jit.keepFacts) j.reload(0);
			return j.box(res.k, res.v);
		};
		// (the callee known, from the read that loaded it: no test, no slow
		// path, and what is known after the body kept)
		if (known) {
			j.push(K.WORD, body(null));
			return true;
		}
		var r = withSlow(body, () -> {
			j.callJs(a, fnSlot, thisV, -1, site);
			var v = j.word(j.top());
			j.sp--;
			return v;
		});
		j.push(K.WORD, r);
		return true;
	}

	// (the walker's test for inlining new F(...), F the one the site saw)
	function ctorInlinable():Bool {
		if (!Jit.inlining || j.inl != null || !j.inlineRoom()) return false;
		var ord = j.icOrd, at = j.ic(5);
		j.icOrd = ord;
		var w = Mem.getI64(rootAddr(at), 16);
		if (Mem.ult(w, INT_TAG)) return false;
		var fi = (w & 0xFFFFFFFF).toInt();
		if (fi < 0 || fi >= Fn.all.length || fi == j.fn.id) return false;
		var cf = Fn.all[fi];
		if (cf.code.isDerivedClassConstructor) return false;
		return Jit.inlinable(cf, new Jit(cf));
	}

	// ---- calls: a built-in's code where the site saw that native (a guard on
	// the callee, an exit where it is another), else the call
	function call(op:Int, a:Int):Bool {
		var site = j.ic(1);
		var w = Mem.getI64(rootAddr(site), 0);
		var name = Mem.ult(w, INT_TAG) ? null : Lib.nativeOf((w & 0xFFFFFFFF).toInt());
		var miss = seen(1020);
		if (name != null && Jit.builtins && !miss.set) {
			var ar = [for (i in 0...a) j.top(a - 1 - i)];
			var emit:Null<Void->Void> = null;
			switch name {
				case "jit2_math_sqrt" if (a == 1):
					if (!refine(ar[0])) return false;
					if (isNum(j.kind[ar[0]])) emit = () -> j.push(K.NUM, j.op1(FSqrt, F64, j.toF(j.kind[ar[0]], j.val[ar[0]])));
				case "jit2_math_abs" if (a == 1):
					if (!refine(ar[0])) return false;
					if (j.kind[ar[0]] == K.NUM) emit = () -> j.push(K.NUM, j.op1(FAbs, F64, j.val[ar[0]]));
					else if (j.kind[ar[0]] == K.INT) emit = () -> j.push(K.NUM, j.op1(FAbs, F64, j.op1(I2F, F64, j.val[ar[0]])));
				case "jit2_math_min" | "jit2_math_max" if (a == 2):
					if (!refine(ar[0]) || !refine(ar[1])) return false;
					if (j.kind[ar[0]] == K.INT && j.kind[ar[1]] == K.INT) {
						var x = j.val[ar[0]], y = j.val[ar[1]];
						emit = () -> j.push(K.INT, j.select(I32, j.cmp(name == "jit2_math_min" ? CLt : CGt, x, y), x, y));
					}
				case "jit2_math_floor" | "jit2_math_ceil" | "jit2_math_trunc" if (a == 1):
					if (!refine(ar[0])) return false;
					if (j.kind[ar[0]] == K.INT) {
						var x = j.val[ar[0]];
						emit = () -> j.push(K.INT, x);
					}
				case _:
			}
			if (emit != null) {
				// (the callee that native: a reference, a function, its code)
				snap();
				var fnSlot = j.top(a), f = j.word(fnSlot);
				var t = exitTail(pc, miss.cell, 1, -1);
				if (j.fnFacts.get(f) != w) {
					var g1 = j.block(), g2 = j.block(), ok = j.block();
					guard(j.cmp(CULt, j.op2(Sub, I64, f, j.i64(UNDEF + 1)), j.i64(((1 : I64) << 48) - UNDEF - 1)), g1, t, pc);
					j.cur = g1;
					guard(j.cmp(CEq, j.load(f, 3, Opt.MField, I32, 1), j.i32(Obj.FUNCTION)), g2, t, pc);
					j.cur = g2;
					guard(j.cmp(CEq, j.load(f, Obj.W_FN * 8, Opt.MField), j.i64(w)), ok, t, pc);
					j.cur = ok;
				}
				j.sp = fnSlot - nloc;
				if (op == B.call_method) j.sp--;
				emit();
				return true;
			}
		}
		// (the call; whatever it does to shapes)
		var fnSlot = j.top(a);
		var thisV = op == B.call ? j.i64(UNDEF) : j.word(j.top(a + 1));
		if (inlines && inlineCall(op, a, fnSlot, thisV, site)) {
			// (done: the result pushed)
		} else j.callJs(a, fnSlot, thisV, -1, site);
		killed();
		if (op == B.call_method) {
			var t = j.top();
			j.sp--;
			var s = j.top();
			j.set(s, j.kind[t], j.val[t]);
		}
		return true;
	}
}

typedef State = {kind:Array<Int>, val:Array<Int>, sp:Int, facts:Map<Int, I64>, lt:Map<Int, Bool>};
typedef Arrival = {from:MBlock, kinds:Array<Int>, vals:Array<Int>, facts:Map<Int, I64>, lt:Map<Int, Bool>};

typedef Tail = {
	block:MBlock,
	from:Int,
	to:Int,
	kinds:Array<Int>,
	vals:Array<Int>,
	vkinds:Array<Int>,
	idOf:Map<String, Int>,
	predId:Array<Int>,
	predVal:Array<Int>,
	next:Null<Tail>,
	?cur:Int,
	?predLocals:Array<Array<Int>>
};
