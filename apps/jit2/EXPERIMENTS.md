# jit2 experiments

Measurements on Linux x64 in a cloud container (noisy: about ±10% between
runs; tables take the fastest of 3 where noted). Node is v24.24.0 (V8
13.6.233.17), jitdb's pin. Times are wall clock for the whole process unless
marked "in-process" (`--stats` totalMs: parse, compile and run, without
process start).

Reproduce: `node apps/jit2/vbench.mjs [--holdout] --reps=3 0:4 1:8` (generated
kernels, policy:cap configurations), `helder-jit2 --stats --versions
--policy=N --ver-cap=N file.js` (one program).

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
numeric facts help it too.) Wall clock against node 24 on the same kernels,
policy 1 cap 8: dev 0.76× node's time (worst 2.58×, best 0.15×), held out
0.86× (worst 2.11×, best 0.24×).

The two programs, fastest of 3, wall clock:

| | time | code | versions | compile |
| --- | --- | --- | --- | --- |
| sum, 2cb5195 cap 4 | 149 ms | 4834 B | 52 | 2.4 ms |
| sum, 2cb5195 cap 8 | 29 ms | 5212 B | 65 | 2.8 ms |
| sum, policy 1 cap 4 | 24 ms | 1915 B | 27 | 1.6 ms |
| sum, policy 1 cap 8 | 25 ms | 2209 B | 31 | 1.5 ms |
| sum, node 24 | 55 ms | | | |
| bitwise, 2cb5195 cap 4 | 76 ms | 8590 B | | 6.9 ms |
| bitwise, 2cb5195 cap 8 | 69 ms | 15983 B | | 12.5 ms |
| bitwise, policy 1 cap 4 | 33 ms | 1540 B | 15 | 0.9 ms |
| bitwise, policy 1 cap 8 | 34 ms | 2168 B | 20 | 1.6 ms |
| bitwise, node 24 | 210 ms | | | |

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
