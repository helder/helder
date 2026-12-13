# E34: the performance ceiling for matmul and nbody hot loops

Question: how far is jit2 from the best code its own value representation
allows, and how much of the gap to V8 is frontend (what MIR we build),
backend (what hxmc makes of MIR), jit2's representation, and JS semantics
any engine pays? Input to the Graph.hx decision (arch6 PLAN §6).

## Method

- `Ideal.hx`: hand-built MIR for `multiply(a, b, c, n)` (64x64 arrays of
  arrays) and `advance(bodies, n, dt)` (nbody's step, as a function),
  replacing the optimizing tier's MIR when `JIT2_IDEAL=<name>` (off
  otherwise). It goes through the same hxmc backend (isel, RA, emit;
  hxmc Opt off as in the tier) on jit2's own objects and words. Variants
  (`JIT2_IDEAL_V`):
  - `js`: every check JS semantics and jit2's words need, each at the
    outermost correct place (shape of every loaded object, bounds, holes,
    number tests), NaN canonicalized on every store;
  - `dbl`: number words checked to be doubles (one test, no select);
  - `rep`: `dbl` without the test, what a field/element representation
    system gives (valid only where `dbl` passed on the same data);
  - `floor`: no checks but the decode (not JS).
  A failed check raises a RangeError, so a clean run whose output equals
  node's validates the assumptions. All variants matched node; `dbl` failed
  on nbody's original data (body 0 has int 0 fields), so nbody is measured
  on a copy with body 0 at 1e-9 (same cost, checked against node on it).
- `bench/ceiling/ceil.c`: the same loops in C on the same word layout and
  semantics, compiled by gcc -O2 (no vectorization): a good backend on the
  same MIR. `-DREP`, `-DRAW` (raw doubles in fields: needs a GC that knows
  field layouts), `-DNONAN` (no NaN canonicalization). `plain.c`: plain C.
- Ir: callgrind, difference of two repetition counts (bench/ceiling/ird.sh,
  mk.py). Function entry warmed with n = 0 calls so that the ideal compile
  replaces the normal entry (no OSR); jit2's own numbers are the same with
  and without the warm-up. V8: instructions counted in `--print-opt-code`
  output (callgrind on node counts V8's helper threads: not usable), wall
  time by repetition difference. node 24, x86-64, a loaded 4-core host
  (wall times ±15%).

## matmul, per inner iteration (s += ai[k] * b[k][j])

| code | Ir | note |
|---|---|---|
| jit2 --graph today | 64.9 | |
| ideal js, hxmc | 51.4 | frontend overhead today: 13.5 (21%) |
| ideal js, gcc | 34.3 | hxmc backend: +17.1 over gcc on the same semantics |
| ideal rep, hxmc | 29.4 | |
| ideal rep, gcc | 23.3 | element representation known: -11 |
| raw doubles, gcc | 18.2 | DBL_OFF encoding: -5 |
| plain C | 7.1 | the JS semantics any engine pays here (b[k]'s shape, j's bound): ~11 |
| V8 (asm) | ~21 instructions in the loop | PACKED_DOUBLE_ELEMENTS, bounds not hoisted, interrupt check |

Wall: node 0.296 ms per multiply; gcc rep 0.290; gcc js 0.412; plain 0.101.
With an element representation and a backend at gcc's level, jit2's words
reach V8 on matmul.

hxmc's inner loop for `js` (51 instructions): 6 movabs re-materialized every
iteration, 4 register copies (index copies, the accumulator's phi copy), and
the decode as a branch-free select that converts the int arm every time
(13 per element). V8: no decode, no type test per element.

## nbody, per advance() call (10 pairs, 5 position updates)

| code | Ir | ns/call | note |
|---|---|---|---|
| jit2 --graph today | 5568 | ~300 | |
| ideal js, hxmc | 4164 | ~262 | frontend overhead today: 1404 (25%) |
| ideal js, gcc | 2966 | 145 | hxmc backend: +1198 (29%) |
| ideal rep, hxmc | 2234 | ~172 | |
| ideal rep, gcc | 1748 | 116 | field representation known: -41% |
| raw doubles, NaN canonicalized, gcc | 1173 | 79 | DBL_OFF encoding: -33% |
| raw doubles, no canonicalization, gcc | 884 | 47 | NaN canonicalization on 39 stores: -25% |
| plain C | 689 | 43.5 | |
| node / V8 | (pair loop ~75 instructions) | 64 | double fields in mutable boxes: no decode, no canonicalization, bi's boxes hoisted |

hxmc's pair for `rep` is 164 instructions against V8's 75: NaN
canonicalization as setcc/cmov (~48 for 6 stores), the encoding's add/sub
and gpr<->xmm moves (~28), SSE two-operand copies (8; V8 uses AVX
three-operand forms), movabs (5), the shape test (10 against V8's 4: the
object-type tag test exists because non-word objects' first word is not a
shape).

Compile and code: ideal `advance` 502 MIR, 2.6 KB, <1 ms; jit2's
recompiles of it 16-18K MIR, 88-101 KB, ~36 ms. `multiply`: 200 MIR /
0.9 KB against 949 / 3.8 KB. The frontend's excess is 25% in the loop but
~35x in code and compile time (exit states, generic paths per op).

## Attribution of the gap to V8

| | matmul | nbody |
|---|---|---|
| frontend (jit2 MIR vs ideal, same backend) | 21% of jit2's Ir | 25% of Ir; ~35x code and compile ms |
| backend (hxmc vs gcc, same MIR) | 33% of ideal's Ir | 22-29% |
| representation: int-or-double words | 32% (gcc) | 41% |
| representation: DBL_OFF encoding of doubles in words | 22% | 33% |
| NaN canonicalization (kept: memory safety) | not in the inner loop | 25% of the raw-double code |
| JS semantics any engine pays | ~11 Ir/iter (V8 pays ~14) | ~200 Ir/call |

Ceilings for jit2, wall time against V8:
- matmul: element representation + gcc-level backend = V8 (100%).
- nbody, today's word representation, field reps, gcc-level backend:
  116 vs 64 ns = 55-59% of V8. That is the ceiling while doubles in fields
  are DBL_OFF-encoded words and every store canonicalizes.
- nbody with raw double fields (a GC that scans by layout): 79 ns, 81%.
- nbody with raw double fields and canonicalization only where an arbitrary
  NaN payload can enter (as JSC's purifyNaN at typed-array and DataView
  reads; arithmetic only propagates payloads): 47 ns, 136%.
  The last two change GC safety and the NaN-boxing safety argument: user
  decisions, not implemented, not proposed for tonight.

## What this says about Graph.hx

1. A better frontend can win at most the frontend row: ~21-25% of loop
   instructions on these kernels, since the ideal MIR already has every
   check hoisted that is legal and no redundant guard. Graph.hx is not the
   main lever for steady-state numeric speed.
2. The larger steady-state levers are independent of the frontend:
   field/element representations (B1; 32-41%), the hxmc backend (22-33%:
   constants in registers, fewer copies, branchy rare-path decode and NaN
   check, three-operand AVX, loads folded into arithmetic), and the
   representation decisions above.
3. Where the frontend dominates is compile cost and code size: 35x the
   ideal on `advance`. That is the case for Graph.hx (or for exit tails
   shared per state and no generic code under feedback in the current
   walker), and it bears on DeltaBlue/raytrace, where compile and code
   size are a larger share of run time.
4. The ideal MIR here is what Graph.hx phase 1 should emit for these loops;
   Ideal.hx's variants are the go criteria: matmul <= 51 Ir (js) with
   today's backend, nbody <= 4200 Ir per call, <= 3 KB, <= 2 ms compile.

## Follow-up: AVX and the original nbody inputs (independent check)

An independent run of ceil.c with gcc -O2 -mavx -ffp-contract=off, no
vectorization, on the original inputs (body 0 at 0, 0, 0) reported 102.5 ns
against node's 98.9 ns, NaN normalization kept. Re-checked here
(`sed 's/{1e-9, 1e-9, 1e-9, 0, 0, 0, SM}/{0, 0, 0, 0, 0, 0, SM}/'`; outputs
equal node's -0.169089262755), interleaved runs, minimum of 5, loaded host:

| build | ns/call | Ir/call |
|---|---|---|
| node | 82.0 | |
| raw doubles, NaN normalized, -mavx / SSE | 80.1 / 80.8 | 1088 / 1173 |
| field rep on words (DBL_OFF), -mavx / SSE | 109.7 / 109.2 | 1678 / 1748 |
| js (int-or-double words), -mavx / SSE | 143.1 / 148.1 | |
| raw, no normalization (measurement only) | 46.6 | |

Agrees with the independent result: raw double fields with normalization
reach node (98-102%). AVX's three-operand forms save gcc 4-7% of Ir (the 8
movapd per call go) and 0-3% of time: move elimination makes the copies
cheap. hxmc's pair has the same 8 copies, so AVX alone is worth ~5% of its
pair instructions; the larger hxmc items stay the movabs re-materialization,
the select-form decode and NaN check, and the encoding's add/sub and
gpr<->xmm moves, which raw fields remove.

Decisions recorded (user, 2026-12-13): raw double fields and packed double
arrays with explicit GC-aware layouts are approved for development; all
memory-safety guarantees preserved; canonicalization kept at every boundary
where a raw double becomes a tagged word; stores into raw storage keep
normalizing NaN until the representation invariant is independently
validated. Graph.hx proceeds on compile-time and code-size objectives, with
ideal MIR as a reference target, not an absolute ceiling.
