# One execution library for hxmc and the JS engine

Design and investigation, Dec 16 2026, on `jit3`. Scope: one library,
written in Haxe, that hxmc (the Haxe compiler, `hxmc/`) and Helder's
JavaScript engine (`helder/js`, `bin/helder-js`) both use to interpret,
compile ahead of time, JIT and run hybrid code, and that other language
frontends can plug into. Hard bar: the JS engine on it is at least as fast
as today's jit3, with no regression in startup, RSS or compile cost.

This is the investigation phase: no engine or hxmc file is changed. The
spikes are in [`experiments/engine-library/`](../experiments/engine-library/README.md),
which also says how to reproduce every number below.

## Summary

**Recommendation.** Build one library: shared IR core, frame-state and
speculation model, register allocators, encoders, code installation,
tiering and deopt runtime. Give it **two backend modes**, not one:

- **quick** (JIT): jit3's design. Registers are allocated on op-level SSA
  values, then each op is expanded by its MacroAssembler lowering
  (`SsaLower`).
- **full** (AOT and top tier): ops are lowered to memory-level Mir, then
  hxmc's optimizer, instruction selection and `Regalloc` run.

Write each operation's semantics once, against a *stage*. The stage is
instantiated by Haxe's `@:generic` + `inline` as interpreter, MacroAssembler
and Mir builder. The frontend keeps its values, object model, GC, bytecode
and interpreter. It supplies its ops (a *dialect*) and how to rebuild its
frames on deopt.

**The spike's verdict: one backend cannot meet the bar.**

- Per byte of machine code produced, hxmc's Mir→LIR→Regalloc→x64 path
  costs **~2.8k host instructions**. jit3's Tier-2 register allocation and
  emission cost **~180**.
- That is about **15× per byte**; I estimate 5–10× per JS SSA op.
- jit3's Tier 2 already costs **32–76% of all instructions** in the
  fixed-iteration V8-v7 drivers.
- So hxmc's backend can serve only AOT and a rare top tier.

The same spike shows the quick mode's own biggest wins:

- Branch relaxation in the shared encoder (`hxmc.x64.Asm.finish`) is
  6–20% of all instructions executed.
- 75% of Tier-2 machine code is the cold tail: deopt stubs, out-of-line
  paths and constants.

**Decisions needed from the owner:** see [Owner decisions](#owner-decisions):

- where the library lives;
- W^X and which platforms may JIT;
- off-thread compilation;
- re-specializing AOT code at run time in the browser;
- the fixed-address code window;
- the soundness rule for TS facts;
- one collector or two.

**First three steps:** see [Migration](#migration):

1. Compile-cost gate plus the measured quick wins (relaxation, recompile
   churn).
2. Finish the MacroAssembler refactor, with its interface kept free of JS
   types.
3. Table-driven deopt with a language-neutral frame-state model.

## What exists (verified)

Checked against the sources at `a35db04` (jit3) and hxmc `771afbe`. Where
the brief and the code differ, the code wins:

| | hxmc | JS engine (jit3) |
| --- | --- | --- |
| IR | hxmc IR (ANF) → object-level Mir → memory-level Mir (SSA, `Mir.hx`: ~70 ops, `MTy` I32/I64/F64/V128, each value a class instance, ~110–120 B) | bytecode `Ir` (158 ops, register machine, 8 B/insn) → `SsaIr` (130 ops, `SsaRep` VAL/I32/F64/PTR/BOOL, class instances) |
| optimizer | `Inline`, `Escape`, `Sroa`, `LoopVersion`, `Opt` (GVN, store forwarding, condProp, LICM, unswitch), `Frames`, `MemLower`, `Fold`, `DivConst` | `SsaInline` (mono/bimorphic, budgets), `SsaSra` (with lazy materialization on deopt), `SsaOpt` (epoch-guard rewrite, LICM, dominator GVN, if-conversion, BCE, range narrowing, DCE, …) |
| guards, deopt | **none**: no guard, side exit or frame state in Mir. A tiered function's descriptor is swapped for later calls only ("frames running the interpreted code finish on it") | guards are instructions with a `deoptId`; `SsaDeopt` = bytecode pc + (vreg, SSA value) pairs + inlined-frame chain + virtual objects; per-deopt cold stubs → `H_DEOPT`/`H_DEOPT_INLINE` → interpreter; recompile up to 9 times, then Tier 1 |
| invalidation | none | epochs (prototype, globals, shapes) checked by cheap guards that GVN merges; no code patching, no dependency lists |
| register allocator | `Regalloc.hx`: linear scan on LIR, lifetime holes, no splitting, a spill re-runs the whole allocation (up to 64 rounds) | `SsaRegAlloc` (in `SsaIr.hx`): linear scan on SSA values, one interval each, no splitting, remat of constants |
| instruction selection | `IselBase` + `x64/Isel`, `a64/Isel`: Mir → LIR, folding loads and compares into operands | none as a pass: `SsaLower` (127 ops, both arches; `SsaX64`/`SsaA64` keep frames, call moves and deopt stubs) expands each op through a MacroAssembler surface |
| **encoders** | `hxmc.x64.Asm`, `hxmc.a64.Asm` | **the same**: `JitX64`, `JitA64`, `SsaX64`, `SsaA64` and `RegexJit` import `hxmc.x64.Asm`/`hxmc.a64.Asm`. The encoders are already shared; what is duplicated is the IR, the optimizer, the allocator and the selection |
| interpreter | Mir interpreter (`hxmc.rt.Interp`, register machine from `InterpGen`'s SSA colouring) | `Vm.interpLoop` over bytecode |
| tiering | `interp.Tier`: every 1024 calls (`HXMC_MIR_TIER`) a function is compiled with the full optimizer; **no OSR** (hxmc.md: mandelbrot, nbody not helped); **linux-x86_64 only** | interp → Tier 1 after 10 calls / 50 back edges (OSR); Tier 1 → Tier 2 at hot counts 4/16/64/every 256 and every 1024 Tier-1 calls; Tier-1 → Tier-2 OSR after 2000 loop passes; all synchronous |
| code memory | `macro.Loader`: `mmap` at **fixed addresses** in 0x40000000–0x7fff0000 so code reaches the image with rel32; 256 KB chunks, RW→RX by `mprotect` | `JitMem`: 4 MiB chunks (max 32), never freed; RW→RX per page on Linux/macOS x64, `MAP_JIT` + `pthread_jit_write_protect_np` on macOS arm64, VirtualProtect on Windows |
| GC | precise, generational, **copying**, shadow stack for references (`hxmc.rt.Gc`) | **non-moving** generational mark-sweep, conservative scan of native and VM stacks, exact roots for ICs and constants pinned in code (`jitPinnedVals`); remembered set + `wbStub` |
| frontends | `Main.beforeCodegen` seam: a frontend adds IR functions before codegen (`hxmc/test/frontend`) | — |

Sizes:

- hxmc's backend files total 24.2k lines (Mir…Driver), plus
  `InterpGen` 1.3k and `Interp` 1.3k.
- jit3's `helder/js/jit` totals 31.5k lines. Of the engine's 2.44 MB of
  text, the JIT is **1.06 MB** and Tier 2 alone ~0.74 MB.

### quench, as a reference

butaji/quench (Rust) was read as data. What carries over, and what does not:

- **Op definitions:** each op is a generic function over a `Stage` trait.
  - The interpreter (`Concrete`, word = `u64`), the copy-and-patch
    baseline (rows compiled by rustc into stencils) and the Cranelift
    JIT/AOT (`Emit`, word = an IR value) are its implementations.
  - A guard returns `Option<()>`: in the interpreter it is a test; in the
    emitter it is a branch.
  - The README counts 104 hand-written paths still outside this scheme.
- **Shapes, prototypes, callees, global cells:** code registers them as
  dependencies.
  - Retiring one sets an invalidation word.
  - Code reads the word at entry and after calls that may change the
    subject, and leaves at that pc.
- **TS types:** seeds, checked once at function entry or on the call edge.
  A failed check takes the generic path ("a wrong answer costs a fallback,
  never a wrong result").
- **Size and maturity:**
  - ~1M lines of Rust (the runtime alone 453k, plus a vendored Cranelift).
  - Their own cost table puts Cranelift at ~8000 Ir per IR instruction,
    close to what hxmc's full pipeline measures below.
  - Their JIT-on V8-v7 results are mixed (crypto at 0.07× of their
    target).

## Measurements

Machine: 4 vCPU Linux container. Builds: `bin/helder-js` from jit3 `a35db04`
(2.67 MB) and hxmc `771afbe` (`make hxmc`). Wall times are single runs and
noisy; callgrind instruction counts (Ir) are the stable metric.

### Baseline: jit3 today

V8-v7 (`node apps/js/v8v7.mjs --no-node`): **Score 34403**.

| Suite | Score |
| --- | --- |
| Richards | 36499 |
| DeltaBlue | 55136 |
| Crypto | 44382 |
| RayTrace | 88799 |
| EarleyBoyer | 50875 |
| RegExp | 7099 |
| Splay | 14717 |
| NavierStokes | 46551 |

Startup: an empty script takes 0.37 ms inside the process and 12.7 MB
RSS.

Per program (`helder-js --stats`, RSS by `getrusage`):

| program | total ms | JIT compile ms | compile share | RSS MB |
| --- | --- | --- | --- | --- |
| linalg_fft | 40 | 16.6 | **41%** | 22.8 |
| json_roundtrip | 55 | 18.3 | **33%** | 19.0 |
| expr_parser | 132 | 38.5 | **29%** | 27.5 |
| raytracer | 80 | 21.6 | 27% | 27.1 |
| query_engine | 62 | 11.8 | 19% | 22.5 |
| pathfind | 88 | 11.2 | 13% | 17.3 |
| automata | 88 | 8.7 | 10% | 18.7 |
| text_stats | 315 | 13.0 | 4% | 58.8 |
| bytecode_vm | 661 | 14.9 | 2% | 21.2 |
| V8-v7 suites (each ~2–4 s) | | 13–94 | 0.6–4% | 13–313 |

Short programs are where compile cost decides the result: a third of
linalg_fft's and json_roundtrip's time is the JIT.

### Spike 1: where jit3's Tier 2 spends its compile time

Fixed-iteration drivers of the V8-v7 sources (no timing loop, so the work
is deterministic) under callgrind, with a symbolized engine
(`build.mjs --symbols`). Tier-2 compile = `SsaX64.compileAt`, inclusive.

| | richards ×200 | deltablue ×100 | crypto ×3 |
| --- | --- | --- | --- |
| program Ir | 448M | 1,223M | 669M |
| Tier-2 compiles | 26 | 115 | 90 |
| SSA instructions after optimization | 6,105 | 23,338 | ~10.9k |
| **Tier-2 compile Ir (share)** | 145M (**32%**) | 935M (**76%**) | 347M (**52%**) |
| ↳ build: inline + SRA + opt | 97M | 588M | 206M |
| ↳ register allocation | 11.4M | 51.1M | 29.0M |
| ↳ emit (lowering, encoding, stubs) | 36.3M | 294M | 110M |
| Tier-2 code bytes | 249 KB | 1,986 KB | 772 KB |
| bytes per SSA instruction | 41 | 85 | 71 |
| compile Ir per SSA instruction | 23.8k | 40.1k | ~32k |
| **RA + emit Ir per code byte** | **192** | **174** | **180** |
| `hxmc.x64.Asm.finish` share of all Ir | **6.0%** | **13.6%** | **19.5%** |
| Tier-2 code after the last `ret` (cold tail) | 75% | 74% | |

Findings:

- **The optimizer, not the backend, dominates.** Inline, SRA and opt are
  65% of Tier-2 compile. Allocation (`hx_apush_slow`, `hxmc_zero`) and
  sorting (`Arr.sortWith`) are 5–13% of all Ir: the IR is many small
  objects and growing arrays.
- **Recompiles multiply it.** On richards one function was compiled in
  Tier 2 ten times (`--jit-map`: ten `#28[T2]` bodies of 11–20 KB).
- **Branch relaxation is the single biggest hot spot.**
  `Asm.finish` iterates to a fixed point, binary-searching every fixup on
  each pass. Most fixups are jumps into the cold tail and can never become
  short.
- **Three quarters of the machine code is cold.** Per-guard deopt stubs
  (storing each live value into the interpreter's registers), out-of-line
  slow paths and the constant pool. This is code size, RSS and emit time.

### Spike 2: hxmc's backend on the same algorithm

`experiments/engine-library/richards/Richards.hx` is V8's richards ported
line by line to typed Haxe.

- **hxmc's native tier** (`HXMC_RUN=mir`, `--run`): the default tier
  compiles 8–10 functions (2.2–3.2 KB) in 1–2 ms.
  `HXMC_MIR_TIER=native` compiles all 39 reached functions (10.2 KB) in
  **5–8 ms** of wall time.
- **Callgrind:** the tier maps code at a fixed address that valgrind
  occupies, so it cannot run under valgrind. The same `Driver.compileFunc`
  pipeline was measured on an AOT build of the program instead: 561
  functions, the program and the std it reaches, module cache off, the
  re-exec'd child traced.

| hxmc `compileFunc` | optimizer on | off (`-D hxmc.opt=0`) |
| --- | --- | --- |
| total Ir | 1,064M | 622M |
| ↳ `MirBuild.objects` (IR → object Mir) | 191M | 185M |
| ↳ `Opt.run` + `Opt.lowered` | 311M | — |
| ↳ `Regalloc.run` | 198M | 221M |
| ↳ `IselBase.select` | 75M | 92M |
| ↳ `x64.Emit.func` | 101M | 87M |
| Mir values / LIR instructions | 50,518 / 72,587 | 60,225 / 81,170 |
| code bytes (from the symbol table) | ~135 KB | ~149 KB |
| backend (isel + RA + emit + layout) Ir per LIR instruction | 5.3k | 5.1k |
| **backend Ir per code byte** | **~2.85k** | **~2.78k** |
| whole pipeline Ir per code byte | ~7.9k | ~4.2k |

**Verdict.** hxmc's backend costs ~2.8k Ir per byte of code, against
jit3's ~180. That is ~15× per byte with the optimizer off.

- **Per byte flatters jit3:** its cold stubs are cheap to emit.
- **Per IR op is just as bad:**
  - A JS SSA op becomes 41–85 bytes, or ~10–20 hxmc-sized LIR
    instructions at ~3–4 bytes each. Through hxmc's backend at ~5.2k Ir
    each, that is ~50–100k Ir per JS op.
  - jit3's RA and emit cost 7.8–14.8k Ir per op: **5–10× less**.
  - This is an estimate from size ratios, not a lowering of the same
    functions.
- **The direction holds either way:** feeding JS ops lowered to memory
  level through hxmc's Mir→LIR→Regalloc→encoder path would multiply
  Tier-2 compile cost several times. Tier-2 compile is already 32–76% of
  these drivers and up to 41% of the short programs.
- **Two ways out:**
  - keep allocating on op-level SSA and expanding late (jit3's design);
  - rewrite hxmc's backend for a speed it was not built for (class-heavy
    LIR at ~110 B per instruction, liveness by worklist, spills that
    re-run allocation).
- **Recommendation:** the first, as the library's quick mode. hxmc's own
  plan for "a cheap first tier" (plans/compiler.md: the formatter's cold
  build spends 70–100 ms compiling run-once functions) needs the same
  thing.

**Code quality, for the other direction.**

| richards ×2000 | ms |
| --- | --- |
| typed Haxe, AOT by hxmc | ~125 |
| JS on jit3 (helder-js, including compile) | 200–215 |
| node 22 | 185 |

hxmc's full optimizer on statically typed code beats both JITs. This is
what compiled TypeScript stands to gain from the full mode when the
checker's types hold.

### Spike 3: one definition per operation, in Haxe

`experiments/engine-library/onedef/OneDef.hx` writes one operation once,
against an interface `Stage`. The operation is "load slot k of an object
after a shape check, then add with overflow check": the fast path of
`GET_PROP`+`ADD` at a monomorphic site.

```haxe
@:generic public static inline function loadAdd<S:Stage>(s:S, o:Int, sid:Int, k:Int, y:Int):Int {
	var sh = s.shapeOf(o);
	if (!s.guardEq(sh, sid)) return 0;
	var v = s.slot(o, k);
	return s.addOvf(v, y);
}
```

It is instantiated twice in one program:

- **`Concrete` (the interpreter):** it computes `o.f + 2 = 42` and takes
  the slow path on a wrong shape or on overflow.
- **`X64` (an emitter over `hxmc.x64.Asm`):** it produces

  ```
  mov (%rdi),%r8d ; cmp $7,%r8d ; jne deopt ; mov 8(%rdi),%r9d ; add %esi,%r9d ; jo deopt ; mov %r9d,%eax ; ret
  ```

hxmc's Mir dump of `main` (`-D hxmc.dump=F_OneDef_main`) shows **no call
to any `Concrete.*` or `X64.*` method**:

- the interpreter instantiation is straight-line code over the heap
  array;
- the emitter instantiation is direct calls to `Asm.aluRI`, `jcc`, `op`.

So Haxe needs no macros for quench's idea: `@:generic` makes the copy and
`inline` removes the stage.

## Recommended architecture

```
 frontends                                   library (hxmc.exec, language-neutral)
 ─────────                                   ─────────────────────────────────────
 Haxe:  typed AST → hxmc IR → Mir dialect ─┐
 JS:    source → bytecode (Ir) → JS dialect ┼─► SSA core: blocks, phis, values, op table (effects, mayGc, deopt)
 TS:    checker types → facts on JS dialect ┘       │   speculation: Assume(level), Depends(dep), FrameState
                                                    │   passes, each with a cost tier: inline, GVN, LICM,
 dialect ops: semantics written once per Stage      │   escape/SRA (materialize in frame states), DCE, BCE
   Concrete  → frontend's interpreter               ├─► quick backend: RA on op-level values + MacroAssembler
   MacroAsm  → quick backend expansion              │     expansion (today's SsaLower), table-driven deopt
   MirStage  → memory-level Mir for full backend    ├─► full backend: memory Mir → Opt → Isel → Regalloc
                                                    │     (today's hxmc pipeline), AOT objects or loaded code
 frontend runtime: values, objects, GC,             ├─► encoders (hxmc.x64.Asm / a64.Asm: shared already)
   interpreter, ICs/profiles, deopt                 ├─► CodeSpace: install, W^X, icache, unwind/stack
   materialization into its own frames ◄────────────┤     tables, invalidation words, freeing
                                                    └─► tiering + deopt/OSR runtime (counters, policy,
                                                          register-saving deopt entry → frontend callback)
```

### What is the library, and what is the frontend's

| layer | owner | why |
| --- | --- | --- |
| SSA core (CFG, values, phis, use lists, dominators, loops), as flat arrays | library | both have one; jit3's and Mir's are near-isomorphic (`SsaRep` VAL/PTR/I32/F64/BOOL ↔ `MTy` I64/I64/I32/F64/I32 plus a type tag) |
| op table: effects, may-GC, needs frame state, cost, and per-stage lowering | library mechanism, ops from the frontend | object-level Mir ops are hxmc's dialect, `SsaOp` is JS's; memory-level ops are shared |
| speculation model (`Assume` at confidence levels, `Depends`), frame states, virtual objects | library | only JS has it today; Haxe needs it for OSR and run-time-loaded code |
| passes | library, budgeted per tier | GVN, LICM, inlining, SRA exist twice today |
| register allocators (quick: op-level; full: LIR) | library | two modes, measured above |
| MacroAssembler and per-op expansion | library interface, op bodies from the dialect | `SsaLower` today |
| instruction selection for memory Mir | library | hxmc's `Isel` |
| encoders | library | already shared |
| CodeSpace (allocation, W^X, icache, unwind registration, freeing) | library, policy from the embedder | `JitMem` and `Loader.loadNative` do this twice, with different rules |
| tiering policy and deopt/OSR runtime | library mechanism, thresholds from the frontend | |
| interpreter | frontend (JS: bytecode `Vm`; Haxe: the Mir interpreter, which the library can offer to frontends without one) | the deopt target must be the frontend's own frames |
| values, object model, shapes, ICs, profiles | frontend | NaN-boxing and Haxe's layouts differ; RUNTIME.md decision 1 ties TS to JS's |
| GC | frontend, behind a `GcPolicy` the backends read | see [GC and heaps](#gc-and-heaps) |

### One SSA IR for static and dynamic languages

Yes. The evidence is that both IRs already share their memory level:

- `SsaLower`'s 127 ops are loads, compares, branches, integer and
  floating-point arithmetic, conversions and helper calls.
- Mir's memory level is the same list.

What differs is the object level, which is per-language by nature. So the
library IR is SSA with **dialect ops** from the frontend, lowered by the
frontend's op definitions. Guards and deopt are first-class, at four
levels:

| level | source | code emitted | on failure |
| --- | --- | --- | --- |
| **Static** | Haxe's types, proven facts | nothing | cannot fail |
| **Fact** | TS checker types, JSDoc | one check where a value enters typed code (function entry or call edge, as quench) | take the generic path (bytecode or the untyped body); never deopt-loop; counted, and the function stops trusting that fact |
| **Speculative** | profiles (ICs, `sawDbl`, call ICs, elements kinds) | a guard with a frame state | deopt to the frontend's interpreter, re-profile, recompile with a budget (today: 9) |
| **Depends** | shapes stable, prototype chains, constant globals, single callees, class hierarchies loaded at run time | no per-use code; the function records the dependency; code checks one invalidation word at entry and after calls that may run arbitrary code | the dependency is retired, the word set, running frames leave at their next check, entry goes back to the stub |

Two rules hold at every level, and both are safety rules (AGENTS.md):

- **A Fact or Speculative assumption never removes a memory-safety
  check.** Only checks that select a fast path may go. A wrong TS type
  costs a fallback, never an out-of-bounds read: bounds, tags before raw
  loads, and checks of an elements kind before raw stores stay. This is an
  [owner decision](#owner-decisions) to confirm.
- **Depends replaces today's epoch guards.** jit3 compares the
  prototype, globals and shape epochs as guards that GVN merges. The
  library makes them dependencies with one word per code object. That
  removes guards from hot paths and needs no code patching.

### Frame states

The library's `FrameState` is jit3's `SsaDeopt` made language-neutral:

```
FrameState { kind: frontend-defined frame kind (JS bytecode frame, Mir interpreter frame, …)
             code: frontend's code id (Proto id, Mir descriptor), pc: resume point
             slots: [(slot index, Value | VirtualObject | Constant)]
             parent: FrameState? (inlined frames), extra: frontend payload (catch register, ctor this, return register) }
```

The quick backend stops emitting a stub per deopt point. It emits:

- **one shared deopt entry per function**: save all registers and the
  spill area, pass the deopt id;
- **a compact table** per deopt id: where each slot's value lives
  (register, spill slot, constant, or virtual object).

The library's runtime decodes the table. For each frame, innermost
first, it calls the frontend's `materialize(frameState, values)` and
resumes in the frontend's interpreter.

- **This targets the cold tail measured above** (75% of Tier-2 bytes)
  and the emit time spent producing it.
- It is how V8 and JSC do it, and what jit3's `H_DEOPT_INLINE` already
  does at run time.
- The [first steps](#migration) include it.

## One definition per operation

[Spike 3](#spike-3-one-definition-per-operation-in-haxe) shows the
mechanism. The plan is three stages over the same op bodies:

| stage | word is | guard is | used by |
| --- | --- | --- | --- |
| `Concrete` | a value (`I64` for JS's NaN boxes) | a test; failure returns to the op's slow path | the frontend's interpreter (`Vm` handlers) |
| `MacroAsm` | a register given by the quick allocator | a branch to the function's deopt entry (table entry recorded) | quick backend; also Tier 1 (a baseline JIT = the same expansions with a fixed register convention) |
| `MirStage` | a memory-level Mir value | a Mir guard op with a frame state | full backend: AOT and top tier |

**What carries over.** `SsaLower` is already the `MacroAsm` stage for all
127 of Tier 2's ops: guards, integer and double arithmetic, compares,
conversions, property and element access, calls. Its `SsaGen` surface
becomes the `MacroAsm` stage interface. Tier 1's op bodies are in
`JitLower` over the same MacroAssembler (111 of its 125 IR ops; frames,
returns and jump tables stay per arch). The
interpreter handlers of the same ops are the `Concrete` stage, written
from the same bodies.

**What is per tier, as in quench:**

- the stage implementations;
- slow paths: helper calls into the runtime, the same function for every
  tier;
- the decision of what to inline.

Quench's experience is that rows cover the fast paths and slow paths stay
hand-written (104 such paths). That is fine: a slow path is a call, and a
call is one stage operation.

**Cost to watch.** `@:generic` copies an op once per stage, so binary
size grows with ops × stages. Only fast paths are written this way (today
SsaLower's first 56 ops were 20 KB of code), so this stays small. The interpreter
must not get slower: the spike shows the `Concrete` copy inlines to plain
code, and the V8-v7 `--no-jit` run is the gate.

## Backends and compile speed

| | quick (JIT Tier 2, also Haxe's "cheap first tier") | full (AOT, top tier) |
| --- | --- | --- |
| input | op-level SSA (dialect ops) | memory-level Mir from `MirStage` |
| passes | inline (budgeted), GVN, DCE, SRA where it pays; no LICM rounds or loop versioning by default | hxmc's `Opt`, `Escape`, `Sroa`, `LoopVersion`, `Frames`, … |
| register allocation | linear scan on op values (jit3's `SsaRegAlloc`) | `Regalloc` on LIR |
| selection | per-op MacroAssembler expansion | `Isel` |
| deopt | shared entry + table | Mir guard ops with frame states, lowered to the same table format |
| measured cost | RA + emit ~180 Ir/byte today; ~100 is reachable with the fixes below | ~2.8k Ir/byte backend, ~4–8k with optimizer |

The library **must** keep the quick mode at today's speed or better. Its
first improvements are measured:

1. **Branch relaxation** (`hxmc.x64.Asm.finish`): 6–20% of all
   instructions in the drivers.
   - Classify a fixup as permanently long once its distance exceeds what
     all remaining shortening could save (most jumps into the cold tail).
   - Or emit cold-tail jumps as rel32 without relaxing them.
   - This is a change in hxmc's encoder, which the JIT shares: hxmc's
     owners and the JIT session.
2. **Recompile churn**: richards compiled one function ten times. Cap
   recompiles per function by Ir spent, not by count, and make deopt
   re-profiling coarser.
3. **The cold tail**: table-driven deopt (above).
4. **Allocation in the compiler**: flat arrays (struct of arrays) for
   instructions and use lists instead of an object per instruction and
   growing `Array`s. This is 5–13% of all Ir today, and hxmc's Mir pays
   the same (~110–120 B per `MIns`).
5. **Optimizer budgets**: 65% of Tier 2 is the optimizer. Give each pass
   a cost tier and run the expensive ones only for functions that stay
   hot after their first Tier-2 compile. `SsaOpt` (10% of richards' Ir)
   and inlining (9%) are the largest pieces.

**Off-thread compilation** would take compile time off the main thread
entirely, but it is a security decision (below). The design keeps the
compiler free of global mutable state so that it stays possible: IR in
arenas, installation as a separate step.

## Deopt targets and OSR per language

- **JS and TS.** The engine's bytecode interpreter, as today. A frame
  state is (Proto id, pc, bytecode register ← value). Inlined frames chain
  through `parent`, and virtual objects are materialized by the engine
  (`H_MAT_OBJ`). Exceptions resume at a handler pc (`catchReg`).
- **Haxe.** The Mir interpreter.
  - `InterpGen` colours each Mir SSA value into an interpreter register,
    so a frame state is (descriptor, interpreter ip, register ← value).
  - Two additions to `InterpGen`:
    - an ip map from Mir instruction to bytecode offset at each point
      that can deopt;
    - frames that can be entered at such an ip.
  - **What Haxe gains:**
    - **OSR**: entering native code in the middle of an interpreted loop
      is the inverse mapping, and the feature hxmc's tier lacks
      (mandelbrot, nbody in macros);
    - speculative devirtualization and inlining in Mir macros and
      `--run`, where classes are loaded at run time: `Depends` on the
      class hierarchy;
    - hot reload (`docs/dev.md`): retire code whose class changed.
  - Statically compiled Haxe needs no deopt at all.
- **Other frontends.** They provide an interpreter frame kind and
  `materialize`, or use the Mir interpreter as their interpreter and get
  deopt and OSR for free.

## Hybrid execution

**AOT TypeScript that can be re-specialized** (RUNTIME.md decision 1:
compiled TS makes and reads the engine's own Heap objects):

- **Compiling.** `tsc/lower` produces the JS dialect with the checker's
  types as **Fact** assumptions. The full backend compiles it. Field and
  shape accesses on class instances become shape checks plus loads at
  constant offsets, as RUNTIME.md describes.
- **What the AOT object keeps for each function:**
  - **its bytecode**, or the source to rebuild it: the engine needs the
    source for `Function.prototype.toString` anyway;
  - **its facts table** (parameter, field and return facts);
  - **a deopt table** for each Fact check;
  - **a counter**.
- **When a Fact fails**, the call takes the bytecode path, as page code
  does. No AOT code is patched.
- **Re-specializing.** When the bytecode path or a hot AOT function
  profiles to something better, the quick JIT compiles it from bytecode,
  seeded with the facts as Speculative assumptions.
  - Its `Fn`'s entry is then repointed: the native-entry `Fn` kind
    RUNTIME.md asks for, an entry word read on every call.
  - Whether the browser may do this at all is an
    [owner decision](#owner-decisions). The fallback is AOT plus
    interpreter, with no executable memory made at run time.
- **First version:** AOT code with Facts only and no Speculative guards.
  It needs deopt only at entry checks, which is a plain call to the
  bytecode path.

**Haxe macros and `--run`** keep their pipeline: Mir interpreter, then
the tier. The tier moves onto the library:

- its installation, `CodeSpace` instead of `Loader`'s fixed window;
- its policy, with back-edge counts;
- OSR and deopt as above;
- the quick backend for functions run a few times, as hxmc's own plan
  asks.

**Interpreted code tiering up into the same backend:** the JS bytecode
→ dialect builder (today's `SsaBuilder.buildRaw`) and the Mir → dialect
identity both feed the one SSA core. Tier 1 stays a template JIT made of
the same `MacroAsm` expansions with fixed registers.

## GC and heaps

**Several collectors behind one interface, not one collector.** The
reasons, from the code:

- **JS's collector is non-moving and scans stacks conservatively**
  (`Gc.hx:25-31`). This is what lets jit3 and compiled TS keep raw
  pointers in registers with no stack maps (RUNTIME.md: "compiled code's
  locals need no stack maps"). Making it precise and moving means stack
  maps through Tier 1, Tier 2, AOT and the interpreter, and every
  `@:hxmc.unsafe(gc)` helper. That is a rewrite with no measured gain for
  the bar.
- **hxmc's collector is precise and copying, with a shadow stack**,
  tuned for the compiler's workloads (nursery sizing, TLABs, prefault).
  Compiled Haxe's code assumes it (`MemLower` emits the barriers and
  shadow-stack traffic).
- **Both already live in one process** (the browser: engine Heap
  objects, Haxe objects for everything else). Decision 1 means TS objects
  are JS heap objects, so a third collector is not needed.

**What code generation needs from a collector** is the library's
`GcPolicy`:

- **root strategy** for compiled frames: `Conservative` (JS; nothing
  emitted), `ShadowStack` (hxmc; slots and spills around GC points, as
  `MemLower` does), or `StackMaps` (reserved, for a future precise JS
  collector);
- the **inline allocation sequence**: the bump pointer and limit
  locations, `Heap.ctl` or the TLAB, and the slow-path symbol;
- the **write barrier**: where the young/old test reads, and the stub
  that saves registers (`wbStub`);
- **where collection may happen**: the op table's `mayGc`;
- **constants embedded in code**: `jitPinnedVals` for JS, folded roots.

**A measured note for the GC owners.** GC is 18% of earley-boyer's time
and 33% of splay's, and sweep is about 60% of it (`--stats`: sweepMs 421 of
gcMs 736; 427 of 704). Lazy or concurrent sweeping is a separate win; it
is not needed for the library.

## Migration

Every step lands green: `bun run test`, `apps/js/test` against node 24,
test262 `--engine` never down, V8-v7, the nine programs, `validate.mjs`.

It also lands **with a compile-cost gate**: the callgrind Ir of the
Tier-2 compile on the three drivers (spike 1) must not rise. jit3's
speed, startup (empty script) and RSS (the nine programs) must not get
worse. The JIT session owns `helder/js/jit/*` and the runtime session
`helder/js/*`, so engine steps are theirs. This plan orders them.

| # | step | size | carries over | gate / evidence |
| --- | --- | --- | --- | --- |
| 1 | **Compile-cost gate and quick wins.** Split `compileMs` by tier and count SSA instructions in `--stats`; commit the callgrind driver (the `measure.sh` here). Fix branch relaxation in `hxmc.x64/a64.Asm.finish` (hxmc). Cap recompiles by cost. | ~300 lines | everything | expected −6…−20% of all Ir on the drivers from relaxation alone; Tier-2 compile Ir down |
| 2 | **Finish the MacroAssembler refactor** (continue it). Move calls, prologue/epilogue, fast entry, parallel moves, the constant pool and Tier 1's op bodies into `SsaLower`. Keep the interface free of JS types: tags, offsets and helper ids come in as constants from the dialect. | ~3–5k lines moved, net negative | `SsaLower`, both backends' MacroAssembler halves | code hash (`HELDER_CODE_HASH`) unchanged where intended; no Ir change |
| 3 | **Table-driven deopt and a language-neutral `FrameState`.** One deopt entry per function plus a table, decoded by a runtime that calls the engine's `materialize`. `Depends` with an invalidation word, replacing epoch guards where they are per-use. | ~2k lines | `SsaDeopt`, `SsaDeoptChain`, `H_DEOPT*`, `hMatObj` | Tier-2 code bytes down (cold tail is 75%), emit Ir down, RSS of programs down |
| 4 | **Extract the library** (`hxmc.exec`, where the owner decides). Move in the SSA core (as flat arrays), op table, quick RA, `MacroAsm` interface, `CodeSpace` (from `JitMem`, with `JitMem`'s W^X rules), deopt runtime and tiering counters. The JS engine imports it. | mostly moves; ~6k lines | `SsaIr` core, `SsaRegAlloc`, `JitMem`, `SsaLower` | binary size ±0; Ir and code hash unchanged |
| 5 | **Ops written once.** Make the `SsaLower` ops stage-generic, and the `Vm` handlers of the same ops their `Concrete` copies, guards and arithmetic first. | per op; the first 56 ops ~1.5k lines | interpreter and Tier-2 semantics | V8-v7 `--no-jit` and with JIT unchanged; test262 unchanged |
| 6 | **Haxe onto the library.** hxmc's tier installs through `CodeSpace` (no fixed window inside the browser), uses the quick backend for functions run a few times, and gets deopt/OSR into the Mir interpreter. Mir gains guard and frame-state ops (hxmc's owners). | ~3k lines in hxmc | `interp.Tier`, `Loader.loadNative`, `InterpGen` | hxmc's `make mir-check`; mandelbrot and nbody as macros get faster (OSR) |
| 7 | **The full mode for JS dialects.** `MirStage` copies of the ops lower JS and TS to memory Mir for hxmc's pipeline. Then AOT TS (RUNTIME step 7) and an optional top tier for long-running hot functions, off by default until it wins on V8-v7. | ~4k lines | hxmc's optimizer and `Isel` | AOT TS programs vs their JIT runs; richards-style typed code (spike 2: ~125 ms AOT vs ~205 ms JIT) |
| 8 | **Converge the optimizers.** One GVN, LICM, inliner and SRA over the library IR, each measured per pass with callgrind; delete the duplicate. | large; pass by pass | the better of each pair, by measurement | per-pass Ir and code quality on both suites |

### The MacroAssembler refactor: continue

The in-progress refactor moves Tier-2 ops into `SsaLower` over a small
MacroAssembler interface; Tier 1's op bodies are done (`JitLower`), and
call frames, prologue and deopt stubs are still to do. **It should continue.** It is step 2 above and the quick
backend's foundation. hxmc's instruction selection does not replace it:
spike 2 shows selection at the LIR level is too slow for the JIT. hxmc's
selection is kept only in the full mode.

**Two changes to how it continues:**

- **Keep JS out of the interface.** No `Val` or `Gc` types in `SsaGen`'s
  surface. `untagChecked(d, s, tag, deopt)` already takes the tag as a
  number, and helper calls should go by id. That keeps the interface
  movable into the library in step 4 unchanged.
- **Do deopt stubs in step 3's shape, not today's.** Moving today's
  per-guard stubs into `SsaLower` would be moved twice. Do the shared
  entry plus table instead.

## Costs

- **Source.**
  - Steps 2–4 move code rather than add it. Net growth is the frame-state
    runtime and table decoder (~1–2k lines).
  - Step 6 adds ~3k lines to hxmc (guards and frame states in Mir,
    InterpGen ip maps, OSR entry).
  - Step 7 adds the `MirStage` copies (~4k lines).
  - Step 8 deletes about one optimizer's worth: jit3's `SsaOpt`, `SsaSra`
    and `SsaInline` total 5k lines.
- **Binary.**
  - Today jit3's Tier 2 is ~0.74 MB of helder-js's 2.67 MB; the whole JIT
    is 1.06 MB.
  - hxmc's full pipeline for one architecture (Opt, Escape, Inline, Sroa,
    LoopVersion, Fold, Frames, MemLower, Regalloc, Isel, Emit) is
    ~0.73 MB in the hxmc tool. It also depends on `hxmc.ir`'s types and
    facts, which would have to be split off.
  - **So step 7 in the browser binary costs about +0.75 MB (+28%)**,
    unless the full mode is AOT-only (in the compiler, not the browser),
    which is the recommendation.
  - Steps 1–5 are size-neutral, and step 3 shrinks code memory at run
    time.
- **Startup.** No eager initialization in the library: op tables are
  static data, and `CodeSpace` maps its first chunk on first compile, as
  `JitMem` does today. Gate: the empty script's 0.37 ms and 12.7 MB.
- **RSS.** Tier-2 code is 0.25–2 MB per V8-v7 driver and is never freed
  (`JitMem`). Step 3 cuts it by most of the cold tail. Freeing retired
  code needs `CodeSpace` to know when no frame runs it (on-stack code
  scan at GC), and that is a later step.
- **Compile.** Steps 1 and 3 reduce compile cost. Steps 4–5 must not
  change it. Step 7's full mode is opt-in per function and AOT.

## Owner decisions

These touch safety (AGENTS.md: executable memory, what runs with whose
rights). None is settled here. Each has options and, where the evidence
supports one, a recommendation.

1. **Where the library lives and under what license.**
   - **Options:**
     - (a) in hxmc as `hxmc/src/hxmc/exec`, MIT like the rest of the
       hxmc target;
     - (b) in helder as `helder/exec`, with hxmc depending on it;
     - (c) its own repository.
   - hxmc's IR is "internal, can change in any version" (docs/hxmc.md,
     "Frontends"). A shared library makes it a contract.
   - **Recommendation:** (a), because the full backend and encoders are
     hxmc's. It would need a stability promise for the `exec` package
     only.
2. **W^X and which platforms may JIT** (today in `JitMem.hx`).
   - **Options:**
     - (a) keep `JitMem`'s rules for everything the library installs:
       RW→RX per page, `MAP_JIT` with per-thread write protect on macOS
       arm64, VirtualProtect on Windows, no JIT elsewhere;
     - (b) dual mapping (RX view plus a separate RW view);
     - (c) no run-time code in the browser's content processes, only the
       interpreter and AOT.
   - hxmc's `Loader` makes a shared last page briefly non-executable,
     which is safe only single-threaded. It must not be the policy inside
     the browser.
3. **Off-thread compilation.**
   - **Options:**
     - (a) none, as today;
     - (b) a compiler thread that produces bytes, with installation and
       permission changes only on the owning thread;
     - (c) an out-of-process compiler.
   - (b) needs the compiler free of shared mutable state, which the
     design keeps possible. It also needs (2)'s rules to hold with
     another thread running.
4. **Re-specializing code at run time inside the browser**, including
   JIT-compiling AOT-compiled TS such as the browser chrome.
   - **Options:**
     - (a) allowed wherever (2) allows JIT;
     - (b) only in content processes, never in the chrome or privileged
       processes;
     - (c) never: AOT code is final.
   - Today compiled TS, the browser chrome included, is AOT code that
     makes no code at run time. Re-specializing it would put run-time
     code generation in the processes that run it.
5. **A fixed-address code window.** hxmc's tier maps code at fixed
   addresses below 2 GB (0x40000000–0x7fff0000) so rel32 reaches the
   image. Inside the browser that defeats ASLR for code.
   - **Options:**
     - (a) never fixed addresses in the browser: code reaches the image
       through absolute or indirect calls, as jit3 does today;
     - (b) a randomized window base.
   - **Recommendation:** (a) inside the browser; the compiler tool may
     keep its window.
6. **The soundness rule for TypeScript facts.** The proposed rule: a
   Fact may remove a check that only selects a fast path, never a
   memory-safety check (bounds, tag before a raw load, elements kind
   before a raw store). A wrong type costs a fallback, never memory
   unsafety. Confirm, or set a different line.
7. **One collector or two** (not a safety decision, but an architecture
   one).
   - **Recommendation:** two behind `GcPolicy`, as argued
     [above](#gc-and-heaps).
   - The alternative, a precise moving JS collector with stack maps
     everywhere, is a large rewrite with no measured gain for the bar.

Decisions 2–5 are listed in each step that depends on them. Steps 1–5 of
the migration need none of them: they only move and speed up what jit3
already does under `JitMem`'s current rules.

## Risks and open questions

- **The 5–10× per-op estimate** for hxmc's backend comes from code-size
  ratios, not from lowering the same Tier-2 functions through both
  backends.
  - The direct experiment needs a `MirStage` for the JS ops (step 7's
    work).
  - The size of the gap (15× per byte, 5–10× per op estimated) makes the
    conclusion robust to that error, but the number should be re-measured
    when step 7 starts.
- **`@:generic` with three stages.** The spike covers two stages and one
  op. At scale, compile time of the engine, binary size and Haxe's
  restrictions on generic functions (no closures capturing the stage
  type) need checking on the first 56 ops.
- **Shared IR with hxmc's IR evolving.** Mir changes with hxmc's
  versions; the library's SSA core must be the one both use. Otherwise
  the "one IR" becomes two again.
- **Retired code and running frames.**
  - `Depends` needs a check after calls that may run arbitrary code.
  - jit3's epoch guards already sit at those points (the `epochDeopt` of
    helper calls), so the change is local. Still, every helper's "may
    run JS" flag must be right, and the op table makes that one
    declaration per op.
- **Quench's own results** show a design can be clean and still not be
  fast (V8-v7 JIT-on: 4 of 8 at target, crypto at 0.07×). The bar here
  is measured at every step, not argued.

## Appendix: reproducing

See [`experiments/engine-library/README.md`](../experiments/engine-library/README.md):
the Haxe richards port, the one-definition spike, and `measure.sh`. The
script builds the drivers, runs the baseline and the callgrind
breakdowns, and prints the tables above.
