# Graph.hx (E35, `--graph2`): a feedback-driven SSA optimizer, as built

`--graph2` puts Graph.hx in front of the walker for every optimizing compile
of a function (normal entry or OSR entry at a loop header; not regions, not
the baseline). Graph returns the compile's MIR, or null, and then the walker
(`j.build()`) compiles as before. The hook is two lines in `Jit.compile`, next
to the JIT2_IDEAL hook. Base.hx, the runtime, the frontend and hxmc are
unchanged.

## Design

- **Two passes over the bytecode, in pc order**. Blocks are bytecode basic
  blocks. Loops are natural loops: a header pc that the backward jumps
  target, and a preheader. Pass 1 (`emit(true)`, up to 8 rounds) is the
  abstract interpretation. It runs the same emitter, into a scratch MFunc,
  until the header kinds stop changing. Pass 2 (`emit(false)`) emits once.
  Per slot there is one MIR value and its kind (Jit.K), held in the walker's
  own `kind`/`val` arrays, so that `j.helper` spills and reloads work as
  before. Side tables are keyed by value: shape/layout facts (Jit.facts,
  cleared by calls), "known below 2^31-1" (from compares, so `i + 1` needs no
  overflow check), and callee code (fnFacts).
- **Header kinds** come from, in order:
  1. the entry's kinds;
  2. the baseline's header cell (what its back edges saw);
  3. failing those, what the loop's own back edges bring in pass 1. A word
     the loop only ever uses as an int becomes an int once, in the
     preheader. The check's exit records into the header cell, so a
     recompile sees the truth.

  A back edge that does not fit widens the header for the next round.
  Pass 1 also finds:
  - phis that are trivial (no-phi slots);
  - whether a loop kills facts (any call or transition);
  - which array locals can be proved once in the preheader.
- **Guards from feedback**:
  - Outcome cells pick each refinement: int, double, int-or-double, or
    object.
  - Only doubles seen: a single range test, `w - DBL_OFF <u INT_TAG - DBL_OFF`,
    whose subtraction is the decode.
  - Int `+ - *` check overflow through the 1023 cell. Once that cell is set,
    the arithmetic is done in doubles.
  - Mod, shifts and negation use the 1019 cell.
  - Element reads and writes are on packed arrays (shape, bounds, hole). The
    1021 cell being set means a bail.
  - Own fields and prototype reads: the read IC (1 way), with a layout or
    shape test, and an epoch test for prototype reads.
  - Field writes use the write IC, including transitions.
  - Math builtins use the 1020 cell.
  - Other calls are generic (`callJs`, no inlining).
- **Exits**. An op whose cell or cache is empty becomes an exit at that op.
  Every guard branches to a per-exit stub (E): the stack slots stored home,
  then a jump with the Exit's index. The stub goes to a tail (L) shared by
  every exit whose locals hold the same values: the locals stored home, `sp`
  set, `jit2_exit(fp, id)`. Exits are Base's resume kinds: WORD for live
  slots, DEAD for dead locals. The baseline resumes at that pc
  (`--base-any-pc`). Learning works as in E32: cell, bit, slot, `generic`,
  `learned=3`.
- **Fallback**. Graph returns null on any op it does not handle, on any
  feedback shape it does not handle (polymorphic reads, numbers mixed with
  other values), on a loop entered past its header, and on an OSR entry that
  is not at a header. Before returning null it restores the walker's state
  (sp, facts, stack extra and the rest).
- **Kept as they were**:
  - NaN normalization: every double boxed goes through `Jit.box K.NUM`.
  - Write barriers: through `fieldStore` and `storeRaw`.
  - No derived pointer is held across a call. Element bases are loaded per
    access; holders are loaded from their cache entry.
  - Jump threading removes single-jump blocks after emission.

## Measurements (after rebasing on 0db426459, hxmc patches 0002-0005 via HXMC_SRC, AVX)

The flags are the brief's G, plus `--graph2`. "Ideal" is E34's Ideal.hx, js
variant. Its compile is the normal entry. Under graph2 the steady-state code
is the OSR compile, because the warm-up calls with `n = 0` never run the
loop bodies.

| | graph2 | G (walker) | ideal js | criterion |
|---|---|---|---|---|
| multiply MIR / bytes (steady compile, OSR 50) | 564 / 2080 | 1075 / 3824 | 200 / 816 | ≤1.5x: **no** (2.8x / 2.5x) |
| multiply, normal entry | 452 / 1680 | 664 / 2192 | | |
| advance MIR / bytes (OSR 26 / OSR 221) | 1334 / 5360, 1471 / 6032 | 2617 / 9920, 2852 / 10720 | 502 / 2160 | ≤2x: **no** (2.7x / 2.5x) |
| compile ms, each | 0-3 | 0-4 | 0 | ≤3: **yes** |
| steady Ir per multiply call (mmw) | 12.02M | 14.08M | 11.87M | ≤+15%: **yes** (+1.3%) |
| steady Ir per advance call (dnbw) | 2924 | 4158 | 3176 | ≤+15%: **yes** (-8%) |
| mm / dnb (no warm-up) Ir | 12.02M / 2924 | 14.08M / 4084 | | |
| outputs equal to node | mm, mmw, dnb, dnbw, nb; perf-out/w/*_hoist.js | | | **yes** |

Before the double-only refinement and header sharpening, graph2 was at
16.85M and 5406 (G's numbers then). The double-only test alone is worth
-19% on multiply: the int-or-double decode is about ten instructions per
element.

About half the MIR is cold:

- the exit tails;
- the second entry (each optimized compile has both a normal entry, with its
  arity and gen check, and an OSR resume).

On multiply's OSR compile, 273 instructions are hot and 278 cold.

### Fallback

Over apps/jit2/test/*.js (61 files), graph2 built 260 compiles. In 199
cases it returned null and the walker compiled instead (43%). Top reasons:

- polymorphic reads: 31
- numbers mixed with other values at a refinement: 25
- an element access that had missed: 20
- generic `length`: 17
- an operand that is not a number (add / cmp_jump): 27
- define_field: 15
- string properties: 10
- closures, constructors, try/catch, cells: about 30

On the five `*_hoist.js` programs: arguments objects, call_constructor,
`get_var_ref_check`, `new_cell`, `to_string`. There is also one "back edge
before its header" each: a loop whose back edge comes earlier in pc order
than its header block.

## Next steps

1. MIR size, which neither criterion passes:
   - Compile OSR-only code where the normal entry already has code. That
     leaves out the params, arity and gen-check path (about 40 instructions
     on multiply).
   - Box locals in the L tails by a runtime helper from raw registers, not
     inline (3 instructions per int local, per tail).
   - Merge the E stubs of exits that share a stack.
2. Hot-loop excess against ideal:
   - Fold the hole check into the consumer's guard where that guard rejects
     0. A failing hole goes to the load's exit; this is legal while only
     re-executable ops lie between.
   - Hoist array length and elements in loops with no kills and no growing
     stores.
   - Hoist layout tests of invariant objects.
3. Coverage:
   - 2-4 way reads (each way a layout test).
   - Strings' `length` and methods.
   - Constructors and closures through the walker's helpers.
   - Loops whose back edge precedes the header in pc order.
