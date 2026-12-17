package helder.js.jit;

import helder.js.Ir;
import helder.js.Val;
import helder.js.jit.SsaIr;
import helder.js.jit.SsaOpt;
import hxmc.I64;

// Tier-2 SSA CFG-Wide Escape Analysis & Scalar Replacement of Aggregates (Slice 4):
//   - Identifies non-escaping NEW_OBJ_H and ALLOC_CTOR_OBJ allocations across branches and loops
//   - Replaces LOAD_SLOTs with tracked SSA field values (inserting Phis across if/else merges!)
//   - Deletes STORE_SLOTs, GUARD_OBJ_SHAPE checks, and heap allocations on the hot path
//   - Attaches SsaVirtObj descriptors to any reachable cold SsaDeopt so guard failures lazily
//     materialize the exact JS object (Deopt.exit, JitA64.matObj) before resuming in Vm.interpLoop!
@:hxmc.unsafe(gc)
class SsaSra {
	public static function run(fn:SsaFunc):Bool {
		// (the snapshots of a try's exceptions, SsaInst.excDeopt, do not record replaced objects)
		if (fn.p.hasCatch) return false;
		// A replaced container turns loads of its fields into the inner allocations themselves:
		// guards and escapes of those inners are only visible to a fresh analysis.
		var any = false;
		for (round in 0...32) {
			var k = runOnce(fn);
			if (k > 0) any = true;
			if (k != 2) break;
		}
		return any;
	}

	static function runOnce(fn:SsaFunc):Int {
		// 1. Find candidate allocations (NEW_OBJ_H and ALLOC_CTOR_OBJ)
		var cands:Array<Int> = [];
		var nv = fn.insts.length;
		var isCand = SsaArr.bools(nv);
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.NEW_OBJ_H || ins.op == SsaOp.ALLOC_CTOR_OBJ) {
					cands.push(ins.id);
					isCand[ins.id] = true;
				}
			}
		}
		if (cands.length == 0) return 0;

		// 2. Map GUARD_OBJ_SHAPE(allocId, sid) -> allocId
		var guardToAlloc:Map<Int, Int> = new Map();
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a >= 0 && ins.a < nv && isCand[ins.a]) {
					guardToAlloc.set(ins.id, ins.a);
				}
			}
		}

		// 3. Nested fixed-point escape analysis over all instructions, Phis, terminators
		var escaped = SsaArr.bools(nv); // by candidate
		var storeDeps:Array<{container:Int, val:Int}> = [];
		// value id -> its candidate + 1 (a candidate, or a shape guard of one), else 0
		var candPlus1:Array<Int> = [];
		candPlus1.resize(nv);
		for (aid in cands) candPlus1[aid] = aid + 1;
		for (gid in guardToAlloc.keys()) candPlus1[gid] = guardToAlloc.get(gid) + 1;
		inline function candOf(vid:Int):Int return vid >= 0 && vid < nv ? candPlus1[vid] - 1 : -1;
		// value id -> its candidate + 1 if it is a shape guard of one, else 0
		var guardPlus1:Array<Int> = [];
		guardPlus1.resize(nv);
		for (gid in guardToAlloc.keys()) guardPlus1[gid] = guardToAlloc.get(gid) + 1;
		inline function guardOf(vid:Int):Int return vid >= 0 && vid < nv ? guardPlus1[vid] - 1 : -1;
		inline function markEsc(vid:Int) {
			var c = candOf(vid);
			if (c >= 0) escaped[c] = true;
		}

		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (phi in b.phis) {
				if (phi.dead) continue;
				for (a in phi.args) markEsc(a);
			}
			for (ins in b.insts) {
				if (ins.dead) continue;
				switch ins.op {
					case SsaOp.GUARD_OBJ_SHAPE:
						// Allowed when ins.a is a candidate
					case SsaOp.LOAD_SLOT:
						if (guardOf(ins.a) >= 0) {
							if (ins.imm < 0 || ins.imm >= Val.OBJ_INLINE_N) escaped[guardOf(ins.a)] = true;
						} else {
							markEsc(ins.a);
						}
					case SsaOp.STORE_SLOT:
						var cont = guardOf(ins.a);
						if (cont >= 0) {
							if (ins.imm < 0 || ins.imm >= Val.OBJ_INLINE_N) escaped[cont] = true;
							var valC = candOf(ins.b);
							if (valC >= 0) {
								// Storing a candidate into another candidate only escapes if the container escapes!
								if (valC == cont) escaped[valC] = true
								else storeDeps.push({container: cont, val: valC});
							}
						} else {
							markEsc(ins.a);
							markEsc(ins.b);
						}
					case SsaOp.IS_NULLISH | SsaOp.IS_NULL | SsaOp.IS_UNDEF | SsaOp.TRUTHY:
						// Allowed on candidates (constant-folded!)
					case _:
						markEsc(ins.a);
						markEsc(ins.b);
						markEsc(ins.c);
						if (ins.args != null) for (a in ins.args) markEsc(a);
				}
			}
			markEsc(b.termA);
			markEsc(b.termB);
		}

		// Propagate escape through nested container -> value dependencies to a fixed point
		var propChanged = true;
		while (propChanged) {
			propChanged = false;
			for (dep in storeDeps) {
				if (escaped[dep.container] && !escaped[dep.val]) {
					escaped[dep.val] = true;
					propChanged = true;
				}
			}
		}

		// Order survivors OUTER-before-INNER so container STORE_SLOTs vanish before inner candidates run!
		var survivors:Array<Int> = [];
		for (aid in cands) if (!escaped[aid]) survivors.push(aid);
		var dt:SsaDomTree = null; // only once something may be replaced
		var anyReplaced = false;
		if (survivors.length > 0) {
			dt = new SsaDomTree(fn, SsaOpt.computeDom(fn));
			if (storeDeps.length > 0 && survivors.length > 1) {
				var outerCount:Map<Int, Int> = new Map();
				for (dep in storeDeps) {
					if (!escaped[dep.container] && !escaped[dep.val]) {
						outerCount.set(dep.container, (outerCount.exists(dep.container) ? outerCount.get(dep.container) : 0) + 1);
					}
				}
				survivors.sort((a, b) -> {
					var oa = outerCount.exists(a) ? outerCount.get(a) : 0;
					var ob = outerCount.exists(b) ? outerCount.get(b) : 0;
					return ob - oa;
				});
			}

			// 4. Scalar-replace each surviving candidate independently via forward RPO dataflow
			for (aid in survivors) {
				if (tryReplaceOne(fn, aid, dt, guardToAlloc)) {
					anyReplaced = true;
					for (dep in storeDeps) if (dep.container == aid) return 2;
				}
			}
		}

		// 5. Homogeneous PHI-cluster SRA (e.g. loop-carried Color = Color.add(...), Complex = w.mul(wlen))
		if (tryReplacePhiClusters(fn, dt)) {
			anyReplaced = true;
		}
		return anyReplaced ? 1 : 0;
	}

	// dt: null until needed
	static function tryReplacePhiClusters(fn:SsaFunc, dt:Null<SsaDomTree>):Bool {
		var nv = fn.insts.length; // ids at least nv: none of the below (added by replacePhiCluster)
		inline function has(set:Array<Bool>, id:Int):Bool return id >= 0 && id < nv && set[id];
		var isAlloc = SsaArr.bools(nv);
		var allocs:Array<Int> = [];
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (!ins.dead && (ins.op == SsaOp.NEW_OBJ_H || ins.op == SsaOp.ALLOC_CTOR_OBJ)) {
					isAlloc[ins.id] = true;
					allocs.push(ins.id);
				}
			}
		}
		if (allocs.length == 0) return false;

		// Optimistic fixed-point: find PHIs whose every incoming arg is an alloc, another candPhi, or a GUARD_OBJ_SHAPE of one
		var isPhiCand = SsaArr.bools(nv);
		var allPhis:Array<SsaInst> = [];
		for (bid in fn.rpo) {
			for (phi in fn.blocks[bid].phis) {
				if (!phi.dead && phi.args != null && phi.args.length > 0) {
					isPhiCand[phi.id] = true;
					allPhis.push(phi);
				}
			}
		}
		if (allPhis.length == 0) return false;

		function baseOf(vid:Int):Int {
			if (vid < 0) return -1;
			var ins = fn.insts[vid];
			if (ins != null && ins.op == SsaOp.GUARD_OBJ_SHAPE) return ins.a;
			return vid;
		}

		var ch = true;
		while (ch) {
			ch = false;
			for (phi in allPhis) {
				if (!has(isPhiCand, phi.id)) continue;
				var hasAllocArg = false;
				var ok = true;
				for (a in phi.args) {
					var b = baseOf(a);
					if (has(isAlloc, b)) { hasAllocArg = true; }
					else if (!has(isPhiCand, b)) { ok = false; break; }
				}
				if (!ok) {
					isPhiCand[phi.id] = false;
					ch = true;
				}
			}
		}
		var candPhis:Array<SsaInst> = [];
		for (phi in allPhis) if (has(isPhiCand, phi.id)) candPhis.push(phi);
		if (candPhis.length == 0) return false;

		// Map GUARD_OBJ_SHAPE(cand) -> cand
		var guardToCand:Map<Int, Int> = new Map();
		var guardPlus1:Array<Int> = []; // the same, + 1
		guardPlus1.resize(nv);
		inline function guardOf(vid:Int):Int return vid >= 0 && vid < nv ? guardPlus1[vid] - 1 : -1;
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (!ins.dead && ins.op == SsaOp.GUARD_OBJ_SHAPE && (has(isAlloc, ins.a) || has(isPhiCand, ins.a))) {
					guardToCand.set(ins.id, ins.a);
					guardPlus1[ins.id] = ins.a + 1;
				}
			}
		}

		// Escape analysis across allocs + candPhis
		var escaped = SsaArr.bools(nv);
		function candOf(vid:Int):Int {
			if (vid < 0) return -1;
			if (has(isAlloc, vid) || has(isPhiCand, vid)) return vid;
			return guardOf(vid);
		}
		function markEsc(vid:Int) {
			var c = candOf(vid);
			if (c >= 0) escaped[c] = true;
		}

		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (phi in b.phis) {
				if (phi.dead || has(isPhiCand, phi.id)) continue;
				for (a in phi.args) markEsc(a);
			}
			for (ins in b.insts) {
				if (ins.dead) continue;
				switch ins.op {
					case SsaOp.GUARD_OBJ_SHAPE:
					case SsaOp.LOAD_SLOT:
						if (guardOf(ins.a) >= 0) {
							if (ins.imm < 0 || ins.imm >= Val.OBJ_INLINE_N) escaped[guardOf(ins.a)] = true;
						} else {
							markEsc(ins.a);
						}
					case SsaOp.STORE_SLOT:
						var cont = guardOf(ins.a);
						// Allow STORE_SLOT only on allocs (inside their defBlk), never on PHIs
						if (cont >= 0 && has(isAlloc, cont) && ins.blk == fn.insts[cont].blk && ins.imm >= 0 && ins.imm < Val.OBJ_INLINE_N) {
							markEsc(ins.b);
						} else {
							markEsc(ins.a);
							markEsc(ins.b);
						}
					case SsaOp.IS_NULLISH | SsaOp.IS_NULL | SsaOp.IS_UNDEF | SsaOp.TRUTHY:
					case _:
						markEsc(ins.a); markEsc(ins.b); markEsc(ins.c);
						if (ins.args != null) for (a in ins.args) markEsc(a);
				}
			}
			markEsc(b.termA);
			markEsc(b.termB);
		}

		// Bidirectional escape propagation across candPhi edges
		ch = true;
		while (ch) {
			ch = false;
			for (phi in candPhis) {
				var pEsc = has(escaped, phi.id);
				for (a in phi.args) {
					var c = candOf(a);
					if (c < 0) continue;
					if (pEsc && !has(escaped, c)) { escaped[c] = true; ch = true; }
					if (!pEsc && has(escaped, c)) { escaped[phi.id] = true; pEsc = true; ch = true; }
				}
			}
		}

		// Collect surviving PHIs
		var survPhis:Array<SsaInst> = [];
		var isSurvPhi:Map<Int, Bool> = new Map();
		for (phi in candPhis) {
			if (!has(escaped, phi.id)) {
				survPhis.push(phi);
				isSurvPhi.set(phi.id, true);
			}
		}
		if (survPhis.length == 0) return false;

		// Build connected components of surviving PHIs + their incoming allocs
		var visited:Map<Int, Bool> = new Map();
		var adj:Map<Int, Array<Int>> = new Map();
		function addEdge(u:Int, v:Int) {
			if (!adj.exists(u)) adj.set(u, []);
			adj.get(u).push(v);
			if (!adj.exists(v)) adj.set(v, []);
			adj.get(v).push(u);
		}
		for (phi in survPhis) {
			for (a in phi.args) {
				var c = candOf(a);
				if (c >= 0 && !has(escaped, c)) addEdge(phi.id, c);
			}
		}

		var anyReplaced = false;
		for (seed in survPhis) {
			if (visited.exists(seed.id)) continue;
			var clPhis:Array<SsaInst> = [];
			var clAllocs:Array<Int> = [];
			var queue = [seed.id];
			visited.set(seed.id, true);
			while (queue.length > 0) {
				var cur = queue.pop();
				if (isSurvPhi.exists(cur)) clPhis.push(fn.insts[cur]);
				else if (has(isAlloc, cur)) clAllocs.push(cur);
				var nb = adj.get(cur);
				if (nb != null) for (nx in nb) if (!visited.exists(nx)) { visited.set(nx, true); queue.push(nx); }
			}
			if (clAllocs.length == 0 || clPhis.length == 0) continue;
			if (dt == null) dt = new SsaDomTree(fn, SsaOpt.computeDom(fn));
			if (replacePhiCluster(fn, dt, clPhis, clAllocs, guardToCand)) anyReplaced = true;
		}
		return anyReplaced;
	}

	// The snapshots instructions actually use (deoptId, call snapshots, block entry and terminator), parents included.
	// SsaInst.epochDeopt is not among them: it is only a place SsaOpt.runGvn may move an epoch guard to, so it must not
	// stop a replacement; dropEpochDeopts forgets those naming a replaced object instead.
	static function usedDeopts(fn:SsaFunc):Map<Int, Bool> {
		var live = new Map<Int, Bool>();
		function mark(did:Int) {
			while (did >= 0 && !live.exists(did)) { live.set(did, true); did = fn.deopts[did].parentDeoptId; }
		}
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			mark(b.entryDeoptId);
			mark(b.termDeopt);
			for (ins in b.insts) if (!ins.dead) { mark(ins.deoptId); mark(ins.callPreDeopt); mark(ins.callPostDeopt); mark(SsaOp.excDeoptOf(ins)); }
		}
		return live;
	}

	static function dropEpochDeopts(fn:SsaFunc, gone:Int->Bool) {
		function refs(did:Int):Bool {
			while (did >= 0) {
				var d = fn.deopts[did];
				if (gone(d.fnValId) || gone(d.ctorThisValId)) return true;
				for (v in d.vals) if (gone(v)) return true;
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					if (gone(vo.ntValId)) return true;
					for (v in vo.fieldVals) if (gone(v)) return true;
				}
				did = d.parentDeoptId;
			}
			return false;
		}
		for (ins in fn.insts) if (ins.epochDeopt >= 0 && refs(ins.epochDeopt)) ins.epochDeopt = -1;
	}

	static function replacePhiCluster(fn:SsaFunc, dt:SsaDomTree, clPhis:Array<SsaInst>, clAllocs:Array<Int>, guardToCand:Map<Int, Int>):Bool {
		// 1. Summarize every allocation in the cluster (must be immutable after its defBlk, identical final shape!)
		var inCluster:Map<Int, Bool> = new Map();
		for (p in clPhis) inCluster.set(p.id, true);
		for (a in clAllocs) inCluster.set(a, true);

		var objInfo:Map<Int, {isCtor:Bool, ntVal:Int, firstSid:Int, sid:Int, shPtr:I64, fields:Array<Int>}> = new Map();
		var deadGuards:Array<Int> = [];
		var deadStores:Array<Int> = [];
		var loadRepl:Map<Int, Int> = new Map();
		var foldConst:Map<Int, Int> = new Map();
		var allocDeoptSnaps:Map<Int, Array<{aid:Int, isCtor:Bool, ntVal:Int, slots:Array<Int>, ctorThis:Bool, sid:Int, shPtr:I64, fields:Array<Int>}>> = new Map();

		var clSid = -2;
		var clSh:I64 = (0 : I64);
		var clIsCtor = false;
		var clMaxFld = 0;

		for (aid in clAllocs) {
			var aIns = fn.insts[aid];
			var isCtor = aIns.op == SsaOp.ALLOC_CTOR_OBJ;
			var defBlk = aIns.blk;
			var firstSid = isCtor ? -1 : (aIns.imm == 2 ? 2 : (aIns.imm == 8 ? 3 : 1));
			var curSid = isCtor ? -1 : firstSid;
			var curSh:I64 = (0 : I64);
			var curF = SsaArr.ints(Val.OBJ_INLINE_N, -1);
			var seen = false;
			for (ins in fn.blocks[defBlk].insts) {
				if (ins.dead) continue;
				if (ins.id == aid) { seen = true; continue; }
				if (!seen) continue;
				// Check any deopt inside defBlk referencing aid
				if (ins.deoptId >= 0 && !(ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a == aid)) {
					var curD = ins.deoptId;
					while (curD >= 0) {
						var d = fn.deopts[curD];
						if (d.fnValId == aid) return false;
						if (guardToCand.get(d.ctorThisValId) == aid) return false;
						var hasCT = d.ctorThisValId == aid;
						var sls:Array<Int> = null;
						for (k in 0...d.vals.length) {
							if (d.vals[k] == aid) { if (sls == null) sls = []; sls.push(k); }
							else if (guardToCand.get(d.vals[k]) == aid) return false;
						}
						if (d.virtObjs != null) for (vo in d.virtObjs) {
							if (vo.ntValId == aid) return false;
							for (fv in vo.fieldVals) if (fv == aid || guardToCand.get(fv) == aid) return false;
						}
						if (sls != null || hasCT) {
							var mf = 0; for (j in 0...Val.OBJ_INLINE_N) if (curF[j] >= 0) mf = j + 1;
							if (mf > 0 && curSh == (0 : I64)) return false;
							if (!allocDeoptSnaps.exists(curD)) allocDeoptSnaps.set(curD, []);
							allocDeoptSnaps.get(curD).push({aid: aid, isCtor: isCtor, ntVal: isCtor ? aIns.a : -1, slots: sls != null ? sls : [], ctorThis: hasCT, sid: curSid, shPtr: curSh, fields: curF.copy()});
						}
						curD = d.parentDeoptId;
					}
				}
				if (ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a == aid) {
					if (curSid == -1) { firstSid = ins.imm; curSid = ins.imm; }
					else if (curSid != ins.imm) return false;
					deadGuards.push(ins.id);
				} else if (ins.op == SsaOp.STORE_SLOT && guardToCand.get(ins.a) == aid) {
					curF[ins.imm] = ins.b;
					if (ins.imm2 > 0) { curSid = ins.imm2; curSh = ins.imm64; }
					deadStores.push(ins.id);
				} else if (ins.op == SsaOp.LOAD_SLOT && guardToCand.get(ins.a) == aid) {
					if (curF[ins.imm] < 0) return false;
					loadRepl.set(ins.id, curF[ins.imm]);
				}
			}
			if (!seen || curSh == (0 : I64) || curSid <= 0) return false;
			var mf = 0;
			for (j in 0...Val.OBJ_INLINE_N) if (curF[j] >= 0) mf = j + 1;
			if (mf == 0) return false;
			if (clSid == -2) {
				clSid = curSid; clSh = curSh; clIsCtor = isCtor; clMaxFld = mf;
			} else {
				if (curSid != clSid || curSh != clSh || isCtor != clIsCtor || mf != clMaxFld) return false;
			}
			objInfo.set(aid, {isCtor: isCtor, ntVal: isCtor ? aIns.a : -1, firstSid: firstSid, sid: curSid, shPtr: curSh, fields: curF});
		}

		// Find a common dominating ntVal for ctor clusters (if any deopt needs to materialize a PHI)
		var domNtVal = -1;
		if (clIsCtor) {
			for (aid in clAllocs) {
				var ntv = objInfo.get(aid).ntVal;
				if (ntv < 0) continue;
				var nblk = fn.insts[ntv].blk;
				var domAll = true;
				for (p in clPhis) if (!dt.dominates(nblk, p.blk)) { domAll = false; break; }
				if (domAll) { domNtVal = ntv; break; }
			}
		}

		// 2. Create per-slot scalar PHIs for every PHI in the cluster
		var slotPhis:Map<Int, Array<SsaInst>> = new Map();
		for (p in clPhis) {
			var arr:Array<SsaInst> = [];
			for (s in 0...clMaxFld) {
				var sp = new SsaInst(fn.insts.length, SsaOp.PHI, SsaRep.VAL, p.blk);
				fn.insts.push(sp);
				arr.push(sp);
			}
			slotPhis.set(p.id, arr);
		}
		for (p in clPhis) {
			var arr = slotPhis.get(p.id);
			for (s in 0...clMaxFld) {
				var sp = arr[s];
				sp.args = [for (a in p.args) {
					var c = guardToCand.exists(a) ? guardToCand.get(a) : a;
					if (objInfo.exists(c)) {
						var fv = objInfo.get(c).fields[s];
						if (fv < 0) return false;
						fv;
					} else if (slotPhis.exists(c)) {
						slotPhis.get(c)[s].id;
					} else {
						return false;
					}
				}];
			}
		}

		// 3. Scan all uses of cluster members (guards, loads, folds) and deopts across the whole function
		var phiDeoptSnaps:Map<Int, Array<{cid:Int, slots:Array<Int>, ctorThis:Bool, fvals:Array<Int>}>> = new Map();
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.GUARD_OBJ_SHAPE && inCluster.exists(ins.a)) {
					if (slotPhis.exists(ins.a)) {
						if (ins.imm != clSid) return false;
						deadGuards.push(ins.id);
					} else if (ins.blk != fn.insts[ins.a].blk) {
						if (ins.imm != clSid) return false;
						deadGuards.push(ins.id);
					}
				} else if (ins.op == SsaOp.LOAD_SLOT && guardToCand.exists(ins.a)) {
					var c = guardToCand.get(ins.a);
					if (slotPhis.exists(c)) {
						if (ins.imm >= clMaxFld) return false;
						loadRepl.set(ins.id, slotPhis.get(c)[ins.imm].id);
					} else if (objInfo.exists(c) && ins.blk != fn.insts[c].blk) {
						if (ins.imm >= clMaxFld) return false;
						loadRepl.set(ins.id, objInfo.get(c).fields[ins.imm]);
					}
				} else if ((ins.op == SsaOp.IS_NULLISH || ins.op == SsaOp.IS_NULL || ins.op == SsaOp.IS_UNDEF) && inCluster.exists(ins.a)) {
					foldConst.set(ins.id, 0);
				} else if (ins.op == SsaOp.TRUTHY && inCluster.exists(ins.a)) {
					foldConst.set(ins.id, 1);
				}
			}
		}

		// Check all surviving deopts in fn for references to cluster members
		var deadGuardSet:Map<Int, Bool> = new Map();
		for (g in deadGuards) deadGuardSet.set(g, true);
		var liveD = usedDeopts(fn);
		for (did in 0...fn.deopts.length) {
			if (!liveD.exists(did)) continue;
			var d = fn.deopts[did];
			// Skip if already recorded as an in-defBlk alloc deopt
			for (cid in inCluster.keys()) {
				if (d.fnValId == cid) return false;
				if (guardToCand.get(d.ctorThisValId) == cid) return false;
				var alreadyAlloc = false;
				if (allocDeoptSnaps.exists(did)) {
					for (sn in allocDeoptSnaps.get(did)) if (sn.aid == cid) { alreadyAlloc = true; break; }
				}
				if (alreadyAlloc) continue;
				var hasCT = d.ctorThisValId == cid;
				var sls:Array<Int> = null;
				for (k in 0...d.vals.length) {
					if (d.vals[k] == cid) { if (sls == null) sls = []; sls.push(k); }
					else if (guardToCand.get(d.vals[k]) == cid) return false;
				}
				if (d.virtObjs != null) for (vo in d.virtObjs) {
					if (vo.ntValId == cid) return false;
					for (fv in vo.fieldVals) if (fv == cid || guardToCand.get(fv) == cid) return false;
				}
				if (sls != null || hasCT) {
					if (clIsCtor && domNtVal < 0 && slotPhis.exists(cid)) return false;
					var fvals = slotPhis.exists(cid)
						? [for (s in 0...clMaxFld) slotPhis.get(cid)[s].id]
						: [for (s in 0...clMaxFld) objInfo.get(cid).fields[s]];
					if (!phiDeoptSnaps.exists(did)) phiDeoptSnaps.set(did, []);
					phiDeoptSnaps.get(did).push({cid: cid, slots: sls != null ? sls : [], ctorThis: hasCT, fvals: fvals});
				}
			}
		}

		// ---- Commit Homogeneous PHI Cluster! ----
		for (p in clPhis) {
			for (sp in slotPhis.get(p.id)) fn.blocks[p.blk].phis.push(sp);
			p.dead = true;
		}
		var subst = SsaArr.ints(fn.insts.length, -1);
		var anySubst = false;
		for (lid in loadRepl.keys()) {
			fn.insts[lid].dead = true;
			subst[lid] = loadRepl.get(lid);
			anySubst = true;
		}
		for (fid in foldConst.keys()) {
			var fi = fn.insts[fid];
			fi.op = SsaOp.CONST_I32; fi.rep = SsaRep.BOOL;
			fi.a = -1; fi.b = -1; fi.imm = foldConst.get(fid); fi.deoptId = -1;
		}
		for (gid in deadGuards) fn.insts[gid].dead = true;
		for (sid in deadStores) fn.insts[sid].dead = true;

		for (did in allocDeoptSnaps.keys()) {
			var d = fn.deopts[did];
			if (d.virtObjs == null) d.virtObjs = [];
			for (sn in allocDeoptSnaps.get(did)) {
				var mf = 0; for (j in 0...Val.OBJ_INLINE_N) if (sn.fields[j] >= 0) mf = j + 1;
				var fv = [for (j in 0...mf) sn.fields[j]];
				for (sidx in sn.slots) {
					d.virtObjs.unshift(new SsaVirtObj(sn.aid, sidx, sn.isCtor, sn.ntVal, sn.shPtr, sn.sid, fv.copy()));
					d.vals[sidx] = -2;
				}
				if (sn.ctorThis) {
					d.virtObjs.unshift(new SsaVirtObj(sn.aid, -2, sn.isCtor, sn.ntVal, sn.shPtr, sn.sid, fv.copy()));
					d.ctorThisValId = -2;
				}
			}
		}
		for (did in phiDeoptSnaps.keys()) {
			var d = fn.deopts[did];
			if (d.virtObjs == null) d.virtObjs = [];
			for (sn in phiDeoptSnaps.get(did)) {
				var ntv = clIsCtor ? (objInfo.exists(sn.cid) ? objInfo.get(sn.cid).ntVal : domNtVal) : -1;
				for (sidx in sn.slots) {
					d.virtObjs.unshift(new SsaVirtObj(sn.cid, sidx, clIsCtor, ntv, clSh, clSid, sn.fvals.copy()));
					d.vals[sidx] = -2;
				}
				if (sn.ctorThis) {
					d.virtObjs.unshift(new SsaVirtObj(sn.cid, -2, clIsCtor, ntv, clSh, clSid, sn.fvals.copy()));
					d.ctorThisValId = -2;
				}
			}
		}

		for (aid in clAllocs) {
			var aIns = fn.insts[aid];
			var info = objInfo.get(aid);
			if (info.isCtor && info.firstSid > 0) {
				aIns.op = SsaOp.GUARD_CTOR_SHAPE;
				aIns.imm = info.firstSid;
			} else {
				aIns.dead = true;
			}
		}

		dropEpochDeopts(fn, v -> inCluster.exists(v) || (guardToCand.exists(v) && inCluster.exists(guardToCand.get(v))));
		if (anySubst) SsaBuilder.replaceAll(fn, subst);
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var keep:Array<SsaInst> = [];
			for (ins in b.insts) if (!ins.dead) keep.push(ins);
			b.insts = keep;
			var kp:Array<SsaInst> = [];
			for (phi in b.phis) if (!phi.dead) kp.push(phi);
			b.phis = kp;
		}
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-sra-phi] eliminated ${clPhis.length} phis + ${clAllocs.length} allocs in ${fn.p.name}#${fn.p.id} (fields=${clMaxFld}, loads=${Lambda.count(loadRepl)})\n');
		}
		return true;
	}

	static function tryReplaceOne(fn:SsaFunc, aid:Int, dt:SsaDomTree, guardToAlloc:Map<Int, Int>):Bool {
		var allocIns = fn.insts[aid];
		if (allocIns.dead) return false;
		var isCtor = allocIns.op == SsaOp.ALLOC_CTOR_OBJ;
		var defBlk = allocIns.blk;
		var nb = fn.blocks.length;

		// Per-block exit state: { sid, shPtr, fields[0..OBJ_INLINE_N-1] }
		var exitSid = SsaArr.ints(nb, -2);
		var exitSh  = [for (_ in 0...nb) (0 : I64)];
		var exitFld:Array<Array<Int>> = [for (_ in 0...nb) null];

		var firstSid = isCtor ? -1 : (allocIns.imm == 2 ? 2 : (allocIns.imm == 8 ? 3 : 1));
		var loadRepl:Map<Int, Int> = new Map();
		var foldConst:Map<Int, Int> = new Map(); // ins.id -> 0 or 1 (BOOL)
		var deadGuards:Array<Int> = [];
		var deadStores:Array<Int> = [];
		// Pending Phis to add if analysis succeeds: { blk, slot, args }
		var pendingPhis:Array<{blk:Int, phi:SsaInst}> = [];
		var loopFixes:Array<{blk:Int, sid:Int, sh:I64, phis:Array<SsaInst>, entry:Array<Int>}> = [];
		// Slots of `aid` stored anywhere in the natural loop of header `h`.
		function storedInLoop(h:Int):Array<Bool> {
			var inBody = new Map<Int, Bool>();
			inBody.set(h, true);
			var work:Array<Int> = [];
			for (p in fn.blocks[h].preds) if (exitFld[p] == null && fn.blocks[p].rpoIdx >= 0 && !inBody.exists(p)) { inBody.set(p, true); work.push(p); }
			while (work.length > 0) {
				var x = work.pop();
				for (p in fn.blocks[x].preds) if (!inBody.exists(p) && fn.blocks[p].rpoIdx >= 0) { inBody.set(p, true); work.push(p); }
			}
			var st = SsaArr.bools(Val.OBJ_INLINE_N);
			for (bb in inBody.keys()) for (si in fn.blocks[bb].insts)
				if (!si.dead && si.op == SsaOp.STORE_SLOT && guardToAlloc.get(si.a) == aid && si.imm >= 0 && si.imm < Val.OBJ_INLINE_N) st[si.imm] = true;
			return st;
		}
		var clearEntry:Array<Int> = [];
		function isRef(v:Int):Bool return v >= 0 && (v == aid || guardToAlloc.get(v) == aid);
		function refsOne(d:SsaDeopt):Bool {
			if (isRef(d.fnValId) || isRef(d.ctorThisValId)) return true;
			for (v in d.vals) if (isRef(v)) return true;
			if (d.virtObjs != null) for (vo in d.virtObjs) {
				if (isRef(vo.ntValId)) return true;
				for (v in vo.fieldVals) if (isRef(v)) return true;
			}
			return false;
		}
		function chainRefs(did:Int):Bool {
			while (did >= 0) {
				if (refsOne(fn.deopts[did])) return true;
				did = fn.deopts[did].parentDeoptId;
			}
			return false;
		}
		// Pending deopt snapshots: deoptId -> { slots, ctorThis, virtRefs, sid, shPtr, fields }
		var deoptSnaps:Map<Int, {slots:Array<Int>, ctorThis:Bool, virtRefs:Array<{vo:SsaVirtObj, fi:Int}>, sid:Int, shPtr:I64, fields:Array<Int>}> = new Map();

		var undefId = -1;
		function getUndef():Int {
			if (undefId < 0) {
				var u = new SsaInst(fn.insts.length, SsaOp.CONST_VAL, SsaRep.VAL, defBlk);
				fn.insts.push(u);
				u.imm64 = Val.UNDEF();
				// Insert right at start of defBlk (dominates everything dominated by defBlk!)
				fn.blocks[defBlk].insts.unshift(u);
				undefId = u.id;
			}
			return undefId;
		}

		// Record deopt snapshot if `did` (or its parent chain) references `aid` (supports multi-slot aliasing, ctorThis, and nested virtObjs!)
		function recordDeoptChain(did:Int, curSid:Int, curSh:I64, curF:Array<Int>):Bool {
			var cur = did;
			while (cur >= 0) {
				var d = fn.deopts[cur];
				if (d.fnValId == aid) return false;
				var hasCtorThis = d.ctorThisValId == aid;
				if (!hasCtorThis && guardToAlloc.get(d.ctorThisValId) == aid) return false;
				var slots:Array<Int> = null;
				for (k in 0...d.vals.length) {
					var dv = d.vals[k];
					if (dv == aid) {
						if (slots == null) slots = [];
						slots.push(k);
					} else if (guardToAlloc.get(dv) == aid) {
						return false;
					}
				}
				var vrefs:Array<{vo:SsaVirtObj, fi:Int}> = null;
				if (d.virtObjs != null) {
					for (vo in d.virtObjs) {
						if (vo.ntValId == aid) return false;
						for (fi in 0...vo.fieldVals.length) {
							var fv = vo.fieldVals[fi];
							if (fv == aid) {
								if (vrefs == null) vrefs = [];
								vrefs.push({vo: vo, fi: fi});
							} else if (guardToAlloc.get(fv) == aid) {
								return false;
							}
						}
					}
				}
				if (slots != null || hasCtorThis || vrefs != null) {
					if (deoptSnaps.exists(cur)) {
						var prev = deoptSnaps.get(cur);
						if (prev.sid != curSid || prev.shPtr != curSh) return false;
						for (j in 0...Val.OBJ_INLINE_N) if (prev.fields[j] != curF[j]) return false;
					} else {
						deoptSnaps.set(cur, {slots: slots != null ? slots : [], ctorThis: hasCtorThis, virtRefs: vrefs, sid: curSid, shPtr: curSh, fields: curF.copy()});
					}
				}
				cur = d.parentDeoptId;
			}
			return true;
		}

		// Fast check: if all STORE_SLOTs to `aid` happen in `defBlk` (immutable after construction, e.g. Vec/Ray/Complex!),
		// then its state is identical across all loop back-edges dominated by `defBlk`!
		var allStoresInDefBlk = true;
		for (bid in fn.rpo) {
			if (bid == defBlk) continue;
			for (ins in fn.blocks[bid].insts) {
				if (!ins.dead && ins.op == SsaOp.STORE_SLOT && guardToAlloc.get(ins.a) == aid) {
					allStoresInDefBlk = false;
					break;
				}
			}
			if (!allStoresInDefBlk) break;
		}

		// Is `defBlk` inside a loop? Carrying an object through a loop header turns one pointer into
		// several loop-live values (its fields, and for deopts its constructor); that only pays when
		// the allocation itself repeats. Otherwise a loop header still ends the walk.
		var defInLoop = false;
		for (h in fn.rpo) {
			if (defInLoop) break;
			if (!dt.dominates(h, defBlk)) continue;
			var body = new Map<Int, Bool>();
			var work:Array<Int> = [];
			for (p in fn.blocks[h].preds) if (fn.blocks[p].rpoIdx >= 0 && dt.dominates(h, p)) { body.set(p, true); work.push(p); }
			if (work.length == 0) continue;
			body.set(h, true);
			while (work.length > 0) {
				var x = work.pop();
				for (p in fn.blocks[x].preds) if (!body.exists(p) && fn.blocks[p].rpoIdx >= 0) { body.set(p, true); work.push(p); }
			}
			if (body.exists(defBlk)) defInLoop = true;
		}

		// Walk blocks in RPO order, tracking state through all blocks dominated by `defBlk`
		var seenDef = false;
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			if (!dt.dominates(defBlk, bid)) continue;

			var curSid = -2;
			var curSh:I64 = (0 : I64);
			var curF:Array<Int> = null;

			if (bid == defBlk) {
				// Will initialize when we hit `allocIns`!
			} else if (allStoresInDefBlk && exitFld[defBlk] != null) {
				// Immutable after defBlk: state is identical across all merges & loop headers dominated by defBlk!
				curSid = exitSid[defBlk];
				curSh = exitSh[defBlk];
				curF = exitFld[defBlk].copy();
			} else if (b.preds.length == 1) {
				var pid = b.preds[0];
				if (exitFld[pid] == null) return false;
				curSid = exitSid[pid];
				curSh = exitSh[pid];
				curF = exitFld[pid].copy();
			} else {
				// Merge block: every reachable pred must already have been processed (no loop back-edge mutation!)
				var activePreds:Array<Int> = [];
				var backPreds = 0;
				for (p in b.preds) {
					if (fn.blocks[p].rpoIdx < 0) continue;
					if (exitFld[p] == null) {
						// Loop header where `aid` is live across a back-edge: its state there is not known
						// yet. Give every present slot a loop phi; the back-edge args are filled in (and
						// the shape at the back-edge checked) once the loop body has been walked.
						if (!defInLoop) return false;
						backPreds++;
						continue;
					}
					activePreds.push(p);
				}
				if (activePreds.length == 0) return false;
				curSid = exitSid[activePreds[0]];
				curSh = exitSh[activePreds[0]];
				for (pi in 1...activePreds.length) {
					if (exitSid[activePreds[pi]] != curSid || exitSh[activePreds[pi]] != curSh) return false;
				}
				curF = SsaArr.ints(Val.OBJ_INLINE_N, -1);
				var loopPhis:Array<SsaInst> = backPreds > 0 ? [for (_ in 0...Val.OBJ_INLINE_N) null] : null;
				var loopStored = backPreds > 0 ? storedInLoop(bid) : null;
				for (sl in 0...Val.OBJ_INLINE_N) {
					var firstV = exitFld[activePreds[0]][sl];
					var same = true;
					for (pi in 1...activePreds.length) {
						if (exitFld[activePreds[pi]][sl] != firstV) { same = false; break; }
					}
					if (backPreds > 0) {
						// Slots absent on entry must stay absent (same shape) around the loop; slots the
						// loop never stores keep their entry value (checked when the loop is closed).
						if (firstV < 0 && same) continue;
						if (same && !loopStored[sl]) { curF[sl] = firstV; continue; }
						var phi = new SsaInst(fn.insts.length, SsaOp.PHI, SsaRep.VAL, bid);
						fn.insts.push(phi);
						phi.args = [for (p in b.preds) {
							var fv = exitFld[p] != null ? exitFld[p][sl] : -1;
							fv >= 0 ? fv : getUndef();
						}];
						pendingPhis.push({blk: bid, phi: phi});
						loopPhis[sl] = phi;
						curF[sl] = phi.id;
					} else if (same) {
						curF[sl] = firstV;
					} else {
						// Insert a VAL Phi in `b` merging all preds (in b.preds order!)
						var phi = new SsaInst(fn.insts.length, SsaOp.PHI, SsaRep.VAL, bid);
						fn.insts.push(phi);
						phi.args = [for (p in b.preds) {
							var fv = exitFld[p] != null ? exitFld[p][sl] : -1;
							fv >= 0 ? fv : getUndef();
						}];
						pendingPhis.push({blk: bid, phi: phi});
						curF[sl] = phi.id;
					}
				}
				if (backPreds > 0) loopFixes.push({blk: bid, sid: curSid, sh: curSh, phis: loopPhis, entry: curF.copy()});
			}

			// A block entry snapshot is rewritten like any other; only if it cannot be (it is shared with a
			// point where the object differs) is it dropped at commit. LICM is its only reader and does
			// without a preheader snapshot (it then hoists nothing that can deopt).
			if (seenDef && curF != null && bid != defBlk && b.entryDeoptId >= 0 && chainRefs(b.entryDeoptId)) {
				if (!recordDeoptChain(b.entryDeoptId, curSid, curSh, curF)) clearEntry.push(bid);
			}

			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.id == aid) {
					seenDef = true;
					curSid = isCtor ? -1 : firstSid;
					curSh = (0 : I64);
					curF = SsaArr.ints(Val.OBJ_INLINE_N, -1);
					continue;
				}
				if (!seenDef || curF == null) continue;

				// Check if this SURVIVING instruction's deopt chain references `aid` BEFORE mutating state!
				// (Skip GUARD_OBJ_SHAPE(aid, ...) since it is being eliminated!)
				if (ins.deoptId >= 0 && !(ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a == aid)) {
					if (!recordDeoptChain(ins.deoptId, curSid, curSh, curF)) return false;
				}
				// A call that may still be inlined later chains its callee's snapshots to these.
				if (ins.callPreDeopt >= 0 && !recordDeoptChain(ins.callPreDeopt, curSid, curSh, curF)) return false;
				if (ins.callPostDeopt >= 0 && !recordDeoptChain(ins.callPostDeopt, curSid, curSh, curF)) return false;

				if (ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a == aid) {
					if (curSid == -1) {
						// First shape check on ALLOC_CTOR_OBJ: learn initial rootShape id!
						firstSid = ins.imm;
						curSid = ins.imm;
					} else if (curSid != ins.imm) {
						return false; // Unexpected shape mismatch -> bail safely!
					}
					deadGuards.push(ins.id);
				} else if (ins.op == SsaOp.LOAD_SLOT && guardToAlloc.get(ins.a) == aid) {
					var fv = curF[ins.imm];
					loadRepl.set(ins.id, fv >= 0 ? fv : getUndef());
				} else if (ins.op == SsaOp.STORE_SLOT && guardToAlloc.get(ins.a) == aid) {
					curF[ins.imm] = ins.b;
					if (ins.imm2 > 0) {
						curSid = ins.imm2;
						curSh = ins.imm64;
					}
					deadStores.push(ins.id);
				} else if ((ins.op == SsaOp.IS_NULLISH || ins.op == SsaOp.IS_NULL || ins.op == SsaOp.IS_UNDEF) && ins.a == aid) {
					foldConst.set(ins.id, 0);
				} else if (ins.op == SsaOp.TRUTHY && ins.a == aid) {
					foldConst.set(ins.id, 1);
				}
			}

			if (seenDef && curF != null) {
				if (b.termDeopt >= 0) {
					if (!recordDeoptChain(b.termDeopt, curSid, curSh, curF)) return false;
				}
				exitSid[bid] = curSid;
				exitSh[bid] = curSh;
				exitFld[bid] = curF;
			}
		}

		if (!seenDef) return false;

		// Every snapshot that still names the allocation must have been rewritten above: a stale
		// reference would resume the interpreter with the (dead or GUARD_CTOR_SHAPE) value id.
		var cleared = new Map<Int, Bool>();
		for (cb in clearEntry) cleared.set(cb, true);
		var liveD = new Map<Int, Bool>();
		function markLive(did:Int) {
			while (did >= 0 && !liveD.exists(did)) { liveD.set(did, true); did = fn.deopts[did].parentDeoptId; }
		}
		for (lb in fn.rpo) {
			var blk = fn.blocks[lb];
			if (!cleared.exists(lb)) markLive(blk.entryDeoptId);
			markLive(blk.termDeopt);
			for (li in blk.insts) if (!li.dead && li.id != aid && !(li.op == SsaOp.GUARD_OBJ_SHAPE && li.a == aid)) { markLive(li.deoptId); markLive(li.callPreDeopt); markLive(li.callPostDeopt); }
		}
		for (d in fn.deopts) {
			if (deoptSnaps.exists(d.id) || !liveD.exists(d.id)) continue;
			if (refsOne(d)) return false;
		}

		// Every remaining use of the allocation (or of a guard on it) must be one the walk rewrites;
		// anything else (e.g. a store into a container that was not replaced) would read a dead value.
		var handled = new Map<Int, Bool>();
		handled.set(aid, true);
		for (g in deadGuards) handled.set(g, true);
		for (x in deadStores) handled.set(x, true);
		for (x in loadRepl.keys()) handled.set(x, true);
		for (x in foldConst.keys()) handled.set(x, true);
		var gone = new Map<Int, Bool>();
		gone.set(aid, true);
		for (g in deadGuards) gone.set(g, true);
		function usesGone(v:Int):Bool return v >= 0 && (gone.exists(v) || guardToAlloc.get(v) == aid);
		for (ub in fn.rpo) {
			var blk = fn.blocks[ub];
			for (ph in blk.phis) if (!ph.dead && ph.args != null) for (a in ph.args) if (usesGone(a)) return false;
			for (ui in blk.insts) {
				if (ui.dead || handled.exists(ui.id)) continue;
				if (usesGone(ui.a) || usesGone(ui.b) || usesGone(ui.c)) return false;
				if (ui.args != null) for (a in ui.args) if (usesGone(a)) return false;
			}
			if (usesGone(blk.termA) || usesGone(blk.termB)) return false;
		}

		// Close loop phis: each back-edge must carry the header's shape; fill in its slot values.
		for (lf in loopFixes) {
			var lb = fn.blocks[lf.blk];
			for (k in 0...lb.preds.length) {
				var p = lb.preds[k];
				if (fn.blocks[p].rpoIdx < 0) continue;
				if (exitFld[p] == null) return false;
				if (exitSid[p] != lf.sid || exitSh[p] != lf.sh) return false;
				for (sl in 0...Val.OBJ_INLINE_N) {
					var ph = lf.phis[sl];
					if (ph == null) {
						if (exitFld[p][sl] != lf.entry[sl]) return false;
					} else {
						var fv = exitFld[p][sl];
						ph.args[k] = fv >= 0 ? fv : getUndef();
					}
				}
			}
		}

		// Verify all deopt snapshots have a valid known shape if isCtor && fields > 0
		for (did in deoptSnaps.keys()) {
			var sn = deoptSnaps.get(did);
			// If a field was written without a shape transition (impossible for valid JS), bail
			var maxFld = 0;
			for (j in 0...Val.OBJ_INLINE_N) if (sn.fields[j] >= 0) maxFld = j + 1;
			if (maxFld > 0 && sn.shPtr == (0 : I64)) return false;
		}

		// ---- Commit Scalar Replacement! ----
		for (cb in clearEntry) fn.blocks[cb].entryDeoptId = -1;
		for (pp in pendingPhis) fn.blocks[pp.blk].phis.push(pp.phi);

		var subst = SsaArr.ints(fn.insts.length, -1);
		var anySubst = false;

		for (lid in loadRepl.keys()) {
			fn.insts[lid].dead = true;
			subst[lid] = loadRepl.get(lid);
			anySubst = true;
		}
		for (fid in foldConst.keys()) {
			var fi = fn.insts[fid];
			fi.op = SsaOp.CONST_I32;
			fi.rep = SsaRep.BOOL;
			fi.a = -1; fi.b = -1; fi.imm = foldConst.get(fid); fi.deoptId = -1;
		}
		for (gid in deadGuards) fn.insts[gid].dead = true;
		for (sid in deadStores) fn.insts[sid].dead = true;

		// Attach SsaVirtObj descriptors to deopts that referenced `aid` (unshift so inner virtObjs materialize before outer ones!)
		for (did in deoptSnaps.keys()) {
			var sn = deoptSnaps.get(did);
			var d = fn.deopts[did];
			var maxFld = 0;
			for (j in 0...Val.OBJ_INLINE_N) if (sn.fields[j] >= 0) maxFld = j + 1;
			var fvals = [for (j in 0...maxFld) sn.fields[j] >= 0 ? sn.fields[j] : getUndef()];
			if (d.virtObjs == null) d.virtObjs = [];
			var addedAny = false;
			for (sidx in sn.slots) {
				d.virtObjs.unshift(new SsaVirtObj(aid, sidx, isCtor, isCtor ? allocIns.a : -1, sn.shPtr, sn.sid, fvals.copy()));
				d.vals[sidx] = -2; // sentinel: materialized by virtObjs!
				addedAny = true;
			}
			if (sn.ctorThis) {
				d.virtObjs.unshift(new SsaVirtObj(aid, -2, isCtor, isCtor ? allocIns.a : -1, sn.shPtr, sn.sid, fvals.copy()));
				d.ctorThisValId = -2;
				addedAny = true;
			}
			if (sn.virtRefs != null) {
				if (!addedAny) {
					d.virtObjs.unshift(new SsaVirtObj(aid, -1, isCtor, isCtor ? allocIns.a : -1, sn.shPtr, sn.sid, fvals.copy()));
				}
				for (vr in sn.virtRefs) {
					vr.vo.fieldVals[vr.fi] = -(aid + 10); // sentinel: nested virtObj matId = aid!
				}
			}
		}

		// Replace allocation instruction itself:
		// - NEW_OBJ_H -> completely dead!
		// - ALLOC_CTOR_OBJ -> mutate into zero-alloc GUARD_CTOR_SHAPE(nt, firstSid) if firstSid > 0, else dead!
		if (isCtor && firstSid > 0) {
			allocIns.op = SsaOp.GUARD_CTOR_SHAPE;
			allocIns.imm = firstSid;
			// keeps allocIns.a (ntVal) and allocIns.deoptId!
		} else {
			allocIns.dead = true;
		}

		if (anySubst) SsaBuilder.replaceAll(fn, subst);

		// Strip dead instructions from blocks
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			var keep:Array<SsaInst> = [];
			for (ins in b.insts) if (!ins.dead) keep.push(ins);
			b.insts = keep;
		}

		dropEpochDeopts(fn, isRef);
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-sra] eliminated ${isCtor ? "ctor" : "obj"}#${aid} in ${fn.p.name}#${fn.p.id} (loads=${Lambda.count(loadRepl)}, stores=${deadStores.length}, deopts=${Lambda.count(deoptSnaps)})\n');
		}
		return true;
	}
}
