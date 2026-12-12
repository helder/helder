# JS engine: next architecture

Status: proposal. Measured against V8 with `apps/js/jitdb`.

## Goal

Match or beat V8: in steady state and at start-up, on every program in the
corpus. Every step is judged by jitdb's instruction counts first and
wall-clock time second.

## Where we stand (jitdb, instructions per workload run, V8 of node 24)

| | steady vs V8 | vs Maglev only | vs Sparkplug only | start-up vs V8 |
|---|---:|---:|---:|---:|
| acorn | 14× | 8.3× | 2.3× | 16× |
| parse5 | 14× | 8.5× | 1.0× | 12× |
| React render | 15× | 6.7× | 4.0× | 1.9× |

(V8's steady React run varies about 25% between collections; start-up is
the short run minus five steady runs.)

Helder's extra instructions, by cause: functions not compiled because
calls out of compiled code are slow (largest), slower compiled code, values
that are a number on one path and an object on another, falling back to the
interpreter. The interpreter is 60% of acorn's steady cost. Our compiler
spends 13× V8's instructions.

V8's opening: 49–75% of its steady cost is generic machinery (inline caches
for many-shaped objects, string building, built-ins).

## Principles

1. **One value representation everywhere:** NaN-boxed 64-bit words in every
   tier, the runtime, object slots and hxmc's GC. No number/object split, no
   boxing at tier boundaries.
2. **One frame layout and calling convention for all tiers:** JS calls JS,
   the runtime and other tiers directly, in hxmc's native convention. No
   Haxe crossing on hot paths.
3. **No hot code left in the interpreter:** a baseline tier that covers
   every bytecode and compiles fast.
4. **Code is immutable once written:** inline caches and feedback live in
   side tables that code reads (CacheIR-style), never patched into code.
5. **Cache-ready from the start** (the cache itself comes later):
   - per function, an unlinked part (bytecode, constants, layout: depends
     only on source and build) and a linked part (heap objects, shapes,
     feedback: per run);
   - no absolute addresses in code: heap constants, helpers and runtime data
     go through tables;
   - shapes and strings referred to by description or index, not by pointer;
   - the compiler takes serializable inputs (bytecode, a feedback snapshot);
   - bytecode and baseline code are cacheable; optimized code is per run.

## Tiers

| tier | input | cacheable | role |
|---|---|---|---|
| interpreter | bytecode | bytecode | cold code only |
| baseline | bytecode, templates | yes | everything warm; collects feedback |
| optimizing (MIR) | bytecode + feedback | no | hot code: speculation, inlining |

## Phases

1. **Parity.** Value representation, frames and calling convention in hxmc,
   baseline tier, a fast first-tier register allocator. Removes the top
   jitdb causes.
2. **Beat V8 where it is generic.** Shapes laid out per constructor or
   allocation site (a many-shaped read is one slot check); native fast paths
   for string building, allocation and common built-ins; doubles unboxed in
   object fields.
3. **Peak: match TurboFan.** Inlining, escape analysis, loop optimizations, guided by
   jitdb's "compiled, but slower code" rows.
4. **Cache.** Per-site bytecode and baseline code, as other browsers cache
   bytecode.

## Proving it early

Before the compilers exist:

1. **Hand-written target code.** For a few of jitdb's hottest functions
   (acorn's tokenizer, React's `pushStartInstance` and
   `escapeTextForBrowser`), write by hand, in C first, then in hxmc's IR, what this design
   would emit: NaN-boxed values, native frames, side-table inline caches.
   It must match or beat V8's instructions per call; if it can't, the
   design is wrong, and we find out before building it.
2. **A target per tier.** jitdb runs V8 (node 24, with Maglev) limited to
   each tier (`--max-opt=1` Sparkplug, `--max-opt=2` Maglev, then all), so
   each tier we build has a per-function target:

   | we build | measured against | gate |
   |---|---|---|
   | calling convention | V8's JS-to-JS call | ≤ 1.0× |
   | baseline tier | Sparkplug | ≤ 1.0× |
   | optimizing tier | Maglev, then TurboFan | ≤ 1.0× |
   | compile cost | V8's instructions per bytecode compiled | ≤ 1.0× |

3. **A vertical slice first:** frames, calling convention and a baseline
   tier for just the ops the slice's functions use, inside the real
   programs, so their jitdb rows move from "rejected" or "interpreted" to a
   number next to V8's.
4. **Coverage on every commit:** the share of steady-state instructions in
   functions the new tiers handle, and the gap per function. A fast slice
   proves the design can reach V8; coverage shows whether the engine does.

First result (`apps/js/jitdb/target`, acorn's tokenizer on identifiers and
keywords, instructions per token): the design's optimizing tier written by
hand runs 1,222 against V8's 2,999 (0.41×); its baseline tier runs 2,686
against Sparkplug's 23,166. Part of V8's cost is generic: it keeps acorn's
options object in dictionary mode (about 840 instructions a token). Without
that, it is still 0.57×. The same code compiled by hxmc first ran 1,562
(0.52× V8, 1.28× cc). hxmc's gaps were specific: deopts must be exits, loads
and stores need memory classes (shape word, slots), loop-carried store
forwarding, register pressure in loops, scaled-index addressing. With memory
classes, folded symbol offsets, value ranges and index addressing it runs
1,235 (0.41× V8, 1.01× cc).

Second kernel, React's server renderer on table cells (both engines compiling
on the main thread): V8 4,866 instructions a cell, its C model 4,176 as a
baseline tier and 1,682 as an optimizing one (0.35× V8), helder-js 54,770,
mostly interpreted. Its hot function, pushStartInstance, is 6,040 bytecode
words. Its 147 locals now share 20 slots (Coalesce), and with each join's
stack slots typed on their own MirJit compiles it (past its default length
limit, HELDER_MIR_MAX_LEN=8000): about 15% fewer instructions a cell, but no
faster on the clock. Its code is 0.9 MB (150 bytes a bytecode word, most of
it on the hot path: guards, inline string compares, the slots a call writes
back) and takes about a second to compile, four times as feedback
settles. The new tiers must take functions that size at a code size and
compile cost per bytecode near V8's, not only fewer instructions.

If a gate is missed, change the design part it measures (the value
representation or the inline caches for 1, the frame layout for calls, how
the baseline generates code), not the gate. If instruction counts improve but
wall-clock time doesn't, check how efficiently the hardware runs our code.

## Decided

- NaN-boxing: agreed. Values are NaN-boxed 64-bit words everywhere, as in
  principle 1.

## Open decisions (the user's, per AGENTS.md)

- The cache: where it lives, how it is partitioned, when it is cleared, how
  entries are verified.

## Measuring

jitdb's corpus grows beyond acorn, parse5 and React (TypeScript's compiler,
terser, a framework hydrating a page). JavaScriptCore and SpiderMonkey join
once they can be measured (see `apps/js/jitdb/README.md`).
