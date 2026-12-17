package helder.js.jit;

import helder.js.Gc;
import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.Deps;
import helder.js.jit.JitA64;
import helder.js.jit.SsaIr;
import hxmc.I64;
import hxmc.unsafe.Mem;

// Tier-2 SSA Optimization Pipeline (Slice 2):
//   1. Exact Dominator Tree (Cooper-Harvey-Kennedy over RPO)
//   2. Natural Loop Detection + Dedicated Preheader Insertion
//   3. LICM (innermost-first: guards, unboxes, pure ops, invariant slot/arr/global loads)
//   4. Dominator-Tree GVN + Constant Folding + Dominating Guard & Load Elimination + Store-to-Load Forwarding
//   5. Bounds Check Elimination (MOD_I32_POS and canonical induction variables 0 <= iv < len)
//
// Architecture-independent and 100% sound via preheader deopt snapshots (`entryDeoptId`).
@:hxmc.unsafe(gc)
class SsaOpt {
	static inline var KILL_SHAPE    = 1;
	static inline var KILL_ARR_META = 2;
	static inline var KILL_GLOB     = 4;
	static inline var KILL_ANY_SLOT = 8;
	static inline var KILL_UPVAL    = 16;
	// A call that can invalidate this code (Deps) with no snapshot right after it for a GUARD_DEPS (depsKills)
	static inline var KILL_DEPS     = 64;
	static inline var KILL_CALLS    = 128; // (loops only) a call that can invalidate this code, anchored or not

	// GUARD_DEPS placement. Only an op that can run arbitrary code (a call, an IC miss, a conversion helper) can
	// change what this code depends on. After such a call whose state right after it has a deopt snapshot (its
	// anchor: the call's post-call snapshot, or the end of the bytecode op it belongs to) the code checks its
	// cell if anything after it relies on the cell before another such call or a check (runGvn adds those
	// checks): a merge after it, a loop around it and the code after it then hold what the code checked before
	// the call. Only calls without an anchor end what a check covers there (KILL_DEPS), and the exits of a loop
	// with calls (one check after the loop costs less than one after each call in it). So a loop whose only
	// calls are anchored keeps its checks out of the loop, and checks run at most as often as the calls do.
	// depsKills[ins.id]: 0 not such a call, 1 anchored, 2 not anchored. (A guard placed on the strength of an
	// anchor that proves unusable when runGvn needs it fails the compile: SsaFunc.depsBail.)
	static var depsKills:Array<Int> = [];
	// Where LICM took a GUARD_DEPS out of a loop: the code there still relies on the cell, so runGvn checks it
	// after each call with a path to there (as for a GUARD_DEPS left in place). Before instruction id
	// (depsHoistedAt), or at the end of block id (depsHoistedEnd).
	static var depsHoistedAt:Map<Int, Bool> = new Map();
	static var depsHoistedEnd:Map<Int, Bool> = new Map();
	static var depsHoistedN = 0; // (0: both empty)

	static function canInvalidateOp(op:Int):Bool {
		return SsaOp.isCall(op) && op != SsaOp.NEW_OBJ_H && op != SsaOp.NEW_ARR_H && op != SsaOp.ALLOC_CTOR_OBJ
			&& op != SsaOp.NEW_CELL_H && op != SsaOp.CLOSURE_H && op != SsaOp.ARR_PUSH_FAST && op != SsaOp.ARR_POP_FAST
			&& op != SsaOp.POW_F64 && op != SsaOp.MOD_F64;
	}
	static var canInvalidateTbl:Array<Bool> = null; // (built on first use)
	public static inline function canInvalidate(op:Int):Bool
		return op >= 0 && op < 256 && (canInvalidateTbl != null ? canInvalidateTbl : canInvalidateInit())[op];
	static function canInvalidateInit():Array<Bool> return canInvalidateTbl = [for (op in 0...256) canInvalidateOp(op)];

	// Every value along snapshot did's chain is still there
	static function snapshotLive(fn:SsaFunc, did:Int):Bool {
		inline function live(v:Int):Bool return v < 0 || !fn.insts[v].dead;
		while (did >= 0) {
			var d = fn.deopts[did];
			for (v in d.vals) if (!live(v)) return false;
			if (!live(d.fnValId) || !live(d.ctorThisValId)) return false;
			if (d.virtObjs != null) for (vo in d.virtObjs) {
				if (!live(vo.ntValId)) return false;
				for (v in vo.fieldVals) if (!live(v)) return false;
			}
			did = d.parentDeoptId;
		}
		return true;
	}

	static function classifyDepsKills(fn:SsaFunc) {
		var k = SsaArr.ints(fn.insts.length, 0);
		var ahead:Array<SsaInst> = []; // after the call being classified, before the next one: possible anchors
		for (bid in fn.rpo) {
			var insts = fn.blocks[bid].insts;
			var i = insts.length;
			ahead.resize(0);
			while (i > 0) {
				var ins = insts[--i];
				if (ins.dead) continue;
				if (!canInvalidate(ins.op)) {
					if (ins.epochDeopt >= 0 && !SsaOp.isCall(ins.op)) ahead.push(ins);
					continue;
				}
				var anchored = false;
				if ((ins.op == SsaOp.CALL_IC || ins.op == SsaOp.CALL_NEW_IC) && ins.callPostDeopt >= 0) {
					anchored = snapshotLive(fn, ins.callPostDeopt);
				} else if (ins.epochDeopt >= 0 && snapshotLive(fn, ins.epochDeopt)) {
					anchored = true;
				} else {
					// the end of its bytecode op, later in the block (runGvn's helperEp): the first one with a snapshot
					var j = ahead.length;
					while (j > 0) if (snapshotLive(fn, ahead[--j].epochDeopt)) { anchored = true; break; }
				}
				ahead.resize(0);
				k[ins.id] = anchored ? 1 : 2;
			}
		}
		depsKills = k;
		if (depsHoistedN > 0) { depsHoistedAt = new Map(); depsHoistedEnd = new Map(); depsHoistedN = 0; }
	}

	static inline function unanchoredKill(ins:SsaInst):Bool return ins.id < depsKills.length && depsKills[ins.id] == 2;

	static function fuseStrAdd3(fn:SsaFunc) {
		var nv = fn.insts.length;
		var uses = SsaArr.ints(nv, 0);
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (phi in b.phis) if (!phi.dead) for (a in phi.args) if (a >= 0) uses[a]++;
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.a >= 0) uses[ins.a]++;
				if (ins.b >= 0) uses[ins.b]++;
				if (ins.c >= 0) uses[ins.c]++;
				if (ins.args != null) for (a in ins.args) if (a >= 0) uses[a]++;
			}
			if (b.termA >= 0) uses[b.termA]++;
			if (b.termB >= 0) uses[b.termB]++;
		}
		for (d in fn.deopts) {
			if (d.weak) continue; // fused-away values are marked dead, which runGvn's deoptAlive sees
			for (dv in d.vals) if (dv >= 0) uses[dv]++;
			if (d.fnValId >= 0) uses[d.fnValId]++;
			if (d.ctorThisValId >= 0) uses[d.ctorThisValId]++;
			if (d.virtObjs != null) for (vo in d.virtObjs) {
				if (vo.ntValId >= 0) uses[vo.ntValId]++;
				for (fv in vo.fieldVals) if (fv >= 0) uses[fv]++;
			}
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var n = b.insts.length;
			for (i in 1...n) {
				var ins = b.insts[i];
				if (ins.dead || ins.op != SsaOp.BIN_VAL_HELPER || ins.imm != JitA64.H_STR_ADD) continue;
				var innerId = ins.a;
				if (innerId < 0 || uses[innerId] != 1) continue;
				var inner = fn.insts[innerId];
				if (inner.dead || inner.blk != bid || inner.op != SsaOp.BIN_VAL_HELPER || inner.imm != JitA64.H_STR_ADD) continue;
				// Ensure no intervening side-effecting instruction between inner and ins
				var j = i - 1;
				var ok = false;
				while (j >= 0) {
					var prev = b.insts[j];
					if (prev.id == innerId) { ok = true; break; }
					if (!prev.dead && SsaOp.hasSideEffect(prev.op)) break;
					j--;
				}
				if (ok) {
					ins.op = SsaOp.STR_ADD3;
					ins.a = inner.a;
					ins.c = ins.b;
					ins.b = inner.b;
					ins.imm = 0;
					inner.dead = true;
				}
			}
		}
	}

	public static function run(fn:SsaFunc) {
		// A proto epoch guard for the current proto epoch becomes a dependency on the prototypes (every proto
		// epoch bump invalidates the code that depends on them: Heap.bumpEpoch): one guard that GVN shares with
		// the others on this code's cell. (A guard for a stale epoch keeps failing as before.)
		for (ins in fn.insts) if (!ins.dead && ins.op == SsaOp.GUARD_EPOCH && ins.imm == Heap.protoEpoch) {
			ins.op = SsaOp.GUARD_DEPS;
			ins.imm = 0;
			ins.imm2 = 0;
			Deps.depend(JsDep.PROTOS, 0);
		}
		if (fn.rpo.length <= 1 && fn.blocks[0].insts.length < 4) return;

		// 0. Fuse single-use chained string concats: H_STR_ADD(H_STR_ADD(x, y), c) -> STR_ADD3(x, y, c)
		fuseStrAdd3(fn);

		// 0b. Branches on a constant (`while (true)`) jump; `a && b`, `a || b` and inlined returns in
		// a condition: predecessors branch to the target
		foldConstBranches(fn);
		if (threadTruthyPhis(fn)) recomputeRpo(fn);

		// 1. Insert preheaders for natural loops (enables LICM!)
		var idom = computeDom(fn);
		var loops = findLoops(fn, idom);
		if (loops.length > 0) {
			if (insertPreheaders(fn, loops)) {
				recomputeRpo(fn);
				idom = computeDom(fn);
				loops = findLoops(fn, idom);
			}
		}

		// 1b. Preheader loop-PHI unboxing (PARAM/dominating VAL entries with BOX_I32/BOX_F64 backedges)
		if (loops.length > 0) {
			unboxLoopPhis(fn, loops);
		}
		specializeStrAdd(fn);

		// 2. LICM (innermost loops first)
		classifyDepsKills(fn);
		if (loops.length > 0) {
			runLicm(fn, idom, loops);
		}

		// 3. Dominator-tree GVN + Constant Folding + Dominating Guard/Load Elimination
		runGvn(fn, idom, loops);

		// 3b. Pure-diamond if-conversion -> branchless SELECT (CSEL/CMOV) + re-run GVN to CSE hoisted loads
		if (runIfConvert(fn)) {
			recomputeRpo(fn);
			idom = computeDom(fn);
			loops = findLoops(fn, idom);
			if (loops.length > 0 && insertPreheaders(fn, loops)) {
				recomputeRpo(fn);
				idom = computeDom(fn);
				loops = findLoops(fn, idom);
			}
			runGvn(fn, idom, loops);
		}

		// 3c. Fuse CMP_I32 / LNOT_BOOL(CMP_I32) + BRANCH_BOOL -> BRANCH_I32 (before BCE!)
		fuseCmpBranches(fn);

		// 4. Bounds Check Elimination (MOD_I32_POS + canonical loop IVs)
		if (loops.length > 0 || fn.insts.length > 0) {
			runBce(fn, idom, loops);
		}

		// 4b. Provably-safe interval/range narrowing (MUL/ADD/SUB_I32_OVF -> non-ovf, preserving JS -0)
		runRangeNarrow(fn, idom);

		// 4c. Strip dead write-barrier arr* args on non-pointer STORE_ARR_VAL, run DCE so GVN-dead unboxes don't block sinking, then sink exit-only loop BOXes
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (!ins.dead && ins.op == SsaOp.STORE_ARR_VAL && ins.args != null && SsaOp.isNonPtrVal(fn, ins.c)) {
					ins.args = null;
				}
			}
		}
		if (loops.length > 0) {
			SsaBuilder.refineTypes(fn);
			SsaBuilder.unwrapDeoptBoxes(fn);
			SsaBuilder.dce(fn);
			sinkLoopHeaderBoxes(fn, idom, loops);
		}

		// 5. Elide redundant Val.HOLE() checks on LOAD_ARR_HOLEY when every use is UNBOX_F64/UNBOX_I32
		elideRedundantHoleChecks(fn);
		mergeHoleIntoUnbox(fn);

		// 5b. LOAD_ARR_INT_HOLEY + the UNBOX_I32/TO_I32_TRUNC right after it -> LOAD_ARR_INT_HOLEY_I32
		fuseIntHoleyUnbox(fn);

		// 6. Elide dead intermediate OBJ_SHAPE/OBJ_SHAPE_ID writes on back-to-back STORE_SLOT transitions
		elideDeadShapeWrites(fn);
	}

	static function elideDeadShapeWrites(fn:SsaFunc) {
		var lastShapeStore:Map<Int, SsaInst> = new Map();
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			lastShapeStore.clear();
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.STORE_SLOT) {
					if (ins.imm2 > 0) {
						var prev = lastShapeStore.get(ins.a);
						if (prev != null) prev.imm2 = 0;
						lastShapeStore.set(ins.a, ins);
					} else {
						lastShapeStore.remove(ins.a);
					}
					continue;
				}
				if (ins.deoptId >= 0 || SsaOp.isCall(ins.op)
					|| ins.op == SsaOp.LOAD_SLOT || ins.op == SsaOp.GUARD_OBJ_SHAPE || ins.op == SsaOp.GUARD_OBJ_SHAPES
					|| ins.op == SsaOp.GET_PROP_POLY || ins.op == SsaOp.STORE_GLOB || ins.op == SsaOp.STORE_UPVAL || ins.op == SsaOp.STORE_CELL
					|| ins.op == SsaOp.STORE_ARR_VAL || ins.op == SsaOp.STORE_ARR_INT_HOLEY || ins.op == SsaOp.STORE_ARR_I32_HOLEY) {
					lastShapeStore.clear();
				}
			}
		}
	}

	static function specializeStrAdd(fn:SsaFunc) {
		var n = fn.insts.length;
		var knownStr = SsaArr.bools(n);
		for (i in 0...n) {
			var vi = fn.insts[i];
			if (vi.dead) continue;
			if ((vi.op == SsaOp.CONST_VAL && Val.isStr(vi.imm64))
				|| vi.op == SsaOp.STR_ADD_INT || vi.op == SsaOp.STR_ADD_STR || vi.op == SsaOp.STR_ADD3
				|| vi.op == SsaOp.STR_CHARAT || vi.op == SsaOp.STR_FROM_CC
				|| (vi.op == SsaOp.BIN_VAL_HELPER && vi.imm == JitA64.H_STR_ADD)
				|| (vi.op == SsaOp.UNARY_VAL_HELPER && vi.imm == JitA64.H_TO_STR)) {
				knownStr[i] = true;
			}
		}
		// Fixed-point propagation through PHIs, SELECTs, and H_ADD with at least one known-string operand
		var changed = true;
		while (changed) {
			changed = false;
			for (bid in fn.rpo) {
				var blk = fn.blocks[bid];
				for (phi in blk.phis) {
					if (phi.dead || knownStr[phi.id] || phi.args == null || phi.args.length == 0) continue;
					var allStr = true;
					for (a in phi.args) {
						if (a == phi.id) continue;
						if (a < 0 || !knownStr[a]) { allStr = false; break; }
					}
					if (allStr) { knownStr[phi.id] = true; changed = true; }
				}
				for (ins in blk.insts) {
					if (ins.dead || knownStr[ins.id]) continue;
					if (ins.op == SsaOp.SELECT) {
						if (ins.b >= 0 && ins.c >= 0 && knownStr[ins.b] && knownStr[ins.c]) {
							knownStr[ins.id] = true; changed = true;
						}
					} else if (ins.op == SsaOp.BIN_VAL_HELPER && (ins.imm == JitA64.H_ADD || ins.imm == JitA64.H_STR_ADD)) {
						if ((ins.a >= 0 && knownStr[ins.a]) || (ins.b >= 0 && knownStr[ins.b])) {
							knownStr[ins.id] = true; changed = true;
						}
					}
				}
			}
		}
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead || ins.op != SsaOp.BIN_VAL_HELPER || (ins.imm != JitA64.H_STR_ADD && ins.imm != JitA64.H_ADD)) continue;
				var aStr = ins.a >= 0 && knownStr[ins.a];
				var bStr = ins.b >= 0 && knownStr[ins.b];
				if (aStr && bStr) {
					ins.op = SsaOp.STR_ADD_STR;
					ins.imm = 0;
				} else if (aStr && ins.b >= 0 && fn.insts[ins.b].op == SsaOp.BOX_I32) {
					ins.op = SsaOp.STR_ADD_INT;
					ins.b = fn.insts[ins.b].a;
					ins.imm = 0;
				} else if (bStr && ins.a >= 0 && fn.insts[ins.a].op == SsaOp.BOX_I32) {
					ins.op = SsaOp.STR_ADD_INT;
					var s = ins.b;
					ins.b = fn.insts[ins.a].a;
					ins.a = s;
					ins.imm = 1;
				} else if (aStr || bStr) {
					ins.imm = JitA64.H_STR_ADD;
				}
			}
		}
	}

	// BRANCH_BOOL on a constant jumps to its target; blocks no longer reached are dropped, and so are
	// their edges into the blocks that are.
	static function foldConstBranches(fn:SsaFunc) {
		var changed = false;
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			if (b.term != SsaTerm.BRANCH_BOOL || b.termA < 0 || b.termT0 == b.termT1) continue;
			var c = fn.insts[b.termA];
			if (c.op != SsaOp.CONST_I32) continue;
			var keep = c.imm != 0 ? b.termT0 : b.termT1;
			var drop = fn.blocks[c.imm != 0 ? b.termT1 : b.termT0];
			var pi = drop.preds.indexOf(bid);
			if (pi < 0 || drop.id == 0) continue;
			drop.preds.splice(pi, 1);
			for (p in drop.phis) if (p.args != null && p.args.length > pi) p.args.splice(pi, 1);
			b.term = SsaTerm.JUMP;
			b.termA = -1;
			b.termT0 = keep;
			b.termT1 = -1;
			b.succs = [keep];
			changed = true;
		}
		if (!changed) return;
		recomputeRpo(fn);
		for (b in fn.blocks) {
			if (b.rpoIdx < 0) {
				for (p in b.phis) p.dead = true;
				for (ins in b.insts) ins.dead = true;
				b.phis = []; b.insts = []; b.preds = []; b.succs = [];
				b.term = SsaTerm.NONE; b.termA = -1; b.termB = -1;
				continue;
			}
			var i = b.preds.length;
			while (i-- > 0) {
				if (fn.blocks[b.preds[i]].rpoIdx >= 0) continue;
				b.preds.splice(i, 1);
				for (p in b.phis) if (p.args != null && p.args.length > i) p.args.splice(i, 1);
			}
		}
	}

	// A block that only branches on the truthiness of its one phi, possibly negated (what `a && b`,
	// `a || b`, `!x ? y : z` and an inlined call's return leave in a condition) is skipped: each predecessor whose input is a
	// constant, or a boolean its own branch just tested, jumps straight to the known target, and one
	// that jumps there unconditionally branches on its input itself. The phi and the test must have no
	// other use (none in a deopt snapshot either), and no edge may go back in RPO.
	static function threadTruthyPhis(fn:SsaFunc):Bool {
		var any = false;
		for (round in 0...4) {
			var uses:Array<Int> = null; // counted at the first block that could be threaded
			var changed = false;
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				if (!mayThreadTruthy(b)) continue;
				if (uses == null) uses = countUses(fn);
				if (threadTruthyBlock(fn, b, uses)) changed = true;
			}
			if (!changed) break;
			any = true;
			recomputeRpo(fn);
		}
		return any;
	}

	static function countUses(fn:SsaFunc):Array<Int> {
		var n = fn.insts.length;
		var u = SsaArr.ints(n, 0);
		inline function use(id:Int) if (id >= 0 && id < n) u[id]++;
		for (ins in fn.insts) {
			if (ins.dead) continue;
			use(ins.a); use(ins.b); use(ins.c);
			if (ins.args != null) for (x in ins.args) use(x);
		}
		for (b in fn.blocks) { use(b.termA); use(b.termB); }
		for (d in fn.deopts) {
			for (x in d.vals) use(x);
			use(d.fnValId); use(d.ctorThisValId);
			if (d.virtObjs != null) for (vo in d.virtObjs) {
				use(vo.ntValId);
				for (x in vo.fieldVals) use(x);
			}
		}
		return u;
	}

	// threadTruthyBlock's first checks, which change nothing: false where it would return false at once
	static function mayThreadTruthy(b:SsaBlock):Bool {
		if (b.id == 0 || b.rpoIdx < 0 || b.term != SsaTerm.BRANCH_BOOL) return false;
		var t0 = b.termT0, t1 = b.termT1;
		if (t0 < 0 || t1 < 0 || t0 == t1 || t0 == b.id || t1 == b.id) return false;
		var phi:SsaInst = null;
		for (p in b.phis) {
			if (p.dead) continue;
			if (phi != null) return false;
			phi = p;
		}
		return phi != null && phi.args != null && phi.args.length == b.preds.length;
	}

	static function threadTruthyBlock(fn:SsaFunc, b:SsaBlock, uses:Array<Int>):Bool {
		if (b.id == 0 || b.rpoIdx < 0 || b.term != SsaTerm.BRANCH_BOOL) return false;
		var t0 = b.termT0, t1 = b.termT1;
		if (t0 < 0 || t1 < 0 || t0 == t1 || t0 == b.id || t1 == b.id) return false;
		var phi:SsaInst = null;
		for (p in b.phis) {
			if (p.dead) continue;
			if (phi != null) return false;
			phi = p;
		}
		if (phi == null || phi.args == null || phi.args.length != b.preds.length) return false;
		// The block holds TRUTHY(phi) (unless the phi is BOOL), then any number of LNOT_BOOLs of the
		// previous result, ending in the branch's condition; anything else must be an unused BOX_BOOL.
		var boolPhi = phi.rep == SsaRep.BOOL;
		if (!boolPhi && phi.rep != SsaRep.VAL) return false;
		var test:SsaInst = null;
		var last = boolPhi ? phi.id : -1;
		var negate = false;
		for (ins in b.insts) {
			if (ins.dead || ins.op == SsaOp.NOP) continue;
			if (!boolPhi && test == null && ins.op == SsaOp.TRUTHY && ins.a == phi.id) {
				test = ins;
				last = ins.id;
			} else if (last >= 0 && ins.op == SsaOp.LNOT_BOOL && ins.a == last && ins.id < uses.length && uses[last] == 1) {
				last = ins.id;
				negate = !negate;
			} else if (ins.op == SsaOp.BOX_BOOL && ins.id < uses.length && uses[ins.id] == 0) {
				if (ins.a >= 0 && ins.a < uses.length) uses[ins.a]--;
				ins.dead = true;
			} else return false;
		}
		if (last < 0 || b.termA != last || last >= uses.length || uses[last] != 1) return false;
		if (!boolPhi && (test == null || uses[phi.id] != 1)) return false;
		if (boolPhi && uses[phi.id] != 1) return false;
		// The branch's true target when the phi's input is truthy, and when it is not
		if (negate) { var t = t0; t0 = t1; t1 = t; }
		var b0 = fn.blocks[t0], b1 = fn.blocks[t1];
		if (b0.rpoIdx <= b.rpoIdx || b1.rpoIdx <= b.rpoIdx) return false;

		function addEdge(q:SsaBlock, s:SsaBlock) {
			var bi = s.preds.indexOf(b.id);
			s.preds.push(q.id);
			for (p in s.phis) if (!p.dead && p.args != null) p.args.push(p.args[bi]);
		}
		var changed = false;
		var i = b.preds.length;
		while (i-- > 0) {
			var q = fn.blocks[b.preds[i]];
			var x = phi.args[i];
			if (x < 0 || x == phi.id || q.rpoIdx < 0 || q.rpoIdx >= b.rpoIdx) continue;
			var xi = fn.insts[x];
			// The input's truthiness on this edge, if known: 1, 0 or -1
			var k = -1;
			var cond = -1;
			if (boolPhi) {
				if (xi.op == SsaOp.CONST_I32) k = xi.imm != 0 ? 1 : 0 else cond = x;
			} else if (xi.op == SsaOp.CONST_VAL) {
				if (xi.imm64 == Val.TRUE()) k = 1
				else if (xi.imm64 == Val.FALSE() || xi.imm64 == Val.UNDEF() || xi.imm64 == Val.NULL()) k = 0;
			} else if (xi.op == SsaOp.BOX_BOOL && xi.a >= 0) {
				cond = xi.a;
			}
			if (k < 0 && cond >= 0 && q.term == SsaTerm.BRANCH_BOOL && q.termA == cond && q.termT0 != q.termT1) {
				k = q.termT0 == b.id ? 1 : 0;
			}
			if (k >= 0) {
				var s = k == 1 ? b0 : b1;
				if (q.succs.indexOf(s.id) >= 0 || s.rpoIdx <= q.rpoIdx) continue;
				addEdge(q, s);
				q.succs[q.succs.indexOf(b.id)] = s.id;
				if (q.termT0 == b.id) q.termT0 = s.id;
				if (q.termT1 == b.id) q.termT1 = s.id;
			} else if (q.term == SsaTerm.JUMP && q.succs.length == 1) {
				if (b0.rpoIdx <= q.rpoIdx || b1.rpoIdx <= q.rpoIdx) continue;
				if (cond < 0) {
					var t = fn.addInst(q, SsaOp.TRUTHY, test.rep);
					t.a = x;
					t.imm = test.imm;
					t.imm2 = test.imm2;
					t.deoptId = test.deoptId;
					t.inlineDepth = test.inlineDepth;
					cond = t.id;
				}
				addEdge(q, b0);
				addEdge(q, b1);
				q.term = SsaTerm.BRANCH_BOOL;
				q.termA = cond;
				q.termB = -1;
				q.termCmp = 0;
				q.termT0 = t0;
				q.termT1 = t1;
				q.succs = [t0, t1];
			} else continue;
			b.preds.splice(i, 1);
			phi.args.splice(i, 1);
			changed = true;
		}
		if (changed && b.preds.length == 0) {
			for (s in [b0, b1]) {
				var bi = s.preds.indexOf(b.id);
				s.preds.splice(bi, 1);
				for (p in s.phis) if (!p.dead && p.args != null) p.args.splice(bi, 1);
			}
			phi.dead = true;
			for (ins in b.insts) ins.dead = true;
			b.phis = []; b.insts = []; b.succs = []; b.term = SsaTerm.NONE; b.termA = -1;
		}
		return changed;
	}

	static function fuseCmpBranches(fn:SsaFunc) {
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			if (b.term != SsaTerm.BRANCH_BOOL || b.termA < 0) continue;
			var cond = fn.insts[b.termA];
			// 1. Direct CMP_F64 + BRANCH_BOOL -> BRANCH_F64 (BEFORE LNOT flip so LNOT(CMP_F64) stays NaN-exact!)
			if (cond.op == SsaOp.CMP_F64) {
				b.term = SsaTerm.BRANCH_F64;
				b.termCmp = cond.imm;
				b.termA = cond.a;
				b.termB = cond.b;
				continue;
			}
			// 2. Flip BRANCH_BOOL(LNOT_BOOL(x)) -> BRANCH_BOOL(x) with swapped targets
			while (cond.op == SsaOp.LNOT_BOOL && cond.a >= 0 && fn.insts[cond.a].rep == SsaRep.BOOL) {
				var tmp = b.termT0;
				b.termT0 = b.termT1;
				b.termT1 = tmp;
				b.termA = cond.a;
				cond = fn.insts[b.termA];
			}
			// 3. Fuse CMP_I32 -> BRANCH_I32 and CMP_VAL_EQ -> BRANCH_VAL_EQ
			if (cond.op == SsaOp.CMP_I32) {
				b.term = SsaTerm.BRANCH_I32;
				b.termCmp = cond.imm;
				b.termA = cond.a;
				b.termB = cond.b;
			} else if (cond.op == SsaOp.CMP_VAL_EQ) {
				b.term = SsaTerm.BRANCH_VAL_EQ;
				b.termCmp = cond.imm == 1 ? SsaCmp.EQ : SsaCmp.NEQ;
				b.termA = cond.a;
				b.termB = cond.b;
			}
		}
	}

	// An int-or-holey array load (boxing an ELEM_INT element) feeding straight into UNBOX_I32 or
	// TO_I32_TRUNC loads the int instead; the fused op converts the other kinds' values in cold code as
	// that op does, and deopts at the load's own snapshot (taken before the load, so the interpreter
	// re-runs it). The convert must come right after the load in the same block and be its only
	// instruction use. A snapshot that can still be taken and holds the load now gets the fused i32,
	// which the deopt boxes: the same number after UNBOX_I32, so allowed there; not after a truncation.
	static function fuseIntHoleyUnbox(fn:SsaFunc) {
		var n = fn.insts.length;
		var cands:Array<SsaInst> = [];
		for (bid in fn.rpo) {
			var prev:SsaInst = null;
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				if (prev != null && ins.a == prev.id && (ins.op == SsaOp.UNBOX_I32 || ins.op == SsaOp.TO_I32_TRUNC)) cands.push(ins);
				prev = ins.op == SsaOp.LOAD_ARR_INT_HOLEY ? ins : null;
			}
		}
		if (cands.length == 0) return;
		var isCand = SsaArr.bools(n);
		for (c in cands) isCand[c.id] = true;
		// instruction uses
		var uses = SsaArr.ints(n, 0);
		inline function use(id:Int) { if (id >= 0 && id < n) uses[id]++; }
		for (ins in fn.insts) {
			if (ins.dead) continue;
			use(ins.a); use(ins.b); use(ins.c);
			if (ins.args != null) for (a in ins.args) use(a);
		}
		for (bid in fn.rpo) { use(fn.blocks[bid].termA); use(fn.blocks[bid].termB); }
		// snapshots that can still be taken once the candidates are gone
		var live = SsaArr.bools(fn.deopts.length);
		function mark(did:Int) {
			while (did >= 0 && !live[did]) { live[did] = true; did = fn.deopts[did].parentDeoptId; }
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead || isCand[ins.id]) continue;
				mark(ins.deoptId); mark(ins.callPreDeopt); mark(ins.callPostDeopt); mark(SsaOp.excDeoptOf(ins));
			}
			mark(b.termDeopt);
		}
		var snapUses = SsaArr.ints(n, 0);
		inline function snap(id:Int) { if (id >= 0 && id < n) snapUses[id]++; }
		for (di in 0...fn.deopts.length) {
			if (!live[di]) continue;
			var d = fn.deopts[di];
			for (v in d.vals) snap(v);
			snap(d.fnValId);
			snap(d.ctorThisValId);
			if (d.virtObjs != null) for (vo in d.virtObjs) {
				snap(vo.ntValId);
				for (fv in vo.fieldVals) snap(fv);
			}
		}
		var subst:Array<Int> = null;
		for (c in cands) {
			var ld = fn.insts[c.a];
			var trunc = c.op == SsaOp.TO_I32_TRUNC;
			if (uses[ld.id] != 1) continue;
			// the fused value replaces the load in snapshots, which also covers fnValId/ctorThisValId/virtObjs
			if (snapUses[ld.id] > 0 && (trunc || snapUses[ld.id] != countInVals(fn, live, ld.id))) continue;
			ld.op = SsaOp.LOAD_ARR_INT_HOLEY_I32;
			ld.rep = SsaRep.I32;
			ld.imm = trunc ? 1 : 0;
			c.dead = true;
			if (subst == null) subst = SsaArr.ints(n, -1);
			subst[c.id] = ld.id;
		}
		if (subst != null) SsaBuilder.replaceAll(fn, subst);
	}

	static function countInVals(fn:SsaFunc, live:Array<Bool>, id:Int):Int {
		var k = 0;
		for (di in 0...fn.deopts.length) if (live[di]) for (v in fn.deopts[di].vals) if (v == id) k++;
		return k;
	}

	static function elideRedundantHoleChecks(fn:SsaFunc) {
		var n = fn.insts.length;
		var safe = new Array<Bool>();
		safe.resize(n);
		var any = false;
		for (i in 0...n) {
			var ins = fn.insts[i];
			if (!ins.dead && ins.op == SsaOp.LOAD_ARR_HOLEY) { safe[i] = true; any = true; }
			else safe[i] = false;
		}
		if (!any) return;

		inline function markUnsafe(id:Int) { if (id >= 0 && id < n) safe[id] = false; }
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (phi in b.phis) {
				if (phi.dead) continue;
				for (a in phi.args) markUnsafe(a);
			}
			for (ins in b.insts) {
				if (ins.dead) continue;
				var isUnbox = ins.op == SsaOp.UNBOX_F64 || ins.op == SsaOp.UNBOX_I32;
				if (!isUnbox) {
					markUnsafe(ins.a);
					markUnsafe(ins.b);
					markUnsafe(ins.c);
					if (ins.args != null) for (a in ins.args) markUnsafe(a);
				}
			}
			markUnsafe(b.termA);
			markUnsafe(b.termB);
		}
		for (d in fn.deopts) {
			for (v in d.vals) markUnsafe(v);
			markUnsafe(d.fnValId);
			markUnsafe(d.ctorThisValId);
			if (d.virtObjs != null) {
				for (vo in d.virtObjs) {
					markUnsafe(vo.ntValId);
					for (fv in vo.fieldVals) markUnsafe(fv);
				}
			}
		}
		for (i in 0...n) {
			if (safe[i]) {
				fn.insts[i].op = SsaOp.LOAD_ARR_VAL;
				fn.insts[i].deoptId = -1;
			}
		}
	}

	// LOAD_ARR_HOLEY whose only use is the UNBOX_I32 / UNBOX_F64 / TO_I32_TRUNC right after it: the convert
	// already deopts on the hole (it is neither an int nor a double), so the load drops its own test and the
	// convert deopts at the load's snapshot instead (before the load: the interpreter re-runs it and finds the
	// hole). Snapshots holding the load are all taken after the convert succeeded, so they never see the hole.
	static function mergeHoleIntoUnbox(fn:SsaFunc) {
		var n = fn.insts.length;
		var uses:Array<Int> = null;
		for (bid in fn.rpo) {
			var prev:SsaInst = null;
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				if (prev != null && ins.a == prev.id && prev.deoptId >= 0
					&& (ins.op == SsaOp.UNBOX_I32 || ins.op == SsaOp.UNBOX_F64 || ins.op == SsaOp.TO_I32_TRUNC)) {
					if (uses == null) {
						uses = SsaArr.ints(n, 0);
						inline function use(id:Int) if (id >= 0 && id < n) uses[id]++;
						for (b in fn.blocks) {
							if (b.rpoIdx < 0) continue;
							for (p in b.phis) if (!p.dead && p.args != null) for (x in p.args) use(x);
							for (x in b.insts) if (!x.dead) {
								use(x.a); use(x.b); use(x.c);
								if (x.args != null) for (y in x.args) use(y);
							}
							use(b.termA); use(b.termB);
						}
					}
					if (uses[prev.id] == 1) {
						ins.deoptId = prev.deoptId;
						prev.op = SsaOp.LOAD_ARR_VAL;
						prev.deoptId = -1;
					}
				}
				prev = ins.op == SsaOp.LOAD_ARR_HOLEY ? ins : null;
			}
		}
	}

	// ---- Recompute RPO after CFG mutation (preheader insertion) ----
	public static function recomputeRpo(fn:SsaFunc) {
		var nb = fn.blocks.length;
		// iterative DFS over zero-filled arrays: each block is pushed at most once
		var vis:Array<Bool> = [];
		vis.resize(nb);
		var post:Array<Int> = [];
		post.resize(nb);
		var np = 0;
		var stackB:Array<Int> = [];
		stackB.resize(nb);
		var stackI:Array<Int> = [];
		stackI.resize(nb);
		var sp = 1; // stackB[0] = 0, stackI[0] = 0
		vis[0] = true;
		while (sp > 0) {
			var top = sp - 1;
			var u = stackB[top];
			var si = stackI[top];
			var succs = fn.blocks[u].succs;
			if (si < succs.length) {
				stackI[top] = si + 1;
				var v = succs[si];
				if (!vis[v]) {
					vis[v] = true;
					stackB[sp] = v;
					stackI[sp] = 0;
					sp++;
				}
			} else {
				sp--;
				post[np++] = u;
			}
		}
		for (b in fn.blocks) { b.rpoIdx = -1; b.isLoopHeader = false; }
		var rpo:Array<Int> = [];
		rpo.resize(np);
		for (k in 0...np) {
			var bid = post[np - 1 - k];
			fn.blocks[bid].rpoIdx = k;
			rpo[k] = bid;
		}
		fn.rpo = rpo;
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (s in b.succs) if (fn.blocks[s].rpoIdx >= 0 && fn.blocks[s].rpoIdx <= b.rpoIdx) fn.blocks[s].isLoopHeader = true;
		}
	}

	// ---- Cooper-Harvey-Kennedy iterative dominator tree ----
	public static function computeDom(fn:SsaFunc):Array<Int> {
		var nb = fn.blocks.length;
		var idom = SsaArr.ints(nb, -1);
		idom[0] = 0;

		function intersect(b1:Int, b2:Int):Int {
			var f1 = b1, f2 = b2;
			while (f1 != f2) {
				while (fn.blocks[f1].rpoIdx > fn.blocks[f2].rpoIdx) f1 = idom[f1];
				while (fn.blocks[f2].rpoIdx > fn.blocks[f1].rpoIdx) f2 = idom[f2];
			}
			return f1;
		}

		var changed = true;
		var guard = 0;
		while (changed && guard < 64) {
			changed = false;
			guard++;
			for (ri in 1...fn.rpo.length) {
				var b = fn.rpo[ri];
				var preds = fn.blocks[b].preds;
				var newIdom = -1;
				for (p in preds) {
					if (fn.blocks[p].rpoIdx < 0) continue;
					if (idom[p] >= 0) {
						newIdom = newIdom < 0 ? p : intersect(p, newIdom);
					}
				}
				if (newIdom >= 0 && idom[b] != newIdom) {
					idom[b] = newIdom;
					changed = true;
				}
			}
		}
		return idom;
	}

	public static function dominates(idom:Array<Int>, a:Int, b:Int):Bool {
		if (a == b) return true;
		var cur = b;
		var g = 0;
		while (cur != 0 && cur >= 0 && g < 512) {
			cur = idom[cur];
			if (cur == a) return true;
			g++;
		}
		return a == 0 && cur == 0;
	}

	static function findLoops(fn:SsaFunc, idom:Array<Int>):Array<SsaLoop> {
		var hdrBack:Map<Int, Array<Int>> = new Map();
		var dt:SsaDomTree = null; // built at the first retreating edge: a back edge is one
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (s in b.succs) {
				var sr = fn.blocks[s].rpoIdx;
				if (sr < 0 || sr > b.rpoIdx) continue;
				if (dt == null) dt = new SsaDomTree(fn, idom);
				if (dt.dominates(s, bid)) {
					var arr = hdrBack.get(s);
					if (arr == null) { arr = []; hdrBack.set(s, arr); }
					arr.push(bid);
				}
			}
		}
		var loops:Array<SsaLoop> = [];
		var inBody:Array<Int> = null; // loop number + 1 of the body a block was last put in
		var loopNo = 0;
		for (h in hdrBack.keys()) {
			if (inBody == null) inBody = SsaArr.ints(fn.blocks.length, 0);
			var mark = ++loopNo;
			var backs = hdrBack.get(h);
			var body:Map<Int, Bool> = new Map();
			body.set(h, true);
			inBody[h] = mark;
			var work:Array<Int> = [];
			for (u in backs) {
				if (inBody[u] != mark) { body.set(u, true); inBody[u] = mark; work.push(u); }
			}
			var wi = 0;
			while (wi < work.length) {
				var cur = work[wi++];
				for (p in fn.blocks[cur].preds) {
					if (fn.blocks[p].rpoIdx >= 0 && inBody[p] != mark) {
						body.set(p, true);
						inBody[p] = mark;
						work.push(p);
					}
				}
			}
			var bodyList:Array<Int> = [];
			for (bid in fn.rpo) if (inBody[bid] == mark) bodyList.push(bid);
			loops.push(new SsaLoop(h, body, bodyList, backs));
		}
		// Record a dedicated preheader that already exists (as insertPreheaders recognizes one), so
		// loops found again after insertPreheaders changed the CFG keep theirs.
		for (L in loops) {
			var hb = fn.blocks[L.header];
			if (L.header == 0 || hb.preds.length == 0) continue;
			var p = hb.preds[0];
			if (fn.blocks[p].rpoIdx < 0 || L.body.exists(p) || hdrBack.exists(p) || fn.blocks[p].succs.length != 1) continue;
			var outside = 0;
			for (q in hb.preds) if (fn.blocks[q].rpoIdx >= 0 && !L.body.exists(q)) outside++;
			if (outside == 1) L.preheader = p;
		}
		// Sort innermost first (smallest body first)
		loops.sort((a, b) -> a.bodyList.length - b.bodyList.length);
		return loops;
	}

	// ---- Insert dedicated preheader blocks for natural loops (h != 0) ----
	static function insertPreheaders(fn:SsaFunc, loops:Array<SsaLoop>):Bool {
		var mutated = false;
		var headerSet:Map<Int, Bool> = new Map();
		for (L in loops) headerSet.set(L.header, true);

		for (L in loops) {
			var h = L.header;
			if (h == 0) continue; // entry block cannot have a preheader before block 0
			var hb = fn.blocks[h];
			var outPreds:Array<Int> = [];
			var inPreds:Array<Int> = [];
			var outIdx:Array<Int> = [];
			var inIdx:Array<Int> = [];
			for (pi in 0...hb.preds.length) {
				var p = hb.preds[pi];
				if (fn.blocks[p].rpoIdx < 0) continue;
				if (L.body.exists(p)) { inPreds.push(p); inIdx.push(pi); }
				else { outPreds.push(p); outIdx.push(pi); }
			}
			if (outPreds.length == 0) continue;
			// Already a clean dedicated preheader at preds[0]?
			if (outPreds.length == 1 && outIdx[0] == 0) {
				var op = fn.blocks[outPreds[0]];
				if (op.succs.length == 1 && !headerSet.exists(op.id)) {
					L.preheader = op.id;
					continue;
				}
			}

			// Create new preheader block `ph`
			var phId = fn.blocks.length;
			var ph = new SsaBlock(phId, hb.startPc, hb.startPc);
			ph.inTry = hb.inTry;
			ph.term = SsaTerm.JUMP;
			ph.termT0 = h;
			ph.succs = [h];
			ph.preds = outPreds.copy();
			fn.blocks.push(ph);

			// Redirect all outPreds edges h -> ph
			for (opId in outPreds) {
				var op = fn.blocks[opId];
				if (op.termT0 == h) op.termT0 = phId;
				if (op.termT1 == h) op.termT1 = phId;
				for (si in 0...op.succs.length) if (op.succs[si] == h) op.succs[si] = phId;
			}

			// Rebuild hb.preds as [phId, ...inPreds] and rewrite hb.phis!
			hb.preds = [phId];
			for (ip in inPreds) hb.preds.push(ip);

			for (phi in hb.phis) {
				if (phi.dead) continue;
				var preVal:Int;
				if (outIdx.length == 1) {
					preVal = phi.args[outIdx[0]];
				} else {
					var phPhi = fn.addInst(ph, SsaOp.PHI, phi.rep);
					phPhi.args = [for (oi in outIdx) phi.args[oi]];
					preVal = phPhi.id;
				}
				var newArgs:Array<Int> = [preVal];
				for (ii in inIdx) newArgs.push(phi.args[ii]);
				phi.args = newArgs;
			}

			// Add ph to any enclosing outer loop bodies that contain `h`
			for (other in loops) {
				if (other != L && other.body.exists(h)) {
					other.body.set(phId, true);
					other.bodyList.push(phId);
				}
			}
			L.preheader = phId;
			mutated = true;
		}
		return mutated;
	}

	// ---- Compute memory/effect kill summary for a loop ----
	static function analyzeLoopKills(fn:SsaFunc, L:SsaLoop) {
		L.killMask = 0;
		L.writtenSlots = new Map();
		L.writtenShapeSlots = new Map();
		L.writtenAnyShapeSlots = new Map();
		for (bid in L.bodyList) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				switch ins.op {
					case SsaOp.STORE_SLOT:
						L.writtenSlots.set(ins.imm, true);
						var base = ins.a >= 0 ? fn.insts[ins.a] : null;
						if (base != null && base.op == SsaOp.GUARD_OBJ_SHAPE) {
							L.writtenShapeSlots.set(base.imm + ":" + ins.imm, true);
						} else {
							L.writtenAnyShapeSlots.set(ins.imm, true);
						}
						if (ins.imm2 > 0) L.killMask |= KILL_SHAPE;
					case SsaOp.ARR_PUSH_FAST | SsaOp.ARR_POP_FAST:
						L.killMask |= KILL_ARR_META;
					case SsaOp.GUARD_BOUNDS:
						if (ins.imm == 1) L.killMask |= KILL_ARR_META;
					case SsaOp.STORE_GLOB:
						L.killMask |= KILL_GLOB;
					case SsaOp.STORE_UPVAL | SsaOp.STORE_CELL:
						// (cells and upvals share one class: a cell made here can be an inlined closure's upval)
						L.killMask |= KILL_UPVAL;
					case SsaOp.STORE_ARR_I32 | SsaOp.STORE_ARR_F64 | SsaOp.STORE_ARR_VAL | SsaOp.STORE_ARR_INT_HOLEY | SsaOp.STORE_ARR_I32_HOLEY:
						// Packed array element stores do NOT mutate arr.len, arr.data, shapes, or object slots!
					case SsaOp.NEW_OBJ_H | SsaOp.NEW_ARR_H | SsaOp.ALLOC_CTOR_OBJ | SsaOp.NEW_CELL_H | SsaOp.CLOSURE_H:
						// Allocation does not mutate existing objects/arrays/globals!
					case _:
						if (SsaOp.isCall(ins.op)) {
							L.killMask |= KILL_SHAPE | KILL_ARR_META | KILL_GLOB | KILL_ANY_SLOT | KILL_UPVAL;
							if (unanchoredKill(ins)) L.killMask |= KILL_DEPS;
							if (canInvalidate(ins.op)) L.killMask |= KILL_CALLS;
						}
				}
			}
		}
	}

	// ---- Build sound preheader deopt snapshot for loop header `h` ----
	static function buildPreheaderDeopt(fn:SsaFunc, L:SsaLoop):Int {
		var hb = fn.blocks[L.header];
		if (hb.entryDeoptId < 0) return -1;
		var hd = fn.deopts[hb.entryDeoptId];
		var hdProto = (hd.protoId >= 0 && hd.protoId < Ir.protos.length) ? Ir.protos[hd.protoId] : fn.p;
		if (hdProto.hasDeoptedPc(hd.pc)) return -1;
		// Map each phi in hb.phis -> its preheader incoming arg (args[0] since ph is hb.preds[0])
		var phiPre:Map<Int, Int> = new Map();
		for (phi in hb.phis) {
			if (!phi.dead && phi.args != null && phi.args.length > 0) {
				phiPre.set(phi.id, phi.args[0]);
			}
		}
		// Map a header value to its preheader value; every value MUST be defined outside L (strictly before ph)!
		// -2 and below name scalar-replaced objects (rebuilt from virtObjs), which carry no value of their own.
		function mapPre(vid:Int):Int {
			var mv = vid;
			if (mv <= -2 && hd.virtObjs != null) return mv;
			if (mv >= 0) {
				var ins0 = fn.insts[mv];
				if ((ins0.op == SsaOp.BOX_I32 || ins0.op == SsaOp.BOX_F64 || ins0.op == SsaOp.BOX_BOOL) && phiPre.exists(ins0.a)) {
					mv = phiPre.get(ins0.a);
				} else if (phiPre.exists(mv)) {
					mv = phiPre.get(mv);
				}
			}
			if (mv < 0 || fn.insts[mv].dead || L.body.exists(fn.insts[mv].blk)) return -1;
			return mv;
		}
		var newVals:Array<Int> = [];
		for (vid in hd.vals) {
			var mv = mapPre(vid);
			if (mv == -1) return -1;
			newVals.push(mv);
		}
		var newVos:Array<SsaVirtObj> = null;
		if (hd.virtObjs != null) {
			newVos = [];
			for (vo in hd.virtObjs) {
				var nt = vo.ntValId;
				if (nt >= 0) { nt = mapPre(nt); if (nt == -1) return -1; }
				var fv:Array<Int> = [];
				for (f in vo.fieldVals) {
					var mf = mapPre(f);
					if (mf == -1) return -1;
					fv.push(mf);
				}
				newVos.push(new SsaVirtObj(vo.matId, vo.deoptSlotIdx, vo.isCtor, nt, vo.shapePtr, vo.shapeId, fv));
			}
		}
		var ndId = fn.addDeopt(hd.pc, hd.vregs.copy(), newVals);
		var nd = fn.deopts[ndId];
		nd.protoId = hd.protoId;
		nd.fnValId = hd.fnValId;
		nd.parentDeoptId = hd.parentDeoptId;
		nd.retVreg = hd.retVreg;
		nd.isCtor = hd.isCtor;
		nd.ctorThisValId = hd.ctorThisValId;
		nd.virtObjs = newVos;
		return ndId;
	}

	static function unboxLoopPhis(fn:SsaFunc, loops:Array<SsaLoop>) {
		for (L in loops) {
			if (L.preheader < 0) continue;
			var hb = fn.blocks[L.header];
			if (hb.preds.length != 2 || hb.preds[0] != L.preheader || hb.phis.length == 0) continue;

			var cands:Array<{phi:SsaInst, wantI32:Bool, initV:Int, backU:Int}> = [];
			for (phi in hb.phis) {
				if (phi.dead || phi.rep != SsaRep.VAL || phi.args == null || phi.args.length != 2) continue;
				var initV = phi.args[0];
				var backV = phi.args[1];
				if (initV < 0 || backV < 0 || initV == phi.id || backV == phi.id) continue;
				if (L.body.exists(fn.insts[initV].blk)) continue;
				var bi = fn.insts[backV];
				var wantI32 = bi.op == SsaOp.BOX_I32;
				var wantF64 = bi.op == SsaOp.BOX_F64;
				if (!wantI32 && !wantF64) continue;
				if (bi.a < 0) continue;

				// Require at least one matching UNBOX inside L.body (and no conflicting UNBOX_F64 for I32)
				var hasMatch = false;
				var hasConflict = false;
				for (bid in L.bodyList) {
					for (ins in fn.blocks[bid].insts) {
						if (ins.dead || ins.a != phi.id) continue;
						if (wantI32) {
							if (ins.op == SsaOp.UNBOX_I32) hasMatch = true;
							else if (ins.op == SsaOp.UNBOX_F64) { hasConflict = true; break; }
						} else {
							if (ins.op == SsaOp.UNBOX_F64) hasMatch = true;
						}
					}
					if (hasConflict) break;
				}
				if (hasMatch && !hasConflict) {
					cands.push({phi: phi, wantI32: wantI32, initV: initV, backU: bi.a});
				}
			}
			if (cands.length == 0) continue;

			var phDeoptId = buildPreheaderDeopt(fn, L);
			if (phDeoptId < 0) continue;
			var ph = fn.blocks[L.preheader];
			var mutated:Map<Int, Bool> = new Map();
			for (c in cands) {
				var initIns = fn.insts[c.initV];
				var initU:Int;
				if (initIns.op == (c.wantI32 ? SsaOp.BOX_I32 : SsaOp.BOX_F64)) {
					initU = initIns.a;
				} else {
					var u = fn.addInst(ph, c.wantI32 ? SsaOp.UNBOX_I32 : SsaOp.UNBOX_F64, c.wantI32 ? SsaRep.I32 : SsaRep.F64);
					u.a = c.initV;
					u.deoptId = phDeoptId;
					initU = u.id;
				}
				var uphi = fn.addInst(hb, SsaOp.PHI, c.wantI32 ? SsaRep.I32 : SsaRep.F64);
				uphi.args = [initU, c.backU];
				// Mutate old VAL phi into BOX_I32/BOX_F64(uphi) at top of hb.insts
				c.phi.op = c.wantI32 ? SsaOp.BOX_I32 : SsaOp.BOX_F64;
				c.phi.a = uphi.id;
				c.phi.args = null;
				hb.insts.unshift(c.phi);
				mutated.set(c.phi.id, true);
			}
			var keepPhis:Array<SsaInst> = [];
			for (p in hb.phis) if (!mutated.exists(p.id)) keepPhis.push(p);
			hb.phis = keepPhis;
		}
	}

	static function sinkLoopHeaderBoxes(fn:SsaFunc, idom:Array<Int>, loops:Array<SsaLoop>) {
		for (L in loops) {
			var toSink:Array<{ins:SsaInst, srcBlk:Int, dstBlk:Int}> = [];
			for (lbid in L.body.keys()) {
				var lb = fn.blocks[lbid];
				for (ins in lb.insts) {
					if (ins.dead || (ins.op != SsaOp.BOX_I32 && ins.op != SsaOp.BOX_F64 && ins.op != SsaOp.BOX_BOOL) || ins.a < 0) continue;
					// Check all real uses (insts, phis, terminators): must have >= 1 use, ALL outside L.body!
					var useBlks:Array<Int> = [];
					var inLoopUse = false;
					for (bid in fn.rpo) {
						var b = fn.blocks[bid];
						for (phi in b.phis) {
							if (phi.dead || phi.args == null) continue;
							for (pi in 0...phi.args.length) {
								if (phi.args[pi] == ins.id) {
									var predBid = b.preds[pi];
									if (L.body.exists(predBid)) { inLoopUse = true; break; }
									if (useBlks.indexOf(predBid) < 0) useBlks.push(predBid);
								}
							}
							if (inLoopUse) break;
						}
						if (inLoopUse) break;
						for (ui in b.insts) {
							if (ui.dead) continue;
							if (ui.a == ins.id || ui.b == ins.id || ui.c == ins.id || (ui.args != null && ui.args.indexOf(ins.id) >= 0)) {
								if (L.body.exists(bid)) { inLoopUse = true; break; }
								if (useBlks.indexOf(bid) < 0) useBlks.push(bid);
							}
						}
						if (inLoopUse) break;
						if (b.termA == ins.id || b.termB == ins.id) {
							if (L.body.exists(bid)) { inLoopUse = true; break; }
							if (useBlks.indexOf(bid) < 0) useBlks.push(bid);
						}
					}
					if (inLoopUse || useBlks.length == 0) continue;
					// Find a single outside-loop block (in useBlks) that dominates all useBlks and is dominated by ins.blk
					var target = useBlks[0];
					for (ub in useBlks) {
						if (dominates(idom, ub, target)) target = ub;
					}
					var allDom = !L.body.exists(target) && dominates(idom, lbid, target);
					if (allDom) {
						for (ub in useBlks) if (!dominates(idom, target, ub)) { allDom = false; break; }
					}
					if (allDom) toSink.push({ins: ins, srcBlk: lbid, dstBlk: target});
				}
			}
			if (toSink.length == 0) continue;
			var sunkMap:Map<Int, Int> = new Map();
			var touchedBlks:Map<Int, Bool> = new Map();
			for (s in toSink) {
				sunkMap.set(s.ins.id, s.ins.a);
				touchedBlks.set(s.srcBlk, true);
				s.ins.blk = s.dstBlk;
				fn.blocks[s.dstBlk].insts.unshift(s.ins);
			}
			// Unwrap sunk BOXes from deopt snapshots (storeDeoptVal natively boxes I32/F64/BOOL!)
			for (d in fn.deopts) {
				for (k in 0...d.vals.length) {
					if (sunkMap.exists(d.vals[k])) d.vals[k] = sunkMap.get(d.vals[k]);
				}
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					for (k in 0...vo.fieldVals.length) {
						if (sunkMap.exists(vo.fieldVals[k])) vo.fieldVals[k] = sunkMap.get(vo.fieldVals[k]);
					}
				}
			}
			for (sbid in touchedBlks.keys()) {
				var sb = fn.blocks[sbid];
				var keep:Array<SsaInst> = [];
				for (ins in sb.insts) if (!sunkMap.exists(ins.id)) keep.push(ins);
				sb.insts = keep;
			}
		}
	}

	static function runRangeNarrow(fn:SsaFunc, idom:Array<Int>) {
		var nv = fn.insts.length;
		// A strict GUARD_BOUNDS(x, len) proves 0 <= x < len wherever it dominates: operands read there get that range
		var bounded:Map<Int, Array<SsaInst>> = null;
		var pos:Array<Int> = null;
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.GUARD_BOUNDS && ins.imm == 0 && ins.a >= 0 && ins.b >= 0) {
					if (bounded == null) { bounded = new Map(); pos = SsaArr.ints(nv, 0); }
					if (!bounded.exists(ins.a)) bounded.set(ins.a, []);
					bounded.get(ins.a).push(ins);
				}
			}
		}
		if (bounded != null) for (bid in fn.rpo) {
			var k = 0;
			for (ins in fn.blocks[bid].insts) pos[ins.id] = k++;
		}
		// Computed only for a multiply whose range fits and that could still give -0
		var negZeroObs:Array<Bool> = null;
		function computeNegZeroObs() {
			negZeroObs = SsaArr.bools(nv);
			// Which I32 values may have to tell -0 from +0 (an int32 0 stands for both): a use that is not a
			// bitwise op, comparison or int branch; a phi; a deopt snapshot whose register later code can
			// still read without truncating (SsaBuilder.zeroSignObs); or +, -, * and boxing whose result does.
						for (d in fn.deopts) {
				var dp = d.protoId >= 0 && d.protoId < Ir.protos.length ? Ir.protos[d.protoId] : (d.protoId < 0 ? fn.p : null);
				var zo:Array<Int> = null;
				var zw = 0;
				if (dp != null && (dp == fn.p || dp.id == d.protoId) && d.vregs != null && d.vregs.length == d.vals.length
					&& d.pc >= 0 && d.pc <= dp.insLen) {
					zo = SsaBuilder.zeroSignObs(dp);
					zw = SsaBuilder.regWords(dp);
				}
				for (i in 0...d.vals.length) {
					var dv = d.vals[i];
					if (dv < 0 || dv >= nv) continue;
					var vr = zo != null ? d.vregs[i] : -1;
					if (vr >= 0 && vr < dp.numRegs && !SsaBuilder.bitAt(zo, zw, d.pc, vr)) continue;
					negZeroObs[dv] = true;
				}
				if (d.fnValId >= 0 && d.fnValId < nv) negZeroObs[d.fnValId] = true;
				if (d.ctorThisValId >= 0 && d.ctorThisValId < nv) negZeroObs[d.ctorThisValId] = true;
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					if (vo.ntValId >= 0 && vo.ntValId < nv) negZeroObs[vo.ntValId] = true;
					for (fv in vo.fieldVals) if (fv >= 0 && fv < nv) negZeroObs[fv] = true;
				}
			}
			inline function passesSign(op:Int):Bool {
				return op == SsaOp.ADD_I32 || op == SsaOp.ADD_I32_OVF || op == SsaOp.SUB_I32 || op == SsaOp.SUB_I32_OVF
					|| op == SsaOp.MUL_I32 || op == SsaOp.MUL_I32_OVF || op == SsaOp.BOX_I32 || op == SsaOp.MOV;
			}
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				for (phi in b.phis) if (!phi.dead && phi.args != null) for (a in phi.args) if (a >= 0) negZeroObs[a] = true;
				for (ins in b.insts) {
					if (ins.dead) continue;
					var safeOp = ins.op == SsaOp.BAND_I32 || ins.op == SsaOp.BOR_I32 || ins.op == SsaOp.BXOR_I32
						|| ins.op == SsaOp.SHL_I32 || ins.op == SsaOp.SAR_I32 || ins.op == SsaOp.CMP_I32 || passesSign(ins.op);
					if (!safeOp) {
						if (ins.a >= 0) negZeroObs[ins.a] = true;
						if (ins.b >= 0) negZeroObs[ins.b] = true;
						if (ins.c >= 0) negZeroObs[ins.c] = true;
						if (ins.args != null) for (a in ins.args) if (a >= 0) negZeroObs[a] = true;
					}
				}
				if (b.term != SsaTerm.BRANCH_I32) {
					if (b.termA >= 0) negZeroObs[b.termA] = true;
					if (b.termB >= 0) negZeroObs[b.termB] = true;
				}
			}
			// +, -, * and boxing pass an observed sign on to their operands
			var spread = true;
			while (spread) {
				spread = false;
				var ri = fn.rpo.length;
				while (ri-- > 0) {
					var b = fn.blocks[fn.rpo[ri]];
					var k = b.insts.length;
					while (k-- > 0) {
						var ins = b.insts[k];
						if (ins.dead || !negZeroObs[ins.id] || !passesSign(ins.op)) continue;
						if (ins.a >= 0 && !negZeroObs[ins.a]) { negZeroObs[ins.a] = true; spread = true; }
						if (ins.b >= 0 && !negZeroObs[ins.b]) { negZeroObs[ins.b] = true; spread = true; }
					}
				}
			}
		}

		var mayNegZero:Array<SsaInst> = [];
		var ovfMuls:Array<SsaInst> = [];
		var minV = [for (_ in 0...nv) -2147483648.0];
		var maxV = [for (_ in 0...nv) 2147483647.0];
		var at:SsaInst = null;
		function rlo(x:Int):Float {
			var r = minV[x];
			if (bounded != null && bounded.exists(x)) for (g in bounded.get(x))
				if (g.blk == at.blk ? pos[g.id] < pos[at.id] : dominates(idom, g.blk, at.blk)) { if (r < 0.0) r = 0.0; break; }
			return r;
		}
		function rhi(x:Int):Float {
			var r = maxV[x];
			if (bounded != null && bounded.exists(x)) for (g in bounded.get(x))
				if (g.blk == at.blk ? pos[g.id] < pos[at.id] : dominates(idom, g.blk, at.blk)) r = Math.min(r, maxV[g.b] - 1.0);
			return r;
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				var id = ins.id;
				switch (ins.op) {
					case SsaOp.CONST_I32:
						minV[id] = ins.imm;
						maxV[id] = ins.imm;
					case SsaOp.LOAD_ARR_LEN:
						minV[id] = 0.0;
						maxV[id] = 2147483647.0;
					case SsaOp.MOV:
						if (ins.a >= 0) { minV[id] = minV[ins.a]; maxV[id] = maxV[ins.a]; }
					case SsaOp.SELECT:
						if (ins.b >= 0 && ins.c >= 0) {
							minV[id] = Math.min(minV[ins.b], minV[ins.c]);
							maxV[id] = Math.max(maxV[ins.b], maxV[ins.c]);
						}
					case SsaOp.BAND_I32:
						var mnA = minV[ins.a], mxA = maxV[ins.a], mnB = minV[ins.b], mxB = maxV[ins.b];
						if (mnA >= 0.0 && mnB >= 0.0) { minV[id] = 0.0; maxV[id] = Math.min(mxA, mxB); }
						else if (mnB >= 0.0) { minV[id] = 0.0; maxV[id] = mxB; }
						else if (mnA >= 0.0) { minV[id] = 0.0; maxV[id] = mxA; }
					case SsaOp.SAR_I32:
						if (ins.b >= 0 && fn.insts[ins.b].op == SsaOp.CONST_I32) {
							var k = fn.insts[ins.b].imm & 31;
							var div = Math.pow(2, k);
							minV[id] = Math.floor(minV[ins.a] / div);
							maxV[id] = Math.floor(maxV[ins.a] / div);
						}
					case SsaOp.SHL_I32:
						if (ins.b >= 0 && fn.insts[ins.b].op == SsaOp.CONST_I32) {
							var k = fn.insts[ins.b].imm & 31;
							var scale = Math.pow(2, k);
							var lo = minV[ins.a] * scale;
							var hi = maxV[ins.a] * scale;
							if (lo >= -2147483648.0 && hi <= 2147483647.0) { minV[id] = lo; maxV[id] = hi; }
						}
					case SsaOp.ADD_I32 | SsaOp.ADD_I32_OVF:
						at = ins;
						var lo = rlo(ins.a) + rlo(ins.b);
						var hi = rhi(ins.a) + rhi(ins.b);
						if (lo >= -2147483648.0 && hi <= 2147483647.0) {
							if (ins.op == SsaOp.ADD_I32_OVF) { ins.op = SsaOp.ADD_I32; ins.deoptId = -1; }
							minV[id] = lo; maxV[id] = hi;
						}
					case SsaOp.SUB_I32 | SsaOp.SUB_I32_OVF:
						at = ins;
						var lo = rlo(ins.a) - rhi(ins.b);
						var hi = rhi(ins.a) - rlo(ins.b);
						if (lo >= -2147483648.0 && hi <= 2147483647.0) {
							if (ins.op == SsaOp.SUB_I32_OVF) { ins.op = SsaOp.SUB_I32; ins.deoptId = -1; }
							minV[id] = lo; maxV[id] = hi;
						}
					case SsaOp.MUL_I32 | SsaOp.MUL_I32_OVF:
						at = ins;
						var mnA = rlo(ins.a), mxA = rhi(ins.a), mnB = rlo(ins.b), mxB = rhi(ins.b);
						var p0 = mnA * mnB, p1 = mnA * mxB, p2 = mxA * mnB, p3 = mxA * mxB;
						var lo = Math.min(Math.min(p0, p1), Math.min(p2, p3));
						var hi = Math.max(Math.max(p0, p1), Math.max(p2, p3));
						if (lo >= -2147483648.0 && hi <= 2147483647.0) {
							var noNegZero = (mnA >= 0.0 && mnB >= 0.0) || (mnA > 0.0 && mxB < 0.0)
								|| (mxA < 0.0 && mnB > 0.0) || (mxA < 0.0 && mxB < 0.0);
							if (ins.op == SsaOp.MUL_I32_OVF && noNegZero) { ins.op = SsaOp.MUL_I32; ins.deoptId = -1; }
							else if (ins.op == SsaOp.MUL_I32_OVF) mayNegZero.push(ins);
							minV[id] = lo; maxV[id] = hi;
						} else if (ins.op == SsaOp.MUL_I32_OVF) {
							// keeps its overflow check; the -0 check goes if no -0 can come out or none is observed
							// (-0 needs one side 0 and the other negative)
							if ((mnA > 0.0 || mxA < 0.0 || mnB >= 0.0) && (mnB > 0.0 || mxB < 0.0 || mnA >= 0.0)) ins.imm2 = 1;
							else ovfMuls.push(ins);
						}
					case SsaOp.MIN_I32:
						minV[id] = Math.min(minV[ins.a], minV[ins.b]);
						maxV[id] = Math.min(maxV[ins.a], maxV[ins.b]);
					case SsaOp.MAX_I32:
						minV[id] = Math.max(minV[ins.a], minV[ins.b]);
						maxV[id] = Math.max(maxV[ins.a], maxV[ins.b]);
					default:
				}
			}
		}
		if (mayNegZero.length == 0 && ovfMuls.length == 0) return;
		computeNegZeroObs();
		for (ins in mayNegZero) if (!negZeroObs[ins.id]) { ins.op = SsaOp.MUL_I32; ins.deoptId = -1; }
		for (ins in ovfMuls) if (!negZeroObs[ins.id]) ins.imm2 = 1;
	}

	// ---- LICM: hoist loop-invariant ops & guards into dedicated preheader ----
	static function runLicm(fn:SsaFunc, idom:Array<Int>, loops:Array<SsaLoop>) {
		for (L in loops) {
			analyzeLoopKills(fn, L);
			// Find dedicated preheader (hb.preds[0] when not in L.body and unique succ == header)
			var h = L.header;
			if (h == 0) continue;
			var hb = fn.blocks[h];
			if (hb.preds.length == 0) continue;
			var phId = hb.preds[0];
			if (L.body.exists(phId) || fn.blocks[phId].succs.length != 1) continue;
			L.preheader = phId;
			var ph = fn.blocks[phId];

			// Identify blocks that are safe to hoist guarding ops from:
			// `h` itself, plus the unique loop-body successor of `h` if `h` is a standard header-exit branch!
			var safeGuardBlk:Map<Int, Bool> = new Map();
			safeGuardBlk.set(h, true);
			var cur = h;
			var hops = 0;
			while (hops < 12) {
				var curB = fn.blocks[cur];
				if (curB.succs.length == 1) {
					var nxt = curB.succs[0];
					if (L.body.exists(nxt) && fn.blocks[nxt].preds.length == 1 && !safeGuardBlk.exists(nxt)) {
						safeGuardBlk.set(nxt, true);
						cur = nxt;
						hops++;
						continue;
					}
				} else if (curB.succs.length == 2) {
					var s0In = L.body.exists(curB.succs[0]);
					var s1In = L.body.exists(curB.succs[1]);
					var bodyIn = (s0In && !s1In) ? curB.succs[0] : ((s1In && !s0In) ? curB.succs[1] : -1);
					if (bodyIn >= 0 && !safeGuardBlk.exists(bodyIn)) {
						safeGuardBlk.set(bodyIn, true);
						cur = bodyIn;
						hops++;
						continue;
					}
				}
				break;
			}

			// Track values explicitly null/type-checked inside the loop so we never hoist a guard past a null check!
			var checkedVals:Map<Int, Bool> = new Map();
			for (bid in L.bodyList) {
				var b = fn.blocks[bid];
				for (ins in b.insts) {
					if (ins.dead) continue;
					if (ins.op == SsaOp.IS_NULLISH || ins.op == SsaOp.IS_NULL || ins.op == SsaOp.IS_UNDEF || ins.op == SsaOp.TRUTHY) {
						if (ins.a >= 0) checkedVals.set(ins.a, true);
					}
				}
				if (b.term == SsaTerm.BRANCH_VAL_EQ) {
					if (b.termA >= 0) checkedVals.set(b.termA, true);
					if (b.termB >= 0) checkedVals.set(b.termB, true);
				}
			}

			var phDeoptId = -2; // lazily built only if a guarding op is actually hoisted!

			function isInv(vid:Int):Bool {
				if (vid < 0) return true;
				var ins0 = fn.insts[vid];
				return !L.body.exists(ins0.blk);
			}

			var changed = true;
			var iter = 0;
			while (changed && iter < 8) {
				changed = false;
				iter++;
				for (bid in L.bodyList) {
					var b = fn.blocks[bid];
					var canHoistGuard = safeGuardBlk.exists(bid);
					var keep:Array<SsaInst> = [];
					var depsMark = false; // a place the cell is relied on precedes the next instruction kept
					for (ins in b.insts) {
						if (ins.dead) {
							if (depsHoistedN > 0 && depsHoistedAt.remove(ins.id)) depsMark = true;
							continue;
						}
						var op = ins.op;
						var needsGuardDeopt = false;
						var eligible = false;

						switch op {
							case SsaOp.CONST_I32 | SsaOp.CONST_F64 | SsaOp.CONST_VAL
								| SsaOp.ADD_I32 | SsaOp.SUB_I32 | SsaOp.MUL_I32
								| SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32 | SsaOp.SHL_I32 | SsaOp.SAR_I32 | SsaOp.BNOT_I32 | SsaOp.USHR_I32
								| SsaOp.ADD_F64 | SsaOp.SUB_F64 | SsaOp.MUL_F64 | SsaOp.DIV_F64 | SsaOp.NEG_F64 | SsaOp.SQRT_F64 | SsaOp.ABS_F64 | SsaOp.FLOOR_F64
								| SsaOp.I32_TO_F64 | SsaOp.BOX_I32 | SsaOp.BOX_F64 | SsaOp.BOX_BOOL
								| SsaOp.CMP_I32 | SsaOp.CMP_F64 | SsaOp.IS_NULLISH | SsaOp.IS_UNDEF | SsaOp.IS_NULL | SsaOp.LNOT_BOOL:
								eligible = true;

							case SsaOp.UNBOX_I32 | SsaOp.UNBOX_F64 | SsaOp.TO_I32_TRUNC:
								eligible = canHoistGuard || !checkedVals.exists(ins.a);
								needsGuardDeopt = true;

							case SsaOp.ADD_I32_OVF | SsaOp.SUB_I32_OVF
								| SsaOp.MUL_I32_OVF | SsaOp.NEG_I32_OVF | SsaOp.DIV_I32 | SsaOp.MOD_I32_POS | SsaOp.MOD_U32:
								eligible = canHoistGuard;
								needsGuardDeopt = true;

							case SsaOp.GUARD_OBJ_SHAPE | SsaOp.GUARD_OBJ_SHAPES | SsaOp.GUARD_SLOT | SsaOp.GUARD_FN_PID | SsaOp.GUARD_CTOR_SHAPE
								| SsaOp.GUARD_FN_PROPS_SHAPE | SsaOp.LOAD_FN_PROTO
								| SsaOp.GUARD_PROTO_OBJ | SsaOp.GUARD_FN_PLAIN | SsaOp.GUARD_ARR_PLAIN:
								eligible = (canHoistGuard || !checkedVals.exists(ins.a)) && (L.killMask & KILL_SHAPE) == 0;
								needsGuardDeopt = true;

							case SsaOp.GUARD_STR | SsaOp.GUARD_NUM:
								eligible = canHoistGuard || !checkedVals.exists(ins.a);
								needsGuardDeopt = true;

							case SsaOp.INSTANCEOF_FAST:
								eligible = canHoistGuard && (L.killMask & KILL_SHAPE) == 0;
								needsGuardDeopt = true;

							case SsaOp.GET_PROP_POLY:
								// imm2 2: valid only below the shape dispatch that proved ins.sids
								eligible = ins.imm2 != 2 && (canHoistGuard || !checkedVals.exists(ins.a)) && (L.killMask & (KILL_SHAPE | KILL_ANY_SLOT)) == 0;
								if (eligible) {
									var ip = ins.icProto != null ? ins.icProto : fn.p;
									var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
									var cnt = Mem.getI32(ic, Val.PIC_COUNT);
									if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
									for (w in 0...cnt) {
										var wsl = Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE + 4);
										if (wsl >= 0 && L.writtenSlots.exists(wsl)) { eligible = false; break; }
									}
								}
								needsGuardDeopt = true;

							case SsaOp.GUARD_EPOCH:
								eligible = (L.killMask & KILL_SHAPE) == 0;
								needsGuardDeopt = true;

							case SsaOp.GUARD_DEPS:
								eligible = (L.killMask & KILL_DEPS) == 0;
								needsGuardDeopt = true;

							case SsaOp.GUARD_ARR:
								eligible = (canHoistGuard || !checkedVals.exists(ins.a)) && (L.killMask & KILL_ARR_META) == 0;
								needsGuardDeopt = true;

							case SsaOp.LOAD_ARR_LEN | SsaOp.LOAD_ARR_DATA:
								eligible = (L.killMask & KILL_ARR_META) == 0;

							case SsaOp.LOAD_SLOT:
								if ((L.killMask & KILL_ANY_SLOT) == 0) {
									if (!L.writtenSlots.exists(ins.imm)) {
										eligible = true;
									} else if ((L.killMask & KILL_SHAPE) == 0 && !L.writtenAnyShapeSlots.exists(ins.imm)) {
										var base = ins.a >= 0 ? fn.insts[ins.a] : null;
										if (base != null && base.op == SsaOp.GUARD_OBJ_SHAPE && !L.writtenShapeSlots.exists(base.imm + ":" + ins.imm)) {
											eligible = true;
										}
									}
								}

							case SsaOp.LOAD_GLOB:
								if (ins.imm2 == 1) {
									eligible = (L.killMask & KILL_GLOB) == 0;
								} else {
									eligible = canHoistGuard && (L.killMask & KILL_GLOB) == 0;
									needsGuardDeopt = true;
								}

							case SsaOp.LOAD_UPVAL:
								eligible = ins.a < 0 && (L.killMask & KILL_UPVAL) == 0;

							case SsaOp.LOAD_CELL:
								eligible = (L.killMask & KILL_UPVAL) == 0;

							case _:
						}

						if (eligible && isInv(ins.a) && isInv(ins.b) && isInv(ins.c)) {
							if (needsGuardDeopt) {
								if (phDeoptId == -2) phDeoptId = buildPreheaderDeopt(fn, L);
								if (phDeoptId < 0) {
									keep.push(ins);
									continue;
								}
								ins.deoptId = phDeoptId;
							}
							ins.blk = phId;
							ph.insts.push(ins);
							changed = true;
							if (op == SsaOp.GUARD_DEPS || (depsHoistedN > 0 && depsHoistedAt.remove(ins.id))) depsMark = true;
						} else {
							if (depsMark) { depsHoistedAt.set(ins.id, true); depsHoistedN++; depsMark = false; }
							keep.push(ins);
						}
					}
					if (depsMark) { depsHoistedEnd.set(bid, true); depsHoistedN++; }
					b.insts = keep;
				}
			}
		}
	}

	// ---- Dominator-Tree GVN + Constant Folding + Dominating Guard/Load Elimination ----
	static inline var GK_CI = 1; // "ci"
	static inline var GK_CF = 2; // "cf"
	static inline var GK_CV = 3; // "cv"
	static inline var GK_UI = 4; // "ui"
	static inline var GK_TI = 5; // "ti"
	static inline var GK_UF = 6; // "uf"
	static inline var GK_U = 7; // "u"
	static inline var GK_FCC = 8; // "fcc"
	static inline var GK_SAI = 9; // "sai"
	static inline var GK_SAS = 10; // "sas"
	static inline var GK_B = 11; // "b"
	static inline var GK_C = 12; // "c"
	static inline var GK_IOF = 13; // "iof"
	static inline var GK_GS = 14; // "gs"
	static inline var GK_GFPS = 15; // "gfps"
	static inline var GK_LFP = 16; // "lfp"
	static inline var GK_LS = 17; // "ls"
	static inline var GK_GPP = 18; // "gpp"
	static inline var GK_GF = 19; // "gf"
	static inline var GK_GSTR = 20; // "gstr"
	static inline var GK_GPO = 21; // "gpo"
	static inline var GK_GFP = 22; // "gfp"
	static inline var GK_GAP = 23; // "gap"
	static inline var GK_GC = 24; // "gc"
	static inline var GK_GA = 25; // "ga"
	static inline var GK_GE = 26; // "ge"
	static inline var GK_GB = 27; // "gb"
	static inline var GK_AL = 28; // "al"
	static inline var GK_AD = 29; // "ad"
	static inline var GK_LA = 30; // "la"
	static inline var GK_LG = 31; // "lg"
	static inline var GK_LU = 32; // "lu"
	static inline var GK_LC = 33; // "lc"
	static inline var GK_SEL = 34; // "sel"
	static inline var GK_GG = 35; // GUARD_DEPS
	static inline var GK_GSL = 36; // GUARD_SLOT
	static inline var GK_GNUM = 37; // "gnum"

	// Fill a GVN key: a tag (GK_*) and up to five ints (unused ones 0). (True, for use in expressions.)
	static inline function setKey(k:Array<Int>, tag:Int, a:Int, b:Int, c:Int, d:Int, e:Int):Bool {
		k[0] = tag; k[1] = a; k[2] = b; k[3] = c; k[4] = d; k[5] = e;
		return true;
	}

	static function runGvn(fn:SsaFunc, idom:Array<Int>, loops:Array<SsaLoop>) {
		var nb = fn.blocks.length;
		// each block's dominator-tree children, in RPO: childList[childStart[b] ... childStart[b + 1]]
		var childStart = SsaArr.ints(nb + 1, 0);
		for (bid in fn.rpo) if (bid != 0 && idom[bid] >= 0) childStart[idom[bid] + 1]++;
		for (i in 0...nb) childStart[i + 1] += childStart[i];
		var childList = SsaArr.ints(childStart[nb], 0);
		var childFill = childStart.copy();
		for (bid in fn.rpo) if (bid != 0 && idom[bid] >= 0) childList[childFill[idom[bid]]++] = bid;
		// Map loop header -> loop kill summary so loop headers keep loop-invariant loads valid!
		var loopByHdr:Map<Int, SsaLoop> = new Map();
		for (L in loops) {
			analyzeLoopKills(fn, L);
			loopByHdr.set(L.header, L);
		}
		// The blocks a loop with a call that can invalidate this code exits to: a dependency check after the loop
		// is cheaper there than after each such call in it (they start a depEp of their own)
		var depsLoopExit = SsaArr.bools(nb);
		for (L in loops) {
			if ((L.killMask & KILL_CALLS) != 0) for (lb in L.bodyList) for (sb in fn.blocks[lb].succs) if (!L.body.exists(sb)) depsLoopExit[sb] = true;
		}

		var nv = fn.insts.length;
		var subst = SsaArr.ints(nv, -1);
		var anySubst = false;
		var anyDead = false;

		inline function resolve(id:Int):Int return SsaBuilder.resolveSubst(subst, id);

		// value numbers by key (a tag and five ints, GvnTable), scoped to the dominator tree walk
		var vmap = new GvnTable();
		var kb:Array<Int> = [0, 0, 0, 0, 0, 0]; // the key of the instruction at hand
		var kt:Array<Int> = [0, 0, 0, 0, 0, 0]; // other keys
		var undoKeys:Array<Int> = []; // GvnTable.W ints each
		var undoPrev:Array<Int> = []; // -2 = did not exist
		function putScoped(key:Array<Int>, val:Int) {
			undoPrev.push(vmap.put(key, val));
			for (i in 0...GvnTable.W) undoKeys.push(key[i]);
		}
		function putKey(tag:Int, a:Int, b:Int, c:Int, d:Int, e:Int, val:Int) {
			setKey(kt, tag, a, b, c, d, e);
			putScoped(kt, val);
		}
		function restoreTo(mark:Int) {
			while (undoPrev.length > mark) {
				var p = undoPrev.pop();
				var base = undoKeys.length - GvnTable.W;
				for (i in 0...GvnTable.W) kt[i] = undoKeys[base + i];
				undoKeys.resize(base);
				if (p == -2) vmap.remove(kt) else vmap.set(kt, p);
			}
		}

		var nextEpoch = 1;
		// Per-slot epoch table (copy-on-write via small map per recursion level? Even simpler: undo stack!)
		var slotEp:Map<Int, Int> = new Map();
		var undoSlotK:Array<Int> = [];
		var undoSlotP:Array<Int> = [];
		inline function getSlotEp(slot:Int, baseEp:Int):Int {
			return slotEp.exists(slot) ? slotEp.get(slot) : baseEp;
		}
		function setSlotEp(slot:Int, ep:Int) {
			undoSlotK.push(slot);
			undoSlotP.push(slotEp.exists(slot) ? slotEp.get(slot) : -1);
			slotEp.set(slot, ep);
		}
		function restoreSlotTo(mark:Int) {
			while (undoSlotK.length > mark) {
				var k = undoSlotK.pop();
				var p = undoSlotP.pop();
				if (p == -1) slotEp.remove(k) else slotEp.set(k, p);
			}
		}

		var objGuards:Map<String, Array<{id:Int, sids:Array<Int>}>> = new Map();
		var undoGuardK:Array<String> = [];
		function pushObjGuard(gk:String, id:Int, sids:Array<Int>) {
			var arr = objGuards.get(gk);
			if (arr == null) { arr = []; objGuards.set(gk, arr); }
			arr.push({id: id, sids: sids});
			undoGuardK.push(gk);
		}
		function restoreGuardTo(mark:Int) {
			while (undoGuardK.length > mark) {
				var gk = undoGuardK.pop();
				var arr = objGuards.get(gk);
				if (arr != null) arr.pop();
			}
		}
		function isSubsetSorted(sub:Array<Int>, sup:Array<Int>):Bool {
			if (sub.length > sup.length) return false;
			var i = 0, j = 0;
			while (i < sub.length && j < sup.length) {
				if (sub[i] == sup[j]) { i++; j++; }
				else if (sub[i] > sup[j]) { j++; }
				else return false;
			}
			return i == sub.length;
		}
		// Guards on stable shapes (Heap.isShapeStable: no object has left them) also hold across calls and
		// shape-changing stores (stableGuards, by value): a later guard they cover becomes a dependency check
		// (GUARD_DEPS on JsDep.SHAPE), which an object leaving one of those shapes invalidates.
		var stableGuards:Map<Int, Array<{id:Int, sids:Array<Int>}>> = new Map();
		var undoStableK:Array<Int> = [];
		function allStable(sids:Array<Int>):Bool {
			for (sd in sids) if (!Val.Heap.isShapeStable(sd)) return false;
			return true;
		}
		function pushStable(v:Int, id:Int, sids:Array<Int>) {
			var arr = stableGuards.get(v);
			if (arr == null) { arr = []; stableGuards.set(v, arr); }
			arr.push({id: id, sids: sids});
			undoStableK.push(v);
		}
		function restoreStableTo(mark:Int) {
			while (undoStableK.length > mark) stableGuards.get(undoStableK.pop()).pop();
		}
		// the dominating guard on v whose shapes are among `need` (or, with need null, are just [sid])
		function stableHit(v:Int, need:Array<Int>, sid:Int):{id:Int, sids:Array<Int>} {
			var domList = stableGuards.get(v);
			if (domList != null) for (g in domList) {
				if (need != null ? isSubsetSorted(g.sids, need) : (g.sids.length == 1 && g.sids[0] == sid)) return g;
			}
			return null;
		}

		var loadSids:Map<Int, Array<Int>> = new Map();
		// The field a LOAD_SLOT `v` reads, from objects in the shapes its holder's guard names (narrowed: loadSids):
		// the owners (Heap.fieldOwner); loadedFieldShape: their common type when it is objects in a stable shape
		function slotOwners(v:Int):Array<Int> {
			var ld = fn.insts[v];
			if (ld.op != SsaOp.LOAD_SLOT || ld.a < 0) return null;
			var g = fn.insts[resolve(ld.a)];
			var sids = g.op == SsaOp.GUARD_OBJ_SHAPE || g.op == SsaOp.GUARD_FN_PROPS_SHAPE ? [g.imm]
				: (g.op == SsaOp.GUARD_OBJ_SHAPES ? (loadSids.exists(v) ? loadSids.get(v) : g.sids) : null);
			if (sids == null || sids.length == 0) return null;
			var owners = [];
			for (sd in sids) {
				var o = Val.Heap.fieldOwner(Val.Heap.shapeById(sd), ld.imm);
				if (o <= 0) return null;
				owners.push(o);
			}
			return owners;
		}
		// The fields a value was loaded from: a LOAD_SLOT's, or those of every input of a PHI or SELECT of such
		// values (each input was loaded while this code ran, so the dependency check after covers it too)
		function loadedFieldOwners(v:Int):Array<Int> {
			var acc:Array<Int> = [];
			var seen:Array<Int> = [];
			function walk(x:Int, depth:Int):Bool {
				x = resolve(x);
				if (seen.indexOf(x) >= 0) return true;
				seen.push(x);
				var xi = fn.insts[x];
				if (xi.op == SsaOp.PHI || xi.op == SsaOp.SELECT) {
					if (depth >= 3) return false;
					var ins2 = xi.op == SsaOp.PHI ? xi.args : [xi.b, xi.c];
					if (ins2 == null || ins2.length == 0) return false;
					for (y in ins2) if (y < 0 || !walk(y, depth + 1)) return false;
					return true;
				}
				var os = slotOwners(x);
				if (os == null) return false;
				for (o in os) acc.push(o);
				return true;
			}
			return walk(v, 0) && acc.length > 0 ? acc : null;
		}
		function loadedFieldShape(v:Int):Int {
			var owners = loadedFieldOwners(v);
			if (owners == null) return 0;
			var t = 0;
			for (o in owners) {
				var ft = Val.Heap.fieldType(o);
				if (ft <= 0 || (t != 0 && ft != t)) return 0;
				t = ft;
			}
			return t > 0 && Val.Heap.isShapeStable(t) ? t : 0;
		}

		var KILL_ELEM = 1 << 5;
		var blkKills = SsaArr.ints(fn.blocks.length, 0);
		for (bid in fn.rpo) {
			var km = 0;
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				switch ins.op {
					case SsaOp.STORE_SLOT:
						km |= KILL_ANY_SLOT;
						if (ins.imm2 > 0) km |= KILL_SHAPE;
					case SsaOp.ARR_PUSH_FAST | SsaOp.ARR_POP_FAST:
						km |= KILL_ARR_META | KILL_ELEM;
					case SsaOp.GUARD_BOUNDS:
						if (ins.imm == 1) km |= KILL_ARR_META;
					case SsaOp.STORE_GLOB:
						km |= KILL_GLOB;
					case SsaOp.STORE_UPVAL | SsaOp.STORE_CELL:
						km |= KILL_UPVAL;
					case SsaOp.STORE_ARR_I32 | SsaOp.STORE_ARR_F64 | SsaOp.STORE_ARR_VAL | SsaOp.STORE_ARR_INT_HOLEY | SsaOp.STORE_ARR_I32_HOLEY:
						km |= KILL_ELEM;
					case SsaOp.NEW_OBJ_H | SsaOp.NEW_ARR_H | SsaOp.ALLOC_CTOR_OBJ | SsaOp.NEW_CELL_H | SsaOp.CLOSURE_H:
					case _:
						if (SsaOp.isCall(ins.op)) km |= KILL_SHAPE | KILL_ARR_META | KILL_GLOB | KILL_UPVAL | KILL_ANY_SLOT | KILL_ELEM;
						if (unanchoredKill(ins)) km |= KILL_DEPS;
				}
			}
			blkKills[bid] = km;
		}

		function diamondKills(mergeBid:Int):Int {
			var dom = idom[mergeBid];
			if (dom < 0) return KILL_SHAPE | KILL_ARR_META | KILL_GLOB | KILL_UPVAL | KILL_ANY_SLOT | KILL_ELEM | KILL_DEPS;
			var km = 0;
			var vis:Map<Int, Bool> = new Map();
			var stk = fn.blocks[mergeBid].preds.copy();
			while (stk.length > 0) {
				var u = stk.pop();
				if (u == dom || vis.exists(u)) continue;
				vis.set(u, true);
				km |= blkKills[u];
				for (p in fn.blocks[u].preds) if (p != dom && !vis.exists(p)) stk.push(p);
			}
			return km;
		}

		// Epoch and dependency guards (GUARD_EPOCH, GUARD_DEPS) check state only a call can change, so they are
		// keyed on depEp, which a call that can invalidate this code changes (canInvalidate). Each depEp value
		// starts at one point that dominates all code carrying it: after such a call, or at a block entry. Where
		// that point has a deopt snapshot (after a call that was not inlined, the end of a helper's op, or a loop
		// header's entry), the region's first guard moves there and covers its whole region, every branch arm
		// included. A call's region with an anchor gets its guard there anyway (forced below) if code after the
		// anchor relies on the cell before another such call: merges and loop headers then keep the depEp they
		// get from their dominator unless a path to them has a call with no anchor (KILL_DEPS).
		var epAnchor:Map<Int, {blk:Int, after:Int, call:SsaInst, deopt:Int}> = new Map();
		var epGuards:Map<String, Bool> = new Map(); // never undone: depEp values are unique
		var callRegions:Array<Int> = []; // the regions calls with an anchor start (depsKills): depEp, block, call's index
		var depUses = SsaArr.bools(0); // the instructions a GUARD_DEPS is for (at their place)
		var anyDepUse = false;
		var depChecked = SsaArr.bools(0); // a GUARD_DEPS is placed right before these (in place)
		function markDepUse(id:Int) {
			if (depUses.length <= id) depUses.resize(id < fn.insts.length ? fn.insts.length : id + 1);
			depUses[id] = true;
			anyDepUse = true;
		}
		var epMoves:Array<{blk:Int, after:Int, g:SsaInst}> = [];
		// A stored snapshot (callPostDeopt, epochDeopt) may name values passes have since removed (SRA does not
		// rewrite epochDeopt): use it only if every value along its chain is still there.
		function liveVal(v:Int):Bool return v < 0 || !fn.insts[resolve(v)].dead;
		function deoptAlive(did:Int):Bool {
			while (did >= 0) {
				var d = fn.deopts[did];
				for (v in d.vals) if (!liveVal(v)) return false;
				if (!liveVal(d.fnValId) || !liveVal(d.ctorThisValId)) return false;
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					if (!liveVal(vo.ntValId)) return false;
					for (v in vo.fieldVals) if (!liveVal(v)) return false;
				}
				did = d.parentDeoptId;
			}
			return true;
		}
		function postCallDeopt(ci:SsaInst):Int {
			if (!deoptAlive(ci.callPostDeopt)) return -1;
			var pd = fn.deopts[ci.callPostDeopt];
			var vr = pd.vregs.copy(), vl = pd.vals.copy();
			if (ci.callDstVreg >= 0) { vr.push(ci.callDstVreg); vl.push(ci.id); }
			var ndId = fn.addDeopt(pd.pc, vr, vl);
			var nd = fn.deopts[ndId];
			nd.protoId = pd.protoId;
			nd.fnValId = pd.fnValId;
			nd.parentDeoptId = pd.parentDeoptId;
			nd.retVreg = pd.retVreg;
			nd.isCtor = pd.isCtor;
			nd.ctorThisValId = pd.ctorThisValId;
			nd.virtObjs = pd.virtObjs != null ? pd.virtObjs.copy() : null;
			return ndId;
		}
		// Place a new dependency guard `eg` for the instruction after `prevSeen` in block `bid`: at its depEp
		// region's anchor if it has a snapshot (once per region), else right there (once per scope)
		function placeShapeEpochGuard(eg:SsaInst, bid:Int, depEp:Int, prevSeen:Int, forId:Int) {
			markDepUse(forId);
			var ek = "gd:" + depEp + ":0";
			setKey(kt, GK_GG, depEp, 0, 0, 0, 0);
			if (!epGuards.exists(ek) && vmap.get(kt) == -2) {
				var an = epAnchor.get(depEp);
				if (an != null && an.deopt == -2 && an.call != null) an.deopt = postCallDeopt(an.call);
				if (an != null && an.deopt >= 0) {
					eg.deoptId = an.deopt;
					fn.deopts[an.deopt].weak = false;
					epMoves.push({blk: an.blk, after: an.after, g: eg});
					epGuards.set(ek, true);
				} else {
					epMoves.push({blk: bid, after: prevSeen, g: eg});
					putScoped(kt, eg.id);
					if (depChecked.length <= forId) depChecked.resize(forId < fn.insts.length ? fn.insts.length : forId + 1);
					depChecked[forId] = true;
				}
			}
		}

		var localShape:Map<Int, Int> = new Map();
		var localPtr:Map<Int, Int> = new Map();
		var allocBlk:Map<Int, Int> = new Map();
		// Block `to` runs whenever block `from` does: the same block, or reached by jumps into blocks with one predecessor
		function straightChain(from:Null<Int>, to:Int):Bool {
			if (from == null) return false;
			var cur:Int = from;
			for (_ in 0...16) {
				if (cur == to) return true;
				var cb = fn.blocks[cur];
				if (cb.term != SsaTerm.JUMP || cb.succs.length != 1 || fn.blocks[cb.succs[0]].preds.length != 1) return false;
				cur = cb.succs[0];
			}
			return false;
		}
		var ptrToObj:Map<Int, Int> = new Map();
		var undoLocK:Array<Int> = [];
		var undoLocS:Array<Int> = [];
		var undoLocP:Array<Int> = [];
		function setLocal(vid:Int, sid:Int, pid:Int) {
			undoLocK.push(vid);
			undoLocS.push(localShape.exists(vid) ? localShape.get(vid) : -2);
			undoLocP.push(localPtr.exists(vid) ? localPtr.get(vid) : -2);
			localShape.set(vid, sid);
			localPtr.set(vid, pid);
		}
		function restoreLocalTo(mark:Int) {
			while (undoLocK.length > mark) {
				var k = undoLocK.pop();
				var s = undoLocS.pop();
				var p = undoLocP.pop();
				if (s == -2) localShape.remove(k) else localShape.set(k, s);
				if (p == -2) localPtr.remove(k) else localPtr.set(k, p);
			}
		}
		function escapeLocal(vid:Int) {
			if (vid < 0) return;
			if (localShape.exists(vid) && localShape.get(vid) >= 0) {
				setLocal(vid, -1, -1);
			} else if (ptrToObj.exists(vid)) {
				var ov = ptrToObj.get(vid);
				if (localShape.exists(ov) && localShape.get(ov) >= 0) setLocal(ov, -1, -1);
			}
		}
		function dfs(bid:Int, shapeEp:Int, arrEp:Int, globEp:Int, baseSlotEp:Int, upvalEp:Int, elemEp:Int, depEp:Int) {
			var b = fn.blocks[bid];
			var inDepEp = depEp;
			var helperEp = -1; // the epoch a helper (not a call) in this block started, until its op ends
			var mapMark = undoPrev.length;
			var slotMark = undoSlotK.length;
			var guardMark = undoGuardK.length;
			var stableMark = undoStableK.length;
			var locMark = undoLocK.length;
			if (b.preds.length > 1) {
				var lks = [for (k in localShape.keys()) if (localShape.get(k) >= 0) k];
				for (k in lks) setLocal(k, -1, -1);
			}

			// On single-pred entry from a shape dispatch arm (BRANCH_OBJ_SHAPE or proved JUMP),
			// register the already-unboxed GUARD_OBJ_SHAPES PTR as the dominating exact GUARD_OBJ_SHAPE!
			if (b.preds.length == 1) {
				var pb = fn.blocks[b.preds[0]];
				if ((pb.term == SsaTerm.BRANCH_OBJ_SHAPE && pb.termT0 == bid)
					|| (pb.term == SsaTerm.JUMP && pb.termA >= 0 && pb.termCmp > 0)) {
					var gId = resolve(pb.termA);
					var pSid = pb.termCmp;
					if (gId >= 0 && fn.insts[gId].op == SsaOp.GUARD_OBJ_SHAPES) {
						var recv = resolve(fn.insts[gId].a);
						putKey(GK_GS, shapeEp, recv, pSid, 0, 0, gId);
						pushObjGuard(shapeEp + ":" + recv, gId, [pSid]);
						if (Val.Heap.isShapeStable(pSid)) pushStable(recv, gId, [pSid]);
					}
				}
			}

			// On CFG merges, invalidate only memory/shape categories actually written on incoming paths!
			if (b.preds.length > 1) {
				var L = loopByHdr.get(bid);
				if (L != null) {
					elemEp = ++nextEpoch;
					if ((L.killMask & KILL_SHAPE) != 0) shapeEp = ++nextEpoch;
					if ((L.killMask & KILL_ARR_META) != 0) arrEp = ++nextEpoch;
					if ((L.killMask & KILL_GLOB) != 0) globEp = ++nextEpoch;
					if ((L.killMask & KILL_DEPS) != 0) depEp = ++nextEpoch;
					if ((L.killMask & KILL_UPVAL) != 0) upvalEp = ++nextEpoch;
					if ((L.killMask & KILL_ANY_SLOT) != 0) {
						baseSlotEp = ++nextEpoch;
						// Clear per-slot overrides by recording undo
						var keys = [for (k in slotEp.keys()) k];
						for (k in keys) setSlotEp(k, baseSlotEp);
					} else {
						for (sk in L.writtenSlots.keys()) setSlotEp(sk, ++nextEpoch);
					}
				} else {
					var dk = diamondKills(bid);
					if ((dk & KILL_ELEM) != 0) elemEp = ++nextEpoch;
					if ((dk & KILL_SHAPE) != 0) shapeEp = ++nextEpoch;
					if ((dk & KILL_ARR_META) != 0) arrEp = ++nextEpoch;
					if ((dk & KILL_GLOB) != 0) globEp = ++nextEpoch;
					if ((dk & KILL_DEPS) != 0) depEp = ++nextEpoch;
					if ((dk & KILL_UPVAL) != 0) upvalEp = ++nextEpoch;
					if ((dk & KILL_ANY_SLOT) != 0) {
						baseSlotEp = ++nextEpoch;
						var keys = [for (k in slotEp.keys()) k];
						for (k in keys) setSlotEp(k, baseSlotEp);
					}
					if (b.preds.length == 2 && (dk & KILL_SHAPE) == 0) {
						var p0 = fn.blocks[b.preds[0]];
						var p1 = fn.blocks[b.preds[1]];
						var ok0 = (p0.term == SsaTerm.BRANCH_OBJ_SHAPE && p0.termT0 == bid) || (p0.term == SsaTerm.JUMP && p0.termA >= 0 && p0.termCmp > 0);
						var ok1 = (p1.term == SsaTerm.BRANCH_OBJ_SHAPE && p1.termT0 == bid) || (p1.term == SsaTerm.JUMP && p1.termA >= 0 && p1.termCmp > 0);
						if (ok0 && ok1) {
							var g0 = resolve(p0.termA);
							var g1 = resolve(p1.termA);
							if (g0 >= 0 && g0 == g1 && fn.insts[g0].op == SsaOp.GUARD_OBJ_SHAPES) {
								var s0 = p0.termCmp, s1 = p1.termCmp;
								var recv = resolve(fn.insts[g0].a);
								var ss = s0 == s1 ? [s0] : (s0 < s1 ? [s0, s1] : [s1, s0]);
								pushObjGuard(shapeEp + ":" + recv, g0, ss);
								if (allStable(ss)) pushStable(recv, g0, ss);
							}
						}
					}
				}
			}

			if (depsLoopExit[bid]) depEp = ++nextEpoch;
			if (depEp != inDepEp && b.entryDeoptId >= 0) epAnchor.set(depEp, {blk: bid, after: -1, call: null, deopt: b.entryDeoptId});

			var lastSeen = -1;
			var insIdx = -1;
			for (ins in b.insts) {
				insIdx++;
				var prevSeen = lastSeen;
				lastSeen = ins.id;
				if (ins.dead) continue;
				if (ins.a >= 0) ins.a = resolve(ins.a);
				if (ins.b >= 0) ins.b = resolve(ins.b);
				if (ins.c >= 0) ins.c = resolve(ins.c);
				if (ins.args != null) {
					for (i in 0...ins.args.length) ins.args[i] = resolve(ins.args[i]);
				}

				var op = ins.op;

				// A LOAD_SLOT from objects a GUARD_OBJ_SHAPES admits: the shapes they can be in here, narrowed by
				// the facts on them (a branch on the shape before this load), for loadedFieldOwners
				if (op == SsaOp.LOAD_SLOT && ins.a >= 0 && fn.insts[ins.a].op == SsaOp.GUARD_OBJ_SHAPES) {
					var g = fn.insts[ins.a];
					var ss = g.sids;
					var facts = objGuards.get(shapeEp + ":" + resolve(g.a));
					if (facts != null) for (f in facts) ss = [for (sd in ss) if (f.sids.indexOf(sd) >= 0) sd];
					if (ss.length < g.sids.length) loadSids.set(ins.id, ss);
				}

				// The end of the bytecode op whose helper just started this epoch: anchor the epoch here. (Only that
				// epoch: an anchor must dominate all code carrying its epoch, so it can only be where the epoch starts.)
				if (ins.epochDeopt >= 0 && depEp == helperEp && !SsaOp.isCall(op) && deoptAlive(ins.epochDeopt)) {
					epAnchor.set(depEp, {blk: bid, after: ins.id, call: null, deopt: ins.epochDeopt});
					helperEp = -1;
				}

				// Constant folding for I32 pure ops
				if (ins.a >= 0 && ins.b >= 0 && fn.insts[ins.a].op == SsaOp.CONST_I32 && fn.insts[ins.b].op == SsaOp.CONST_I32) {
					var ca = fn.insts[ins.a].imm;
					var cb = fn.insts[ins.b].imm;
					var folded = false;
					var res = 0;
					switch op {
						case SsaOp.ADD_I32: res = ca + cb; folded = true;
						case SsaOp.SUB_I32: res = ca - cb; folded = true;
						case SsaOp.MUL_I32: res = ca * cb; folded = true;
						case SsaOp.BAND_I32: res = ca & cb; folded = true;
						case SsaOp.BOR_I32: res = ca | cb; folded = true;
						case SsaOp.BXOR_I32: res = ca ^ cb; folded = true;
						case SsaOp.SHL_I32: res = ca << (cb & 31); folded = true;
						case SsaOp.SAR_I32: res = ca >> (cb & 31); folded = true;
						case _:
					}
					if (folded) {
						ins.op = SsaOp.CONST_I32;
						ins.a = -1; ins.b = -1; ins.imm = res; ins.deoptId = -1;
						op = SsaOp.CONST_I32;
					}
				}

				// Algebraic identities for I32 pure ops: x | 0, x ^ 0 and x & -1 are x
				if ((op == SsaOp.BOR_I32 || op == SsaOp.BXOR_I32 || op == SsaOp.BAND_I32) && ins.a >= 0 && ins.b >= 0) {
					var unit = op == SsaOp.BAND_I32 ? -1 : 0;
					if (fn.insts[ins.b].op == SsaOp.CONST_I32 && fn.insts[ins.b].imm == unit) {
						subst[ins.id] = ins.a; ins.dead = true; continue;
					} else if (fn.insts[ins.a].op == SsaOp.CONST_I32 && fn.insts[ins.a].imm == unit) {
						subst[ins.id] = ins.b; ins.dead = true; continue;
					}
				}

				// An int check of a value loaded from a field whose type (Heap.fieldTypes) is int32: untag only, and check
				// this code's dependencies (widening that type invalidates it).
				if (op == SsaOp.UNBOX_I32 && ins.imm2 != 1 && ins.deoptId >= 0) {
					var owners = loadedFieldOwners(ins.a);
					var allInt = owners != null;
					if (allInt) for (o in owners) if (Val.Heap.fieldType(o) != Val.Heap.FT_INT) { allInt = false; break; }
					if (allInt) {
						for (o in owners) Val.Heap.assumeFieldType(o);
						var eg = new SsaInst(fn.insts.length, SsaOp.GUARD_DEPS, SsaRep.VAL, bid);
						fn.insts.push(eg);
						eg.deoptId = ins.deoptId;
						ins.imm2 = 1; // no check (the backends untag only)
						placeShapeEpochGuard(eg, bid, depEp, prevSeen, ins.id);
					}
				}

				// A shape guard a dominating guard on a stable shape covers (across calls too): check the dependencies
				// instead. A shape guard on a constant object already in that stable shape: its address, and an epoch check.
				// A shape guard on a value loaded from a field whose type (Heap.fieldTypes) is objects in stable shape T,
				// T among the guard's: untag only, and check the dependencies (widening that type invalidates this code).
				var fieldT = (op == SsaOp.GUARD_OBJ_SHAPE || op == SsaOp.GUARD_OBJ_SHAPES) && ins.deoptId >= 0 ? loadedFieldShape(ins.a) : 0;
				if (fieldT > 0 && (op == SsaOp.GUARD_OBJ_SHAPE ? ins.imm != fieldT : ins.sids.indexOf(fieldT) < 0)) fieldT = 0;
				if ((op == SsaOp.GUARD_OBJ_SHAPE || op == SsaOp.GUARD_OBJ_SHAPES) && ins.deoptId >= 0
					&& (fieldT > 0 || stableGuards.exists(ins.a) || (op == SsaOp.GUARD_OBJ_SHAPE && fn.insts[ins.a].op == SsaOp.CONST_VAL))) {
					var single = op == SsaOp.GUARD_OBJ_SHAPE;
					var covered = single
						? (localShape.exists(ins.a) || (setKey(kt, GK_GS, shapeEp, ins.a, ins.imm, 0, 0) && vmap.get(kt) != -2))
						: false;
					if (!single) {
						var domList = objGuards.get(shapeEp + ":" + ins.a);
						if (domList != null) for (g in domList) if (isSubsetSorted(g.sids, ins.sids)) { covered = true; break; }
					}
					if (!covered) {
						var hit = stableHit(ins.a, single ? null : ins.sids, ins.imm);
						if (hit != null) {
							for (sd in hit.sids) Val.Heap.assumeShapeStable(sd);
							subst[ins.id] = hit.id;
							anySubst = true;
							ins.op = SsaOp.GUARD_DEPS;
							ins.rep = SsaRep.VAL;
							ins.a = -1;
							ins.sids = null;
							ins.imm = 0;
							ins.imm2 = 0;
							op = SsaOp.GUARD_DEPS;
						} else if (op == SsaOp.GUARD_OBJ_SHAPE && fn.insts[ins.a].op == SsaOp.CONST_VAL && Val.isObj(fn.insts[ins.a].imm64)
							&& Mem.getI32(Val.asPtr(fn.insts[ins.a].imm64), Val.OBJ_SHAPE_ID) == ins.imm && Val.Heap.isShapeStable(ins.imm)) {
							Val.Heap.assumeShapeStable(ins.imm);
							var eg = new SsaInst(fn.insts.length, SsaOp.GUARD_DEPS, SsaRep.VAL, bid);
							fn.insts.push(eg);
							eg.deoptId = ins.deoptId;
							// the object's address, a constant (the object stays where it is; pinned like the CONST_VAL)
							var cobj = fn.insts[ins.a].imm64;
							Gc.jitPinnedVals.push(cobj);
							ins.op = SsaOp.CONST_VAL;
							ins.imm64 = Val.asPtr(cobj).toI64();
							ins.a = -1;
							ins.imm = 0;
							ins.deoptId = -1;
							op = SsaOp.CONST_VAL;
							placeShapeEpochGuard(eg, bid, depEp, prevSeen, ins.id);
						} else if (fieldT > 0) {
							for (o in loadedFieldOwners(ins.a)) Val.Heap.assumeFieldType(o);
							Val.Heap.assumeShapeStable(fieldT);
							var eg = new SsaInst(fn.insts.length, SsaOp.GUARD_DEPS, SsaRep.VAL, bid);
							fn.insts.push(eg);
							eg.deoptId = ins.deoptId;
							op = SsaOp.GUARD_OBJ_SHAPE;
							ins.op = op;
							ins.imm = fieldT;
							ins.sids = null;
							ins.imm2 = 1; // untag only
							ins.deoptId = -1;
							placeShapeEpochGuard(eg, bid, depEp, prevSeen, ins.id);
							pushStable(ins.a, ins.id, [fieldT]);
						}
					}
				}

				// Build GVN key for eligible instructions
				var hasKey = false;
				var noResultGuard = false;
				switch op {
					case SsaOp.CONST_I32:
						hasKey = setKey(kb, GK_CI, ins.imm, 0, 0, 0, 0);
					case SsaOp.CONST_F64:
						hasKey = setKey(kb, GK_CF, ins.imm64.toInt(), (ins.imm64 >>> 32).toInt(), 0, 0, 0);
					case SsaOp.CONST_VAL:
						hasKey = setKey(kb, GK_CV, ins.imm64.toInt(), (ins.imm64 >>> 32).toInt(), ins.rep == SsaRep.PTR ? 1 : 0, 0, 0);
					case SsaOp.UNBOX_I32:
						hasKey = setKey(kb, GK_UI, ins.a, 0, 0, 0, 0);
					case SsaOp.TO_I32_TRUNC:
						hasKey = setKey(kb, GK_TI, ins.a, 0, 0, 0, 0);
					case SsaOp.UNBOX_F64:
						hasKey = setKey(kb, GK_UF, ins.a, 0, 0, 0, 0);
					case SsaOp.BOX_I32 | SsaOp.BOX_F64 | SsaOp.BOX_BOOL | SsaOp.I32_TO_F64
						| SsaOp.NEG_I32_OVF | SsaOp.BNOT_I32 | SsaOp.NEG_F64 | SsaOp.SQRT_F64 | SsaOp.ABS_F64 | SsaOp.FLOOR_F64
						| SsaOp.IS_NULLISH | SsaOp.IS_UNDEF | SsaOp.IS_NULL | SsaOp.LNOT_BOOL:
						hasKey = setKey(kb, GK_U, op, ins.a, 0, 0, 0);
					case SsaOp.STR_FROM_CC:
						hasKey = setKey(kb, GK_FCC, ins.a, 0, 0, 0, 0);
					case SsaOp.STR_ADD_INT:
						hasKey = setKey(kb, GK_SAI, ins.imm, ins.a, ins.b, 0, 0);
					case SsaOp.STR_ADD_STR:
						hasKey = setKey(kb, GK_SAS, ins.a, ins.b, 0, 0, 0);
					case SsaOp.ADD_I32_OVF | SsaOp.MUL_I32_OVF | SsaOp.ADD_I32 | SsaOp.MUL_I32
						| SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32 | SsaOp.ADD_F64 | SsaOp.MUL_F64:
						var x = ins.a <= ins.b ? ins.a : ins.b;
						var y = ins.a <= ins.b ? ins.b : ins.a;
						hasKey = setKey(kb, GK_B, op, x, y, 0, 0);
					case SsaOp.SUB_I32_OVF | SsaOp.SUB_I32 | SsaOp.DIV_I32 | SsaOp.MOD_I32_POS | SsaOp.MOD_U32 | SsaOp.USHR_I32
						| SsaOp.SHL_I32 | SsaOp.SAR_I32 | SsaOp.SUB_F64 | SsaOp.DIV_F64:
						hasKey = setKey(kb, GK_B, op, ins.a, ins.b, 0, 0);
					case SsaOp.CMP_I32 | SsaOp.CMP_F64:
						hasKey = setKey(kb, GK_C, op, ins.imm, ins.a, ins.b, 0);
					case SsaOp.INSTANCEOF_FAST:
						hasKey = setKey(kb, GK_IOF, shapeEp, ins.a, ins.b, 0, 0);
					case SsaOp.GUARD_OBJ_SHAPE:
						if (localShape.exists(ins.a)) {
							var lsid = localShape.get(ins.a);
							if (lsid == 0) {
								// First GUARD_OBJ_SHAPE on fresh ALLOC_CTOR_OBJ: keep guard to verify dynamic root shape, then track!
								// Unless the allocation can promise that root shape: it does when the prototype it expects
								// has it, and this guard runs whenever the allocation does (a straight chain of blocks).
								// The allocation then deopts (before the constructor runs) where this guard would have.
								var al = fn.insts[ins.a];
								if (al.op == SsaOp.ALLOC_CTOR_OBJ && (al.imm == 0 || al.imm == ins.imm)
									&& SsaOp.ctorRootSid(fn, al) == ins.imm && straightChain(allocBlk.get(ins.a), bid)) {
									al.imm = ins.imm;
									ins.imm2 = 1; // proven fresh-object shape: untag-only!
									ins.deoptId = -1;
								}
								setLocal(ins.a, ins.imm, ins.id);
								ptrToObj.set(ins.id, ins.a);
							} else if (lsid == ins.imm) {
								var lptr = localPtr.get(ins.a);
								if (lptr >= 0) {
									subst[ins.id] = lptr;
									anySubst = true;
									ins.dead = true;
									anyDead = true;
									continue;
								} else {
									ins.imm2 = 1; // proven fresh-object shape: untag-only!
									ins.deoptId = -1;
									setLocal(ins.a, ins.imm, ins.id);
									ptrToObj.set(ins.id, ins.a);
								}
							}
						}
						hasKey = setKey(kb, GK_GS, shapeEp, ins.a, ins.imm, 0, 0);
					case SsaOp.GUARD_FN_PROPS_SHAPE:
						hasKey = setKey(kb, GK_GFPS, shapeEp, ins.a, ins.imm, 0, 0);
					case SsaOp.LOAD_FN_PROTO:
						hasKey = setKey(kb, GK_LFP, shapeEp, ins.a, 0, 0, 0);
					case SsaOp.GUARD_SLOT:
						hasKey = setKey(kb, GK_GSL, shapeEp, ins.a, ins.imm | (ins.imm2 << 24), ins.imm64.toInt(), (ins.imm64 >>> 32).toInt());
					case SsaOp.GUARD_OBJ_SHAPES:
						var gk = shapeEp + ":" + ins.a;
						var domList = objGuards.get(gk);
						var hitId = -1;
						if (domList != null) {
							for (g in domList) {
								if (isSubsetSorted(g.sids, ins.sids)) { hitId = g.id; break; }
							}
						}
						if (hitId >= 0) {
							subst[ins.id] = hitId;
							anySubst = true;
							ins.dead = true;
							anyDead = true;
							continue;
						}
						pushObjGuard(gk, ins.id, ins.sids);
						if (allStable(ins.sids)) pushStable(ins.a, ins.id, ins.sids);
					case SsaOp.GET_PROP_POLY:
						var gk = shapeEp + ":" + ins.a;
						var domList = objGuards.get(gk);
						var folded = false;
						if (domList != null) {
							var ip = ins.icProto != null ? ins.icProto : fn.p;
							var ic = ip.propIcs.add(ins.imm * Val.PIC_SIZE);
							var cnt = Mem.getI32(ic, Val.PIC_COUNT);
							if (cnt > Val.PIC_MAX_WAYS) cnt = Val.PIC_MAX_WAYS;
							for (g in domList) {
								if (g.sids.length == 1) {
									var ksid = g.sids[0];
									for (w in 0...cnt) {
										var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
										if (Mem.getI32(ic, off) == ksid) {
											var wsl = Mem.getI32(ic, off + 4);
											if (wsl >= 0) {
												ins.op = SsaOp.LOAD_SLOT;
												ins.a = g.id;
												ins.imm = wsl;
												ins.deoptId = -1;
												op = SsaOp.LOAD_SLOT;
												hasKey = setKey(kb, GK_LS, getSlotEp(wsl, baseSlotEp), g.id, wsl, 0, 0);
												folded = true;
											} else {
												var pv = Mem.getI64(ic, off + 8);
												ins.op = SsaOp.CONST_VAL;
												ins.a = -1;
												ins.imm64 = pv;
												ins.deoptId = -1;
												op = SsaOp.CONST_VAL;
												hasKey = setKey(kb, GK_CV, pv.toInt(), (pv >>> 32).toInt(), 0, 0, 0);
												folded = true;
											}
											break;
										}
									}
									if (folded) break;
								} else {
									// several known shapes: fold when the IC gives every one the same slot (or constant)
									var sl = -2, cv:I64 = (0 : I64), same = true;
									for (ksid in g.sids) {
										var found = false;
										for (w in 0...cnt) {
											var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
											if (Mem.getI32(ic, off) != ksid) continue;
											found = true;
											var wsl = Mem.getI32(ic, off + 4);
											var pv = wsl >= 0 ? (0 : I64) : Mem.getI64(ic, off + 8);
											if (sl == -2) { sl = wsl; cv = pv; }
											else if (wsl != sl || (wsl < 0 && pv != cv)) same = false;
											break;
										}
										if (!found || !same) { same = false; break; }
									}
									if (same && sl >= 0) {
										ins.op = SsaOp.LOAD_SLOT;
										ins.a = g.id;
										ins.imm = sl;
										ins.deoptId = -1;
										op = SsaOp.LOAD_SLOT;
										hasKey = setKey(kb, GK_LS, getSlotEp(sl, baseSlotEp), g.id, sl, 0, 0);
										folded = true;
									} else if (same && sl != -2) {
										ins.op = SsaOp.CONST_VAL;
										ins.a = -1;
										ins.imm64 = cv;
										ins.deoptId = -1;
										op = SsaOp.CONST_VAL;
										hasKey = setKey(kb, GK_CV, cv.toInt(), (cv >>> 32).toInt(), 0, 0, 0);
										folded = true;
									}
									if (folded) break;
								}
							}
							if (!folded) {
								// Every known shape has a way: dispatch on the guard's pointer over those shapes only,
								// with no tag check and no deopt (imm2 2, the shapes in sids).
								for (g in domList) {
									if (g.sids.length < 2 || g.sids.length > cnt) continue;
									var all = true;
									for (ksid in g.sids) {
										var found = false;
										for (w in 0...cnt) if (Mem.getI32(ic, Val.PIC_WAYS + w * Val.PIC_WAY_SIZE) == ksid) { found = true; break; }
										if (!found) { all = false; break; }
									}
									if (!all) continue;
									ins.a = g.id;
									ins.imm2 = 2;
									ins.sids = g.sids.copy();
									ins.deoptId = -1;
									break;
								}
							}
						}
						if (!folded) {
							var pid = ins.icProto != null ? ins.icProto.id : -1;
							hasKey = setKey(kb, GK_GPP, shapeEp, baseSlotEp, ins.a, ins.imm, pid);
						}
					case SsaOp.GUARD_FN_PID:
						var ai = fn.insts[ins.a];
						if ((ai.op == SsaOp.CONST_VAL && Val.isFn(ai.imm64) && Mem.getI32(Val.asPtr(ai.imm64), Val.FN_PROTO_ID) == ins.imm)
							|| (ai.op == SsaOp.CLOSURE_H && ai.imm == ins.imm)) {
							ins.dead = true;
							anyDead = true;
							continue;
						}
						hasKey = setKey(kb, GK_GF, shapeEp, ins.a, ins.imm, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_STR:
						var ai = fn.insts[ins.a];
						if ((ai.op == SsaOp.CONST_VAL && Val.isStr(ai.imm64))
							|| ai.op == SsaOp.STR_ADD_INT || ai.op == SsaOp.STR_ADD_STR || ai.op == SsaOp.STR_ADD3
							|| ai.op == SsaOp.STR_CHARAT || ai.op == SsaOp.STR_FROM_CC) {
							ins.dead = true;
							anyDead = true;
							continue;
						}
						hasKey = setKey(kb, GK_GSTR, ins.a, 0, 0, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_NUM:
						var ai = fn.insts[ins.a];
						if (ai.op == SsaOp.BOX_I32 || ai.op == SsaOp.BOX_F64 || (ai.op == SsaOp.CONST_VAL && Val.isNum(ai.imm64))) {
							ins.dead = true;
							anyDead = true;
							continue;
						}
						hasKey = setKey(kb, GK_GNUM, ins.a, 0, 0, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_PROTO_OBJ:
						hasKey = setKey(kb, GK_GPO, shapeEp, ins.a, ins.imm, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_FN_PLAIN:
						hasKey = setKey(kb, GK_GFP, shapeEp, ins.a, ins.imm, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_ARR_PLAIN:
						hasKey = setKey(kb, GK_GAP, shapeEp, ins.a, 0, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_CTOR_SHAPE:
						hasKey = setKey(kb, GK_GC, shapeEp, ins.a, ins.imm, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_ARR:
						// (a store's guard also tests the flags: a load's does not stand for it)
						hasKey = setKey(kb, GK_GA, arrEp, ins.a, ins.imm, ins.imm2, 0);
					case SsaOp.GUARD_EPOCH | SsaOp.GUARD_DEPS:
						if (op == SsaOp.GUARD_DEPS) markDepUse(ins.id);
						var ek = (op == SsaOp.GUARD_EPOCH ? "ge:" : "gd:") + depEp + ":" + ins.imm;
						if (epGuards.exists(ek)) {
							ins.dead = true;
							anyDead = true;
							continue;
						}
						var an = epAnchor.get(depEp);
						if (an != null && an.deopt == -2 && an.call != null) an.deopt = postCallDeopt(an.call);
						if (an != null && an.deopt >= 0) {
							ins.deoptId = an.deopt;
							fn.deopts[an.deopt].weak = false;
							epMoves.push({blk: an.blk, after: an.after, g: ins});
							epGuards.set(ek, true);
							continue;
						}
						hasKey = setKey(kb, op == SsaOp.GUARD_EPOCH ? GK_GE : GK_GG, depEp, ins.imm, 0, 0, 0);
						noResultGuard = true;
					case SsaOp.GUARD_BOUNDS:
						if (ins.imm == 0) {
							hasKey = setKey(kb, GK_GB, ins.a, ins.b, 0, 0, 0);
							noResultGuard = true;
						}
					case SsaOp.LOAD_ARR_LEN:
						var av = fn.insts[ins.a].op == SsaOp.GUARD_ARR ? fn.insts[ins.a].a : ins.a;
						hasKey = setKey(kb, GK_AL, arrEp, av, 0, 0, 0);
					case SsaOp.LOAD_ARR_DATA:
						var av = fn.insts[ins.a].op == SsaOp.GUARD_ARR ? fn.insts[ins.a].a : ins.a;
						hasKey = setKey(kb, GK_AD, arrEp, av, 0, 0, 0);
					case SsaOp.LOAD_ARR_I32 | SsaOp.LOAD_ARR_F64 | SsaOp.LOAD_ARR_VAL
						| SsaOp.LOAD_ARR_HOLEY | SsaOp.LOAD_ARR_HOLEY_DBL | SsaOp.LOAD_ARR_INT_HOLEY | SsaOp.LOAD_ARR_I32_HOLEY:
						hasKey = setKey(kb, GK_LA, op, elemEp, ins.a, ins.b, 0);
					case SsaOp.LOAD_SLOT:
						hasKey = setKey(kb, GK_LS, getSlotEp(ins.imm, baseSlotEp), ins.a, ins.imm, 0, 0);
					case SsaOp.LOAD_GLOB:
						hasKey = setKey(kb, GK_LG, globEp, ins.imm, 0, 0, 0);
					case SsaOp.LOAD_UPVAL:
						hasKey = setKey(kb, GK_LU, upvalEp, ins.imm, ins.a, 0, 0);
					case SsaOp.LOAD_CELL:
						hasKey = setKey(kb, GK_LC, upvalEp, ins.a, 0, 0, 0);
					case SsaOp.SELECT:
						if (ins.b == ins.c) {
							subst[ins.id] = ins.b;
							ins.dead = true;
							anyDead = true;
							continue;
						}
						hasKey = setKey(kb, GK_SEL, ins.a, ins.b, ins.c, 0, 0);
					case _:
				}

				if (hasKey) {
					var prevId = vmap.get(kb);
					if (prevId != -2) {
						if (!noResultGuard) {
							subst[ins.id] = prevId;
							anySubst = true;
						}
						ins.dead = true;
						anyDead = true;
						continue;
					} else {
						putScoped(kb, ins.id);
						if (op == SsaOp.GUARD_OBJ_SHAPE) {
							pushObjGuard(shapeEp + ":" + ins.a, ins.id, [ins.imm]);
							if (Val.Heap.isShapeStable(ins.imm)) pushStable(ins.a, ins.id, [ins.imm]);
						} else if (op == SsaOp.GUARD_ARR && ins.imm >= 0) {
							putKey(GK_GA, arrEp, ins.a, -1, 0, 0, ins.id);
						}
					}
				}

				// Update epochs on side-effecting ops (and store-to-load forward STORE_SLOT / STORE_GLOB!)
				switch op {
					case SsaOp.STORE_SLOT:
						escapeLocal(ins.b);
						var nep = ++nextEpoch;
						setSlotEp(ins.imm, nep);
						putKey(GK_LS, nep, ins.a, ins.imm, 0, 0, ins.b);
						if (ins.imm2 > 0) {
							shapeEp = ++nextEpoch;
							var gi = fn.insts[ins.a];
							if (gi.op == SsaOp.GUARD_OBJ_SHAPE || gi.op == SsaOp.GUARD_OBJ_SHAPES) {
								var objV = resolve(gi.a);
								putKey(GK_GS, shapeEp, objV, ins.imm2, 0, 0, ins.a);
								pushObjGuard(shapeEp + ":" + objV, ins.a, [ins.imm2]);
								if (Val.Heap.isShapeStable(ins.imm2)) pushStable(objV, ins.a, [ins.imm2]);
							}
							if (ptrToObj.exists(ins.a)) {
								var ov = ptrToObj.get(ins.a);
								if (localShape.exists(ov) && localShape.get(ov) >= 0) setLocal(ov, ins.imm2, ins.a);
							}
						}
					case SsaOp.LOAD_SLOT | SsaOp.GUARD_OBJ_SHAPE:
					case SsaOp.ARR_PUSH_FAST | SsaOp.ARR_POP_FAST:
						escapeLocal(ins.a); escapeLocal(ins.b);
						arrEp = ++nextEpoch;
						elemEp = ++nextEpoch;
					case SsaOp.GUARD_BOUNDS:
						if (ins.imm == 1) arrEp = ++nextEpoch;
					case SsaOp.STORE_GLOB:
						escapeLocal(ins.a);
						globEp = ++nextEpoch;
						putKey(GK_LG, globEp, ins.imm, 0, 0, 0, ins.a);
					case SsaOp.STORE_UPVAL:
						escapeLocal(ins.a);
						upvalEp = ++nextEpoch;
						putKey(GK_LU, upvalEp, ins.imm, ins.b, 0, 0, ins.a);
					case SsaOp.STORE_CELL:
						escapeLocal(ins.b);
						upvalEp = ++nextEpoch;
						putKey(GK_LC, upvalEp, ins.a, 0, 0, 0, ins.b);
					case SsaOp.NEW_CELL_H:
						// (a new cell: nothing else changes; its value is known until the next cell write)
						escapeLocal(ins.a);
						putKey(GK_LC, upvalEp, ins.id, 0, 0, 0, ins.a);
					case SsaOp.CLOSURE_H:
						if (ins.args != null) for (av in ins.args) escapeLocal(av);
					case SsaOp.STORE_ARR_I32 | SsaOp.STORE_ARR_F64 | SsaOp.STORE_ARR_VAL | SsaOp.STORE_ARR_INT_HOLEY | SsaOp.STORE_ARR_I32_HOLEY:
						escapeLocal(ins.c);
						elemEp = ++nextEpoch;
					case SsaOp.NEW_OBJ_H:
						var rsh = ins.imm == 2 ? Val.Heap.rootShape2 : (ins.imm == 8 ? Val.Heap.rootShape8 : Val.Heap.rootShape);
						setLocal(ins.id, Mem.getI32(rsh, Val.SH_ID), -1);
					case SsaOp.ALLOC_CTOR_OBJ:
						escapeLocal(ins.a); escapeLocal(ins.b);
						setLocal(ins.id, 0, -1);
						allocBlk.set(ins.id, bid);
					case SsaOp.NEW_ARR_H:
						escapeLocal(ins.a); escapeLocal(ins.b);
						if (ins.args != null) for (av in ins.args) escapeLocal(av);
					case _:
						escapeLocal(ins.a); escapeLocal(ins.b); escapeLocal(ins.c);
						if (ins.args != null) for (av in ins.args) escapeLocal(av);
						if (SsaOp.isCall(op)) {
							shapeEp = ++nextEpoch;
							arrEp = ++nextEpoch;
							elemEp = ++nextEpoch;
							globEp = ++nextEpoch;
							if (canInvalidate(op)) {
								depEp = ++nextEpoch;
								helperEp = -1;
								if (ins.id < depsKills.length && depsKills[ins.id] == 1) { callRegions.push(depEp); callRegions.push(bid); callRegions.push(insIdx); }
								if ((op == SsaOp.CALL_IC || op == SsaOp.CALL_NEW_IC) && ins.callPostDeopt >= 0) {
									epAnchor.set(depEp, {blk: bid, after: ins.id, call: ins, deopt: -2});
								} else if (ins.epochDeopt >= 0 && deoptAlive(ins.epochDeopt)) {
									epAnchor.set(depEp, {blk: bid, after: ins.id, call: null, deopt: ins.epochDeopt});
								} else {
									helperEp = depEp;
								}
							}
							upvalEp = ++nextEpoch;
							baseSlotEp = ++nextEpoch;
							var keys = [for (k in slotEp.keys()) k];
							for (k in keys) setSlotEp(k, baseSlotEp);
						}
				}
			}

			// Update terminator operands
			if (b.termA >= 0) b.termA = resolve(b.termA);
			if (b.termB >= 0) b.termB = resolve(b.termB);

			for (k in childStart[bid]...childStart[bid + 1]) {
				dfs(childList[k], shapeEp, arrEp, globEp, baseSlotEp, upvalEp, elemEp, depEp);
			}

			restoreTo(mapMark);
			restoreSlotTo(slotMark);
			restoreGuardTo(guardMark);
			restoreStableTo(stableMark);
			restoreLocalTo(locMark);
		}

		if (fn.blocks[0].entryDeoptId >= 0) epAnchor.set(0, {blk: 0, after: -1, call: null, deopt: fn.blocks[0].entryDeoptId});
		dfs(0, 0, 0, 0, 0, 0, 0, 0);

		// The forced guards: one at the anchor of each call's region that has none, if a use of the cell follows
		// it before another call (needAfter: a path to a depUses instruction with no canInvalidate op on it)
		if (depsHoistedN > 0) for (id in depsHoistedAt.keys()) markDepUse(id);
		if (!anyDepUse && depsHoistedN == 0) callRegions = [];
		var entryNeeds = SsaArr.bools(callRegions.length > 0 ? nb : 0);
		inline function isKill(x:SsaInst):Bool return !x.dead && canInvalidate(x.op);
		// 1: a use comes first from position i in block b, 0: a call does, -1: neither (on to the successors)
		var anchoredGuard = SsaArr.bools(callRegions.length > 0 ? fn.insts.length : 0); // GUARD_DEPS moved to an anchor
		if (callRegions.length > 0) for (m in epMoves) if (m.g.id < anchoredGuard.length) anchoredGuard[m.g.id] = true;
		function scanFrom(b:SsaBlock, i:Int):Int {
			while (i < b.insts.length) {
				var x = b.insts[i++];
				// a check here (kept in place, or placed right before x) covers what follows
				if (x.op == SsaOp.GUARD_DEPS && !x.dead && !(x.id < anchoredGuard.length && anchoredGuard[x.id])) return 0;
				if (x.id < depChecked.length && depChecked[x.id]) return 0;
				if (x.id < depUses.length && depUses[x.id]) return 1;
				if (isKill(x)) return 0;
			}
			return depsHoistedN > 0 && depsHoistedEnd.exists(b.id) ? 1 : -1;
		}
		function succNeed(b:SsaBlock):Bool {
			for (s in b.succs) if (entryNeeds[s]) return true;
			return false;
		}
		var changed = callRegions.length > 0;
		var blockScan:Array<Int> = changed ? [for (b in fn.blocks) scanFrom(b, 0)] : [];
		while (changed) {
			changed = false;
			var ri = fn.rpo.length - 1;
			while (ri >= 0) {
				var bid = fn.rpo[ri--];
				if (entryNeeds[bid]) continue;
				var sc = blockScan[bid];
				if (sc == 1 || (sc == -1 && succNeed(fn.blocks[bid]))) { entryNeeds[bid] = true; changed = true; }
			}
		}
		var cri = 0;
		while (cri < callRegions.length) {
			var r = callRegions[cri], crBlk = callRegions[cri + 1], crAt = callRegions[cri + 2];
			cri += 3;
			var an = epAnchor.get(r);
			// the anchor: the call, or the end of its op later in the block
			var b = fn.blocks[crBlk], at = an != null ? an.after : b.insts[crAt].id, i = crAt;
			while (i < b.insts.length && b.insts[i].id != at) i++;
			var sc = scanFrom(b, i + 1);
			if (sc == 0 || (sc == -1 && !succNeed(b))) continue;
			if (epGuards.exists("gd:" + r + ":0")) continue;
			if (an != null && an.deopt == -2) an.deopt = postCallDeopt(an.call);
			if (an == null || an.deopt < 0) {
				if (SsaBuilder.trace) Sys.stderr().writeString('[ssa-fail] ${fn.p.name}#${fn.p.id}: no snapshot after a call for its dependency check\n');
				fn.depsBail = true;
				continue;
			}
			fn.deopts[an.deopt].weak = false;
			var eg = new SsaInst(fn.insts.length, SsaOp.GUARD_DEPS, SsaRep.VAL, an.blk);
			fn.insts.push(eg);
			eg.deoptId = an.deopt;
			epMoves.push({blk: an.blk, after: an.after, g: eg});
			epGuards.set("gd:" + r + ":0", true);
		}

		if (epMoves.length > 0) {
			var moved = new Map<Int, Bool>();
			var atStart = new Map<Int, Array<SsaInst>>();
			var after = new Map<Int, Array<SsaInst>>();
			for (m in epMoves) {
				moved.set(m.g.id, true);
				var tbl = m.after < 0 ? atStart : after;
				var k = m.after < 0 ? m.blk : m.after;
				if (!tbl.exists(k)) tbl.set(k, []);
				tbl.get(k).push(m.g);
				m.g.blk = m.blk;
			}
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				var nl:Array<SsaInst> = [];
				var changed = false;
				var startAt = 0;
				if (atStart.exists(bid)) {
					// Place after the LAST PARAM (which may follow CONST_VALs in entry B0) so entry deopt snapshots see all PARAMs defined!
					var lastParam = -1;
					for (si in 0...b.insts.length) if (!b.insts[si].dead && b.insts[si].op == SsaOp.PARAM) lastParam = si;
					var stopAt = lastParam + 1;
					while (startAt < stopAt) nl.push(b.insts[startAt++]);
					while (startAt < b.insts.length && b.insts[startAt].dead) nl.push(b.insts[startAt++]);
					for (g in atStart.get(bid)) nl.push(g);
					changed = true;
				}
				for (si in startAt...b.insts.length) {
					var ins = b.insts[si];
					if (moved.exists(ins.id)) {
						changed = true;
						continue;
					}
					nl.push(ins);
					if (after.exists(ins.id)) { for (g in after.get(ins.id)) nl.push(g); changed = true; }
				}
				if (changed) b.insts = nl;
			}
		}

		if (anySubst) {
			// Apply remaining substitutions to Phis & deopt snapshots!
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				for (phi in b.phis) {
					if (phi.dead) continue;
					for (i in 0...phi.args.length) phi.args[i] = resolve(phi.args[i]);
				}
			}
			for (d in fn.deopts) {
				for (i in 0...d.vals.length) d.vals[i] = resolve(d.vals[i]);
				if (d.fnValId >= 0) d.fnValId = resolve(d.fnValId);
				if (d.ctorThisValId >= 0) d.ctorThisValId = resolve(d.ctorThisValId);
				if (d.virtObjs != null) {
					for (vo in d.virtObjs) {
						if (vo.ntValId >= 0) vo.ntValId = resolve(vo.ntValId);
						// A negative field is SsaSra's nested-object sentinel -(matId + 10): keep it.
						for (k in 0...vo.fieldVals.length) if (vo.fieldVals[k] >= 0) vo.fieldVals[k] = resolve(vo.fieldVals[k]);
					}
				}
			}
		}
		if (anySubst || anyDead) {
			// Remove dead instructions from blocks
			for (bid in fn.rpo) {
				var b = fn.blocks[bid];
				var keep:Array<SsaInst> = [];
				for (ins in b.insts) if (!ins.dead) keep.push(ins);
				b.insts = keep;
			}
		}
	}

	// ---- Bounds Check Elimination (MOD_I32_POS, canonical loop IVs, and preheader GUARD_RANGE hoisting) ----
	static function runBce(fn:SsaFunc, idom:Array<Int>, loops:Array<SsaLoop>) {
		// 1. Collect proven bounds from canonical loops: (ivId, boundId, bodyDomBlk)
		var ivBounds:Array<{iv:Int, bound:Int, domBlk:Int}> = [];

		for (L in loops) {
			var hb = fn.blocks[L.header];
			if (hb.preds.length != 2 || L.preheader < 0) continue;
			var condBlk = hb;
			var hops = 0;
			while (condBlk.term == SsaTerm.JUMP && hops < 8) {
				var nxt = fn.blocks[condBlk.termT0];
				if (!L.body.exists(nxt.id) || nxt.preds.length != 1) break;
				condBlk = nxt;
				hops++;
			}
			if (condBlk.term != SsaTerm.BRANCH_I32) continue;
			var preIdx = hb.preds.indexOf(L.preheader);
			if (preIdx < 0) continue;
			var backIdx = 1 - preIdx;
			var s0In = L.body.exists(condBlk.termT0);
			var s1In = L.body.exists(condBlk.termT1);
			if (s0In == s1In) continue;
			var bodyBlk = s0In ? condBlk.termT0 : condBlk.termT1;
			var cmp = condBlk.termCmp;
			// Normalize condition that enters `bodyBlk`
			var enterCmp = s0In ? cmp : invertCmp(cmp);
			var lhs = condBlk.termA;
			var rhs = condBlk.termB;

			// Case A: Forward loop: enter when `iv < bound` or `iv <= bound` (or reversed),
			// iv = PHI(init, ADD_I32[_OVF](iv, k > 0))
			var candIv = -1;
			var candBound = -1;
			var isFwd = false;
			var isIncl = false;
			if (enterCmp == SsaCmp.LT || enterCmp == SsaCmp.NGTE) {
				candIv = lhs; candBound = rhs; isFwd = true; isIncl = false;
			} else if (enterCmp == SsaCmp.GT || enterCmp == SsaCmp.NLTE) {
				candIv = rhs; candBound = lhs; isFwd = true; isIncl = false;
			} else if (enterCmp == SsaCmp.LTE || enterCmp == SsaCmp.NGT) {
				candIv = lhs; candBound = rhs; isFwd = true; isIncl = true;
			} else if (enterCmp == SsaCmp.GTE || enterCmp == SsaCmp.NLT) {
				candIv = rhs; candBound = lhs; isFwd = true; isIncl = true;
			}

			if (isFwd && candIv >= 0 && candBound >= 0 && !L.body.exists(fn.insts[candBound].blk)) {
				var ivIns = fn.insts[candIv];
				if (ivIns.op == SsaOp.PHI && ivIns.blk == L.header && ivIns.rep == SsaRep.I32 && ivIns.args.length == 2) {
					var initId = ivIns.args[preIdx];
					var stepId = ivIns.args[backIdx];
					var st = fn.insts[stepId];
					var stepK = 0;
					if (st.op == SsaOp.ADD_I32_OVF || st.op == SsaOp.ADD_I32) {
						var other = st.a == candIv ? st.b : (st.b == candIv ? st.a : -1);
						if (other >= 0 && fn.insts[other].op == SsaOp.CONST_I32 && fn.insts[other].imm > 0) {
							stepK = fn.insts[other].imm;
						}
					}
					if (!isIncl && stepK > 0 && isNonNeg(fn, initId)) {
						ivBounds.push({iv: candIv, bound: candBound, domBlk: bodyBlk});
					}
					// If primary IV has step +1 and `<` bound, `candIv < bound <= INT_MAX` -> `candIv + 1` can NEVER overflow!
					if (!isIncl && stepK == 1 && st.op == SsaOp.ADD_I32_OVF) {
						st.op = SsaOp.ADD_I32;
						st.deoptId = -1;
					}

					// Preheader 64-bit GUARD_RANGE hoisting for step +1 loops (primary + lockstep secondary IVs!)
					if (stepK == 1 && !L.body.exists(fn.insts[initId].blk)) {
						// Only hoist when loop has no early exits inside the body (avoids spurious deopts on early break)
						var singleExit = true;
						for (bid in L.bodyList) {
							if (bid == L.header) continue;
							var b0 = fn.blocks[bid];
							if (b0.term == SsaTerm.RET || b0.term == SsaTerm.DEOPT) { singleExit = false; break; }
							for (s in b0.succs) if (!L.body.exists(s)) { singleExit = false; break; }
							if (!singleExit) break;
						}
						if (singleExit) {
							// Collect primary + secondary lockstep step-+1 IVs in L.header
							var ivInitMap:Map<Int, Int> = new Map();
							var ivStepMap:Map<Int, SsaInst> = new Map();
							ivInitMap.set(candIv, initId);
							ivStepMap.set(candIv, st);
							for (phi in hb.phis) {
								if (phi.dead || phi.id == candIv || phi.rep != SsaRep.I32 || phi.args.length != 2) continue;
								var sInit = phi.args[preIdx];
								var sStep = phi.args[backIdx];
								if (L.body.exists(fn.insts[sInit].blk)) continue;
								var sst = fn.insts[sStep];
								if (sst.op == SsaOp.ADD_I32_OVF || sst.op == SsaOp.ADD_I32) {
									var sOther = sst.a == phi.id ? sst.b : (sst.b == phi.id ? sst.a : -1);
									if (sOther >= 0 && fn.insts[sOther].op == SsaOp.CONST_I32 && fn.insts[sOther].imm == 1) {
										ivInitMap.set(phi.id, sInit);
										ivStepMap.set(phi.id, sst);
									}
								}
							}

							// Group GUARD_BOUNDS in bodyBlk (unconditionally executed each iter) by (baseInit, lenId)
							var groups:Map<String, {baseIv:Int, baseInit:Int, lenId:Int, minOff:Int, maxOff:Int, guards:Array<SsaInst>, safeAdds:Array<SsaInst>}> = new Map();
							var groupKeys:Array<String> = [];
							var bb = fn.blocks[bodyBlk];
							for (ins in bb.insts) {
								if (ins.dead || ins.op != SsaOp.GUARD_BOUNDS || ins.imm != 0) continue;
								var lenId = ins.b;
								if (L.body.exists(fn.insts[lenId].blk)) continue; // len must be loop-invariant
								// Skip if already eliminated by exact identity Pattern 2
								if (!isIncl && isNonNeg(fn, initId) && ins.a == candIv && lenId == candBound) continue;

								// Match idx = baseIv + off (off in [-32768, 32767]) OR idx = baseIv(init=0) + invVal
								var baseIv = -1;
								var baseInit = -1;
								var off = 0;
								var safeAdd:SsaInst = null;
								if (ivInitMap.exists(ins.a)) {
									baseIv = ins.a;
									baseInit = ivInitMap.get(baseIv);
									off = 0;
								} else {
									var idxIns = fn.insts[ins.a];
									if (idxIns.op == SsaOp.ADD_I32 || idxIns.op == SsaOp.ADD_I32_OVF) {
										if (ivInitMap.exists(idxIns.a) && idxIns.b >= 0 && fn.insts[idxIns.b].op == SsaOp.CONST_I32) {
											baseIv = idxIns.a; baseInit = ivInitMap.get(baseIv); off = fn.insts[idxIns.b].imm;
										} else if (ivInitMap.exists(idxIns.b) && idxIns.a >= 0 && fn.insts[idxIns.a].op == SsaOp.CONST_I32) {
											baseIv = idxIns.b; baseInit = ivInitMap.get(baseIv); off = fn.insts[idxIns.a].imm;
										} else if (ivInitMap.exists(idxIns.a) && idxIns.b >= 0 && !L.body.exists(fn.insts[idxIns.b].blk) && fn.insts[idxIns.b].rep == SsaRep.I32) {
											var bi0 = ivInitMap.get(idxIns.a);
											if (fn.insts[bi0].op == SsaOp.CONST_I32 && fn.insts[bi0].imm == 0) {
												baseIv = idxIns.a; baseInit = idxIns.b; off = 0; safeAdd = idxIns;
											}
										} else if (ivInitMap.exists(idxIns.b) && idxIns.a >= 0 && !L.body.exists(fn.insts[idxIns.a].blk) && fn.insts[idxIns.a].rep == SsaRep.I32) {
											var bi0 = ivInitMap.get(idxIns.b);
											if (fn.insts[bi0].op == SsaOp.CONST_I32 && fn.insts[bi0].imm == 0) {
												baseIv = idxIns.b; baseInit = idxIns.a; off = 0; safeAdd = idxIns;
											}
										}
									} else if (idxIns.op == SsaOp.SUB_I32 || idxIns.op == SsaOp.SUB_I32_OVF) {
										if (ivInitMap.exists(idxIns.a) && idxIns.b >= 0 && fn.insts[idxIns.b].op == SsaOp.CONST_I32) {
											baseIv = idxIns.a; baseInit = ivInitMap.get(baseIv); off = -fn.insts[idxIns.b].imm;
										}
									}
								}
								if (baseIv < 0 || baseInit < 0 || off < -32768 || off > 32767) continue;

								var gkey = baseInit + ":" + lenId;
								var g = groups.get(gkey);
								if (g == null) {
									g = {baseIv: baseIv, baseInit: baseInit, lenId: lenId, minOff: off, maxOff: off, guards: [ins], safeAdds: safeAdd != null ? [safeAdd] : []};
									groups.set(gkey, g);
									groupKeys.push(gkey);
								} else {
									if (off < g.minOff) g.minOff = off;
									if (off > g.maxOff) g.maxOff = off;
									g.guards.push(ins);
									if (safeAdd != null) g.safeAdds.push(safeAdd);
								}
							}

							if (groupKeys.length > 0) {
								var phDeoptId = buildPreheaderDeopt(fn, L);
								if (phDeoptId >= 0) {
									var ph = fn.blocks[L.preheader];
									for (gk in groupKeys) {
										var g = groups.get(gk);
										var gr = fn.addInst(ph, SsaOp.GUARD_RANGE, SsaRep.VAL);
										gr.args = [initId, candBound, g.baseInit, g.lenId];
										gr.imm = g.minOff;
										gr.imm2 = g.maxOff;
										gr.imm64 = isIncl ? (1 : I64) : (0 : I64);
										gr.deoptId = phDeoptId;
										for (gi in g.guards) gi.dead = true;
										for (sa in g.safeAdds) if (sa.op == SsaOp.ADD_I32_OVF) { sa.op = SsaOp.ADD_I32; sa.deoptId = -1; }
										// baseIv + maxOff < len <= INT_MAX on every iteration, so with maxOff >= 1 the step +1 cannot overflow
										if (g.maxOff >= 1 && g.baseInit == ivInitMap.get(g.baseIv)) {
											var sst = ivStepMap.get(g.baseIv);
											if (sst != null && sst.op == SsaOp.ADD_I32_OVF) {
												sst.op = SsaOp.ADD_I32;
												sst.deoptId = -1;
											}
										}
									}
									// Strip dead guards from bodyBlk
									var keepBb:Array<SsaInst> = [];
									for (ins in bb.insts) if (!ins.dead) keepBb.push(ins);
									bb.insts = keepBb;
								}
							}
						}
					}
				}
			}

			// Case B: Reverse loop: enter when `iv >= 0`, iv = PHI(SUB_I32_OVF(bound, 1), SUB_I32_OVF(iv, k > 0))
			var revIv = -1;
			if ((enterCmp == SsaCmp.GTE || enterCmp == SsaCmp.NLT) && rhs >= 0 && fn.insts[rhs].op == SsaOp.CONST_I32 && fn.insts[rhs].imm == 0) {
				revIv = lhs;
			} else if ((enterCmp == SsaCmp.LTE || enterCmp == SsaCmp.NGT) && lhs >= 0 && fn.insts[lhs].op == SsaOp.CONST_I32 && fn.insts[lhs].imm == 0) {
				revIv = rhs;
			}
			if (revIv >= 0) {
				var ivIns = fn.insts[revIv];
				if (ivIns.op == SsaOp.PHI && ivIns.blk == L.header && ivIns.rep == SsaRep.I32 && ivIns.args.length == 2) {
					var initIns = fn.insts[ivIns.args[preIdx]];
					var stIns = fn.insts[ivIns.args[backIdx]];
					if (initIns.op == SsaOp.SUB_I32_OVF && initIns.b >= 0 && fn.insts[initIns.b].op == SsaOp.CONST_I32 && fn.insts[initIns.b].imm >= 1
						&& stIns.op == SsaOp.SUB_I32_OVF && stIns.a == revIv && stIns.b >= 0 && fn.insts[stIns.b].op == SsaOp.CONST_I32 && fn.insts[stIns.b].imm > 0) {
						ivBounds.push({iv: revIv, bound: initIns.a, domBlk: bodyBlk});
					}
				}
			}
		}

		// 2. Eliminate proven-in-bounds GUARD_BOUNDS
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var changed = false;
			for (ins in b.insts) {
				if (ins.dead || ins.op != SsaOp.GUARD_BOUNDS || ins.imm != 0) continue;
				var idxId = ins.a;
				var lenId = ins.b;
				var idxIns = fn.insts[idxId];
				// Pattern 1: idx = MOD_I32_POS(x, len) -> guaranteed 0 <= idx < len!
				if ((idxIns.op == SsaOp.MOD_I32_POS || idxIns.op == SsaOp.MOD_U32) && idxIns.b == lenId) {
					ins.dead = true;
					changed = true;
					continue;
				}
				// Pattern 2: canonical loop IV 0 <= iv < bound where bound == len!
				for (ib in ivBounds) {
					if (ib.iv == idxId && ib.bound == lenId && dominates(idom, ib.domBlk, bid)) {
						ins.dead = true;
						changed = true;
						break;
					}
				}
			}
			if (changed) {
				var keep:Array<SsaInst> = [];
				for (ins in b.insts) if (!ins.dead) keep.push(ins);
				b.insts = keep;
			}
		}
	}

	static function isNonNeg(fn:SsaFunc, vid:Int):Bool {
		var ins = fn.insts[vid];
		if (ins.op == SsaOp.CONST_I32) return ins.imm >= 0;
		if (ins.op == SsaOp.MOD_I32_POS || ins.op == SsaOp.MOD_U32 || ins.op == SsaOp.LOAD_ARR_LEN) return true;
		if (ins.op == SsaOp.BAND_I32) {
			if (ins.a >= 0 && fn.insts[ins.a].op == SsaOp.CONST_I32 && fn.insts[ins.a].imm >= 0) return true;
			if (ins.b >= 0 && fn.insts[ins.b].op == SsaOp.CONST_I32 && fn.insts[ins.b].imm >= 0) return true;
		}
		return false;
	}

	static function isSafeIfConvInst(fn:SsaFunc, ins:SsaInst, tId:Int, fId:Int):Bool {
		if (ins.deoptId >= 0 || SsaOp.hasSideEffect(ins.op)) return false;
		return switch (ins.op) {
			case SsaOp.CONST_I32 | SsaOp.CONST_VAL | SsaOp.CONST_F64 | SsaOp.MOV
				| SsaOp.ADD_I32 | SsaOp.SUB_I32 | SsaOp.BAND_I32 | SsaOp.BOR_I32 | SsaOp.BXOR_I32
				| SsaOp.SHL_I32 | SsaOp.SAR_I32 | SsaOp.USHR_VAL | SsaOp.CMP_I32
				| SsaOp.BOX_I32 | SsaOp.BOX_BOOL | SsaOp.IS_NULLISH | SsaOp.TRUTHY | SsaOp.LNOT_BOOL
				| SsaOp.SELECT:
				true;
			case SsaOp.LOAD_SLOT:
				ins.a >= 0 && fn.insts[ins.a].blk != tId && fn.insts[ins.a].blk != fId;
			default:
				false;
		}
	}

	static function runIfConvert(fn:SsaFunc):Bool {
		var changed = false;
		var subst:Array<Int> = null;
		for (bid in fn.rpo) {
			var cb = fn.blocks[bid];
			if (cb.term != SsaTerm.BRANCH_BOOL || cb.termA < 0) continue;
			var tId = cb.termT0;
			var fId = cb.termT1;
			if (tId < 0 || fId < 0 || tId == fId) continue;
			var tb = fn.blocks[tId];
			var fb = fn.blocks[fId];
			if (tb.preds.length != 1 || fb.preds.length != 1) continue;
			if (tb.preds[0] != bid || fb.preds[0] != bid) continue;
			if (tb.phis.length != 0 || fb.phis.length != 0) continue;
			if (tb.term != SsaTerm.JUMP || fb.term != SsaTerm.JUMP) continue;
			if (tb.termA >= 0 || fb.termA >= 0) continue;
			var jId = tb.termT0;
			if (jId < 0 || jId != fb.termT0 || jId == bid || jId == tId || jId == fId) continue;
			var jb = fn.blocks[jId];
			if (jb.preds.length != 2) continue;
			var tIdx = jb.preds[0] == tId ? 0 : (jb.preds[1] == tId ? 1 : -1);
			var fIdx = jb.preds[0] == fId ? 0 : (jb.preds[1] == fId ? 1 : -1);
			if (tIdx < 0 || fIdx < 0 || tIdx == fIdx) continue;

			// Check live Phis in merge block: 1..2 GPR Phis (no F64)
			var livePhis:Array<SsaInst> = [];
			var phiOk = true;
			for (phi in jb.phis) {
				if (phi.dead) continue;
				if (phi.rep == SsaRep.F64 || phi.args == null || phi.args.length != 2) { phiOk = false; break; }
				livePhis.push(phi);
			}
			if (!phiOk || livePhis.length < 1 || livePhis.length > 2) continue;

			// Check arm instructions: at most 2 live pure/trapping-free instructions per arm
			var tLive:Array<SsaInst> = [];
			var fLive:Array<SsaInst> = [];
			var armsOk = true;
			for (ins in tb.insts) {
				if (ins.dead) continue;
				if (!isSafeIfConvInst(fn, ins, tId, fId)) { armsOk = false; break; }
				tLive.push(ins);
			}
			if (!armsOk || tLive.length > 2) continue;
			for (ins in fb.insts) {
				if (ins.dead) continue;
				if (!isSafeIfConvInst(fn, ins, tId, fId)) { armsOk = false; break; }
				fLive.push(ins);
			}
			if (!armsOk || fLive.length > 2) continue;

			// Hoist arm instructions into cb, emit SELECTs, collapse diamond!
			var condV = cb.termA;
			for (ins in tLive) { ins.blk = bid; cb.insts.push(ins); }
			for (ins in fLive) { ins.blk = bid; cb.insts.push(ins); }
			if (subst == null) subst = SsaArr.ints(fn.insts.length, -1);
			for (phi in livePhis) {
				var tv = phi.args[tIdx];
				var fv = phi.args[fIdx];
				if (tv == fv) {
					subst[phi.id] = tv;
				} else {
					var sel = fn.addInst(cb, SsaOp.SELECT, phi.rep);
					sel.a = condV;
					sel.b = tv;
					sel.c = fv;
					while (subst.length <= sel.id) subst.push(-1);
					subst[phi.id] = sel.id;
				}
				phi.dead = true;
			}
			jb.phis = [];
			jb.preds = [bid];
			tb.insts = []; tb.succs = []; tb.preds = []; tb.term = SsaTerm.NONE;
			fb.insts = []; fb.succs = []; fb.preds = []; fb.term = SsaTerm.NONE;
			cb.term = SsaTerm.JUMP;
			cb.termT0 = jId;
			cb.termT1 = -1;
			cb.termA = -1;
			cb.termB = -1;
			cb.termCmp = 0;
			cb.succs = [jId];
			changed = true;
		}
		if (changed) SsaBuilder.replaceAll(fn, subst);
		return changed;
	}

	public static inline function invertCmp(cmp:Int):Int {
		return switch cmp {
			case SsaCmp.LT:   SsaCmp.GTE;
			case SsaCmp.LTE:  SsaCmp.GT;
			case SsaCmp.GT:   SsaCmp.LTE;
			case SsaCmp.GTE:  SsaCmp.LT;
			case SsaCmp.EQ:   SsaCmp.NEQ;
			case SsaCmp.NEQ:  SsaCmp.EQ;
			case SsaCmp.NLT:  SsaCmp.LT;
			case SsaCmp.NLTE: SsaCmp.LTE;
			case SsaCmp.NGT:  SsaCmp.GT;
			case _:           SsaCmp.GTE;
		};
	}
}

// An open-addressing hash table from GVN keys (GvnTable.W ints: a tag, then its operands) to value ids.
// get answers -2 for a key not in it.
@:hxmc.unsafe(gc)
class GvnTable {
	public static inline var W = 6;
	var keys:Array<Int>;
	var vals:Array<Int>;
	var state:Array<Int>; // 0 empty, 1 used, 2 removed
	var mask:Int = 0;
	var filled:Int = 0; // used or removed

	public function new() alloc(64);

	function alloc(cap:Int) {
		keys = [];
		keys.resize(cap * W);
		vals = [];
		vals.resize(cap);
		state = [];
		state.resize(cap);
		mask = cap - 1;
		filled = 0;
	}

	inline function hash(k:Array<Int>):Int {
		var h = k[0];
		for (i in 1...W) h = (h ^ k[i]) * 0x01000193;
		return h ^ (h >>> 16);
	}

	inline function same(slot:Int, k:Array<Int>):Bool {
		var o = slot * W;
		return keys[o] == k[0] && keys[o + 1] == k[1] && keys[o + 2] == k[2] && keys[o + 3] == k[3]
			&& keys[o + 4] == k[4] && keys[o + 5] == k[5];
	}

	// the slot holding k, or -1
	function find(k:Array<Int>):Int {
		var i = hash(k) & mask;
		while (true) {
			var st = state[i];
			if (st == 0) return -1;
			if (st == 1 && same(i, k)) return i;
			i = (i + 1) & mask;
		}
	}

	public function get(k:Array<Int>):Int {
		var i = find(k);
		return i < 0 ? -2 : vals[i];
	}

	public inline function set(k:Array<Int>, v:Int) put(k, v);

	// set k to v; its value before (-2: none)
	public function put(k:Array<Int>, v:Int):Int {
		if ((filled + 1) * 2 > mask + 1) grow();
		var i = hash(k) & mask;
		var free = -1;
		while (true) {
			var st = state[i];
			if (st == 0) break;
			if (st == 1) {
				if (same(i, k)) {
					var prev = vals[i];
					vals[i] = v;
					return prev;
				}
			} else if (free < 0) free = i;
			i = (i + 1) & mask;
		}
		if (free >= 0) i = free else filled++;
		state[i] = 1;
		vals[i] = v;
		var o = i * W;
		for (j in 0...W) keys[o + j] = k[j];
		return -2;
	}

	public function remove(k:Array<Int>) {
		var i = find(k);
		if (i < 0) return;
		if (state[(i + 1) & mask] != 0) {
			state[i] = 2;
			return;
		}
		// no probe runs past i, nor past the removed slots just before it: empty them all
		state[i] = 0;
		filled--;
		var j = (i - 1) & mask;
		while (state[j] == 2) {
			state[j] = 0;
			filled--;
			j = (j - 1) & mask;
		}
	}

	function grow() {
		var ok = keys, ov = vals, os = state, ocap = mask + 1;
		var live = 0;
		for (i in 0...ocap) if (os[i] == 1) live++;
		var cap = ocap;
		while (live * 4 >= cap) cap *= 2;
		alloc(cap);
		var k = [0, 0, 0, 0, 0, 0];
		for (i in 0...ocap) if (os[i] == 1) {
			for (j in 0...W) k[j] = ok[i * W + j];
			set(k, ov[i]);
		}
	}
}

// The dominator tree given by `idom` as DFS intervals: dominates(a, b) as SsaOpt.dominates gives
// it, in constant time. Blocks outside the tree (unreachable) dominate and are dominated by none but
// themselves.
@:hxmc.unsafe(gc)
class SsaDomTree {
	// DFS numbers + 1 (0: not in the tree); first/next: each block's first child and next sibling + 1
	var pre:Array<Int> = [];
	var post:Array<Int> = [];

	public function new(fn:SsaFunc, idom:Array<Int>) {
		var nb = fn.blocks.length;
		pre.resize(nb);
		post.resize(nb);
		var first:Array<Int> = [];
		first.resize(nb);
		var next:Array<Int> = [];
		next.resize(nb);
		var i = fn.rpo.length - 1;
		while (i >= 0) {
			var b = fn.rpo[i];
			var d = idom[b];
			if (b != 0 && d >= 0 && d != b) { next[b] = first[d]; first[d] = b + 1; }
			i--;
		}
		var t = 1;
		var stk:Array<Int> = [];
		stk.resize(nb);
		var sp = 1;
		stk[0] = 0;
		pre[0] = t++;
		while (sp > 0) {
			var x = stk[sp - 1];
			var c = first[x] - 1;
			if (c >= 0) {
				first[x] = next[c];
				pre[c] = t++;
				stk[sp++] = c;
			} else {
				post[x] = t++;
				sp--;
			}
		}
	}

	public inline function dominates(a:Int, b:Int):Bool
		return a == b || (pre[a] > 0 && pre[b] > 0 && pre[a] <= pre[b] && post[b] <= post[a]);
}

@:hxmc.unsafe(gc)
class SsaLoop {
	public var header:Int;
	public var preheader:Int = -1;
	public var body:Map<Int, Bool>;
	public var bodyList:Array<Int>;
	public var backEdges:Array<Int>;
	public var killMask:Int = 0;
	public var writtenSlots:Map<Int, Bool> = new Map();
	public var writtenShapeSlots:Map<String, Bool> = new Map();
	public var writtenAnyShapeSlots:Map<Int, Bool> = new Map();

	public function new(header:Int, body:Map<Int, Bool>, bodyList:Array<Int>, backEdges:Array<Int>) {
		this.header = header;
		this.body = body;
		this.bodyList = bodyList;
		this.backEdges = backEdges;
	}
}
