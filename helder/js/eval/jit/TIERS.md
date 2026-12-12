# Tier study: retiring SlotsJit and tier1 in favour of interpreter → MirJit

> **Status:** done, with the user's approval. tier1 (Tier 1A, `JitX64.hx`) and SlotsJit (`SlotsJit.hx`, MirJit's
> body mode, `BodyIsel`) are deleted on every platform, arm64 included. Every platform now runs interpreter →
> MirTier → MirJit, and `Jit.hx` only counts calls and loop turns for MirTier. The shared helpers moved to
> `SlowOps.hx`. On arm64, MirJit keeps the conservative choices it made with SlotsJit under it: no `slotRefs`, no
> direct non-leaf calls (DNL), no `whole` gate, and `JS_CALL_WORDS` 32. Those are the follow-ups to measure on a Mac
> (G6). What follows is the study as it was written, before the deletion.

Read-only study of Helder at **1d61908f9**. No source was changed and nothing was built into `bin/`.

- **Measurements:** a copy of the old-js build (1d61908f9, no symbols).
- **Phase and bucket attribution:** a symbolicated build of a225ded1e plus two uncommitted fixes, labelled wherever it is used.
- **Platform:** x86-64 Linux VM, 4 cores, shared with other agents.

Labels:
- **[measured]**: run here;
- **[source]**: read from the code;
- **[estimate]**: my judgement;
- **[literature]**: published numbers, with links at the end.

Method: §2.0. Raw data: `tiers/kern.json`, `bench.json`, `wall.json`, `out/`, `sym/`.

## Summary

1. **x86-64 already runs interpreter → MirJit.** [measured, source]
   - SlotsJit is arm64-only (`SlotsJit.enabled = JitMem.isArm64()`). `--no-slots-jit` changes Ir by at most 2 ppm.
   - tier1 compiled **nothing** in any run with MirJit on.
   - On arm64 the path is interpreter → tier1 OSR → SlotsJit → MirJit, and MirJit is entered only through SlotsJit. **The SlotsJit-versus-MirTier comparison needs an arm64 Mac.**
2. **What blocks deletion is shared code, not a tier.** [source]
   - MirJit's bridge and the interpreter call ~1,100 lines of SlotsJit's Haxe helpers on every platform, because `hxmc.target` is undefined while typing, so the `#if` blocks compile on x86-64 too.
   - `Jit.hx` is the tier dispatcher.
   - Both are pure moves (§1.4, stage 1).
3. **MirJit's steady state is good.** [measured] 2.05× the interpreter on react-cells (22,840 Ir/cell) and 3.49× on acorn-words (18,972 Ir/token). The bench median is 1.65×, and crypto gains 31×.
4. **Its startup is not.** [measured]
   - Each kernel pays ~0.9–1.0 G Ir of compile, 12× the interpreter's whole startup.
   - The short react-cells run is 2.6× slower than the interpreter in Ir and 3.3× slower in wall time. 7 of 14 benches are slower on a first run, by up to 3.8×.
   - React-cells breaks even after ~37k cells.
5. **Compile cost** [measured]:
   - ~17k Ir per MIR instruction and 14–21 MIR instructions per bytecode word;
   - by phase: regalloc 41%, opt 24%, prepare 19%;
   - against V8: 9–38× Maglev's time per function, ~20× in total; code 3–25× Maglev's size;
   - **57% of compiles are recompiles** (1.35 per function), all of them "feedback" flips in the kernels.
6. **Memory** [measured]: sync MirJit adds 0.5–19 MB of RSS over the interpreter; async adds up to 34 MB (26–34 MB in the kernels). JIT code is never freed.
7. **Fast mode** (§3) [estimate]:
   - same `prepare` front end, with **hxmc.Value** slots;
   - no kind speculation;
   - IC fast paths with local slow paths and no bails;
   - `simplifyCfg` and `dce` only, and a local register allocator.

   That is ~2–4k Ir per word, 10–20× cheaper. It is a Maglev-cheap tier, not a Sparkplug-cheap one.
   - Value removes MirJit's kind speculation, tag arrays, boundary boxing and most entry and "after" bails.
   - It does not remove IC guards, the Haxe bridge, or pointer reloads after calls. Those need **GC-visible JIT frames**, the main design input for hxmc.Value.
8. **The review's options** (§3.5):
   - **(a) Lazy BBV** fits the fast tier (YJIT's setting). The optimized tier should version eagerly, with a cap, at polymorphic merges. Both need Value.
   - **(b) Local slow paths** are possible today for IC misses, ~277 of ~410 deopts. Entry, "after", join and compare kinds (~75) need Value.
   - **(c) Summaries** are cheap and recover the reload, guard and GC-flush part of a call. Inlining is still needed for specialization and escape analysis. Both need cheap direct calls first.
9. **Plan** (§4), gated on startup ≤ 1.10× the interpreter, compile ≤ 4k Ir per word, RSS ≤ interpreter + 5 MB, zero rejects, ≤ 0.2 recompiles per function, and a Mac gate for arm64:
   - Stage 0: measurement harness.
   - Stage 1: pure moves. Stage 1b: a decision on tier1 for x86-64.
   - Stage 2: the Value experiment, with a kill criterion.
   - Stage 3: the fast tier becomes the default.
   - Stage 4: the optimized tier on Value.
   - Stage 5: arm64 onto MirTier, then delete SlotsJit (8,681 code lines) and tier1 (~5k).

   **Avoid now:** SlotsJit, tier1, body mode, tuning kind speculation, inline boxing, compile-gate tuning.


## 1. The tiers today

Labels: **[measured]** run here on the old-js copy unless stated, **[source]** read from the code at 1d61908f9 (the build measured), **[estimate]** my judgement, **[literature]** published numbers.

### 1.1 The tiers depend on the platform

This is the main finding of the source read, and the measurements confirm it.

| | x86-64 (Linux, macOS, Windows) | arm64 (macOS) |
|---|---|---|
| interpreter (`Run.execLoop`) | cold code, everything MirJit rejects | cold code |
| tier1 (`Jit.hx` + `JitX64.hx`) | Tier 1A numeric functions and loops (OSR), **only when MirJit is off or rejects** | numeric loops only (Tier 1A OSR, arm64 emitter in `Jit.hx`); `enableTier1A = JitMem.isX64()` turns its function tier off |
| SlotsJit | **never runs**: `SlotsJit.enabled = JitMem.isArm64()`, and `init()` returns false off arm64 | baseline: template code with ~23 shared stubs, after 8 calls |
| MirJit | through **MirTier**: interpreter → MirJit, jitState 7 (−2 for short leaves) | entered **only through SlotsJit**: a budget in `SlotsCompiled.info+32`, then the leaf entry, run mode or body mode from SlotsJit's call stub |
| OSR | `MirTier.osr` (OSR_ALL: one code object for all of a function's loop headers), else tier1 | tier1 numeric OSR, else SlotsJit's OSR entries; MirJit loops are entered from SlotsJit code |

[source] `MirTier.adopt` and `MirTier.osr` return false/−1 on arm64. `MirJit.bodies = isArm64()`. `MirJit.slotRefs = !isArm64()`.

[measured] x86-64 already runs the "interpreter → MirJit" design the user is asking about:
- `--no-slots-jit` changes nothing. Ir differs by under 2 ppm on every kernel run (react-cells.5: 1,155,443,572 vs 1,155,444,115). `--jit-stats` shows "slots 0 compiled".
- With MirJit on, tier1 compiled **0** functions and 0 loops across the 14 benches and both kernels (`--jit-stats`, sync).
- With `--no-mir-jit`, tier1 compiles in 5 programs: crypto-sha256 (4 loops), nbody (3), raytrace (2), react-cells (2), deltablue (1).

So the x86-64 measurements below are a direct test of the target architecture, run against the interpreter. They are not a test against SlotsJit. **SlotsJit vs MirTier can only be compared on an arm64 Mac, which this VM is not.**

### 1.2 Size (lines at 1d61908f9; code lines exclude blanks and comments)

| tier | file / part | lines | code lines | linked x86-64 code (js-sym symbols) |
|---|---|---:|---:|---:|
| interpreter | `Run.hx` (execLoop, calls, frames, `jit*` entry helpers) | 4,775 | 4,399 | 176 KB |
| SlotsJit | `SlotsJit.hx`, total | 9,704 | 8,681 | 348 KB |
| | header: `SlotsCompiled`, `Template`, `MirEntry`, `Callback` | | 482 | |
| | arm64 stubs (`emitStub*`: call, get/put field and array element, eq, add, typeof, closure, for-in/of, frame, enter, write barrier) | | 3,565 | 235 KB, dead code on x86-64 |
| | Haxe helpers (`sj_*` exports, `hj*`, `misc`/`step`, `boxSlot`, `storeRef`, `quietOp`, `binop`/`unop`) | | 1,073 | 57 KB, **live on both** |
| | template compiler (`build`, `compile`, `instance`, specialization) | | 2,111 | (in the 235 KB) |
| | SlotsJit↔MirJit glue (`runMir`, `attachMir`, `landMir`, `dropMir`, leaf entry) | | 218 | 4 KB |
| | HOF, sort and Map.forEach fast paths with compiled callbacks (`runArrayHof`, `hofLoop`, `leafLoop`, `sortNums`, `sortItems`, `mapEach`) | | 1,214 | 51 KB, inactive on x86-64 |
| | `Arm64.hx` assembler | 876 | 634 | 21 KB |
| MirJit | `MirJit.hx`, total | 6,487 | 5,711 | 556 KB |
| | runtime: context, `mir_call`/`mir_native` bridge, quiet steps, direct-call (DNL) frames, bails | | 964 | |
| | pipeline: `lower` (IntForm → `optimizeJit` → `orderBlocks` → Isel → Regalloc → Emit), install | | 150 | |
| | feedback: `flip`, `noteBail`, `learn`, `joinBoxes` | | 236 | |
| | `prepare` (bytecode → speculative SSA MIR, one function) | | 4,201 | |
| | `run`, `BodyIsel` (arm64 bodies pinned to SlotsJit's X19..X28) | | 120 | |
| | `IntForm.hx`, `Liveness.hx`, `Coalesce.hx` | 654 | 570 | 20 KB |
| | hxmc back end it links: Opt 4,131, Regalloc 1,172, x64 Isel+Emit+Asm 3,312, a64 2,590, Mir/Ssa/Obj/IselBase 1,802 lines | 13,038 | | 527 KB (a64 120 KB of it is dead code on x86-64) |
| MirTier | `MirTier.hx` (x86-64 tier policy, OSR, drop/retire) | 375 | 289 | 8 KB |
| tier1 | `Jit.hx`, total | 3,103 | 2,852 | 50 KB |
| | dispatcher for every tier (`tryCompile`, `tryRun`, `tryOsr`, `canCompile`) | | 476 | |
| | Tier 1A compile, arm64 emitter + shared analysis | | 1,141 | |
| | Tier 1A OSR compile | | 1,032 | |
| | `runOsrTier1A`, `tryOsr` | | 177 | |
| | `JitX64.hx` (x86-64 Tier 1A + OSR emitter), `X64.hx` | 2,241 | 1,988 | 86 KB |
| shared | `JitRt.hx` (runtime table, type flags), `JitMem.hx` (W^X code memory, never freed, 128 MiB cap), `JitTrace`, `JitStats` | 1,321 | 1,108 | 42 KB |

[measured] An x86-64 build links about 290 KB of SlotsJit and arm64 back-end code that never runs there.

### 1.3 Every dependency between the tiers [source]

**Interpreter → SlotsJit** (in every host build: `hxmc.target` is defined only after typing (`HaxeMain.generateHook`), so `#if (!hxmc.target || hxmc.target == "macos-arm64")` blocks compile on x86-64 too; the symbols are in the x86-64 binary):
1. `execLoop` hands 45 ops to `SlotsJit.step → misc` (`Run.hx` ~1905–1915): array_from, define_array_el, append, copy_data_properties, set_name(_computed), set_proto, define_method(_computed), regexp, special_object, rest, apply, close_loc, get_array_el2/3, put_array_el_loc_num, for_in_start/next, perm4/5, insert4, swap2, rot4l/5l, dup3, for_of_start/next, iterator_close, check_ctor(_return), init_ctor, get_super(_value), set_home_object, private fields and brands, define_class(_computed), private_symbol. The interpreter's own cases for these ops are still further down the switch, shadowed on hxmc (e.g. array_from ~2297, for_in_start ~3304, define_class ~3478).
2. The generic slow paths for get_array_el, put_array_el, delete, `**`, instanceof and in: `SlotsJit.hjGetArrayEl`, `hjPutArrayEl`, `hjBinOp`.
3. `Arrays.fastSortNums/fastSortItems`, `Collections.fastEach` and `runArrayHof` are wired to SlotsJit. They return false at once where SlotsJit is off (x86-64).
4. jitState 5 entries (`SlotsJit.run/runAlways`, `ranSlots`, `outIsNum/outNum/outVal`, `maybeSpecialize`) in calls, the zero-copy call bridge and `exec`.

**tier1's `Jit.hx` → SlotsJit:** the dispatcher compiles SlotsJit (`compile`, `threshold`, `compiledBefore` for template reuse, `runAt` for SlotsJit OSR entries). `Jit.hx` is the tier dispatcher on every platform: on x86-64 its `tryRun` calls `MirTier.adopt` first, and `tryOsr` calls `MirTier.osr` first.

**MirJit → SlotsJit, every platform** (Haxe calls from the bridge, not from generated code):
- `boxSlot` ×12, `storeRef` ×10, `hjVarOp`, `hjBinOp`, `hjGetArrayEl`, `hjPutArrayEl` and `quietOp` (string `+` that runs no code), from `bridgeOp`/`mirCall`/`quietStep`.
- `stackEffect`, `jumpTarget`, `codeHasLoop`, `readsNewTarget` and `notLeaf`, from `prepare`.
- `SH_NUMBER`; the `SlotsCompiled` type (a callee's `.mir` while jitState 5); `dropMir`.

**MirJit → SlotsJit, arm64 only:**
- `SlotsJit.init()` fills the runtime table's stubs, and body code calls them: `RT_STUB_CALL`, `CALL_METHOD`, `CALL_CTOR`, `BODY_CALL(_METHOD)`, `GET_FIELD(_PRIM)`, `PUT_FIELD`, `DEFINE_FIELD` and `MIR_STEP`.
- `BodyIsel` leaves X19..X28 to SlotsJit: refs, nums, tags, numConsts, the meta entry and the shared roots.
- `mir_slots_step` and `mir_slots_bail` are entered from SlotsJit's call stub.
- The leaf entry (`info+40/+48`, bails at `+36`).
- Tier-up: the `+32` budget, then `tryTierUpMir`, `MirOwner`, `landMir`/`attachMir`.
- MIR shared per template and constant set (`MirEntry`).

**MirJit-generated code on x86-64** calls no SlotsJit code. It calls:
- the runtime table that `JitRt.init` fills: type flags, small ints, bool boxes, shapes epoch, young-space bounds, `hxmc_barrier_slow`, `hx_box_float`;
- `mir_call`, `mir_native`, `mir_set_num`, `mir_has_own`, `mir_map_get`, `mir_new_this`, `mir_dnl_bail`, `mir_dnl_leave`, string equality and fmod.

**MirTier → SlotsJit:** `codeHasLoop`, and `landMirOf`, because the completion queue is shared with SlotsJit's jobs.

**Others:**
- `Def.hx` holds `jitInfo`/`infoOf` (the SlotsCompiled info pointer the call stubs load), `jitFn` and `origin` (template sharing across page reloads).
- `JitStats`/`JitTrace` read SlotsJit counters; `Js.hx` has the flags.

**What tier1 still serves:**
- On x86-64: only `--no-mir-jit`/`--max-tier=1`, and loops whose MirTier OSR is dead (rejected or retired). Measured uses with MirJit on: 0.
- On arm64: numeric-loop OSR ahead of SlotsJit, including immutable TypedArray locals.
- Everywhere: the dispatcher role, which is code that has to live somewhere.

### 1.4 What must move before SlotsJit and tier1 can go

1. **Runtime helpers** [source; pure move]. Move `misc`/`step`, the `hj*` slow paths, `binop`/`unop`, `boxSlot`/`storeRef`, `stackEffect`/`jumpTarget`/`codeHasLoop`/`readsNewTarget` and `quietOp` (~1,100 code lines) into a runtime module. Both the interpreter and the MirJit bridge use it. With hxmc.Value these become Value-in/Value-out helpers, which is the one runtime-helper set a fast and an optimized mode would share.
2. **Dispatch.** Fold `Jit.tryCompile/tryRun/tryOsr` into MirTier, keeping only jitState 0/7/−2/−1.
3. **arm64 onto MirTier:**
   - drop the `isArm64` gates in `adopt` and `osr`;
   - make `slotRefs` true on arm64;
   - give up body mode and `BodyIsel`;
   - route calls through DNL direct calls and `mir_call`, as on x86-64.

   [source] MirJit already selects arm64 code (`Target.selector(abi)`, `hostAbi` maps macos-arm64 and linux-arm64), so this step is mostly gates plus testing [estimate].
4. **The arm64 fast paths that MirTier lacks:**
   - array HOFs (`forEach`, `map`, `filter`…) with compiled callbacks;
   - sort comparators;
   - `Map`/`Set.forEach`;
   - template reuse when a page loads again (`compiledBefore`, `CodeCache` origin);
   - SlotsJit's polymorphic IC stubs.

   On x86-64 these don't exist today, and it shows [measured]: array-sort is among the smallest MirJit wins in §2.3 (1.24×; its comparator is called through Haxe). MirTier needs a "native calls a compiled callback directly" path (a DNL entry callable from Haxe natives) before arm64 can drop SlotsJit.
5. **The call cost.** [source, a comment in `prepare`, arm64 timing] "a call through mir_call costs ~45 ns more than SlotsJit's, and an op MirJit leaves to Haxe ~25 ns more than SlotsJit's stub". Today SlotsJit is what makes calls cheap on arm64. Without it, every non-direct call takes the Haxe bridge.
6. **tier1:** MirJit OSR must take every numeric loop tier1 takes. On x86-64 it already does (0 tier1 compiles with MirJit on). On arm64 it needs checking for the TypedArray-local loops.


## 2. Measurements

### 2.0 Method

- **Builds:**
  - `js` is the 1d61908f9 build without symbols (copied from old-js). Every Ir, wall, RSS and coverage number comes from it.
  - `js-sym` is a225ded1e plus two uncommitted changes: a jitFrameAt fix and a map diagnostic. It has symbols and passes react-cells and acorn-words. It is used **only** to split compile cost into phases and run time into buckets (§2.2, §2.6).
  - Its `--trace-tier` runs carry trace overhead: `JitTrace_loc` costs 45 M Ir in react-cells.40 and 236 M in acorn-words.15.
- **Ir:**
  - Tool: valgrind callgrind with `--separate-threads=yes`, `RT_GC_THREADS=1`.
  - Mode: `HELDER_MIR_ASYNC=0` ("sync": compiles run on the main thread). An extra "async" run reports main thread and compile worker separately.
  - Valgrind runs threads one at a time, so async Ir shows how the work splits, not whether it overlaps.
- **Configurations:**
  - default (MirTier → MirJit);
  - `--no-slots-jit`;
  - `--no-mir-jit` (interpreter plus tier1, "interp" below);
  - `--jitless`;
  - node v24.24.0 as the V8 reference.
- **Startup and steady state:**
  - The kernels run at several round counts: react-cells (1,600 cells per round) at 5, 20 and 40 rounds, and acorn-words (21,048 tokens per round) at 5 and 15.
  - **Steady** is the slope between the shortest and the longest run, per cell or per token. **Startup** is the intercept at zero rounds: module load plus every compile.
  - For the benches, `bench.mjs` was copied and changed to run the body exactly once (`b1/`) or 9 times (`b9/`). Steady per run is (b9 − b1)/8, and first-run excess is b1 minus one steady run.
- **Wall and RSS:**
  - Native runs, min of 5 for wall and cpu, max of 5 for RSS (`wait4`).
  - The VM has 4 cores and is shared with other agents: the load average was 6–11 during the runs. Treat wall times as ±30%. **Ir is the reliable measure here.**
  - Ir and cpu time are not proportional across configurations. For example, interp react-cells.5 runs 450 M Ir in 43 ms of cpu. [estimate] Callgrind counts every iteration of a `rep`-prefixed string instruction, so Ir over-weights memset and memcpy work. `hxmc_zero` alone is 139 M Ir in react-cells.40 and 286 M in acorn-words.15 (§2.6).
- **Outputs:** every run printed the same checksum as node.

### 2.1 Kernels: startup and steady state [measured, Ir, sync]

| kernel / config | short run | mid run | long run | **steady** | **startup** (intercept) |
|---|---:|---:|---:|---:|---:|
| react-cells (5/20/40 rounds), default | 1,155.4 M | 1,673.9 M | 2,434.5 M | **22,840 Ir/cell** | **972.7 M** |
| react-cells, `--no-slots-jit` | 1,155.4 M | 1,673.9 M | 2,434.5 M | same (≤ 2 ppm) | same |
| react-cells, interp | 450.1 M | 1,569.0 M | 3,071.8 M | 46,816 Ir/cell | 75.6 M |
| react-cells, jitless | 463.3 M | 1,628.2 M | 3,193.4 M | 48,752 Ir/cell | 73.3 M |
| acorn-words (5/15 rounds), default | 3,031.2 M | – | 7,024.5 M | **18,972 Ir/token** | **1,034.5 M** |
| acorn-words, `--no-slots-jit` | 3,031.2 M | – | 7,024.5 M | same | same |
| acorn-words, interp | 7,051.5 M | – | 20,974.8 M | 66,150 Ir/token | 89.9 M |
| acorn-words, jitless | 7,701.4 M | – | 22,938.5 M | 72,392 Ir/token | 82.8 M |

- **Steady:** MirJit is 2.05× faster than the interpreter on react-cells and 3.49× faster on acorn-words. Against jitless the figures are 2.13× and 3.82×. The react-cells figure matches the official target number, 22,832 Ir/cell.
- **Startup:** MirJit adds ~897 M Ir on react-cells and ~945 M on acorn-words, 12× the interpreter's whole startup. That is the compile cost (§2.2).
- **Break-even:** react-cells needs ~37k cells (~23 rounds) before MirJit pays for itself; acorn-words needs ~20k tokens (~1 round).
- react-cells' slope is not flat: 21.6k Ir/cell from 5 to 20 rounds, 23.8k from 20 to 40. Compiles and recompiles continue (30 compiles of 13 functions), and the heap grows.
- **Async** [measured, per thread]:

  | run | main thread | compile worker | total | sync total |
  |---|---:|---:|---:|---:|
  | react-cells.5 | 588.9 M | 241.3 M | 830.2 M | 1,155.4 M |
  | react-cells.20 | 1,356.9 M | 687.9 M | 2,044.8 M | 1,673.9 M |
  | react-cells.40 | 2,045.8 M | 785.7 M | 2,831.5 M | 2,434.5 M |
  | acorn-words.5 | 2,884.8 M | 829.2 M | 3,714.0 M | 3,031.2 M |
  | acorn-words.15 | 6,774.3 M | 809.2 M | 7,583.5 M | 7,024.5 M |

  - The main thread saves 16% (react-cells.40) and 4% (acorn-words.15) of the sync run.
  - Total work rises 16% and 8%: the main thread keeps interpreting while code is compiled, and the finished code arrives later.
  - In react-cells.5 the worker had not finished its compiles when the program exited.

### 2.2 MirJit compile cost

**By phase** [measured, js-sym, inclusive Ir]:

| phase | react-cells.40 Ir | share | per compiled word (23,953) | per pre-opt MIR instruction (60,638) | acorn-words.15 Ir |
|---|---:|---:|---:|---:|---:|
| `prepare` (kind analysis + MIR build) | 190.5 M | 19% | 7,950 | 3,140 | 96.8 M |
| `IntForm` | 26.2 M | 3% | 1,090 | 430 | 24.1 M |
| `optimizeJit` | 219.0 M | 21% | 9,140 | 3,610 | 255.5 M |
| isel (`IselBase.select`) | 58.1 M | 6% | 2,430 | 960 | 56.4 M |
| regalloc (`Regalloc.run`) | 418.4 M | 41% | 17,470 | 6,900 | 420.5 M |
| emit (`x64.Emit.func`) | 76.5 M | 7% | 3,190 | 1,260 | 65.0 M |
| install | 28.2 M | 3% | 1,180 | 460 | 137.2 M (trace-inflated) |
| **`MirJit.compile` total** | **1,025.6 M** (41% of the run) | | **42,820** | **16,910** | 1,073.5 M; ~926 M without trace overhead [estimate] |

- "Compiled words" is the sum of bytecode words over all compiles, recompiles included: 23,953 for react-cells and 3,897 for acorn-words.
- **Per word the two kernels differ by 5×:** 42.8k Ir per word in react-cells against ~238k in acorn-words.
  - React's words include large branches MirJit never compiles (it compiles only the branches it has seen). `pushStartInstance` alone has 6,040 words and was compiled 3 times: 18,120 of the 23,953.
  - **Per pre-opt MIR instruction the cost is the same:** ~16.9k (react) and ~17.2k (acorn). That is the number to budget with.
- **MIR per word:**
  - 14–21 MIR instructions per word of straight-line code: `Cell` 37 words → 740 MIR, `pushStringAttribute` 52 → 1,098, `startChunkForTag` 63 → 1,211;
  - acorn's average is 13.8;
  - `optimizeJit` removes 27% in react (60,638 → 44,105) and 23% in acorn (53,834 → 41,313).
- **Bytes:**
  - react-cells: 242,442 bytes of code, which is 5.5 bytes per post-opt MIR instruction and 10.1 per compiled word;
  - acorn-words: 201,132 bytes, 4.87 per MIR instruction and 51.6 per compiled word;
  - other benches: 13.8–90.8 bytes per compiled word (`--trace-tier`);
  - none of it is ever freed (§3.6).
- In react-cells.5, `MirJit.compile` is 954 M of 1,225 M Ir (78% of the run).

**Against V8** [measured, native ms, loaded machine; V8 is the min of 3 node runs, MirJit the min over compiles and runs of `--trace-tier`]:

| function | Helder words / V8 bytecode bytes | MirJit | Maglev | TurboFan | MirJit ÷ Maglev time | MirJit ÷ Maglev code |
|---|---|---|---|---|---:|---:|
| pushStartInstance | 6,040 / 12,490 | 8.04 ms, 18.7 KB | 0.743 ms, 1.4 KB | 1.524 ms, 1.3 KB | 11× | 13× |
| pushStartGenericElement | 155 / 198 | 7.84 ms, 16.1 KB | 0.366 ms, 3.3 KB | 3.52 ms, 4.0 KB | 21× | 4.9× |
| escapeTextForBrowser | 220 / 227 | 1.91 ms, 3.5 KB | 0.179 ms, 0.5 KB | 0.92 ms, 0.3 KB | 11× | 7× |
| Cell | 37 / 48 | 1.82 ms, 3.0 KB | 0.104 ms, 0.6 KB | 2.76 ms, 3.3 KB | 18× | 5× |
| startChunkForTag | 63 / 79 | 2.31 ms, 5.0 KB | 0.095 ms, 0.2 KB | – | 24× | 25× |
| pp.readWord1 | 233 / 308 | 9.96 ms, 16.4 KB | 0.493 ms, 1.8 KB | 2.46 ms, 1.6 KB | 20× | 9× |
| pp.skipSpace | 258 / 341 | 7.39 ms, 13.8 KB | 0.324 ms, 2.1 KB | 1.77 ms, 1.6 KB | 23× | 6.6× |
| Token | 75 / 115 | 4.76 ms, 5.2 KB | 0.126 ms, 1.7 KB | 1.49 ms, 1.6 KB | 38× | 3× |
| pp.nextToken | 108 / 136 | 4.35 ms, 8.9 KB | 0.466 ms, 3.1 KB | 4.25 ms, 5.1 KB | 9× | 2.9× |
| pp.next | 100 / 133 | 2.52 ms, 3.9 KB | 0.080 ms, 1.1 KB | 0.96 ms, 1.1 KB | 32× | 3.5× |

- **Totals:**
  - react-cells.40: MirJit makes 30 compiles in 107–121 ms. V8 makes 14 Maglev compiles in 5.1 ms and 7 TurboFan compiles in 14.7 ms.
  - acorn-words.15: MirJit makes 39 compiles in 114–148 ms. V8 makes 24 Maglev compiles in 5.2 ms and 11 TurboFan compiles in 28.9 ms.
- **MirJit takes 9–38× Maglev's time per function and 1–5× TurboFan's, and spends ~20× Maglev's total.** Its code is 3–25× Maglev's size.
- For reference:
  - the repository's README (a later state) reports ~14 ms and 29 KB against TurboFan's 11.5 ms and 5.4 KB;
  - DESIGN.md reports, from an older state, "the compiler spends 13× V8's instructions".

### 2.3 Benches [measured, Ir, sync except the async column]

| bench | 1 run: MirJit / interp | first-run excess: MirJit / interp | async 1 run: main + worker | steady per run: MirJit / interp | steady speedup | runs to break even |
|---|---:|---:|---:|---:|---:|---:|
| array-hof | 73 / 89 M | 29 / 17 M | 69 + 9 M | 43 / 72 M | 1.67× | 1 (wins at once) |
| array-sort | 170 / 204 M | 17 / 14 M | 170 + 1 M | 153 / 190 M | 1.24× | 1 |
| closures | 149 / 194 M | 63 / 10 M | 145 + 44 M | 85 / 184 M | 2.15× | 1 |
| crypto-sha256 | 98 / 274 M | 90 / 17 M | 258 + 60 M | 8 / 257 M | 31× | 1 |
| deltablue | 1,360 / 891 M | 771 / 19 M | 718 + 438 M | 588 / 873 M | 1.48× | 2.6 |
| json-roundtrip | 55 / 55 M | 16 / 17 M | 55 + 0 M | 40 / 39 M | 0.98× | never |
| map-set | 132 / 127 M | 28 / 16 M | 132 + 1 M | 105 / 111 M | 1.05× | 2.0 |
| nbody | 522 / 360 M | 457 / 15 M | 357 + 200 M | 65 / 345 M | 5.3× | 1.6 |
| object-ops | 55 / 51 M | 19 / 15 M | 55 + 0 M | 37 / 36 M | 0.99× | never |
| poly-ic | 646 / 172 M | 551 / 19 M | 192 + 95 M | 95 / 153 M | 1.62× | 9.1 |
| raytrace | 327 / 166 M | 258 / 15 M | 176 + 134 M | 69 / 152 M | 2.19× | 3.0 |
| richards | 835 / 891 M | 346 / 23 M | 697 + 319 M | 489 / 868 M | 1.77× | 1 |
| splay | 298 / 122 M | 246 / 18 M | 144 + 91 M | 52 / 104 M | 2.01× | 4.4 |
| string-regex | 74 / 74 M | 17 / 16 M | 74 + 0 M | 57 / 57 M | 1.00× | ~50 |

- **Steady speedup:** the median is 1.65×. Numeric code gains most (crypto 31×, nbody 5.3×).
- Five benches gain nothing (0.98–1.05×):
  - object-ops and string-regex compile nothing (rejected: "calls", regexp op 47);
  - json-roundtrip and map-set compile one function each;
  - array-sort (1.24×) compiles one 8-word comparator.

  All five spend their time in Haxe natives.
- **First run:**
  - MirJit adds up to 551 M Ir to a first run (poly-ic); the interpreter's first-run excess is 10–23 M.
  - Seven of the fourteen benches are slower on one run than the interpreter: poly-ic 3.8×, splay 2.4×, raytrace 2.0×, deltablue 1.5×, nbody 1.45×, object-ops by 8% and map-set by 4%.
- array-sort and array-hof have no path on x86-64 for a native to call a compiled callback (sort comparators and HOF callbacks go through Haxe, §1.4.4). That keeps array-sort's win small.

### 2.4 Memory and wall time [measured, native; wall min of 5 on the loaded VM, RSS max of 5]

| program | default (async) | sync | interp | jitless | node | RSS default / sync / interp / node |
|---|---:|---:|---:|---:|---:|---|
| react-cells.5 | 168 ms | 147 ms | 44 ms | 62 ms | 68 ms | 51.1 / 32.8 / 17.3 / 57.4 MB |
| react-cells.40 | 364 | 266 | 243 | 284 | 137 | 56.9 / 33.8 / 26.3 / 61.6 |
| acorn-words.5 | 426 | 306 | 626 | 659 | 156 | 55.4 / 35.5 / 29.3 / 64.8 |
| acorn-words.15 | 911 | 621 | 1,781 | 1,926 | 148 | 57.6 / 35.3 / 29.3 / 64.8 |
| crypto-sha256 | 114 | 115 | 238 | 271 | 203 | 20.4 / 20.5 / 9.6 / 57.6 |
| deltablue | 544 | 452 | 619 | 749 | 342 | 50.4 / 36.6 / 17.2 / 63.5 |
| nbody | 383 | 185 | 260 | 249 | 312 | 46.5 / 30.8 / 16.4 / 64.2 |
| poly-ic | 303 | 276 | 156 | 171 | 171 | 30.6 / 31.0 / 16.7 / 56.7 |
| raytrace | 288 | 142 | 161 | 158 | 204 | 50.1 / 33.2 / 17.0 / 62.3 |
| richards | 886 | 549 | 717 | 755 | 298 | 48.4 / 29.7 / 16.3 / 60.8 |
| splay | 316 | 140 | 148 | 195 | 233 | 40.1 / 30.7 / 22.7 / 65.0 |
| array-sort | 313 | 143 | 145 | 238 | 156 | 18.3 / 17.8 / 17.2 / 59.3 |
| array-hof | 130 | 76 | 123 | 115 | 123 | 28.5 / 19.0 / 18.7 / 64.1 |
| closures | 200 | 139 | 159 | 146 | 217 | 18.4 / 17.7 / 18.5 / 60.4 |
| json-roundtrip | 114 | 81 | 122 | 108 | 192 | 19.6 / 19.5 / 17.7 / 52.3 |
| map-set | 205 | 191 | 131 | 154 | 211 | 26.4 / 26.3 / 16.8 / 59.7 |
| object-ops | 128 | 100 | 116 | 112 | 187 | 18.0 / 18.0 / 16.6 / 59.6 |
| string-regex | 117 | 96 | 104 | 120 | 128 | 17.1 / 17.1 / 16.7 / 59.4 |

**The benchmark harness's own timings** (first run / best steady run, ms, sync vs interp vs node):
- richards 151/33 vs 134/74 vs 18/21;
- deltablue 151/43 vs 82/63 vs 34/25;
- nbody 73/4.7 vs 31/27 vs 14/16;
- raytrace 53/2.2 vs 25/13 vs 13/6.7;
- splay 62/3.9 vs 20/13 vs 16/6.1;
- poly-ic 99/5.8 vs 22/12 vs 15/1.3;
- crypto 13/0.35 vs 45/20 vs 7/0.16;
- closures 23/7.5 vs 13/13 vs 16/1.0;
- array-sort 24/16 vs 25/15 vs 14/3.6.

Node's "steady" in nbody, raytrace and splay includes its own tier-up, because these benches are short.

**Memory:**
- Sync MirJit adds 0.5–19 MB of RSS over the interpreter: react-cells.5 +15.5 MB, acorn-words.15 +6 MB, deltablue +19 MB, raytrace +16 MB, nbody +14 MB.
- The async default adds another 0–22 MB on top of sync: react-cells.5 +18 MB, acorn-words.15 +22 MB, raytrace +17 MB.
- Against node's RSS: async default 0.8–0.9× in the kernels and the heavy benches, sync 0.5–0.6×, the interpreter 0.3–0.45×.
- [estimate] The async excess is the worker's heap and arenas plus code compiled but never used. I did not attribute it further.

**Wall:**
- Sync MirJit is 3.3× slower than the interpreter on react-cells.5 and still 9% slower at 40 rounds. It is 2× faster on acorn-words.5 and 2.9× faster at 15 rounds.
- Node is 1.9× faster than sync Helder on react-cells.40 and 4.2× faster on acorn-words.15.
- **Async default is slower than sync in every kernel on this VM** (react-cells.40: 364 vs 266 ms; acorn-words.15: 911 vs 621 ms), and cpu ≈ wall, so the worker found no spare core.
  - Re-measure on an idle machine before drawing conclusions about async.
  - The RSS cost of async is not load-dependent.

### 2.5 Coverage, bails and recompiles [measured, sync `--trace-tier` and `--jit-stats`]

| program | compiles | distinct fns | recompiles | rejects (reason) | deopts | drops (reason) | OSR entries | code bytes |
|---|---:|---:|---:|---|---:|---|---:|---:|
| react-cells.40 | 30 | 13 | 17 | calls ×2, osr | 14 | feedback 14 | 117 | 242,442 |
| acorn-words.15 | 39 | 20 | 19 | calls ×2, gc call_method, op47 regexp, osr | 19 | feedback 14 | 908 | 201,132 |
| richards | 59 | 20 | 39 | kind (class ctor) | 142 | feedback 29, 8 bails ×9 | 64 | 234,937 |
| splay | 28 | 6 | 22 | op79 define_class | 61 | feedback 19, 8 bails ×4 | 0 | 98,737 |
| deltablue | 20 | 8 | 12 | kind ×3, gc call_method, gc call_constructor, op79 | 77 | 8 bails ×6, feedback 1 | 36 | 155,247 |
| raytrace | 16 | 8 | 8 | – | 25 | feedback 4, 8 bails ×2 | 37 | 123,780 |
| poly-ic | 7 | 3 | 4 | – | 33 | – | 33 | 142,455 |
| closures | 12 | 8 | 4 | cell_arg, gc call_method ×2, calls | 3 | feedback 4 | 0 | 11,614 |
| array-hof | 5 | 4 | 1 | cmp_ref | 0 | feedback 1 | 0 | 3,081 |
| crypto-sha256 | 4 | 2 | 2 | – | 1 | feedback 1 | 39 | 64,501 |
| nbody | 2 | 1 | 1 | – | 1 | – | 17 | 72,272 |
| array-sort, json, map-set | 1–2 | 1 | 0–1 | calls | 0–1 | feedback ≤ 1 | 0 | 268–2,688 |
| object-ops, string-regex | 0 | 0 | 0 | calls; op47 regexp | 0 | – | 0 | 0 |

- **Recompiles are most of the compiles.** Over the corpus (react-cells.40 and acorn-words.15 for the kernels), 226 compiles cover 96 distinct functions: 1.35 recompiles per function, 57% of all compiles.
- **Why functions are dropped:**
  - "feedback": a flip (kind learnt after a bail, a callee tiered up) asks for a recompile with better information. Those are **all** the drops in react-cells and acorn-words.
  - "8 bails": `MAX_BAILS`. Richards, splay, deltablue and raytrace hit it, on shape guards.
- **Deopt sites:** the table in §3.5(b). In short:
  - shape guards on get_field2 account for 212 of ~410;
  - entry guards (argument kinds and the first get_field2/put_field) for ~100;
  - "after" kind checks for 20.
- **Rejected functions:**
  - react-cells: `$createElement` and `pushStartGenericElement` ("calls", the call-cost gate);
  - acorn-words: `skipSpace` and `readWord1` on their first try ("calls"; they compile later through `mirUngated`), and `getKeyword` ("gc call_method": the `whole` rule rejects a 9-word function with an outgoing call);
  - richards: `TaskControlBlock` (class constructor, "kind");
  - splay and deltablue: `define_class` (op 79).
- **OSR:** MirTier's `OSR_ALL` code took 908 loop entries in acorn-words and 117 in react-cells, with 0 OSR bails. **tier1 compiled nothing** in any run with MirJit on (§1.1).

### 2.6 Where the run time goes [measured, js-sym, self Ir]

| bucket (self Ir) | react-cells.40 (2,492.7 M) | acorn-words.15 (7,327.4 M) |
|---|---:|---:|
| Haxe runtime (Sites, Shapes, strings, arrays, natives) | 24.8% | 17.1% |
| JIT-generated code | 19.1% | 58.9% |
| bridge (`mir_call`, `bridgeOp`, `quietStep`, `mir_native`, frames) | 14.8% | 6.3% |
| compile: regalloc | 13.6% | 4.6% |
| GC and allocation (`hxmc_zero` most of it) | 7.7% | 4.4% |
| compile: opt | 7.1% | 2.6% |
| compile: prepare | 5.5% | 0.9% |
| compile: isel, emit, install | 4.4% | 1.4% |
| `--trace-tier` overhead | 1.8% | 3.2% |
| interpreter | 1.1% | 0.5% |

- **react-cells.40** makes 956,760 `mir_call`s, ~15 per cell, plus 256k `mir_native`s. About 255k of the calls go through `bridgeOp`: `define_field` in `ReactElement`, the call to the rejected `$createElement`, `special_object` and `put_array_el`.
- **acorn-words** calls `getKeyword` (rejected) 79,835 times through `mir_call`, 3.8 per token.
- In react-cells, generated code is less than a fifth of the run, and the runtime plus the bridge are 40%. A faster compiler alone will not close the steady-state gap to V8 there. Calls (direct calls to everything, summaries, inlining) and ICs that stay in compiled code will (§3.5).

## 3. A fast mode on the same MIR pipeline

### 3.1 What the current pipeline spends, and on what

[measured, js-sym, react-cells.40]
- One MirJit compile is: `prepare` (abstract interpretation of slot kinds plus MIR building, retried up to 12 times when a join's kinds conflict: `fixAt`), `IntForm`, `optimizeJit`, `orderBlocks`, Isel, hxmc's full `Regalloc`, Emit and install.
- By inclusive Ir: regalloc 41%, opt 24% (with IntForm), prepare 19%, emit 7%, isel 6%, install 3%.
- Each pre-opt MIR instruction costs about **17k instructions** to compile. That number holds in both kernels (react 1,025.6 M / 60,638; acorn ~926 M / 53,834).
- `prepare` makes **14–21 MIR instructions per bytecode word** of straight-line code (Cell 37 words → 740, pushStringAttribute 52 → 1,098, startChunkForTag 63 → 1,211; acorn's average 13.8).
- Code size is about 5.5 bytes per post-opt MIR instruction.

Where the MIR comes from [source, `prepare`]:
- kind guards on every argument at entry (`guarded`), and tag loads and branches after each op handed to Haxe (`takeOut`);
- numbers boxed at every store to a field, an array item or a ref slot: small-int table or an inline young-space BoxFloat bump (~25 MIR plus a young-full bail per site, e.g. the put_field path in the tiny-callee inliner);
- an inline generational write barrier per pointer store;
- bail blocks that store every live slot twice: value plus tag, 7,221 bail stores counted in react-cells.40;
- the flush of live references to frame slots and their reload around every `mir_call`, because hxmc's collector moves objects and cannot see JIT registers.

### 3.2 The fast budget

The two modes share one `prepare` front end, with a mode switch, and differ in their budgets:

| phase | fast (baseline replacement) | optimized (today's MirJit, grown) |
|---|---|---|
| input | bytecode plus IC side tables, as they are | bytecode plus settled feedback |
| prepare | one pass, no kind speculation, no `fixAt` retries; every slot an I64 **Value**; ops are an inline fast path where the IC has one shape, else a call to a Value helper | speculation layered on top: unboxed F64/I32 SSA values where feedback says numbers, shape constants, inlining |
| guards | IC misses take a **local slow path** (helper call) that rejoins; no bails at all, except for a missing op | bails as today, but fewer: kinds can't be wrong (§3.4) |
| opt | `simplifyCfg` plus `dce` only (or none); no GVN, condProp or LICM | full `optimizeJit`, plus escape analysis and loop passes later |
| regalloc | a local, per-block allocator: values live in frame slots across ops and blocks, temporaries in registers within an op | hxmc's global `Regalloc` |
| isel / emit | the same `Target.selector` and emitter | the same |
| deopt | not needed: the frame (Value slots) is always current at helper calls | materialize registers into the same Value slots |

[estimate] What the fast budget saves, from the measured phase split:
- regalloc: the 41% drops to a few %, since a local allocator is linear and does no interval work;
- opt: the 24% drops to ~2%;
- prepare: shrinks with the MIR it emits. With Value, a straight-line op is ~3–6 MIR (load operand words, a tag test or IC check, fast op, store) against today's 14–21;
- isel and emit: shrink in proportion to the MIR.

Together that is roughly **10–20× less compile work per bytecode word**: ~2–4k instructions per word, against ~43k per whole-function word in react-cells and ~240k in acorn today. It would still be well above a template baseline, and Sparkplug-class cost would need a template emitter. The fast mode is therefore a "Maglev-cheap" tier, not a "Sparkplug-cheap" one. Whether that is enough is the gate in §4, measured against `--no-mir-jit` startup.

### 3.3 What generic tagged values (hxmc.Value) remove [source → estimate]

- **Kind speculation:**
  - `locTy`, `curIsRef`, `stkAt`/`fixAt` (up to 12 `prepare` retries);
  - the flip codes (−1−pc, `LOCAL_REF`, `AFTER_BOX`, `ELEM_SLOW`, `JOIN_BOX`), `mirFlips`, `mirUnboxAt`, `joinBoxes`, `learn` and `MAX_LEARNS`;
  - the "feedback" drops. [measured] Those were **all** of react-cells' and acorn's 14 drops each: react compiled 13 functions 30 times, acorn 20 functions 39 times.
- **Frame tag arrays and split frames:**
  - `Slots.refs/nums/tags`, three pointer parameters per compiled function;
  - the tag half of every bail store;
  - `untagNums` and `mir_native`'s retag loop;
  - `takeOut` checks after Haxe steps;
  - the entry argument guards.
- **Boxing at boundaries:**
  - BoxFloat allocation for numbers in fields, array items, returns and arguments;
  - the young-full bail (`YOUNG_FULL`), which today abandons a whole call to the interpreter.
- **Rejects tied to kinds:** `cmp_ref`, `put_arr_loc_ref`, `blk_ty`, `loc_ty`, `cell_arg`.

What Value does **not** remove:
- shape and IC guards;
- calls that leave compiled code for Haxe (`mir_call`: [measured] 956,760 in react-cells.40, ~15 per cell, ~4 of them through `bridgeOp`);
- the moving collector's need to reload pointers after any call that may allocate.

That last one needs GC-visible JIT frames: a shadow-stack segment of Values that the collector scans and updates, plus a "collections since" check that skips the reload, which MirJit already does with `symGcCount`. This is the design input for hxmc.Value that matters most for MirJit.

### 3.4 Shared deopt, OSR and calling convention

- **Frame:** one window of Value slots per call (today's `Slots` window, made uniform).
  - Fast code keeps it current at every helper call, so a "bail" is a jump to the interpreter at a pc with no materialization.
  - Optimized code materializes register values into it on a bail. Re-tagging a double allocates nothing, which removes `YOUNG_FULL` and the bail-time BoxFloat path.
- **OSR:** interpreter → fast code at loop headers needs no guards (any slot is a Value). Fast → optimized code at loop headers reuses today's `OSR_ALL` entry (one code object, entry pc as a parameter).
- **Calls:**
  - Arguments sit in the caller's window, as the zero-copy bridge already has them, and the result comes back as a Value in a register.
  - The DNL table points at the best code a function has. Fast and optimized code call each other directly, and a callee that tiers up never forces its callers to recompile. Today it does: `awaitCallees` flips callers with `forCallee`.
- **Helpers:** one Value-in/Value-out runtime set, the helpers moved out of SlotsJit (§1.4.1). The interpreter, fast code and optimized code's slow paths all call it.
- **Interpreter frames:** these remain split (refs/nums/tags) until the interpreter migrates. The integration experiment converts at the interpreter↔JIT boundary only, which is rare once hot code is compiled. The user asked to avoid a wholesale migration before such an experiment.

### 3.5 Options from the review

**(a) Lazy basic block versioning (Chevalier-Boisvert & Feeley; Higgs, YJIT)**

- [literature]
  - ECOOP 2015: 71% of type tests removed, up to 50% faster. With a cap of 5 versions per block, mean code size +0.19% (max +15% with no cap), because versions are generated lazily, only when reached.
  - ECOOP 2016, interprocedural (entry versions per argument types, propagation of return types): 94.3% of tag tests removed, up to 56% faster.
  - Typed shapes: 48% of type tests removed and code 17% smaller.
- **Mapping [source → estimate].** `prepare` is already an abstract interpreter of slot kinds over bytecode blocks. It keys MIR blocks by pc (`pcToBlk`), and at a join where the kinds disagree it boxes (`STK_BOX`/`JOIN_BOX`), retries, or rejects (`blk_ty`).
  - Versioning would key blocks by (pc, kind vector of live slots), with at most 2–3 versions plus one generic Value version.
  - `SsaReader` and the MIR CFG accept that unchanged.
  - The flip/learn/recompile loop (`MAX_LEARNS`/`MAX_BAILS`/`MAX_RECOMPILES`) would go: a kind seen late selects or creates a version instead of throwing the function away.
- **The catch:** the *lazy* part. Higgs and YJIT generate a block version when execution first reaches it, through patchable stubs, with per-block code generation and no global register allocation. MirJit is whole-function: SSA, then GVN/LICM, then global regalloc.
  - Doing that lazily means incremental compilation and code patching. That conflicts with DESIGN.md principle 4 (immutable code) and with whole-function optimization.
  - Done eagerly, it has to be driven by observed kinds, but the interpreter records no per-block entry kinds. Recording them would add profiling cost to the interpreter.
- **Fit:**
  - **Lazy BBV fits the fast tier**: generic Value code, per-block generation, local allocation, and versions remove tag tests without bails. This is exactly YJIT's setting.
  - In the optimized tier, prefer **eager, capped versioning at kind merges** that feedback shows are polymorphic. That replaces `JOIN_BOX`/`blk_ty` rejects and flip-recompiles.
  - It needs Value, because the generic version is Value code. Without Value the fallback version must box every number.
- **Cost [estimate]:**
  - Fast tier (lazy): compile work only for reached versions, so code within ±a few % of unversioned, per the papers.
  - Optimized tier (eager, cap 3, only at polymorphic merges): +0% on monomorphic functions, +10–50% MIR and compile time on functions with polymorphic slots. That is still cheaper than today's 1–2 recompiles per function.

**(b) Recoverable local slow paths instead of bails**

[measured] Deopts by site, over all programs (sync traces):

| deopt | count |
|---|---:|
| guard get_field2 | 212 |
| entry get_field2 | 39 |
| entry (argument kind, pc −1) | 39 |
| guard get_loc_array_el | 33 |
| entry put_field | 22 |
| guard get_var_ref_check | 14 |
| after put_loc | 7 |
| after return_ | 6 |
| guard cmp_jump | 5 |
| entry cmp_loc_num_jump | 4 |
| entry if_false | 4 |
| entry get_loc_field | 4 |
| guard goto_ | 4 |
| others | 1–3 each |

In total ~410 deopts and 138 drops (both run lengths of each kernel counted). Richards (142 deopts, 9 drops after 8 bails), deltablue (77) and splay (61) are dominated by shape guards.

[source] **Possible today**, because a site's slow path can rejoin as long as the result's kind is checked after it. `takeOut` already does this for ops left to Haxe:
- IC misses on get_field, get_field2, get_loc_field, put_field and define_field: about 277 of the ~410 deopts. The slow path is `bridgeOp` kind 5 (Sites' generic get/put, or `quietGetField` when no code runs), then `takeOut`.
- Element reads out of bounds, on a hole or of the other storage (get_array_el, get_loc_array_el: 34): through `hjGetArrayEl`.
- get_length on a non-array.
- get_var_ref_check's TDZ: a helper that throws.
- `YOUNG_FULL`: call the allocator and rejoin.
- DNL callee mismatch: generic `mir_call`.

The cost per site is a call site's flush and reload of live references (code size about a `mir_call` step's). A result of the unexpected kind still bails "after".

**Needs Value first**, because an SSA variable's MIR type (F64 or I64) is fixed and a slow path cannot hand back the other kind:
- entry argument kinds (39);
- the "after" bails on put_loc, return_, push_num, add, call_method and get_loc_field (20);
- join kinds (guard goto_ 4, `JOIN_BOX`);
- comparisons and if_false on unexpected kinds (14);
- the kind rejects above.

With Value, every slow path rejoins with no check, so fast mode needs no bails.

**(c) Function summaries vs inlining**

- [source] MirJit inlines almost nothing: only straight-line callees of ≤64 words, ≤12 locals and ≤2 numeric put_field writes, plus `Math.sqrt`/`abs`. [measured] `inlined 0` in react-cells and acorn.
- A summary per callee says: fields read and written by shape class, may allocate or GC, may run user code or throw, and return kind under the argument shapes. It would let a caller:
  1. keep its loads, shape guards and GVN facts across the call: Opt's memory classes treat a call as clobbering everything;
  2. skip the reference flush and reload when the callee cannot allocate, which is large in Helder because every call out flushes and refreshes the context;
  3. drop the post-call kind check.
- Inlining also gives:
  - no call overhead at all (context and frame setup, arguments through slots);
  - specialization to the caller's constants and shapes (React's tag switch in pushStartInstance; acorn's `getKeyword` → `Map.get`);
  - **escape analysis** of objects made in the callee and consumed by the caller (React's props and element objects, acorn's Token, SourceLocation and Position);
  - cross-call register allocation.
- [estimate] If V8 loses ~40% (React) and ~47% (acorn) with inlining off, summaries might recover a quarter to a third of that: the reload, guard and GC-flush part. They cost almost nothing to compile, since a summary is computed once per callee and the caller's MIR does not grow. Inlining's MIR growth, by contrast, multiplies today's ~17k instructions per MIR instruction.
- **Recommendation:**
  - summaries in fast mode, which needs only the callee's last compile, and in optimized mode for callees too big to inline;
  - real MIR inlining with a budget (callee words, total MIR growth) in optimized mode, guided by V8's inlining decisions on the corpus.
- Both depend on cheap direct calls first. Today a call to a rejected or not-yet-compiled callee goes through Haxe and the interpreter. [measured] Acorn's `getKeyword` (9 words, rejected "gc call_method" by the `whole` rule) is called 79,835 times through `mir_call` (3.8 per token). React's `$createElement` and `pushStartGenericElement` are rejected for "calls" and called through Haxe once per cell.

### 3.6 Risks

- **Compile cost is the risk that decides it.** The current pipeline costs ~17k instructions per MIR instruction. A fast mode that keeps SSA construction and hxmc's Isel may still cost several thousand instructions per word: far below today's cost but above a template JIT (SlotsJit on arm64). The gate is measured against startup.
- **Memory:** code is never freed (`JitMem`: "code is never freed", 128 MiB cap), so every recompile leaks its old code. [measured] react's 13 functions leave 242 KB of code (30 compiles). Sync MirJit adds 0.5–19 MB of RSS over the interpreter, and async another 0–22 MB (§2.4).
- **Generic code size:** fast-mode code with a helper call per op is large per word, as Sparkplug's is.
- **arm64 calls:** without SlotsJit's call stubs, calls through `mir_call` cost ~45 ns more (source comment). DNL direct calls must cover non-leaf callees and Haxe-native callers first.
- **The interpreter keeps split frames** until it migrates, so the boundary costs a conversion per crossing. That is fine for an experiment; a long-term mixed state would be bad.
- **Lazy BBV vs immutable code:** if it is ever wanted in the optimized tier, it conflicts with whole-function SSA. Keep it in the fast tier.


## 4. Staged retirement plan

### 4.1 Gates

Every gate is measured the way §2 was: callgrind Ir (sync, plus per-thread async), RSS, and wall time on an idle machine. The kernels and the 14 benches run on x86-64 and, from stage 5, on an arm64 Mac. "Today" is 1d61908f9.

| gate | measure | today [measured] | fast mode must reach | final (optimized mode on Value) |
|---|---|---|---|---|
| **G1 startup** | Ir of the short runs (react-cells.5, acorn-words.5, every bench run once), against `--no-mir-jit` | react-cells.5 2.57×; poly-ic 3.8×, splay 2.4×, raytrace 2.0×, deltablue 1.5×, nbody 1.45× | **≤ 1.10×** everywhere, and ≤ 1.0× wherever a loop or hot function runs more than ~1k times | same |
| **G2 steady** | steady Ir per cell, per token and per bench run | react 22,840/cell, acorn 18,972/token; bench steady column in §2.3 | fast tier alone ≤ 0.7× the interpreter (react ≤ 33k, acorn ≤ 46k); with optimized code behind it, ≤ today on every program (±1%) | beat today by the gap to V8, program by program (stage 4) |
| **G3 memory** | max RSS (sync and async) and JIT code bytes | sync +0.5–19 MB over the interpreter, async up to +34 MB; 3–25× Maglev's code size; code never freed | sync ≤ interpreter + 5 MB, async ≤ sync + 5 MB; code of a dropped compile freed | code ≤ 2× Maglev's for the same functions |
| **G4 compile cost** | Ir per compiled bytecode word and per MIR instruction; recompiles per distinct function; ms per function against Maglev | ~17k Ir per MIR instruction; 43k–238k per word; 1.35 recompiles per function; 9–38× Maglev per function | **≤ 4k Ir per word**; no recompiles in the fast tier | ≤ 3× Maglev per function; ≤ 0.2 recompiles per function |
| **G5 coverage** | functions that reach the threshold but are rejected | 13 rejected distinct functions over the corpus (calls, gc call_method/constructor, op47, op79, kind, cmp_ref, cell_arg, osr) | 0, except for ops with no runtime helper, each listed | 0 |
| **G6 arm64** | the same G1–G4 on a Mac, MirTier against SlotsJit+MirJit | not measured: this VM is x86-64 | – | not worse than SlotsJit+MirJit on any gate, beyond noise (±3%) |

[estimate] I chose the G1 margin of 1.10× because the interpreter's whole-process wall time is already below node's on five benches (§2.4: closures, json-roundtrip, map-set, object-ops, string-regex). A JIT that slows a page's first run is a regression users see.

### 4.2 Stages

**Stage 0: a measurement harness** [days; no gate, it makes the gates checkable]
- Make §2 one script in the repository:
  - kernels at two lengths, the benches at 1 and 9 runs;
  - callgrind sync with per-thread Ir;
  - RSS, wall (min of N), `--jit-stats` and a `--trace-tier` summary: compiles, distinct functions, recompiles, words, MIR, bytes, rejects, deopts and drops;
  - node's compile ms and code size as the reference.
- Its output is one table per commit.
- Add an arm64 Mac run. The SlotsJit-versus-MirTier question cannot be answered on x86-64.

**Stage 1: pure moves, no behaviour change** [§1.4.1–1.4.2]
- Move the runtime helpers out of `SlotsJit.hx` into a runtime module: `misc`/`step`, `hj*`, `binop`/`unop`, `boxSlot`/`storeRef`, `stackEffect`/`jumpTarget`/`codeHasLoop`/`readsNewTarget`, `quietOp` and `landMirOf`'s queue.
  - The interpreter and MirJit's bridge call the module directly.
  - The interpreter's own shadowed cases for the 45 ops can go, or the helpers can be made from them: one copy, not two.
- Fold `Jit.hx`'s dispatch (`tryCompile`/`tryRun`/`tryOsr`) into MirTier on x86-64.
- **Gate:** Ir within ±0.5% on every run, identical outputs, both platforms build, unit tests pass.
- **Result:** SlotsJit becomes an arm64-only leaf, and x86-64 no longer links its compiler and stubs (~235 KB of dead code today).

**Stage 1b (decision needed): tier1 on x86-64.**
- `JitX64.hx` (1,490 code lines, 48 KB) and Tier 1A's x86-64 paths serve only `--no-mir-jit` and loops whose MirTier OSR is dead. [measured] Uses with MirJit on: 0 in every run.
- With MirJit off, tier1 is worth 1.4× steady on crypto (harness: 20.1 vs 28.4 ms per run against `--jitless`) and at most 4% on react-cells. It compiles nothing in acorn-words.
- Removing it makes `--no-mir-jit` an interpreter-only mode. That is the user's call: it changes a mode people may rely on to debug.
- **Gate:** G1–G3 unchanged with MirJit on (expected, since tier1 compiles nothing there).

**Stage 2: the Value integration experiment** (with the hxmc agent; the user asked for an experiment before any migration)
- hxmc provides an opt-in `hxmc.Value` (I64 tagged) and **GC-visible JIT frames**: a segment of Value slots that the moving collector scans and updates, plus a collection counter, so compiled code reloads pointers only when a collection really happened.
- MirJit gets a `fast` switch in `prepare` for a slice of functions. Start with leaf functions without loops, then all functions. The switch means:
  - Value slots;
  - one pass;
  - no kind speculation;
  - IC fast paths plus local slow paths;
  - no bails;
  - `simplifyCfg` and `dce` only;
  - a local register allocator (§3.2).
- The interpreter's frames stay split. Conversion happens only at the interpreter↔JIT boundary.
- **Gate (on the slice):** G4 fast (≤ 4k Ir per word) and G2 fast (≤ 0.7× the interpreter), measured per function from `--trace-tier`; no new test failures.
- **Kill criterion:** if fast mode on the same MIR pipeline can't get under ~10k Ir per word, a template emitter (Sparkplug-style, straight from bytecode to hxmc's assembler) is the fast tier instead, and MIR stays for the optimized tier only.

**Stage 3: fast mode becomes the first JIT tier on x86-64**
- The pipeline becomes interpreter → fast → optimized, where optimized is today's MirJit.
- Optimized compiles only functions whose fast code is hot, once their IC feedback has settled. The threshold is a budget: estimated compile Ir (MIR count × 17k today) against observed run time, not the fixed calls=32.
- The compile gates that exist only because compiles are expensive go away: `whole`, `CALL_WORDS`/`JS_CALL_WORDS`/`STEP_WORDS`, `minLength`.
- Fast and optimized code call each other through the DNL table, and a callee that tiers up does not force its callers to recompile (§3.4).
- **Gates:** G1, G3 fast, G4 fast and G5. G2 must not regress: with the optimized tier behind it, steady Ir ≤ today on every program.

**Stage 4: optimized mode on Value**
- In order of measured payoff:
  1. Recoverable slow paths for IC misses: ~277 of ~410 deopts, and most recompiles.
  2. Speculation as a refinement: unboxed F64/I32 SSA values where feedback says numbers, with Value as the fallback instead of a bail.
  3. Function summaries for calls.
  4. Budgeted inlining guided by V8's inlining decisions on the corpus. The coordinator is measuring V8 with inlining off: React ~40% slower, acorn ~47% slower.
  5. Escape analysis for the objects that inlining exposes.
  6. Capped eager block versioning at polymorphic merges (§3.5a).
- Make regalloc cheaper for large functions (41% of today's compile): a linear-scan fallback above a size, or a budget.
- **Gates:** G4 final (≤ 3× Maglev per function, ≤ 0.2 recompiles per function), G3 final (code ≤ 2× Maglev), G2 against node's steady state per program. The user's goal is to match or beat V8.

**Stage 5: arm64 onto MirTier, then delete**
1. Turn MirTier on for arm64 behind a flag: drop the `isArm64` gates, set `slotRefs` true, no body mode (§1.4.3).
2. Give MirTier what arm64 gets from SlotsJit today (§1.4.4–1.4.5):
   - DNL entries that Haxe natives can call (array HOFs, sort comparators, `Map`/`Set.forEach`);
   - polymorphic ICs in fast code;
   - code reuse across page reloads (`compiledBefore`, CodeCache origin);
   - cheap non-direct calls (today ~45 ns more through `mir_call`).
3. Measure on a Mac against SlotsJit+MirJit: gate **G6**.
4. Only then delete:
   - SlotsJit: 8,681 code lines, 348 KB linked;
   - tier1: `Jit.hx`'s Tier 1A and OSR (~2,350 code lines), `JitX64.hx`, and the `Arm64`/`X64` tier1 emitters, ~5k code lines and ~99 KB;
   - `BodyIsel` and body mode;
   - the `info+32/36/40/48` entries;
   - jitState 5 and its paths in `Run.hx`;
   - `Def.jitInfo`.

   What remains is: interpreter, MirTier, MirJit (fast + optimized), the runtime helpers and hxmc's back end.

### 4.3 What to avoid investing in now

- **SlotsJit**: new ops, stubs, ICs, specialization, HOF/sort fast paths and template reuse. All of it goes in stage 5. On x86-64 it doesn't run at all.
- **tier1**: anything beyond keeping it working: new Tier 1A ops, OSR cases, emitter work.
- **Body mode**: `BodyIsel`, the X19..X28 pinning, SlotsJit's call-stub entries into MirJit, `mir_slots_step`/`mir_slots_bail`, the `info+32` budget.
- **MirJit's kind-speculation machinery** (§3.3), because Value replaces it:
  - flip codes, `learn`/`MAX_LEARNS`/`MAX_BAILS`/`MAX_RECOMPILES` tuning;
  - `fixAt` retries, `joinBoxes`/`JOIN_BOX`;
  - the tag arrays, `untagNums`, `takeOut`'s tag checks, entry argument guards.
- **Inline boxing sequences**: the BoxFloat bump allocator in MIR, `YOUNG_FULL` bails, the small-int table paths.
- **Tuning the compile gates** (`whole`, `CALL_WORDS`, `JS_CALL_WORDS`, `STEP_WORDS`, `MAX_LEN`/`MAX_BODY_LEN`, `minLength`, the calls=32 threshold). They ration an expensive compiler. Once the fast tier makes compiling cheap, the optimized tier needs a budget, not these rules.
- **Async compile tuning**: re-measure on an idle multi-core machine first. On this VM async was slower than sync in wall time and cost +18–22 MB of RSS (§2.4).

**Low-regret work worth doing now**, because it survives every stage:
- the stage 0 harness and the stage 1 moves;
- local slow paths for IC misses in today's MirJit (§3.5b, ~277 deopts). They carry over to Value code unchanged, minus the post-call kind check;
- freeing code on drop and recompile (`JitMem` never frees);
- direct calls (DNL) to small callees that today go through Haxe: acorn's `getKeyword`, 79,835 calls; react's `$createElement`;
- hxmc's GC-visible frames, which the Value work needs anyway.

## Sources [literature]

- Chevalier-Boisvert & Feeley, *Simple and Effective Type Check Removal through Lazy Basic Block Versioning*, ECOOP 2015: [arXiv 1411.0352](https://arxiv.org/pdf/1411.0352), [LIPIcs](https://drops.dagstuhl.de/entities/document/10.4230/LIPIcs.ECOOP.2015.101)
- Chevalier-Boisvert & Feeley, *Interprocedural Type Specialization of JavaScript Programs Without Type Analysis*, ECOOP 2016: [arXiv 1511.02956](https://arxiv.org/pdf/1511.02956.pdf)
- Chevalier-Boisvert & Feeley, *Extending Basic Block Versioning with Typed Object Shapes*: [arXiv 1507.02437](https://arxiv.org/abs/1507.02437v1)
- Chevalier-Boisvert & Feeley, 2014 preprint on basic block versioning in Higgs: [arXiv 1401.3041](https://ar5iv.arxiv.org/html/1401.3041)
- V8 with inlining off (React ~40% slower, acorn ~47%): reported by the coordinator and being measured there, not by this study.
