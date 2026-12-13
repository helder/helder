# jit2 direction review: "node speed on small programs"

Reviewed at jit2 HEAD 120221c. Read-only; nothing in the worktree was changed.
Binaries: `wt/bin/jit2-nt` (timings) and a symbolized build of the same source,
`scratchpad/rev/jit2-sym` (`-D hxmc.symbols`, for callgrind). Scripts and raw
profiles are in `/tmp/claude-0/s/968213425681/scratchpad/rev/` (`split2.py`,
`split.py`, `agg.py`, `cls.py`, `ts.py`, `cg*.tiers`, `code.<program>/`).

Caveats on my numbers:
- Wall times are min of 3-5 on a 4-core host that was sometimes running one
  of my own callgrind jobs; treat differences under 15% as noise.
- Callgrind counts instructions, not time. The compiler runs at roughly half
  the instructions-per-second of the rest (pathfind: 22% of instructions,
  40% of wall), so instruction shares understate compile cost about 2x.
- The tier-up gate is wall-clock driven (Jit.hx:711-729), so under valgrind
  the hottest function can tier up later than natively. The baseline shares
  in section 1.2 are therefore upper bounds.

## 0. Verdict

The headline diagnosis in E29 is right: the optimizing compile is far too
expensive for programs this size, and its code is not fast enough to pay for
it. But the six-step plan is aimed at the wrong sub-causes and is in the
wrong order:

1. **Step 1 (calls reload every reference) is refuted as a cost.** The
   "176 MIR per call_method" figure is counted before dead values are
   dropped. In the machine code of the four largest optimized functions,
   frame loads are 2-6% of instructions, about two per call. I would drop
   step 1 from the plan, and I would not build stack maps at all.
2. **Step 6 (one version per region, kinds from the profile) is the largest
   measured lever and is placed last.** On pathfind's `search` it cuts the
   compile from 150-210 ms to 34 ms today, with flags that already exist.
3. **The plan has no step for execution time outside optimized code.** With
   compile time subtracted entirely, jit2 still only matches node on 3-4 of
   the 8 programs. On json, expr_parser, query_engine and text_stats, 60-75%
   of instructions are in the runtime library, which none of the six steps
   touch.
4. **The size of the gap is larger than the plan implies.** V8's Maglev
   compiles `search` in 2.3 ms and all of pathfind's Maglev work is 8.5 ms;
   jit2 spends 150-210 ms and 160-190 ms. Steps 1-5 are each worth tens of
   percent. The gap is 20-90x.

The good news from the same calibration: node gets its numbers on these
programs from Maglev alone (`--no-turbofan` changes nothing), and jit2's
template baseline is already as fast as V8's Sparkplug. So the target is
well defined and modest in mechanism: a mid-tier that compiles a function in
a few ms and yields 3-8x over the baseline. No TurboFan-class optimizer is
needed.

## 1. Measurements

### 1.1 E29's table reproduces

| program | node | tiers | baseline only | single+checks |
|---|---|---|---|---|
| json_roundtrip | 0.046 | 0.052 | 0.028 | 0.057 |
| expr_parser | 0.095 | 0.152 | 0.114 | 0.145 |
| query_engine | 0.068 | 0.193 | 0.134 | 0.173 |
| raytracer | 0.060 | 0.150 | 0.187 | 0.150 |
| linalg_fft | 0.068 | 0.184 | 0.151 | 0.103 |
| automata | 0.092 | 0.202 | 0.373 | 0.225 |
| pathfind | 0.101 | 0.388 | 0.424 | 0.314 |
| text_stats | 0.229 | 0.420 | 0.483 | 0.487 |

bytecode_vm: node 0.58, tiers 5-7 s, baseline only 4.9 s.

### 1.2 Where the instructions go (default tiers, callgrind)

Self instructions, split by JIT code address (baseline or optimized, from
`JIT2_CODE_DIR`) and by symbol:

| program | compile | baseline code | optimized code | runtime | largest runtime items |
|---|---|---|---|---|---|
| json_roundtrip | 7% | 17% | 0.4% | 76% | jit2_get_ic 9%, StringMap.get 7%, jit2_ic_read 6%, Str.parseInt 4% |
| expr_parser | 19% | 13% | 9% | 59% | jit2_ic_read 9%, Rt.strictEq 5% (+ string compare 6%), StringMap.get 4% |
| query_engine | 16% | 7% | 2% | 75% | StringMap get/set/exists/rebuild 19%, hxmc_zero 6%, ownKeys 4%, Str.parseInt 4% |
| raytracer | 19% | 25% | 21% | 36% | jit2_ic_read 19% |
| linalg_fft | 14% | 40% | 7% | 39% | jit2_get_elem 14%, Lib.index 7%, Obj.setElem 4% |
| automata | 18% | 12% | 46% | 25% | jit2_ic_read 4%, jit2_get_elem 3% |
| pathfind | 22% | 28% | 16% | 34% | jit2_get_elem 10%, Lib.index 6%, jit2_ic_read 4%, Obj.setElem 4% |
| text_stats | 15% | 11% | 10% | 65% | StringMap.get 5%, jit2_get_ic 5%, Lib.binary 4%, Str.parseInt 3%, sort 8% |

Two things follow.

- Optimized code is at most 21% of instructions on seven of eight programs.
  Steps that only make optimized code smaller or faster (1, 4, 6's code
  quality side) act on that slice.
- In raytracer and pathfind the property and element helpers are called
  almost only from baseline code (raytracer `jit2_ic_read`: 482 M
  instructions inclusive from baseline, 0.4 M from optimized; pathfind
  `jit2_get_elem`: 871 M from baseline, 3 M from optimized). The template
  baseline has no inline cache fast path: every property read is a call
  (Base.hx:991-995), every property write (Base.hx:1505-1512), every
  element read (Base.hx:1516-1523) and write (Base.hx:1536-1540).

### 1.3 Compile time excluded: is cheap compilation enough?

`--stats`, wall ms, "run" = total minus compile. Node is whole-process wall;
its startup is 28 ms.

| program | node | default: total / compile / run | gate open (`--compile-share=0`): run |
|---|---|---|---|
| expr_parser | 95 | 161 / 59 / 102 | 79 |
| query_engine | 68 | 207 / 87 / 120 | 118 |
| raytracer | 60-74 | 163 / 57 / 106 | 71 |
| linalg_fft | 58-68 | 199 / 74 / 125 | 54 (37 with single-version) |
| automata | 71-92 | 172 / 66 / 106 | 102 |
| pathfind | 100 | 398 / 160 / 238 | 350 |
| text_stats | 229-240 | 424 / 88 / 336 | 368 |

Compile is 35-58% of wall (21% on text_stats), the largest single block. But
with compilation free and everything compiled, jit2 reaches node's wall time
only on raytracer, linalg_fft, expr_parser and json. automata, query_engine
and text_stats stay about 1.4-1.6x off and pathfind 3.5x. Cheap compilation
is necessary and not sufficient.

Why pathfind stays slow with everything compiled: optimized `search` still
calls `jit2_get_elem` (1107 M instructions inclusive from optimized code in
the gate-open profile). `cur` comes back from `heap.pop()` as a boxed word
and is never narrowed, so `closed[cur]`, `dist[cur]` take the generic path
(pathfind.js:75-88). That is a missing profile-driven check, which is step 6.

Why automata stays slow: optimized `neighbors` (automata.js:42-52) costs
about 1,090 instructions per call for 8 inner iterations; a reasonable
compile is 150-250. Its code is 6,770 machine instructions for ten source
lines, with 21 `idiv` for two `%` in the source, so about 10x duplication by
versions, and 20% of its instructions are register-to-register moves. I did
not trace the remaining per-iteration cost; that is an open question.

### 1.4 What node needs to get its numbers

| program | default | Ignition only | Sparkplug only | Maglev top (`--no-turbofan`) | jit2 baseline only |
|---|---|---|---|---|---|
| raytracer | 0.077 | 0.306 | 0.259 | 0.064 | 0.187 |
| linalg_fft | 0.068 | 0.214 | 0.164 | 0.082 | 0.151 |
| automata | 0.075 | 0.609 | 0.387 | 0.085 | 0.373 |
| pathfind | 0.116 | 0.628 | 0.537 | 0.132 | 0.424 |
| text_stats | 0.273 | 0.464 | 0.487 | 0.269 | 0.483 |
| query_engine | 0.072 | 0.094 | 0.080 | 0.063 | 0.134 |
| expr_parser | 0.133 | 0.170 | 0.186 | 0.097 | 0.114 |
| bytecode_vm | 0.595 | 8.32 | 5.21 | 0.571 | 4.95 |

- jit2's baseline equals or beats Sparkplug everywhere except query_engine
  (a runtime-library problem, section 1.2). The baseline is not what
  separates jit2 from node.
- Maglev alone gives node's numbers. Maglev compile time from `--trace-opt`:
  pathfind 8.5 ms in 19 compiles (`search` OSR 2.3 ms), automata 7.1 ms,
  query_engine 14.9 ms, raytracer 41.5 ms. Node also compiles off the main
  thread (user time exceeds wall); jit2 compiles synchronously.

### 1.5 Is the call cost really the reload? No.

`reload()` loads every WORD/REF slot after every call that may collect
(Jit.hx:2669-2681), with no liveness filter, and `callJs` ends with
`reload(0)` (Jit.hx:3267). That is where the 170 MIR values per
`call_method` come from. But `mirIns` and `JIT2_MIR_OPS` count
`mf.vals.length` before lowering and compaction (Jit.hx:876, 3273-3287), so
loads that nobody uses are counted and then vanish. Classifying the final
machine code (`rev/cls.py` on the code dumps):

| function | instructions | frame loads | frame stores | RA spill loads+stores | reg-reg moves | calls |
|---|---|---|---|---|---|---|
| pathfind `search` | 42,297 | 3.3% | 11.0% | 17.2% | 15.5% | 723 |
| query_engine `group` | 6,098 | 5.8% | 10.4% | 3.6% | 10.4% | 174 |
| raytracer fn 22 | 8,289 | 2.0% | 3.9% | 1.2% | 13.0% | 221 |
| automata `elementary` | 9,578 | 3.1% | 13.3% | 13.7% | 14.4% | 207 |

Frame loads include entry and OSR loads as well as reloads, so reloads are
under two instructions per call. What the reload does cost is build and
instruction-selection time for values that are thrown away, which is part of
phases 0-2, themselves 30-55% of compile. A liveness filter in `reload()`
(the `live[at]` vector already exists, Jit.hx:2600-2632) would recover that
for about five lines. I did not verify which pass drops the dead loads
(`Jit.optimize` is false by default, Jit.hx:212, so it is not `Opt.run`).

What the table does show: the allocator spills values to its own stack slots
(`search` reserves 13 KB of native stack: `sub $0x3428,%rsp`) even though
every reference slot already has a frame home, and version boundaries cost
10-15% in moves.

### 1.6 Would lazy reload be sound? Yes, with three conditions; stack maps are the wrong tool.

How jit2 roots values: JS frames live on hxmc's shadow stack and in a
registered root range; the collector scans those precisely
(Gc.hx:1016 `scanStack`, Gc.hx:222 `addRootRange`) and never looks at
registers or the native stack. Every helper call publishes the frame top
first (Jit.hx:2655). So today a reference is valid across a collecting call
only through its frame home.

Lazy reload ("mark the slot stale, load from home at next use") is sound if:
1. every reference slot is homed before the call (true: `spill()`,
   Jit.hx:2662-2667);
2. nothing derived from a reference survives the call in SSA form: element
   storage pointers, overflow arrays (Lib.hx:652), holders. The facts tables
   are re-keyed in `reload()` today (Jit.hx:2673-2678) and would need to be
   re-keyed at the lazy load instead;
3. "stale" is part of the abstract state at joins. Under BBV that either
   adds a version key (more versions) or forces the load at the edge, and
   with blocks of 1-3 ops that is what would happen almost everywhere. Lazy
   reload then degenerates into "reload live slots only".

Stack maps would need hxmc's allocator to emit per-call location tables, the
collector to walk native JIT frames, and a rule for callee-saved registers
saved inside hxmc-compiled helpers. That is a cross-cutting change to
hxmc's GC and allocator for at most the 2-6% above. It also diverges from
how hxmc roots its own compiled code, which is the model AOT output would
follow. Recommendation: keep "the frame home is the root" as a principle.

### 1.7 Is register allocation time pathological? Partly.

- It is 43-70% of compile wall (`phases`), 78% of compile instructions on
  pathfind.
- Per MIR value, a compile costs 2.4 us (1,246 values), 3.0 us (6,566) and
  4.9-6.9 us (30,756): mildly superlinear, exponent about 1.3. In absolute
  terms that is around 19,000 compiler instructions per MIR value on
  pathfind, which is 10-50x what a linear-scan back end normally costs.
- The time is in interval overlap tests: `Regalloc.allocate` self,
  `overlaps` (Regalloc.hx:1016), `zoneClash` (826), `fixedOverlap` (1189),
  `hotFree` (794), `coldBusy` (745). With the gate open, `overlaps` alone is
  16% of pathfind's total instructions.
- The driver is the shape of jit2's input, not a single bug: intervals with
  many ranges cut by inline slow paths and exit blocks, a fixed range per
  caller-saved register at each of hundreds of calls, and cold-zone ranges
  for every value live into an exit. So steps 2 and 4 should cut RA time
  more than proportionally. But the allocator is a multi-round design
  (Regalloc.hx:201-213) built for hxmc's ahead-of-time use, and I doubt it
  gets within 5x of Maglev's allocator on any input.

### 1.8 OSR: the cost is the exit-free last compile, not the repetition

bytecode_vm's dispatch function is compiled four times, at 10, 14, 20 and
548 ms. The first three are cheap. The fourth is the "last compile the
budget allows: no exits" (Jit.hx:855-857, `tierCap` at Jit.hx:234): 1,590
versions and 561 KB for one 972-op function. "One compile per OSR entry"
would remove 44 ms and keep the 548. The thing to remove is the exit-free
final compile.

## 2. The proposed steps, one by one

| step | verdict | expected effect | cost | kill criterion | how to measure |
|---|---|---|---|---|---|
| 1. calls without reload | drop; do the liveness filter only | 3-8% of compile, about 0% of run time | 5 lines for the filter; stack maps: weeks plus hxmc GC changes | filter: if phases 0-2 drop under 5% on query_engine, revert | `phases`, and `cls.py` frame-load share |
| 2. exits as data | keep, second; needs an hxmc allocator feature | RA time -20-35%, code -15-25% (exits are 4-28% of MIR, frame stores 4-13% of code) | 150-300 lines in Jit.hx plus an allocator patch (below); an allocation-free stub | if compile ms falls under 15% on pathfind and automata, stop | `compileMs`, `phases[3]`, `codeBytes` |
| 3. compile only taken paths | keep, with 2 | MIR -30-50% on branchy functions; fewer versions | branch cells in Base.hx (about 50 lines), a policy in Jit.hx | if `deoptRecompiles` + `exitRecompiles` more than double on any program, or wall regresses on more than 2 of 9 | stats, wall |
| 4. shared out-of-line slow paths | replace: slow path = exit in the optimizer; inline fast paths in the baseline | optimizer: field/array ops 35-56 MIR to about 10; baseline: see A1 | small once 2 exists | same as 2 | `JIT2_MIR_OPS` per op |
| 5. one compile per OSR entry | reframe: remove the exit-free final compile | bytecode_vm -0.5 s of compile; removes the worst code produced | policy change, about 30 lines; depends on 2 and 6 | if any program loops on deopts (more than `deoptLimit` exits at one site after the change) | compile log, bytecode_vm wall |
| 6. one version, kinds from the profile | keep, first | compile -2 to -6x on big functions; unboxes call results and element indices | E24/E27 exist; the remaining mechanism is perhaps 200 lines | below | below |

On step 2's hidden dependency: an exit that is data needs the final location
of every live value at that point. hxmc's allocator turns every use of a
spilled value into a load into a temporary register (Regalloc.hx:1203
onward), so an instruction with 30 "uses" cannot be expressed today. It
needs an operand class "any location, do not load" whose register or slot is
recorded after allocation. I estimate 100-200 lines in Regalloc.hx as a
fourth hxmc patch, but I have not prototyped it and am unsure. Two cheap
measurements should come first, about 20 lines each:
- hash `(at, want, values)` in `exitTo` (Jit.hx:1825) and count duplicates.
  If more than half of the exits are duplicates, sharing exit blocks gets
  most of the size benefit without touching the allocator;
- count exit stores by kind. If most are references, storing reference
  slots home when they are written (as the baseline does) leaves exits with
  only the unboxed numbers to store, and makes `spill()` empty.

On step 6's evidence: on `search`, single-version gives 89 versions, 9,192
MIR values, 53 KB and 34 ms against 255-318 versions, 30,756 values, 186 KB
and 150-210 ms. Across programs compile drops 68 to 25 ms (automata) and 182
to 104 ms (pathfind). It is not uniformly a win: automata's wall time gets
worse (181 to 223 ms) even though 43 ms of compile disappear, so its code or
its tier-up timing costs about 85 ms. I did not find the cause, and E24
measured 4-45% steady-state losses on kernels. That has to be understood
before step 6 becomes the default.
Kill criterion for step 6: with the gate open, "run" (total minus compile)
must be within 10% of BBV's on at least 7 of 9 programs, and compile ms at
most half. If code quality cannot be recovered, keep BBV for loops proven
hot and single-version elsewhere.

## 3. What I would do first, and the order

**First: make the profile-checked single version the optimizer (step 6),
then fold steps 2, 3 and 4 into one rule.** The rule: *the baseline is the
semantics; optimized code contains only what the profile saw, and everything
else is an exit described by data.* A never-taken branch, a shape or kind
miss, an array hole and a non-int index all become the same thing. That is
one mechanism instead of four (versions for kinds, inline generic paths,
`--miss-exits`, the final exit-free compile), and it is the shape of the
tier that the calibration in 1.4 says is sufficient. Why first: it is the
only item with a measured 3-6x on the dominant cost, most of it is already
written, and every later step is smaller once it is in.

Suggested order, each with its measurement:

- **S0. Fix the yardstick (half a day).** Track per program: compile ms,
  "run" ms with the gate open, and the 1.2 split (`rev/split2.py`). Count
  post-selection instructions (`raInsns / raRounds`) or `codeBytes` instead
  of pre-lowering `mirIns`; the pre-lowering count is what misled step 1.
  Targets from Maglev: total optimizing compile at most 15-20 ms per
  program, no single compile over 10 ms, run within 1.3x of node minus
  startup.
- **S1. Step 6**, plus a value profile at call returns and element loads so
  `heap.pop()`-style results get an int check. Explain the automata loss
  first.
- **S2. Runtime library, in parallel (independent of the compiler, about
  1-3 days in total).** This is the only route to parity on json, expr,
  query and text:
  - `Lib.index` parses every string key as an integer and prints it back to
    compare (Lib.hx:723-735): 3-4% on four programs. Test the first
    character before parsing.
  - `===` on strings compares contents (Rt.hx:303-307): about 11% of
    expr_parser with `hx_str_eq_slow` and `MemOps.compareAt`. Compare
    pointers first; consider interning literals and property keys.
  - Dictionary objects and `for-in` go through `haxe.ds.StringMap`,
    including a fresh `seen` map per enumeration (Lib.hx:1077, 1101): 19% of
    query_engine.
  - `jit2_get_ic` at 5-9% on json and text_stats: reads that never hit the
    cache (primitive receivers, I suspect; not verified).
  - `Array.prototype.sort` calling the comparator through `Lib.callFn`
    (8% of text_stats).
  Kill criterion: none needed, each is measurable alone; stop when runtime
  share is under 40% on those four programs.
- **S3. Steps 2+3+4 as the single exit rule**, after the two cheap
  measurements above decide whether the allocator patch is needed.
- **S4. Inline cache fast paths in the templates** (A1): shape compare and
  load for monomorphic reads and writes in `getField` and `put_field`,
  int-index dense-array read and write. Expected on baseline-only runs:
  raytracer -20%, pathfind and linalg_fft -25-35%, bytecode_vm -40%
  (53% of its baseline instructions are in those helpers). About 150-250
  lines in Base.hx, no deopt, no allocator involvement. This is not
  required for parity (Sparkplug has no such advantage), but it is the
  lowest-risk item, it shortens the phase before tier-up, and it is what an
  AOT build would run. Kill: under 10% on baseline-only pathfind, fft and
  raytracer.
- **S5. Decide the allocator question with data.** After S1 and S3, if
  `phases[3]` is still over half of compile, or pathfind's total compile is
  still over 30 ms, the hxmc allocator is the floor. The options are then a
  single-pass allocator for the JIT tier (perhaps 300-400 lines, values
  default to their frame homes) or accepting a 2-3x gap to node on programs
  under 100 ms. The first conflicts with the brief's "reuse hxmc's register
  allocator", so it is the owner's call, not an implementation detail.
- **S6. Remove the exit-free final compile** (step 5 reframed): bound
  deopts per exit site and disable that one speculation, instead of
  recompiling the function without exits.
- Not planned: stack maps; shared slow-path stubs in the optimizer; traces
  or loop-only units (functions here are 100-400 ops, the hot loop is most
  of the function, and E9/E10 already tried regions).

Is a different tier structure better? I considered "improve the baseline
until the optimizer is needed less". Section 1.4 argues against it as the
main line: V8 without an optimizer is 3-9x slower than node's default on
five of these programs, and jit2's baseline is already at that level. The
baseline work (S4) is worth doing for its certainty, not as a substitute.

## 4. Missing principles and risks

- **Deopt storms on short programs.** Profiles are taken over the first
  ~500 counts (Jit.hx:232). Programs with phases will exit after tier-up,
  and each recompile costs milliseconds that a 70 ms program does not have.
  Needed: per-site exit counts, feedback merged into the next compile, and a
  budget of about two optimized compiles per function. Test lanes with
  tier-up at 2 and deopt limit 1 exist (be0, nc0); add one that forces every
  exit once.
- **Exit correctness becomes table correctness.** A wrong kind in an exit
  table is silent corruption instead of a wrong store you can read in a
  dump. Keep the inline-store exits behind a flag and add a lane that
  computes both and compares the frame.
- **The exit stub runs before the frame is valid.** Between a failed guard
  and the frame being written back, references live only in registers. The
  stub must not allocate or collect until every slot is home, and
  `jit2_exit` itself compiles and allocates (Jit.hx:488-500). The table must
  be off-heap, and the stub must save xmm registers for unboxed doubles.
- **GC invariant to write down.** "At a collecting call, no reference lives
  only in a register or native spill slot." It holds today by `spill()` and
  `reload()`. Any change to calls or exits must keep it checkable; the 16 KB
  nursery lanes are the right test.
- **AOT.** Profile-driven kinds, taken-path compilation and "slow path =
  exit" all assume a baseline to exit to and a profile. That is compatible
  with AOT only if the AOT image is the template baseline with inline
  caches for every function (57-94 KB per program today), with optimized
  code as an optional overlay. If AOT is instead expected to be optimized
  code without a baseline, steps 3, 4 and 6 do not carry over. This should
  be decided explicitly.
- **Implementation size.** The rule in section 3 should delete code:
  kind versions, `--miss-exits`, the inline generic paths, the final
  exit-free compile and the MIR baseline. If Jit.hx (4,636 lines) is not
  smaller after S1 and S3, the mechanism was added beside the old one
  instead of replacing it.
- **Synchronous compilation.** Node hides compile time on a second thread.
  jit2 cannot cheaply, so its compile budget is stricter than Maglev's, not
  equal to it.

## 5. Where I am unsure

- Which pass drops the dead reload loads; I only observed that they are
  absent from the machine code.
- The size of the allocator change for "any location" operands.
- Why single-version loses on automata, and why gate-open pathfind runs
  slower (350 ms) than gated pathfind (261 ms) outside compile time.
- The exact baseline/optimized split natively, because of the gate's
  behaviour under valgrind.
- The cause of `jit2_get_ic`'s share on json and text_stats.
- Whether `neighbors`' remaining 4-5x is duplication and moves alone.
