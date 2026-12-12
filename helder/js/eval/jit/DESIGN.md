# JS engine: next architecture

Status: proposal. Measured against V8 with `apps/js/jitdb`.

## Goal

Beat V8 on what pages run (short-lived scripts: start-up plus a few runs),
and be within 1.5× of it in steady state elsewhere. Every step is judged by
jitdb's instruction counts first and wall-clock time second.

## Where we stand (jitdb, instructions per workload run)

| | steady vs V8 | start-up vs V8 |
|---|---:|---:|
| acorn | 14× | 9× |
| parse5 | 10× | 12× |
| React render | 21× | 1.4× |

(V8's steady React run varies about 25% between collections.)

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
3. **Peak parity.** Inlining, escape analysis, loop optimizations, guided by
   jitdb's "compiled, but slower code" rows.
4. **Cache.** Per-site bytecode and baseline code, as other browsers cache
   bytecode.

## Open decisions (the user's, per AGENTS.md)

- NaN-boxing (previously declined as "step 4"); proposed again because hxmc
  can now change.
- The cache: where it lives, how it is partitioned, when it is cleared, how
  entries are verified.

## Measuring

jitdb's corpus grows beyond acorn, parse5 and React (TypeScript's compiler,
terser, a framework hydrating a page). JavaScriptCore and SpiderMonkey join
once they can be measured (see `apps/js/jitdb/README.md`).
