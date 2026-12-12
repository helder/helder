# JS engine: ranked plan (December 2026)

The order of work after the measurement pass, from the evidence in `apps/js/jitdb/MEASURE.md`
(where Helder's steady state goes), `TIERS.md` (tiers, compile cost, startup),
`apps/js/jitdb/ENGINES.md` (ant and LibJS), `apps/js/bench/V8V7.md` (the V8 benchmark suite v7) and the V8
reverse benchmark below. **M** = measured, **E** = estimate, **S** = read in source.
DESIGN.md's direction stands: one value representation, one frame layout and calling convention, one
compiler with budgets.

## Where we stand (callgrind, steady instructions per unit)

| | Helder | V8 | ratio |
|---|---:|---:|---:|
| react-cells, per cell | 21,019 (was 22,835) | 4,776 | 4.4× |
| acorn-words, per token | 17,505 (was 19,133) | 2,928 | 6.0× |
| V8 v7 suite (geomean vs node) | | | ~15× (was ~36×) |

V8's own count moves ~7% between runs: read ratios to that. The suite was ~36× behind before the call
work in `V8V7.md`. SlotsJit and tier1 are gone (user-approved): interpreter → MirJit everywhere.

## V8's sensitivity (M, callgrind, node 24.24.0)

| V8 with | React | acorn |
|---|---:|---:|
| everything | 4,437 | 2,727 |
| inlining off | +15% | +96% |
| escape analysis off | +7% | +2% |
| load elimination off | +6% | +8% |
| inline allocation off | +82% | +173% |

TurboFan inlines on these kernels: acorn `nextToken` ← readToken, readWord, fullCharCodeAtPos,
fullCharCodeAt, curContext, curPosition, Position, finishToken, updateContext, isIdentifierStart,
getKeyword; `readWord1` ← fullCharCodeAtPos, fullCharCodeAt, isIdentifierChar. React `Cell` ←
createElement, ReactElement; `pushAttribute` ← escapeTextForBrowser, pushStringAttribute.

## Ranked work

1. **Calls and inlining.** M: acorn makes ~45 compiled→compiled calls per token at ~175 Ir
   each (V8 without inlining: ~58), ~57% of its compiled code; V8 loses half its speed without
   inlining. Classic code (prototype methods, constructors, sloppy functions) went through the
   generic call path until `V8V7.md`'s fixes (Richards 3.1×, NavierStokes 3.9× fewer Ir). Next: cheaper
   direct calls (frame setup, argument kinds), then MIR inlining of small callees, starting with
   callees that have no effect before their bails (a bail resumes the caller at the call: no
   multi-frame deopt). E: acorn −30–50%.
2. **hxmc.Value (one tagged word).** M (hxmc prototype): numbers allocate nothing in fields,
   vectors, arguments and returns; field kernel 7.95 → 4.64 ns, GC stress 128.7 → 35.3 ns.
   M (Helder): kind bytes cost ~420–460 Ir per unit; every speculation bail is a number-or-object
   guess; recompiles are 57–64% of compile time. E: ~1,200 per acorn token from boxing, ~570
   from argument kind checks, most bails become local slow paths. First experiment (`apps/js/jitdb/VALUE.md`, object field
   slots behind `helder_word_fields`): acorn −1.1%, React +0.9%, V8 v7 +1.7%, nursery allocation −21%,
   17% of the estimate, because most writers still box and readers outside MirJit rebox. Next: every
   writer stores words, readers stop reboxing, then frames. Layout:
   option A (hxmc's own: Int prefix 0xFFFF, null 0, undefined/true/false static objects)
   recommended; the user's call.
3. **Allocation.** M: V8 without inline allocation is +82% / +173%; Helder's young-full bail costs
   ~39,000 Ir against a refill's ~33,000. Every allocation site in MirJit code should bump-allocate
   inline with a cheap refill path; Value removes number boxing entirely.
4. **Local slow paths instead of bails.** S/M (TIERS.md): ~277 of ~410 deopts are inline-cache misses that
   could continue in a generic helper today; the rest need Value. Cuts recompiles (57% of compiles).
5. **Runtime hot spots the JIT doesn't touch.** M: acorn's keyword regex 3,325 Ir per token vs V8's
   119 (regex work in progress); React's createElement 5,704 per cell vs 276 (`arguments`, for…in by
   shape, in progress); strings by kind in MEASURE.md.
6. **Compile cost and startup.** M: ~17k Ir per MIR instruction, ~1 G Ir of compile per kernel,
   short runs 2.6× slower than interpreting, 9–38× Maglev's compile time per function, JIT code never
   freed. A fast budget on the same pipeline (Value slots, no kind speculation, minimal passes, local
   register allocation; E: 10–20× cheaper) with the gates in TIERS.md, and a kill criterion: a template
   JIT if it can't get under ~10k Ir per word. ant's experience (ENGINES.md: MIR alone 3.7–5.4×
   slower and 140 MB before round 5 on React) says compile later and less.
7. **Code size.** M: bail stubs are 52% of pushStartInstance's 18 KB (TurboFan 5.4 KB), 13–19%
   elsewhere. Shared cold paths and compact deopt state; cold, so a memory and i-cache item.
8. **Interpreter (the no-JIT path).** M: Helder's interpreter runs 2.2–2.4× V8 Ignition's Ir; LibJS's
   build-time-compiled handlers, register bytecode and side-table caches run ~3× faster than Helder's
   interpreter natively (S/M, ENGINES.md). Matters for platforms without executable memory.

Not now: tracing JIT, persistent profiles (stored user data: the user's decision), compatible
layouts across shapes and function summaries (after inlining shows what's left), lazy basic block
versioning (with the fast budget, on Value).

## Open decisions (the user's)
- hxmc.Value's word layout: A (hxmc's) or B (the C models' JSC-style layout).
- arm64: lifting MirJit's cautious arm64 settings needs a Mac or an arm64 runtime to measure.
