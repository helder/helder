# Graph.hx (E35, `--graph2`): a feedback-driven SSA optimizer, as built

`--graph2` puts Graph.hx in front of the walker for every optimizing compile
of a function: normal entry or OSR entry at a loop header, but not regions
and not the baseline. Graph returns the compile's MIR, or null, and on null
the walker (`j.build()`) compiles as before. The hook is two lines in
`Jit.compile`, next to the JIT2_IDEAL hook. Base.hx, the runtime, the
frontend and hxmc are unchanged.

## Design

- **Two passes over the bytecode, in pc order.**
  - Blocks are bytecode basic blocks. Loops are natural loops, each with a
    header pc that the backward jumps target and a preheader.
  - Pass 1 (`emit(true)`, up to 8 rounds, 2-3 in practice) is the abstract
    interpretation. It runs the same emitter into a scratch MFunc until the
    header kinds stop changing. Pass 2 (`emit(false)`) emits once.
  - Each slot has one MIR value and one kind (Jit.K). They live in the
    walker's own `kind`/`val` arrays, so that `j.helper` spills and reloads
    work as before.
  - Side tables are keyed by value:
    - shape/layout facts (Jit.facts, cleared by calls);
    - "known below 2^31-1", from compares, so `i + 1` needs no overflow
      check;
    - callee code (fnFacts).
- **Header kinds** come from, in order:
  1. the entry's kinds;
  2. the baseline's header cell (what its back edges saw);
  3. failing both, what the loop's own back edges bring in pass 1. A word
     the loop only ever uses as an int becomes an int once, in the
     preheader. That check's exit records into the header cell, so a
     recompile sees the truth.

  A back edge that does not fit widens the header for the next round.
  Pass 1 also finds:
  - trivial phis (no-phi slots);
  - whether a loop kills facts (any call or transition);
  - which array locals can be proved once in the preheader.
- **Guards from feedback.**
  - Outcome cells pick each refinement: int, double, int-or-double, or
    object.
  - Cells that saw only doubles get a single range test,
    `w - DBL_OFF <u INT_TAG - DBL_OFF`, whose subtraction is the decode.
  - Int `+ - *` check overflow through the 1023 cell; once that cell is set,
    the arithmetic is done in doubles. Mod, shifts and negation use the 1019
    cell.
  - Elements: packed arrays get shape, bounds and hole tests. Where the 1021
    miss cell is set, the fast path is still inline, but its failure calls
    `jit2_get_elem` and the two paths meet in phis (`withSlow`); writes in
    that case go to `jit2_put_elem`.
  - Fields:
    - Own fields use the read IC, with 1 or 2 ways (a layout test per way,
      the values meeting in a phi).
    - Prototype reads (1 way, as the walker's): a shape test, an epoch
      test, and the holder loaded from its cache entry.
    - Writes and define_field go through the write IC, transitions included.
  - Math builtins use the 1020 cell. Other calls are generic: `callJs`, no
    inlining.
  - Values that are not both numbers go to the runtime's operators
    (`jit2_binary`, `jit2_strict_eq`). `===` against a boolean, `null` or
    `undefined` is a word compare.
- **Exits.**
  - An op whose cell or cache is empty becomes an exit at that op.
  - Every guard branches to a per-exit stub (E), which stores the stack
    slots home and jumps on with the Exit's index.
  - The stub jumps to a locals tail (L), shared by every exit whose locals
    have the same kinds; values that differ meet in phis. L stores each
    local home, boxing each value once (`Jit.box`'s words, NaN made
    canonical), sets `sp`, and calls `jit2_exit(fp, id)`.
  - Exits use Base's resume kinds: WORD for live slots, DEAD for dead
    locals. The baseline resumes at the exit's pc (`--base-any-pc`).
    Learning works as in E32: cell, bit, slot, `generic`, `learned=3`.
  - A back edge to a header that this compile never reached exits with
    `learned=4`, and the loop continues in code compiled for an entry there.
- **Fallback.** Graph returns null on any op it does not handle, on
  polymorphic prototype or string reads, on a loop entered past its header,
  and on an OSR entry that is not at a header. Before returning null, it
  restores the walker's state.
- **Kept as they were**:
  - NaN normalization on every box.
  - Write barriers, through `fieldStore` and `storeRaw`.
  - No derived pointer held across a call: element bases are loaded per
    access, and holders come from their cache entry.
- **Cleanups after emission**:
  - jump threading;
  - constants repeated within a block are shared.

## Measurements

At E35-C8 (on origin/jit2 077d79bd9), with hxmc patches
0002-0005 via HXMC_SRC, on AVX. The flags are the brief's G, plus
`--graph2`. Ir is callgrind's, per call in the steady state (ceilw/ird.sh;
mmw and dnbw). "Ideal" is E34's Ideal.hx, js variant; its compile is a
normal entry. Under G and graph2 the steady code is an OSR compile, because
warm-up runs the loops with `n = 0`. The tiers make OSR compiles even after
a warm-up with `n = 2`.

| | graph2 | G (walker) | ideal js | criterion |
|---|---|---|---|---|
| multiply MIR / bytes (steady compile, OSR 50) | 375 / 1568 | 1075 / 3824 | 200 / 816 | ≤1.5x: **no** (1.88x / 1.92x) |
| advance MIR / bytes, OSR 26 | 628 / 3104 | 2617 / 9920 | 502 / 2160 | ≤2x: **yes** (1.25x / 1.44x) |
| advance MIR / bytes, OSR 221 (the last compile, the steady code) | 720 / 3568 | 2852 / 10720 | 502 / 2160 | ≤2x: **yes** (1.43x / 1.65x) |
| compile ms, each | 0-3 (kernels) | 0-4 | 0 | ≤3: **yes** on the kernels; a 2519-MIR setup loop in richards takes 4-5 (see below) |
| steady Ir per multiply call | 12.03M | 14.22M | 11.87M | ≤+15%: **yes** (+1.3%) |
| steady Ir per advance call | 2644 | 4158 | 3176 | ≤+15%: **yes** (-17%) |
| outputs equal to node | | | | **yes** |

Outputs were checked on:

- mm, mmw, dnb, dnbw and nb at 200;
- perf-out/w/*_hoist.js;
- all 76 perf-out/w programs, with the timing field ignored;
- every apps/jit2 lane: 2747 tests at C3.

Compile time:

- Graph's own two passes take 0.2-1.9 ms. The largest are matmul_hoist's
  `bench` OSR compile (1173 MIR after C4) and the advance OSR compiles.
- Over the kernels and the hoist programs there are 59 graph2 compiles,
  matched to the compile log by MIR count; the times are whole compiles,
  backend included.
  - All took ≤3 ms in most runs.
  - That `bench` compile measured 4-5 ms in one run of three.
  - Since C7, richards' `benchRichards` setup loop (2519 MIR) is Graph's.
    It takes 4-5 ms every run; the walker took 7 ms for 6626 MIR.
  - One dnb run showed 16 ms on three compiles; reruns gave ≤3 ms (host
    noise).

Ir history:

- C9 handles --dbl-arrays as the walker does (E33-B4..B4d), with a loop
  entry proof for locals met only as double arrays. With
  --dbl-arrays --field-reps, mmw is 8.09M per call, 30.9 per inner
  iteration (walker 29.6; C8 647), and dnbw is 1966 (walker 2054).
- C8 stores each stack slot once per stack prefix (a chain of stack tails
  before the locals' tail). multiply 389 / 1696 -> 375 / 1568; advance OSR
  221 -> 720 / 3568. Ir unchanged.
- C6 sends a locals tail whose kind for a local differs from what most
  tails have (the entry's tail, its arguments still words) to its own exit,
  so the rest share those locals' stores. Cold code only: advance OSR 221
  805 -> 726 MIR, 4432 -> 4000 B; Ir unchanged.
- C5 reuses a field read within a block, until a store to that offset
  through any object, a call or a transition, and a word's refinement
  within a block. Advance: 2924 -> 2644 Ir, OSR 221 878 -> 805 MIR.

- Before the double-only refinement and header sharpening, graph2 was at
  16.85M and 5406, which were G's numbers at the time.
- The double-only test alone is worth -19% on multiply, because the
  int-or-double decode is about ten instructions per element.

Where the size goes:

- **Cold code.** At C3 it was about half of each compile (multiply: 270
  hot instructions, 254 cold):
  - the exit tails: 5 to 13 locals tails per compile, each storing and
    boxing every live local;
  - the second entry: each optimized compile has a normal entry, with its
    arity and gen check, and an OSR resume.
- **C4 changes.**
  - The locals that the tails share (same kind; dead in a few of them,
    where that pays) are stored once, in one last tail, which also does the
    exit call.
  - Constants are made once per function, in its entry block. Isel folds
    them into their uses as before, so code and Ir are unchanged.
  - Together these took multiply from 527 to 391 MIR and advance OSR 221
    from 1329 to 878.
- **Bytes.** On advance the bytes are now mostly hot code: about 3.9 KB of
  the 4.9 KB. That is the whole function, both loops, from the normal
  entry. Each field read of a double costs a 4-instruction range test.

### Fallback

At C4, over apps/jit2/test/*.js (67 files), graph2 built 483 compiles. In
76 cases it returned null and the walker compiled instead: 14%, down from
43% at C1. Top reasons:

- polymorphic prototype or string reads: 18
- constructors: 10
- string properties: 10
- closures: 8
- try/catch: 6
- cells and var refs: 10

At C7 (69 files), graph2 built 505 compiles and returned null in 76: 13%.
`new`, `instanceof`, `in` and `throw` are now handled, but a constructor the
walker would inline is left to it on purpose (10 of the 76): Graph does not
inline, and calling it instead cost alloc3 about 30% in one measurement.
Ordinary calls are not inlined by Graph either.

At C11 (72 files): 580 built, 72 null (11%). Cells, var refs, closures
and String.prototype reads are now handled. What is left is mostly
polymorphic prototype reads (27), inlinable constructors (12), try/catch
(9) and arguments objects (8).

On the five `*_hoist.js` programs:

| program | built | null | main reasons |
|---|---|---|---|
| matmul | 7 | 1 | `to_string` |
| nbody | 3 | 5 | `call_constructor` |
| deltablue | 13 | 22 | arguments objects (12), constructors (6) |
| raytrace | 3 | 11 | `get_var_ref_check`, `new_cell` |
| richards | 18 | 14 | arguments objects (7), `perm3` |

Polymorphic prototype reads are left to the walker on purpose. With two
ways, a way's holder word may be rewritten by the runtime, and the walker
does not specialize that case either.

## Final measurements (E35-C13, 04e81660d)

ceilw/matrix.sh (Ir; advance compiles are OSR 26 and OSR 221):

| config | mm Ir/iter | nb Ir/call | advance MIR / bytes |
|---|---|---|---|
| base (G) | 54.3 | 4084 | 2628 / 9984, 2805 / 10608 |
| G --graph2 | 45.9 | 2644 | 627 / 3104, 720 / 3568 |
| G --graph2 --dbl-arrays --field-reps | 30.9 | 1966 | 613 / 2672, 666 / 2880 |

perf-out/val.py, RUNS=5. Steady ms, then % of node, compile ms and code KB.
The node baseline moved from 0.58 to 0.33 ms on matmul between two runs
an hour apart, so read the ratios with care:

| kernel | G | G --graph2 |
|---|---|---|
| matmul | 0.743 (44%), c12, 58 KB | 0.565 (58%), c14, 48 KB |
| nbody | 1.547 (21%), c55, 200 KB | 1.537 (21%), c51, 198 KB |
| raytrace | 0.872 (18%), c50, 204 KB | 1.072 (15%), c37, 144 KB |
| deltablue | 5.609 (19%), c61, 226 KB | 11.126 (10%), c58, 207 KB |

Geomean of node / jit2: 23.8% under G, 20.4% under G --graph2.
deltablue is the loss (see below). raytrace is 388M against 529M
whole-run Ir, so its time here is likely host noise.

## Object-heavy code: --graph2 is slower than the walker

(Since E36, EXPERIMENTS.md: the deltablue loss was a spent compile budget,
not Graph's code (D1); with D3 and D4, whole-run Ir under --graph2 is
deltablue 1229M, richards 819M, raytrace 400M against the walker's 1458M,
1022M, 554M. In steady Ir per call graph2 still trails on raytrace
(18.9M against 15.9M), deltablue (122.2M against 115.6M) and richards
(86.1M against 80.2M): calls the walker inlines. What follows is C's
account at C10-C13.)

Steady per-iteration ms (the programs' __TIME__) at C10:

| program | walker G | G --graph2 | + --graph2-inline |
|---|---|---|---|
| raytrace_hoist | 1.05 | 1.03-1.07 | 1.05-1.07 |
| deltablue_hoist | 5.6 | 13-15 | 12.1-12.4 |
| richards_hoist | 4.0 | 5.6 | 5.6-5.7 |

- C13 (generic reads probed inline, as the walker's genericRead). Whole-run
  callgrind instructions, walker / --graph2 / with --graph2-inline:
  - deltablue: 1409M / 2137M (2460M at C12) / 2131M;
  - richards: 996M / 943M / 989M;
  - raytrace: 529M / 388M / 509M.
  Timing on this host varies by up to 2x between runs; Ir is the reliable
  measure.
- By JIT2_GRAPH_NTH, the deltablue loss comes from benchDeltaBlue's OSR
  loop (10.8 ms alone) and four small methods.
- Few exits are taken. The likely cost is polymorphic method reads gone
  generic: jit2_ic_read is a C call each time, where the walker's
  genericRead probes the cache inline and its versions specialize.
- Inlining (C10, `--graph2-inline`, off) reuses the walker's inlined-exit
  machinery. It does not close the gap, so it stays off.

## Double arrays (C9)

With --dbl-arrays, Graph follows E33-B4..B4d. With --dbl-arrays
--field-reps, mmw is 30.9 Ir per inner iteration (walker 29.6); before
C9 it was 647. dnbw is 1966 (walker 2054). Lanes g2da and gcg2da.

## `"toString" in {}` (found at C7)

(Fixed in E36-D2: Object.prototype has its 20.1.3 properties.)

- jit2_in (Lib.hx) already is the spec's HasProperty: own properties,
  then the prototype chain.
- The cause is elsewhere: jit2's Object.prototype has no toString,
  valueOf or constructor properties. `({}).toString` is undefined, and
  Lib.toPrimitive falls back to Obj.toStr when it finds none.
- The fix is to give Object.prototype those properties as the spec defines
  them (20.1.3), in Lib.hx (Worker B's), not in the `in` path. Not done
  here.

## Next steps

1. MIR and bytes. multiply still misses ≤1.5x (1.88x MIR, 1.92x bytes);
   advance meets ≤2x since C6. What is left of the
   cold code is structural: storing and boxing every live local per
   state.
   - Exits that name where each value lives (a stack map, which needs
     backend support), so that tails go.
   - Without that:
     - skip stores of locals whose frame word is unchanged since entry;
     - nest the locals tails, a deeper loop's tail storing its own slots
       and jumping to the outer one's;
     - compile OSR-only code where the normal entry already has code
       (about 40 instructions of entry on multiply).
2. Hot loops, already at or under ideal:
   - fold hole checks into the consumer's guard, the failing hole going to
     the load's exit;
   - hoist array length and elements in loops with no kills and no growing
     stores;
   - hoist layout tests of loop-invariant objects.
3. Object-heavy code: an inline probe for generic reads (as the walker's
   genericRead), then inlining with constructors (inlineCtor), measured
   against the walker on deltablue and richards.
4. Coverage: polymorphic prototype reads (the holder entry can be
   rewritten), arguments objects, try/catch.
