package helder.js.jit;

import helder.js.Ir;
import helder.js.Rt;
import helder.js.Val;
import helder.js.jit.SsaIr;
import helder.js.jit.SsaOpt;
import helder.js.jit.SsaSra;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Tier-2 SSA CFG-Aware Inlining Pass (Slice 3):
//   - Inlines hot monomorphic JS callees & constructors (including branches, diamonds, multiple returns, and small loops!)
//   - Inlines hot bimorphic (2-way) JS callees as a BRANCH_FN_PID diamond (e.g. Sphere/Plane.intersect, Constraint.output/execute!)
//   - Chains inlined SsaDeopt frames back to caller's post-call snapshot so any guard failure inside any inlined depth
//     resumes cleanly in Vm.interpLoop (Deopt.exit, JitA64.deoptInline) with 100% exact JS semantics!
@:hxmc.unsafe(gc)
class SsaInline {
	static inline var MAX_INLINE_DEPTH  = 4;
	static inline var MAX_INLINE_PASSES = 12;
	static inline var MAX_MONO_INS      = 105;
	static inline var MAX_POLY_INS      = 80;
	static inline var MAX_POLY_SUM      = 220;
	static inline var MAX_TOTAL_SSA     = 1500;
	static inline var MAX_LOOP_LEAF_SSA = 2200;
	// Loop-header passes per call (as Tier 1 counted them) from which a callee is called, not inlined:
	// a call then costs little next to the callee's loops (crypto's am3, 38 passes per call, still wants
	// inlining in its callers' loops; DeltaBlue's chainTest and projectionTest, 200 to 300, do not)
	static inline var LONG_LOOP_PASSES  = 64;

	static function liveInstCount(fn:SsaFunc):Int {
		var c = 0;
		for (bid in fn.rpo) {
			var blk = fn.blocks[bid];
			for (phi in blk.phis) if (!phi.dead) c++;
			for (ins in blk.insts) if (!ins.dead) c++;
		}
		return c;
	}

	// The callees built in this run, by proto id (null: cannot be inlined). A callee's SSA depends only
	// on its bytecode and feedback, which do not change during a compile, and splicing only reads it.
	static var calleeCache:Map<Int, SsaFunc> = null;

	static function calleeSsa(cp:Proto):SsaFunc {
		if (calleeCache.exists(cp.id)) return calleeCache.get(cp.id);
		var cfn = SsaBuilder.buildRaw(cp);
		if (cfn != null && cfn.blocks[0].phis.length > 0) cfn = null;
		calleeCache.set(cp.id, cfn);
		return cfn;
	}

	public static function run(fn:SsaFunc) {
		calleeCache = new Map();
		runRounds(fn);
		calleeCache = null;
	}

	static function runRounds(fn:SsaFunc) {
		var didAny = false;
		for (round in 0...MAX_INLINE_PASSES) {
			var liveCount = liveInstCount(fn);
			if (liveCount >= MAX_LOOP_LEAF_SSA) break;
			var changed = false;
			// Prioritize hot inner loops first so cold setup blocks don't exhaust budget!
			var loopDepth = SsaArr.ints(fn.blocks.length, 0);
			for (bid in fn.rpo) {
				var blk = fn.blocks[bid];
				for (s in blk.succs) {
					var sb = fn.blocks[s];
					if (sb.rpoIdx >= 0 && sb.rpoIdx <= blk.rpoIdx) {
						for (ri in sb.rpoIdx...(blk.rpoIdx + 1)) loopDepth[fn.rpo[ri]]++;
					}
				}
			}
			// deepest loops first, in RPO order within a depth
			var maxDepth = 0;
			for (bid in fn.rpo) if (loopDepth[bid] > maxDepth) maxDepth = loopDepth[bid];
			var workBlks:Array<Int> = [];
			var d = maxDepth;
			while (d >= 0) {
				for (bid in fn.rpo) if (loopDepth[bid] == d) workBlks.push(bid);
				d--;
			}
			for (bid in workBlks) {
				if (liveCount >= MAX_LOOP_LEAF_SSA) break;
				var inLoop = loopDepth[bid] > 0;
				if (!inLoop && liveCount >= MAX_TOTAL_SSA) continue;
				var b = fn.blocks[bid];
				var i = 0;
				while (i < b.insts.length) {
					var ins = b.insts[i];
					// (not a call inside a try: an exception the callee throws must reach its handler)
					if (ins.dead || ins.inlineDepth >= MAX_INLINE_DEPTH || ins.callPreDeopt < 0 || ins.callPostDeopt < 0 || b.inTry) {
						i++;
						continue;
					}
					if (ins.op == SsaOp.CALL_IC || ins.op == SsaOp.CALL_NEW_IC) {
						var ip = ins.icProto != null ? ins.icProto : fn.p;
						if (ip.callIcs.isNull()) { i++; continue; }
						var cic = ip.callIcs.add(ins.imm * Val.CIC_SIZE);
						var isCtor = ins.op == SsaOp.CALL_NEW_IC;
						var tpid = (!isCtor && ins.imm2 == 2) ? (Mem.getI32(cic, Val.CIC_SHAPE) - 1) : Mem.getI32(cic, Val.CIC_PID);
						// a closure made in this function: its function is known, whatever the call site saw
						var kc = isCtor ? ins.a : ins.b;
						if (ins.imm2 != 2 && kc >= 0 && fn.insts[kc].op == SsaOp.CLOSURE_H) tpid = fn.insts[kc].imm;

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
										if (Val.isFn(initFn) && Mem.getI32(Val.asPtr(initFn), Val.FN_PROTO_ID) == initPid && canInline(fn, ip, initP, true, MAX_MONO_INS, liveCount, inLoop)) {
											var prevLen = fn.insts.length;
											if (inlineMono(fn, b, i, ins, initP, true, tpid, cproto, initFn)) {
												liveCount += fn.insts.length - prevLen;
												didAny = true;
												changed = true;
												break;
											}
										}
									}
								}
							} else if (canInline(fn, ip, cp, isCtor, MAX_MONO_INS, liveCount, inLoop, ins.inlineDepth)) {
								var prevLen = fn.insts.length;
								if (inlineMono(fn, b, i, ins, cp, isCtor)) {
									liveCount += fn.insts.length - prevLen;
									didAny = true;
									changed = true;
									break; // b was split; remaining insts moved to B_post (handled next round)
								}
							}
						} else if (!isCtor && ins.imm2 != 2 && tpid == -2) {
							var pn = Mem.getI32(cic, Val.CIC_POLY_N);
							if (pn >= 2 && pn <= 4) {
								var cps:Array<Proto> = [];
								var ok = true;
								var sumIns = 0;
								for (k in 0...pn) {
									var pk = Mem.getI32(cic, Val.CIC_POLY_PIDS + k * 4);
									if (pk < 0 || pk >= Ir.protos.length) { ok = false; break; }
									var dup = false;
									for (prev in cps) if (prev.id == pk) { dup = true; break; }
									if (dup) { ok = false; break; }
									var cpk = Ir.protos[pk];
									if (!canInline(fn, ip, cpk, false, MAX_POLY_INS, liveCount, inLoop)) { ok = false; break; }
									sumIns += cpk.insLen;
									cps.push(cpk);
								}
								var polyCap = (inLoop && sumIns <= 60) ? MAX_LOOP_LEAF_SSA : MAX_TOTAL_SSA;
								if (ok && sumIns <= MAX_POLY_SUM && liveCount + sumIns * 4 <= polyCap) {
									var prevLen = fn.insts.length;
									if (inlinePolymorphic(fn, b, i, ins, cps)) {
										liveCount += fn.insts.length - prevLen;
										didAny = true;
										changed = true;
										break;
									}
								}
							}
						}
					}
					i++;
				}
			}
			if (changed) {
				SsaOpt.recomputeRpo(fn);
				SsaBuilder.refineTypes(fn);
				if (SsaSra.run(fn)) SsaBuilder.refineTypes(fn);
			} else break;
		}
		// the RPO is current: each round that changed the CFG recomputed it, and a failed inline
		// changes nothing
	}

	static function canInline(fn:SsaFunc, callerP:Proto, cp:Proto, isCtor:Bool, maxIns:Int, liveCount:Int, inLoop:Bool, callDepth:Int = 0):Bool {
		if (cp == null) return false;
		if (cp.id == fn.p.id) {
			if (isCtor || callDepth != 0 || cp.insLen > 45 || cp.isScript) return false;
		} else if (cp.id == callerP.id) {
			return false;
		}
		if (cp.deoptCount >= 9) return false;
		// A callee whose loops ran long per call in Tier 1 (FM_LOOP_PASSES per FM_LOOP_CALLS) is called, not
		// inlined: the call costs little next to its loops, while inlined here its tree would share this
		// function's budget and MAX_INLINE_DEPTH (its own Tier-2 code inlines its callees from depth 0).
		// DeltaBlue's tests, inlined into the V8 harness's Measure loop, ran 40% slower: their hottest
		// leaves were left as calls.
		if (Mem.getI64(cp.meta, Val.FM_LOOP_PASSES) > Mem.getI64(cp.meta, Val.FM_LOOP_CALLS) * LONG_LOOP_PASSES) return false;
		var lim = fn.p.insLen > 160 ? 55 : maxIns;
		if (cp.insLen < 1 || cp.insLen > lim) return false;
		var cap = (inLoop && cp.insLen <= 30) ? MAX_LOOP_LEAF_SSA : MAX_TOTAL_SSA;
		if (liveCount + cp.insLen * 4 > cap) return false;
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
		function getUndef():Int {
			if (undefId < 0) {
				var u = fn.addInst(entryBlk, SsaOp.CONST_VAL, SsaRep.VAL);
				u.imm64 = Val.UNDEF();
				undefId = u.id;
			}
			return undefId;
		}

		// 2. Map every callee instruction ID -> new instruction ID in `fn`
		var valMap = SsaArr.ints(calleeFn.insts.length, -1);

		// First pass: map PARAMs & create all non-dead Phis and Insts (so forward refs in Phis resolve cleanly!)
		for (cbid in calleeFn.rpo) {
			var cb = calleeFn.blocks[cbid];
			var nb = fn.blocks[blkMap.get(cbid)];
			for (phi in cb.phis) {
				if (phi.dead) continue;
				var np = fn.addInst(nb, SsaOp.PHI, phi.rep);
				np.args = SsaArr.ints(phi.args.length, -1);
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
				if (ci.sids != null) ni.sids = ci.sids.copy();
				ni.callDstVreg = ci.callDstVreg;
				ni.icProto = ci.icProto != null ? ci.icProto : cp;
				ni.inlineDepth = nextDepth;
				valMap[ci.id] = ni.id;
			}
		}

		function mapVal(id:Int):Int return (id >= 0 && id < valMap.length) ? valMap[id] : -1;

		// 3. Clone all callee SsaDeopts and chain them to `callIns.callPostDeopt`!
		var deoptMap = SsaArr.ints(calleeFn.deopts.length, -1);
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
			nd.weak = cd.weak;
			deoptMap[cd.id] = ndId;
		}
		function mapDeopt(id:Int):Int return (id >= 0 && id < deoptMap.length) ? deoptMap[id] : -1;

		// 4. Wire operands, deoptIds, block preds/succs, and terminators!
		var retEdges:Array<{bid:Int, val:Int}> = [];
		var throwEdges:Array<Int> = [];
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
				ni.epochDeopt = mapDeopt(ci.epochDeopt);
				if (ci.args != null) {
					ni.args = [for (a in ci.args) mapVal(a)];
				}
				// the callee's own upvals: those of the function value called
				if (ci.op == SsaOp.LOAD_UPVAL && ci.a < 0) ni.a = calleeVal;
				if (ci.op == SsaOp.STORE_UPVAL && ci.b < 0) ni.b = calleeVal;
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
				if (endsInThrow(cb)) throwEdges.push(retEdges.length - 1);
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

		// A callee block that ends in `throw` never reaches its RET: the H_THROW helper always
		// returns EXC and checkExc leaves through the exception exit. Wiring its dummy `undefined`
		// into the call's return value would merge it with real results (blocking SRA of returned
		// allocations and polluting the result's type), so give it no successor instead. Keep the
		// edge when every return is a throw, so `post` stays reachable as before.
		if (throwEdges.length > 0 && throwEdges.length < retEdges.length) {
			var kept:Array<{bid:Int, val:Int}> = [];
			for (k in 0...retEdges.length) {
				var e = retEdges[k];
				if (throwEdges.indexOf(k) < 0) { kept.push(e); continue; }
				var tb = fn.blocks[e.bid];
				tb.term = SsaTerm.RET;
				tb.termA = e.val;
				tb.termT0 = -1;
				tb.succs = [];
			}
			retEdges = kept;
		}
		return {entryBid: entryBid, retEdges: retEdges, allRetUndef: allRetUndef};
	}

	static function endsInThrow(cb:SsaBlock):Bool {
		var i = cb.insts.length - 1;
		while (i >= 0 && (cb.insts[i].dead || cb.insts[i].op == SsaOp.CONST_VAL)) i--;
		return i >= 0 && cb.insts[i].op == SsaOp.UNARY_VAL_HELPER && cb.insts[i].imm == JitA64.H_THROW;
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
		var calleeFn = calleeSsa(cp);
		if (calleeFn == null) return false;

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
			// The prototype new.target had at this site, a hint the backends check (see SsaOp.ctorRootShape)
			if (fwdGuardPid >= 0) alloc.imm64 = fwdCtorProto;
			else {
				var ip = ins.icProto != null ? ins.icProto : fn.p;
				var cf = ip.callIcs.isNull() ? Ptr.nil() : Mem.getPtr(ip.callIcs.add(ins.imm * Val.CIC_SIZE), Val.CIC_FN);
				if (!cf.isNull() && Mem.getI32(cf, Val.FN_PROTO_ID) == cp.id) alloc.imm64 = Mem.getI64(cf, Val.FN_CTOR_PROTO);
			}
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
		SsaBuilder.replaceOne(fn, ins.id, finalRet);
		if (cp.id != fn.p.id) cp.addInlinedInto(fn.p.id);
		if (SsaBuilder.trace) {
			Sys.stderr().writeString('[ssa-inline] ${cp.name}#${cp.id} -> ${fn.p.name}#${fn.p.id}${isCtor ? " (ctor)" : ""}\n');
		}
		return true;
	}

	static function inlinePolymorphic(fn:SsaFunc, b:SsaBlock, idx:Int, ins:SsaInst, cps:Array<Proto>):Bool {
		var n = cps.length;
		var cfns:Array<SsaFunc> = [];
		for (k in 0...n) {
			var cfn = calleeSsa(cps[k]);
			if (cfn == null) return false;
			cfns.push(cfn);
		}

		var calleeVal = ins.b;
		var selfVal = ins.imm2 != 0 ? ins.a : -1;

		// Try fusing GET_PROP_POLY(recv, ic) + BRANCH_FN_PID into direct GUARD_OBJ_SHAPES + BRANCH_OBJ_SHAPE!
		var shapeWays:Array<{sid:Int, armIdx:Int}> = null;
		var armFnVals:Array<haxe.Int64> = null;
		if (calleeVal >= 0 && ins.a >= 0) {
			var cIns = fn.insts[calleeVal];
			if (cIns != null && !cIns.dead && cIns.op == SsaOp.GET_PROP_POLY && cIns.a == ins.a) {
				var gip = cIns.icProto != null ? cIns.icProto : fn.p;
				var gic = gip.propIcs.add(cIns.imm * Val.PIC_SIZE);
				var gcnt = Mem.getI32(gic, Val.PIC_COUNT);
				if (gcnt >= 2 && gcnt <= Val.PIC_MAX_WAYS) {
					var sw:Array<{sid:Int, armIdx:Int}> = [];
					var fvs:Array<haxe.Int64> = [for (_ in 0...n) Val.UNDEF()];
					var hasFv:Array<Bool> = SsaArr.bools(n);
					var allOk = true;
					for (w in 0...gcnt) {
						var off = Val.PIC_WAYS + w * Val.PIC_WAY_SIZE;
						var wsid = Mem.getI32(gic, off);
						var wsl = Mem.getI32(gic, off + 4);
						var wpv = Mem.getI64(gic, off + 8);
						if (wsid <= 0 || wsl != -1 || !Val.isFn(wpv)) { allOk = false; break; }
						var wpid = Mem.getI32(Val.asPtr(wpv), Val.FN_PROTO_ID);
						var aIdx = -1;
						for (k in 0...n) if (cps[k].id == wpid) { aIdx = k; break; }
						if (aIdx < 0) { allOk = false; break; }
						if (hasFv[aIdx] && fvs[aIdx] != wpv) { allOk = false; break; }
						fvs[aIdx] = wpv;
						hasFv[aIdx] = true;
						sw.push({sid: wsid, armIdx: aIdx});
					}
					if (allOk) { shapeWays = sw; armFnVals = fvs; }
				}
			}
		}

		var post = splitBlock(fn, b, idx);

		// When shape-fused, pass a rematerializable CONST_VAL(wpv) per arm so cloned callee deopts don't keep GET_PROP_POLY alive!
		var armCalleeVals:Array<Int> = null;
		if (shapeWays != null) {
			armCalleeVals = [];
			for (k in 0...n) {
				var fc = fn.addInst(b, SsaOp.CONST_VAL, SsaRep.VAL);
				fc.imm64 = armFnVals[k];
				armCalleeVals.push(fc.id);
			}
		}
		var sps = [for (k in 0...n) spliceCallee(fn, cfns[k], armCalleeVals != null ? armCalleeVals[k] : calleeVal, selfVal, ins.args, post, ins, false, -1)];

		// Wire 2..4-way dispatch cascade: either direct GUARD_OBJ_SHAPES + BRANCH_OBJ_SHAPE or BRANCH_FN_PID!
		var curBlk = b;
		if (shapeWays != null) {
			var cIns = fn.insts[calleeVal];
			var sids:Array<Int> = [];
			for (sw in shapeWays) if (sids.indexOf(sw.sid) < 0) sids.push(sw.sid);
			sids.sort((a, b) -> a - b);
			// Emit ONE GUARD_OBJ_SHAPES(recv, sids) returning unboxed Obj* PTR (uses cIns.deoptId if in same block so cIns dies!)
			var canKillPoly = cIns.blk == b.id && cIns.deoptId >= 0;
			if (canKillPoly) {
				var ciIdx = b.insts.indexOf(cIns);
				if (ciIdx < 0) canKillPoly = false;
				else {
					for (k in (ciIdx + 1)...b.insts.length) {
						var mid = b.insts[k];
						if (!mid.dead && SsaOp.hasSideEffect(mid.op) && mid.op != SsaOp.GUARD_EPOCH) { canKillPoly = false; break; }
					}
				}
			}
			var gsAll = fn.addInst(b, SsaOp.GUARD_OBJ_SHAPES, SsaRep.PTR);
			gsAll.a = ins.a;
			gsAll.sids = sids;
			gsAll.deoptId = canKillPoly ? cIns.deoptId : ins.callPreDeopt;

			// Count remaining uses of calleeVal across fn (including post & deopts) — if none, kill GET_PROP_POLY!
			if (canKillPoly) {
				var otherUse = false;
				var liveDeopts:Array<Int> = [];
				for (ub in fn.blocks) {
					for (phi in ub.phis) if (!phi.dead && phi.args != null && phi.args.indexOf(calleeVal) >= 0) { otherUse = true; break; }
					if (otherUse) break;
					for (ui in ub.insts) {
						if (ui.dead || ui.id == ins.id) continue;
						if (ui.a == calleeVal || ui.b == calleeVal || ui.c == calleeVal || (ui.args != null && ui.args.indexOf(calleeVal) >= 0)) {
							otherUse = true; break;
						}
						if (ui.deoptId >= 0) liveDeopts.push(ui.deoptId);
						if (ui.callPreDeopt >= 0) liveDeopts.push(ui.callPreDeopt);
						if (ui.callPostDeopt >= 0) liveDeopts.push(ui.callPostDeopt);
						if (SsaOp.excDeoptOf(ui) >= 0) liveDeopts.push(ui.excDeopt);
					}
					if (otherUse || ub.termA == calleeVal || ub.termB == calleeVal) { otherUse = true; break; }
					if (ub.termDeopt >= 0) liveDeopts.push(ub.termDeopt);
					if (ub.entryDeoptId >= 0) liveDeopts.push(ub.entryDeoptId);
				}
				if (!otherUse) {
					// snapshots share parents: look at each once
					var seenD:Array<Bool> = [];
					seenD.resize(fn.deopts.length);
					for (did in liveDeopts) {
						var curD = did;
						while (curD >= 0 && curD < fn.deopts.length && !seenD[curD]) {
							seenD[curD] = true;
							var d = fn.deopts[curD];
							if (d.fnValId == calleeVal || d.ctorThisValId == calleeVal || d.vals.indexOf(calleeVal) >= 0) {
								otherUse = true; break;
							}
							curD = d.parentDeoptId;
						}
						if (otherUse) break;
					}
				}
				if (!otherUse) cIns.dead = true;
			}

			var nw = shapeWays.length;
			for (w in 0...(nw - 1)) {
				var nextChk = new SsaBlock(fn.blocks.length, b.startPc, b.startPc);
				fn.blocks.push(nextChk);
				curBlk.term = SsaTerm.BRANCH_OBJ_SHAPE;
				curBlk.termA = gsAll.id;
				curBlk.termCmp = shapeWays[w].sid;
				var tgt = sps[shapeWays[w].armIdx].entryBid;
				curBlk.termT0 = tgt;
				curBlk.termT1 = nextChk.id;
				curBlk.succs = [tgt, nextChk.id];
				fn.blocks[tgt].preds.push(curBlk.id);
				nextChk.preds.push(curBlk.id);
				curBlk = nextChk;
			}
			// Last arm falls straight through with ZERO extra shape check (gsAll already proved shape ∈ sids!)
			var lastW = shapeWays[nw - 1];
			var lastTgt = sps[lastW.armIdx].entryBid;
			curBlk.term = SsaTerm.JUMP;
			curBlk.termT0 = lastTgt;
			curBlk.termA = gsAll.id; // compile-time proof for SsaOpt.runGvn!
			curBlk.termCmp = lastW.sid;
			curBlk.succs = [lastTgt];
			fn.blocks[lastTgt].preds.push(curBlk.id);
		} else {
			for (k in 0...(n - 1)) {
				var nextChk = new SsaBlock(fn.blocks.length, b.startPc, b.startPc);
				fn.blocks.push(nextChk);
				curBlk.term = SsaTerm.BRANCH_FN_PID;
				curBlk.termA = calleeVal;
				curBlk.termCmp = cps[k].id;
				curBlk.termT0 = sps[k].entryBid;
				curBlk.termT1 = nextChk.id;
				curBlk.succs = [sps[k].entryBid, nextChk.id];
				fn.blocks[sps[k].entryBid].preds.push(curBlk.id);
				nextChk.preds.push(curBlk.id);
				curBlk = nextChk;
			}
			var gfLast = fn.addInst(curBlk, SsaOp.GUARD_FN_PID, SsaRep.VAL);
			gfLast.a = calleeVal;
			gfLast.imm = cps[n - 1].id;
			gfLast.deoptId = ins.callPreDeopt;
			curBlk.term = SsaTerm.JUMP;
			curBlk.termT0 = sps[n - 1].entryBid;
			curBlk.succs = [sps[n - 1].entryBid];
			fn.blocks[sps[n - 1].entryBid].preds.push(curBlk.id);
		}

		// Merge return edges from all arms into `post`
		var allEdges:Array<{bid:Int, val:Int}> = [];
		for (sp in sps) for (e in sp.retEdges) allEdges.push(e);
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
		SsaBuilder.replaceOne(fn, ins.id, finalRet);
		for (cp in cps) cp.addInlinedInto(fn.p.id);
		if (SsaBuilder.trace) {
			var names = [for (cp in cps) '${cp.name}#${cp.id}'].join(" | ");
			Sys.stderr().writeString('[ssa-inline-poly-${n}] (${names}) -> ${fn.p.name}#${fn.p.id}\n');
		}
		return true;
	}
}
