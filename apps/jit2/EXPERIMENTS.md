# jit2 experiments

Measurements on Linux x64 in a cloud container (noisy: about ±10% between
runs; tables take the fastest of 3 where noted). Node is v24.24.0 (V8
13.6.233.17), jitdb's pin. Times are wall clock for the whole process unless
marked "in-process" (`--stats` totalMs: parse, compile and run, without
process start).

Reproduce: `node apps/jit2/vbench.mjs [--holdout] --reps=3 0:4 1:8` (generated
kernels, policy:cap configurations), `helder-jit2 --stats --versions
--policy=N --ver-cap=N file.js` (one program).

> **Reference engine.** Comparisons labelled "node 22" were run with node
> v22.23.5. Earlier copies said node 24 in error. Harnesses now use node 24
> (`/opt/node24/bin/node`, v24.22.3; override with `NODE_BIN`) and print
> its version.

## E1. Specialization budgets: from a per-pc cap to widening

**Question.** At commit 2cb5195, raising `--ver-cap` from 4 to 8 sped `sum`
up 5× (149 to 27 ms) and slowed `bitwise` down (41 to 82 ms, code 8.6 to
16 KB) [independent measurement]. Why, and what is a general policy?

```js
function sum(n) { var x = 0; for (var i = 0; i < n; i++) x = x + i; return x; }
function bitwise(n) { var x = 1; for (var i = 0; i < n; i++) x = (x + (i ^ (x >>> 3))) | 0; return x; }
```

**Causes**, from `--versions` (the versions at each pc with their slots'
kinds, i int32, f double, w any word, r non-number, x int32 below the maximum):

- `sum` (slots n, x, i). The state that runs 30M iterations is `ifi`: x has
  overflowed to a double. At cap 4 the loop header's four slots were taken
  before `ifi` was ever requested: `refine` of the argument n made exact
  versions for all three outcomes (`iii`, `fii`, `rii`) though only one runs,
  and the overflow of `i++` made `iif`. `ifi` then went to the all-WORD
  version, and every iteration boxed x, re-tested every slot's type and
  re-entered the refinement fans: 149 ms. At cap 8 `ifi` found a slot.
- `bitwise`. A combinatorial fan-out, about 190 versions at cap 8: `x >>> 3`
  split on the sign of its result, the add split on overflow, `i++` split on
  overflow, and each outcome's state multiplied the next split's versions.
  Refinement of WORD operands bypassed the cap (exact versions) and fanned
  out three ways at each operand. A larger cap built more of the tree: more
  code and compile time for the same hot path.

Eager versioning spent its budget on outcomes that never execute, and the
generic fallback discarded everything known about the state.

**Changes** (all general; none looks at these programs):

1. Numeric facts at the source, independent of the policy: `a >>> c` with a
   constant `c & 31 != 0` is below 2^31, an int32; an int32 add or subtract
   whose result only feeds `| 0` is the wrapped 32-bit result (exact in a
   double, so ToInt32 of it is the wrap).
2. Typed generic results: bitwise operators always give int32s, comparisons
   booleans, whatever the operands (the generic helper's result is unboxed
   accordingly), so one non-number operand no longer makes later values WORD.
3. Refinement's non-int outcomes are cold, and refinement stops where the pc
   has its specializations already (the generic path instead).
4. Hot versions first in the worklist, so hot states claim the headers.
5. The policy (policy 1): new incomparable versions only at loop headers
   (targets of backward jumps), from hot edges, up to the cap; every other
   state goes to the join of its kinds with an existing version (i+f = f,
   x+i = i, else w), made where missing. Chains of widenings are bounded by
   the kinds' height (two steps a slot), so they need no cap of their own;
   the total budget still bounds the function.
6. Induction facts: on the true edge of `i < b` (b an int32, or `i <= c` for
   a constant below the maximum) i is an int32 below 2^31 - 1, so `i++`
   cannot overflow and adds without a check. The fact is part of the version
   key (kind x), so it survives the edge into the loop body.

**Generated kernels** (`gen/kernels.mjs`: random loop bodies over 2 to 5
locals mixing ints, doubles, overflow, bitwise operators, branches merging
different kinds, nested loops, calls, arrays and strings; outputs checked
against node; seeds 1 to 24 development, 1000 to 1023 held out and not
looked at while developing). In-process geomean ms, worst ratio to the
best configuration for any kernel, total code bytes, versions and compile
time over the 24 kernels:

| config | set | geomean ms | worst/best | code bytes | versions | compile ms |
| --- | --- | --- | --- | --- | --- | --- |
| policy 0, cap 4 (before) | dev | 65.1 | 4.22 | 1,020,509 | 5607 | 1093 |
| policy 0, cap 8 | dev | 60.8 | 4.56 | 1,276,016 | 7187 | 1282 |
| policy 1, cap 4 | dev | 34.8 | 1.91 | 449,509 | 2541 | 324 |
| policy 1, cap 8 | dev | 33.4 | 1.37 | 510,929 | 2756 | 372 |
| policy 0, cap 4 (before) | held out | 62.0 | 4.33 | 1,007,018 | 5468 | 1013 |
| policy 0, cap 8 | held out | 61.6 | 4.64 | 1,319,036 | 7130 | 1273 |
| policy 1, cap 4 | held out | 36.3 | 1.43 | 442,604 | 2402 | 328 |
| policy 1, cap 8 | held out | 34.7 | 1.23 | 525,574 | 2640 | 410 |

(Policy 0 here already has changes 1 and 6's kind but not the rest; the
numeric facts help it too.) Wall clock against node 22 on the same kernels,
policy 1 cap 8: dev 0.76× node's time (worst 2.58×, best 0.15×), held out
0.86× (worst 2.11×, best 0.24×).

The two programs, fastest of 3, wall clock:

| | time | code | versions | compile |
| --- | --- | --- | --- | --- |
| sum, 2cb5195 cap 4 | 149 ms | 4834 B | 52 | 2.4 ms |
| sum, 2cb5195 cap 8 | 29 ms | 5212 B | 65 | 2.8 ms |
| sum, policy 1 cap 4 | 24 ms | 1915 B | 27 | 1.6 ms |
| sum, policy 1 cap 8 | 25 ms | 2209 B | 31 | 1.5 ms |
| sum, node 22 | 55 ms | | | |
| bitwise, 2cb5195 cap 4 | 76 ms | 8590 B | | 6.9 ms |
| bitwise, 2cb5195 cap 8 | 69 ms | 15983 B | | 12.5 ms |
| bitwise, policy 1 cap 4 | 33 ms | 1540 B | 15 | 0.9 ms |
| bitwise, policy 1 cap 8 | 34 ms | 2168 B | 20 | 1.6 ms |
| bitwise, node 22 | 210 ms | | | |

**Decision.** Policy 1, cap 8 (dev set: best worst-case, 4% faster than cap
4 for 14% more code; the held-out set agrees). The cap now barely matters:
the result no longer depends on which states arrive first.

### Failed: cost-ranked reuse (policies 2 and 3)

Policy 1 reuses the first existing version a state fits, which can lose
precision (a hot `ifi` taken into a `wff` made by cold paths). Policy 2
ranked candidates by the precision the state loses and created the cheapest
join while a pc's widened versions were under the cap; it also stopped
coldness at loop headers (a loop entered once through a cold edge runs
hot). Policy 3 was policy 2 with policy 1's coldness.

| config | dev geomean ms | worst/best | code bytes | compile ms |
| --- | --- | --- | --- | --- |
| policy 1, cap 4 | 35.7 | 1.92 | 389,286 | 273 |
| policy 2, cap 4 | 45.1 | 3.21 | 564,972 | 467 |
| policy 3, cap 4 | 44.7 | 3.19 | 571,146 | 495 |
| policy 3, cap 8 | 40.3 | 2.31 | 651,515 | 528 |

Both lost: precise joins made more versions (each cold speculative state
got its own), the widened caps filled with cold states before the hot ones
arrived, and states then fell back further than under policy 1. Before the
induction facts (change 6), policy 2 ran `sum` in 780 ms at cap 2. The
precision problem they targeted was really caused by impossible states (the
overflow of a bounded `i++`); removing those at the source (change 6) fixed
`sum` under policy 1 at every cap. Kept as `--policy=2|3` for comparison.

### Also found by the kernels

- `t.length` of a local (`get_loc_length`) read its key from a wrong
  constant (no operand is a key there).
- Double `%` called hxmc's `fmod`, musl's bit loop (one step per bit of
  exponent difference: about 275 instructions for 4.5e12 % 65521). Integral
  operands below 2^63 now take a 64-bit integer remainder inline (exact;
  the sign of a zero result is the dividend's sign bit). Kernel 1015: 370 to
  115 ms.
- hxmc bug: x64 instruction selection lowers a `Select` of doubles to an
  integer `cmov` on registers that do not hold the doubles (seen
  disassembling `select F64 c (constf -0) (constf 0)`: the -0 is loaded into
  xmm1, then `cmovne %rcx,%rax`). jit2 never emits a double Select (it
  selects bits). Fixed in hxmc (x64 and a64, whose csel had the same flaw):
  `hxmc-patches/0001-select-f64.patch` moves the doubles' bits through two
  general registers, selects there, and moves the result back. Verified by
  making fmod's zero case a double Select again: test/fmod.js fails in all
  lanes without the patch and passes with it. hxmc itself never made such a
  Select (its if-conversion converts only integer phis), so nothing else
  depended on it. The patch is not in the submodule's upstream yet, so jit2
  keeps selecting bits until it is.

### Not done yet (candidates)

- Lazy specialization: compile only the versions reached at run time, with
  side exits that resume in recompiled code. The frame-based convention
  makes the state transfer simple (every live value has a frame home), but
  it needs recompilation and execution feedback, which AOT cannot use. The
  static changes above removed most of the speculative versions it would
  have avoided, so it is deferred until a workload needs it.
- Induction facts through `cmp_jump` (bounds that are expressions, such as
  `a.length`), and for `i--` against a lower bound.

## E2. Polymorphic property reads

`bench/poly.mjs` runs N reads of `o.x`, with `o` cycling through 4 objects in
a pattern of shapes:
- **AAAA:** one shape.
- **AABB, ABAB:** two shapes.
- **ACAC:** two shapes, x at the same offset.
- **ABCD:** four shapes.
- **MEGA8:** eight shapes.

The program measures itself with `performance.now()` around the loop, after a
1000-iteration warm-up. The machine is noisy, so take each number as the best
of 5–7 runs and expect ±15%.

Baseline: a read site's inline cache held one entry `[shape word, offset,
holder or 0, epoch]` in the roots area. Every shape change missed into the
runtime (`jit2_get_ic`, a spilling call that refilled the entry). The cost
was about 23 ns per miss.

### Strategies compared

All keep the entries as data in the roots area, not as patched code, so
the code stays position-independent and AOT-compatible (DESIGN.md).

- **mono** (`--probe=0 --ways=1 --no-mega`): the baseline. The measurements
  ran before probe=2 became the default, so the probe was 0 in them. With
  the probe on, `--ways=1` gave wrong reads (two inline entries over a
  one-entry site; found in review), and `--no-mega` did not stop the probe
  from searching the table. Both are fixed: inline entries are
  min(probe, ways), and `--no-mega` stops the probe and the fill from using
  the table.
- **inline poly** (`--ways=4`): four entries, compared in order. A hit's
  entry address meets in a phi, so one shared tail reads the holder, offset
  and epoch. The runtime fills the first free entry, entries keep the order
  shapes came in, and the last is replaced when all are full.
- **megamorphic cache** (on unless `--no-mega`): a global table of 1024
  entries in the read cache's layout, plus the key's id in the offset word's
  high half. It is indexed by
  `(shape word * 0x9E3779B1 + key id * 0x85EBCA77) >>> 22`.
  - Inline, it is probed after the entries.
  - The runtime fills it instead of a full site's entries, so a site's first
    shapes keep their entries.
  - Key ids are numbered in compile order. That order is deterministic, but an
    AOT image must number keys at link time.
- **probe** (`--probe=N`): N entries inline, then `jit2_ic_probe`. It is a
  runtime function that neither allocates nor throws, so the call spills
  nothing. It checks the remaining entries and the megamorphic table and
  returns the entry's address or 0; the hit path is the same shared tail.

### Results

3M reads, ms (node 22 for reference):

| pattern | mono | inline 4 + mega | probe=1 | probe=2 | node |
|---|---|---|---|---|---|
| AAAA | 9.9 | 6.7–10 | 8.6 | 6.4 | 6.1 |
| AABB | 32.7 | 11.5 | 15.7 | 9.8 | 5.1 |
| ABAB | 69.4 | 10.3 | 14.5 | 11.9 | 6.5 |
| ACAC | 72.4 | 11.8 | 12.6 | 11.2 | 7.1 |
| ABCD | 73.7 | 11.7 | 20.2 | 16.5 | 7.4 |
| MEGA8 | 73.7 | 11.3–16.5 | 19.9 | 19.3 | 13.6 |

What the strategies cost on the generated kernels (24 development kernels,
best of 5, in-process time including compilation). These kernels are
mostly monomorphic:

| config | geomean ms | code bytes | compile ms |
|---|---|---|---|
| mono | 29.2–30.4 | 509,427 | 319–334 |
| inline 4, no mega | 30.5 | 521,719 (+2.4%) | 349 |
| inline 1 + mega | 31.2 | 527,429 (+3.5%) | 350 |
| inline 4 + mega | 30.9–31.8 | 549,332 (+7.8%) | 353–356 (+8%) |
| probe=1 | 30.7 | 537,861 (+5.6%) | 339 |
| probe=2 | 30.6 | 541,878 (+6.4%) | 345 (+4%) |

Held out, mono / inline 4 no mega / inline 4 + mega: 31.2 / 31.7 / 32.7 ms;
code 526,129 / 540,155 / 571,498 bytes.

Memory:
- **Per read site:** 4 words per entry (32 bytes) in the roots area, so 64
  bytes at probe=2 with ways=4 total, against 32 bytes for mono. Entries
  past the inline ones are still allocated, because the probe searches them.
- **Megamorphic table:** a fixed 32 KB.

### Findings

- **Polymorphism needed data, not code.** Inline entries took the
  two-to-four-shape patterns from 33–74 ms to 10–12 ms. The monomorphic hit
  path is unchanged: still one compare of the entry's shape word.
- **The megamorphic table fixes the cliff.** MEGA8 went from 74 to 11–16 ms
  inline (node 13.6), and to 19–20 ms through the probe.
- **Inline code costs compile time and size, not hit speed.** Every site
  pays for entries and probes it may never use: +8% code and +8% compile time
  on monomorphic kernels. Compile time is part of the in-process number,
  which is where the 3–6% slower kernel geomeans come from.
- **Default: probe=2** (two entries inline, the rest and the megamorphic
  table through the runtime probe). Only code size is a solid difference
  between the variants. probe=2 adds 6.4% over mono against 7.8% for inline
  4 + megamorphic, about a fifth less (not half, as an earlier version of
  this record said). Inline 4 without the megamorphic table is smaller still
  (+2.4%), but it has the 74 ms MEGA8 cliff. The kernel geomeans (29–32 ms)
  differ by less than the noise, so the compile-time attribution above is a
  hypothesis, not a measurement.
  - probe=2 is as fast as inline 4 for two shapes, 30–40% slower than
    inline 4 for 4 to 8 shapes, and 4–5× faster than mono there.
  - The probe's call sequence is what costs the bytes, so a shared
    out-of-line probe stub is the next thing to try for size.
- **The modulo, not the reads, dominated the monomorphic loop.** At 30M
  reads AAAA was 96 ms against node's 38. The loop's `i % 4` compiled to
  `idiv`; a non-negative int modulo a power-of-two constant is now an And
  (96 → 79 ms). The sign test stays, because the IDX fact is an upper bound
  only.
  - The rest of the gap: block layout (jumps between scattered blocks, phi
    moves at edges), `objs` checked as a WORD every iteration (its array
    checks not hoisted), and the entry's shape, holder and offset loaded from
    memory where V8 compares an immediate shape and uses a constant offset.
- **Shape-check elimination and constant offsets need the shapes at compile
  time.** With data-driven entries a second read of the same object checks
  its own site's entries again (cheap, but not free). With shapes known when
  the code is made, a read becomes a compare against an immediate and a load
  at a constant offset. Two following reads of the same object then need no
  check, and a loop-invariant object's checks hoist. Getting the shapes then
  means compiling after the site has run: lazy specialization (E3) or
  feedback-driven recompilation.
- **Reads that are never cached** (review): absent properties, properties
  past a shape's inline slots, `length` of arrays, and primitive receivers
  did two compares, the probe and the runtime on every read.
  - Absent properties are now cached: their entry is a prototype hit on a
    one-word object holding undefined. A property added to a prototype
    invalidates it through the epoch, and one added to the object through
    its shape.
  - The others remain.
- **Roots hygiene** (review): every word of a cache entry now reads as a
  non-reference to the collector, which scans the roots area by address
  range. The shape word and the epoch are tagged ints, and the offset word's
  high half is 0xFFFF then the key's number, under 2^16; keys past that have
  no megamorphic entries.
- **Also found:** -0 printed as "-0" by `String(-0)` and `join` (a new
  modulo test caught it). Number::toString gives "0" for both zeros.

## E3. Lazy versioning: versions compiled once run

`--lazy[=mode]`: a jump to a version (pc, kinds) not yet run is an exit.
The exit boxes the state into the frame's slot homes and calls `jit2_exit`.
The runtime marks the version run, compiles, and runs the new code from the
exit's state (argc -1 selects that entry). Past `verCap` run versions at a
pc, versions are made eagerly as before. Function objects holding replaced
code are redirected by a generation word checked in the prologue.

Two things the prototype exposed that eager compilation had hidden:
- **Global function declarations ran at compile time.** A recompilation
  replaced `Point` with a fresh function object, losing
  `Point.prototype.norm2`. Declarations now run once per function.
- **Every compilation made new `Fn` records for its closures, and new caches
  and constants in the roots area.** A recompilation lost its closures'
  code, and the roots ran out. A bytecode function now has one `Fn`
  (`Fn.of`), and caches and constants are kept per site, by pc, order in
  the op and size. That makes a site's versions share one cache: one
  feedback record per bytecode site, which feedback-driven specialization
  wants. In eager mode it also uses fewer root words.

### Results so far

`--stats`. No runtime facts are used yet beyond which versions ran.

| | compiles | compile ms | code bytes |
|---|---|---|---|
| test/objects.js, eager | 15 | 150–182 | 88,282 |
| objects.js, mode 0 (recompile the function with an entry at the exit) | 252 (237 exits) | 8,329 | 6,323,791 |
| objects.js, mode 1 (compile a region from the exit; the function again at its next call) | 256 (237 regions) | 730 | 133,954 |

24 dev kernels, best of 3:

| config | geomean ms | code bytes | compile ms |
|---|---|---|---|
| eager 1:8 | 33.2 | 541,878 | 393 |
| lazy=1 | 32.3 | 603,027 (+11%) | 418 (+6%) |
| lazy=0 | 59.8 | 2,548,032 | 1,248 |

- **Mode 0 is quadratic and dead.** Every exit compiles the whole function
  again; a script's top level exits hundreds of times.
- **Mode 1 runs as fast as eager on the kernels by wall clock, at a little
  more code and compile time.** *Corrected:* this first said the kernels
  "run most of their code". They do not: only 21–29% of eager code executes,
  per the architect's coverage count. Lazy mode still emits more, because a
  region repeats its continuation's code.
- **By instructions (callgrind Ir, `vbench --ir`, deterministic), mode 1 is
  ahead:** 265.1 Mi geomean against eager's 305.7 (−13%), and the worst
  kernel's ratio to the best falls from 3.65 to 1.62. The gain comes from
  the versions it does compile: these are the kinds that actually arrive,
  not eager's static guess that ints are likely and doubles are cold. The
  farr kernel shows it: 61 Ir per element eager, 44 lazy. Wall clock was
  too noisy on this machine to show it.
- **Compile cost per region (~3 ms) is mostly fixed cost** (optimizer,
  allocator and emitter set-up per function). Many small regions pay it
  each time.
- **What lazy compilation is for: facts only a run gives**, namely object
  shapes, argument kinds and call targets at the point a version is first
  reached. That is the next stage, and its value has to come from those
  facts, not from compiling less.

## E2b. Root area: cache memory and scan cost

The roots area is the bottom 64K words of the shadow stack. Caches, constants
and globals live there at fixed addresses, and the collector scans all of it
on every collection, used or not (`Gc.scanStack` from the stack's base).

- **Use.** A read site takes 4 words per entry: 16 at ways=4, 8 at ways=2.
  A write site takes 4. The megamorphic table takes 4,096 words, absent
  properties' holder 1. test/objects.js uses 5,223 words for 76 read sites,
  most of it the table.
  - At 8 words a site, about 7,500 read sites fit before "out of root
    words". That is a medium-sized program, not a large one.
- **Scan cost is the reserved size, not the used size.** gcheavy (3M small
  objects, 256 KB nursery):

  | root words | ms |
  |---|---|
  | 64K | 61 |
  | 1M | 615 |

  With the default nursery the difference is within noise (41–140 vs
  73–88 ms). So the area cannot simply grow.
- **Its base cannot move either.** main's own frames sit below it on the same
  shadow stack.
- **Done:** ways=2 by default, so a site's 3rd and later shapes go to the
  megamorphic table. That is 8 words a site, and poly.mjs is within noise of
  ways=4.
- **Open options**, to decide with the specialization stage, which changes
  what caches hold:
  1. Caches in heap arrays per function, reached through one root word. That
     costs a load of the base, which hoists in loops, plus write barriers on
     the runtime's fills.
  2. The megamorphic table in the heap, saving 4,096 root words.
  3. A non-moving, scanned region for caches, if hxmc's allocator can
     provide one.

## E4. Stage A: cliffs found by the micro kernels

The micro kernels are in `bench/micro`. The metric is instructions per
iteration, measured with callgrind (`bench/ir.mjs`, deterministic). The
node 24 column comes from the architect's run of the same kernels.

| kernel | before | after | node 24 | change |
|---|---|---|---|---|
| arr | 207 | 74 | 23 | array/string `.length` inline |
| farr | 565 | 61 | 16 | WORD operands: number test inline (lazy=1: 44) |
| field | 302 | 137 | 23 | same |
| str | 961 | 112 | 36 | string receivers in caches; `charCodeAt` inline |
| alloc | 774 | 430 | 81 | [[Construct]]: "prototype" index on the shape; isObject inline |
| call | 73 | 73 | 18 | (next: inlining and direct calls) |
| method | 91 | 91 | 15 | (same) |
| num | 29 | 29 | 33 | |

The 24 development kernels, measured in Ir (`vbench --ir`; Mi per run, so
compilation is included):

| config | geomean before | geomean after | worst/best before | worst/best after |
|---|---|---|---|---|
| eager 1:8 | 305.7 | 304.3 | 3.65 | 2.50 |
| lazy=1 | 265.1 | 270.7 | 1.62 | 1.49 |

Eager code grew 532 KB → 570 KB (+7%). This is the inline number test's
cold paths.

**Findings**
- **The farr cliff came from the static guess, not from arithmetic.**
  Refining assumes ints are likely, so a hot double lands in a cold
  version. The accumulator then widens to WORD at the loop header, and the
  version cap blocks any further refinement. The inline test makes the
  generic path cheap. Lazy versioning removes the guess, because it
  compiles the kinds that actually arrive. Runtime facts are worth more
  here than another static rule.
- **The kernels barely move on geomean but lose their worst case.** Their
  time is dominated by compile cost and by calls, which is the next stage.
- **What is left in alloc:** ~112 Ir in `newThisW`, which chains through
  `Fn.all` and `Shape.all`; ~48 in `Mem.alloc`; and `hxmc_zero`, a
  `rep stosb` that callgrind counts per byte. Inline nursery allocation
  would remove these, at the price of coupling to hxmc's TLAB
  (`rt_young_ptr`, `rt_young_rlimit`) and header format.

## E5. Tier 0 without hxmc's optimizer

Proposed and first measured by the architect agent: skip `Opt.run()` and
keep `Opt.lowered`. The rerun here is after the `charCodeAt` fix below.
The figures are `vbench --ir`, in millions of instructions per run with
compilation included, and every run matches node 24's output.

| kernels | config | geomean Mi | worst/best | code bytes | compile ms (sum) |
|---|---|---|---|---|---|
| numeric, dev | Opt | 304.3 | 2.24 | 569,953 | 26,540 |
| numeric, dev | no Opt | **291.0** (−4.4%) | 1.97 | 632,778 (+11%) | 21,067 (−21%) |
| numeric, dev | no Opt, lazy=1 | 264.1 | 1.69 | 604,590 | 23,625 |
| numeric, held out | Opt | 340.5 | 1.81 | 607,755 | 26,970 |
| numeric, held out | no Opt | **321.6** (−5.6%) | 1.26 | 685,499 (+13%) | 22,553 |
| objects (`--gen=objects`), dev | Opt | 706.1 | 2.33 | 2,276,890 | 68,411 |
| objects, dev | no Opt | **545.2** (−23%) | 1.59 | 2,162,017 | 44,878 (−34%) |
| objects, dev | no Opt, lazy=1 | 467.6 | 1.02 | 1,456,135 | 44,414 |

On the micro suite (architect's figures): fixed cost (start-up and
compilation) is −49%, and Ir per iteration is +1.8% (call and closure about
+5%).

**Why it pays.** Opt is only ~15% of compile time itself. But its GVN
lengthens live ranges, so the register allocator spills and reruns. On
read.js that is 7 allocation rounds against 4, and `Regalloc.allocate`
falls from 45.4M to 23.6M Ir.

**Why Opt buys so little.** Slow paths rejoin the hot path with values
reloaded after a collecting call, so every loop-carried reference is a
real phi, and LICM and unswitch find nothing invariant. Guard hoisting has
to come from kinds and runtime facts, not from LICM. Running only some of
the passes is not viable: redundancy elimination is required by the later
passes, and condProp, LICM and unswitch each save under 6%.

**Decision.** Tier 0 runs without Opt. `--opt` turns it back on, and a test
lane keeps that path covered. An AOT build, where compile time is free,
would turn it on.

**Found on the way: a code-growth regression of mine.** The inline
`charCodeAt` was guarded only by "one int argument", so every
`Math.floor(i)` split its continuation in two. That took code from 570 KB to
890 KB and Ir up 35%, and the stage A geomean hid it. It now applies only
where the bytecode reads `charCodeAt`. A code-bytes figure now sits next to
every Ir figure.

**Lazy=1 on the object kernels** has 14% fewer Ir than eager, 33% less
code, and worst/best 1.02, but twice the versions. This is more evidence
that runtime facts pay most where objects are involved.

## E6. Lazy versioning only at refine outcomes (lazy=2, now the default)

The architect's experiment. A version waits to be compiled until it first
runs only where `refine` splits a WORD into int, double or ref. Everything
else compiles eagerly, and a script's top level (run once) is fully eager.
The question was whether the facts that matter are the outcomes of these
static guesses. The pass condition was lazy=1's Ir at no more than 1.3×
eager's versions; the kill condition, under 10% gain.

`vbench --ir`, 24 kernels per set, all matching node 24. Columns: eager,
lazy=1, lazy=2.

| kernels | geomean Mi | worst/best | code bytes | versions | compile ms |
|---|---|---|---|---|---|
| numeric, dev | 291.0 / 264.1 / **253.5** | 2.44 / 1.69 / **1.19** | 633K / 605K / **589K** | 2841 / 10713 / **2735** | 22.3K / 23.9K / **19.4K** |
| numeric, held out | 321.6 / 306.0 / **282.0** | 1.48 / 2.20 / **1.02** | 685K / 600K / **565K** | 2695 / 10288 / **2317** | 23.9K / 23.4K / **18.9K** |
| objects, dev | 545.2 / 467.7 / **407.1** | 1.71 / 1.31 / **1.00** | 2162K / 1456K / **1349K** | 10458 / 22434 / **8035** | 46.7K / 45.7K / **31.4K** |
| objects, held out | 554.5 / 476.5 / **425.6** | 1.86 / 1.33 / **1.00** | 2000K / 1381K / **1252K** | 9740 / 18065 / **6838** | 48.8K / 44.2K / **34.4K** |

On test/objects.js, compile time is 66 ms eager. Lazy=2 took 224 ms while
its top level was lazy, and takes 72 ms with the top level eager.

Micro suite at lazy=2 (Ir per iteration; node 24 in brackets): alloc 446
(81), arr 63 (23), call 79 (18), closure 74 (15), farr 51 (16), fib 6
(2.9), field 128 (23), method 94 (15), num 29 (33), read 52 (35),
str 103 (35). The geomean ratio is 3.12, and the worst is method at 6.26.

**Findings**
- **lazy=2 beats both alternatives on every measure, and does so on both
  held-out sets.** Against eager: −12% numeric and −23% objects, fewer
  versions, ~20% less code, ~25% less compile time. It even beats lazy=1:
  lazy=1's region exits elsewhere cost more than they teach.
- **The facts worth waiting for are the outcomes of the static type
  guess.** No shape or call-target feedback is used yet.
- **Decision:** lazy=2 is the default, and `--eager` gives the old
  behaviour. Both lazy=1 and eager stay covered by test lanes.
- **Risk:** fib has 546 versions and 67 KB of code against 75 versions and
  13 KB eager. Recursion keeps meeting new kind combinations at call
  returns. That needs a cap or widening per refine site if it shows up
  elsewhere.
- **Next:** calls are now the worst ratio (method 6.3×, closure 4.9×,
  call 4.4×). Call-target feedback with direct calls and inlining comes
  next.

## E7. Inlining by observed call target

A call site records its callee's Fn word, one store per generic call. A
later compilation that finds a small callee recorded there compiles the
callee's bytecode into the caller. That later compilation is lazy=2's
region or the function's recompile; the first compile has no target, so
nothing new is needed to trigger it.

The rules:
- **Guard:** the callee is a function of that Fn. This is code identity,
  so the closures of one function share the guard.
- **Arguments** are passed as their kinds.
- **Returns** are joined, typed where they agree.
- **Throws** go to the caller's handling.
- **On guard failure:** the generic call, with its continuation compiled
  when first run.
- **Limits:** 48 bytecode units and a frame of 48 words. No closure
  creation, try, `arguments`, rest, new.target, generators or class
  definitions. Depth 1, and never the function itself.

Before this landed, two fixes from the architect went in:
- **A region memo per exit key** (fib: 44 compiles → 4, 69 KB → 15 KB).
- **A cheaper callee test.** Byte 3 of word 0 is compared with FUNCTION,
  which is now 0x81, so no string's int32 length matches it.

**A bug found by the kernels.** At first, lazy exits inside inlined bodies
were the callee's, so the caller's copy took them on every pass: a runtime
call with a string key each time. Objects kernel 22 ran 9× slower than
without inlining. Inlined bodies are now compiled whole. The aggregate
hid this: 7 of 24 kernels regressed while the geomean moved only +33%.

Results after the fix (`vbench --ir`; inlining / `--no-inline`; all match
node 24):

| kernels | geomean Mi | worst/best | code bytes |
|---|---|---|---|
| numeric, dev | **230.3** / 248.3 (−7.2%) | 1.03 / 1.52 | 606K / 583K (+4%) |
| numeric, held out | **270.6** / 278.0 (−2.7%) | 1.02 / 1.20 | 621K / 560K (+11%) |
| objects, dev | 401.1 / 400.0 (+0.3%) | 1.19 / 1.21 | 1443K / 1344K (+7%) |
| objects, held out | 420.6 / 417.4 (+0.8%) | 1.17 / 1.10 | 1408K / 1247K (+13%) |

Micro suite (Ir per iteration; before the call stage → now; node 24 in
brackets): call 79 → 37 (18), closure 74 → 42 (15), method 94 → 68 (15),
fib 6.0 → 4.0 (2.9). Geomean ratio 3.12 → 2.59, and the worst is now
field at 5.50.

**Verdict against the architect's gate:**
- *Failed* on the object kernels: under the 15% kill line, with code
  +7–13%.
- *Passed* on the micro calls only partly: call/closure ≤ 25 Ir was the
  gate; they are at 37 and 42.

The object kernels' calls are mostly method calls. Inlining a method body
leaves both the method's prototype IC read (~21 Ir) and the body's
`this.x` IC, which repeats the shape tests the caller just made. That is
the architect's point 2–3: the gain needs receiver-shape facts, not a
callee guard. Inlining stays on, because it wins on numeric code and the
micro calls, but its value depends on the next step: monomorphic reads
specialized to the observed shape (constant shape word, constant offset)
and shape facts that skip repeated tests on the same object. Those also
address field (128 vs 23) and read.

## E8. Shape facts: accesses specialized to the observed shape

A compilation that finds a site's cache holding one entry specializes the
access to it:
- **The test:** the shape word is a constant compare and the offset a
  constant. A prototype hit compares the epoch with a constant and loads
  the holder from the cache.
- **The fast path stays in the same block** and records the shape as a
  fact of the MIR value. Later reads and writes of that value skip the
  test until a call, a transition (which drops every fact, since other
  values may be the same object) or a version boundary.
- **A write that transitions** stores the new shape word as a constant.
- **Where the test fails:** a lazy exit with the op's own state. The region
  compiled there runs the op generically (`Exit.generic`). The first cut
  emitted the cache's full generic code at each site instead.
- **Off:** at a script's top level, and with `--no-shapes`.

A bug on the way: the fast path continuing in place returned "go on"
without advancing `pc`, so the compiler re-read the same op forever.

Results (`vbench --ir`; shapes / `--no-shapes`; all match node 24):

| kernels | first cut: Mi | code | with generic exits: Mi | code |
|---|---|---|---|---|
| numeric, dev | 230.7 / 230.3 | +2% | 229.9 / 230.3 (−0.2%) | +1% |
| objects, dev | 410.3 / 401.3 (+2.2%) | +14% | **394.8 / 401.3 (−1.6%)** | +6% |
| objects, held out | 428.1 / 420.6 (+1.8%) | +15% | **415.0 / 420.6 (−1.3%)** | +8% |

Micro Ir per iteration, `--no-shapes` → shapes: field 128 → 88, method
68 → 55, alloc 424 → 396, read 52 → 48, AAAA 55 → 48. The suite
geomean ratio to node 24 is 2.45 → about 2.4, with the worst now alloc
at about 4.9.

**Findings**
- **The object kernels are compile-bound.** Their Mi per run is mostly
  compilation under the deterministic count. So any code a speculation
  adds is paid in full, and a feature has to be cheap to compile before
  it can pay at run time. The first cut lost for exactly this reason; the
  generic exit turned it into a small win.
- **Small run-time gains on these kernels will keep being swamped** until
  compile cost falls. The regalloc work of E5 (rounds, the tier-0
  allocation mode) is now the lever for the object kernels, more than
  further speculation.

## E9. Constructors, not-yet-run sites, and why regions dominate code

Four experiments after E8. The architect's measurements drove the
choices: callgrind Ir attributed to each code blob, tagged by how it was
compiled.

### Review fixes (5de57d9)
- The caller's shape facts are cleared after an inlined body.
- With one IC way, prototype hits are not specialized: entry 0, which
  holds their holder, can be rewritten.
- The prologue's stack margin includes what calls (argc + 3 words) and
  inlined bodies write past the frame.
- A `--ways=1 --no-mega` test lane runs every test.

### Not-yet-run sites by the runtime (`--first`, off: negative)
**What was tried.** At compile time 1,426 of the dev object kernels'
property sites had an empty cache. With `--first`:
- An empty site calls the runtime.
- Its first run marks the function for recompilation at its next call
  (`--first-after=N`).
- A second run from the same code takes a lazy exit, so a hot loop in a
  single-call function gets a region with the feedback.

| config | objects dev Mi | worst/best | code |
|---|---|---|---|
| default | 394.8 | 1.04 | 1.53 MB |
| first run only (no loop trigger) | 408.2 | 2.02 | 1.48 MB |
| `--first` | 399.0 | 1.12 | 1.64 MB |
| `--first --first-after=8` | 399.9 | 1.13 | 1.66 MB |

**Why it lost.**
- Code in first compiles that is never recompiled is only 8.7% of these
  kernels' Ir, and nearly none of that is in the cache helpers.
- The first-run-only variant made single-call loops slower: the worst
  kernel ran at 2.02× its best config.
- The loop trigger fixed that, but each extra trigger compiles one more
  region (3.7 KB on average), so code grew.

**Kept from it (always on).** An op whose specialized access missed (a
generic exit) is not specialized again (`Fn.unspec`), and a memoized
generic exit marks its function for recompilation. Before this, a one-way
put site shared by `new A2` and a derived class's `super()` (kernel 6)
was specialized to whichever shape came last and exited on every call:
200,000 exits.

### `new` by a per-site cache, then constructor inlining (c2b086f, 6e2ba4c)
**Where the time went.** `jit2_new_this` was 23–35% of the constructor
kernels, about 231 Ir per `new`:
- 112 in the lookups: isFn, the derived-constructor flag, the prototype
  slot, the prototype's instance shape.
- 74 in the collector's allocation, mostly zeroing.
- 48 in `Obj.alloc`.

**The cache.** Five root words per site: the function's shape word, its
prototype value, its `W_FN`, the instance shape id and the prototype
slot's offset. An inline test passes the cached shape to one helper,
which then only allocates.
- Keying on the prototype value rather than the function keeps
  `F.prototype = other` correct (test/ctorproto.js).
- A class created per call still hits, because nothing depends on the
  function object's identity.

**Constructor inlining.** The cache's `W_FN` word is the feedback. A
plain, small constructor is inlined behind a `W_FN` guard, and the
result rule (an object returned, else `this` from the frame) is shared
with the call path (test/ctorinline.js).

| | Mi / Ir per iteration |
|---|---|
| objects, dev | 394.8 → 386.7 (cache) → **378.2** (inlining), −4.2%; code +3% |
| objects, held out | 415.0 → **405.2** (−2.4%) |
| numeric, dev / held out | 229.9 / 269.3 (unchanged) |
| micro alloc | 410.7 → 346.5 → **274.7** (node 81) |

The micro suite's geomean ratio to node 24 is now 2.34. The worst is
field at 3.78; alloc is down to 3.42.

### Short regions (negative, not committed)
**What was tried.** A region entered inside a loop ended at the back
edge with an exit to the header's state. One memoized region per header
was recompiled up to 3 times as more outcomes were reached.
(`scratchpad/short-regions.patch`.)

**Result.** Regions went 294 → 441, code 1.63 → 1.72 MB and compiles
524 → 674, worse on 20 of 24 kernels.

**Why it lost.** The architect's per-blob data:
- Regions are 69% of all code.
- 217 of 294 regions (623 KB) run under 10,000 Ir in total; the median
  non-hottest region runs 147 Ir before being superseded.
- In 82 of 115 functions the hottest region is the last one compiled.

So the waste is the *number* of compiles per discovered outcome, not
their shape. Short regions still compiled something per outcome.

**Rejected alongside.**
- Eager refine arms: 2.17 MB against 1.63 MB.
- A full recompile with an OSR entry per exit: E3's mode 0 again.
- Version entries with state in frame homes: they box loop state on hot
  back edges.

**Next.** A one-iteration *learning* region: unknown refine sites in it
record their outcome instead of exiting, and the real region is compiled
once at the back edge.

## E10. Learning regions (now the default)

**What changed.** The first lazy exit inside a loop, per loop header,
compiles a *learning region*:
- It covers the loop's code from the exit on.
- Refined values are not split by kind. Each refine site ORs the outcome
  it saw (int, number, other) into a root word, and the code goes on
  generically.
- An exit at the back edge, or out of the loop, then compiles the real
  region (key suffix `:l2`). In it, and in every later compilation, a
  refine arm whose outcome was recorded is compiled eagerly; the others
  stay lazy exits.
- Exits after a loop has learned compile full regions as before.

Flags: `--no-learn` turns it off. `JIT2_TRACE_EXITS=1` traces exits.
`--learn-iters=N` runs N whole iterations generically first (stage 2,
below); the default is 0.

**Results** (`vbench --ir`, Mi per run, all match node 24):

| kernels | `--no-learn` | learning | code |
|---|---|---|---|
| objects, dev | 378.8 | **374.5 (−1.1%)** | 1.58 → 1.49 MB (−5.4%) |
| objects, held out | 406.0 | **394.9 (−2.7%)** | 1.55 → 1.49 MB |
| numeric, dev | 230.1 | **219.0 (−4.8%)** | 611 → 573 KB |
| numeric, held out | 269.5 | **265.1 (−1.6%)** | 617 → 587 KB |

- **Worst cases.** The worst kernel against its best config improves in
  three sets: objects held out 1.34 → 1.12, numeric dev 1.70 → 1.21,
  objects dev 1.36 → 1.19. On numeric held out it is 1.14 → 1.19.
- **Losers.** Some kernels do worse, by up to 12–19% on objects, where
  an outcome first seen after the learning iteration still costs a full
  region.
- **Micro suite.** Per-iteration Ir is unchanged. Fixed cost rises,
  501 → 541 Mi in total, mostly str (+27 Mi): the learning regions' own
  compile.

**What did not work**
- **One-iteration learning arrives too early for many loops.** An
  accumulator that starts as an int becomes a double after the first
  iteration, so the real region still takes late exits.
- **Stage 2** (`--learn-iters=8`): after the first iteration, the whole
  loop ran generically for N iterations, then the real region was
  compiled. It removed the late exits in the traced kernels, but its
  regions were large:
  - 4.5 KB each with inline generic arithmetic (which splits into
    versions), 2.8 KB with arithmetic by the runtime;
  - 494–800 KB in total, against the 360 KB it saved in real regions.
  - Code grew to 1.77–1.91 MB. Off.
- **The architect's −30% code estimate was not reached.** Learning
  regions cost about 1.6 KB each (142 KB for 88 loops). Late outcomes
  remain the main source of throwaway regions.

**Open.**
- Make generic code compact enough that learning over several
  iterations pays: an out-of-line generic op per bytecode op, not inline
  tests.
- An arrival counter on late exits.

## E11. Two small changes measured: the inner-loop learning cliff, NaN boxing

**The inner-loop cliff in learning regions.** A learning region runs an
inner loop generically. If the outer loop runs few iterations, that is
nearly all of the run: the architect's test/rv_learn2.js ran 48.4 Ir/iter
against 13.4 when fixed.

| inner-loop rule | numeric dev Mi | rv_learn2 Ir/iter |
|---|---|---|
| none (E10) | 219.1 | 48.4 |
| exit at every inner back edge | 232.3 (+6%) | 13.6 |
| **generic up to 256 iterations, then exit (kept)** | **219.4** | **13.6** |
| generic up to 4,096 iterations | 219.4 | — |

Exiting at every inner back edge compiles one more region per inner
loop. The counter keeps short inner loops learning, as before, and
bounds the cliff. `--learn-inner=N` sets the limit.

**NaN boxing by a cold branch (reverted).** Boxing a double tests for
NaN with a branchless select, about 9 instructions after the operation.
A branch to a cold block instead saved 5 Ir/iter on micro field
(88 → 83), but:
- objects dev: 373.9 → 385.2 Mi (+3.0%);
- numeric dev: 219.1 → 220.7 Mi (+0.7%).

The extra blocks per boxed double cost more compile time than they
save, on kernels that are compile-bound. The select stays. A cheaper
form would need the check fused into the backend's lowering, not more
MIR blocks.

**Note.** These were found because the first combined commit (7c94fe2)
measured objects 385.2 / numeric 233.3 against E10's 374.5 / 219.0. Each
change was then isolated with `vbench --exe=` and flags.

## E12. Shape versions: shape facts carried across version boundaries

**The problem.** Shape facts were keyed by MIR value and cleared at every
version entry. Under lazy=2 each refine outcome is a version, so a loop
re-proved its invariant object at every access. In micro field
(`o.x = o.x + o.y; o.y = o.y ^ i`), the architect counted 40 of 88
Ir/iter in object guards: tag test, type halfword, shape word, four
times. Object guards were about 10% of all dev-kernel Ir.

**The change.** A version can carry, per object slot, the shape word
known on entry:
- These versions are stored apart (`svers`) and found only by kinds plus
  exact shapes, so an edge without the facts never reaches one. That
  keeps every other lookup by kinds sound.
- `enter()` turns the carried shapes back into facts on the phis.
- Bounds: verCap per loop header, 2 at other pcs, within the version
  budget; none in cold code or inlined bodies.
- A loop's back edge therefore reaches a header version whose accesses
  to an invariant object test nothing.
- Calls and transitions still clear facts.
- `--no-shape-vers` turns it off.
- test/shapevers.js covers a call, an alias transition and a kind change
  inside the loop.

A bug on the way: rewriting the version lookup dropped the exact-kinds
match, so each lookup made a new version; test arith under `--lazy=1`
then never finished. Found by the test lanes; fixed before measuring.

**Results** (`vbench --ir`, `--no-shape-vers` → on):

| kernels | Mi | worst/best | code |
|---|---|---|---|
| objects, dev | 373.9 → **369.2 (−1.3%)** | 1.11 → 1.04 | +0.3% |
| objects, held out | 394.1 → **393.4 (−0.2%)** | 1.09 → 1.04 | +0.6% |
| numeric, dev | 219.4 → 219.4 | | 0 |

- Micro field 88 → 71 Ir/iter (node 23). The architect's gate was 55.
  The rest is the double field's kind dispatch and unbox/box, which needs
  field representation feedback.
- Micro suite geomean ratio to node 24: 2.34 → 2.30. The worst is now
  method at 3.66.
- Kept: a small, regression-free gain, short of the −3% objects gate.

**Noted.** farr rose 51 → 54 Ir/iter with E11's learning changes
(52 with `--no-learn`). Not yet investigated.

## E13. Shape versions on cold edges; inlined methods without guards

Both changes come from the architect's breakdowns of field and method at
bd4824a.

**Shape versions, second cut (7f3622d).** E12 lost facts in two places:
- **Cold edges got no shape version.** Refine's non-int arms are cold,
  and coldness sticks until the next header, so in double-heavy loops
  the facts died after the first number.
- **The cap of 2 away from headers.** An op with two refined operands
  has up to four states at its pc.

Now shapes are carried on cold edges too, with a cap of 4
(`--shape-cap=N`).

**Inlined methods (0c70f85).**
- **`this` with its facts.** An inlined body's `this` is the caller's
  receiver value, with its shape fact, in the body's entry version until
  a call. After a call it is read from the frame, which collections
  update.
- **The callee known by the epoch.** A specialized prototype hit whose
  slot holds a function at compile time records that function's `W_FN`
  on the loaded value. A call inlined to that code then skips the callee
  guard (tag, FUNCTION byte, `W_FN`) and has no generic path.
- **New object-model invariant.** The prototype epoch also moves when
  `setProp` replaces a function in a prototype's existing slot. Every
  write to a prototype goes by `setProp`: put caches are never filled for
  prototype shapes. Data writes to prototypes do not move the epoch.
- **Tests.** test/inlinethis.js covers `this` across calls and
  collections. test/protoreplace.js covers methods replaced by
  assignment, by computed key, inside the running loop, shadowed by an
  own property, and made a non-function.

**Results** (`vbench --ir`, Mi):

| kernels | E12 | cold edges, cap 4 | + method fold | code |
|---|---|---|---|---|
| objects, dev | 369.2 | 363.0 | **351.9** (−4.7% total) | 1.49 → 1.46 MB |
| objects, held out | 393.4 | 386.6 | **363.4** (−7.6% total) | 1.48 → 1.42 MB |
| numeric, dev | 219.4 | 219.4 | 219.4 | |
| numeric, held out | 265.1 | 265.1 | 265.1 | |

Micro Ir/iter (node 24):

| micro | before | after | node |
|---|---|---|---|
| field | 71 | **48** | 23 |
| method | 55 | 42 (`this`) → **30** (callee known) | 15 |

The suite geomean ratio is 2.30 → **2.10**. The worst is now farr at
3.35, then alloc 3.30 and str 2.91.

**Not done from the architect's design.** Keeping the caller's facts
across an inlined body that made no call needs path sensitivity: nearly
every inlined body has a cold slow path that calls a helper and merges
back before the return. A flag per body would almost always be set.

## E14. Array facts across versions (rejected); function locals known by their code

**Array facts in shape versions** (6f2971b). A slot known to hold an array
carried that fact into the next version, so `a.length` and `a[i]` behind
a version boundary skipped the array test.

- farr goes from 54 to 27 Ir/iter.
- The kernels got worse: objects dev 351.9 → 359.3 (+2.1%), objects held
  out 363.4 → 368.4 (+1.4%), numeric dev 219.4 → 224.5 (+2.3%), and code
  about +10%. The extra versions cost more than the tests they removed.
- Kept behind `--array-vers=1` (headers only) and `=2` (everywhere). The
  default is 0 (e5f4a6e).

**Function facts made path-sensitive** (e5f4a6e). `fnFacts`, the W_FN
word known for a value, is now saved and restored with the other
per-path state and cleared at a version's entry. Shape versions carry it
like the shapes. `reload()` passes it on to the reloaded value. A local
holding a closure is then known at each call through it, and the call
is direct or inlined without a callee test.

- closure: 42 → **32** Ir/iter.
- test/arrfacts.js and test/closurefacts.js cover both.

**Results** (`vbench --ir`, Mi, e5f4a6e):

| kernels | E13 | E14 |
|---|---|---|
| objects, dev | 351.9 | 351.8 |
| objects, held out | 363.4 | 360.5 |
| numeric, dev | 219.4 | 219.5 |
| numeric, held out | 265.1 | 265.2 |

The suite geomean ratio is 2.10 → **2.05**. The worst is farr at 3.35,
then alloc 3.30 and arr 2.74.

**Measured hole left for next stage (the architect's).** arr stays at 63:
a fact learned through a stack copy of a local is lost when a version
boundary falls between `get_loc` and the access. Each slot gets its own
phi at a version's entry, so the copy and the local stop being the same
value.

**Bug fixed** (found by the architect, test/rv_fold1.js). `length` read
on an object whose prototype is an array returned undefined, and
`"length" in` such an object gave false. `Obj.getProp`, the get IC's
prototype walk and `in` now read an array's length anywhere on the
chain. The IC is not filled for it.

## E15. Stack copies aliased to locals (rejected); loops' array locals proved on entry (now the default)

The hole E14 left: arr at 63, farr at 54, because array facts are not
carried across versions. Carrying them everywhere doubled every loop
body over an array, and the kernels lost 1.3% to 2.5%.

**Alias in the version key** (967c83c, `--alias-vers`).
- What it does: a stack slot holding the same value as a local keeps the
  local's phi at a version's entry. The alias is part of the shape
  versions' exact key.
- Micro, Ir/iter: arr 63 → 59, str 102.8 → 99.8.
- Kernels, Mi: objects dev 351.9 → 349.3, objects held out 361.1 →
  **366.7**, numeric dev flat.
- Code: +4.3% on objects dev, +7.1% on objects held out.
- Why it costs code: every state with such a copy leaves the widening
  policy for exact versions. The architect measured the same, and found
  arr at 51.5 with array facts everywhere: the cap of 4 shape versions
  ran out, and iterations alternated between one with guards (68 Ir)
  and one without (35 Ir).
- Left off.

**Proved on entry** (5634239, `--array-vers=3`; the architect's proposal).
- Scan: in each loop, a local counts as an array if an element op names
  it, or if the loop reads its length and accesses elements somewhere.
  Without the second condition, a string's `s.length` loop failed the
  test, and str's code went 43 → 80 KB.
- Test: an edge into the loop's header tests each such local once. On
  success, the header's version and the body's versions carry the
  array fact, for those locals and inside that loop only.
- Failure: a lazy exit (`learned` 3, its own memo key) compiles the
  plain loop, and marks the header so it is not tested again
  (`Fn.noProof`). The function is not made dirty. A generic exit, which
  recompiles, cost code. An exit that kept the test in its own region
  re-entered itself until the stack overflowed (str, a segfault).
- The plain body is compiled only for a loop whose test failed.

Micro, Ir/iter:

| micro | E14 | proof | proof + alias | node |
|---|---|---|---|---|
| arr | 63 | 47 | **27** | 23 |
| farr | 54 | **29** | 29 | 16.1 |
| str | 102.8 | 102.8 | 99.8 (code 43 → 48 KB) | 35.3 |

- Suite geomean ratio: 2.05 → **1.88**.
- Suite code: 263 → 251 KB.

Kernels (`vbench --ir`, Mi, code):

| kernels | E14 | proof | proof + alias |
|---|---|---|---|
| objects, dev | 352.0, 1.48 MB | **347.4** (−1.3%), +3.0% | 343.3 (−2.5%), +6.6% |
| objects, held out | 360.9, 1.45 MB | **354.8** (−1.7%), +1.0% | 360.2, +7.4% |
| numeric, dev | 219.5 | 219.6, same code | 219.8 |
| numeric, held out | 265.2 | 265.3, same code | 265.8 |

- The default is the proof without the alias. Code stays within the 3%
  gate, and the held-out set gains the most.
- arr's remaining 20 Ir are the store through a stack copy. The alias
  would remove them but costs code everywhere. The architect's static
  copy relation, which needs no versions, is the next candidate.

**Bug found by the new test** (test/arrproof.js): an array literal's
elements after a hole (`[1, , 3]`) are emitted as `define_field "2"`, and
jit2 stored them as named properties: the length was 1. The put IC now
stores an index name on an array as its element.

## E16. Stack copies aliased for loops' array locals only (now the default); ToNumber

**`--arr-alias`** (6b27070; the default from this entry on).
- What it does: the E15 alias, limited to stack copies of locals that a
  loop proved are arrays, inside that loop. Only array loops get extra
  versions, and those loops are the ones the alias helps.
- Micro: arr 47 → **27** (node 23). Suite geomean 1.88 → **1.79**. Suite
  code 251 → 250 KB.

| kernels | E15 | E16 | code |
|---|---|---|---|
| objects, dev | 347.4 | **346.5** | +0.3% |
| objects, held out | 354.8 | **354.2** | −0.05% |
| numeric, dev | 219.6 | 219.6 | same |
| numeric, held out | 265.3 | 265.3 | same |

The worst micros are now alloc at 3.30× and str at 2.91×.

**Review of E15 (the architect).**
- Sound in every lane tried. test/rv_proof2.js covers: mixed callers,
  a header at pc 0, a callee changing the array, a reassigned local,
  recursion, exceptions out of the loop.
- A failed proof costs code, about 2x for a string loop that writes
  another local's elements, but no Ir.
- Found the scan's other hole: an array indexed through `get_loc` +
  `get_array_el`, in a loop that doesn't read its length, is not found.
  Proposed fix: compiled element accesses record their local on the
  function.
- `--entry-generic` segfaulted. Removed.

**ToNumber and ToPrimitive** (92f9454; found by the architect,
test/rv_tonumber.js, test/toprim.js).
- The bug: `Rt.toNumber` parsed a prefix (`"5a" * 1` was 5,
  `"0b11" * 1` was 0), and gave NaN for every object.
- StringToNumber now follows 7.1.4.1.1 exactly. Objects go through
  OrdinaryToPrimitive, in ToNumber, ToString, the binary operators,
  comparisons and `==`.
- An exception thrown by valueOf/toString is passed on. Compiled code
  checks `jit2_to_number_w`'s HOLE. The builtins check `Rt.threw`.
- No micro or test moved in Ir.

## E17. Inline allocation (now the default); a fact on the new object and a stack scan for array locals (rejected)

**Inline bump allocation** (b010c98).
- What it does: at a constructor site whose cache holds an instance
  shape, compiled code allocates the object from hxmc's nursery, as
  hxmc's own inline allocation does (`MemLower.alloc`). It bumps
  `rt_young_ptr` against `rt_young_limit` (the zeroed limit), then
  stores the header word and the shape word. The header words come from
  objects made at startup.
- Slow path: `jit2_new_this_ic`. References are homed before the branch
  and read back after the join.
- The first version reloaded inside the slow arm only, and recursed
  without end.
- Making header samples while compiling is unsafe: a collection would
  move objects whose addresses the code being made embeds.
- Micro: alloc 267.5 → **196.7** Ir/iter.

| kernels | E16 | E17 | code |
|---|---|---|---|
| objects, dev | 346.6 | **334.6** (−3.5%) | +0.15% |
| objects, held out | 354.7 | **344.5** (−2.9%) | +0.1% |
| numeric, dev | 219.5 | 219.5 | same |
| numeric, held out | 265.1 | 265.1 | same |

**Ir overstates allocation (the architect).**
- 68 of alloc's 197 Ir are `hxmc_zero` zeroing 32 KB nursery chunks
  ahead (`Gc.tlabRefill`). Its `rep stos` is one Ir per byte under
  valgrind.
- By wall time alloc is about 1.6x node, not 2.4x. The same applies to
  every allocating kernel: `hxmc_zero` was 5.8% of object-kernel Ir.
- The metric is kept as it is, for comparability with earlier entries.
  Read allocation-heavy numbers with this in mind.

**The new object known by its shape** (187c74c, `--new-facts`). A cache
miss takes a generic exit before the op, so both remaining arms produce
the cached instance shape.
- alloc 196.7 → 193.7.
- Objects dev flat (335.0 vs 334.8), code +0.4%.
- Off. The inlined constructor's `this` guard is not the 10 Ir
  predicted; that has not been looked into.

**Array locals found through the stack** (084ea39, `--stack-scan`).
- What it does: `Op.STACK`, the bytecode's net stack effects, follows
  which slot `get_loc L` pushed, up to an element op's array operand.
  It resets at jump targets.
- An earlier attempt recorded the local when an element access
  compiled. It never matched: refining the index, or the overflow
  split of `i - 1`, gives the copy its own phi first.
- Micro: arr bounded by `m` instead of `a.length` 48 → 27, read 48 → 37,
  suite geomean 1.79 → 1.70.

| kernels | without | with | code |
|---|---|---|---|
| objects, dev | 334.8 | 342.5 (+2.3%) | +4.4% |
| numeric, dev | 219.5 | 227.6 (+3.7%) | +20% |
| numeric, held out | 265.1 | 271.2 (+2.3%) | +12% |

- Off. Proving more loops' locals compiles more of the arrays' bodies
  twice: the plain loop's region when a guess fails, and versions with
  array facts where the kernels did not gain from them. The numeric
  kernels pay most.

**Hazard fixed (the architect).** `getField` dereferenced a cached holder
address after compile-time allocations. A collection in between would
have read stale memory and recorded a wrong function fact. It now
re-reads the address from the cache cell.

## E18. Compilation scalability: where lazy code comes from

**Question.** On whole programs, lazy=2 (the default since E7) makes far
more code than `--eager`: raytrace 12.9 MB and 9.4 s of compilation
against 0.28 MB and 0.14 s. Is that fundamental to lazy compilation, or
an implementation problem? What do budgets, inlining and reclamation
change?

**Setup.**
- `node bench/js.mjs default eager no-inline region-no-inline` runs the
  `apps/js/bench` programs as scripts (8 of 14 run; the rest stop at
  for-of, spread, regexp, typed arrays, JSON or Map).
- `JIT2_COMPILE_LOG=path` writes one line per compile: function, unit
  (`fn` or `region` and its key), compiler steps, inlined steps, versions,
  phis, MIR size, bytes and ms. At exit it adds the distinct (op, kinds)
  pairs compiled.
- Programs extracted to scripts are kept by `KEEP=1`.

**The whole-program suite** (steady is the median per run after warm-up;
x node is steady against node 24's).

| geomean of 8 | first ms | steady ms | x node | code KB | compile ms | RSS MB |
|---|---|---|---|---|---|---|
| default (lazy=2) | 237.8 | 13.02 | 2.93 | 1244 | 649 | 90.9 |
| eager | **71.9** | **7.41** | **1.67** | **215** | **131** | **38.9** |
| no-inline | 118.0 | 13.47 | 3.03 | 727 | 321 | 55.3 |
| region-no-inline | 162.8 | 13.38 | 3.01 | 996 | 505 | 79.7 |

| workload | default x node, code, compile | eager x node, code, compile |
|---|---|---|
| raytrace | 0.94, 12.9 MB, 9.5 s | 0.88, 280 KB, 144 ms |
| nbody | 17.5, 8.4 MB, 5.1 s | 1.76, 1.0 MB, 969 ms |
| deltablue | 17.0, 3.1 MB, 2.4 s | 1.35, 260 KB, 186 ms |
| richards | **1.40**, 1.9 MB, 925 ms | 1.79, 272 KB, 163 ms |
| splay | 0.92, 963 KB, 346 ms | 0.83, 164 KB, 76 ms |
| poly-ic | **3.29**, 402 KB, 223 ms | 4.05, 122 KB, 75 ms |
| array-sort | **1.83**, 171 KB, 65 ms | 2.03, 105 KB, 57 ms |
| array-hof | 2.53, 137 KB, 58 ms | 2.34, 108 KB, 61 ms |

**Finding 1: on whole programs, lazy=2 loses on every measure.**
- Eager is 1.76× faster in steady state (geomean), with 5.8× less code,
  5× less compilation, 2.3× less memory, and a first run 3.3× faster.
- Lazy wins the steady state only on richards, poly-ic and array-sort.
- E7's decision rested on the generated kernels. These are functions of
  a few lines, where a region repeats little. The cost measured here
  scales with function size × exits, which the kernels never had.

**Finding 2: where the code goes** (raytrace, by unit).

| unit | compiles | bytes | ms |
|---|---|---|---|
| whole function | 16 | 4.44 MB, of which 3.90 MB replaced by a later compile of the same function | 3,340 |
| region | 48 | 8.48 MB | 5,874 |
| learning region | 6 | 26 KB | 12 |

- One function, `intersect` (221 bytes of bytecode), accounts for 29
  compiles and 12.6 MB.
- Each of those compiles walks about 4,270 compiler steps, of which
  3,600 are inlined steps. It emits about 950 KB in 0.7–0.85 s.
- Compiler steps per distinct (op, kinds) pair:

  | workload | lazy | eager |
  |---|---|---|
  | raytrace | 33× | about 1.3× |
  | nbody | 9.9× | about 1.3× |
  | deltablue | 14× | about 1.3× |
  | richards | 8.7× | about 1.3× |

  The same code is compiled again and again.
- Replaced whole-function code that is never freed:

  | workload | replaced | of the whole-function code |
  |---|---|---|
  | nbody | 0.89 MB | 1.08 MB |
  | deltablue | 0.67 MB | 0.86 MB |
  | richards | 0.28 MB | 0.42 MB |

- In nbody, after a whole-function recompile, generic exits at
  consecutive pcs (387, 390, 396, 399, 405, 408, 451, 463, 467, …) each
  compile a region to the end of the function. Each is about 600 steps
  and 88 KB, and they are nearly identical.

**Finding 3: separate compiler instances are not the cause; recompiling
what exists is.**

| raytrace | code | compile |
|---|---|---|
| lazy=0: one compiler per function, recompiled with an entry at each exit | 33.3 MB | 24.6 s |
| lazy=1: regions only | 12.5 MB | 8.8 s |
| lazy=2 | 12.9 MB | 9.4 s |

- Any scheme in which an exit emits code that already exists costs
  exits × function size.
- Neither a region nor a recompile can jump into code compiled earlier.
  The only entries are a function's start and each region's start.

**Finding 4: inlining multiplies; it is not the cause everywhere.**

| config | raytrace | nbody | deltablue | richards |
|---|---|---|---|---|
| default | 12.9 MB | 8.40 MB | 3.13 MB | 1.86 MB |
| no-inline | 1.8 MB | 8.22 MB | 2.90 MB | 0.94 MB |
| region-no-inline | 7.85 MB | 8.37 MB | 2.98 MB | 1.20 MB |

- No inlining at all cuts raytrace by 7×.
- Inlining only in whole-function compiles (`--region-no-inline`) saves
  far less, because raytrace's regions are where the inlining happens.
  Speed stays within noise, except richards (32.3 against 22.1 ms).

**Finding 5: specialization chases per-call identities.**
- All four large programs declare their classes or constructors inside
  the benchmarked function. Each call therefore makes new constructors,
  prototypes, instance shapes and methods.
- Code specialized to the previous call's shapes and functions misses on
  the next call, which sends it back to exits and feedback recompiles
  until `recompileCap`.
- nbody's steady samples include those compiles: 180, 897, 197, 973 and
  168 ms. The median, 206 ms, is not code quality.
- With `Body` declared outside the benchmarked function (a local copy):

  | nbody, `Body` moved out | steady | x node | code | compile |
  |---|---|---|---|---|
  | default | 13.5 ms | 1.15 | 1.6 MB | 832 ms |
  | eager | 14.3 ms | 1.21 | 1.0 MB | 845 ms |

- Raytrace with `Vec` declared outside still makes 8.3 MB in 6.0 s. Its
  cost is duplication alone (Findings 2–4).
- deltablue settles after its compiles: samples 716, 331, 184, 364, 131,
  then 17 ms.

**Finding 6: bounds on the current scheme** (flags, off by default).

| raytrace | code | compile | steady |
|---|---|---|---|
| default | 12.9 MB | 8.9 s | 6.08 |
| `--inline-budget=4` | 6.6 MB | 4.1 s | 5.51 |
| `--region-loop` | 12.4 MB | 8.8 s | 4.36 |

- `--inline-budget=4` stops inlining in a compile after 4 × the bytecode
  size of inlined steps. On nbody it changes nothing (8.4 MB).
- `--region-loop` ends a region at the end of the innermost loop
  containing its pc. It gains nothing, because the region exits there
  rather than joining existing code. It crashes on nbody; not looked into.
- `--exact-cap=8` caps versions that have run. It hangs: the reached
  protocol needs the exact version, so a refused one exits forever.
- Each flag treats a symptom of a cost that is structural.

**Finding 7: code is never freed.** `JitMem` is a bump allocator.
Raytrace's peak RSS is 360 MB by default against 35 MB eager.

**Also found.** `goto` counts a pc's reached keys by scanning all of
`fn.reached`, which is O(reached) per jump.

**Fact propagation across inlining** (5efaa6d, 1da678c, recorded here
for completeness):
- Shape facts kept across inlined bodies without calls or transitions
  (`--no-keep-facts`): neutral on the kernels.
- Inlined returns joined per kind (`--no-split-joins`): objects −0.6% and
  −1.1%, numeric held out +1.6% with +15% code.
- Prototype epoch as a fact, with a loop-entry proof
  (`--no-epoch-facts`). Micro: method 24 → 16 Ir/iter. Kernels:

  | kernels | without | with | code |
  |---|---|---|---|
  | objects, dev | 327.2 | 331.5 (+1.3%) | +1.8% |
  | objects, held out | 339.4 | 349.4 (+2.9%) | −0.4% |
  | numeric, dev | 209.9 | 214.9 (+2.4%) | +7.5% |
  | numeric, held out | 268.1 | 272.5 (+1.6%) | +7.5% |

  Left on for now. The review in DESIGN.md replaces these separate fact
  kinds.

**Decision.** Stop extending the region scheme. DESIGN.md
("Compilation scalability: review") gives the target and its acceptance
criteria.

## E19. Stage 1: tiers (`--tiers`), layout guards, and what still fails

Branch `jit2`, commits 27967ae (tiers), 1cf2f2e and b09be24 (layout
guards, allocation by layout), dc638eb, d5ef220 and 37d92ba (fixes,
generic baseline). Measured on the four extracted programs (raytrace,
nbody, deltablue, richards from apps/js/bench), `bench/js.mjs`, the
generated kernels (`vbench --ir`, 1:8) and single kernels by callgrind.
Steady times are the minimum of 3 runs, noisy to about ±10% on this
machine. Kernel numbers are instructions, compilation included.

**What `--tiers` is.**
- Baseline: compiled at first call, never exits. Since 37d92ba it is
  *generic*: one version per pc, every value a word. Its refinements
  record their outcome in a per-(pc, slot) cell and take the generic
  path. Back edges record each live slot's kinds in a per-(header, slot)
  cell.
- Calls and back edges count. Past `500 + 2 × ops`, and once the
  feedback cells have stopped changing (at most 3 waits), the function is
  recompiled optimized: at its next call, or right away by OSR at the
  back edge.
- Optimized code: unrecorded refinement outcomes exit, and everything
  else is compiled. A frequent exit recompiles the function, at most 4
  times; the last compile has no exits.
- An exit is resumed by a continuation (a region from the exit to the
  function's end, cheap, no inlining), compiled once per exit and cached
  in the exit. An exit in the first half of the current code instead
  recompiles the function with an entry there.

**Layout guards** (1cf2f2e, default on). apps/js/bench declares its
classes inside the benchmarked function, so every run makes new
constructors and prototypes and new shapes. A shape now has a *layout*
id: (class, base, capacity, keys), and a prototype's layout is unique.
Specialized own reads, non-transition stores and inline allocation test
the layout instead of the exact shape. With tiers:
- raytrace 3.59 → 2.60 ms, then 2.02 with allocation by layout;
- nbody 18.9 → 14.2 ms; deltablue 19.6 → 14.2 ms; richards 27.3 → 18.5 ms.

The architect's review of 27967ae found the optimized tier *slower* than
its own baseline on richards, deltablue and splay. `--no-shapes`
recovered it: shape guards specialized to one call's classes missed in
every later call. With layout guards, shapes pay again: richards 18.5 vs
23.2 ms with `--no-shapes`, raytrace 2.4 vs 4.1.

The prototype epoch is still one global counter, and each class
declaration bumps it. Epoch facts are off under `--tiers`
(`--epoch-facts` restores them). Per-prototype validity is the proper
fix and is not done.

**Fixes found on the way.**
- OSR resumed at the baseline's joined kinds, so the loop ran in its
  widened version. It now enters at the kinds of the live values: kernel
  k2 295 → 247 ms (lazy 241), k4 39 → 33 ms. Since 37d92ba it uses the
  back-edge cells (what every iteration saw, not one sample). An int
  entered as a number gets its frame word rewritten.
- `noProof` was set after the tiers exit returned: an arrproof segfault,
  and an `:l3` exit taken forever.
- A stale target's generation check redirected with argc −1 and resumed
  the newest code at a different exit's state (infinite recursion on
  fib). The check now runs only on the normal entry.
- The OSR resume path leaked the epoch fact into the normal entry
  (protoreplace, rv_fold1, poly and shapes failed).
- **GC**: `jit2_hot` is called from a back edge without spilling
  references, but it iterated a Map, which allocates. A minor collection
  moved objects that were held in registers, and the OSR'd code read
  stale pointers: wrong results and segfaults under `RT_MINOR_KB=1`.
  `test.mjs` now has a `gctiers0` lane.
- **The `--region-loop` crash** (E18): a bounded region's exit *calls*
  the next unit through `CCall.c2`, so a loop that crosses a region bound
  nests native frames until the stack overflows (349,529 memoized exits
  before the segfault on nbody). Bounded continuations need a tail
  transfer or a trampoline, or none at all (below).

**Failed or rejected experiments (flags kept, default off).**
- Lowering `--ver-cap` under tiers gives *more* code: past the cap,
  widened versions are added to the existing ones. `--tier-cap` 2 or 3
  makes the last, exit-free compile bigger (nbody 2.7 MB at 2).
- `--opt-join`: optimized code joins at every pc but loop headers. About
  1% less code. Most versions come from refine arms' exact versions, not
  from that path.
- `--num-merge`: where a site saw ints and numbers, the int converted
  to a number in one arm. raytrace 974 → 1318 KB with more exits.
- REF folded into WORD in version keys (default on): −4 to −9% code.
- A generic baseline whose refinements split locally (exact versions at
  the refined pc, the next pc joining): worse on every kernel (o1 203 →
  390 Mi).

**The generic baseline** (37d92ba). Baseline only, against eager:

| program | code | compile ms | steady ms |
|---|---|---|---|
| raytrace | 88 vs 280 KB | 51 vs 151 | 6.1 vs 4.5 |
| nbody | 126 vs 1022 KB | 77 vs 949 | 27.2 vs 18.2 |
| deltablue | 121 vs 259 KB | 66 vs 177 | 18.9 vs 15.4 |
| richards | 137 vs 272 KB | 54 vs 159 | 26.5 vs 28.2 |

The capped-versions baseline it replaces was as big as eager
(richards 255 vs 272 KB), so "code ≤ 1.5× eager" could not be met with
it. Generated object kernels: tiers 636 → 445 Mi (lazy 333).

**`bench/js.mjs`, geomean of the 8 programs that run** (37d92ba):

| config | steady ms | code KB | compile ms | RSS MB |
|---|---|---|---|---|
| default (lazy=2) | 13.10 | 1034 | 603 | 90.0 |
| eager | 8.01 | 216 | 140 | 38.2 |
| tiers | 6.10 | 366 | 211 | 48.4 |
| tiers, capped baseline | 6.34 | 474 | 290 | 55.9 |

At 27967ae, tiers had 2.70× eager's code, 2.59× its compile and 1.73×
its RSS, with steady 8.26 ms.

**Stage 1 acceptance, now.**
- Compile ≤ 2× eager: **met** (1.50×).
- Code ≤ 1.5× eager: not met (1.69×). deltablue is 3.5×: deopt
  continuations of the large run-once `benchDeltaBlue` are 317 KB.
- RSS ≤ 1.2× eager: not met (1.27×).
- Steady state no worse than the better of eager and lazy=2 (±5%): not
  met on array-hof (+17%), splay (+17%), array-sort (+14%) and raytrace
  (+8% against lazy=2's 2.38 ms, which costs 15 MB of code). Met on
  nbody, deltablue, richards and poly-ic.
- Kernels within 3% of lazy=2: not met. numeric 308 vs 216 Mi; objects
  445 vs 333.

**Where the kernels lose.** The tier-up threshold is not it: o3 is 282
Mi with tiers and 275 with immediate tier-up (lazy 174). The optimized
loop itself is about 19% slower per iteration than lazy's region, and the
two compiles cost about 60 Mi.
- One cause: the generic baseline does arithmetic in doubles
  (`toNumberChecked`) and boxes the result as a double word. So the
  back-edge cells record NUM for int counters, and OSR enters with them
  as numbers.
- Boxing integral numbers as ints in the generic baseline
  (`--canon-num`, off) fixes o3 (282 → 241 Mi) and k2 (572 → 559). But it
  loses on k4 (90 → 115) and o1 (205 → 237). There a variable is int for
  the baseline's iterations and a double afterwards, and the profile now
  says so.
  - Kernel sets: objects 448 → 421 Mi, numeric 308 → 314.
  - Programs: raytrace 851 → 1310 KB, from more int/number versions.
  - Off.
- Lazy versions adapt to the phase change; a one-shot profile does not.

**Deopt resumes in the baseline** (`--no-base-resume` off).
- The generic baseline has a resume entry at each loop header
  (argc −2 − i): loads of the frame's words, then a jump into the
  header's version. The entries are built after the code, from the
  versions there.
- An exit at a header resumes the baseline there. An exit elsewhere runs
  a *bridge*: a cheap continuation that ends at the next loop header,
  where it resumes the baseline (exit kind 5). The bridge is compiled once
  per exit and cached in it.
- An exit that records new feedback (a new outcome bit, or an exit with
  no cell) marks the function for recompilation. The baseline's back
  edges then OSR into the new code while the cap allows.

Two first attempts failed:
- Entries for arbitrary exit pcs, made by recompiling the baseline with
  them. That makes a second whole baseline (nbody 185 KB against
  102 KB), about what the continuations cost. It also showed that
  baselines inlined once their callees existed; they no longer do.
- Re-entering optimized code by OSR without a pending recompile: the
  same stale code deopted again and again (32,830 exits on raytrace) until
  the cap left the function in the baseline.

Against continuations, on the same binary: code raytrace 814 → 808 KB,
nbody 1072 → 1047, deltablue 904 → 802, richards 482 → 462. Exits
45 → 9 on raytrace. deltablue steady 13.7 → 9.1 ms (node 14.9).

**The recompile cap with baseline resume.**
- `--tier-cap=3`: raytrace 808 → 795 KB, deltablue 802 → 755; others the
  same.
- `--tier-cap=2` makes the last, exit-free compile big (nbody 2.3 MB).
- `--final-exits` (off) keeps exits in the last compile, resuming the
  baseline past the cap. Exit storms follow: raytrace 978k exits; at cap
  2, deltablue 23.6 ms against 10.6.
- The exit-free last compile stays.

**`bench/js.mjs` at e0305b5**, geomean of 8: tiers steady 5.97 ms (eager
7.51, lazy=2 11.94), code 336 KB (1.56× eager), compile 176 ms (1.40×),
RSS 47.3 MB (1.23×). Steady state per workload within 5% of the better
of eager and lazy=2, except array-hof (+10% vs eager) and array-sort
(+10% vs lazy=2), both near this machine's noise.

**Next** (agreed with the architect's independent review; DESIGN.md has
the plan):
1. The optimized tier's own size: versions from refine arms' exact
   versions, multiplied by inlined bodies (raytrace's `intersect` 180–
   225 KB per compile, 4 compiles). The architect's proposal: one version
   per pc away from loop headers, kinds from the recorded outcomes.
2. Generic ops out of line in the baseline (an int fast path inline, the
   rest a call), to shrink the baseline further.
3. Sticky per-site feedback for shape misses, then per-prototype epoch
   validity.

### Frame homes, finally resumes, an int fast path (2aab440, 519c163, next)

**Frame-homed generic baseline** (`--no-frame-home` off). The generic
baseline's versions keep words in the frame, not in phis: a jump stores
what is not homed yet, and a version loads it back. deltablue's baseline
121 → 108 KB, raytrace's 88 → 80 KB. Allocator rounds fall 81 → 73 and
55 → 42. `--stats` now splits compile time into build, lowering,
selection and allocation: the linear-scan allocator is 55–75% of it.

**Finally resumes** (found by the architect's re-review). A loop header
inside a finally block has one version per return address. The resume
dispatch took the header's first version, so a resumed finally could
return into another path's continuation (`test/tierfinally.js`). Resume
entries are now one per version, matched on liveness and on the try-mark
and return-address kinds.

**The architect's re-review of e0305b5** (independent, from the code and
numbers):
- o3's gap is the generic baseline boxing int counters as doubles
  (`inc` goes through `toNumberChecked`). Fix it with an int fast path in
  the baseline, not by canonicalizing (`--canon-num` lost elsewhere).
- "One version per pc" does not hold as a join in practice. The levers
  are: outcome *counts* instead of sticky OR bits, with cold arms exiting
  (66 of `intersect`'s 180 versions are cold arms); header versions keyed
  only on slots the loop reads, with at most one numeric split per
  header; and number merging only where the result feeds more arithmetic.
- The kernel criterion ("within 3% of lazy=2" in Ir) charges tiers for
  two compiles on kernels that run a few ms. Judge kernels on per-
  iteration steady state, and compile time against a budget.

**An int fast path in the generic baseline** (`--fast-int`, off). Where
the generic baseline refines a word, it now tests for an int. An int
runs the op's int code, anything else the generic code, and both jump to
the next pc's version, where the frame homes join them. Measured against
the same binary without it:

| | fast-int | without |
|---|---|---|
| numeric kernels (Mi, geomean) | 286.7 | 288.0 |
| objects kernels (Mi) | 388.3 | 413.3 |
| worst/best, numeric | 1.46 | 1.27 |
| `bench/js.mjs` steady (ms, geomean of 8) | 6.06 | 6.28 |
| code KB | 385 (1.78× eager) | 315 (1.46×) |
| compile ms | 215 | 159 (eager 130) |
| RSS MB | 53.6 | 47.0 (eager 38.5) |

- Wins: richards steady 24.5 → 19.3 ms, deltablue 12.4 → 9.3 ms, and
  their code shrinks (deltablue 749 → 698 KB, richards 438 → 358 KB).
  Their optimized compiles see ints and need fewer deopt recompiles.
- Losses: raytrace code 790 → 1279 KB and nbody 1000 → 1155 KB. Ints at
  the back edges multiply the optimized tier's int × number versions.
  raytrace's `intersect` is compiled 4 times (177–266 KB each), driven by
  new-outcome recompiles. `--num-merge` on top does not fix it
  (1166 KB).
- Off. The code criterion is the one stage 1 was failing, and fast-int
  moves it the wrong way. The objects win should come back once the
  optimized tier stops multiplying versions (outcome counts, header
  relevance, below).

**Stage 1 acceptance with this binary** (`bench/js.mjs`, geomean of 8):
code 1.46× eager (met), compile 1.22× (met), RSS 1.22× (just over 1.2).
Steady state 6.28 ms against eager 7.76.

**Next, in the architect's order:**
1. Outcome counts, not sticky OR bits. An arm is compiled only above a
   frequency threshold and exits to the baseline below it.
2. Header versions keyed on slots the loop reads, with at most one
   numeric split per header; widen at headers instead of deopting.
3. Then fast-int again, judged on the same table.

### Outcome counts (`--outcome-counts`, off: negative)

The architect's first lever. Outcome cells keep their sticky bits and add
three saturating 15-bit counts. The baseline counts each outcome. An
optimized compile takes only arms whose count is at least
1/`--cold-ratio` of the cell's total; the rest exit.
- A cold arm's exit is not new feedback: it does not mark the function
  dirty or recompile at the exit. A bridge takes it to the next header and
  the baseline goes on. The baseline's back edges may then re-enter the
  same generation's code, but never compile a new OSR entry for it.
- Past `deoptLimit` such exits, the function is compiled again with every
  recorded arm (`allWarm`).
- `hotFn`'s feedback-stability signature leaves the counts out.

Programs, `--tiers` alone vs with counts (ratio 64 / 8 / 1000):

| | code KB | steady ms |
|---|---|---|
| raytrace | 790 → 857 / 857 / 857 | 2.55 → 2.59 / 2.69 / 2.77 |
| nbody | 1000 → 1824 / 1824 / 1030 | noisy, 12–19 either way |
| deltablue | 749 → 763 / 866 / 763 | noisy, 9–13 either way |
| richards | 437 → 499 / 499 / 471 | ~19 either way |

- The arms that profile as rare do run, typically once per outer
  iteration. Each exit costs a bridge and a baseline stretch, and past the
  limit a recompile, which uses up the cap sooner. nbody reaches its
  exit-free last compile (1.2 MB).
- Cold arms made into exits do not shrink the first optimized compile.
  nbody's grew 401 → 433 KB: an exit's frame stores cost about what the
  arm's own version did. raytrace's `intersect` compiles are unchanged:
  its arms' counts are not small.
- The counting itself grows the baseline: nbody's `benchNbody` baseline
  64 → 89 KB.
- Before the bridge rule, a cold exit outside a loop header recompiled
  the whole function at the exit, and re-entry compiled new OSR entries:
  nbody 3 MB.

**Where the optimized versions are**, from nbody's `benchNbody` (869
versions, 401 KB, about 460 bytes each). Most versions at a pc differ
only in operand-stack slots, from a binary op's refine arms: up to 9
operand-kind pairs (II, IN, NI, NN, RI, ...) at one op, each continuing
to the end of its block. The locals split about 3 ways per header (a
slot IDX, number or word). Only values that have been both int and
double multiply them; in nbody these come from int-initialized fields
and counters.

### Held-out programs, dictionaries, and three sources of versions no cap reached

**The held-out programs** (`bench/programs.mjs`, 9 programs written apart
from the engine) at 577c3f8 exposed what the four tuned programs hid:
- text_stats ran out of memory (13.6 GB) in every mode. Each property
  added to an object made a new shape copying all earlier keys (keys
  array, index map, layout key): memory quadratic in the keys. Objects
  used as maps now become *dictionary shapes* past 32 keys (f67c320): the
  object's own shape, keys added in place, inline-slot caches still
  valid, no absent-key or transition caches. 10,000 keys: 3.9 GB → 12 MB.
- linalg_fft ran out of code memory (one compile over the 4 MB chunk)
  under `--eager` and `--tiers`. `main`, a run-once function of 521 code
  words with about 550 inlined steps, reached 48–60 versions at one pc.
- raytracer: compile 12.0 s lazy, 2.9 s tiers, 0.86 s eager.
- Four programs stop at `for-in`, which jit2 rejects explicitly.

**The architect's review of 577c3f8** measured where versions come
from. Operand-pair splits dominate only nbody. Elsewhere it is locals,
from three sources:
1. *Int overflow arms compiled, not exited.* A counter's overflow arm,
   which never runs, makes the counter a number, and the number version
   is copied through the whole loop. In `intersect` it doubled every pc's
   versions. Now (`--no-ovf-exit` off) the arm exits in optimized code
   that is not inlined and not the last compile. Its exit has no cell, so
   when it does run the function is compiled again.
2. *Falling into a loop header peeled the first iteration.* `step()`
   never checked for headers, so the entry version ran on into the loop
   at the entry's kinds (`bestT = 1e9` an int). Now (`--no-hdr-join`
   off) falling into a header in optimized code jumps to its version.
3. *Header slots whose back edges saw ints and numbers.* Versioned as
   numbers (`--no-hdr-num` off). Counters stay ints: the baseline records
   only ints for them.
- Widened versions were unbounded: each miss joins with the *closest*
  version, so different misses fill the product lattice. `vcap` counts
  only specializations. `--opt-join` (join with every version at the pc,
  off headers) is now the default: linalg_fft's maxv 60 → 18.
- A per-compile step budget (`--step-budget=6`: 6 steps per code word
  + 256, inlined steps included): past it no inlining, and new versions
  are generic. It changes none of the four programs and bounds outliers.

| | code KB before → after | compile ms |
|---|---|---|
| raytrace | 790 → 717 | 404 → 324 |
| nbody | 1000 → 789 | 754 → 646 |
| deltablue | 749 → 435 | 616 → 244 |
| richards | 437 → 426 | 153 → 120 |

Steady state is unchanged within noise, nbody about 16 → 13 ms.
linalg_fft completes: 4.35 MB, 2.9 s compile; with the budget off it is
6.4 MB and 5.5 s. Its `main` still compiles 4 times, the last exit-free
compile at 1.8 MB. The budget bounds steps, but most of that code is
made before the budget is reached.

**RSS is not code** (the architect, `RT_STATS=1`). Code is about 0.3 MB
of raytrace's 47–78 MB. The rest is garbage promoted from compiles: old
space 55 MB, no major collection, 1–4 MB live after one. The compiler
allocates 235 MB against eager's 123 MB. The RSS criterion measures
compile allocation and the GC's timing.

### Profitability: compile time against time run (`--compile-share`, now 0.25)

With for-in, dictionaries and the version fixes, 8 of the 9 held-out
programs run (json_roundtrip needs JSON). Run from start to exit, the
optimized tier lost to the baseline alone. Wall time, minimum of 5:

| | tiers (tpo 2) | tpo 100 | baseline only | share 0.25 | share 0.1 | node |
|---|---|---|---|---|---|---|
| raytracer | 2.13 | 0.36 | 0.27 | 0.26 | 0.24 | 0.07 |
| expr_parser | 0.59 | 0.21 | 0.16 | 0.16 | 0.16 | 0.16 |
| linalg_fft | 2.82 | 0.49 | 0.23 | 0.26 | 0.24 | 0.06 |
| pathfind | 1.43 | 2.09 | 0.77 | 0.74 | 0.74 | 0.11 |
| automata | 0.44 | 0.41 | 0.87 | 0.45 | 0.40 | 0.15 |
| text_stats | 0.55 | 0.53 | 0.57 | 0.57 | 0.58 | 0.37 |
| query_engine | 0.69 | 0.32 | 0.20 | 0.35 | 0.21 | 0.07 |
| bytecode_vm | 5.55 | 6.55 | 8.35 | 4.67 | 4.41 | 0.80 |
| raytrace (tuned) | 0.36 | 0.29 | 0.19 | 0.13 | 0.19 | |
| nbody (tuned) | 0.64 | 0.30 | 0.25 | 0.25 | 0.30 | |
| deltablue (tuned) | 0.30 | 0.35 | 0.21 | 0.23 | 0.23 | |
| richards (tuned) | 0.29 | 0.25 | 0.27 | 0.25 | 0.27 | |

- An optimized compile costs about 250 bytes of code and most of a
  millisecond per 1–2 bytecode ops; register allocation is 74% of it.
  raytracer's 462-word render function compiled 4 times, 330–620 KB
  each, 1.4 s in all. The baseline compiles the whole program in 43 ms.
- The tier-up threshold (500 + 2 counts per op) is orders of magnitude
  below a compile's cost. Raising it per op (tpo 100) helps most
  programs, but not pathfind: its `search` is hot and its compile
  (1.3 MB, 1.2 s) still does not pay back in a 0.1 s program.
- Hardware instruction counters are not available here, and callgrind
  takes hours on these programs, so these are wall times.

The gate: an optimized compile (tier-up, OSR, a recompile for new
feedback, at an exit or past the deopt limit) happens only while all
compilation so far is at most `--compile-share` of the time run, plus
`--compile-grace` (20 ms). A program is expected to run about as long
again as it has, which bounds what a compile can save. A long run
affords more; a hot loop in a long program still tiers up, later.
- share 0.25: all programs near the better of baseline and optimized.
  bytecode_vm 5.55 → 4.67 s: its recompiles wait until they are
  affordable.
- `bench/js.mjs` (geomean of 8; eager / ungated / share 0.25): wall 318 /
  236 / 196 ms, first run 72 / 102 / 45 ms, code 216 / 298 / 176 KB, RSS
  38.7 / 44.6 / 35.6 MB, compile 132 / 135 / 80 ms. Steady state 7.9 /
  5.6 / 8.7 ms: in these 200 ms runs the gate keeps much of the hot code
  in the baseline.
- Stage 1's steady-state criterion assumed long runs. With the gate,
  long-run steady state and whole-run time are separate measures, and
  the criteria should name both.
- test.mjs's tiers lanes that exist to exercise optimized code and
  deopts run with `--compile-share=0`; a `tiersgate` lane runs the
  default.

### The architect's re-review of the gate; JSON; the long-run table (8533ae0)

The architect agreed a global time share is the right first-order model.
At about 0.7 ms of compile per op, a 2× speedup repays a compile only
after about 10^4 iterations per op compiled, so few functions in 0.1–1 s
programs qualify on any per-function model. Its defects were elsewhere,
and two of them are now fixed:
- *The gate checked only the past.* One approved compile could overrun
  the budget many times over: bytecode_vm's 600 ms compiles,
  query_engine's 160 ms OSR into a run-once function. The gate now adds
  the predicted cost (optimized ms per code word so far, times the
  function's size).
- *An unaffordable recompile left stale code* that exited on every run
  (pathfind 685k exits). Such a function is now demoted to its
  baseline, whose gen becomes current again, and may tier up later.
- Min of 5 wall times vs 04cd611: query_engine 0.37 → 0.19 s, pathfind
  0.80 → 0.73, bytecode_vm 5.22 → 4.69, automata 0.45 → 0.55.
- Still open: bridges are not budgeted (pathfind's are 190–230 KB,
  130–156 ms each); compile units are whole functions, mostly run-once
  drivers around one loop; the allocator is 74% of compile time.

JSON (c6e389e) makes all 9 held-out programs run.

**Long run, with the gate open** (`--compile-share=0`), `bench/js.mjs`,
9 workloads, against the better of eager and lazy=2 (default):

| | default | eager | tiers, gate open | tiers |
|---|---|---|---|---|
| steady ms (geomean) | 12.44 | 7.85 | 6.16 | 10.07 |
| wall ms | 610 | 293 | 229 | 207 |
| first run ms | 198 | 64.6 | 84.2 | 27.6 |
| code KB | 828 | 198 | 238 (1.20×) | 136 |
| compile ms | 440 | 123 | 107 (0.87×) | 53 |
| RSS MB | 78.6 | 37.6 | 41.6 (1.11×) | 28.7 |

Per workload, the gate-open steady state is within 5% of the better of
eager and lazy=2 except:
- raytrace: 2.59 vs lazy=2's 2.33 ms (+11%), which costs lazy 15 MB of
  code and a 6.7 s first run.
- json-roundtrip: 11.7 vs eager's 10.9 ms (+7%), one run on a noisy
  host.

## E20. Register allocation of big compiles (hxmc patch 0002)

The architect's third item: regalloc is about 74% of compile time on the big
optimized compiles. Measured on bytecode_vm's interpreter loop (fn 12, one
opt compile: about 60,000 virtual registers, 16,449 blocks, 342,000
positions). A temporary trace in Regalloc printed per round:

| round | spilled | liveness ms | linear scan ms |
|---|---|---|---|
| 0 | 1170 | 15 | 76 |
| 1 | 194 | 20 | 83 |
| 2 | 26 | 12 | 66 |
| 3 | 0 | 13 | 66 |

Four rounds, each about 100 ms; the scan, not liveness, dominates. Profiled
with callgrind on bytecode_vm at SCALE 3 (`bin/raprof.sh`: instructions
inside `Regalloc.run`, with a `HXMC_SYMBOLS=1` build):

| build | Regalloc.run | overlaps | occupy | allocate (self) |
|---|---|---|---|---|
| before | 4.35G | 1.03G | 0.65G | 0.82G |
| `overlaps` gallops | 4.35G | 1.03G | 0.65G | 0.82G |
| PEND 8 / PEND 4 (merge batch) | 4.22G / 5.07G | | 1.17G / 2.31G | |
| per-register active interval lists | (compile 0.8 s -> 6.9 s) | | | |
| edge blocks after their source | 4.15G | 1.07G | 0.47G | 0.81G |
| + cold zone per block | 3.57G | 0.59G | 0.26G | 0.88G |
| + edges from cold blocks cold | 3.21G | 0.47G | | 0.92G |

What it found:

- The cost was not long range-by-range walks (galloping changed nothing)
  but the number of pending checks and the merges of each physical
  register's sorted range list: an insertion moved every range after it.
- Active lists (classic linear scan: intervals expire at their end) blew up.
  Nearly every value has a range in some slow path (a deoptimizing exit
  reads it), so no interval ended before the end of the layout.
- The slow paths were not last: about 900 critical-edge blocks (phi copies,
  BBV joins) were appended after them by `IselBase.edgeTarget`, so every
  phi input stayed live to the end of the function. Laying each edge block
  out after the block it leaves (LIR blocks end in explicit jumps; the
  emitters drop jumps to the next block) and marking edges from cold blocks
  cold makes the slow paths one trailing zone (47% of the positions here).
- Ranges in that zone are kept per block (small lists, exact tests),
  the others in the register's list as before. A merged range reaching into
  the zone from the last hot block is kept in both. The first version
  missed that and miscompiled 64 of 598 tests; code bytes on bytecode_vm
  had been identical, so equal code size is no proof of equal allocation.

Result: -26% allocator instructions, allocation unchanged (code bytes equal
to the edge-placement build on bytecode_vm, raytracer; pathfind 34 bytes
less, from the cold edges). 598/598 tests in all lanes. Not measured: wall
time (a concurrent research run made it noisy), and ARM64 (no machine; the
change is in target-independent code).

Left: rounds. Rounds 1-3 re-run everything for 194, 26 and 0 spills. Ideas,
not tried: keep each interval's register from the last round as its first
choice; allocate spill temporaries locally at their instruction when a
register is free there and skip the round. `allocate`'s own scan (0.92G)
is now the largest part.

Tried after: each interval's register from the last round as its first
choice (when still free). bytecode_vm SCALE 3, gate open: rounds 40 -> 39,
code 2,576,676 -> 2,807,313 bytes (+9%): it overrides the hints that make
copies disappear. Rejected.

## E21. CPU and memory audit (x86-64 measured/simulated, ARM64 static)

Full report: CPU-AUDIT.md (no hardware counters on this host: cachegrind,
callgrind, llvm-mca; ARM64 code produced by hxmc's a64 backend, never run).
The largest losses are in the object model and inline caches, not in
instruction selection:

- properties past the 6th inline slot never hit the IC (richards: 37% of
  steady-state instructions; Math.imul/round/pow always miss);
- fixed object capacity 6 (nbody: -73% instructions at capacity 8);
- megamorphic reads call the runtime to hash (deltablue -17.5% inlined);
- 64-bit immediates 8-14% of executed JIT instructions; guard successes
  compile to taken branches; a64 27.7% of instructions build constants.

Found a real bug: `define_class` reserved one IC entry (4 words) for
`jit2_get_ic`, which fills `ways` entries: a second shape at the site
overwrote the next site's cache. Fixed (test/icclass.js).

Caution from the same audit: on the compile-bound held-out programs, the
prototypes that add code to every generic read regressed (linalg_fft +27%,
raytracer +24%..+58% whole-run instructions). Such changes go only into
specialized reads and feedback-flagged sites.

## E23. Overflow inline caches; specialized accesses' misses by call

From the CPU audit (E21): a property past an object's 6 inline words never
hit an inline cache.

- A prototype's property in its overflow array: cached with that array as
  the holder. Safe: only adding a key replaces the array, and adding a key
  to a prototype bumps the epoch prototype hits test.
- An object's own one: holder OVF_OWN (1, no reference). Specialized reads
  and writes load through word 1 (`load(load(o, 8), off)`). The audit's
  version added a branchless select to every generic read (6 MIR ops; +14%
  code on linalg_fft). Here the entry's epoch is 0, never current, so
  generic reads take it down their prototype path's epoch test to the
  runtime: no generic code at all. Generic writes branch on it on their
  transition path (they would store the sentinel as a shape otherwise).

Steady ms (clog kernels, median of 3 runs' medians), before -> after:

| | budgeted | gate open |
|---|---|---|
| raytrace | 6.32 -> 6.43 | 2.54 -> 2.63 |
| nbody | 29.5 -> 21.6 | 14.3 -> 4.19 |
| deltablue | 27.3 -> 26.3 | 10.8 -> 10.1 |
| richards | 37.4 -> 27.9 | 18.6 -> 12.3 |

nbody's gain is the audit's capacity-8 result without changing capacity:
adaptive constructor sizing now mostly saves the indirection, to be
re-measured before building it.

But code grew with the gate open (raytracer 3137 -> 3574 KB, linalg_fft
4243 -> 4773, nbody 788 -> 1155): reads that were a helper call (never
cached) became specialized, and each specialized access carried the
whole generic access inline as its miss arm (about 1 KB). The clog
kernels' whole-run wall time measures nothing here: their harness repeats
for a fixed time.

`--miss-call`: a specialized access's miss calls the runtime instead.
- First with the full lookup (getIc/putIc): code -20..-34%, but steady
  raytrace 2.5 -> 6.6 ms, richards 12.8 -> 28 ms. Specialized writes
  compare with the shape seen when compiled; the generic code with the
  cache's current entry, which the runtime refills.
- Then with jit2_ic_read / jit2_ic_write, which probe the cache entries
  (and the megamorphic table) as the generic code does, then fall back
  to the lookup: steady even (raytrace 2.64 -> 2.79, nbody 4.24 -> 3.94,
  deltablue 11.6 -> 11.2, richards 14.6 -> 12.0).

Now the default (`--no-miss-call` for the old). Held-out whole-run wall s,
min of 5, base (before E23) -> E23 with --miss-call:

| | budgeted | gate open |
|---|---|---|
| json_roundtrip | 0.07 -> 0.06 | 0.46 -> 0.35 |
| raytracer | 0.26 -> 0.26 | 1.99 -> 1.53 |
| expr_parser | 0.20 -> 0.18 | 0.58 -> 0.47 |
| linalg_fft | 0.28 -> 0.29 | 2.74 -> 2.74 |
| pathfind | 0.68 -> 0.70 | 1.29 -> 1.06 |
| automata | 0.53 -> 0.57 | 0.39 -> 0.41 |
| text_stats | 0.63 -> 0.63 | 0.53 -> 0.55 |
| query_engine | 0.22 -> 0.19 | 0.69 -> 0.64 |
| bytecode_vm | 4.98 -> 4.64 | 5.48 -> 4.93 |

bench/js.mjs geomean (9 workloads), --no-miss-call -> default:

| config | steady ms | code KB | compile ms |
|---|---|---|---|
| default (lazy) | 12.17 -> 11.85 | 833 -> 763 | 419 -> 360 |
| tiers | 10.00 -> 9.97 | 143 -> 129 | 54 -> 48 |
| tiers, gate open | 5.40 -> 4.97 | 264 -> 214 | 116 -> 86 |

Re-measured after E23: inline capacity of constructed objects 6 vs 8
(`--inst-cap=N`, kept for such measurements), gate open, steady ms, two
alternating runs each:

| | cap 6 | cap 8 |
|---|---|---|
| raytrace | 2.78, 2.82 | 2.29, 2.74 |
| nbody | 4.34, 4.00 | 3.98, 3.98 |
| deltablue | 11.97, 11.29 | 11.57, 11.82 |
| richards | 12.15, 13.73 | 14.97, 11.92 |

Within noise everywhere: with overflow slots cached, more inline words only
save an indirection. Adaptive per-constructor sizing (the audit's 120-line
plan, with slack tracking) is not worth building now.

Also tried after E23: the megamorphic cache's probe inline (instead of
jit2_ic_probe) only at sites whose `ways` entries had all filled before
compiling (the audit measured `--probe=0`, inline everywhere: deltablue
-17.5% before E23). Gate open, steady ms, two alternating runs: raytrace
2.82/3.20 -> 2.77/2.86, nbody 4.13/4.45 -> 3.98/4.13, deltablue 11.7/11.6
-> 12.2/15.3, richards 12.5/12.5 -> 13.2/12.2. No gain; not kept.

## E24. One version per pc in the optimized tier (`--single-version`, off: negative on steady state)

The architect's hypothesis: the optimized tier would be cheaper to compile,
smaller and simpler with one version per pc, its kinds chosen from the
recorded feedback and checked where it is wrong (deopt), as V8's Maglev does,
instead of versioning by the kinds that flow in (BBV).

**What it is** (a policy inside `version()`/`goto()`, about 220 lines of code
with the flags and ablations; nothing else of the compiler changes):
- `singleVer`: at a pc, one version (refinement arms aside). An arrival
  that fits it jumps to it. One that does not, before the version's code
  has begun, replaces it by the join of both kinds; the old version becomes
  a trampoline (`Ver.fwd`) that coerces its phis into the new one. `drain()`
  takes versions in pc order, so every forward arrival comes before the
  version is compiled.
- Loop headers take their kinds from the back edges' header cells, not the
  entry: int, number, or (non-numbers only) the arrival's bool/word. The
  entry (a parameter, a field read, OSR's frame words) is *narrowed* to them
  by checks in `narrowTo`: word to int, number or bool, number to int
  (integral), int to IDX. A failing check records the slot's kind in the
  header cell and exits to the baseline at the header; the recompile then
  takes the wider kind.
- Facts (shapes, layouts, function identities, the epoch, stack aliases)
  are no longer version keys: a join gets those all its arrivals have (a
  meet); an arrival after the version began must have them or is checked
  (`factTest`, exit learned 3, so the next compile drops the header's
  facts). A refinement's arm keeps the facts of the state it splits.
- The generic baseline computes ints as doubles, so header cells said
  "number" for every counter, and narrowing made counters doubles. Under the
  flag, the baseline's back edges record an integral double as an int.
- Where code cannot exit (the last, exit-free compile; inlined bodies) a
  misfit falls back to the BBV policy, so those compiles keep some versions.
- Ablations kept as flags: `--sv-arms` (an arm joins right after its op,
  off), `--sv-no-hdr` (BBV at headers), `--sv-no-inline`,
  `--sv-plain-feedback` (no integral-double recording).
- Test lanes `sv` (gate open) and `sv0` (tier-up at once, deopt limit 1,
  16 KB nursery). 735/735 in all lanes.

Measured on 330db06 + this patch, one binary with and without the flag, on
a shared 4-core host (load 8-9 during the runs: wall times are noisy to
±15%, cachegrind counts are exact).

**Tuned kernels by cachegrind** (Ir in millions, `--tiers --compile-share=0`,
the kernel run 8 times, and per run over 32 more runs):

| | first 8 runs: BBV → single | steady per run: BBV → single |
|---|---|---|
| raytrace | 1748 → 1681 (−4%) | 39.8 → 45.2 (+14%) |
| nbody | 5774 → 2363 (−59%) | 53.4 → 58.0 (+9%) |
| deltablue | 3020 → 2779 (−8%) | 184.4 → 267.3 (+45%) |
| richards | 2040 → 2033 (0%) | 186.7 → 194.3 (+4%) |

**`bench/js.mjs`** (9 workloads that run, minimum of 5 runs per cell,
geomean; `node bench/js.mjs tiers tiers+single-version
tiers+compile-share=0 tiers+compile-share=0+single-version`):

| | tiers | +single | gate open | +single |
|---|---|---|---|---|
| steady ms | 8.60 | 8.91 (+4%) | 4.72 | 5.01 (+6%) |
| wall ms | 171 | 182 | 188 | 155 (−18%) |
| first run ms | 24.4 | 25.3 | 62.5 | 46.1 (−26%) |
| compile ms | 42.5 | 39.4 (−7%) | 83.2 | 56.8 (−32%) |
| code KB | 122 | 111 (−9%) | 214 | 172 (−20%) |

Worst steady regressions per workload: gate open deltablue 11.2 → 15.1 ms
(+35%), raytrace 2.29 → 2.59 (+13%), poly-ic +8%; budgeted deltablue +29%,
poly-ic +18%, raytrace +15%. Gains: richards gate open 11.6 → 9.9, splay
budgeted 4.35 → 4.17, nbody budgeted 31.5 → 28.4. Budgeted code grows where
the baseline does most of the work (deltablue 166 → 197 KB, json 41 → 46):
the integral-double recording at back edges is baseline code.

**Held-out programs** (`wsweep.sh`, wall s, minimum of 5):

| | tiers | +single | gate open | +single |
|---|---|---|---|---|
| json_roundtrip | 0.07 | 0.08 | 0.33 | 0.20 |
| raytracer | 0.23 | 0.26 | 1.66 | 1.03 |
| expr_parser | 0.17 | 0.20 | 0.47 | 0.34 |
| linalg_fft | 0.26 | 0.31 | 2.63 | 0.79 |
| pathfind | 0.74 | 0.57 | 1.18 | 0.86 |
| automata | 0.44 | 0.47 | 0.40 | 0.41 |
| text_stats | 0.67 | 0.61 | 0.44 | 0.45 |
| query_engine | 0.19 | 0.21 | 0.67 | 0.40 |
| bytecode_vm | 4.50 | 5.57 | 5.06 | 4.80 |
| raytrace (tuned) | 0.16 | 0.21 | 0.28 | 0.30 |
| nbody (tuned) | 0.24 | 0.29 | 0.66 | 0.27 |
| deltablue (tuned) | 0.25 | 0.34 | 0.32 | 0.24 |
| richards (tuned) | 0.34 | 0.31 | 0.22 | 0.19 |

A second budgeted sweep (base / single / single with plain feedback):
bytecode_vm 4.85 / 5.55 / 5.27, the others within the host's noise of
each other. bytecode_vm budgeted is a real regression (+15-24%);
`--sv-plain-feedback` recovers part of it.

Gate open, per program (exits taken, deopt recompiles, code, compile ms),
BBV → single: linalg_fft 35/19/3883 KB/2934 → 26/10/1539 KB/884;
raytracer 15/9/2337/1714 → 15/9/1697/1038; json_roundtrip 34/20/1061/378 →
22/13/621/240; bytecode_vm 9/3/1756/1458 → 41/3/765/683; query_engine
37/10/834/638 → 38/11/625/331; pathfind 14/9/1158/836 → 18/10/716/528;
automata 6/0/264/127 → 13/4/241/104; text_stats and expr_parser the same
counts, less code. Exits are about as many: header narrowing adds some
(bytecode_vm), fewer recompiles of smaller code remove others.

**Long runs** (wall s, minimum of 2):

| | tiers | +single | gate open | +single |
|---|---|---|---|---|
| deltablue × 600 | 9.65 | 10.93 | 6.82 | 9.00 (+32%) |
| raytrace × 2500 | 12.40 | 12.34 | 7.43 | 9.28 (+25%) |
| bytecode_vm (above) | 4.50 | 5.57 | 5.06 | 4.80 |

Code for deltablue × 600 gate open 360 → 224 KB, compile 216 → 101 ms,
exits 14 → 2: the single-version compile is final sooner, and slower.

**Where the steady state goes** (cachegrind ablations, steady Ir per run,
raytrace / nbody / deltablue / richards):
- all on, arms joining after their op: 46.8 / 77.5 / 268.0 / 195.5. Arm
  joins cost nbody most (a phi join and conversions after every refined
  op, where BBV's arm ran on with exact kinds); off by default now: 45.2 /
  58.0 / 267.3 / 194.3.
- `--sv-no-hdr` (BBV at headers): 46.2 / 154.3 / 264.3 / 195.6. Headers
  from feedback are not what loses deltablue, and without them nbody's
  counters widen.
- `--sv-no-inline`: no change. A first version that also joined at every
  jump target fallen into turned out inert (the bytecode jumps at the end
  of every branch) and was removed.
- What remains on deltablue (+45%) and raytrace (+14%) is the join itself:
  one version a pc, with the meet of its arrivals' facts, against BBV's
  versions that keep each path's facts and kinds to the end of the block
  and at headers (shape versions: deltablue's `benchDeltaBlue` had 74).
  Splitting non-header joins on facts again did not change deltablue's
  counts (tried, removed). Not resolved in the time box.

**Bugs found on the way** (in the patch, fixed): arm versions given facts
but compared against no arrival facts inserted a shape test at every
refinement (nbody steady +30% until fixed); a Select of doubles is not
supported by the backend (number narrowing uses a branch and a phi); OSR's
frame words arrive as numbers where the header is int (narrowed by an
integral check, not exited).

**Code.** Net +256 lines (+217 non-comment) in Jit.hx and Main.hx for the
flag, its ablations and its checks. If single-version replaced BBV in the
optimized tier, by inspection these could go (lazy=2's own machinery,
learning regions, regions and reached keys, about 400 more lines, stays
while lazy=2 is the default):
- `version()`'s widening policies (policy 1's join search, policies 0, 2
  and 3, the specialization caps): about 70 lines; `loss`, `specs`,
  `fitsAll` uses, `verCap`/`vcap`/`exactCap`/`verBudget` checks: about 20.
- Shape and alias versions (`svers`, `shapeCap`, `shapeVersions`,
  `aliasVers` keys): about 20 (`slotShapes` and `aliases` stay, as the
  meet's inputs).
- `--opt-join`/`--join-all`, `--hdr-num`, `--num-merge`: about 20.
- `--outcome-counts` (count fields, `warmMask`, `coldRatio`, its tierExit
  and hotFn paths): about 60, negative since E19 anyway.
- refine's cap bail and the exit-free last compile's BBV fallback: about 15.
That is about 200 lines out against 220 in: a wash in size. The single
policy did not remove the need for facts as a lattice (it adds a meet and
fact checks), nor the deopt plumbing it relies on.

**Conclusion.** The hypothesis holds for compile cost and code size, not
for speed. One version per pc compiles 30-70% less where the optimized
tier is compile-bound (gate open: linalg_fft 3.3× faster, raytracer 1.6×,
query_engine 1.7×, nbody 2.4× whole-run) and gives 20% less code on
`bench/js.mjs`. But steady state is 4-45% slower on the object kernels
(deltablue +35-45%, raytrace +13-25% on long runs), and budgeted runs gain
nothing (bytecode_vm worse). It does not make the compiler smaller unless
BBV is deleted outright, and then only by about what it adds. Kept as a
flag, off. Worth revisiting only together with a fact meet that keeps
loop-invariant facts at headers (Maglev's loop-effects pre-scan) — the
likely remaining gap on deltablue — and with the cheaper compile used to
lower the gate's cost estimate.

## E25. The baseline as templates (`--base-emit`, Base.hx)

Profiling put 38% of baseline compile time in register allocation, 19% in
instruction selection and 18% in lowering; skipping lowering made it 8%
slower. So the baseline is now emitted straight from bytecode through
hxmc's x64 Asm. Every value lives in its frame home at every op boundary,
with fixed registers (rbx frame, r12 roots, r13 the sp cell, r14 the
frame's end, r15 INT_TAG). There is no MIR, SSA or register allocation.

What the templates keep from the MIR baseline:
- The calling convention, frame layout and generation check.
- The entry and back-edge counters, OSR exits (`learned` 4) and resume
  entries per loop header.
- The same caches (Jit.ic by pc and order) and outcome and header cells,
  so the optimized tier reads the same feedback.
- The same helpers for everything off the fast paths (jit2_binary,
  jit2_strict_eq, jit2_ic_read/write, jit2_get/put_elem, ...).

What is inline: int fast paths, doubles for + - * / and the relations
(out of line), truthiness of booleans, moves, jumps, catch and finally.
A finally entered at several stack depths gets a copy per (depth, catch
marks) state. A function with an op the templates lack is compiled by the
MIR baseline; no function in the benchmarks or tests does. Base.hx is
1557 lines, of which about a third is the op switch.

Setup: bin/jit2-be at 31a2830, a shared and noisy host, `--tiers`
throughout. Scripts are in the scratchpad: bestat.sh (wall and stats),
wsweep.sh (min of 5), steadymin.sh (min of 7 runs of the median sample),
ts/m.py (RSS).

Baseline only (`--tier-up=1000000000`), whole program. The MIR column's
compile ms is the baseline's; with the templates, the emitter's own ms is
also given. Code is the baseline's KB.

| program | MIR: compile ms, code KB | templates: compile ms (emitter ms), code KB |
|---|---|---|
| raytracer | 83, 225 | 3.1 (2.8), 94 |
| json_roundtrip | 118, 144 | 3.1 (2.1), 68 |
| query_engine | 79, 175 | 7.1 (6.6), 75 |
| pathfind | 95, 125 | 2.0 (1.8), 57 |
| richards | 46, 129 | 1.8 (1.6), 57 |

Compile is about 30x faster per function (the target was 5-10x), and code
is 2.2-2.6x smaller. On these workloads the encoder dominates what is
left: about 2-3 ms for 60-90 KB.

Baseline-only execution, steadymin.sh, ms:

| | raytrace | nbody | deltablue | richards |
|---|---|---|---|---|
| MIR baseline | 5.50 | 31.6 | 21.2 | 25.8 |
| templates | 5.87 (+7%) | 24.2 (-24%) | 21.2 | 23.1 (-10%) |

Before the inline doubles, nbody was +38% and raytrace +28%.

Whole program wall, min of 5, s (wsweep.sh):

| | json | raytracer | expr | fft | pathfind | automata | text | query | bvm | raytrace | nbody | deltablue | richards |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| budgeted | 0.07 | 0.28 | 0.19 | 0.28 | 0.83 | 0.56 | 0.66 | 0.23 | 4.57 | 0.22 | 0.27 | 0.36 | 0.33 |
| + templates | 0.06 | 0.18 | 0.18 | 0.20 | 0.54 | 0.18 | 0.51 | 0.21 | 4.56 | 0.11 | 0.21 | 0.24 | 0.21 |
| gate open | 0.33 | 1.52 | 0.42 | 2.71 | 1.00 | 0.42 | 0.47 | 0.70 | 4.86 | 0.31 | 0.79 | 0.31 | 0.21 |
| + templates | 0.13 | 1.57 | 0.80 | 2.48 | 1.26 | 0.20 | 0.54 | 0.58 | 5.33 | 0.48 | 0.66 | 0.21 | 0.20 |

Budgeted (the default gate), the templates win or tie on all 13. The
baseline's compile time no longer eats the gate's budget, so hot functions
tier up where they did not.

Steady state, budgeted (steady.sh, ms):

| | raytrace | nbody | deltablue | richards |
|---|---|---|---|---|
| MIR baseline | 7.37 | 44.1 | 38.3 | 25.0 |
| templates | 6.79 | 42.6 | 11.9 | 12.3 |

Gate open, steady state is within noise (deltablue 11.7 vs 11.6, richards
13.8 vs 12.0, raytrace 2.80 vs 3.16). Whole-run time regresses on expr,
pathfind, bvm and raytrace.

On raytrace that regression is the optimizer compiling more:
- 446 vs 247 ms and 767 vs 543 KB; intersect is compiled 4 times, with
  252 versions against 87.
- The templates record each operand's outcome at every refinement. The
  MIR baseline records only where its versions had no static kind. The
  cells then hold more arms, which BBV turns into more versions, and the
  exits fall at other pcs.
- Not fixed. A single-version optimizer (E24) would not multiply versions
  this way.

Peak RSS, budgeted, MB: automata 29 -> 21, bytecode_vm 131 -> 103, json
25 -> 14, linalg 33 -> 28, pathfind 48 -> 45, query 42 -> 37, raytracer
30 -> 25, text 75 -> 64, richards 25 -> 19, expr 29 -> 30. The empty
script is 12 MB both ways.

Tests: 784/784 in every lane, including the new be, be0 (tier-up at 2,
deopt limit 1) and gcbe (16 KB nursery). The 9 held-out programs and 6
kernels give identical output in every mode.

Bugs found and fixed on the way:
- jit2_binary does not implement === and !==: the MIR baseline calls
  jit2_strict_eq, and so do the templates now.
- A catch mark leaves the stack by an ordinary drop at its try's end. The
  first state analysis kept it, and its states multiplied without bound.
  There is now a cap of 4 states per op word.

Conclusion: the templates meet every target on the budgeted tiers.
- Compile is about 30x faster; the target was 5-10x.
- Code is 2.2-2.6x smaller.
- Baseline execution runs between -24% and +7%; the target was under +25%.
- Memory is lower, and every held-out program is faster.

Next, as the architect proposed:
- Make `--base-emit` the default, then delete the MIR baseline mode, with
  bridges and lazy mode after it.
- Any-pc resume, since the frame already holds every value at every op.
- The a64 port through the same template layer.

Open questions:
- Gate-open feedback richness (above).
- Pre-existing, not from the templates: `--tiers` segfaults on an int loop
  whose arithmetic overflows after many iterations (ovf_segv.js in the
  scratchpad; E22 found it).

## E26. Loop-wide array facts, miss exits, builtins as guarded dispatch; where the time goes

Started from the independent finding on 8e68db4: optimized code quality,
not tiering, is the main bottleneck. Matmul's inner loop is 116
instructions against V8's 23.

**Correction to earlier kernel results.** The tuned kernels "beat node"
only because they declare their classes inside the benchmark function.
With the classes hoisted to the top level (perf-out/w/*_hoist.js in the
scratchpad), jit2 is far behind node 24, steady state:

| | nbody | raytrace | richards | deltablue |
|---|---|---|---|---|
| node | 0.49 ms | 0.22 | 1.06 | 1.28 |
| jit2 (tiers, base-emit, any-pc, gate open) | 10.9 | 1.96 | 6.24 | 9.46 |

A static and callgrind audit of these kernels gives this ranking:
1. Unhoisted, repeated guards: ~25%.
2. Calls to the runtime or natives that V8 inlines: ~19%. These are
   `=== null` through jit2_strict_eq (17% of richards), polymorphic
   jit2_ic_read (15% of deltablue), push/pop, charCodeAt and Math.sqrt.
3. Codegen basics: ~14%.
4. Boxing: ~14%.
5. No escape analysis: ~12%.
6. Spills in giant versioned functions: ~10%.
7. Inlining leftovers: ~6%.

**What landed** (flags off unless stated):
- `--loop-facts`: an array loop's entry proof (arrayVers 3) records the
  locals that the loop never writes. At every version inside the loop,
  those locals keep the array fact. Before, a plain version past
  `shapeCap` lost the fact, and mm2d re-ran the proof every iteration.
- `--miss-exits`: a getElem whose int index missed the fast path exits to
  the baseline while its outcome cell (1021) is empty. It no longer
  merges into the generic call.
- Strict equality against a boolean, null, undefined or a boolean
  constant compares the words inline. This is on by default and is
  exact, since those values have one encoding each.
- `--builtins`: one shared mechanism for built-ins.
  - Each native now has its own W_FN (−2 − index). Before, all natives
    shared −1, which also collided with the charCodeAt check.
  - At a call site whose cell saw a native, `builtinCall` looks the native
    up in a table. It emits the native's semantics guarded by
    "callee is that native", which is skipped when fnFacts already prove
    it.
  - When the guard fails, the call exits while outcome cell 1020 is
    empty, else makes the generic call.
  - Table: Math.sqrt, abs, floor/ceil/trunc (int identity; for numbers,
    F2I with an int32-range and −0 check), min/max of two ints, and
    Array push/pop on arrays with room (push) or non-empty (pop).
  - A body can branch to the generic path; push/pop use that for the
    shape, capacity and hole checks.
- Code dumps in JIT2_CODE_DIR carry their load address, so callgrind
  counts map onto them (scratchpad bin/hotasm.py).

**Matmul inner loop** (callgrind instructions per inner iteration, from
the difference of 12 and 4 reps; gate open):

| | mm2d (`a[i][k]*b[k][j]`) | mmflat (`a[i*n+k]`) |
|---|---|---|
| E25 | 77.5 | 122.6 |
| + loop-facts | 69.3 | 122.6 |
| + loop-facts + miss-exits (+ builtins) | 60.4 | 117.6 |
| `--shape-cap=16` alone | 60.6 | |

What mmflat still pays:
- the loop-invariant `i*n` recomputed every iteration, each multiply with
  a −0 and an overflow check (about 20 instructions);
- overflow checks on the adds;
- `a`/`b` not recognized as array locals, because their index is computed
  on the stack;
- tag tests to unbox both operands.

LICM of int arithmetic plus a non-negative range would remove most of
that.

**Kernels and programs.** Hoisted kernels, steady ms, gate open
(score.sh):

| | nbody | raytrace | richards | deltablue |
|---|---|---|---|---|
| E25 | 10.87 | 1.96 | 6.24 | 9.46 |
| + loop-facts + miss-exits | 10.65 | 1.96 | 6.36 | 9.51 |
| + builtins | 11.20 | 1.81 | 6.32 | 9.79 |

These are within noise, except raytrace −7% from Math.sqrt.

Budgeted tiers, `--tiers --base-emit --base-any-pc` against the same
with all three flags (cmp.sh):
- Steady: raytrace 3.06 → 3.00, nbody 28.5 → 24.4, deltablue 13.2 →
  15.6, richards 12.3 → 10.6. These numbers are noisy.
- Held-out wall time: bytecode_vm 6.39 → 4.80 s. The other eight are
  within ±10%: pathfind 0.45 → 0.49 and text_stats 0.51 → 0.56 are
  worse, expr, fft and raytracer better.

**Why nbody is 22× behind: versions, not single instructions.**
- `benchNbody` is compiled five times. The last compile, an OSR entry,
  has 1823 versions, 1.0 MB of code and 1.1 s of compile time. Its hot
  loop runs in widened, all-WORD versions: loop counters are boxed and
  incremented as doubles, comparisons go through generic tag tests, and
  helpers are called. That costs about 3000 instructions per pair
  interaction.
- The cause is the sun body. Its fields start as integer 0 and become
  doubles after the first step. The profile sees ints and doubles at
  every `bi.x - bj.x`, so every refinement keeps both arms warm.
- Exact arm versions then multiply across dx/dy/dz (INT/NUM/WORD), the
  stack temporaries, and i/j as INT versus IDX. Past the caps, the
  versions join to WORD.
- Tried, no help: `--num-merge` (2663 versions), `--hdr-num`, and
  `--single-version` (1486 versions, steady about the same).
  `--ver-cap=1` cuts steady to 4.3 ms but keeps 2544 versions. E19's
  `--outcome-counts` already found that the rare arms do run.
- What this needs: a number kind that absorbs ints at refinement arms,
  where the profile saw both, rather than per-arm versions. It also needs
  IDX to stop being a version key. That is the architect's "one abstract
  value per SSA value" with an int range, rather than kind tuples as
  version keys.

Tests: 1508/1508, including the new lanes bi0 and gcbi (16 KB nursery)
and bi, and the new tests builtinspec.js and arrpushpop.js. The
builtinspec test covers Math.floor replaced mid-run, a user `sqrt`
method, −0, NaN, and ±2^31 edges.

## E27. Feedback-driven number checks instead of versions (flags, off)

E26 traced nbody's 1823-version OSR compile, whose hot loop runs on
boxed words. The cause is a cascade:
1. The compile passes `stepBudget` (5602 steps against a cap of 4948).
2. From then on `version()` makes every new version all-WORD, and the
   main loop is compiled after that point.
3. Before that, refinements whose profile saw ints and doubles (the
   sun's integer zeros, in the first step only) split into INT and NUM
   arms, and the mixes multiply.

Three flags test the fix:
- `--num-check`: where a refinement's cell saw numbers (doubles, perhaps
  ints) and nothing else, there is one check, "is a number, else exit",
  and the value continues as NUM. There are no INT and NUM arms. This is
  the architect's "facts enter by a deopting check": one version.
- `--cap-num`: the same check where `refine` bails at the cap or budget,
  in place of the generic op. It also covers int-only cells, which get
  an INT check.
- `--budget-join`: past the step budget, use the existing version that
  fits (least loss), else the lattice join with all of a pc's versions
  (ints ⊔ numbers = NUM), not all-WORD.

The exit records the outcome it saw in the cell, so the next compile
splits there.

Hoisted kernels, steady ms, gate open (score.sh; node 0.38 / 0.23 /
1.07 / 1.31):

| | nbody | raytrace | richards | deltablue |
|---|---|---|---|---|
| E26 (lf, miss, builtins) | 11.56 | 1.52 | 6.43 | 9.72 |
| + num-check | 10.79 | 1.37 | 5.48 | 9.54 |
| + num-check, cap-num, budget-join | 7.18 | 1.71 | 6.22 | 9.87 |
| + num-merge, cap-num, budget-join, ver-cap=1 (score3) | 2.88 | 1.76 | 6.37 | 11.60 |

- `--ver-cap=1` with the checks makes nbody 4× faster: it is then within
  7.5× of node. But a cap of 1 also limits shape and REF splits, so
  richards and deltablue lose.
- nbody still makes 2242 versions with all three flags. dx/dy/dz still
  arrive as INT and WORD from paths that join before the checks.
- The cap needs to apply to number splits only. In the target design,
  number kinds come from the profile (one version), and versions stay
  for shapes.

Budgeted tiers, `--tiers --base-emit --base-any-pc` with E26's flags,
against the same with all three (cmp.sh):
- Steady: raytrace 2.89 → 2.61, nbody 22.9 → 23.6, deltablue 15.0 →
  13.9, richards 9.4 → 13.7.
- Held-out wall time: bytecode_vm 5.80 → 5.36 s, json 0.06 → 0.05.
  automata and expr are level. pathfind 0.50 → 0.55, query 0.20 → 0.24
  and raytracer 0.16 → 0.19 are worse. text_stats 0.52 → 0.56 and fft
  0.19 → 0.21 are within noise.

Not a default. The direction holds (numbers by profile, not by
versions), but this is not yet the mechanism: the INT/WORD inflow and the
budget order (cold code compiled first eats the steps) remain.

Tests: 1612/1612, including the new lanes nc0 (all three, tier-up 2, deopt limit 1) and gcnc (16 KB
nursery, with `--ver-cap=1`).

## E28. Reusing helder's runtime: shared number texts (step 1)

The survey is in notes/REUSE.md (read-only, file:line throughout).

**What it found:**
- jit2 already builds against the whole repository (`-cp ROOT`, full
  DCE).
- Strings are the same hxmc UTF-16 strings in both engines.
- helder's regex parser and BigInt literals are already linked in
  through the shared parser.
- Any helder function that takes strings and numbers and returns them
  therefore runs on jit2 values with no conversion and no Dynamic bridge.
- Already pure: number printing, parsing and toFixed; Date math, parsing
  and formatting; case mapping, normalization and Unicode tables; the
  regex parser, matcher and case folding; BigInt limbs; JSON quoting.
- Tied to helder's value model: JSON's object building and writing, and
  the built-in surfaces.
- For those, it proposes a `@:genericBuild` template with a static host
  class. Plain `@:generic` plus an interface is not zero-cost in hxmc,
  because interface calls always dispatch.

**Step 1 (this commit):**
- `helder.js.Numbers` gains public pure functions
  `fixedText(x, f)`, `exponentialText(x, f)` and `precisionText(x, p)`.
  These are the bodies of its own toFixed, toExponential and toPrecision
  after argument checks. `radixText` is now public.
- helder's behavior is unchanged: apps/js tests all pass at every tier,
  and its output on the new test matches node.
- jit2 now uses them for toFixed, which drops its own `exactDecimal` and
  digit rounding, and for toString(radix).
- jit2 adds toExponential and toPrecision, which it lacked.
- jit2's Math.round now uses `Numbers.round`. It was
  `floor(x + 0.5)`, which gave 1 for 0.49999999999999994, rounded odd
  integers in [2^52, 2^53) wrong, and lost −0.
- `build.mjs` now watches `helder/js` (it watched only `helder/js/eval`),
  so edits to shared modules rebuild jit2.

**Results:**
- Correctness: the new test numtext.js (28 values × toFixed,
  toExponential, toPrecision, radix 2/16/36, Math.round and 1/round for
  −0, plus the RangeErrors) matches node on jit2, eager and tiered, and
  on helder-js. The old jit2 failed it with a TypeError on fractional
  radix.
- Throughput: a loop of toFixed(2), toString(16) and Math.round,
  300k iterations, runs in 0.327 → 0.207 s (node 0.112 s).
- Binary: 4,330,072 → 4,325,864 bytes (−4 KB).
- Tests: 1643/1643.

**Decision pending (AGENTS.md):** helder's case mapping uses a
hand-picked subset of Unicode's Case_Ignorable (Cases.hx:105). jit2 will
not adopt `Cases` for non-ASCII case mapping until that is settled: use
the real UCD property, or accept it as is.

## E29. Small programs: where the time goes, against node

Each wall time is the best of 3 runs, in seconds. Startup: jit2 0.005,
node 0.028. Columns: default tiers (`--tiers --base-emit --base-any-pc`),
E24's one version per pc plus E27's checks (`--single-version
--num-check --cap-num --budget-join`), and baseline only
(`--tier-up=1000000000`).

| program | node | tiers | one version + checks | baseline only |
|---|---|---|---|---|
| json_roundtrip | 0.044 | 0.050 | 0.053 | **0.028** |
| expr_parser | 0.092 | 0.168 | 0.149 | 0.117 |
| query_engine | 0.076 | 0.199 | 0.207 | 0.142 |
| raytracer | 0.074 | 0.156 | 0.153 | 0.186 |
| linalg_fft | 0.058 | 0.186 | 0.109 | 0.133 |
| automata | 0.071 | 0.178 | 0.216 | 0.394 |
| pathfind | 0.100 | 0.429 | 0.324 | 0.435 |
| text_stats | 0.240 | 0.512 | 0.488 | 0.548 |

- The baseline alone beats the tiered engine on json, expr and query. On
  json it beats node.
- Optimized compiles cost 30–150 ms per program: 250–800 versions and
  150–330 KB of code. The optimized code is not much faster than the
  templates (pathfind 0.32 vs 0.43, text_stats 0.45 vs 0.55).
- The tier-up threshold is not the lever: 500 / 2000 / 5000 / 20000 gives
  no consistent winner.

Where a compile's time goes:
- The `phases` stat: register allocation is 30–55% of compile time.
- The new `exits`/`exitIns`/`mirIns` stats: exits are 4–28% of the MIR.
  A program compiles 140–290 exits, each storing every live slot before
  its call.
- JIT2_MIR_OPS on query_engine:
  - A `call_method` averages 176 MIR values, 23.5% of the program's MIR.
    The collector moves objects, so after every call each reference slot
    is reloaded from the frame. With the guards and argument stores, the
    cost grows with the function's live slots, not with the call.
  - Field and array accesses are 35–56 values each, since the generic
    path is inline.
- bytecode_vm compiles its dispatch loop's OSR entry 4 times (293 ms).

Conclusions:
- Small programs need a much cheaper optimizing compile, and an
  optimized tier that is clearly faster than the templates where it is
  used.
- One version per pc (E24/E27) halves compile time on some programs
  (automata 92 → 24 ms, pathfind 168 → 73) but does not change these
  conclusions.
- The levers, by the measurements:
  1. calls that do not reload every reference: stack maps or lazy reload;
  2. exits as metadata, not code;
  3. compiling only the paths taken (a branch profile in the templates);
  4. shared out-of-line slow paths for property and array accesses;
  5. one compile per OSR entry, not four.

## E30. Runtime library and template ICs for small programs

An independent review of E29's direction is in notes/DIRECTION-REVIEW.md.
It found:
- The call-reload diagnosis is wrong. After dead values go, frame
  reloads are 2–6% of optimized machine code.
- On json, expr, query and text_stats, 60–75% of instructions are in the
  runtime library, which no compiler step touches.
- One version per region is the largest compile lever.
- The first step is the runtime library, alongside the single-version
  work.

Changes:
- `Lib.index`: a string key is read as an array index digit by digit.
  Before, it was parsed with Std.parseInt and printed back to compare.
- `Rt.strictEq`: the same word means equal, so two references to one
  string compare without reading their contents. Numbers are handled
  before this check, so NaN still compares unequal.
- `for-in`: when no prototype has an enumerable key (nor is an array),
  the enumeration takes the object's own keys directly. Before, it built
  a `seen` map for every enumeration.
- `jit2_ic_read` probes the cache for string receivers too, under
  strShape's word, which getIc already filled. Before, every method read
  on a string took the full lookup.
- Template baseline (`--base-ic`, now the default; `--no-base-ic` turns
  it off): a property read tests the cache's first way inline. An own
  property is one load; a prototype hit is a load while the epoch is the
  entry's. Otherwise it calls jit2_ic_read as before.

Instructions (callgrind, millions), baseline only:

| program | E29 | runtime fixes | + template IC | + string probe |
|---|---|---|---|---|
| json_roundtrip | 280 | 274 | 266 | 206 |
| expr_parser | 1752 | 1709 | 1520 | 1508 |
| query_engine | 1821 | 1373 | 1340 | 1344 |
| raytracer | 3162 | 3155 | 2249 | 2256 |
| linalg_fft | 2729 | 2640 | 2516 | 2517 |
| automata | 8208 | 8058 | 7618 | 7583 |
| pathfind | 7571 | 7299 | 6796 | 6796 |
| text_stats | 6203 | 6063 | 5690 | 4707 |

Totals fell 9–35% per program. Output matches node on every held-out
program. Tests: 1643/1643.

## E31: --graph, one representation per value (step 1)

Question: does replacing BBV's per-use splitting with feedback-chosen
representations, guarded at the use with an exit, remove the combinatorial
versions? Architect review: notes/ARCH-REVIEW-E31.md (recommends a two-pass
graph builder over hxmc MIR; this step tests its core premise inside Jit.hx).

`--graph` (implies --single-version and --final-exits): refine() no longer
splits a WORD into INT/NUM/REF arms where an exit is possible. Its outcome
cell decides: ints only -> int check; numbers (ints or doubles) -> number
check, ints converted; others only -> not-a-number check; never reached in
the baseline (empty cell) -> an exit, since the baseline then records it.
Mixed with others: the old split. --final-exits keeps exits in the last
compile, so the final tier is not full BBV.

Hoisted kernels, flags `--tiers --base-emit --base-any-pc --compile-share=0
--tier-up=2 --tier-per-op=0 --loop-facts --miss-exits --builtins --num-check`,
steady ms / compile ms / versions (one run, noisy machine):

| kernel | BBV | --single-version | --graph |
|---|---|---|---|
| matmul | 0.88 / 82 / - | 0.89 / 41 / 125 | 0.72 / 38 / 114 |
| nbody | 18.9 / 1259 / 1354 | 9.4 / 496 / 1354 | 2.85 / 264 / 324 |
| raytrace | 1.47 / 270 | 1.49 / 151 | 2.1 / 205 |
| deltablue | 8.2 / 122 | 10.5 / 99 | 14.3 / 61 |

Why nbody had 1102 versions in one compile even with --single-version:
OSR at the first loop compiled the rest of the function, whose ops the
baseline never ran, so their cells were empty and each use split; the final
compile (no lazy exits) was full BBV. Now one version per pc; the nbody
inner pair costs ~567 instructions (V8 ~75-90). What remains, from the hot
code: every field access re-tests the layout (~14 instructions; facts are
cleared at stores), every int-or-double field load decodes with a select
(~12; body 0's fields began as int 0), every double store canonicalizes NaN
(~9), and constants are rematerialized. DeltaBlue and raytrace regress:
to be explained (exits ending in the baseline?).

## E32: the optimizing tier under --graph: exits, facts, guards, loops (Worker A)

Measured on the hoisted kernels, flags G (`--tiers --base-emit --base-any-pc
--compile-share=0 --tier-up=2 --tier-per-op=0 --loop-facts --miss-exits
--builtins --num-check --graph`), F is G without `--graph` (BBV). Steady
instructions per run by cachegrind, (Ir of 20 runs - Ir of 12) / 8, exact;
wall ms are noisy on the shared 4-core host (pinned to cores 0,1).

### A0: exits that never learn

Cause of DeltaBlue's 1440 exits at `extractPlan` pc 56 (`out.mark !== mark`):
`Jit.needNums` refines a strict compare's word operand when the other is a
number kind (here the const local `mark`), but the template baseline
(`Base.needNums`), like the MIR baseline, never records a strict compare's
operands. The cell stayed empty, so every compile emitted the empty-cell
("cold") exit again, its exit carried no cell, learned nothing, and once the
budget was spent it was memoized to the baseline resume: each call of
`extractPlan` ran from pc 56 on in the baseline. richards had the same loop
(255001 exits under G).

Fixes (all general, none kernel-specific):
- The refinement exits record themselves: an `Exit.slot`, the frame slot of
  the refined word, and the exit classifies the word as the baseline's
  refine would (int, number, other) into the outcome cell. The cold exit
  thus learns even where the baseline never refines, and the number/int
  check exits record what the word was, not a guess.
- An exit of the current code (no recompile pending) taken
  `--no-spec-after=N` (8) times with nothing new learned marks its pc
  "no speculation" (`Fn.noSpec`): there refine takes no check or cold exit
  and access misses take no miss exit. In the last compile the budget
  allows, such an exit buys back one compile, once per function (bounded:
  `tierCap` + 1); without it the exit is memoized to the baseline and every
  run leaves the code there.
- In the last compile (nothing compiles again, so an exit only to learn is
  futile): an empty-cell refinement takes the op's generic code, and a
  single-version misfit (narrowing at a non-header or a header the
  baseline never ran) takes the BBV policy instead of a check that exits.

lazyExits per run of the kernel, BBV (F) / G before / G after:
matmul 9/9/9, nbody 9/58/11, raytrace 12/15/13, deltablue 13/1469/25,
richards 5/255001/8.

Steady Ir per run (Mi), G before -> after (F for reference):
matmul 17.00 -> 17.00 (16.99), nbody 34.08 -> 33.74 (194.8),
raytrace 24.26 -> 24.25 (23.04), deltablue 282.0 -> 129.7 (179.4),
richards 106.0 -> 101.2 (96.6). DeltaBlue under G is now 28% below BBV
in instructions; wall about 8.0-8.4 ms against 12.4-13.2 before (two
runs). Compile ms: DeltaBlue 51 -> 60-76 (BBV policy in the last compile
and the extra compile: versions 424 -> 585), the others within noise.

Test lane `grg0` (G, `--deopt-limit=1`, 16 KB nursery) and test
`graphexit.js` (a strict compare against a field never a number in the
baseline, kinds changing after the budget, a push that starts missing
late, -0/NaN/2^31 under strict compares): its exits 619 -> 21.

### A1: layout guards on the hot path

Step 1, instrumented (`JIT2_TRACE_FACTS=1`: every clear of facts that
loses something, by site; every layout test, by pc and value). In nbody's
last compile the pair body had a version (a join, new phis) after every
`get_loc_field`: the specialized read's miss path ran the generic read
and rejoined at the next pc, and the single version's facts are the meet
of its arrivals, so every read re-tested both objects (5-6 layout tests a
body access pair, 259 in all). The cold calls themselves were harmless
(each is behind a save/restore); the join was not. A generic read can run
code that changes any shape, so meeting there was right: the fix is to
not rejoin.

- `--miss-exits` under `--graph`: a specialized field read's or write's
  miss (its cache monomorphic, so the baseline never saw it miss) is an
  exit that marks the op generic for the next compile (`missed()`, the
  path lazy=2 without tiers already had), not a generic path that rejoins.
- `--graph` implies `--inl-exits` (`--no-inl-exits` to ablate): without it
  inlined bodies split as BBV does, and with smaller callers more got
  inlined, which made raytrace 17% worse.
- The template baseline records a strict compare's operands (Base.needNums),
  which the optimized code refines where the other operand is a number
  kind: inlined `same()` in the harness's loop exited 22 times a run, each
  from stale on-stack code that could not be replaced.

nbody pair: 2 layout tests a pair (bi and bj), one more for `Math`
(loop-invariant: A2); layoutTests 259 -> 55. Steady Ir per run (Mi), A0 ->
A1: matmul 17.00 -> 17.00, nbody 33.74 -> 30.88 (515 Ir a pair, from
567), raytrace 24.25 -> 21.77 (BBV 23.04), deltablue 129.7 -> 122.4,
richards 101.2 -> 88.3. Code KB / compile ms (stats, one run): nbody 596 ->
224 KB, 262 -> 56-61 ms; raytrace 488 -> 219 KB, 171 -> 54 ms; matmul 109
-> 59 KB. BBV's F unchanged (raytrace 23.04, deltablue 179.4, richards
96.6). lazyExits: matmul 9, nbody 13, raytrace 23, deltablue 33 (BBV
13: the gate "at most 2x BBV" misses here by 7, of which 8 are one
builtin push exit taken until the no-speculation rule fires).

Gate: guards met (2 an object a pair); Ir a pair 515 against <= 400, and
nbody wall 1.8-2.7 ms against <= 1.6 (the host is too noisy for wall
gates tonight: deltablue ranged 10.4-19.4 ms in one series). What is left
in the pair is not guards: of its ~427 hot instructions, 6 field loads
decode int-or-double with a select pair (about 14 each), 6 stores
NaN-canonicalize (about 10 each) and about 65 are movabs (Worker B's
B1/B2). Step 2 (Guards.hx, dominator-based elimination) would remove
nothing more on nbody, so it moves to A2, where the guards left are
loop-invariant (`Math`, the arrays).

### A2: preheaders, trivial phis, invariant guards, induction ranges

New file `src/Guards.hx`, a pass over the built MIR of an optimized `--graph`
compile, before `Opt.lowered`. Independent of the bytecode walker:
`Guards.run(f, heads)`, where each `LoopHead` gives a header block, its
state's values by slot, and a callback that builds an exit with that state
(Jit: `loopHeads()`/`hoistExit()`, an exit at the header's pc, learned 3, so
the next compile hoists nothing there). Graph.hx can call it unchanged.
- Preheaders: every header version's non-back-edge entries (the loop's
  entry, OSR's) go through one new block; the header's phis split into the
  preheader's and the header's. Then `Ssa.trivialPhis`. mmflat's header
  phis for `a`, `b`, `c`, `n`, `i`, `j` became copies of the preheader's
  values: invariant. The walker's CFG can feed a loop optimizer once it has
  preheaders; this is the evidence §6 asked for (A2's kill did not fire).
- Guards hoisted: a branch to a cold exit on the loop's every round (its
  block dominates the back edges), whose condition the loop computes only
  from pure operations and loads it cannot change, of invariant values,
  moves with its computation to the preheader. Loads: a class no store or
  call in the loop writes (header words: only stores whose offset may be
  bucket 0); only after the guards that tested the same values; in a loop
  with any call, no value that may be a reference (I64 loads other than
  header words, unless only compared): nothing derived lives across a
  collection.
- Ranges: an induction variable i = phi(start, i + 1) of a header that
  leaves unless i < x: i >= 0 (a check in the preheader where the start is
  not a known non-negative constant, e.g. OSR's frame word) and x >= 1 where
  the test's true way dominates. A multiply's -0 test `(a | b) >= 0` of two
  such values folds to true.

Inner loop Ir per iteration (n = 120): mmflat 123.7 -> 84.1 (guards: i*n
and both arrays' type and shape tests hoisted) -> 71.1 (ranges: k*n's -0
test gone). mm2d 64.4 -> 64.5: nothing in its inner loop is invariant
(`ai` is proved an array at the loop's entry already; `b[k]` changes), what
remains is per-element length, hole and int-or-double decode.
Kernels' steady Ir unchanged within 0.1% (matmul 17.02, nbody 30.88,
raytrace 21.70, deltablue 119.9, richards 88.27): nbody hoists the
`Math.sqrt` guard's 5 tests to the inner loop's preheader (the pair loop
runs 1-4 rounds), the kernels' matmul is 2-D. Compile cost: first-runs Ir
+0.4%.

Gate: mmflat <= 80 met (71.1); mm2d <= 55 not met (64.5); nbody <= 1.3 ms
not met (unchanged by A2). Flags: `--no-guard-pass`, `--no-guard-hoist`,
`--no-ranges`; stats `preheaders`, `guardsHoisted`, `rangeChecks`,
`rangeFolds`; `JIT2_TRACE_GUARDS=1` prints each guard considered and why
it stayed. Test `graphloop.js`: a hoisted guard failing on entry (a hole,
not an array, an empty loop, k*n overflowing), OSR into a loop whose
invariant changes later, a call changing an invariant local's layout,
induction bounds at +-2^31, -0 from k * 0 with k negative.

### A2b: bounds and overflow checks of induction variables

Guards.hx, with the ranges above (i = phi(start, i + 1), 0 <= i < x in the
loop), on the guards of the loop's every round, for an affine index s * i
+ o (s, o invariant, 1 and 0 where absent; s * i an int product, checked
or not):
- a bounds check `i <u len`, len computed in the loop only from what it
  cannot change: `x <= len` once in the preheader (signed: 0 <= i < x <=
  len); none at all where len is x itself or the same load as the header's
  of memory the loop never writes and with no call (`for (k < a.length)
  a[k]`);
- a bounds check of `s * i + o`: `0 <= s`, `0 <= o` and `s * (x - 1) + o
  < len`, in 64-bit arithmetic;
- the int overflow check of `s * i` (`sext(trunc(m)) == m`) or of `s * i +
  o` (`(o ^ r) & (si ^ r) < 0`): `0 <= s` and `s * (x - 1) + o <= 2^31 -
  1` once. (A value that fits computes the same wrapped or not, so a later
  check may rely on an earlier one's fold.)
Each failing check exits at the header with learned 3, as A2's guards.
Stats `boundsHoisted`, `boundsFolded`, `overflowFolded`.

Inner loop Ir per iteration (n = 120). With the unpatched hxmc: mmflat
71.1 -> 62.2 with `i <u len` and `o + i` alone. With B's patched hxmc
(0004, 0005; HXMC_SRC, which origin needs since 04dac9125): A2 64.8 / 57.3
-> `i`, `o + i` 56.0 / 53.3 -> affine 43.2 / 53.3 (mmflat / mm2d; mmflat's
`b[k*n + j]` loses its product's and sum's overflow checks and its bounds
check). Gates: mmflat <= 80 met, mm2d <= 55 met (53.3). What is left a
round in mm2d: `b[k]`'s type and layout test (no element facts), two hole
tests and two int-or-double decodes. Steady Ir per run, unpatched hxmc:
matmul 17.02 -> 15.98 (-6%); patched, G --field-reps: matmul 14.07, nbody
11.96, raytrace 16.03, deltablue 117.3, richards 94.7, all unchanged by
the affine step. Tests: `graphbounds.js` (past the end, an empty or
negative range, a negative start, an array shortened in the loop, a length
bound over two arrays, holes and short rows in a 2-D product, o + i below
0, past the end and at 2^31, a column of a flat matrix with a negative or
zero stride, products past 2^31). All lanes 2088/0.

### A1b: read caches with deprecated shapes, under --graph

With B1's `--field-reps`, richards had 99 polymorphic read sites against 2
without: a widened field deprecates the shape (Scheduler's, TaskControlBlock's
here), its one object migrates, but the caches keep the deprecated shape's
entry before the replacement's (`JIT2_TRACE_FACTS=1` prints `poly` lines:
`174D@48h0 200@48h0`). One version per pc then took the generic read (a
two-way inline cache) at each, where BBV's versions did not.

Now under `--graph` a read site specializes on its first entry whose shape is
not deprecated (`liveEntry`), the deprecated ones ignored (their objects take
the miss, which migrates them); and also where the other live entries are own
properties at the same offset of shapes with the same layout (one layout test
covers them). A prototype hit is not specialized on the last entry, the one a
full cache rewrites. Stat `oneLayouts`; `--no-poly-layouts` turns it off.

Steady Ir (Mi, patched hxmc, G --field-reps): richards 94.7 -> 82.9 (F 74.8;
G without reps 83.8), raytrace 16.03 -> 14.43 (F 17.39); deltablue, nbody,
matmul unchanged; F unchanged. Test `graphdeprecated.js`. All lanes 2124/0.

A second cause, the larger: a specialized access whose miss exits marks its
pc generic for good (`unspec`), and in richards those misses were the
deprecation itself: `this.holdCount++` (and others) specialized on
Scheduler's first shape, a store's widening deprecated it, the next run of
each site missed once while its object migrated, and from then on each was
the runtime's write (jit2_put_ic, about 740 Ir a call, 278k calls in 20
runs from one function). Now under `--graph` such an exit records the shape
word the access was specialized on (`Exit.spec`, `Fn.unspecBy`), and the
op stays generic only while that shape is not deprecated (checked when
compiling again: at the exit the store that widens has not run yet). Each
deprecation allows one more try; reps only widen, so that is bounded.

Steady Ir (Mi), G --field-reps: richards 82.9 -> 70.3 (F 74.8: G now ahead),
others unchanged (matmul 14.07, nbody 11.96, raytrace 14.43, deltablue
117.3); G without reps and F unchanged. `graphdeprecated.js` gains a store
widening its own field. All lanes 2356/0.

Then a cache whose only entry is a deprecated shape's is no longer
specialized on under `--graph` (`liveShape`): such code misses on every
object, all migrated, and its exits never refill the cache (the runtime
refills it only when the op runs generically), so every compile saw the same
dead entry: richards' two method reads exited 9 times each in the last
compile. Now the op is generic there, which refills the cache for the next
compile. richards lazyExits 41 -> 16, code 223 -> 201 KB, first-runs Ir
1145 -> 1098 Mi (4 runs), steady 70.3 -> 70.5; raytrace first-runs 451 ->
381, steady 14.44 -> 14.16; others unchanged. All lanes 2706/0.

### A3 (small): reads of 2 or more layouts

The plan's A3 (shape facts at joins) was not needed for its gates: steady
Ir per run under G is already below BBV's (deltablue 117.8 against 208.9 Mi
with `--field-reps`, raytrace 14.2 against 17.4, richards 70.5 against
74.8; measured on the harness form too: `bench`'s calling the benchmark
through a parameter gives the same numbers as a top-level loop). One small
part of it: a read whose cache holds own inline properties of 2 or more
live layouts (`polyRead`) tests the layouts in turn and reads each at its
offset (the word where the representations differ, else unboxed), instead
of the generic inline cache that reads entries from memory; a miss as a
specialized read's. Nothing is known of the object after it (no set
facts). Stat `polyReads` (deltablue 6, raytrace and richards 0: their
polymorphic sites are prototype methods). deltablue 117.8 -> 116.7 Mi;
others unchanged. Test `graphpoly.js` (an error object's `constructor.name`
reads undefined under jit2, every lane: not tested there). All lanes
2788/0.

Wall time is another matter: deltablue G 10.3-10.8 ms against F 8.5-10.0
ms (q.py, 7 runs), with 44% fewer instructions. cachegrind's branch model
gives G about 0.2M more conditional mispredictions a run, at the
polymorphic dispatch (`plan[j].execute()`'s 2-way cache) and the branch
after that indirect call; BBV's per-shape versions avoid part of it.
Polymorphic inlining of method calls would be the next step (Graph.hx).

That was not the cause. The harness's samples tell it: G's were 11.0, 11.2,
11.0, 11.0, 8.5, 5.9 ms (F's 10.2 throughout): G's steady code runs a call
in 5.9 ms, but reached it only in the last sample. The `srcs.push` exit
(pc 300, a builtin's capacity miss) is first taken in the compile the budget
allows last; with nothing to compile again, each take resumed in the
baseline for the rest of that 10 ms call, once a call, until the
no-speculation rule's 8 takes gave the one compile more. Now, under
`--graph`, an exit past the budget that learned something new gets that one
compile at once (`settled`, as futile() gives it, once a function).

deltablue (harness samples) G: 11.3, 6.6, 6.1, 6.2, 6.1, 6.3 ms; steady
6.0 ms, against BBV 9.2 (8.4-10.2 here) and with `--field-reps` 10.3: the A3
gate (<= 8.6 ms, target 7.5) met. lazyExits 33 -> 24 (BBV 13; the 2x gate
26 met). Other kernels unchanged (matmul 0.79, nbody 0.73, raytrace 0.86,
richards 3.6 ms). All lanes 2829/0.

Noted: with B1's `--field-reps`, richards takes 39 lazy
exits against 9 without (two `get_field2` miss exits, A1's, each taken 8
times in the last compile before the no-speculation rule ends them; the
reps make more of its sites see a second layout), and its steady Ir is
99.6 against 88.3 Mi.

### A4 (small): constructors inlined inside inlined methods; class constructors

raytrace's hot loop (`intersect`, 70% of its JIT instructions) calls
`ro.sub(s.c)`, a prototype method returning `new Vec(...)`. The method was
inlined but not the constructor in it (inlining went one level down), so the
loop called the constructor at every sphere: a call that kills the loop's
facts, so the captured `spheres` array's checks stayed in the loop and `ro`'s
shape and the epoch were tested again after it. Now a `new` in an inlined
body inlines its constructor too (one level more, constructors only; the
same budget, `inlineRoom`; `--no-nested-ctors`; since A5, only where an
inlined body's exits do not rejoin its caller). An exit in the
constructor resumes its baseline and returns to the method's code, as an
exit in any inlined body does. Stat `nestedInlined` (raytrace 9).

Class constructors were never inlined (their `check_ctor` reads new.target,
which an inlined body did not have). Inlined at a `new`, new.target is the
function: the hidden local gets it, and check_ctor passes (`--no-class-ctors`);
called without new they are still not inlined. None of the kernels'
constructors are in a hot loop (deltablue and richards unchanged).

raytrace steady Ir 14.15 -> 12.79 Mi (G with `--field-reps`; BBV 17.4); other
kernels unchanged. Test `graphnestedctor.js` (an exit in the inlined
constructor, one that throws, one returning another object, the class
replaced while the loop runs).

### A5: an inlined body's exit leaves its caller too

Under `--graph` an inlined body's exit (E32's `--inl-exits`) ran the callee's
rest in its baseline and returned its result into the caller's code, which
went on: a call on a path back into the loop. Guards then saw a loop with
calls (no load or reference hoisted), and the caller's facts were cleared at
the join. Now such an exit's result is pushed and the caller exits at the
pc after the call (learned 5: no deopt counted twice, nothing learned); the
caller's code after the call is reached only from the body's normal
returns (`--no-exits-out`; where the body has no normal return, the old
join). A nested inlining (a constructor in a method, A4) passes its exit
out twice.

steady Ir (G, `--field-reps`): raytrace 12.79 -> 11.97, richards 70.56 ->
69.45, deltablue 116.96 -> 117.21, nbody and matmul unchanged. Test
`graphexitsout.js`.

Found while testing it, not fixed (a collector invariant; not mine to
change): with A4's nested constructors and the old join (`--no-exits-out`),
`graphexitsout.js`'s last loop (a method returning `new V(...)`, an exit in
V's inlined code) crashed under RT_MINOR_KB=16; A4 as pushed crashed the
same way (deterministic with `setarch -R`: 8 of 8 runs; the suite has no
such program). Traced with watchpoints: compiled code allocated a V at
nursery word 0x40003f98; a collection moved it; the next collection still
found a root holding 0x40003f98 (by then inside an unrelated runtime
object) and copied garbage. The root was the inlined constructor's frame
word for `this`, which the inlined method's code stores at the
constructor's entry (its frame's top + 8), unchanged since that store. A
stale root, so a word the collection between neither scanned nor zeroed: the collector scans [base, rt_sp) and zeroes
[rt_sp, rt_sp_hw) (Gc.hx: "a slot above rt_sp holds 0 or a reference
stored since"), and rt_sp_hw is raised only by hxmc code's pushes. An
inlined body's frame lies above its caller's frame top: compiled code
stores its words (the callee and this at entry, homes before helpers;
exits and generic calls at the same place write whole frames) without a
push, so a collection from the caller's own helper (rt_sp at the caller's
top) can leave them stale above rt_sp_hw; a later frame there (the
body's helper, a baseline from an exit, a real call) then scans them.
Storing undefined into the inlined frame's unstored words at the exit
hid it here, as did several unrelated changes; A5 makes such exits leave
instead of rejoining, and nested constructors are now inlined only where
they do (`--graph` with exits leaving, or no inlined exits). The exposure
is older than tonight (any inlined body that exits or calls generically,
single level too; not seen there). Fix for the runtime's owner: raise
rt_sp_hw to an inlined frame's top on entry, as MirBuild.push does, or
zero above rt_sp to the shadow stack's highest word. A local prototype of
the first (not committed: it needs Rt.hx and Lib.hx) could not be
checked: the rebuilt binary no longer crashed with or without it. Also
noted while there: RT_VERIFY makes every allocation slow and hides it.

### A6 (small): what an exit that leaves costs the caller's code

With A5 an inlined body's exit no longer returns into the caller's code, so
its call to the exit is not one of the body's calls: the caller keeps its
values in registers and its facts after the inlined call where the body
has no other call (`--no-exits-quiet`; counted as before where the exits
rejoin after all). And `Guards.stores`: a store to a frame word of the
value it already holds (read from it with no call or store to it between,
on every path; at joins through phis) goes: the walker homes a slot again
after every version start, where its value is the phi of the reads from
that word (`--no-frame-stores`, stat `storesRemoved`, raytrace 449).
steady Ir (G, `--field-reps`): raytrace 11.97 -> 11.51 Mi, richards 69.45
-> 69.35, others unchanged. All lanes 3139/0.

Also: an inlined class constructor's check_ctor compiles to nothing (its
new.target is the function). Tried and dropped: under `--graph`, the new
object known by its shape (`--new-facts`' exit on a cache miss) with the
allocation's slow way a call that keeps facts (it only allocates). raytrace
11.51 -> 11.40 Mi, others unchanged, more compile: the constructor's own
transitions (`this.x = ...`) clear every fact anyway; keeping them needs
to know the new object has not escaped.

### A7 (killed): hxmc's optimizer on the optimizing tier only

E5 turned Opt off for tier 0. Its GVN would remove what the hot asm
shows on richards and raytrace: an object's reference test and type load
repeated within a function, a field load repeated after a branch. So I
tried an `--opt-tier` flag that runs `Opt.run` on non-baseline, non-region
compiles only. Steady Ir, G: matmul 14.22 -> 13.24, nbody 24.57 -> 22.82,
raytrace 15.71 -> 14.74, deltablue 115.76 -> 114.92, richards
82.71 -> 78.16. With `--field-reps`: nbody 11.96 -> 10.96, raytrace
11.51 -> 10.69, richards 69.35 -> 60.29. Code is 5-10% smaller. Compile
ms (h4, best of 3) rises 7-54%: raytrace 48 -> 69, richards 53 -> 82,
deltablue 65 -> 80. Lanes `ot0`/`gcot` passed 152/0.

**Killed.** Two reasons. First, compile ms fails the gate (more than 15%
worse). Second, a crash. richards segfaults in the runtime under
`RT_MINOR_KB` 4-16 with `setarch -R`, at F `--opt-tier`. The existing
`--opt` crashes the same way with F (a34, no change of mine), and so does
G with `--field-reps`. It goes away and comes back with unrelated flags,
and even with the size of the environment. So it depends on the memory
layout, like A4's stale root. Running Opt on only one function
(HandlerTask.run, id 24) is enough to crash. That function has no loop,
and its MIR after Opt is the same with and without LICM, yet turning LICM
off "fixes" it. Not diagnosed. Until it is, `--opt` is not GC-safe under
tiers (the `opt` lane runs neither tiers nor a small nursery). Nothing
committed but this note.

### A8 (small): tests a dominating test decided

Without Opt (A7), the walker's MIR repeats a value's tests: is it an
object reference, what is its type. `Guards.tests` handles a branch whose
condition is the same computation as a dominating branch's. "The same
computation" means constants, pure operations, and loads of never-written
memory (`Opt.MConst`) of the same values. It applies when the block that
one of the dominating branch's ways leads to has no other way in and
dominates the later branch. That branch becomes a jump. Nothing moves and
no value lives longer. A dropped way's block must have no phis.
`--no-dom-tests`, stat `testsFolded` (richards 180, nbody 72). Test
`graphdomtests.js`. Steady Ir, G: richards 82.71 -> 80.63, raytrace
15.71 -> 15.60, deltablue 115.76 -> 115.58, matmul and nbody unchanged.
With `--field-reps`: richards 69.35 -> 68.35, raytrace 11.51 -> 11.40,
deltablue 117.2 -> 117.05. First-4-runs Ir (compile included) is within
+2.4%. All lanes 3344/0. GC stress (setarch -R, `RT_MINOR_KB` 8/16/48, G
with and without `--field-reps`, graph tests and kernels): 0 diffs in 138.

### A8b (small): heap loads repeated on a one-way path

`Guards.loads` reuses a load of heap memory where the same load came
before. The class must be header, element, field, global, call-only or
const. The address must match: the same values, offset, scale and size.
The two loads must be joined by blocks with one way in each, and no call
may lie between, no store except to the frame, and no operation that is
not pure. No collection can happen between them, so the reused value
stays valid. Removing a field or shape load this way also lets
`Guards.tests` decide the test after it. `--no-path-loads`, stat
`loadsReused`. Steady Ir, G: raytrace 15.60 -> 15.24, richards
80.63 -> 80.52, deltablue 115.58 -> 115.93. With `--field-reps`:
raytrace 11.40 -> 10.96, richards 68.35 -> 68.20, deltablue
117.05 -> 117.41. DeltaBlue's loss is all one hot loop of
benchDeltaBlue: a field load that isel had folded into each of two
compares is now one load and two register compares (+1 instruction).
All lanes 3432/0.

**Found while stress-testing, pre-existing: a GC crash at the baseline.**
richards (wa's 12-run wrapper) segfaults under `setarch -R` with certain
nursery sizes. It happens at 6b4da79 too, built from node_modules' hxmc,
with no flags (`RT_MINOR_KB` 18 and 19), with `--tiers` (16), and with
G (19), and also under `--no-inline`, `--no-learn` and `--no-base-ic`.
raytrace crashes under G at 18. The crash is in the runtime, always at
`mov 0x18(%r9,%rdi,1)`: the type table indexed by a garbage type, so the
collector found a word that is not an object. Which sizes crash moves
with anything that changes when collections happen, including the
compiler's own allocations. A run that does nothing new can crash where
the previous binary did not: A8b with zero loads reused crashed, and so
did `--opt` (A7). So my earlier "0 diffs under `RT_MINOR_KB` 8/16/48"
show only that those three sizes passed. They do not show GC safety.
The lanes' fixed 16 KB nursery never hits it.

**Cause, confirmed by experiment (not committed: it is the collector's
invariant and spans other owners' files).** Gc.hx states the invariant:
each collection zeroes [rt_sp, rt_sp_hw), so a slot above rt_sp holds 0
or a reference stored since the last collection. hxmc's pushes raise
rt_sp_hw. jit2's code never does. It sets rt_sp to its frame's top before
helpers and calls (Jit.hx: helper, callJs, mkexit, the IC probe; also
Graph.hx and Base.hx's templates), and it never zeroes a frame. So deep
frames written since a collection, then popped, keep references that the
next collection (with hw at the shallower rt_sp) neither scans nor
zeroes. A later frame at those words that reaches a helper before
storing them has the stale words scanned as roots. I tried a local
patch: Rt.hx exports rt_sp_hw's address like rt_sp's, and every rt_sp
store in Jit.hx and Graph.hx also raises rt_sp_hw, on a cold path. One
binary, the raise switched by an environment variable, with a dummy
variable of the same length as the control, `setarch -R`. richards
crashed at nursery sizes 23 and 24 (G, the h4, h12 and h20 wrappers),
at 7, 9, 11, 13, 15, 25 and 33 (F), and at 35 (no flags). With the raise
there were 0 crashes in the same 250 runs. raytrace crashed in neither.
The cost, done at every helper call: steady Ir +2.8-3.9% (deltablue
115.93 -> 120.49, richards 80.52 -> 83.41). Raising rt_sp_hw once per
function entry, to fp plus the frame's words and its calls' frames,
should cost less. Base.hx's templates need the same. The patch is
`$SCR/wa/hwfix-proposal.patch`. For the user and the runtime's owner:
this is a memory-safety fix to the collector contract, not mine to land.
(Then cleared by the lead and landed as A9, raising rt_sp_hw at frame entry.)

### A9: rt_sp_hw raised at every compiled frame's entry (the collector's invariant)

This restores the invariant in hxmc's Gc.hx that A8b found broken: each
collection zeroes [rt_sp, rt_sp_hw), so every word at or above rt_sp_hw
is 0. That holds only if every writer raises rt_sp_hw before it writes.
hxmc's pushes do (MirWriter.raiseHw). jit2's code now does too.
`Jit.raiseHw` raises rt_sp_hw on a cold path to the frame's whole extent:
fp plus the stack check's (frameWords + 64 + stackExtra) words, which
already bounds what the frame, its calls' outgoing frames and its inlined
bodies write. The raise sits at the entry of every compiled frame:
Jit.build, Graph.hx's entry and Base.hx's prologue. It comes right after
the stack check, so OSR and resume entries (any-pc baseline resume
included) pass it too. The stores of rt_sp at helpers, exits, the IC probe
and callJs all lie within that extent and need nothing more. The runtime's
frames are covered as follows. `Lib.callFn` and `callTop` write a callee's
arguments with rt_sp raised over them, and nothing allocates before the
callee's entry, or before a hxmc push (the lazy compile, jit2_exit), raises
rt_sp_hw over them. Exits write within the frame that was raised. Rt.hx
exports rt_sp_hw's address, and Lib.hx registers the symbol.

Before and after, with `gcsweep.mjs` (`setarch -R`, RT_MINOR_KB 6..41, no
flags, F, G and G `--field-reps`). The first binary is HEAD without the
raise, the second with it:
- test `gcrichards.js` (the richards found crashing): 37/144 crashed,
  then 0/144.
- new test `gcleafdeep.js` (deep frames of references, a collection while
  shallow, then as deep a recursion whose frames keep numbers in registers
  and allocate before writing their words; RT_MINOR_KB 4..40): 136/148
  crashed, then 0/148. In the suite it fails 16 of 44 lanes without the
  raise.

A8b's same-binary experiment (raising at every rt_sp store): 8/250 crashed,
then 0/250. Steady Ir cost of the entry raise, G: deltablue
115.93 -> 117.54 (+1.4%), richards 80.52 -> 81.61 (+1.4%), raytrace
15.24 -> 15.27, nbody and matmul unchanged. With `--field-reps`: raytrace
10.96 -> 11.51 (+5%: its calls are a larger share of fast code), deltablue
117.41 -> 119.02, richards 68.20 -> 69.28. Raising at every rt_sp store had
cost 3-4% under G. All lanes 3476/0.

**A9b: one test at entry.** rt_sp_hw never exceeds the stack limit: jit2
raises it only after the limit's test, and hxmc's frames stay within the
shadow stack. So the hot path now tests only whether the frame's extent is
within rt_sp_hw. Past it, the cold path tests the limit (RangeError) and
raises rt_sp_hw (`Jit.entryCheck`; Base.hx the same). Steady Ir against
before A9, G: deltablue 115.93 -> 115.96, richards 80.52 -> 80.89,
raytrace 15.24 -> 15.25. With `--field-reps`: deltablue 117.41 -> 117.43,
richards 68.20 -> 68.56, raytrace 10.96 -> 11.49. The JIT code accounts
for only 0.1M of raytrace's +0.5M; the rest is in the runtime, not
located. Deep recursion still throws RangeError. gcsweep 0/288, all lanes
3564/0.

### Held-out programs (run once, 02:40, not tuned against)

The 9 programs in bench/programs, wall seconds of the whole process (min of
5, taskset -c 0,1, outputs checked against node: all equal). The two
binaries are 6b4da79 (built from node_modules' hxmc) and HEAD 704e7139a
(hxmc-m, patches 0001-0006). HEAD carries every worker's changes since
6b4, not only E32's.

| program | G 6b4 | G HEAD | F 6b4 | F HEAD |
|---|---|---|---|---|
| json_roundtrip | 0.105 | **0.137 (+30%)** | 0.235 | **0.262 (+11%)** |
| raytracer | 1.060 | 0.361 (-66%) | 1.240 | 1.193 |
| expr_parser | 0.240 | **0.304 (+27%)** | 0.825 | **1.040 (+26%)** |
| linalg_fft | 0.280 | 0.237 | 1.364 | 1.443 (+6%) |
| pathfind | 0.288 | 0.248 | 1.080 | 1.036 |
| automata | 0.269 | 0.236 | 0.316 | 0.312 |
| text_stats | 0.439 | 0.410 | 0.641 | **0.722 (+13%)** |
| query_engine | 0.264 | 0.215 | 0.572 | **0.652 (+14%)** |
| bytecode_vm | 3.626 | **4.989 (+38%)** | 5.662 | 5.409 |

**The gate (no program more than 10% slower) fails.** Under G it fails
for json_roundtrip, expr_parser and bytecode_vm. Under F it fails for
json_roundtrip, expr_parser, text_stats and query_engine. These are
whole-process times, so they include compilation. The slowdowns are not
attributed: attributing them would mean running the held-out set again,
per worker and per flag, which this protocol does not allow. The F
slowdowns cannot come from E32's `--graph`-only passes. They point to
code shared by both configurations (A9's entry test, other workers'
changes, or the hxmc build).

Kernels at HEAD (G, steady ms, `q.py` median of 3; compile ms; code KB):
matmul 0.73/12/58, nbody 1.53/50/199, raytrace 0.93/52/196, deltablue
5.81/90/226, richards 4.00/65/237. MIR per op (`JIT2_MIR_OPS`, the top op
by share): nbody call_constructor 29%, raytrace call_method 36%,
deltablue call_method 25%, richards call_constructor 31%, matmul
cmp_loc_loc_jump 14%. Code KB per function (opt compiles): nbody
benchNbody 113; raytrace intersect 83, benchRaytrace 40; deltablue
benchDeltaBlue 77, extractPlan 20; richards benchRichards 73.

## E33: field representations, number boxing, the backend (worker B)

### B0: one place for field accesses, and the cost ledger

Every inline field access of compiled code now goes through `fieldLoad(o,
off, sw)` and `fieldStore(o, off, v, k, sw)` (Jit.hx), with `fieldValue`
(the word a store writes, or a branch to the miss path before anything is
stored) and `fieldEntryCheck` (generic code's check of a write cache
entry). No behavior change: MIR instruction counts and code bytes of the
four kernels, and callgrind Ir per unit, identical to 6b4da79; all lanes
pass.

Ledger, nbody under G (flags of E31 plus `--graph`), callgrind Ir per pair
(`b/nb_{10,30}.js`, 20 runs of 60k pairs in the difference): **568 Ir per
pair**; 475 instructions in the pair body proper, counted from the hot asm
(each run 1.8M times):

| item | count per pair | instructions |
|---|---|---|
| int-or-double decode of a field (number check, `cvtsi2sd`, `cmovae`, spilled constants) | 18 | 251 |
| NaN canonicalizing box of a stored double (`ucomisd; setne; setp; or; cmovne`) | 6 | 66 |
| movabs (all, overlapping the above) | 67 | 67 |
| int overflow checks | 0 in the body (2 per inner iteration in the j loop) | |
| layout guards (layout table compares) | 5 | ~70 |

mm2d 64.4 Ir per iteration, mmflat 123.7.

### B1: field representations (`--field-reps`, off by default)

Per shape, per property (inline or in the overflow array), a representation
in Obj.Shape: SMI (int words only), DBL (numbers, always as double words,
ints converted), TAGGED (anything); part of the layout's key. Prototypes and
dictionaries are TAGGED. A property's first value chooses it; a store that
does not fit widens it, never in place: the shape that added the property is
replaced (`widen`), it and its descendants deprecated, the parent's
transition redirected; the storing object migrates at once (`Obj.current`,
SMI fields converted to doubles), the others when the runtime next touches
them (setProp, putIc, a read miss, and `jit2_ic_write`/`jit2_ic_read` hits on
a deprecated shape, which now go to the lookup). Writers: `Obj.setProp`,
`jit2_put_ic` (its entry filled after the write, word 24 set where the
field has a representation), `jit2_ic_write` (checks and converts by word
24), compiled code's `fieldValue` (under the layout guard: an INT or NUM
converted to a double word for DBL, a WORD tested and converted, else the
miss path, before anything is stored) and generic compiled code
(`fieldEntryCheck`: an entry with word 24 set goes to the runtime). Under a
layout guard a DBL load is `sub; movq` (pushed as NUM), a SMI load a
truncate (INT); a number field's store skips the write barrier.

Not testable in jit2 (unsupported there): delete, defineProperty,
accessors, Map/Set. test/fieldrep.js covers the rest against node (printing,
JSON, ===/==, switch, array index and key use, Object.keys and for-in after
migration, prototypes and shadowing, -0 and NaN written by the runtime and
by compiled code, widening to strings/objects/undefined, 200 objects
migrating while compiled code runs, overflow properties). Lanes fr0 and
gcfr added; all lanes also pass with `--field-reps` added to every lane
(1980/1980 each, at 15f97cb + this).

Measured at 15f97cb (A0) + B1, G = E31's flags plus `--graph`:

| | G | G --field-reps |
|---|---|---|
| nbody Ir per pair (callgrind difference) | 708.5 | 436.4 (-272) |
| nbody pair body, hot asm instructions | 475 | 255 |
| int-or-double decodes per pair | 18 | 0 |
| movabs per pair (body) | 67 | 12 |
| NaN boxes per pair | 6 | 6 |
| nbody steady ms (two pinned runs) | 1.81 / 1.80 | 1.44 / 1.16 |
| raytrace | 1.49 / 1.65 | 1.12 / 1.56 |
| deltablue | 12.5 / 12.5 | 12.4 / 12.3 |
| matmul | 0.75 / 0.68 | 0.94 / 0.69 (no fields: noise) |

Before A0, DeltaBlue under --field-reps was 14% slower: SMI fields made
`this.direction === FORWARD` an INT against a WORD, whose empty cell exited
1.7M times per run into a memoized baseline; A0's exits that learn removed
it (lazyExits 26). nbody's gate (no select on field loads, at least 60 Ir
per pair less, steady at most 1.7 ms) holds; raytrace and DeltaBlue are not
worse. Left off by default (making it the default is not tonight's call).
The `mass` property is past nbody's 6 inline words: overflow properties have
representations too, worth 6 decodes per pair.

### B2: 64-bit constants from .rodata, an exact 4-instruction NaN box (hxmc patch 0004)

hxmc's x64 isel (patch 0004, no jit2 change): a 64-bit constant no
immediate holds, used by add/sub/and/or/xor or a comparison, is a
RIP-relative memory operand from .rodata (`add r, [rip+K]`, `cmp r,
[rip+K]`) and is not materialized where every use takes it; a select of
such a constant is `cmovcc r, [rip+K]`. A double made from a word less a
64-bit constant (jit2's unbox of a number, `BitsToF(w - DBL_OFF)`), the
word's only use, is `movq`/`movsd` (the load straight into xmm) then
`paddq xmm, [rip+K]`. `x != x` (and `x == x`) under a select is the parity
flag alone. So `box(NUM)`, unchanged in jit2 (`select(v != v, NAN_WORD,
bits + DBL_OFF)`), is now `movq r, x; add r, [rip+DBL_OFF]; ucomisd x, x;
cmovp r, [rip+NAN]`: every NaN still becomes the canonical word, exactly as
before (the parity flag is set iff the comparison is unordered, iff x is
NaN). A double field's load is `movsd; paddq` (was `movabs; add [mem];
movq`). One bug found on the way: Emit's flag-liveness peephole (a `mov r,
0` turned into `xor`, an add into lea, where flags are dead) must count the
new cmov-from-memory as a flags reader; without it tierfinally.js computed
NaN in the be0/ba0/lf0 lanes.

a64 not changed: its 64-bit constants are movz/movk sequences, and a literal
pool is a separate piece of work.

| | B1 (f24bf9c) | + patch 0004 |
|---|---|---|
| nbody G --field-reps, Ir per pair | 436.4 | 232.8 |
| nbody G (no field reps), Ir per pair | 708.5 | 441.4 |
| nbody pair body, hot instructions (--field-reps) | 255 | 193 |
| movabs in the pair body | 12 | 0 |
| NaN box, instructions | 10-11 | 4 (movq, add, ucomisd, cmovp) |
| mm2d Ir per iteration | 64.4 | 59.3 |
| mmflat Ir per iteration | 123.7 | 117.5 |

Gates: movabs per pair -100% (gate -70%), NaN box 3 instructions besides the
movq any box needs (gate 3), nbody -204 Ir (gate -40); mm2d 59.3 misses the
58 gate: its loop keeps a 10-instruction int-or-double decode per element
(the elements are boxed words, half of them ints), which is element kinds'
work, not constants'. All jit2 lanes pass (1980), also with --field-reps on
every lane; helder-js's tests (apps/js/test.mjs, every tier) pass with the
patched hxmc (89/89). The shared node_modules copy is not patched: this
session may not edit node_modules (build with HXMC_SRC, or apply 0004 and
0005 there by hand). `bun run test` builds the unit binary with the
prebuilt compiler and cannot run it here (libEGL.so.1 missing), the same
failure as at the base commit; it does not build from HXMC_SRC, so it says
nothing about this patch either way.

### B2b: AVX three-operand double arithmetic (hxmc patch 0005, on where the CPU has it)

Patch 0005: x64 VEX encodings (`Asm.vex`, the 3-byte C4 prefix; ModRM shared
with the legacy encoder) of addsd/subsd/mulsd/divsd with a register, memory
or constant operand, and of xorpd/andpd for negation and absolute value.
With `Isel.avx` set the isel emits `d <- a op c` with d not a source, so the
register allocator no longer copies `a` into d first. `Isel.avx` is off by
default (code hxmc compiles ahead of time keeps running on any x86-64);
jit2 sets it at startup only where the processor that runs it reports AVX
and OSXSAVE (CPUID.1:ECX bits 28, 27) and the OS saves XMM and YMM state
(XGETBV(0) bits 1-2), by a 44-byte probe run once (`Lib.hasAvx`);
`--no-avx` keeps SSE. Only 128-bit VEX forms are emitted, which zero the
upper YMM halves and never dirty them, so mixing them with the remaining
legacy SSE (loads, stores, conversions, ucomisd) costs no transition and
needs no vzeroupper.

Measured at e9359de + 0005 (callgrind; times two pinned runs, noise ±15%):

| | SSE (`--no-avx`) | AVX |
|---|---|---|
| Ideal advance rep, Ir per call (10 pairs) | 1552 | 1472 (-5.2%) |
| Ideal advance rep, pair instructions (hot asm) | 111, 8 movapd | 103, 0 movapd |
| Ideal advance js, Ir per call | 3256 | 3176 (-2.5%) |
| Ideal multiply rep / js, Ir per iteration | 26.3 / 46.3 | 25.3 / 45.3 |
| nbody G --field-reps, Ir per pair | 203.8 | 199.6 (-2%) |
| nbody G, Ir per pair | 413.7 | 409.7 |
| mm2d / mmflat, Ir per iteration | 59.3 / 117.5 | 57.3 / 115.5 |
| nbody G --field-reps ms | 0.76 / 0.73 | 0.83 / 0.74 |
| raytrace G --field-reps ms | 1.15 / 1.03 | 0.94 / 1.02 |

As gcc predicted (4-7% Ir there): the 8 copies per pair go, -5% Ir on the
ideal pair, -2-3% on jit2's own code, and no time difference this host can
see. Outputs identical (Ideal md5s against node; all jit2 lanes, 2016,
with AVX and with `--no-avx`); helder-js's tests pass with the patch
(89/89: helder-js leaves `Isel.avx` off, so this checks the SSE path and
the shared ModRM encoder). The VEX path cannot be run on a processor
without AVX here; on one, `hasAvx` returns false and nothing changes.

### B3: int add/sub overflow tests as a branch on the overflow flag (hxmc patch 0006)

The plan had `AddOvf`/`SubOvf`/`MulOvf` as new MIR ops. They were not added.
A branch op that yields a value would reach hxmc's GVN, LICM and every
pass that walks values, which is the kill condition. Patch 0006 does the
same thing in the x64 isel instead, with no MIR change. A 32-bit `t = a + b`
whose overflow test is jit2's `(a ^ t) & (b ^ t) >= 0` (for a sub, `(a ^ b) &
(a ^ t)`) is matched when all of these hold: each value of the test is used
only by the next, the test is branched on right away, and nothing but
constants lies between the add and the branch. That sequence is emitted as
`add` (never `lea`) followed by `jno`. The xors, the and and the test are
not emitted. Flags are safe from add to branch. Constants made there use
`mov`, not `xor` ("flags may be live"). Emit's lea and xor rewrite already
treats flags as live from a jcc back to the add. `Isel.ovf` (on by default)
turns the match off.

B3b, products: jit2's `w = sext a * sext b` (64 bits), `t = trunc w`,
branched on `sext t == w`, is emitted as a 32-bit `imul` (or `imul` by a
32-bit constant) then `jno`. imul sets OF exactly when the signed product
does not fit in 32 bits, so the match is exact. w, the test, and each
factor's sext used only by w are not emitted. Factors loaded straight into
their sext (a memory operand) are left alone. The -0 test is separate
(it reads t) and unchanged. In ovfflag.js under G: 12 32-bit imuls where
there were 7, 62 jo/jno where there were 57. A hash loop
(`h = (h * 31 + a[i & 15]) | 0`) goes from 38.9 to 35.9 Ir per iteration.
On programs/ under G (B3 then B3b), every program is within ±0.02% except
raytracer at +0.3% (+8.9M). That difference is all in the minor GC
(drainMinor +3.9M, minorCompact +4.4M, from a symbols build), a shift in
when collections fall. The JIT code's Ir is the same (231.43M). The isel
looks up its maps only in functions where something matched, and makes no
maps otherwise.

jit2 does not reference `Isel.ovf`, so builds against an hxmc
without 0006 still work, just without the match. a64 is unchanged.

Not done:
- Adds of a constant: `cmp; jcc` plus a `lea` is no longer than `mov; add; jo`.
- mmflat's -15 Ir gate is moot: since B4 its inner loop has no overflow
  test left (range facts), at 14.4 Ir per iteration.

Total Ir per program under G, 0006 off then on (callgrind, programs/):

| program | off | on |
|---|---|---|
| automata | 3977.7M | 3804.2M (-4.36%) |
| json_roundtrip | 974.8M | 966.4M (-0.86%) |
| pathfind | 3382.8M | 3367.1M (-0.46%) |
| raytracer | 3193.2M | 3184.7M (-0.27%) |
| text_stats | 4812.7M | 4805.3M (-0.15%) |
| bytecode_vm, expr_parser, linalg_fft, query_engine | | within -0.06% |

No program is worse. (A/B was run with a temporary `--no-ovf-flag` switch,
since removed; the committed binary is the same code with the match on.)

Outputs: apps/jit2/test/ovfflag.js covers adds, subs and products at
±2^31, products near 2^31 (46341, 65536), (-1)*0 and 0*(-1), hash loops,
loops that overflow into doubles, and accumulators. apps/jit2/test/ovffuzz.js
runs seeded random int32 operands (edges likely) through adds, subs and
products, in a function and a loop, whose code has 2-11 jo/jno each. It
matches node under the default flags, G, --tiers, G --dbl-arrays
--field-reps and G --deopt-limit=1, with RT_MINOR_KB=16. It matches node under the
default flags, G, --tiers and G --dbl-arrays --field-reps. All jit2 lanes
pass (3344/3344, also with --dbl-arrays on every lane). helder-js's tests pass with 0006, which is on
there too (89/89).

### B4: raw doubles, the design (packed double arrays first, then double fields)

The rules this keeps, unchanged: the collector never sees a raw double where
it scans words, and no runtime path reads a raw slot as a tagged word; a raw
double becomes a word only through the canonicalizing box (`box(NUM)`, or
`ofNum` in the runtime), so every NaN word stays NAN_WORD; stores into raw
storage keep normalizing NaN (a NaN is stored as the canonical NaN's bits);
no barrier elision (a store of a word still takes the barrier; a raw store
has no reference to record); no derived pointer (an elements or overflow
array's address) held across a call that can collect.

**Where raw doubles live.** Packed double arrays: the elements are a separate
array of hxmc's type 22 (NativeArray storage of AK_F64: `naType(AK_F64)`,
allocated by `Mem.allocArray(22, n, n)`, zeroed). Types 16 to 23 are raw
arrays to the collector by their type alone (`Types.kindOfWord`: K_RAW, never
scanned, copied as bytes), the same storage a `haxe.ds.Vector<Float>` has,
so the collector learns nothing new: nothing in hxmc changes. The array
object itself stays a words object (type 25): its word 2 points to the
storage, a reference like any other. Its header's element count (-4) is the
capacity, as for a words array, so compiled code's room check is unchanged.
Double fields (later): not in-object raw words (the collector scans type 25
objects' every slot, and a per-layout pointer map would be an hxmc change);
the candidate is the same separate raw storage for a layout's double
fields, or keeping DBL fields as boxed double words as now (B1), whose only
remaining cost is the 2-instruction unbox and the 4-instruction box.

**How the kind is known.** Two array shapes: `Obj.arrayRoot` (words
elements, as now) and `Obj.arrayDblRoot` (raw double elements, packed: no
holes). Invariant, checked in the stress lanes: an array's shape is
arrayDblRoot iff its elements are type 22, and such an array has no named
properties and is no prototype. Every compiled fast path on elements is
guarded by `shapeTest(arrayRoot)` (Jit getElem/putElem/push/pop, the loop
versions, Ideal), so existing code never reads a double array's storage:
it takes the helpers.

**Transitions.** Into doubles, only in the runtime (`Obj.setElem`): an array
of shape arrayRoot and length 0 whose first element stored is a double's word
(a number not held as an int) gets type-22 storage and arrayDblRoot (V8's
first store, without its SMI kind: an array of ints stays words, so int
arrays and indices are untouched). A literal `[]`'s storage has room 0, so its
first push always reaches the runtime. Out of doubles (`Obj.generalize`, one
way, never back): storing a non-number, making a hole (a store past the
length, `length` grown, delete), adding a named property (`setProp`), use as a
prototype (`makeProto`), and every runtime reader that does not know the kind:
`Obj.elems` (the only way the runtime reads the storage word) generalizes
first, so slice, sort, join, indexOf, apply, spread, JSON, for-in and the rest
stay exactly as they are and see words. Generalizing boxes each element with
`ofNum` (canonical NaN) into a new words storage and sets the shape to
arrayRoot; it allocates, so it runs only in the runtime, where the array is a
held `W`, and compiled code's facts are already cleared by any helper call.
`Shape.add` refuses arrayDblRoot outright (an internal error, not a silent
corruption) should a path ever reach it.

**Readers.** Runtime: `Obj.elem` (get_elem, pop, rest, ...) reads the double
and returns `ofNum` of it; `Obj.setElem` (put_elem, push) stores
`toNum(v)` with NaN normalized; `setLength` shrinking only changes the
length. Compiled (`--dbl-arrays`, optimized tier with miss exits): an
element site has a cell; until it meets a double array the code is as
before, and meeting one is an exit that sets the cell's bit 2. Compiled
again, a site that met only double arrays tests arrayDblRoot and pushes the
element unboxed (K.NUM, `movsd`); any other array there exits (bit 1) and
the site is compiled for both kinds, a double array's element then boxed
(canonical NaN). A store of a number into a site that met a double array
tests arrayDblRoot first and stores the double (ints converted, NaN
normalized: `ucomisd; cmovp` of the canonical NaN's bits), in the length or
at its end where the storage has room, without a barrier (no reference is
stored, and the collector never scans the storage). The flag also gates the
runtime transition: without it `isDbl` compares with 0, no shape's word,
and no double array is ever made.

**Two premises of --loop-facts the flag breaks, and a bug found on the way.**
A loop's entry proof (arrayVers 3) tests its array locals for arrayRoot and
exits if one is not; with double arrays an array local may be of either
kind, and each such loop would exit once and lose its proof, so the flag
turns the proof off (the body's own shape tests remain, hoisted by Guards
where the loop has no call). And enter()'s claim that a proved array local
the loop does not assign stays arrayRoot in all the loop's versions, across
calls, no longer holds: the first element pushed into an empty proved array,
in a call in the loop, can make it double. The flag turns the claim off.
The bug: the claim also covered a loop that an exit's state resumes inside
(an OSR entry at an inner loop's header), whose entry proof that path never
ran, so an object that is no array was read as one: word 2 as an elements
pointer, word 3 as a length (test/loopfacts_osr.js: a segmentation fault at
b0 and at 8afbb53 under the lead's flags). Fixed for every configuration: no
claim for a loop the resumed state's pc is inside past its header. Found
because double arrays made it visible: raw doubles read as words, each
element off by 2^49 in its bits (0.5 read as 0.46875).

**Measured** (8afbb53 + this, G = the lead's flags; callgrind, Ir per inner
iteration; times val.py, 3 runs pinned, noise about 15%):

| | G | G --dbl-arrays |
|---|---|---|
| mm2d, Ir per iteration | 57.6 | 39.5 (-31%) |
| mmflat, Ir per iteration | 64.8 | 35.8 (-45%) |
| nbody, G --field-reps, Ir per pair | 199.3 | 197.9 |
| matmul (val.py, --field-reps) | 0.792 ms, 41% of V8 | 0.605 ms, 54% |
| nbody / raytrace / deltablue ms | 0.735 / 1.245 / 10.89 | 0.864 / 1.040 / 11.09 |
| compile ms matmul / deltablue | 12 / 61 | 25 / 92 |

mm2d now passes B2's 58 gate. The inner loop's element read is `movsd
xmm, [elems + k*8]` and the product a mulsd/addsd pair, no decode. The cost
is compile time: each element site that meets a double array exits once and
the function compiles again (3 more compiles in matmul), and nbody's and
deltablue's times are within noise (nbody's steady Ir is the same). Without
the flag nothing changes: MIR, Ir and code identical (nbody 409.5 and 199.3 Ir
per pair at b14 and with this).

Tests: dblarr.js (every way into and out of the kind: NaN, -0, infinities,
ints, non-numbers, holes, named properties, prototypes, the array builtins,
JSON, for-in, apply, rest, GC stress across 40 rounds of growing arrays, two
matrix kernels, a kernel whose array turns to words mid-loop, an empty
proved array made double in its loop) and loopfacts_osr.js. Lanes `da` (the
baseline), `da0` (G, deopt limit 1) and `gcda` (16 KB nursery, G,
--field-reps), all with JIT2_CHECK_DBL, which checks the invariant (shape
iff storage type) after every runtime change of an array. 2301 of 2301
pass; with --dbl-arrays added to every lane, 2301 of 2301.

**B4b: the loop entry proof with double arrays, stores without an exit.**
Turning the proof off cost mm2d the outer array's hoisted test (each `b[k]`
then tested ifObject, type and shape per iteration). The proof is back
under the flag, for an array local none of whose element ops in the loop
met a double array (each loop records, by local, its element ops' pcs);
where the proof meets a double array it marks all of that local's element
ops' cells at once and exits once (not a proof failure: the loop keeps its
proof for the other locals), so the next compile reads them unboxed. A
store into a double array no longer exits: the cold path stores it (and
marks the cell, so the next compile tests the double kind first). matmul
now compiles 3 times, as without the flag.

| (at 4da5089 + B4, G) | G | G --dbl-arrays (B4) | (B4b) |
|---|---|---|---|
| mm2d, Ir per iteration | 53.6 | 37.5 | 28.8 (-46%) |
| mmflat, Ir per iteration | 43.2 | 14.2 | 14.4 (-67%) |

mmflat's inner loop is now 13 instructions: two `movsd`/`vmulsd` element
reads, the k*n+j index (an imul A's ranges leave), the add and the loop
test. The two elements-pointer loads stay in the loop: hoisting them out of
a loop without calls would be allowed (no collection can move the storage
there), but Guards hoists guards, not loads; that is the next 2 of 13.

**B4c: double array literals; a fix to B4b.** An array literal whose first
element is a double's word and whose elements are all numbers is made a
double array (`Obj.literal`, the rule of the first store). This exposed a
bug in B4b, under --dbl-arrays only: outside the tiers' optimizing compile
(`--lazy=1`), an exit does not record its cell, so the proof's "met a
double array" exit, taken again in the region compiled for it, exited
again, recursively, until the stack ran out (builtinspec.js, lazy lane,
a crash in exitBody). That exit is now used only where exits learn into
cells (the same condition as the element sites'); elsewhere the proof fails
as before (noProof).

**B4d: the claim back, by a third array shape.** Turning off enter()'s
claim cost nbody 4% (199.3 -> 207.8 Ir per pair with the flag). Its premise
is restored instead: an empty array made by a literal `[]` or by a built-in
gets `Obj.arrayNewRoot` (words storage, a layout of its own), and only such
an array becomes double, at its first element; any other use makes it
arrayRoot (`Obj.settle`, which `elems`, `setLength`, `setProp` and
`makeProto` call). An arrayRoot array, which compiled code may have proved
one, therefore never becomes double, and the claim holds again under the
flag for every local the entry proved. Locals it does not prove are left out
of both the proof and the claim: those whose element ops met a double array,
and those the proof met as a new array (an exit for that local alone, by a
cell at the loop header; the loop keeps the proof of the others). Cells only
gain bits, so a later compile can only claim less. Compiled code never
recognizes arrayNewRoot: an empty new array's first push goes to the runtime
(as before: a literal `[]` has no room).

| (b26, G --field-reps) | without | --dbl-arrays |
|---|---|---|
| nbody, Ir per pair | 199.3 | 199.3 |
| mm2d / mmflat, Ir per iteration (G) | 53.6 / 43.2 | 28.8 / 14.4 |
| matmul, val.py | 0.766 ms | 0.472 ms |
| raytrace, total Ir | 336M | 366M (compile only: the JIT code's Ir is the same) |

Times on this host were too noisy tonight (raytrace from 1.05 to 3.1 ms
across runs of one binary) to say more than that matmul is 1.6x faster.

Times at 93fc3bb (val.py, G --field-reps, two runs of 3 and 5): matmul
0.746/0.752 ms without --dbl-arrays and 0.441/0.450 with it (44% to 74-75%
of V8). nbody was 0.74/0.75 against 0.84/0.84, and raytrace 0.63/0.74
against 1.14/1.66. Checked with fixed repetitions (300 or 200 calls instead
of the 20 ms samples):
- Steady Ir per raytrace call is the same (11.53M without, 11.51M with), and
  so is the JIT code's Ir. The extra Ir is compilation: the harness's
  `first` and `times` arrays become double arrays, and `bench` is compiled
  once more.
- Times over 8 alternating runs: raytrace median 0.79 ms without and 0.87
  with; nbody (6 runs) 0.97 and 1.00. The spreads overlap, from 0.68 to 1.27.
No cause was found for the time gap at equal Ir: there are no perf counters
here, and this may be code placement. That is one more reason
--dbl-arrays stays off by default.

For a default-on decision, at 663afa5 every lane passes with
`--dbl-arrays --field-reps` added and JIT2_CHECK_DBL set (3476/3476), and
again with RT_MINOR_KB=16 on top (3476/3476).

Where --dbl-arrays costs compile and code (deltablue, G --field-reps,
--stats): about the same number of compiles (58, against 57 without), but
mirIns 45.9K -> 52.9K and code 229 -> 257 KB, because polySites goes from
21 to 49. A `[]` starts as arrayNewRoot and takes its own shape at its first
store, so a property read on arrays (`a.push`) records the new shape and
then arrayRoot's (or arrayDblRoot's), and becomes polymorphic. Dropping the
new shape's cache entry would make each new array's first `push` miss,
which exits under --miss-exits, so that was not done. Two fixes, neither
tried: the element kind kept in the elements buffer's type (22 or 25)
instead of the shape, at the cost of one more load in element fast paths;
or property caches that treat the three array shapes as one, since their
properties are the same.

Soak at 663afa5: dblfuzz.js and ovffuzz.js with 25 seeds each, under the
default flags, --dbl-arrays, G --dbl-arrays --field-reps and G --dbl-arrays
--deopt-limit=1, all with JIT2_CHECK_DBL and RT_MINOR_KB=16: 200 runs,
every output equal to node's.

Not done, next: double fields as raw storage (above: a separate raw
buffer per object, or staying with B1's boxed DBL words); holey double
arrays (a hole NaN pattern; today a hole makes words); hoisting the
elements-pointer loads out of call-free loops.
The flag stays off by default: turning it on is the user's call.

### For the user: two safety proposals (written, not implemented)

**P1, NaN canonicalization.** Every double that becomes a word is boxed as
`bits + 2^49`, any NaN replaced by NAN_WORD (B2: `movq; add; ucomisd;
cmovp`, the last two the canonicalization), and every store into raw
double storage normalizes NaN (B4). This is a memory-safety guarantee, not
a nicety: a NaN whose bits are 0xFFFE... becomes, plus 2^49, a word below
2^48 (a reference to the collector), and 0xFFFD... a word under INT_TAG (an
int). The x86 default NaN (0xFFF8...) is harmless, and arithmetic only
propagates an operand's payload, so removing the canonicalization would be
exact only if no NaN with another payload can ever enter: every source
audited (number parsing, Math, JSON, string-to-number, and any future typed
array, DataView or wasm memory read) and the invariant checked
independently, as the user asked. Saving: 2 instructions per box (nbody: 6
boxes per pair, 12 of 193 instructions, about 6%). Alternative that keeps
the guarantee: canonicalize at those sources and at raw-storage loads
instead of at every box, which needs the same audit. Recommendation: keep it;
revisit only with typed arrays, when the sources are known.

**P2, write barrier elision.** Every store of a word that may be a
reference into an object runs the generational check (3 range compares and
the old value's load, about 8 instructions, the slow call only for
old-to-young). Exact candidates: (a) a store into an object allocated in the
same compiled region with no collecting call between (the object is young,
so no old-to-young edge can arise; only if hxmc never allocates such an
object directly in the old space, large objects included: to be checked in
its allocator), as V8 does for initializing stores;
(b) a store of the value the field already holds. (a) would matter for
constructor-heavy code (raytrace's vectors, deltablue's constraints); not
measured. Each is a change to what the collector may assume, so it is the
user's decision; the current code elides only for values known not to be
references (numbers, booleans), and B4's raw stores, which store no
reference into storage the collector never scans.

## E34: the ceiling: ideal MIR for matmul and nbody against V8

Hand-built MIR (Ideal.hx, `JIT2_IDEAL=multiply|advance`, variants js / dbl /
rep / floor) through the same hxmc backend, the same loops in C on the same
word layout (bench/ceiling), V8's asm. Full numbers and method:
notes/CEILING-E34.md. Ir per matmul inner iteration: jit2 64.9, ideal 51.4,
same semantics under gcc 34.3, with element representation 23.3, V8 ~21
instructions. nbody per step: jit2 5568 Ir, ideal 4164, gcc 2966, with field
representation 1748 (116 ns against V8's 64). Frontend overhead is 21-25% of
loop instructions but ~35x code and compile time; the backend is 22-33%;
int-or-double words 32-41%; DBL_OFF encoding 22-33%. Ceiling with today's
representation and field reps: matmul at V8, nbody ~57%. Raw double fields
(GC by layout) and canonicalizing NaN only where payloads enter would pass
V8 on nbody: both are user decisions, not implemented.


## E35: Graph.hx, a feedback-driven SSA optimizer (`--graph2`, worker C)

### C1: phase 1, loops and numbers, elements, fields, calls

Graph.hx compiles a function's optimizing compiles in two passes:

1. Abstract interpretation over the bytecode, repeated until the loop
   header kinds stop changing.
2. One emit into hxmc MIR, with one value and one kind per slot.

Guards come from Base's outcome cells, header cells and ICs. Exits use
per-exit stubs and tails shared per locals state; the baseline resumes at
the exiting pc. It returns null on anything it does not handle, and the
walker compiles instead. Hook: two lines in `Jit.compile` next to the
JIT2_IDEAL hook; `--graph2` in Main.hx. Design and full numbers:
notes/GRAPH-E35.md.

| G + `--graph2` vs G vs ideal js (E34) | graph2 | G | ideal js |
|---|---|---|---|
| multiply steady Ir per call (mmw) | 12.02M | 14.08M | 11.87M |
| advance steady Ir per call (dnbw) | 2924 | 4158 | 3176 |
| multiply MIR / bytes (steady compile) | 564 / 2080 | 1075 / 3824 | 200 / 816 |
| advance MIR / bytes (OSR 26) | 1334 / 5360 | 2617 / 9920 | 502 / 2160 |
| compile ms, each | 0-3 | 0-4 | 0 |

Against the go criteria:

- steady Ir: passes (+1.3% and -8% against ideal).
- compile time: passes (≤3 ms).
- outputs: equal to node on the ceilw kernels and on perf-out/w/*_hoist.js.
- MIR and bytes: fail (multiply 2.8x / 2.5x against ≤1.5x; advance
  2.7x / 2.5x against ≤2x). About half of each compile is exit tails and
  the second (normal) entry.

Two changes made most of the Ir difference:

- A refinement whose cell saw only doubles tests the double range alone,
  and the test's subtraction is the decode (multiply -19%).
- A header slot that the entry brings as a word, and that no baseline back
  edge recorded, is made what the loop's own back edges bring, checked once
  in the preheader (advance -3%).

Fallback over apps/jit2/test: 260 built, 199 returned null (43%; polymorphic
reads, numbers mixed with others, element misses, generic length, and ops
not yet handled).

Tests:

- New: `test/graph2loops.js`, `graph2elems.js`, `graph2fields.js`. They
  cover loops, OSR entry, int overflow to double, holes and out-of-bounds,
  layouts and kinds that change mid-loop, a replaced builtin, and exits at
  each supported op kind.
- New lanes `g2` and `gcg2` (RT_MINOR_KB=16, `--deopt-limit=1`).
- All lanes pass.

### C2: coverage and smaller exits

- Coverage:
  - Reads with 2-way caches: a layout test per way, and the values met in a
    phi, boxed where kinds differ.
  - Prototype reads, as the walker does them: shape, epoch, holder from the
    cache entry.
  - `this`, `{}`, array literals, `inc`/`dec` and their post forms.
  - Operators on values that are not both numbers, through the runtime's
    `jit2_binary` and `jit2_strict_eq`. A value whose cell saw numbers and
    other values, or that sits at a no-speculation pc, is left a word for
    these.
  - `===` with a boolean, `null` or `undefined` as a word compare.
  - Loose `==` of two numbers is treated as `===`.
- A back edge to a header the compile never reached (its way in exits; the
  entry was OSR into an inner loop) is now an exit with learned=4. The loop
  continues in code compiled for an entry at that header.
- Smaller exits:
  - The locals' tails are keyed by kinds, and values that differ meet in
    phis.
  - A tail boxes each value once, with constants made once.
  - Constants repeated within a block are shared.

Results:

- Fallback over apps/jit2/test: 346 built, 148 null (30%, from 43%). Top
  reasons: generic length 24, define_field 17, element misses 17,
  polymorphic prototype/string reads 15, constructors 10.
- `*_hoist.js`: matmul built 7 (1 bail, to_string); nbody 3
  (call_constructor 4); richards 18. Outputs equal node.
- multiply 527 MIR / 2016 B; advance 1191 / 5136. Ir unchanged.
- Tests: new `graph2poly.js` and `graph2generic.js`.

### C3: element misses, define_field, typeof, generic length

- An element read whose miss cell is set (or whose index is no int) is
  inline where it can be (packed array, in bounds, no hole). Otherwise it
  calls the runtime's `jit2_get_elem`. The two ways meet in phis, including
  the slots the call reloaded, and no facts survive the merge (`withSlow`).
  Writes in that case go to `jit2_put_elem`.
- Also handled now:
  - define_field (object literals) through the write cache;
  - typeof through `jit2_typeof`;
  - a generic `length` inline for arrays and strings, any other receiver an
    exit.
- Fallback over apps/jit2/test: 461 built, 74 null (14%, from 30%). Top
  reasons: polymorphic prototype/string reads 18, call_constructor 10,
  string properties 10, fclosure 8, try/catch 6, cells and var refs 10.
- Kernels unchanged (multiply 527 MIR, steady Ir 12.03M; advance 2924).
- Test: new `graph2miss.js`.

### C4: one last exit tail, constants once per function

- The locals that the exit tails share (same kind) are stored once, in one
  last tail, which also does the jit2_exit call. The values meet in phis
  there. A local that is dead in a few of the tails is still stored by
  this last tail where that pays: a constant of its kind is passed for it,
  since a dead slot's word is never read.
- Constants are made once per function, in its entry block. Isel folds
  them into their uses as before, so code bytes and Ir are unchanged.
  `JIT2_GRAPH_BCONST` keeps them per block.
- A bug caught by the lanes while building this: the exit index of a tail
  whose preds bring phis was taken as uniform because a phi's `imm` reads 0.
  Now only constants count as uniform.

| | C3 | C4 | ideal js |
|---|---|---|---|
| multiply MIR / bytes | 527 / 2016 | 391 / 1728 | 200 / 816 |
| advance OSR 26 MIR / bytes | 1191 / 5136 | 776 / 4256 | 502 / 2160 |
| advance OSR 221 MIR / bytes | 1329 / 5824 | 878 / 4896 | |

Against the go criteria:

- advance meets ≤2x on MIR for both compiles (1.55x and 1.75x), and on
  bytes for OSR 26 (1.97x) but not for OSR 221 (2.27x).
- multiply misses ≤1.5x: 2.0x MIR, 2.1x bytes.
- All 58 graph2 compiles over the kernels and the hoist programs take
  ≤3 ms.
- Steady Ir is unchanged: 12.03M (ideal 11.87M) and 2924 (ideal 3176).
- Outputs equal node on all 76 perf-out/w programs.

### C5: reads reused within a block

- An own-field read that was already made in the same block reuses the
  first value. It stops doing so after a store to that offset through any
  object (so two names for the same object are safe), after a call (the
  facts lose a marker), or after a transition.
- A word that the block has already refined to a number or an object keeps
  that refinement.
- Both caches are cleared at every block and loop header.

Results:

- advance: 2924 -> 2644 Ir per call (ideal js 3176). OSR 26 is 702 MIR /
  3792 B; OSR 221 is 805 / 4432 (2.05x the ideal's bytes, against ≤2x).
- multiply is unchanged.
- Test: new `graph2alias.js` (one object under two names, another layout's
  field at the same offset, a call and a transition between reads).

### C6: one entry tail no longer blocks shared stores

- The common last tail stores a local once for every locals tail that has
  it with the same kind. The entry's tail has the arguments still as words,
  so on advance `nbody` and `dt` were boxed and stored in each of 12 tails.
- Now, when 3 or more tails agree on a local's kind, a tail that disagrees
  exits on its own (if that is at most a quarter of the tails), and the
  rest share the store.

Results:

- advance OSR 221: 805 -> 726 MIR, 4432 -> 4000 B (1.45x / 1.85x the ideal;
  meets ≤2x). OSR 26: 702 / 3792 -> 623 / 3344. multiply: 391 / 1728 ->
  389 / 1696.
- Steady Ir unchanged (cold code): 12.03M and 2644.
- Outputs equal node on all 76 perf-out/w programs.

### C7: new, instanceof, in and throw

- These ops now go through Graph, using the walker's own code for them
  (newThis, callJs, ctorResult; the jit2_in / jit2_instanceof helpers with
  the exception check; throwing).
- A `new` whose constructor the walker would inline (the site's cache names
  an inlinable function) makes Graph return null. With Graph calling the
  constructor instead, alloc3 went from 29-39 to 40-47 in three runs.

Results:

- apps/jit2/test: 505 built, 76 null (13%); C6 was 483 / 76.
- The kernels are unchanged.
- Compile time: richards' `benchRichards` setup loop (OSR 12) is now Graph's.
  It is 2519 MIR and takes 4-5 ms; the walker made 6626 MIR in 7 ms. This
  is the one compile over 3 ms on the hoist programs.
- All lanes passed with every constructor in Graph (2829, 0 failed),
  and again with the inlining bail.
- Test: new `graph2ctor.js`, covering:
  - a constructor that returns an object;
  - a site that sees a second class;
  - a throw caught by the caller;
  - `in` on own and inherited keys;
  - `instanceof` a non-function, which throws.
- Found, not fixed (runtime, not Graph): `"toString" in {}` is false in
  jit2 at every tier, where node says true; `"hasOwnProperty" in {}` is
  right.

### C8: stack slots stored once per stack prefix

- An exit with a stack used to box and store its stack slots in its own
  tail. Now each live stack slot has a tail keyed by the locals' kinds and
  the stack's kinds up to it. That tail stores the slot (values met in
  phis) and goes on to the one below, the last one to the locals' tail.
- On multiply, `s` sits under 1 to 4 other stack slots at different exits.
  It is now boxed once instead of at each of them.

Results:

- multiply OSR 50: 389 / 1696 -> 375 / 1568. That is 1.88x / 1.92x the
  ideal, against <=1.5x.
- advance: OSR 221 726 / 4000 -> 720 / 3568 (1.65x the ideal's bytes);
  OSR 26 623 / 3344 -> 628 / 3104.
- Steady Ir unchanged. All lanes: 2870 passed.
- What is left on multiply is entry code, not exits: an OSR entry of about
  150 B that loads and refines 10 slots, the normal entry's argument
  defaults (76 B), and about 470 B of exit code. Reaching 1.5x needs
  OSR-only compiles or stack-map exits, noted for later.

### C9: double arrays (--dbl-arrays)

With --graph2 --dbl-arrays, matmul ran the runtime's element read on
every access: the first shape miss had set the element-miss cell. Graph
now follows the walker's rules from E33-B4..B4d:

- Element read: where the site's cell (1019) met only double arrays, the
  code tests the double-array shape and the length, then loads the raw
  double as a number. Another array exits with bit 1. Both kinds met:
  Graph returns null. Otherwise the code reads a words array, and a double
  array there exits with bit 2 (where exits learn).
- Element write (cell 1018): a number goes into a double array in its
  length, or at its end where there is room, NaN normalized as the
  walker's dblStore (no barrier: raw doubles). Otherwise it is a words
  write, and a double array there exits with bit 2.
- Loop entry proofs:
  - unproved locals (met as double or new arrays) are left out, as the
    walker's;
  - when a double array fails the proof, the cells are told by one exit,
    and a new empty array by its own exit;
  - a local whose element ops met only double arrays is proved a double
    array at the entry, as long as nothing in the loop can change it (no
    kills).
- New lanes g2da and gcg2da: G --graph2 --dbl-arrays --field-reps, with
  JIT2_CHECK_DBL; the second with a 16 KB minor heap.

Results (Ir per call, ceilw/ird.sh):

| | walker G --dbl-arrays --field-reps | G --graph2 --dbl-arrays --field-reps |
|---|---|---|
| mmw (64^3 inner iterations) | 7.76M (29.6 per iteration) | 8.09M (30.9); C8: 169.7M |
| dnbw | 2054 | 1966 |

- All 76 perf-out/w programs and the kernels equal node with the three
  flags.

### C10: inlining behind --graph2-inline (off)

- `--graph2-inline` inlines a call where the walker would inline it: the
  site saw one callee, which is small and inlinable, and inlineRoom
  allows it.
  - The body is emitted by a walker of its own (Jit.inlineBody, as
    Jit.inlineCall does), guarded on the callee's code (W_FN), with the
    plain call as the slow path. The two meet as a slow path's do
    (withSlow: phis, facts cleared).
  - Exits inside the body are the walker's inlined exits (--graph turns
    on --inl-exits). Such an exit runs the callee on in its own baseline
    and comes back with the result, so the caller's compiled frame stays.
- New lane g2i: --graph2 --graph2-inline, deopt limit 1, 16 KB minor heap.
  All lanes: 3124 passed, 0 failed.
- `JIT2_GRAPH_NTH=k` (diagnosis) makes Graph build only the k-th function
  it is asked for.

Gate (steady per-iteration ms from the programs' __TIME__, last of 7
iterations, three runs each):

| program | walker G | G --graph2 | G --graph2 --graph2-inline |
|---|---|---|---|
| raytrace_hoist | 1.05 | 1.03-1.07 | 1.05-1.07 |
| deltablue_hoist | 5.6 | 13-15 | 12.1-12.4 |
| richards_hoist | 4.0 | 5.6 | 5.6-5.7 |
| alloc3 (whole run, ms) | 37-38 | 37 | 37 |

- The gate fails, so the flag stays off. It fails mostly because of
  --graph2 itself on object-heavy code, not inlining: deltablue is 2.3x
  slower and richards 1.4x.
  - By JIT2_GRAPH_NTH, the cost is in a few compiles: benchDeltaBlue's OSR
    loop (10.8 ms alone, against 5.6) and four small methods.
  - Their exits are few (13 taken), and the walker inlines no more into
    benchDeltaBlue than Graph does. So the steady code itself is slow.
  - Likely causes: polymorphic `plan[j].execute()` reads that went generic
    (jit2_ic_read, a C call each time, where the walker has versions), and
    2-way reads boxing their results.
  - Making Graph return null on generic reads gives 10.6 ms instead of 13;
    that is not enough, and not committed.
- Code and compile time (opt compiles over the whole run):
  - raytrace: 132.1 / 132.9 / 135.5 KB; 42 / 44 / 50 ms.
  - deltablue: 161.3 / 140.2 / 143.7 KB; 54 / 54 / 48 ms.

### C11: cells, closures and String.prototype reads

- These ops now use the walker's code for each:
  - cells: new_cell, new_cell_uninit, close_loc, get_cell(_check),
    put_cell / set_cell / put_cell_check;
  - var refs: get_var_ref(_check), put_var_ref / set_var_ref /
    put_var_ref_check;
  - closures: fclosure.
  - The TDZ checks throw, and stores go through storeWord (with the
    barrier).
- A String.prototype read, where the cache saw a string receiver, tests
  that the receiver is a string (a reference whose hxmc type is 16 or 17,
  as the generic length's test), then the epoch, then loads from the
  holder as a prototype read does. Any other receiver exits.
- apps/jit2/test (72 files): 580 built, 72 null (11%); C7 was 505 / 76.
  What is left: polymorphic prototype reads (27), inlinable constructors
  (12), catch (9), arguments objects (8), loops entered past their header
  (4), define_class (3), put_var (2).
- Tests: new `graph2cells.js` and `graph2str.js`.

### C12: --graph2-inline follows E32-A5

- Since E32-A5, Jit.inlineBody returns the body's exits, its baseline's
  result, as `outs` that are not joined. Graph's inlineCall now handles
  them as the walker's inlineCall does: it pushes the result and exits at
  the pc after the call (learned 5). Before this, those blocks were left
  without a terminator.
- graphexitsout.js equals node under --graph2 --graph2-inline. It was
  also run 12 times with a 16 KB minor heap, with no crash.
- All lanes: 3300 passed, 0 failed.
- Timing at this point is too noisy to compare: three runs of the same
  binary differ by up to 2x.

### C13: generic reads probed inline

- A read that went generic (fn.unspec) was a jit2_ic_read C call every
  time. Profiled with callgrind, that helper was 22% of deltablue's
  instructions under --graph2, against 1.8% under the walker.
- It is now the walker's genericRead, emitted by Graph as a slow path
  (withSlow):
  - the receiver's shape word (a string's sentinel for strings);
  - the site's entries probed inline, then jit2_ic_probe (no allocation,
    no throw);
  - a hit loads at the entry's offset, own or from the holder while the
    epoch holds;
  - otherwise jit2_get_ic.

Whole-run instructions (callgrind, G):

| program | walker | --graph2 C12 | --graph2 C13 | C13 + --graph2-inline |
|---|---|---|---|---|
| deltablue_hoist | 1409M | 2460M | 2137M | 2131M |
| richards_hoist | 996M | 994M | 943M | 989M |
| raytrace_hoist | 529M | 388M | 388M | 509M |
| alloc3 | 614M | 614M | 614M | 614M |

- deltablue is still 1.5x the walker. The cost is now in compiled code,
  a recursive function among the hottest, and in jit2_get_ic for sites
  with more shapes than entries, where the walker's versions specialize.
- Inlining still fails the gate (raytrace +31%, richards +5% against
  --graph2 alone), so it stays off.

## E36: Graph.hx continued (worker D)

Ir here is whole-run callgrind Ir under G, on copies of the perf-out
programs with `reps = 1` (dd/p in the scratchpad): the originals pick their
repetitions from the first run's time, so their whole-run Ir moves with the
host. "walker" is G, "graph2" is G --graph2.

### D1: the DeltaBlue gap was a spent compile budget, not compiled code

- Per function (hotasm.py on callgrind with JIT2_CODE_DIR), graph2's extra
  ~730M was in benchDeltaBlue's **baseline** code (531M against 123M), and
  in the C helpers the baseline calls (jit2_ic_read 177M against 25M,
  jit2_get_elem 104M against 15M, jit2_hot 48M). Graph's own code was not
  the cost.
- Why the baseline: Graph's OSR compile at the first inner loop (pc 61)
  met `first.value = ...` (pc 170, past that loop) with an empty write
  cache and made it an exit with nothing to learn (cell -1), which counts
  as learned: the function was compiled again at once. That one compile
  more (OSR 178 twice) spent tierCap (4) one step earlier than the walker,
  whose OSR code reads and writes an empty site generically. So the last
  exit, at pc 300 (gen 6, opt 4), could not compile again, and every later
  call of benchDeltaBlue left its optimized code there for the baseline.
- Fix (Graph.hx only): in an OSR compile, a property read or write past
  the loop it is entered in, whose cache is empty, is the read or write
  IC's runtime call (jit2_ic_read / jit2_ic_write, facts killed), not an
  exit. The run has not got there yet; the site is not cold. Empty sites
  inside the loop, and in normal-entry compiles, still exit.
- Tried and rejected:
  - the same for every empty site: raytrace +4% (the inline generic probe
    and the code after it, compiled for nothing);
  - an exit that learns nothing (learned=5): raytrace -9%, but deltablue
    only 1909M: the function, at tier 2 and not dirty, never OSRs from the
    baseline again, so the rest of each call stays there.

| program | walker | graph2 before | graph2 D1 |
|---|---|---|---|
| deltablue | 1444.9M | 2148.5M | **1390.3M** |
| richards | 1015.4M | 937.0M | 937.0M |
| raytrace | 537.8M | 389.6M | 393.0M (+0.9%) |
| matmul | 159.2M | 137.8M | 132.5M |
| nbody | 571.1M | 579.4M | 579.4M |

- raytrace's +3.3M is compile work only: the same compiles, exits and
  recompiles (`--stats`), and the same Ir in compiled code (116.06M); its
  OSR compile of `intersect` is 958 MIR instead of 638, the code past the
  loop that used to be cut off by the exit. Its whole run is about half
  compile: some 10K Ir per MIR.
- DeltaBlue per function, opt compiles (count, MIR, KB, ms), walker |
  graph2: benchDeltaBlue 5, 22834, 78.1, 40 | 5, 21277, 74.8, 31;
  bench 1, 2142, 7.3 | 1, 992, 4.7; fn 29 3, 2140, 7.5 | 3, 780, 3.4;
  fn 31 1, 827, 3.0 | 1, 223, 0.9; the rest equal or smaller. In all: 35
  compiles, 45669 MIR, 160.9 KB (walker) against 34, 40324, 146.4 KB.
- Lanes main, gr0, gcgr, g2, gcg2, g2da, gcg2da: 525 passed.

### D2: Object.prototype's properties (20.1.3), spec-exact

- `"toString" in {}` was false and `({}).toString` undefined: jit2's
  Object.prototype had only hasOwnProperty, and Lib.toPrimitive stood in
  for the missing methods with Obj.toStr when it found neither.
- Object.prototype now has constructor (Object), toString (20.1.3.6),
  valueOf (20.1.3.7), isPrototypeOf (20.1.3.3), propertyIsEnumerable
  (20.1.3.4) and toLocaleString (20.1.3.5), all non-enumerable (made
  under Obj.hideAll, like every built-in), so for-in and Object.keys skip
  them. helder/js/Objects.hx was the reference.
- With a toString on Object.prototype, what stringified through the
  fallback needs its own, else it would print `[object Array]`:
  - Array.prototype.toString (23.1.3.36: this.join, else
    Object.prototype.toString);
  - Function.prototype.toString (20.2.3.5): the function's source text
    (Code.sourceText(), as helder's), else the NativeFunction form;
  - Error.prototype.toString (20.5.3.4): `String(new Error("m"))` is now
    "Error: m" (it was "[object Object]");
  - String.prototype.toString and valueOf (thisStringValue), and
    Number.prototype.valueOf (thisNumberValue).
- toPrimitive is now OrdinaryToPrimitive exactly: a TypeError when
  neither method is callable (`String(Object.create(null))`, as node), no
  fallback. String(x) passes a throw from it on (it lost it before, and
  the stale flag broke the next native that checks it). hasOwnProperty and
  propertyIsEnumerable pass on a throw from ToPropertyKey.
- [[ErrorData]] for toString's "Error" tag: Obj.hx's Shape has an
  errorData flag, set on a root per error prototype (Obj.errorRootFor),
  which the Error constructors and Lib.makeError allocate from, and kept by
  every shape derived from it (add, dictionary, widen, makeProto).
  `Object.create(Error.prototype)` stays "[object Object]".
- @@toStringTag: jit2 has no symbols, so no user object can have one; the
  built-ins that do are matched by identity along the prototype chain:
  Math and JSON (21.3.1.1, 25.5.3), console (a WebIDL namespace) and
  performance ("Performance", Performance.prototype's).
- Left as they were, and loud rather than approximated:
  - no wrapper objects: Object.prototype.valueOf of a primitive is a
    "not supported" TypeError (its tag in toString comes from the
    primitive, which is what the wrapper's internal slot would say);
  - Array.prototype.toLocaleString and Number.prototype.toLocaleString
    (ECMA-402, locale-dependent) are "not supported" TypeErrors, so that
    Object.prototype.toLocaleString does not silently stand in for them;
  - booleans still have no Boolean.prototype (`true.toString()` throws);
  - arguments objects are arrays in jit2, so toString says "Array" where
    the spec says "Arguments" (open: needs its own array shape);
  - functions' name and length are still no properties.
- Ir of the kernels: unchanged (+0.1M of init). test/objproto.js against
  node, every lane: 3388 passed.

### D3: polymorphic prototype reads as the walker's generic read

- After D1, benchDeltaBlue's normal entry was still the walker's: Graph
  bailed on `plan[j].execute`, a 2-way read whose ways are prototype hits
  (four bails in deltablue).
- Now a read whose cache has 2 or more ways, one of them a prototype's or
  a string's, is the generic read (genericRead: the receiver's shape word,
  the entries probed inline, each checked against the shape and the epoch,
  then jit2_ic_probe and jit2_get_ic), as the walker compiles it. Nothing
  is assumed of which holder a way has, so the concern that kept these
  out (a way's holder rewritten by the runtime) does not arise.
- deltablue 1390.3M -> **1226.0M** (walker 1445.0M, -15%); richards,
  raytrace, matmul and nbody unchanged (937.2M, 393.2M, 132.7M, 579.5M).
  Graph now builds 21 of deltablue's compiles and bails on 12 (arguments
  objects and new.target), from 13 and 22. Its opt compiles: 33, 22284
  MIR, 96.6 KB (walker 35, 45669 MIR, 160.9 KB); benchDeltaBlue 4 compiles,
  7066 MIR, 34.7 KB.
- Tried, not kept: the epoch test of a 1-way prototype read as its own
  exit that is not generic (the site not made generic on a prototype
  change): deltablue -2.7%, but richards +0.6% and raytrace +0.8%, from
  exits taken again where no compile is left to fix them.
- Remaining in deltablue: EqualityConstraint's execute (213M of compiled
  code against 41M in the walker), whose `this.output()` and
  `this.input()` are calls here and inlined in the walker, and whose
  reads went generic at an early epoch change.
- All lanes: 3388 passed.

### D4: `x !== null` a word compare again; steady-state Ir measured

- Whole-run Ir mixes compile work and the steady state, and moves by a few
  percent with changes that leave the compiled code's Ir and the exits
  equal (nbody +9M for +4 MIR in one try; probably where collections
  fall). So here also **steady Ir per call**: the reps=3 copy minus the
  reps=1 copy, over the 10 calls more (dd/st.sh).
- Steady, before D4 (walker | graph2): matmul 14.32M | 11.94M, nbody
  24.67M | 24.52M, raytrace 15.85M | 19.08M, richards 80.21M | 102.92M,
  deltablue 115.62M | 122.42M (236.51M before D1). So graph2's whole-run
  lead on raytrace and richards was compile work, not its code.
- Richards' scheduler loop tested `this.currentTcb != null` by calling
  jit2_strict_eq: refine() made the constant null a K.REF (a guard on the
  constant itself), and generic() takes a word compare only for an
  immediate of kind WORD. refine() now leaves a constant null, undefined
  or boolean as it is.
- Steady after: richards **86.08M** (-16%), raytrace 18.93M, deltablue
  122.21M, matmul and nbody unchanged. Whole-run: richards 930.2M ->
  **818.8M**, deltablue 1229.2M, raytrace 399.7M, matmul 134.5M, nbody
  588.1M (walker on this base: 1022.4M, 1458.0M, 554.0M).
- --graph2-inline (off): a callee the read that loaded it already proved
  is inlined with no test and no slow path, so the facts after the body
  are kept. Steady with --graph2-inline: richards 81.94M (walker 80.21M),
  deltablue 121.39M, but raytrace 23.80M, so it stays off.
- Tried, not pushed: the epoch test of a 1-way prototype read as its own,
  non-generic exit while the function has a compile left (the prototypes
  made when a class is first constructed bump the epoch, and the site went
  generic for good): deltablue steady -3.6%, others equal, but whole-run
  raytrace +1.5% with the same compiled-code Ir and exits.
- All lanes: 3432 passed.

### D5: what is left, and two things tried

- multiply's exit code (task 3): tails that skip storing a local whose
  value is its own frame word (loaded at an entry, or a phi of only such
  loads, with no other store into the slot). The arguments only qualify if
  the normal entry also writes undefined into the words of missing ones.
  multiply 375 -> 376 MIR, 1568 -> 1536 bytes; advance OSR 221 720 -> 722
  MIR, 3568 -> 3504 bytes. Not kept: the cold entry grows by what the
  tails save. multiply stays at 1.88x the ideal's MIR; what is left is the
  structural cost C described (a stack map would remove the tails).
- Why deltablue's EqualityConstraint.execute went generic: Obj.makeProto
  bumps the global epoch, and a class's prototype is made one when the
  class is first constructed (ScaleConstraint, after the first plan loop).
  Every compiled prototype read then fails its epoch test, and Graph's
  exit for that is generic. As far as I can see, making an object a
  prototype changes no lookup, because nothing has it on a prototype chain
  before that, so the bump looks unnecessary. But it is cache
  invalidation in Obj.hx (Worker B's), where a stale entry reads a wrong
  offset, so it is a proposal here and not done.
- --graph2-inline on raytrace: 45M Ir in jit2_redirect and 16M in
  jit2_uninit (steady 23.8M against 18.9M without it): code entered
  stale over and over. Not looked into further.
- perf-out/w, all 76 programs under G --graph2 (D4): output equal to
  node's, the timing field ignored.

## E38: Graph.hx inlining (`--graph2-inline`), worker F

### F1: stale feedback, per-pass budgets, pass 1 without bodies

Measured with callgrind on perf-out/w/k_*_N.js (N repetitions). Steady
per call is (Ir(30) - Ir(6)) / 24; whole run is Ir(6). G as in E35.

- The raytrace "redirect loop" (D5) was not a loop. jit2_redirect's
  inclusive Ir is the same at 6 and at 30 repetitions (159M): it is the
  compiles that redirect starts. The steady cost was Lib.binary and
  Rt.toNumber, 4.6M per call: `dot`'s `this.x * v.x` had become a generic
  multiply.
  - How: an inlined copy of `dot` exits at the multiply and records "int"
    in `dot`'s outcome cell. That recompiles the caller (the exit's outer),
    not `dot`. `dot`'s own optimized code, compiled before the cell had
    "int", then exits at the same pc. tierExit finds the bit already in
    the cell, so it learns nothing new: it counts the exit as futile, and
    no recompile is asked for. After noSpecAfter (8) such exits, `dot` is
    compiled with that pc unspeculated, for good, both standalone and in
    every later inlined copy.
  - Fix (Jit.hx, a walker change, minimal): an Exit keeps the cell's
    word as it was when its code was compiled (`known`). An outcome the
    cell has but the code did not know is new to that code, so the code
    is compiled again. This is the same rule as before for code that
    learned by itself. Walker and --graph2 Ir are unchanged on raytrace,
    richards and deltablue.
- Graph emits each function several times: pass-1 rounds, then pass 2.
  The inlining budget (Jit.inlSteps) and the step budget (allSteps) kept
  counting across the passes, so pass 2 ran out of room and stopped
  inlining sites that pass 1 had inlined. Each pass now starts from the
  budgets as they were before the first one. A Graph bail restores them
  too, so the walker's compile that follows gets the whole budget.
- Pass 1 emits the call, not the inlined body. The state after the call
  is the same: a word pushed, the locals' kinds kept, facts killed. The
  body's MIR is built only in pass 2. Graph.emit Ir on raytrace k_6:
  113M -> 75M.

Gate (steady Ir per call, M; whole run, k_6, M):

| program | walker G | G --graph2 | + --graph2-inline (before F1) | + --graph2-inline |
|---|---|---|---|---|
| raytrace per call | 15.25 | 18.85 | 23.93 | 16.33 |
| richards per call | 80.35 | 85.84 | | 81.90 |
| deltablue per call | 115.80 | 122.84 | | 121.66 |
| raytrace whole | 544 | 384 | 502 | 593 |
| richards whole | 1015 | 795 | | 930 |
| deltablue whole | 1452 | 1221 | | 1238 |

The gate fails, so --graph2-inline stays off. Per call it is within 7%
of the walker on raytrace, 2% on richards and 5% on deltablue. The whole
run is worse than --graph2 alone on raytrace and richards, because of
the compile cost.

Code (all compiles, KB) and compile ms (noisy) on k_6, walker / --graph2
/ --graph2-inline:
- raytrace: 173 / 116 / 161 KB; 62 / 22 / 47 ms. intersect: 5 compiles,
  84 KB / 3, 15 KB / 5, 73 KB.
- richards: 204 / 128 / 170 KB; 42 / 13 / 36 ms. benchRichards: 74 /
  11 / 47 KB.
- deltablue: 203 / 141 / 149 KB; 47 / 31 / 40 ms.

Where the rest goes:
- Compile: hxmc's register allocator. On raytrace k_6, Jit.compile is
  246M Ir under --graph2 and 474M with inlining, and Regalloc.run goes
  from 83M to 221M. An inlined intersect is 3.6K MIR / 18 KB, against
  1.1K / 5 KB. Inlining also adds two intersect compiles: an exit that
  leaves the caller (A5, learned 5) returns to the baseline, which later
  OSRs back in with a full compile. The walker has the same five.
- Steady (raytrace): intersect's loop body is 549 instructions against
  the walker's 471, with 31 rsp spills against 1 and 60 stores against
  25. Each inlined call spills the caller's frame (j.spill) and zeroes
  the callee's homes. The walker's homed tracking avoids most of those
  stores, and its register pressure is lower.
- Tried, not kept: inlining only callees that already have optimized code
  (tier 2). Whole run: richards 930 -> 800M, raytrace 593 -> 546M. Per
  call: richards 81.90 -> 82.53M, raytrace and deltablue about the same.
- Lanes g2i (G --graph2 --graph2-inline --deopt-limit=1) and gcg2i (the
  same with RT_MINOR_KB=16) are at the end of the lanes array. The old
  g2i (16 KB heap) is now gcg2i. New tests graph2inl{exits,recomp,poly,
  rec,throw,props}.js. All lanes: 3915 passed, 0 failed. gcsweep
  (gcleafdeep, gcrichards) under G --graph2 --graph2-inline: 72 runs,
  0 failed.

### F2: frame words kept home past an inlined call's exits and slow path

- Each inlined call stored the caller's references again: slots 0, 1, 3,
  5..9 and 14 on raytrace, three times per loop iteration. j.spill stores
  only slots that are not homed, but Graph's restore() clears homed. It
  runs after the blocks for an inlined body's exits (A5) and at a slow
  path's merge (withSlow).
  - After the exits' blocks, homed is now put back as it was. Those blocks
    end in exits, and the main path's frame words are unchanged.
  - At withSlow's merge, a slot is homed if both paths left it homed. Where
    the paths' values differ, the frame then holds the phi's value.
- Steady Ir per call (k_*, M), walker / --graph2 / --graph2-inline:
  raytrace 15.25 / 18.85 / 15.74 (16.33 at F1); richards 80.35 / 85.84 /
  81.90; deltablue 115.80 / 122.42 / 121.46. Whole run (k_6): raytrace
  546M (593M at F1), richards 929M, deltablue 1236M; --graph2 alone 384M,
  795M, 1218M.
- Still short of the gate, so the flag stays off. What is left, by
  program:
  - raytrace (+0.5M per call): register pressure in intersect.
  - richards (+1.5M): schedule's loop is 24 instructions longer per
    iteration than the walker's. The inlined isHeldOrSuspended's `||`
    joins and the polymorphic `run()` slow path lose what is known about
    `this.currentTcb`. Graph clears all facts at a slow path's merge, so
    it tests the object again where the walker tests only the shape.
    `!== null` is also a sete/xor/test chain there.
  - deltablue (+5.7M): not broken down further. Its time is spread
    differently from the walker's: fn 29 holds 1.3G Ir on k_30 where the
    walker has it in benchDeltaBlue and fns 24 and 25.
- All lanes: 4183 passed (after E37-E1), 0 failed. gcsweep under G --graph2
  --graph2-inline: 72 runs, 0 failed.

### F3: tried, not kept: a block's single predecessor's reads and facts

- Tried: a non-header block with one arrival takes its predecessor's read
  cache, refined words, facts and lt. The aim was richards' re-tested
  `this.currentTcb`. It is wrong as written: richards stopped early, and
  raytrace ran with too few instructions under --graph2 alone. The likely
  cause is that the caches (and the FC marker that guards fcache) are
  per-block by design. The facts a join keeps are keyed by slot values
  only, and a walker-emitted body or an exit tail in between can change
  what holds. Reverted. A correct version needs the caches invalidated by
  what each op on the edge kills, not just copied.
- Proposal: none. --graph2-inline stays off. Per call it is 3.2%
  (raytrace), 1.9% (richards) and 4.9% (deltablue) behind the walker, but the
  whole run is worse than --graph2 alone on raytrace (+42%) and richards
  (+17%). That is compile cost, mostly hxmc's register allocator on the
  larger inlined functions.

## E37: raw double fields (`--raw-fields`, requires `--field-reps`; worker E)

Approved by the user (2026-12-13): raw double fields and packed double
arrays with explicit GC-aware layouts, keeping every memory-safety
guarantee, canonicalization wherever a raw double becomes a tagged word,
and NaN normalization on raw stores until the representation invariant is
independently validated. Design: notes/RAWFIELDS-E37.md.

### E1: raw fields in boxes, the runtime, the walker

A fourth field representation, RAW: a DBL field of a plain object's inline
property (not a prototype's or a dictionary's) whose slot holds a reference
to a box of its own, hxmc's type-22 raw storage of one double. The collector
learns nothing new (a reference in a words object; raw storage by type);
offsets do not change. One box per field rather than one buffer per object
in a fixed slot: the object format has no free fixed slot (word 0 header,
word 1 overflow array, a root shape's base fixed at allocation), and a
per-field box keeps every offset path as it is. An int field that meets a
double widens to RAW through B1's deprecation; RAW widens to TAGGED the
same way (the box's double boxed as a canonical word, no allocation).

- Runtime: `Obj.getOwn`/`putOwn` read and write the box (ofNum on read: NaN
  canonical; rawOf on write: NaN normalized); `Obj.retag` converts slots at
  every header change that alters RAW-ness (migration in `current`, a new
  property in `setProp`, becoming a dictionary, `makeProto`); a new RAW
  property's box is allocated before the header names it. Into RAW only in
  the runtime, at points that already may collect.
- Caches: a RAW own field's read entry has holder RAW_OWN (2) and epoch 0,
  so code that does not know it (Base --base-ic, and every generic read
  without the flag) treats it as a never-current prototype hit and goes to
  the runtime; jit2_ic_read returns the box's double for it. Under the
  flag, the walker's and Graph's generic reads test RAW_OWN inline (the box,
  the double, boxed as a canonical word). jit2_ic_write writes into an
  existing field's box, and for a transition that adds a RAW field makes
  the box (`Obj.addRaw`) before the header.
- Compiled (fieldLoad/fieldStore/fieldValue/fieldKind): under the layout
  guard, the box loaded from the slot at each access, the double loaded
  (`movsd`, pushed as NUM) or stored (ints converted, NaN normalized to the
  canonical bits; no barrier). Jit's specialized read and Graph's own-read
  tests accept RAW_OWN (`Obj.ownHolder`); polyRead reads a RAW way's box
  (as a number where every way is a number). A compiled transition that
  adds a RAW field (putField, Graph's write) allocates the box from the
  nursery inline (header sampled at start, as objects'), stores the double,
  the slot (with the barrier) and the header; where the nursery has no room
  it calls jit2_raw_add; references are homed before both ways and read
  back after (the slow way collects), and `this` is read back from the
  frame with its facts. Graph calls jit2_raw_add (no inline allocation).
  Ideal.hx declines under the flag.
- JIT2_CHECK_DBL also checks, after each runtime write and migration, that
  exactly the RAW inline slots hold boxes.

Not in jit2, so not tested: delete, defineProperty, spread, Object.assign,
Object.values/entries (unsupported ops or missing built-ins); when they come
they must read through getOwn/getProp.

Tests: test/fieldraw.js (raw fields from the first, SMI widened to RAW with
migration, integral values, for-in, Object.keys, JSON, `in`,
hasOwnProperty, -0/NaN/Infinity written by the runtime and compiled code,
RAW widened to strings/objects/undefined mid-loop, 3000 objects under
collections, an object with raw fields made a prototype, a dictionary,
overflow fields, mixed fields), test/fieldfuzz.js (random field reads,
writes, additions, Object.create, JSON and for-in over two constructors).
Lanes rf0 (G --field-reps --raw-fields --deopt-limit=1) and gcrf (G
--field-reps --raw-fields, 16 KB nursery), both with JIT2_CHECK_DBL.

Measured (callgrind Ir, G as above; per run: the difference of a program
running its kernel 6 and 2 times, the bench harness removed since its
repetitions depend on the clock; nbody per advance call: ceilw/matrix.sh):

| | G --field-reps | G --field-reps --raw-fields |
|---|---|---|
| nbody, Ir per advance call (dnb, 10 pairs) | 1960 | 1720 (-12%) |
| nbody_hoist, Ir per run | 11.96M | 10.92M (-8.7%) |
| matmul, Ir per run (mm Ir/iter) | 14.22M (54.3) | 14.22M (54.3) |
| raytrace, Ir per run | 11.48M | 16.11M (+40%) |
| deltablue, Ir per run | 117.72M | 122.43M (+4.0%) |

Flag off, against f29b515 (before rebasing onto af3aa0e): nbody, raytrace, matmul identical but ~600 Ir
of start-up; deltablue under --field-reps +0.35% (setProp and getOwn's
test of the representation in the runtime), without +0.3%.

Where it loses: allocation. raytrace makes a Vec per operation, now with
three boxes (16 bytes, the header, the double, the slot's barrier test, the
transition) per object: a micro of `new V(x, y, z)` in a loop costs +130 Ir
per object. One buffer per object would make one allocation of three;
it needs a fixed slot, which the object format does not have (above). The
other remedies are the user's: eliding the barrier on stores into an object
allocated in the same region (P2), or doubles in the object's own words
with a per-layout scan map (an hxmc change).

Soak: fieldfuzz.js with 25 seeds, each in 18 configurations (default,
--field-reps, G --field-reps, G --field-reps --raw-fields with and without
--deopt-limit=1, --field-reps --raw-fields, with --dbl-arrays, with
--graph2, each with and without a 16 KB nursery), all with JIT2_CHECK_DBL:
450 runs, every output equal to node's. All lanes (rf0 and gcrf added):
4183 passed at
af3aa0e + this.

The flag stays off by default.

## E39: end-of-night matrix (lead), origin/jit2 at 8563154c1

Built with hxmc patches 0001-0006 (HXMC_SRC pointing at a patched copy; the
shared node_modules lacks 0004-0006). Base G = `--tiers --base-emit
--base-any-pc --compile-share=0 --tier-up=2 --tier-per-op=0 --loop-facts
--miss-exits --builtins --num-check --graph`. Kernels and scripts:
bench/ceiling (mk.py, ird.sh); matmul Ir per inner iteration (mm_12 vs
mm_200), nbody Ir per advance call (dnb_6000 vs dnb_20000), callgrind.
Outputs identical in every row.

| config (G +) | mm Ir/iter | nb Ir/call | advance MIR / bytes |
|---|---|---|---|
| --no-avx | 56.3 | 4104 | 2634 / 9984 |
| (AVX on) | 54.3 | 4064 | 2634 / 10000 |
| --field-reps | 54.3 | 1960 | 1146 / 5120 |
| --field-reps --raw-fields | 54.3 | 1720 | 1197 / 5248 |
| --dbl-arrays | 29.5 | 4064 | 2989 / 11472 |
| --graph2 | 45.9 | 2645 | 670 / 3344 |
| --graph2 --graph2-inline | 45.9 | 2645 | 670 / 3344 |
| all (fr, rf, dbl, graph2) | 30.9 | 1802 | 618 / 2768 |
| all + --graph2-inline | 30.9 | 1802 | 618 / 2768 |

Reference (E34): ideal MIR rep 29.4 / 2234, floor 31.4 / 3069. matmul with
--dbl-arrays is at the ideal rep figure; nbody with --field-reps(--raw-fields)
is below ideal rep (that ideal kept int-or-double words). Inlining changes
nothing here (the kernels make no calls in the loop).

Wall, val.py (hoisted kernels vs node 24, steady median, min of 3 runs; noisy
host, one sitting):

| config | matmul | nbody | raytrace | deltablue | geomean of V8 |
|---|---|---|---|---|---|
| G | 71% | 25% | 31% | 23% | 33.4% |
| G --field-reps --dbl-arrays | 112% | 48% | 52% | 21% | 49.3% |
| G fr rf dbl graph2 | 114% | 55% | 33% | 18% | 43.9% |
| same + --graph2-inline | 85% | 50% | 42% | 18% | 42.2% |

The 40%-of-V8 geomean milestone is met by G --field-reps --dbl-arrays on this
set in this sitting; both flags are off by default pending a decision.
Not yet repeated across sittings. Worker A's held-out run at 02:40 (E32) found
3-4 programs >10% slower than 6b4da79, unattributed; the held-out protocol
bars re-running them for diagnosis without approval.
