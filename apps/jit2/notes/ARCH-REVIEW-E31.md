# jit2: is combinatorial BBV the obstacle? A review of the "feedback-driven SSA optimizer" proposal

This is an independent architect's review at b52e64c (E30), made read-only against `wt/`. The binary is
`wt/bin/jit2-rt`. Scratch inputs and outputs are in `scratchpad/arch2/`: the `mm2d_*`, `mmflat_*` and `nb_*`
drivers, the `cg*` profiles, and the `cd.*` code dumps.

Unless a line says otherwise, the flags are `--tiers --base-emit --base-any-pc --compile-share=0 --tier-up=2
--tier-per-op=0 --loop-facts --miss-exits --builtins --num-check`, which this review calls **F**. Every Ir
figure is a callgrind difference between two run lengths, so compile time and startup cancel out. Wall
times come from `--stats` and the bench harness, on a lightly loaded host.

## 0. Verdict

**Combinatorial BBV is the root obstacle on one kernel (nbody) and for compile cost everywhere. It is not
the root obstacle on matmul, and it is not the main one on DeltaBlue or raytrace.** Replacing it is
necessary but nowhere near sufficient for 40% of V8.

The other limits are each as large as BBV on the kernels where they bite:
- **the number representation in fields and elements:** boxed words, int-or-double ambiguity, and NaN
  canonicalization;
- **guard cost and guard placement;**
- **the backend's missing overflow and constant support;**
- **register allocation (RA) cost;**
- on the object kernels, **calls and polymorphism**.

**Do not build a separate IR.** hxmc's MIR is already an SSA control-flow graph with phis, memory classes,
GVN, conditional propagation (condProp), LICM and unswitch. What it lacks is a CFG worth optimizing, and BBV's
CFG is exactly what defeats it. So build the optimizer as two passes:
1. an abstract interpretation over the bytecode, to a fixpoint, with feedback;
2. a one-pass emitter straight to MIR with natural loops, then hxmc's `Opt` plus a small jit2 pass for
   guard hoisting and ranges.

Run the object-model work alongside it, as a separate track: number fields and double elements.

## 1. Where the gap actually is

### 1.1 The geomean arithmetic

Steady-state ratios (jit2 / V8), from the known numbers:
- matmul (mm2d): about 64/23 Ir per iteration, so 36% of V8;
- nbody: 0.4 / 11 ms, so 3.6%;
- raytrace: 0.23 / 1.5, so 15%;
- DeltaBlue: 1.3 / 9.5, so 14%.

The geomean is about 12.8%. Reaching 40% needs about 3.1× on the geomean, for example matmul 60%, nbody
35%, raytrace 35% and DeltaBlue 30%.

DeltaBlue at 30% needs 2.2× on a kernel where BBV is *helping*: E24 found single-version 35–45% slower there.
**The milestone cannot be met by changing the optimizer's versioning policy alone.**

### 1.2 matmul: one version, and still 2.8× V8

mm2d's inner loop under F is one version of 64 instructions (`cd.mm2d/2_matmul_1_*.bin`, offsets
0x7c3–0x8fb, each instruction run 20.5M times). From callgrind, (1418.6M − 528.1M) / (8 × 120³) = **64.4
Ir per iteration**. Where those instructions go:

| part | instrs | V8 | cause |
|---|---|---|---|
| `ai[k]`, `b[k]`, `b[k][j]`: bounds, elements load, hole test | 18 | ~9 | holes are a word 0 (Obj.hx:146–147); no packed kind |
| `b[k]` is-array guard: ref test with movabs, type, exact shape with movabs | 10 | ~3 | guard shape (Jit.hx:4288–4297); 64-bit immediates |
| unboxing two elements as int-or-double (`cmp; cvtsi2sd; lea; cmovae; movq`, 4 movabs) | 22 | 2 (movsd) | elements are boxed words; `0` is int-encoded |
| fmul, fadd, counter, compare and branch | 8 | 6 | |

**BBV does not appear in this loop.** About 30 of the 41 excess instructions come from the representation of
elements and from 64-bit constants (5 movabs per iteration that the allocator never keeps in registers).
`--opt` (hxmc's optimizer on) gives 58.6 Ir per iteration: it hoists a little.

### 1.3 mmflat: what BBV's CFG costs a loop optimizer

124.6 Ir per iteration under F, and 123.6 with `--opt`. In the hot listing:
- `i*n` and `k*n` are each about 20 instructions: a 64-bit multiply, a trunc/sext comparison, and a
  −0 test built with `setcc`/`or`/`and`;
- the two index adds each carry a 7-instruction overflow test (`xor; xor; and; test; jl`);
- `a` and `b`, both loop-invariant parameters, get a 10-instruction guard every iteration.

That is about 74 of the 124 instructions, all removable by LICM, ranges and guard hoisting.

hxmc's LICM (Opt.hx:398) does not hoist `i*n`, even with `--opt`. The MIR shows why (`--dump`,
`arch2/mmf.dump`, matmul's second compile):
- the k loop's header exists as **two versions**:
  - `b14`, with preds `b12, b63, b94, b96`;
  - `b15`, with preds `b13, b95, b97`;
- each has a phi for every live slot, for example `v95 = phi(v24, v258, v95, v546)`;
- the loop is entered from several outer-loop blocks, so it has no preheader;
- `i` is a phi whose back-edge argument is itself, which the LICM does not treat as invariant.

`jumpTo` (Jit.hx:1806–1814) passes every live slot to every version's phis. So the version CFG has neither
natural loops with preheaders nor pruned phis. This is the concrete mechanism behind E5's "hxmc's Opt finds
nothing": it is not only that slow paths merge.

### 1.4 nbody: BBV is the first obstacle, then representation

Callgrind on a fixed-iteration driver (`arch2/nb_{10,30}.js`, 20 runs in the difference):

| config | Ir per run | per pair (60k) | compile | code | versions |
|---|---|---|---|---|---|
| node 24 | 5.43M | 90 | – | – | – |
| F (BBV) | 194.8M (36×) | 3246 | 1273 ms, RA 950 ms | 1.73 MB | 2307 |
| F + `--num-merge --cap-num --budget-join --ver-cap=1` | 45.4M (8.4×) | 757 | 1239 ms, RA 880 ms | 1.55 MB | 2045 |

- **BBV accounts for 4.3× of the 36×.** With ver-cap 1, steady state is 2.4 ms against 11–13 ms.
- **What remains (8.4×) is not versioning.** By category, over the instructions that run in the ver-cap 1
  hot code:
  - xmm moves and conversions: 17%;
  - `cmov`/`setcc` (int-or-double selects and NaN canonicalization): 7%;
  - movabs: 11%;
  - compare and branch: 22%;
  - floating-point arithmetic: only 4.3%.

  Each field load re-tests int against double, because the sun's fields start as int 0 and the runtime
  boxes integral doubles as ints (Jit.hx:1124–1131). Each store canonicalizes NaN.
- **Compile cost stays huge even with ver-cap 1.** It is still 2045 versions, 40,829 phis and 112K MIR
  for a 782-op function, because the walker compiles the whole function from the OSR entry, cold code
  included. That compile also inlines 435 steps of `Body`.

  Version and phi count, multiplied by the number of slots, is what RA pays for: E20, and here 69% of the
  compile.

### 1.5 DeltaBlue, raytrace, richards: not BBV-bound

From AUDIT.md §1 and §3, and E24:
- DeltaBlue's gap is in polymorphic `jit2_ic_read` (26.6M Ir per run), frame homes (7.7M accesses), and
  guards (11–12M guard operations).
- Raytrace's gap is in allocation without escape analysis (hxmc_zero alone is 9%) and in calls.
- E24's single-version loses 35–45% on DeltaBlue, because the meet at joins drops path shape facts that BBV
  keeps (74 shape versions in `benchDeltaBlue`).

So **BBV is currently earning its keep on DeltaBlue**, and any replacement must reproduce that benefit some
other way.

Compile phases under F, in ms, as `[build, lower, isel, RA]`:
- DeltaBlue: [14.7, 20.8, 32.8, 80.9] with 39 RA rounds;
- raytrace: [20, 45, 40, 121] with 29 rounds;
- richards: [7.7, 12, 13, 34] with 36 rounds.

RA is 45–69% of every optimizing compile.

### 1.6 Ranking of limits for the milestone

1. **Number representation in fields and elements.**
   - Elements and fields are boxed words, and the runtime prefers int encodings.
   - It costs about 22 of mm2d's 41 excess instructions, and is the largest share of nbody's remaining
     8.4×.
   - This is runtime and object-model work in Obj.hx and Lib.hx, not optimizer work.
2. **BBV's version and phi explosion.**
   - It costs nbody 4.3×.
   - It drives compile cost (RA on phis × versions) everywhere.
   - It also destroys the loop structure that LICM and ranges need.
3. **Guard cost and placement.**
   - A layout guard is 11 instructions with a table load (Jit.hx:4271–4286); an exact shape test is 10
     with two movabs (Jit.hx:4288–4297). A V8 map check is 2–3.
   - Nothing is hoisted (AUDIT §3a: about 25% of the gap).
4. **The backend.**
   - MIR has no overflow-checked arithmetic (Mir.hx:23–71: no `AddOvf`/`MulOvf`), so an int op's check is
     6–20 instructions where `jo` would be 1.
   - 64-bit constants are rematerialized in loops (9–14% of instructions; AUDIT §3h).
   - Loops are not rotated (mmflat's back edge is `jl` → `movapd` → `jmp`).
5. **RA cost.** 45–69% of compile time and 19–39 rounds (Regalloc.hx). This is partly a consequence of
   item 2, partly the allocator's round structure (E20, "Left: rounds").
6. **Calls, deopt from inlined code, polymorphism** (the DeltaBlue and richards bulk).
   - `callJs` (Jit.hx:3240–3277) spills every live reference, stores the callee, this, the arguments and
     new.target, tests the type twice, records the site, does an indirect call, tests for a hole, and
     reloads.
   - The callee's prologue adds a stack check, the generation check and an argc branch (Jit.hx:2373–2434).
   - My estimate is 35–50 instructions per call and return, against V8's ~15; this is not measured.
   - An exit inside an inlined body returns its result into the caller's optimized code (Jit.hx:1849,
     `inlineReturn(K.WORD, r, true)`). That is a merge, so caller facts must die.
7. **The GC model.**
   - Moving collector, shadow-stack homes, a reload after each collecting call (Jit.hx:2662–2681), and
     the write barrier on reference stores (Jit.hx:3838–3854: 3 compares inline).
   - It is correct and not dominant: 2–6% (DIRECTION-REVIEW).
   - It does constrain LICM. Nothing derived from a reference may live across a collecting call. hxmc's
     memory classes already encode this (Opt.hx:50–79: MFrame and MField are killed by calls).

## 2. Challenging the SSA-graph proposal

### 2.1 Where a new graph IR would fail or cost more than it seems

**Deopt state at arbitrary points.**
- *Easy part.* The template baseline resumes at any pc from frame homes (Base.hx:459–480; `resumeAt`,
  Jit.hx:672). The frame state is therefore just (pc, sp, slot → SSA value plus representation). That is
  simpler than V8's.
- *Hard part.* hxmc has no deopt metadata, stack maps or deopt operands. An exit must be *code* that boxes
  and stores every live slot (`exitTo`, Jit.hx:1825–1853). Today exits are 4–28% of MIR (E29) and 22% on
  nbody (56K of 250K).
- A graph does not remove this, and GVN and LICM make it worse. Values kept only for exits get long live
  ranges into cold blocks, which E20 showed is what makes RA expensive.
- The design needs two things here:
  - **shared exit tails**: one block per (pc, frame-state) that any number of guards branch to;
  - **E20's cold zone**.

  Without both, a graph with many guards will compile no faster than BBV.

**Inlining.**
- A graph needs a frame-state chain and a **frame-replacing (two-level) deopt**:
  1. write the callee's homes (already laid out at `fp + frameWords*8` by `inlineCall`, Jit.hx:2088–2093)
     and the caller's;
  2. run the callee's baseline from its pc;
  3. store its result into the caller's stack home;
  4. resume the caller's baseline at the pc after the call.
- Edge cases:
  - an exception from the resumed callee needs a caller resume "with an exception pending";
  - `finally` states need resume entries that match (Base.hx:468 skips `st.r > 0`).
- I am not sure the templates' per-state resume entries cover a call's continuation pc with the result on
  the stack. That should be checked first; it is the one piece the proposal cannot work without.

**Polymorphism and path facts.**
- A per-value graph merges arms at the next join. That is exactly E24's loss on DeltaBlue: shape facts
  survive only by dominance.
- V8 recovers this through polymorphic map sets as facts, with no path splitting. Maglev is close to
  TurboFan on DeltaBlue.
- So the graph needs **shape sets (up to 4) as a value fact**, not single shapes. It also needs bounded
  tail duplication only where pass 1 sees a set-valued fact being consumed downstream.
- That is the one place where BBV's idea survives, as a decision made by the analysis rather than a version
  key.

**Compile cost.**
- Building a graph is cheap. RA on it is not: 19–39 rounds today.
- Against a pruned-SSA graph with one block per bytecode block, about 20 MIR per op, I expect nbody's
  optimizing compile to fall from 112K MIR per compile to 10–15K, and RA by about 10×. That is an
  estimate.
- But a separate IR then **lowered to MIR** pays twice: once for building the graph, once for MIR
  construction, isel and RA. hxmc's own `Opt` passes (GVN, condProp, LICM) cost about 15% of compile
  (E5). On a small graph they are affordable; a second home-grown GVN/LICM is not worth writing.

**Implementation size.**
- A separate IR is a node and op set, a builder, its own passes, a lowering for each op to MIR, and a
  printer and verifier: 4–6K lines next to Jit.hx's 4636.
- That repeats what MIR and `Opt` already have.

### 2.2 What the graph must minimally contain, and why MIR can be it

Per SSA value, a jit2 side table (an array indexed by MIR value id), "AV":
- `rep` ∈ {i32, f64, bool, ref (not a number), tagged word};
- `shape`: none, an exact shape word, a layout id, or a set of up to 4;
- `code`: a function's code id, built-ins included;
- `range`: [lo, hi], for i32 only;
- `ltLen`: the value v such that this < v.length (for bounds-check elimination, BCE).

Per bytecode pc that can exit, a frame state:
- (pc, sp, slot → value id), with a parent for inlined frames;
- materialized as a shared, cold exit block.

Per loop, from a bytecode pre-scan:
- the assigned locals;
- the kill set over (layout, offset), elements, length, globals and the epoch;
- whether it calls anything not inlined;
- the induction variables.

The effect of each op: none, or a store to a key, a transition, a GC point, or an unknown call.

**MIR already provides:**
- SSA values and phis (Mir.hx:33);
- a CFG with cold blocks;
- `Select`;
- typed loads and stores with memory classes, including per-offset field and frame classes (`MFieldAt`,
  `MFrameAt`: Opt.hx:62–74);
- GVN and store forwarding (`redundancy`), `condProp` (dominating-test elimination: redundant guards
  disappear for free once guards are GVN-able compares), LICM with loop bodies (Opt.hx:398), and
  `unswitch`.

**What jit2 must add:**
- **A builder that emits natural loops:**
  - one header block per bytecode loop;
  - a dedicated preheader;
  - a single latch;
  - phis only for locals the pre-scan says are assigned in the loop.
- **Guard hoisting**, which MIR's LICM cannot do because a guard is a branch to an exit:
  - candidates are guards on invariant values that dominate the latch;
  - each moves to the preheader, with the header's frame state (exit at the header pc).

  About 150 lines.
- **Ranges and the removal of overflow and −0 checks** for induction variables and `i*n` with
  non-negative operands. This can be a forward pass over the MIR with AV ranges (about 200 lines), or
  done at build time from the pre-scan.
- **Guards emitted as GVN-able compares.** Load shape words through the offset-0 field class (`MFieldAt`
  for offset 0), so that stores to other fields do not kill them.

  Today Jit.hx uses the broad `Opt.MField` (for example Jit.hx:4279 and 4294).

**hxmc patches worth more than any IR choice:**
- `AddOvf`, `SubOvf` and `MulOvf` with a branch on the overflow flag (x64 `jo`, a64 `adds/b.vs`);
- keep 64-bit constants in registers across loops, or emit `cmp r, [rip+c]`;
- rotate loops in the block order.

These are each a few hundred lines in hxmc (IselBase, x64/Isel), and they help BBV and any successor alike.

**Conclusion:** use MIR as the graph. jit2 owns representation selection, guard insertion, the AV facts,
the loop pre-scan and guard hoisting. hxmc owns GVN, condProp, LICM, DCE and the backend.

## 3. Alternative architectures

### A. BBV restricted to shapes, representations from the profile (incremental: E27's stated direction)

- Kinds are no longer version keys. Each slot's representation at a pc comes from the outcome and header
  cells: a number check, as `--num-check` and `--cap-num` do, or an int check.
- Shape versions stay, with a cap at loop headers.
- Effect: nbody's steady state like ver-cap 1 (about 2.4 ms, 8× V8) without the losses ver-cap 1 caused on
  richards and DeltaBlue.
- Code and compile time fall perhaps 2×, but the version CFG stays: no preheaders, phi per slot per
  version, no LICM.
- matmul unchanged.
- Cost: 300–500 lines of deletions and flags in `version()` (Jit.hx:1186–1339) and `refine()`
  (Jit.hx:2762–2862).
- **A good short-term step, but it does not reach the milestone.** It leaves mmflat at about 120 and
  compile cost high.

### B. Two-pass: abstract interpretation over bytecode to a fixpoint, then one-pass emit to MIR (recommended)

**Pass 1** (bytecode, no MIR):
- the loop pre-scan;
- then a forward dataflow over the bytecode CFG, inlined callees included as nested contexts, with the AV
  lattice per slot, seeded by feedback;
- loop headers meet the entry with the back edge's facts, minus the loop's kills;
- widening on ranges.

It also decides:
- where checks go: a feedback-monomorphic predicate the static state does not imply;
- which ops have no feedback, which become exits and are not compiled;
- which polymorphic merges are worth a bounded tail duplication.

**Pass 2:**
- walk the bytecode blocks in reverse postorder;
- emit MIR with natural loops and pruned phis;
- guards branch to shared exit tails;
- calls inline per pass 1;
- then `Opt.redundancy`, `condProp` and `licm`, then guard hoisting and range check removal.

Expected effects:
- **matmul:** mm2d ≈ 40 Ir per iteration (constants, guard hoisting, `jo`), about 30 with double
  elements; mmflat ≈ 45–55, about 35 with double elements.
- **nbody:** ≤ 2 ms with the current object model, about 1 ms with number fields (35–40% of V8).
- **raytrace and DeltaBlue:** roughly parity with BBV until polymorphic dispatch, cheaper calls and
  two-level deopt land. After that 1.5–2× is plausible, but I am not sure of it.
- **Compile:** 5–20× less MIR on the big compiles. RA rounds are still an hxmc issue.
- **Size:** about 2.0–2.5K new lines, against about 1.5K removed once BBV and lazy mode go.

Pass 1 with no feedback is a pure static inference. That keeps AOT's "deterministic, feedback-free" mode
(DESIGN.md "AOT") as one configuration of the same compiler.

### C. Loop-region (trace-like) compiler for hot loops only

- Compile only the hot loop: entered by OSR at the header, leaving to the baseline at every loop exit,
  every path without feedback as an exit.
- The code is tiny, and the compile cost is bounded by the loop body.
- It fits nbody's `advance` loop and matmul perfectly, and avoids the 782-op whole-function OSR compile.
- It does poorly on DeltaBlue and richards, which are call-structured with no dominant loop. Those still
  need a per-function optimizer.
- **Better as a policy of B** (the compile unit is the OSR loop region when entered by OSR) than as a third
  compiler.
- The old `--region-loop` trampoline problem (DESIGN.md) disappears, because exits resume the baseline at
  any pc.

## 4. The minimal competing prototype

**Form:** `Graph.hx`, a separate compiler selected by `--graph`.
- It returns null on any *executed* op outside its subset; the caller then compiles BBV as today.
- It reuses from Jit.hx:
  - `Fn`, the `Exit` records, `resumeAt` and `tierExit` (exits resume the baseline at the exit's pc, at
    WORD kinds);
  - `box`/`unbox` and `int32`;
  - the `rtRoot`/`rtHelper`/`rtVar` seam;
  - `helper` and `check`;
  - the IC and outcome-cell reading;
  - `layoutTest`/`shapeTest` (re-keyed to AV);
  - `compile()`'s pipeline from `Opt.lowered` on.
- Reuse the feedback as recorded: outcome cells (Jit.hx:2865), header cells (Jit.hx:2877), IC entries with
  shape words, and call-site W_FN cells.

**Bytecode subset, phase 1:**
- **constants and stack:** `push_num`, `push_const`, `undefined`, `null_`, `push_true`/`push_false`, `drop`,
  `dup`, `swap`, `nip`;
- **locals:** `get_loc`, `put_loc`, `set_loc`, `inc_loc`/`dec_loc`, `add_loc_loc`, `get_loc_add_num`;
- **arithmetic and branches:** `add`, `sub`, `mul`, `div`, `mod`, `and`, `or`, `xor`, `shl`, `sar`, `shr`,
  `neg`, the relations, `strict_eq`/`strict_neq`, `if_true`/`if_false`, `goto_`, `cmp_jump`,
  `cmp_loc_num_jump`, `cmp_loc_loc_jump`;
- **elements:** `get_array_el` and `get_loc_array_el` (arrays, int index), `put_array_el`;
- **fields:** `get_length`, `get_loc_length`, `get_field`, `get_loc_field`, `put_field` (own properties,
  1–4 layouts);
- **calls:** `call_method` and `call` *only* as Math.sqrt/floor/abs through the built-in table;
- **returns:** `return_`, `return_undef`.

Everything else, in code that has no feedback, is an exit, not a bail.

**Kernels, in order:**
1. mm2d `matmul`, whole function;
2. mmflat `matmul`;
3. nbody `benchNbody`, OSR-entered at the advance loop, compiling the loop region only (C as policy).

`Body` construction is outside the region, so phase 1 needs neither `call_constructor` nor inlining.

**Phase 2**, only if phase 1 passes:
- inlining of `call_method`, with two-level deopt;
- polymorphic shape sets;
- raytrace's `intersect` and DeltaBlue's `benchDeltaBlue`.

**Exits:**
- Each guard branches to a shared cold tail per (pc, frame-state value list).
- The tail boxes and stores the live slots to their homes and calls `jit2_exit`. `tierExit` then resumes
  the template baseline at that pc (`--base-any-pc`).
- A hoisted guard exits with the preheader's state at the header's pc.
- The exit sets its outcome-cell bit, as today, so a recompile widens. Keep `tierCap` and `deoptLimit`.

**Go/no-go against BBV** (F, same binary):

| metric | BBV today | phase 1 go | phase 2 go |
|---|---|---|---|
| mm2d Ir per inner iteration | 64.4 | ≤ 45 (V8 23) | |
| mmflat Ir per inner iteration | 124.6 | ≤ 60 | |
| nbody Ir per run (per pair) | 194.8M (3246) | ≤ 40M (667), better than ver-cap 1 | |
| nbody optimizing compile | 1273 ms, 1.73 MB | ≤ 40 ms, ≤ 150 KB | |
| MIR per compiled op | ~320 (nbody) | ≤ 40 | ≤ 60 |
| raytrace, DeltaBlue steady | 1.5, 9.5 ms | | ≤ BBV +5%, with ≤ 50% of BBV compile ms and code |
| held-out programs (budgeted tiers) | | | no program more than 10% slower; geomean compile ms ≤ 0.5× |
| tests | | all lanes plus `--graph` lanes, including gc (16 KB nursery) and deopt-limit-1 | plus a deopt-stress lane failing random guards |

**Kill conditions:**
- **Phase 1:** mm2d not below 50, or nbody not below ver-cap 1's 45M, with the subset complete. Then the
  loss is not in versioning, and the effort belongs in the object model and hxmc first.
- **Phase 2:** DeltaBlue more than 15% behind BBV after shape sets. Then keep Alternative A's shape
  versions for object code and use the graph for numeric and loop code.
- **Rewrite** only if phase 2 passes and Graph.hx stays under about 3K lines.

**Separate tracks, any time** (they help BBV too, and keep the comparison honest):
- number-represented fields and double elements in Obj.hx (store-side conversion, layouts carrying the
  field's representation);
- the hxmc overflow ops, constants and loop rotation.

Measure the prototype with and without each.

## 5. Risks and principles

- **AOT:**
  - Feedback chooses among speculations but is never needed for correctness. Pass 1 without feedback must
    compile and run; this is a test lane.
  - Keep every runtime reference through `rtRoot`/`rtHelper`/`rtVar` (DESIGN.md "AOT").
  - Shape words taken from ICs are JIT-only constants.
- **Bounded compile:**
  - A per-function budget on ops compiled, inlined ops included.
  - At most `tierCap` optimizing compiles.
  - No whole-function OSR compiles of cold code: compile only what has feedback.
  - Exits share tails.
  - Report MIR per op and RA rounds in `--stats`. Report and track RA rounds; E20's round structure is the
    next RA lever.
- **GC correctness:**
  - Derived pointers (elements arrays, overflow arrays) must never be hoisted across a collecting call or an
    inline allocation's slow path.
  - Rely on hxmc's memory classes (MField and MFrame are killed by calls) and test with the 16 KB-nursery
    lanes. The `gcnc`/`gcbi`/`gcbe` analogues for `--graph` are mandatory.
  - References across calls are reloaded from homes. Facts are carried to the reloaded values, as
    `reload()` does (Jit.hx:2669–2681).
- **Deopt correctness:**
  - Every guard's frame state must be a pc where the baseline has a resume entry (`resumeAt` ≥ 0). The
    builder should assert this.
  - Hoisted guards may only be checks with no side effects.
  - The two-level inline deopt is phase 2's gate.
- **No benchmark-specific shortcuts:**
  - Facts come from the AV lattice and the built-in table, not from per-op special cases.
  - Held-out programs are measured only at the gates.
- **Keep the baseline as the semantic reference.** Every op the optimizer does not handle is either an exit
  or a helper call with the baseline's semantics. Diff output against node in every lane.
- **Unsure:**
  - whether hxmc's LICM handles self-referential header phis once preheaders exist (test on mmflat first);
  - the exact call and return instruction count (estimated, not measured);
  - whether the template baseline has resume entries at call continuations with a result on the stack.
