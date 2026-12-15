import SsaIr;
import SsaOpt;
import Val;
import hxmc.I64;

// Tier-2 SSA CFG-Wide Escape Analysis & Scalar Replacement of Aggregates (Slice 4):
//   - Identifies non-escaping NEW_OBJ_H and ALLOC_CTOR_OBJ allocations across branches and loops
//   - Replaces LOAD_SLOTs with tracked SSA field values (inserting Phis across if/else merges!)
//   - Deletes STORE_SLOTs, GUARD_OBJ_SHAPE checks, and heap allocations on the hot path
//   - Attaches SsaVirtObj descriptors to any reachable cold SsaDeopt so guard failures lazily
//     materialize the exact JS object via H_MAT_OBJ before resuming in Vm.interpLoop!
@:hxmc.unsafe(gc)
class SsaSra {
	public static function run(fn:SsaFunc):Bool {
		// 1. Find candidate allocations (NEW_OBJ_H and ALLOC_CTOR_OBJ)
		var cands:Array<Int> = [];
		var isCand:Map<Int, Bool> = new Map();
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.NEW_OBJ_H || ins.op == SsaOp.ALLOC_CTOR_OBJ) {
					cands.push(ins.id);
					isCand.set(ins.id, true);
				}
			}
		}
		if (cands.length == 0) return false;

		// 2. Map GUARD_OBJ_SHAPE(allocId, sid) -> allocId
		var guardToAlloc:Map<Int, Int> = new Map();
		for (bid in fn.rpo) {
			for (ins in fn.blocks[bid].insts) {
				if (ins.dead) continue;
				if (ins.op == SsaOp.GUARD_OBJ_SHAPE && isCand.exists(ins.a)) {
					guardToAlloc.set(ins.id, ins.a);
				}
			}
		}

		// 3. Nested fixed-point escape analysis over all instructions, Phis, terminators
		var escaped:Map<Int, Bool> = new Map();
		var storeDeps:Array<{container:Int, val:Int}> = [];
		inline function candOf(vid:Int):Int {
			if (vid < 0) return -1;
			if (isCand.exists(vid)) return vid;
			if (guardToAlloc.exists(vid)) return guardToAlloc.get(vid);
			return -1;
		}
		inline function markEsc(vid:Int) {
			var c = candOf(vid);
			if (c >= 0) escaped.set(c, true);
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
						if (guardToAlloc.exists(ins.a)) {
							if (ins.imm < 0 || ins.imm >= Val.OBJ_INLINE_N) escaped.set(guardToAlloc.get(ins.a), true);
						} else {
							markEsc(ins.a);
						}
					case SsaOp.STORE_SLOT:
						var cont = guardToAlloc.exists(ins.a) ? guardToAlloc.get(ins.a) : -1;
						if (cont >= 0) {
							if (ins.imm < 0 || ins.imm >= Val.OBJ_INLINE_N) escaped.set(cont, true);
							var valC = candOf(ins.b);
							if (valC >= 0) {
								// Storing a candidate into another candidate only escapes if the container escapes!
								if (valC == cont) escaped.set(valC, true)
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
				if (escaped.exists(dep.container) && !escaped.exists(dep.val)) {
					escaped.set(dep.val, true);
					propChanged = true;
				}
			}
		}

		// Order survivors OUTER-before-INNER so container STORE_SLOTs vanish before inner candidates run!
		var survivors:Array<Int> = [];
		for (aid in cands) if (!escaped.exists(aid)) survivors.push(aid);
		if (survivors.length == 0) return false;
		if (storeDeps.length > 0 && survivors.length > 1) {
			var outerCount:Map<Int, Int> = new Map();
			for (dep in storeDeps) {
				if (!escaped.exists(dep.container) && !escaped.exists(dep.val)) {
					outerCount.set(dep.container, (outerCount.exists(dep.container) ? outerCount.get(dep.container) : 0) + 1);
				}
			}
			survivors.sort((a, b) -> {
				var oa = outerCount.exists(a) ? outerCount.get(a) : 0;
				var ob = outerCount.exists(b) ? outerCount.get(b) : 0;
				return ob - oa;
			});
		}

		var idom = SsaOpt.computeDom(fn);
		var anyReplaced = false;

		// 4. Scalar-replace each surviving candidate independently via forward RPO dataflow
		for (aid in survivors) {
			if (tryReplaceOne(fn, aid, idom, guardToAlloc)) {
				anyReplaced = true;
			}
		}
		return anyReplaced;
	}

	static function tryReplaceOne(fn:SsaFunc, aid:Int, idom:Array<Int>, guardToAlloc:Map<Int, Int>):Bool {
		var allocIns = fn.insts[aid];
		if (allocIns.dead) return false;
		var isCtor = allocIns.op == SsaOp.ALLOC_CTOR_OBJ;
		var defBlk = allocIns.blk;
		var nb = fn.blocks.length;

		// Per-block exit state: { sid, shPtr, fields[0..OBJ_INLINE_N-1] }
		var exitSid = [for (_ in 0...nb) -2];
		var exitSh  = [for (_ in 0...nb) (0 : I64)];
		var exitFld:Array<Array<Int>> = [for (_ in 0...nb) null];

		var firstSid = isCtor ? -1 : (allocIns.imm == 2 ? 2 : (allocIns.imm == 8 ? 3 : 1));
		var loadRepl:Map<Int, Int> = new Map();
		var foldConst:Map<Int, Int> = new Map(); // ins.id -> 0 or 1 (BOOL)
		var deadGuards:Array<Int> = [];
		var deadStores:Array<Int> = [];
		// Pending Phis to add if analysis succeeds: { blk, slot, args }
		var pendingPhis:Array<{blk:Int, phi:SsaInst}> = [];
		// Pending deopt snapshots: deoptId -> { slots, ctorThis, virtRefs, sid, shPtr, fields }
		var deoptSnaps:Map<Int, {slots:Array<Int>, ctorThis:Bool, virtRefs:Array<{vo:SsaVirtObj, fi:Int}>, sid:Int, shPtr:I64, fields:Array<Int>}> = new Map();

		var undefId = -1;
		inline function getUndef():Int {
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

		// Walk blocks in RPO order, tracking state through all blocks dominated by `defBlk`
		var seenDef = false;
		for (bid in fn.rpo) {
			var b = fn.blocks[bid];
			if (!SsaOpt.dominates(idom, defBlk, bid)) continue;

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
				for (p in b.preds) {
					if (fn.blocks[p].rpoIdx < 0) continue;
					if (exitFld[p] == null) {
						// Loop header where `aid` is live across a back-edge!
						// Only safe if the loop does NOT mutate any slot of `aid` (checked below: bail cleanly!)
						return false;
					}
					activePreds.push(p);
				}
				if (activePreds.length == 0) return false;
				curSid = exitSid[activePreds[0]];
				curSh = exitSh[activePreds[0]];
				for (pi in 1...activePreds.length) {
					if (exitSid[activePreds[pi]] != curSid || exitSh[activePreds[pi]] != curSh) return false;
				}
				curF = [for (_ in 0...Val.OBJ_INLINE_N) -1];
				for (sl in 0...Val.OBJ_INLINE_N) {
					var firstV = exitFld[activePreds[0]][sl];
					var same = true;
					for (pi in 1...activePreds.length) {
						if (exitFld[activePreds[pi]][sl] != firstV) { same = false; break; }
					}
					if (same) {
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
			}

			for (ins in b.insts) {
				if (ins.dead) continue;
				if (ins.id == aid) {
					seenDef = true;
					curSid = isCtor ? -1 : 1;
					curSh = (0 : I64);
					curF = [for (_ in 0...Val.OBJ_INLINE_N) -1];
					continue;
				}
				if (!seenDef || curF == null) continue;

				// Check if this SURVIVING instruction's deopt chain references `aid` BEFORE mutating state!
				// (Skip GUARD_OBJ_SHAPE(aid, ...) since it is being eliminated!)
				if (ins.deoptId >= 0 && !(ins.op == SsaOp.GUARD_OBJ_SHAPE && ins.a == aid)) {
					if (!recordDeoptChain(ins.deoptId, curSid, curSh, curF)) return false;
				}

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

		// Verify all deopt snapshots have a valid known shape if isCtor && fields > 0
		for (did in deoptSnaps.keys()) {
			var sn = deoptSnaps.get(did);
			// If a field was written without a shape transition (impossible for valid JS), bail
			var maxFld = 0;
			for (j in 0...Val.OBJ_INLINE_N) if (sn.fields[j] >= 0) maxFld = j + 1;
			if (maxFld > 0 && sn.shPtr == (0 : I64)) return false;
		}

		// ---- Commit Scalar Replacement! ----
		for (pp in pendingPhis) fn.blocks[pp.blk].phis.push(pp.phi);

		var subst = [for (_ in 0...fn.insts.length) -1];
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

		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-sra] eliminated ${isCtor ? "ctor" : "obj"}#${aid} in ${fn.p.name}#${fn.p.id} (loads=${Lambda.count(loadRepl)}, stores=${deadStores.length}, deopts=${Lambda.count(deoptSnaps)})\n');
		}
		return true;
	}
}
