import Ir;
import SsaIr;
import SsaOpt;
import Val;
import hxmc.I64;
import hxmc.unsafe.Mem;

// Tier-2 SSA CFG-Aware Inlining Pass (Slice 3):
//   - Inlines hot monomorphic JS callees & constructors (including branches, diamonds, multiple returns, and small loops!)
//   - Inlines hot bimorphic (2-way) JS callees as a BRANCH_FN_PID diamond (e.g. Sphere/Plane.intersect, Constraint.output/execute!)
//   - Chains inlined SsaDeopt frames back to caller's post-call snapshot so any guard failure inside any inlined depth
//     resumes cleanly in Vm.interpLoop (H_DEOPT_INLINE) with 100% exact JS semantics!
@:hxmc.unsafe(gc)
class SsaInline {
	static inline var MAX_ROUNDS        = 4;
	static inline var MAX_MONO_INS      = 105;
	static inline var MAX_BI_INS        = 80;
	static inline var MAX_TOTAL_SSA     = 1500;

	public static function run(fn:SsaFunc) {
		var didAny = false;
		for (round in 0...MAX_ROUNDS) {
			if (fn.insts.length >= MAX_TOTAL_SSA) break;
			var changed = false;
			// Snapshot current RPO block list since splicing adds new blocks
			var workBlks = fn.rpo.copy();
			for (bid in workBlks) {
				if (fn.insts.length >= MAX_TOTAL_SSA) break;
				var b = fn.blocks[bid];
				var i = 0;
				while (i < b.insts.length) {
					var ins = b.insts[i];
					if (ins.dead || ins.inlineDepth >= MAX_ROUNDS || ins.callPreDeopt < 0 || ins.callPostDeopt < 0) {
						i++;
						continue;
					}
					if (ins.op == SsaOp.CALL_IC || ins.op == SsaOp.CALL_NEW_IC) {
						var ip = ins.icProto != null ? ins.icProto : fn.p;
						if (ip.callIcs.isNull()) { i++; continue; }
						var cic = ip.callIcs.add(ins.imm * Val.CIC_SIZE);
						var isCtor = ins.op == SsaOp.CALL_NEW_IC;
						var tpid = (!isCtor && ins.imm2 == 2) ? (Mem.getI32(cic, Val.CIC_SHAPE) - 1) : Mem.getI32(cic, Val.CIC_PID);

						if (tpid >= 0 && tpid < Ir.protos.length) {
							var cp = Ir.protos[tpid];
							if (isCtor && !cp.forwardInitKey.isNull()) {
								var sh = Mem.getI32(cic, Val.CIC_SHAPE);
								var cproto = Mem.getI64(cic, Val.CIC_METHOD);
								if (sh > 0 && cproto != (0 : I64)) {
									var initPid = sh - 1;
									if (initPid >= 0 && initPid < Ir.protos.length) {
										var initP = Ir.protos[initPid];
										var initFn = Rt.getProp(cproto, cp.forwardInitKey);
										if (Val.isFn(initFn) && Mem.getI32(Val.asPtr(initFn), Val.FN_PROTO_ID) == initPid && canInline(fn, ip, initP, true, MAX_MONO_INS)) {
											if (inlineMono(fn, b, i, ins, initP, true, tpid, cproto, initFn)) {
												didAny = true;
												changed = true;
												break;
											}
										}
									}
								}
							} else if (canInline(fn, ip, cp, isCtor, MAX_MONO_INS)) {
								if (inlineMono(fn, b, i, ins, cp, isCtor)) {
									didAny = true;
									changed = true;
									break; // b was split; remaining insts moved to B_post (handled next round)
								}
							}
						} else if (!isCtor && ins.imm2 != 2 && tpid == -2) {
							var pn = Mem.getI32(cic, Val.CIC_POLY_N);
							if (pn == 2) {
								var p0 = Mem.getI32(cic, Val.CIC_POLY_PIDS);
								var p1 = Mem.getI32(cic, Val.CIC_POLY_PIDS + 4);
								if (p0 >= 0 && p0 < Ir.protos.length && p1 >= 0 && p1 < Ir.protos.length && p0 != p1) {
									var cp0 = Ir.protos[p0];
									var cp1 = Ir.protos[p1];
									if (canInline(fn, ip, cp0, false, MAX_BI_INS) && canInline(fn, ip, cp1, false, MAX_BI_INS)) {
										if (inlineBimorphic(fn, b, i, ins, cp0, cp1)) {
											didAny = true;
											changed = true;
											break;
										}
									}
								}
							}
						}
					}
					i++;
				}
			}
			if (changed) SsaOpt.recomputeRpo(fn) else break;
		}
		if (didAny) SsaOpt.recomputeRpo(fn);
	}

	static function canInline(fn:SsaFunc, callerP:Proto, cp:Proto, isCtor:Bool, maxIns:Int):Bool {
		if (cp == null || cp.id == fn.p.id || cp.id == callerP.id) return false;
		if (cp.closureVars.length > 0 || cp.deoptCount >= 5) return false;
		var lim = fn.p.insLen > 160 ? 55 : maxIns;
		if (cp.insLen < 1 || cp.insLen > lim) return false;
		if (fn.insts.length + cp.insLen * 4 > MAX_TOTAL_SSA) return false;
		return SsaBuilder.canCompileForInline(cp);
	}

	// Clone `calleeFn` into `fn`, mapping PARAMs -> (selfVal, argVals), chaining all SsaDeopts to `callPostDeopt`,
	// and redirecting all callee RET terminators to `postBlk`. Returns list of `{bid, val}` return edges.
	static function spliceCallee(
		fn:SsaFunc,
		calleeFn:SsaFunc,
		calleeVal:Int,
		selfVal:Int,
		argVals:Array<Int>,
		postBlk:SsaBlock,
		callIns:SsaInst,
		isCtor:Bool,
		ctorThisVal:Int
	):{entryBid:Int, retEdges:Array<{bid:Int, val:Int}>, allRetUndef:Bool} {
		var cp = calleeFn.p;
		var nextDepth = callIns.inlineDepth + 1;

		// 1. Allocate new blocks in `fn` for every reachable callee block
		var blkMap:Map<Int, Int> = new Map();
		for (cbid in calleeFn.rpo) {
			var cb = calleeFn.blocks[cbid];
			var nb = new SsaBlock(fn.blocks.length, cb.startPc, cb.endPc);
			nb.isLoopHeader = cb.isLoopHeader;
			fn.blocks.push(nb);
			blkMap.set(cbid, nb.id);
		}
		var entryBid = blkMap.get(0);
		var entryBlk = fn.blocks[entryBid];

		// Helper to create UNDEF constant in entryBlk once if needed
		var undefId = -1;
		inline function getUndef():Int {
			if (undefId < 0) {
				var u = fn.addInst(entryBlk, SsaOp.CONST_VAL, SsaRep.VAL);
				u.imm64 = Val.UNDEF();
				undefId = u.id;
			}
			return undefId;
		}

		// 2. Map every callee instruction ID -> new instruction ID in `fn`
		var valMap = [for (_ in 0...calleeFn.insts.length) -1];

		// First pass: map PARAMs & create all non-dead Phis and Insts (so forward refs in Phis resolve cleanly!)
		for (cbid in calleeFn.rpo) {
			var cb = calleeFn.blocks[cbid];
			var nb = fn.blocks[blkMap.get(cbid)];
			for (phi in cb.phis) {
				if (phi.dead) continue;
				var np = fn.addInst(nb, SsaOp.PHI, phi.rep);
				np.args = [for (_ in 0...phi.args.length) -1];
				np.inlineDepth = nextDepth;
				valMap[phi.id] = np.id;
			}
			for (ci in cb.insts) {
				if (ci.dead) continue;
				if (ci.op == SsaOp.PARAM) {
					var v = ci.imm;
					if (v == cp.thisReg) {
						valMap[ci.id] = selfVal >= 0 ? selfVal : getUndef();
					} else if (v >= 0 && v < cp.argCount) {
						valMap[ci.id] = (argVals != null && v < argVals.length) ? argVals[v] : getUndef();
					} else {
						valMap[ci.id] = getUndef();
					}
					continue;
				}
				var ni = fn.addInst(nb, ci.op, ci.rep);
				ni.imm = ci.imm;
				ni.imm2 = ci.imm2;
				ni.imm64 = ci.imm64;
				ni.callDstVreg = ci.callDstVreg;
				ni.icProto = ci.icProto != null ? ci.icProto : cp;
				ni.inlineDepth = nextDepth;
				valMap[ci.id] = ni.id;
			}
		}

		inline function mapVal(id:Int):Int return (id >= 0 && id < valMap.length) ? valMap[id] : -1;

		// 3. Clone all callee SsaDeopts and chain them to `callIns.callPostDeopt`!
		var deoptMap = [for (_ in 0...calleeFn.deopts.length) -1];
		for (cd in calleeFn.deopts) {
			var mvals = [for (v in cd.vals) mapVal(v)];
			var ndId = fn.addDeopt(cd.pc, cd.vregs.copy(), mvals);
			var nd = fn.deopts[ndId];
			nd.protoId = cd.protoId >= 0 ? cd.protoId : cp.id;
			nd.fnValId = cd.fnValId >= 0 ? mapVal(cd.fnValId) : calleeVal;
			nd.parentDeoptId = cd.parentDeoptId >= 0 ? deoptMap[cd.parentDeoptId] : callIns.callPostDeopt;
			nd.retVreg = cd.parentDeoptId >= 0 ? cd.retVreg : callIns.callDstVreg;
			nd.isCtor = cd.parentDeoptId >= 0 ? cd.isCtor : isCtor;
			nd.ctorThisValId = cd.parentDeoptId >= 0 ? mapVal(cd.ctorThisValId) : ctorThisVal;
			deoptMap[cd.id] = ndId;
		}
		inline function mapDeopt(id:Int):Int return (id >= 0 && id < deoptMap.length) ? deoptMap[id] : -1;

		// 4. Wire operands, deoptIds, block preds/succs, and terminators!
		var retEdges:Array<{bid:Int, val:Int}> = [];
		var allRetUndef = true;

		for (cbid in calleeFn.rpo) {
			var cb = calleeFn.blocks[cbid];
			var nb = fn.blocks[blkMap.get(cbid)];
			nb.entryDeoptId = mapDeopt(cb.entryDeoptId);

			for (p in cb.preds) {
				if (blkMap.exists(p)) nb.preds.push(blkMap.get(p));
			}

			for (phi in cb.phis) {
				if (phi.dead) continue;
				var np = fn.insts[valMap[phi.id]];
				var pi = 0;
				var newArgs:Array<Int> = [];
				for (j in 0...cb.preds.length) {
					if (blkMap.exists(cb.preds[j])) {
						newArgs.push(mapVal(phi.args[j]));
						pi++;
					}
				}
				np.args = newArgs;
			}

			for (ci in cb.insts) {
				if (ci.dead || ci.op == SsaOp.PARAM) continue;
				var ni = fn.insts[valMap[ci.id]];
				ni.a = mapVal(ci.a);
				ni.b = mapVal(ci.b);
				ni.c = mapVal(ci.c);
				ni.deoptId = mapDeopt(ci.deoptId);
				ni.callPreDeopt = mapDeopt(ci.callPreDeopt);
				ni.callPostDeopt = mapDeopt(ci.callPostDeopt);
				if (ci.args != null) {
					ni.args = [for (a in ci.args) mapVal(a)];
				}
			}

			// Terminator
			if (cb.term == SsaTerm.RET) {
				var rv = mapVal(cb.termA);
				var origRet = cb.termA >= 0 ? calleeFn.insts[cb.termA] : null;
				if (origRet == null || origRet.op != SsaOp.CONST_VAL || origRet.imm64 != Val.UNDEF()) {
					allRetUndef = false;
				}
				nb.term = SsaTerm.JUMP;
				nb.termT0 = postBlk.id;
				nb.succs = [postBlk.id];
				retEdges.push({bid: nb.id, val: rv});
			} else {
				nb.term = cb.term;
				nb.termCmp = cb.termCmp;
				nb.termA = mapVal(cb.termA);
				nb.termB = mapVal(cb.termB);
				nb.termT0 = cb.termT0 >= 0 && blkMap.exists(cb.termT0) ? blkMap.get(cb.termT0) : -1;
				nb.termT1 = cb.termT1 >= 0 && blkMap.exists(cb.termT1) ? blkMap.get(cb.termT1) : -1;
				nb.termDeopt = mapDeopt(cb.termDeopt);
				for (s in cb.succs) {
					if (blkMap.exists(s)) nb.succs.push(blkMap.get(s));
				}
			}
		}

		return {entryBid: entryBid, retEdges: retEdges, allRetUndef: allRetUndef};
	}

	// Split block `b` at instruction index `idx` into `b` (pre) and a newly created `postBlk`.
	static function splitBlock(fn:SsaFunc, b:SsaBlock, idx:Int):SsaBlock {
		var post = new SsaBlock(fn.blocks.length, b.startPc, b.endPc);
		fn.blocks.push(post);

		// Move tail instructions [idx+1 ..] into `post`
		var tail:Array<SsaInst> = [];
		for (k in (idx + 1)...b.insts.length) {
			var ti = b.insts[k];
			ti.blk = post.id;
			tail.push(ti);
		}
		post.insts = tail;
		b.insts = b.insts.slice(0, idx);

		// Move terminator & succs to `post`
		post.term = b.term;
		post.termCmp = b.termCmp;
		post.termA = b.termA;
		post.termB = b.termB;
		post.termT0 = b.termT0;
		post.termT1 = b.termT1;
		post.termDeopt = b.termDeopt;
		post.succs = b.succs;
		b.succs = [];
		b.term = SsaTerm.NONE;
		b.termA = -1; b.termB = -1; b.termT0 = -1; b.termT1 = -1; b.termDeopt = -1;

		// Redirect every successor's `preds` entry from `b.id` -> `post.id`
		for (s in post.succs) {
			var sb = fn.blocks[s];
			for (pi in 0...sb.preds.length) {
				if (sb.preds[pi] == b.id) sb.preds[pi] = post.id;
			}
		}
		return post;
	}

	static function inlineMono(fn:SsaFunc, b:SsaBlock, idx:Int, ins:SsaInst, cp:Proto, isCtor:Bool, fwdGuardPid:Int = -1, fwdCtorProto:I64 = 0, fwdInitFn:I64 = 0):Bool {
		var calleeFn = SsaBuilder.buildRaw(cp);
		if (calleeFn == null || calleeFn.blocks[0].phis.length > 0) return false;

		var calleeVal = isCtor ? ins.a : ins.b;
		var post = splitBlock(fn, b, idx);

		// Emit monomorphic guard in `b` (pre-call deopt!)
		var gf = fn.addInst(b, SsaOp.GUARD_FN_PID, SsaRep.VAL);
		gf.a = calleeVal;
		gf.imm = fwdGuardPid >= 0 ? fwdGuardPid : cp.id;
		gf.deoptId = ins.callPreDeopt;

		var spliceCalleeVal = calleeVal;
		if (fwdGuardPid >= 0) {
			var gcp = fn.addInst(b, SsaOp.GUARD_CTOR_PROTO, SsaRep.VAL);
			gcp.a = calleeVal;
			gcp.imm64 = fwdCtorProto;
			gcp.deoptId = ins.callPreDeopt;
			var ge = fn.addInst(b, SsaOp.GUARD_EPOCH, SsaRep.VAL);
			ge.imm = Heap.protoEpoch;
			ge.deoptId = ins.callPreDeopt;
			var ic = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
			ic.imm64 = fwdInitFn;
			spliceCalleeVal = ic.id;
		}

		var selfVal:Int;
		var ctorThisVal = -1;
		if (isCtor) {
			var alloc = fn.addInst(b, SsaOp.ALLOC_CTOR_OBJ, SsaRep.VAL);
			alloc.a = ins.b; // newTarget
			alloc.deoptId = ins.callPreDeopt;
			selfVal = alloc.id;
			ctorThisVal = alloc.id;
		} else {
			selfVal = ins.imm2 != 0 ? ins.a : -1;
		}

		var sp = spliceCallee(fn, calleeFn, spliceCalleeVal, selfVal, ins.args, post, ins, isCtor, ctorThisVal);
		b.term = SsaTerm.JUMP;
		b.termT0 = sp.entryBid;
		b.succs = [sp.entryBid];
		fn.blocks[sp.entryBid].preds.push(b.id);

		// Wire return value into `post`
		var finalRet:Int;
		if (sp.retEdges.length == 0) {
			var u = new SsaInst(fn.insts.length, SsaOp.CONST_VAL, SsaRep.VAL, post.id);
			fn.insts.push(u);
			u.imm64 = Val.UNDEF();
			post.insts.unshift(u);
			finalRet = u.id;
		} else if (sp.retEdges.length == 1) {
			post.preds = [sp.retEdges[0].bid];
			finalRet = sp.retEdges[0].val;
		} else {
			post.preds = [for (e in sp.retEdges) e.bid];
			var phi = fn.addInst(post, SsaOp.PHI, SsaRep.VAL);
			phi.args = [for (e in sp.retEdges) e.val];
			finalRet = phi.id;
		}

		if (isCtor) {
			if (sp.allRetUndef) {
				finalRet = ctorThisVal;
			} else {
				var sel = new SsaInst(fn.insts.length, SsaOp.CTOR_RET_SEL, SsaRep.VAL, post.id);
				fn.insts.push(sel);
				sel.a = finalRet;
				sel.b = ctorThisVal;
				post.insts.unshift(sel);
				finalRet = sel.id;
			}
		}

		ins.dead = true;
		var subst = [for (_ in 0...fn.insts.length) -1];
		subst[ins.id] = finalRet;
		SsaBuilder.replaceAll(fn, subst);
		cp.addInlinedInto(fn.p.id);
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-inline] ${cp.name}#${cp.id} -> ${fn.p.name}#${fn.p.id}${isCtor ? " (ctor)" : ""}\n');
		}
		return true;
	}

	static function inlineBimorphic(fn:SsaFunc, b:SsaBlock, idx:Int, ins:SsaInst, cp0:Proto, cp1:Proto):Bool {
		var cfn0 = SsaBuilder.buildRaw(cp0);
		if (cfn0 == null || cfn0.blocks[0].phis.length > 0) return false;
		var cfn1 = SsaBuilder.buildRaw(cp1);
		if (cfn1 == null || cfn1.blocks[0].phis.length > 0) return false;

		var calleeVal = ins.b;
		var selfVal = ins.imm2 != 0 ? ins.a : -1;
		var post = splitBlock(fn, b, idx);

		// Create `chk1` block for second target check
		var chk1 = new SsaBlock(fn.blocks.length, b.startPc, b.startPc);
		fn.blocks.push(chk1);
		var gf1 = fn.addInst(chk1, SsaOp.GUARD_FN_PID, SsaRep.VAL);
		gf1.a = calleeVal;
		gf1.imm = cp1.id;
		gf1.deoptId = ins.callPreDeopt;

		var sp0 = spliceCallee(fn, cfn0, calleeVal, selfVal, ins.args, post, ins, false, -1);
		var sp1 = spliceCallee(fn, cfn1, calleeVal, selfVal, ins.args, post, ins, false, -1);

		// Wire `b` -> BRANCH_FN_PID(calleeVal == cp0.id ? sp0.entryBid : chk1.id)
		b.term = SsaTerm.BRANCH_FN_PID;
		b.termA = calleeVal;
		b.termCmp = cp0.id;
		b.termT0 = sp0.entryBid;
		b.termT1 = chk1.id;
		b.succs = [sp0.entryBid, chk1.id];
		fn.blocks[sp0.entryBid].preds.push(b.id);
		chk1.preds.push(b.id);

		// Wire `chk1` -> JUMP sp1.entryBid
		chk1.term = SsaTerm.JUMP;
		chk1.termT0 = sp1.entryBid;
		chk1.succs = [sp1.entryBid];
		fn.blocks[sp1.entryBid].preds.push(chk1.id);

		// Merge return edges from both arms into `post`
		var allEdges = sp0.retEdges.concat(sp1.retEdges);
		var finalRet:Int;
		if (allEdges.length == 0) {
			var u = new SsaInst(fn.insts.length, SsaOp.CONST_VAL, SsaRep.VAL, post.id);
			fn.insts.push(u);
			u.imm64 = Val.UNDEF();
			post.insts.unshift(u);
			finalRet = u.id;
		} else if (allEdges.length == 1) {
			post.preds = [allEdges[0].bid];
			finalRet = allEdges[0].val;
		} else {
			post.preds = [for (e in allEdges) e.bid];
			var phi = fn.addInst(post, SsaOp.PHI, SsaRep.VAL);
			phi.args = [for (e in allEdges) e.val];
			finalRet = phi.id;
		}

		ins.dead = true;
		var subst = [for (_ in 0...fn.insts.length) -1];
		subst[ins.id] = finalRet;
		SsaBuilder.replaceAll(fn, subst);
		cp0.addInlinedInto(fn.p.id);
		cp1.addInlinedInto(fn.p.id);
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-inline-bi] (${cp0.name}#${cp0.id} | ${cp1.name}#${cp1.id}) -> ${fn.p.name}#${fn.p.id}\n');
		}
		return true;
	}
}
