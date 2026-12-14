import hxmc.Mir;
import hxmc.Opt;
import haxe.ds.Vector;

// A loop header Guards may work on: its block, the values its state has by
// slot (phis of the block, or values from before it; -1: none), and how to
// leave with that state from a new cold block, given the slots' values
// entering from the preheader (an exit to the baseline at the header's pc
// that tells the next compile not to hoist at this header).
typedef Aff = {s:Int, o:Int}; // (s * i + o: value ids, -1 for 1 and 0)

typedef LoopHead = {block:MBlock, slots:Array<Int>, exit:(MBlock, Array<Int>) -> Void, name:String};

// A pass over an optimized --graph compile's MIR, after Jit.build (EXPERIMENTS
// E32-A2): loop preheaders, trivial phis, and loop-invariant guards hoisted.
//
// - Each loop header version gets a dedicated preheader: every edge into the
//   header that is not a back edge (the loop's entry, OSR's entry) goes
//   through it, with the header's phis split into the preheader's (the
//   entries) and the header's (the preheader and the back edges). A local the
//   loop never writes is then a phi of itself and its entry value, which
//   Ssa.trivialPhis makes that value: invariant.
// - A guard is a branch to a cold exit block (a block that leaves the
//   function: an exit to the baseline) on the loop's every round (its block
//   dominates the back edges). One whose condition is computed, within the
//   loop, only from pure operations and loads the loop cannot change, of
//   values from before the loop, moves to the preheader with what computes
//   it, and exits there with the header's state, at the header's pc (exit
//   learned 3: the next compile hoists nothing at that header).
// - Loads: of a memory class no store or call in the loop writes (a field
//   store kills offset-0 loads unless its offset proves another bucket); and
//   only where the guards before them on the loop's path that tested the
//   same values were hoisted too (an object's type is tested before its
//   header is read). In a loop with any call (one that may collect), no
//   value that may be a reference is hoisted (it would live in a register
//   across a collection: never derived pointers across collecting calls).
// - Induction variables i = phi(start, i + 1) of a header that leaves unless
//   i < x: i >= 0 (checked on the way in unless start is a constant >= 0).
//   Then a guard's bounds check i <u len, len invariant, becomes x <= len
//   on the way in (or nothing where len is x itself, or the same load of
//   memory the loop never writes). In an affine index s * i + o (s, o
//   invariant), a bounds check becomes 0 <= s, 0 <= o and s * (x - 1) + o
//   < len, the int overflow check of s * i or s * i + o 0 <= s and
//   s * (x - 1) + o < 2^31 (64-bit arithmetic, on the way in).
// Every fact stays established by a guard that exits; nothing here is
// specific to a program.
//
// API (independent of the bytecode walker, for any MIR builder):
//   Guards.run(f, heads): f an MFunc as built (before Opt.lowered), heads its
//   loop headers (LoopHead) that may get a preheader and hoisted guards.
//   Headers not listed are left alone. f.edited() is called where it changes.
//   Guards.stores(f, fp): f as built, fp the value of its frame's base:
//   stores to the frame (Opt.MFrame, at fp plus constants) of the value the
//   word already holds, no call or store to it between, removed.
//   Guards.loads(f): f as built: a heap load repeated on a one-way path
//   with no call or heap store between, the first's value.
//   Guards.tests(f): f as built: branches on the condition of a dominating
//   branch whose one way leads there, made jumps.
class Guards {
	public static var on = true;
	public static var preheaders = 0;
	public static var hoisted = 0;
	public static var ranges = true;
	public static var rangeChecks = 0;
	public static var rangeFolds = 0;
	public static var boundsHoisted = 0;
	public static var boundsFolded = 0;
	public static var overflowFolded = 0;
	static var trace = Sys.getEnv("JIT2_TRACE_GUARDS") != null;

	public static function run(f:MFunc, heads:Array<LoopHead>) {
		var hv = new Map<Int, LoopHead>();
		for (x in heads) hv.set(x.block.id, x);
		if (heads.length == 0) return;
		var vals = f.vals;
		inline function res(v:Int):Int {
			while (v >= 0 && vals[v].op == Copy && vals[v].a >= 0)
				v = vals[v].a;
			return v;
		}
		// ---- preheaders
		var cfg = f.cfg();
		cfg.loops();
		var made:Array<{h:MBlock, v:LoopHead, p:MBlock}> = [];
		for (k in 0...cfg.size) {
			var h = cfg.rpo[k];
			if (cfg.loopHead[k] != k) continue;
			var v = hv.get(h.id);
			if (v == null) continue;
			var outs = [], backs = [], ok = true;
			for (pi in 0...h.preds.length) {
				var p = h.preds[pi], pk = cfg.index(p);
				if (h.preds.indexOf(p) != pi) ok = false; // (two edges from one block)
				if (pk >= k && cfg.dominates(k, pk)) backs.push(pi) else outs.push(pi);
			}
			if (!ok || outs.length == 0 || backs.length == 0) continue;
			var old = h.preds.copy();
			var p = f.newBlock();
			p.sealed = p.filled = true;
			p.cold = true;
			for (i in outs) if (!old[i].cold) p.cold = false;
			var pins:Array<MIns> = [];
			for (x in h.ins) {
				if (x.op != Phi) continue;
				var ea = [for (i in outs) x.args[i]];
				var same = true;
				for (a in ea) if (res(a) != res(ea[0])) same = false;
				var ev = ea[0];
				if (!same) {
					var q = new MIns(Phi, x.ty);
					q.id = vals.length;
					vals.push(q);
					q.block = p;
					q.args = Vector.fromArrayCopy(ea);
					pins.push(q);
					ev = q.id;
				}
				var na = [ev];
				for (i in backs) na.push(x.args[i]);
				x.args = Vector.fromArrayCopy(na);
			}
			var jm = new MIns(Jmp, Void);
			jm.id = vals.length;
			vals.push(jm);
			jm.block = p;
			jm.targets = Vector.fromArrayCopy([h]);
			pins.push(jm);
			p.ins = pins;
			p.succs = [h];
			p.preds = [for (i in outs) old[i]];
			for (q in p.preds) {
				var t = q.ins[q.ins.length - 1];
				for (x in 0...t.targets.length) if (t.targets[x] == h) t.targets[x] = p;
				for (x in 0...q.succs.length) if (q.succs[x] == h) q.succs[x] = p;
			}
			var np = [p];
			for (i in backs) np.push(old[i]);
			h.preds = np;
			preheaders++;
			made.push({h: h, v: v, p: p});
		}
		if (made.length == 0) return;
		f.edited();
		var phis = [];
		for (b in f.blocks) for (x in b.ins) if (x.op == Phi && !x.dead) phis.push(x);
		hxmc.Ssa.trivialPhis(vals, phis);
		if (!on) return;
		// ---- invariant guards, inner loops first
		cfg = f.cfg();
		cfg.loops();
		var bodies = cfg.loopBodies();
		var loopsOf = new Map<Int, Array<Int>>(); // (block id: the headers' rpo indices of its loops)
		for (k in 0...cfg.size) {
			var l = [], x = cfg.loopHead[k];
			while (x >= 0) {
				l.push(x);
				x = cfg.loopParent[x];
			}
			loopsOf.set(cfg.rpo[k].id, l);
		}
		// (uses: an I64 value used only by comparisons is no reference that lives)
		var onlyCmp = new Map<Int, Bool>();
		for (b in f.blocks) for (x in b.ins) {
			if (x.dead) continue;
			inline function use(v:Int) {
				if (v >= 0) {
					v = res(v);
					if (x.op != Cmp) onlyCmp.set(v, false) else if (!onlyCmp.exists(v)) onlyCmp.set(v, true);
				}
			}
			use(x.a);
			use(x.b);
			use(x.c);
			for (a in x.args) use(a);
		}
		var tail = new Map<Int, MBlock>(); // (header block id: its preheader's last block)
		for (m in made) tail.set(m.h.id, m.p);
		// ---- int ranges: an induction variable i = phi(start, i + 1) of a
		// header that leaves unless i < x (x an int): i >= 0 where its start
		// is (else a check on the way in, in the preheader), and x >= 1 in
		// what the test's true way dominates. A multiply's -0 test, (a | b)
		// >= 0, of two such values is then true.
		var ivs = new Map<Int, {iv:Int, x:Int, at:Int}>(); // (header block id: its induction variable)
		if (ranges) {
			var nonneg = new Map<Int, Bool>();
			var pos:Array<{v:Int, at:Int}> = [];
			inline function constNN(v:Int):Bool {
				var y = vals[res(v)];
				return y.op == Const && y.ty == I32 && y.imm >= 0;
			}
			for (m in made) {
				var h = m.h, k = cfg.index(h), v = m.v;
				var t = h.ins[h.ins.length - 1];
				if (k < 0 || t.op != Br || t.a < 0) continue;
				var c = vals[res(t.a)];
				if (c.op != Cmp || c.imm != (CLt : Int) || c.a < 0 || c.b < 0) continue;
				var iv = vals[res(c.a)], x = res(c.b);
				if (iv.op != Phi || iv.block != h || iv.ty != I32 || vals[x].ty != I32) continue;
				var bt = t.targets[0], bk = cfg.index(bt);
				var lb = bk >= 0 ? loopsOf.get(bt.id) : null;
				if (lb == null || lb.indexOf(k) < 0) continue;
				// (the false way leaves the loop: every round passes i < x)
				var lf = loopsOf.get(t.targets[1].id);
				if (lf != null && lf.indexOf(k) >= 0) continue;
				var ok = true;
				for (ai in 1...iv.args.length) {
					var a = vals[res(iv.args[ai])];
					if (!(a.op == Add && a.ty == I32 && res(a.a) == iv.id && a.b >= 0 && vals[res(a.b)].op == Const && vals[res(a.b)].imm == 1)) ok = false;
				}
				if (!ok) continue;
				var start = res(iv.args[0]);
				if (!constNN(start) && !nonneg.exists(start)) {
					// (checked on the way in)
					var tt = tail.get(h.id);
					var z = mk(f, tt, Const, I32);
					var cmp = mk(f, tt, Cmp, I32);
					cmp.imm = (CLt : Int);
					cmp.a = start;
					cmp.b = z.id;
					tail.set(h.id, guardAt(f, tt, h, v, cmp.id, true, loopsOf));
					rangeChecks++;
				}
				nonneg.set(iv.id, true);
				pos.push({v: x, at: bk});
				ivs.set(h.id, {iv: iv.id, x: x, at: bk});
			}
			if (pos.length > 0) {
				inline function nn(v:Int, at:Int):Bool {
					v = res(v);
					if (constNN(v) || nonneg.exists(v)) return true;
					var r = false;
					for (p in pos) if (p.v == v && at >= 0 && cfg.dominates(p.at, at)) r = true;
					return r;
				}
				var folded = new Map<Int, Bool>();
				for (b in f.blocks) {
					var at = cfg.index(b);
					if (at < 0) continue;
					for (y in b.ins) {
						if (y.dead || y.op != Cmp || y.imm != (CGe : Int) || !constNN(y.b) || vals[res(y.b)].imm != 0) continue;
						var o = vals[res(y.a)];
						if (o.op == Or && o.ty == I32 && nn(o.a, at) && nn(o.b, at)) {
							y.op = Const;
							y.imm = 1;
							y.a = y.b = -1;
							folded.set(y.id, true);
							rangeFolds++;
						}
					}
				}
				// (x | 1 of a 0/1 value: 1; x & 1 of one: x)
				if (rangeFolds > 0) for (b in f.blocks) for (y in b.ins) {
					if (y.dead || y.ty != I32 || y.a < 0 || y.b < 0) continue;
					var ra = res(y.a), rb = res(y.b);
					var one = folded.exists(ra) ? 0 : folded.exists(rb) ? 1 : -1;
					if (one < 0) continue;
					var other = vals[one == 0 ? rb : ra];
					if (other.op != Cmp) continue;
					if (y.op == Or) {
						y.op = Const;
						y.imm = 1;
						y.a = y.b = -1;
						folded.set(y.id, true);
					}
				}
				for (b in f.blocks) for (y in b.ins) {
					if (y.dead || y.op != And || y.ty != I32 || y.a < 0 || y.b < 0) continue;
					var ra = res(y.a), rb = res(y.b);
					if (folded.exists(rb) && vals[ra].op == Cmp) {
						y.op = Copy;
						y.a = ra;
						y.b = -1;
					} else if (folded.exists(ra) && vals[rb].op == Cmp) {
						y.op = Copy;
						y.a = rb;
						y.b = -1;
					}
				}
			}
		}
		var k = cfg.size;
		while (k-- > 0) {
			if (cfg.loopHead[k] != k || bodies[k] == null) continue;
			var h = cfg.rpo[k];
			var v = hv.get(h.id);
			var t = tail.get(h.id);
			if (v == null || t == null) continue;
			inline function inBody(b:MBlock):Bool {
				var l = loopsOf.get(b.id);
				return l != null && l.indexOf(k) >= 0;
			}
			// what the loop writes
			var calls = false, killAll = false, fieldAt0 = false, anyStore = false;
			var kills = new Map<Int, Bool>();
			var latches = [];
			for (bk in bodies[k]) {
				var b = cfg.rpo[bk];
				if (b.succs.indexOf(h) >= 0) latches.push(bk);
				for (x in b.ins) {
					if (x.dead) continue;
					if (x.op == Call) {
						calls = true;
						killAll = true;
					} else if (x.op == Store) {
						anyStore = true;
						kills.set(x.mem, true);
						if (x.mem == Opt.MField && (x.b >= 0 || vals[res(x.a)].op == Add || (x.imm >> 3) & 7 == 0)) fieldAt0 = true;
					} else if (x.op != Load && x.op != Phi && x.op != Copy && x.op != Jmp && x.op != Br && x.op != Ret && x.op != Const
						&& !pureOp(x.op)) killAll = true;
				}
			}
			if (latches.length == 0) continue;
			// the blocks on every round: those dominating the back edges, header first
			var d = latches[0];
			for (l in latches) {
				var a = d, b = l;
				while (a != b) {
					while (a > b) a = cfg.idom[a];
					while (b > a) b = cfg.idom[b];
				}
				d = a;
			}
			var chain = [];
			while (true) {
				chain.push(d);
				if (d == k || d == 0) break;
				d = cfg.idom[d];
			}
			if (chain[chain.length - 1] != k) continue;
			chain.reverse();
			var pos = new Map<Int, Int>();
			for (ci in 0...chain.length) pos.set(cfg.rpo[chain[ci]].id, ci);
			var blocked = new Map<Int, Bool>();
			for (ci in 0...chain.length) {
				var x = cfg.rpo[chain[ci]];
				var br = x.ins[x.ins.length - 1];
				if (br.op != Br || br.targets.length != 2) continue;
				var t0 = br.targets[0], t1 = br.targets[1];
				var e0 = isExit(t0, inBody(t0)), e1 = isExit(t1, inBody(t1));
				if (e0 == e1 || !(e0 ? inBody(t1) : inBody(t0))) continue;
				var exitBlock = e0 ? t0 : t1, okBlock = e0 ? t1 : t0;
				// (an induction variable i < x (0 <= i) in what a guard tests,
				// in an affine index s * i + o (s, o invariant; 1, 0 if absent):
				// - a bounds check i <u len, len invariant: x <= len on the way in;
				// - one of s * i + o: 0 <= s, 0 <= o, s * (x - 1) + o < len there;
				// - the int overflow check of s * i or s * i + o: 0 <= s and
				//   s * (x - 1) + o <= 2^31 - 1 there)
				var bound = -1, aff:Null<Aff> = null, iv = ivs.get(h.id), cv = vals[res(br.a)];
				inline function invariant(w:Int):Bool
					return vals[w].op == Const || vals[w].block == null || !inBody(vals[w].block);
				var affine:Int->Null<Aff> = null;
				affine = function(w:Int):Null<Aff> {
					w = res(w);
					var y = vals[w];
					if (w == iv.iv) return {s: -1, o: -1};
					if (y.a < 0) return null;
					if (y.op == Trunc && y.ty == I32 && vals[res(y.a)].op == Mul && vals[res(y.a)].ty == I64) return affine(y.a);
					if (y.b < 0) return null;
					var p = res(y.a), q = res(y.b);
					if (y.op == Mul && y.ty == I64) {
						if (vals[p].op != SExt || vals[q].op != SExt || vals[p].a < 0 || vals[q].a < 0) return null;
						p = res(vals[p].a);
						q = res(vals[q].a);
					}
					if (y.op == Mul && (y.ty == I64 || y.ty == I32)) {
						if (p == iv.iv && invariant(q) && vals[q].ty == I32) return {s: q, o: -1};
						if (q == iv.iv && invariant(p) && vals[p].ty == I32) return {s: p, o: -1};
					}
					if (y.op == Add && y.ty == I32) {
						var l = invariant(q) ? affine(p) : null;
						if (l != null && l.o < 0) return {s: l.s, o: q};
						var r = invariant(p) ? affine(q) : null;
						if (r != null && r.o < 0) return {s: r.s, o: p};
					}
					return null;
				};
				var ovf:Null<Aff> = null;
				if (iv != null && cv.op == Cmp && cv.a >= 0 && cv.b >= 0 && cfg.dominates(iv.at, chain[ci]) && invariant(iv.x)
					|| iv != null && cv.op == Cmp && cv.a >= 0 && cv.b >= 0 && cfg.dominates(iv.at, chain[ci]) && res(cv.a) == iv.iv) {
					var ca = vals[res(cv.a)], cb = vals[res(cv.b)];
					if ((cv.imm == (CULt : Int) && !e0 || cv.imm == (CUGe : Int) && e0) && cb.ty == I32) {
						aff = affine(ca.id);
						if (aff != null) bound = cb.id;
					} else if ((cv.imm == (CGe : Int) && !e0 || cv.imm == (CLt : Int) && e0) && cb.op == Const && cb.imm == 0
						&& ca.op == And && ca.ty == I32 && ca.a >= 0 && ca.b >= 0) {
						// (o + r's overflow check: (o ^ s) & (r ^ s) < 0, s = o + r)
						var x1 = vals[res(ca.a)], x2 = vals[res(ca.b)];
						if (x1.op == Xor && x2.op == Xor && x1.b >= 0 && x2.b >= 0 && res(x1.b) == res(x2.b)) {
							var r = vals[res(x1.b)], p1 = res(x1.a), p2 = res(x2.a);
							if (r.op == Add && r.a >= 0 && r.b >= 0
								&& (p1 == res(r.a) && p2 == res(r.b) || p1 == res(r.b) && p2 == res(r.a)))
								ovf = affine(r.id);
						}
					} else if ((cv.imm == (CEq : Int) && !e0 || cv.imm == (CNe : Int) && e0) && (ca.ty == I64)) {
						// (a product's: sext(trunc(m)) == m)
						var m = ca.op == SExt ? cb : ca, sx = ca.op == SExt ? ca : cb;
						if (m.op == Mul && m.ty == I64 && sx.op == SExt && sx.a >= 0 && vals[res(sx.a)].op == Trunc
							&& vals[res(sx.a)].a >= 0 && res(vals[res(sx.a)].a) == m.id)
							ovf = affine(m.id);
					}
				}
				if (ovf != null && invariant(iv.x)) {
					// (no overflow: checked once, on the way in)
					t = nonNeg(f, t, h, v, ovf.s, loopsOf);
					var mx = affMax(f, t, ovf, iv.x);
					var lim = mk(f, t, Const, I64);
					lim.imm = 0x7FFFFFFF;
					lim.imm2 = 0;
					var c = mk(f, t, Cmp, I32);
					c.imm = (CGt : Int);
					c.a = mx;
					c.b = lim.id;
					t = guardAt(f, t, h, v, c.id, true, loopsOf);
					if (trace) Sys.stderr().writeString('guard ${v.name} b${x.id}: overflow folded\n');
					br.op = Jmp;
					br.a = -1;
					br.targets = Vector.fromArrayCopy([okBlock]);
					x.succs.remove(exitBlock);
					exitBlock.preds.remove(x);
					overflowFolded++;
					continue;
				}
				var plain = aff != null && aff.s < 0 && aff.o < 0;
				// (len the loop's bound itself, or the same load of memory the
				// loop never writes: i < len already, and i >= 0)
				if (bound >= 0 && plain) {
					var l0 = vals[iv.x], l1 = vals[bound];
					if (bound == iv.x
						|| l0.op == Load && l1.op == Load && l0.mem == l1.mem && l0.imm == l1.imm && l0.size == l1.size
						&& l0.signed == l1.signed && l0.b < 0 && l1.b < 0 && res(l0.a) == res(l1.a)
						&& l0.mem != Opt.MOther && !killAll && !calls && !kills.exists(l0.mem) && !kills.exists(Opt.MOther)) {
						if (trace) Sys.stderr().writeString('guard ${v.name} b${x.id}: bound folded\n');
						br.op = Jmp;
						br.a = -1;
						br.targets = Vector.fromArrayCopy([okBlock]);
						x.succs.remove(exitBlock);
						exitBlock.preds.remove(x);
						boundsFolded++;
						continue;
					}
				}
				if (bound >= 0 && !invariant(iv.x)) bound = -1;
				// the condition's computation in the loop
				var slice:Array<MIns> = [], seen = new Map<Int, Bool>(), ok = true;
				var stack = [bound >= 0 ? bound : res(br.a)];
				while (stack.length > 0) {
					var id = stack.pop();
					if (id < 0 || seen.exists(id)) continue;
					seen.set(id, true);
					var y = vals[id];
					if (y.block == null || !inBody(y.block)) continue;
					var can = switch y.op {
						case Const: true;
						case Load:
							var base = res(y.a), ix = y.b >= 0 ? res(y.b) : -1;
							// (the object's header word: written by transitions alone)
							var hdr = y.mem == Opt.MField && y.imm == 0 && ix < 0 && vals[base].op != Add;
							var mem = y.mem == Opt.MConst
								|| !killAll && !kills.exists(Opt.MOther) && (y.mem == Opt.MOther ? !anyStore
									: hdr ? !fieldAt0 : !kills.exists(y.mem));
							mem && !blocked.exists(base) && (ix < 0 || !blocked.exists(ix))
							&& (!calls || y.ty != I64 || hdr || onlyCmp.get(id) == true);
						case op: pureOp(op) && (!calls || y.ty != I64 || onlyCmp.get(id) == true || op == Cmp);
					};
					if (!can || !pos.exists(y.block.id)) {
						if (trace) Sys.stderr().writeString('guard ${v.name} b${x.id}: no at v${id} ${y.op} mem ${y.mem} imm ${y.imm} can ${can} calls ${calls} killAll ${killAll} f0 ${fieldAt0}\n');
						ok = false;
						break;
					}
					slice.push(y);
					if (y.a >= 0) stack.push(res(y.a));
					if (y.b >= 0) stack.push(res(y.b));
					if (y.c >= 0) stack.push(res(y.c));
				}
				if (!ok) {
					// (what it tested: loads of those values not known safe after it)
					var st = [res(br.a)], sn = new Map<Int, Bool>();
					while (st.length > 0) {
						var id = st.pop();
						if (id < 0 || sn.exists(id)) continue;
						sn.set(id, true);
						blocked.set(id, true);
						var y = vals[id];
						if (y.block == null || !inBody(y.block)) continue;
						if (y.a >= 0) st.push(res(y.a));
						if (y.b >= 0) st.push(res(y.b));
						if (y.c >= 0) st.push(res(y.c));
					}
					continue;
				}
				// moved to the preheader, in order, with the branch and an exit there
				slice.sort((a, b) -> {
					var pa = pos.get(a.block.id), pb = pos.get(b.block.id);
					pa != pb ? pa - pb : a.block.ins.indexOf(a) - b.block.ins.indexOf(b);
				});
				for (y in slice) {
					y.block.ins.remove(y);
					y.block = t;
					t.ins.insert(t.ins.length - 1, y);
				}
				var t2 = if (bound >= 0 && plain) {
					var xv = here(f, t, iv.x);
					var c = mk(f, t, Cmp, I32);
					c.imm = (CGt : Int);
					c.a = xv;
					c.b = bound;
					boundsHoisted++;
					guardAt(f, t, h, v, c.id, true, loopsOf);
				} else if (bound >= 0) {
					t = nonNeg(f, t, h, v, aff.s, loopsOf);
					t = nonNeg(f, t, h, v, aff.o, loopsOf);
					var len = mk(f, t, SExt, I64);
					len.a = bound;
					var mx = affMax(f, t, aff, iv.x);
					var c = mk(f, t, Cmp, I32);
					c.imm = (CGe : Int);
					c.a = mx;
					c.b = len.id;
					boundsHoisted++;
					guardAt(f, t, h, v, c.id, true, loopsOf);
				} else guardAt(f, t, h, v, br.a, e0, loopsOf);
				if (trace) Sys.stderr().writeString('guard ${v.name} b${x.id}: hoisted ${slice.length}${bound >= 0 ? " bound" : ""}\n');
				// the guard in the loop: a jump
				br.op = Jmp;
				br.a = -1;
				br.targets = Vector.fromArrayCopy([okBlock]);
				x.succs.remove(exitBlock);
				exitBlock.preds.remove(x);
				t = t2;
				hoisted++;
			}
			tail.set(h.id, t);
		}
		f.edited();
	}

	// (at the end of preheader block t of header h: a branch on c to an exit
	// with h's state, taken where c is exitOn; the new end of the preheader)
	static function guardAt(f:MFunc, t:MBlock, h:MBlock, v:LoopHead, c:Int, exitOn:Bool, loopsOf:Map<Int, Array<Int>>):MBlock {
		var vals = f.vals;
		inline function res(v:Int):Int {
			while (v >= 0 && vals[v].op == Copy && vals[v].a >= 0)
				v = vals[v].a;
			return v;
		}
		var t2 = f.newBlock(), ex = f.newBlock();
		t2.cold = t.cold;
		ex.cold = true;
		t2.sealed = t2.filled = ex.sealed = ex.filled = true;
		loopsOf.set(t2.id, loopsOf.get(t.id));
		var jm = t.ins[t.ins.length - 1];
		jm.op = Br;
		jm.a = c;
		jm.targets = Vector.fromArrayCopy(exitOn ? [ex, t2] : [t2, ex]);
		t.succs = exitOn ? [ex, t2] : [t2, ex];
		t2.preds = [t];
		ex.preds = [t];
		var jj = new MIns(Jmp, Void);
		jj.id = vals.length;
		vals.push(jj);
		jj.block = t2;
		jj.targets = Vector.fromArrayCopy([h]);
		t2.ins = [jj];
		t2.succs = [h];
		h.preds[h.preds.indexOf(t)] = t2;
		// (the header's state from the preheader)
		var pi = h.preds.indexOf(t2), hs = [];
		for (ph in v.slots) {
			var y = ph >= 0 ? vals[ph] : null;
			hs.push(y == null ? -1 : y.op == Phi && y.block == h ? res(y.args[pi]) : res(ph));
		}
		v.exit(ex, hs);
		return t2;
	}

	// (v usable at the end of block t: a constant there, else v)
	static function here(f:MFunc, t:MBlock, v:Int):Int {
		var y = f.vals[v];
		if (y.op != Const) return v;
		var z = mk(f, t, Const, y.ty);
		z.imm = y.imm;
		z.imm2 = y.imm2;
		z.f = y.f;
		return z.id;
	}

	// (s * (x - 1) + o of an affine index's s and o, as I64, at the end of t)
	static function affMax(f:MFunc, t:MBlock, a:Aff, x:Int):Int {
		var xv = mk(f, t, SExt, I64);
		xv.a = here(f, t, x);
		var one = mk(f, t, Const, I64);
		one.imm = 1;
		var r = mk(f, t, Sub, I64);
		r.a = xv.id;
		r.b = one.id;
		var m = r.id;
		if (a.s >= 0) {
			var sv = mk(f, t, SExt, I64);
			sv.a = here(f, t, a.s);
			var p = mk(f, t, Mul, I64);
			p.a = sv.id;
			p.b = m;
			m = p.id;
		}
		if (a.o >= 0) {
			var ov = mk(f, t, SExt, I64);
			ov.a = here(f, t, a.o);
			var q = mk(f, t, Add, I64);
			q.a = m;
			q.b = ov.id;
			m = q.id;
		}
		return m;
	}

	// (a guard on the way in that int v >= 0, unless v is -1 or a constant >= 0)
	static function nonNeg(f:MFunc, t:MBlock, h:MBlock, v:LoopHead, w:Int, loopsOf:Map<Int, Array<Int>>):MBlock {
		if (w < 0) return t;
		var y = f.vals[w];
		if (y.op == Const && y.imm >= 0) return t;
		var z = mk(f, t, Const, I32);
		var wv = here(f, t, w);
		var c = mk(f, t, Cmp, I32);
		c.imm = (CLt : Int);
		c.a = wv;
		c.b = z.id;
		return guardAt(f, t, h, v, c.id, true, loopsOf);
	}

	static function mk(f:MFunc, b:MBlock, op:Op, ty:MTy):MIns {
		var i = new MIns(op, ty);
		i.id = f.vals.length;
		f.vals.push(i);
		i.block = b;
		b.ins.insert(b.ins.length - 1, i);
		return i;
	}

	static inline function pureOp(op:Op):Bool
		return switch op {
			case Add | Sub | Mul | And | Or | Xor | Shl | Sar | Shr | Neg | Not | Cmp | SExt | ZExt | Trunc | I2F | F2I | BitsToF | FToBits
				| Select | FAdd | FSub | FMul | FDiv | FNeg | FSqrt | FAbs: true;
			case _: false;
		};

	// (a cold block that leaves the function: an exit, and nothing after it)
	static function isExit(b:MBlock, inBody:Bool):Bool {
		if (inBody || !b.cold || b.succs.length != 0) return false;
		var t = b.ins[b.ins.length - 1];
		return t.op == Ret;
	}

	// ---- frame stores of the value the frame word already holds
	// Frames.stores(f, fp): a store to the frame word at fp + d (the base fp,
	// or fp plus constants: an inlined body's frame) of a value read from that
	// word, where no call and no store to it came between on any path, goes
	// (the word holds the value still; a collection between would have made
	// the register's copy, not the word, stale). Values known per block in
	// order, at a join those all its predecessors agree on, through its
	// phis; a back edge's predecessor is not yet known: nothing known.
	public static var frameStores = true;
	public static var storesRemoved = 0;
	public static function stores(f:MFunc, fp:Int) {
		if (!frameStores) return;
		var vals = f.vals;
		inline function res(v:Int):Int {
			while (v >= 0 && vals[v].op == Copy && vals[v].a >= 0)
				v = vals[v].a;
			return v;
		}
		// (a base's offset from fp: -1 for another base)
		function off(b:Int):Int {
			var o = 0;
			b = res(b);
			while (b != fp) {
				var x = vals[b];
				if (x.op != Add || x.ty != I64) return -1;
				var c = vals[res(x.b)];
				if (c.op != Const || c.imm2 != 0 || c.imm < 0) return -1;
				o += c.imm;
				b = res(x.a);
			}
			return o;
		}
		var cfg = f.cfg();
		var out = new Map<Int, Map<Int, Int>>();
		var removed = false;
		for (k in 0...cfg.size) {
			var b = cfg.rpo[k];
			var av = new Map<Int, Int>();
			var preds = b.preds, known = preds.length > 0;
			for (p in preds) if (!out.exists(p.id)) known = false;
			if (known) {
				var first = out.get(preds[0].id);
				for (d => v in first) {
					var all = true;
					for (i in 1...preds.length) if (out.get(preds[i].id).get(d) != v) all = false;
					if (all) av.set(d, v);
				}
				// (a phi of what each predecessor holds there)
				if (preds.length > 1) for (x in b.ins) if (x.op == Phi && !x.dead && x.ty == I64) {
					var d = -1, ok = true;
					for (i in 0...preds.length) {
						var a = res(x.args[i]), m = out.get(preds[i].id), hit = -1;
						for (dd => vv in m) if (vv == a) { hit = dd; break; }
						if (hit < 0 || (d >= 0 && hit != d)) { ok = false; break; }
						d = hit;
					}
					if (ok && d >= 0) av.set(d, x.id);
				}
			}
			for (x in b.ins.copy()) {
				if (x.dead) continue;
				switch x.op {
					case Load if (x.mem == Opt.MFrame && x.size == 8):
						var o = off(x.a);
						if (o >= 0) av.set(o + x.imm, x.id);
					case Store if (x.mem == Opt.MFrame):
						var o = off(x.a);
						if (o < 0 || x.size != 8) {
							av = new Map();
							continue;
						}
						var d = o + x.imm, v = res(x.c);
						if (av.get(d) == v) {
							b.ins.remove(x);
							x.dead = true;
							storesRemoved++;
							removed = true;
						} else {
							// (another word at an overlapping place: none, words are aligned)
							av.set(d, v);
						}
					case Call:
						av = new Map();
					case Store, TlsStore:
					default:
				}
			}
			out.set(b.id, av);
		}
		if (removed) f.edited();
	}

	// ---- loads repeated where nothing wrote memory
	// Guards.loads(f): a load of the same address (the same values, constant
	// offset, scale and size), of heap memory (not MOther, frames or
	// thread-locals), repeated in a block reached from the first only through
	// blocks with one way in each, with no call, no store but to the frame or
	// to a fresh object (MInit), and no other operation that is not pure on
	// the way, is the first's value. No collection can come between (no call
	// on the one path), so the value stays valid where it is reused.
	public static var loadsOn = true;
	public static var loadsReused = 0;
	public static function loads(f:MFunc) {
		if (!loadsOn) return;
		var vals = f.vals;
		inline function res(v:Int):Int {
			while (v >= 0 && vals[v].op == Copy && vals[v].a >= 0)
				v = vals[v].a;
			return v;
		}
		inline function heap(m:Int):Bool
			return m == Opt.MHdr || m == Opt.MElem || m == Opt.MField || m == Opt.MGlobal || m == Opt.MCallOnly || m == Opt.MConst;
		var cfg = f.cfg();
		var out = new Map<Int, Map<String, Int>>();
		var any = false;
		for (k in 0...cfg.size) {
			var b = cfg.rpo[k];
			var av:Map<String, Int>;
			if (b.preds.length == 1 && b.preds[0] != b && out.exists(b.preds[0].id)) av = out.get(b.preds[0].id).copy();
			else av = new Map();
			for (x in b.ins) {
				if (x.dead) continue;
				switch x.op {
					case Load if (heap(x.mem)):
						var key = '${x.mem}:${x.ty}:${x.imm}:${x.imm2}:${x.size}:${x.signed}:${res(x.a)}:${res(x.b)}';
						var y = av.get(key);
						if (y != null) {
							x.op = Copy;
							x.a = y;
							x.b = -1;
							loadsReused++;
							any = true;
						} else av.set(key, x.id);
					case Load:
					case Store if (x.mem == Opt.MFrame || x.mem == Opt.MInit):
					case Phi | Const | ConstF | SymAddr | Param | Copy | StackAddr | TlsLoad | Jmp | Br | Switch | Ret | Unreachable:
					case op if (pureOp(op) || op == Rotr || op == VOp || op == VConst):
					default:
						// (a call, any other store, or an operation that may write)
						av = new Map();
				}
			}
			out.set(b.id, av);
		}
		if (any) f.edited();
	}

	// ---- tests a dominating test decided
	// Guards.tests(f): a branch on a condition the same as that of a dominating
	// branch, reached only by one of its ways (the block the way leads to, with
	// no other way in, dominates it), goes that way. Conditions are the same
	// where they are the same computation: constants, pure operations, and
	// loads of memory that is never written (Opt.MConst: an object's type),
	// of the same values. The way not taken is dropped where its block has no
	// phis. Nothing is moved and no value lives longer: only branches go.
	public static var testsOn = true;
	public static var testsFolded = 0;
	public static function tests(f:MFunc) {
		if (!testsOn) return;
		var vals = f.vals;
		inline function res(v:Int):Int {
			while (v >= 0 && vals[v].op == Copy && vals[v].a >= 0)
				v = vals[v].a;
			return v;
		}
		var memo = new Map<Int, String>();
		function key(v:Int, d:Int):String {
			v = res(v);
			if (v < 0) return "_";
			var k = memo.get(v);
			if (k != null) return k;
			var x = vals[v];
			if (d > 8) return "v" + v;
			k = switch x.op {
				case Const: 'k${x.ty}:${x.imm}:${x.imm2}:${x.f}';
				case Load if (x.mem == Opt.MConst && x.b < 0 && !x.dead):
					'L${x.ty}:${x.imm}:${x.size}:${x.signed}(${key(x.a, d + 1)})';
				case op if (pureOp(op) && op != Select && !x.dead):
					'${op}${x.ty}:${x.imm}(${key(x.a, d + 1)},${key(x.b, d + 1)})';
				default: "v" + v;
			};
			memo.set(v, k);
			return k;
		}
		var cfg = f.cfg();
		cfg.dom();
		var n = cfg.size, idom = cfg.idom;
		// (by position: the condition a block's one way in decided, and how)
		var ek:Array<Null<String>> = [for (_ in 0...n) null], ev = [for (_ in 0...n) false];
		for (k in 1...n) {
			var b = cfg.rpo[k];
			if (b.preds.length != 1) continue;
			var t = b.preds[0].ins[b.preds[0].ins.length - 1];
			if (t.op != Br || t.targets.length != 2 || t.targets[0] == t.targets[1] || t.a < 0) continue;
			ek[k] = key(t.a, 0);
			ev[k] = t.targets[0] == b;
		}
		var folded = false;
		for (k in 1...n) {
			var b = cfg.rpo[k];
			var t = b.ins[b.ins.length - 1];
			if (t.op != Br || t.targets.length != 2 || t.targets[0] == t.targets[1] || t.a < 0) continue;
			var c = key(t.a, 0);
			if (StringTools.startsWith(c, "k")) continue;
			var at = k, known = -1;
			while (true) {
				if (ek[at] == c) {
					known = ev[at] ? 1 : 0;
					break;
				}
				if (at == 0) break;
				at = idom[at];
			}
			if (known < 0) continue;
			var keep = t.targets[known == 1 ? 0 : 1], drop = t.targets[known == 1 ? 1 : 0];
			if (drop.ins.length > 0 && drop.ins[0].op == Phi) continue;
			t.op = Jmp;
			t.a = -1;
			t.targets = Vector.fromArrayCopy([keep]);
			b.succs.remove(drop);
			drop.preds.remove(b);
			testsFolded++;
			folded = true;
		}
		if (folded) f.edited();
	}
}
