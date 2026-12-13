# jit2: CPU- and memory-level optimizations — audit, measurements, ranking

Research track. The shared worktree was not changed and nothing was committed.
All experiments ran in a copy, `res/r` (the worktree plus a private copy of the
hxmc sources), with its own binaries in `res/`.

**Labels.**
- **[measured]**: wall time on this noisy 4-core x86-64 host, min of 3–5 runs.
  The same binary often varies ±15%.
- **[simulated]**: valgrind cachegrind or callgrind. These give instruction
  counts (Ir), simulated cache misses and simulated branch mispredicts.
  - "Steady Ir/call" is per call of the benchmark function, taken as
    (13 calls − 5 calls) / 8, so compilation cancels out (`res/w`).
  - valgrind counts each `rep stos` byte as one instruction, so Ir overstates
    allocation-heavy code.
- **[static]**: objdump, llvm-objdump and llvm-mca.

There are no hardware counters, and no ARM64 code was executed.

Baseline is `wt/bin/jit2-b` (HEAD 4c5149e), run with
`--tiers --compile-share=0`.

## 1. Top findings

### F1. Properties past the 6th slot never hit the inline cache (areas 1 and 2)

**What happens.**
- Every object starts with a fixed inline capacity of 6. This covers
  `Obj.rootFor` (Obj.hx:247), `plainRoot` and prototypes.
- `Lib.getIc` fills the cache only when `i < s.cap` (Lib.hx:553, :538).
- So a read of a property in the overflow array always calls `jit2_get_ic`:
  a C call, a `StringMap.get` and a prototype walk. That is about 200–300 Ir
  per read.

Found with `JIT2_MISS=1` (in `res/jit2-miss`).

**Where it hits.**
- **nbody:** `Body` has 7 fields, so `.mass` misses on every read (60K misses
  per site per shape).
- **richards:** `TaskControlBlock.prototype` has 9 methods. The method
  calls `run` and `checkPriorityAdd` miss every time (98,595 per shape).
  - `jit2_get_ic`, `StringMap.get` and `jit2_ic_probe` together take 37% of
    the steady state.
  - Any class with more than 5 methods pays this.
- **Held-out programs:** `Math.imul`, `Math.round` and `Math.pow` are
  overflow own properties of `Math`, so they always miss:
  - bytecode_vm: 1.77M misses;
  - automata: 107K;
  - query_engine: 106K;
  - raytracer: 154K;
  - text_stats: 209K.

**Prototypes built.**
- **P1 (4 lines).** A prototype hit on an overflow slot is cached with
  holder = the prototype's overflow array and offset = its index in that
  array.
  - Compiled code already reads `[holder + off]`.
  - The overflow array is only replaced when a key is added, and adding a key
    bumps the epoch first (Obj.hx:333). A stale holder is never read.
- **P8.** An own overflow slot gets a negative offset, −8 − 8k.
  - The specialized read emits `load(load(ov, 8), 8k)`.
  - The generic read selects base and offset without a branch.
- **P2.** `JIT2_INSTCAP=8` stands in for per-constructor capacity.

With P1, P2, P8 and P4–P6 all on, `node apps/jit2/test.mjs` passes 598/598.
The baseline also passes 598/598.

| | steady Ir/call [sim] | steady ms [meas] |
|---|---|---|
| richards: base → P1 | 262.0M → 166.6M (**−36%**) | 18.2 → 12.1 |
| nbody: P1 → P1+P2 (cap 8) | 203.9M → 55.0M (**−73%**) | 14.3 → 3.2 (node ≈ 12) |
| raytrace: P1 → P1+P2 | 34.4M → 35.0M (+1.5%) | noise |
| deltablue: base → P1 | 180.6M → 180.5M | same |

With P8, bytecode_vm's misses go from 1,774,750 to 2. The remaining misses are
on primitive receivers other than strings (`n.toString()`), which are never
cached.

### F2. Megamorphic reads call the runtime

With `ways=2` and `probe=2` (the defaults), a read checks both entries inline.
It then calls `jit2_ic_probe` only to hash into the megamorphic table
(genericRead, Jit.hx ≈3753). That call is 11.5% of deltablue's steady state.
`probe=2` was chosen in E2 when `ways` was 4.

With `--probe=0` (an existing flag) the hash probe is inlined:

| steady Ir/call [sim] | default | `--probe=0` | code |
|---|---|---|---|
| deltablue | 180.95M | 149.35M (**−17.5%**) | +7.7% |
| richards | 166.6M | 146.2M (**−12%**) | +4.2% |

**Caveat.** On compile-bound whole programs this inline code in *every* generic
read costs compile time (section 3). Inline it only where feedback says the
site is megamorphic.

### F3. 64-bit immediates are 8–14% of executed JIT instructions [sim]

Measured with callgrind's per-instruction data mapped onto the dumped code
(`tools/hot.py`, `imm.py`).

| | movabs share of JIT Ir | roots-area address | ref bound 2^48−11 | int tag | double offset 2^49 |
|---|---|---|---|---|---|
| nbody | 13.9% | 13% | 12% | 19% | 45% |
| raytrace | 11.1% | 28% | 26% | 16% | 18% |
| richards | 9.9% | 51% | 36% | 8% | 0% |
| deltablue | 8.3% | 50% | 36% | 2% | 2% |

**Why they are there.**
- Constants are never rematerialized.
- `Opt.sinkCold` refuses to sink `Const` (Opt.hx:3279).
- Natively, `layoutTable` and the roots area lie above 4 GB, so each guard
  needs one more movabs than it does under valgrind.
- An example from richards' `this.state` read (2.08M executions):

```
movabs $0x7e02090e8,%rax   ; icp = rtRoot(at), Jit.hx:3376 — used only on the miss path
movabs $0xfffffffffff5,%rcx; lea -0xb(%rdi),%rdx; cmp %rcx,%rdx; jae cold   ; ref test, Jit.hx:3320
movzwl -0x8(%rdi),%ecx; cmp $0x19,%ecx; jne cold                           ; ifObject :3322
mov (%rdi),%ecx; and $0xffffff,%ecx; shl $2,%rcx; add $layoutTable,%rcx
cmpl $0xae,(%rcx); je hot_far                                              ; layoutTest :3744
```

### F4. Guard successes are taken branches

- `Jit.order` lays out blocks in RPO with `b.cold` blocks last.
- It does not use hxmc's loop-aware `Layout.order` (Driver.hx:1037).
- Neither one propagates coldness. The generic code reached from a cold miss
  ends up between a guard and its hot successor, so a guard compiles to
  `je hot; jmp cold`.
- In nbody's loop, the hot path continues 7 KB further on.
- In the adv kernel, 48 of 52 layout guards take the branch on success, even
  after the cold-propagation prototype. Their miss paths join generic versions
  of the settled compile, which are also reached from hot code.
- The float `sum` loop takes 7 taken branches in 25 instructions per element.

### F5. ARM64 [static]

The same MIR was selected with `Abi.get("linux-arm64")`
(`JIT2_A64DIR`, see "Files").

In nbody's optimized function (110,683 instructions):
- **27.7% are constant materialization** (mov-imm + movk).
  - An address takes 3 instructions plus the load.
  - TLS and helper addresses take 2.
- **ldp/stp:** 7 stp in the whole function, all in the prologue. 4.7% of
  the instructions are adjacent ldr/str pairs that could be merged.
- **Scaled index not used:** `lsl x1, x1, #2; ldr w1, [x3, x1]`.
- **No tbz/tbnz.**
- cbz/cbnz and csel are used.

**x86 vs ARM64 for the same MIR.**
- x86 code is *larger*: 617 KB against 443 KB.
- `mov` is 49% of x86 bytes:
  - 15,852 rsp reloads and 6,106 spill stores;
  - 13,031 reg-reg copies;
  - 7,978 movabs (9.1% of bytes).
- Dynamically, spills are 2.5–10.9% of x86 JIT instructions. x86's register
  count is the binding constraint.

**Guard + double field read + multiply, in llvm-mca** (`res/mca`, 200
iterations):

| version | instrs | znver3 cyc | skylake cyc | N1 cyc | M1 cyc |
|---|---|---|---|---|---|
| x86 now | 27 | 9.2 | 5.8 | | |
| x86 proposed | 16 | 2.7 | 3.6 | | |
| a64 now | 27 | | | 5.4 | 6.1 |
| a64 proposed | 18 | | | 5.0 | 3.8 |

- **x86 proposed:** the shr ref test, the layout id in the shape word, tag
  constants in registers or RIP-relative.
- **a64 proposed:** `tst #0xffff<<48`, `ldrh` for the layout, x27/x28
  holding the tag constants.

### F6. Smaller items

- **Latent out-of-bounds root write (Jit.hx:3005, `define_class`).**
  - `jit2_get_ic` is called with 3 of its 4 arguments, so `kid` is garbage.
  - Only 4 root words are reserved (`ic(4)`), but `fillEntry` walks `ways`
    entries.
  - A second shape at that site therefore writes roots ic+4..ic+7, which
    belong to the next allocations.
  - Reproduced with `res/kern/icbug.js`: site 4201 sees 3 shapes, and its
    second fill writes over 4205..4208. 4206 is the next site's IC.
  - Fix: `ic(4 * ways)` and pass `megaKey("prototype")` or 0.
- **Constructor shape stores:** an inlined constructor stores the shape word
  once per field (7 times for `Body`).
- **Constant int boxing is not folded:** `mov 0; movabs tag; or`. hxmc's
  optimizer is off (`Jit.optimize=false`).
- **"Both doubles" test:** it builds booleans
  (`setae; movzbl; setae; movzbl; and; test; jne`, from
  `And(cmp, cmp)`, Jit.hx:2614) where two branches would do.
- **NaN canonicalization:** 9 instructions per boxed double.
- **charCodeAt off its fast path:**
  - In `h = (h*31 + s.charCodeAt(i)) | 0`, the counter is merged into a
    number kind, so the inline charCodeAt (it needs `K.INT`, Jit.hx:2956) is
    skipped.
  - Each character then costs about 147 Ir through the helper, `intArg`,
    `toNumber` and `toStr` [sim, `kern/cc.js`].
  - A helper fast path for int arguments did not help, because the index
    arrives as a double word.

## 2. The prioritized areas

### A1. Adaptive object sizing (evidence: F1)
- **(a) Static count.** Inline capacity = max(6, distinct `this.x =` names in
  the constructor's bytecode, plus class fields). Prototypes get their method
  count at `define_class`.
  - Deterministic, so it suits AOT.
  - About 40 lines.
- **(b) Slack tracking for the rest.**
  - When a shape grows past its capacity, give the prototype a new `instRoot`
    with more room.
  - `new`-site caches refill.
  - Inline allocation embeds the shape, so it needs gen-style invalidation.
  - About 80 lines, medium risk.
- **Cost:** 16 bytes per object for every 2 extra words.
- With P8 in place, sizing becomes a constant-factor gain instead of a cliff.

### A2. Compact inline caches
- **Today.** An entry is 4 words: shape, offset+key, holder, epoch.
- **Monomorphic own reads never touch the entry.** They are a layout guard
  and a constant offset, so entry layout matters only to the generic and
  polymorphic paths and to the size of the roots area.
- **Proposal.**
  - 2-word entries: shape, plus offset+key+proto-bit.
  - Holder and epoch move to a side table.
  - That halves the root words per site, and an own hit saves one load and
    one test.
  - Validity cells per prototype chain, instead of one global epoch.
- **Expected gain:** under 2% of time, but a large saving in root words.
- Do F2 and P1/P8 first.

### A3. Specialized array storage
Doubles are already immediate words (bits + 2^49), so unboxed float64 elements
save *checks*, not allocation. int32 elements would also halve memory.

**What element loops cost today** [sim, `kern/farr.js`, `iarr.js`]:
- **`sum` over doubles: 25 instructions per element.** That includes two
  compares against `0x18(%rdi)` (the loop test and the bounds check), a hole
  test, an int test, a double test and a decode with 3 movabs, an overflow
  check on `i+1`, and 7 taken branches.
- **axpy: about 70 instructions per element,** with a 9-instruction NaN
  canonicalization on the store.
- **int `sum`: 18 instructions per element.**

**A "double elements" kind** in the array's shape, checked by the existing
guard, would bring these to an estimated ~8 and ~12 instructions per element.
- About 300 lines, medium risk: raw doubles need their own hxmc GC type.
- Do bounds-check elimination against `a.length` and profile-guided arm layout
  first.

### A4. Dedicated runtime registers
- **Near data (preferred):** put the JIT code, the roots area, `layoutTable`
  and the epoch in one region within ±2 GB.
  - On x86, absolute references become RIP-relative. On a64 they become
    `adrp` + `ldr`.
  - No register is spent, and it suits AOT.
  - It removes the roots-area and layoutTable movabs: 13–51% of all movabs,
    about 2–5% of JIT instructions.
  - About 60 lines.
- **Pinned roots or tag registers:** cheap on a64 (x27, x28). On x86 they are
  risky, with spills already at 7–11%.
- **Shadow-stack pointer in a register:** not worth it, since the runtime reads
  `rt_sp` from TLS.

### A5. GC root scanning [meas, RT_STATS=1]
- 6–13 minor collections per run of a tuned program take 0.02–0.12 s, mostly
  the compiler's own garbage.
- Each one scans the whole roots area (64K words, 512 KB) while only 5–6K
  words are used. That is negligible at the default 8–16 MB nursery.
- It dominates with small nurseries (E2b: 61 ms → 615 ms).
- **Fix:** scan up to the roots high-water mark, then the stack, as two ranges
  in hxmc `Gc.scanStack`. About 20 lines, low risk.

### A6. SIMD string primitives [sim]
- `Str.find` (indexOf) is already fast: about 4 bytes per Ir.
- `MemOps.compareAt` (equality and compare) is scalar, 16 bytes per
  iteration, about 0.4 Ir per byte.
- SSE2, AVX2 or NEON in hxmc `MemOps.bytes` would make long compares 2–4×
  faster. About 60 lines per ISA, and hxmc programs gain too.
- Not hot in these workloads. What is hot:
  - in the string-heavy held-out programs: compilation, `Lib.binary`,
    `Rt.strictEq`, sort through `callFn`, and IC misses;
  - elsewhere, string `===` (do it inline) and the charCodeAt kind issue
    from F6.

### A7. Instruction selection and layout

**Built and measured** [sim, steady Ir/call, all with P1+P2]:
- **P4:** cold propagation in `Jit.order`.
- **P5:** ref test as `(w−11) >> 48 == 0`, with no 64-bit immediate (7
  sites).
- **P6:** 32-bit shape compares. An object's word 0 always has INT_TAG in its
  high half.

| | P1+P2 | +P4 | +P5+P6 | all three |
|---|---|---|---|---|
| nbody | 54.96M | 53.66M | 54.83M | 53.67M (−2.3%) |
| raytrace | 34.96M | 34.92M | 34.78M | 34.67M (−0.8%) |
| deltablue | 180.95M | 180.25M | 179.60M | 178.32M (−1.5%) |
| richards | 166.58M | 167.33M | 166.00M | 166.74M |
| richards I1 misses | 1674K | 918K | 1382K | 796K (−52%) |

P4 grows code by 4.7%. These are small next to F1 and F2.

**Proposed, not built:**
1. **Profile-guided layout:** mark the edges the baseline never took as cold.
2. **Rematerialize constants at their uses in hxmc, and let sinkCold move
   Consts.**
   - Enabling Const in sinkCold alone changed 2 bytes, because the
     constants have uses in several blocks.
3. **Branch on And/Or as two branches in hxmc isel.**
4. **A 16-bit layout id in bits 32–47 of the shape word,** so the guard is a
   single `cmpw $L, 4(%r)`.

### A8. Assembly audit

Costs per operation, x86:
- object guard: about 12 instructions;
- number read: about 9;
- double box: about 9;
- runtime call: stores of `rt_sp` and of the frame home of each live
  reference. These are needed for GC correctness with a shadow stack.
  Register maps would remove them, but at a high cost.

Other waste:
- `mov %r8, %rsi` copies before indexing;
- duplicate bounds checks;
- an overflow check on a counter already bounded by the length;
- booleans re-tested after a phi.

ARM64 additionally: no ldp/stp, no scaled index, 3–4 instructions per
address, no tbz.

## 3. Held-out whole programs (measured only, not tuned on)

Whole-run Ir [sim] with cachegrind `--smc-check=all`. Every output matched the
baseline's.

Configurations:
- **b:** baseline.
- **P:** P1+P8+cap 8.
- **Q:** P + `--probe=0`.
- **R:** Q + P4, P5, P6.

| program | b | P | Q | R |
|---|---|---|---|---|
| bytecode_vm | 81030M | +0.7% | +2.5% | +2.0% |
| linalg_fft | 28195M | **+26.8%** | +29.5% | +18.6% |
| raytracer | 19414M | **+24.3%** | +58.5% | +37.3% |
| pathfind | 15069M | +1.9% | −9.7% | −0.2% |
| query_engine | 6838M | −1.7% | +3.7% | +3.4% |
| expr_parser | 5603M | +0.4% | +12.6% | +2.6% |
| json_roundtrip | 4327M | +4.6% | +21.3% | +8.7% |
| text_stats | 5093M | −0.2% | +2.1% | −0.1% |
| automata | 5883M | +0.2% | +0.8% | −1.0% |

**These runs are compile-bound:** `compileMs` is about equal to wall time,
for example linalg_fft 2.9 s of 2.8 s [meas]. The regressions are compile
cost, not slower code:
- **P8:** its branchless generic own-overflow path adds 6 MIR ops to every
  generic read. linalg_fft: code +13.6%, compile +19%, wall 2.80 → 3.55 s
  [meas].
- **P1:** more proto hits turn into method facts and inlining. raytracer:
  code +7.6%, compile +14%.
- **Q:** the inline megamorphic probe goes into every generic read.

Lessons for implementation:
- Emit the own-overflow handling only in specialized reads; in the generic
  read, branch to a cold arm.
- Inline the megamorphic probe only at sites that feedback shows are
  megamorphic.
- Count the extra inlining against the compile budget that the scalability
  track is building.

Steady-state wins (section 1) and whole-run cost have to be judged together
under the profitability gate.

## 4. Ranked optimizations

| # | Optimization | Benefit (evidence) | Complexity | Arch |
|---|---|---|---|---|
| 1 | Cacheable overflow slots: P1 (proto), P8 (own; specialized path plus cold generic arm) | richards −36% Ir, ms 18.2→12.1; bytecode_vm misses 1.77M→2 | P1 4 lines, low; P8 ~15, low | all |
| 2 | Per-constructor/class inline capacity: static count, then slack | nbody −73% Ir, 14.3→3.2 ms | 40 lines low / +80 medium | all |
| 3 | Fix define_class IC (3 args, 4 words) | correctness (OOB root writes) | 2 lines | all |
| 4 | Inline megamorphic probe at feedback-megamorphic sites | deltablue −17.5%, richards −12% steady; compile cost if applied everywhere | ~20 lines | all |
| 5 | Profile-guided layout plus cold propagation in hxmc `Layout.order` | P4 0–2.4% Ir, I1 misses −52%; 48/52 guards still taken | ~60 lines, low | all |
| 6 | Double elements kind plus bounds-check elimination against `length` | float loops 25→~8 and 70→~12 instrs/element (estimate) | ~300 lines, medium | all |
| 7 | Near data: RIP-relative / ADRP for roots, layoutTable, epoch | −2–5% of JIT instructions; a64 3→2 instrs per address (static) | ~60 lines, medium | x86, a64 |
| 8 | Layout id in the shape word | −4 instrs per guard; llvm-mca 9.2→~5 cyc on znver3 | ~40 lines, medium | all |
| 9 | hxmc: constant rematerialization, Const in sinkCold, And/Or branching | about half of movabs (8–14% of JIT instrs); setcc 1–3% | ~100 lines, low–medium; also helps the runtime | all |
| 10 | Tag tests without movabs: P5, P6 (done), x27/x28 on a64 | −0.2 to −0.7% Ir measured; M1 6.1→3.8 cyc static | done / ~30 | x86, a64 |
| 11 | a64 isel: ldp/stp, scaled index, tbz | 4.7% of instructions pairable | ~150 lines in hxmc, low | a64 |
| 12 | Inline string `===`; charCodeAt kind fix | ~147→~10 Ir/char; Rt.strictEq 1.8% of expr_parser | ~50 lines, low | all |
| 13 | 2-word IC entries plus validity cells | half the root words per site; <2% time | ~150 lines, medium | all |
| 14 | SIMD compareAt / indexOf in hxmc | 2–4× on long compares; not hot here | ~60 lines per ISA, low | SSE2/AVX2, NEON |
| 15 | Root scan to the high-water mark | ≈0 at the default nursery; large at small ones | ~20 lines, low | all |

## 5. Needs an ARM64 machine or hardware counters

- **ARM64 timing.** All of it: the effect of pinned x27/x28, and whether
  mov/movk sequences fuse on M1 or N1.
- **Branch mispredicts and taken-branch throughput.** cachegrind's Bcm moved
  ±30% with layout changes, which makes F4 and P4 untrustworthy. They need
  `branch-misses` and `br_inst_retired.near_taken`.
- **Front end.** I1, DSB and the cost of 10-byte movabs.
  - raytrace's simulated I1 miss rate is 2.2% with 734 KB of code.
- **Wall-time confirmation of the 1–2% effects.** They are below this host's
  noise.

## Files

- **`res/r`:** the experiment copy. P1 is on by default
  (`JIT2_NO_OVFPROTO` turns it off).
  - Knobs: `JIT2_OVFOWN`, `JIT2_INSTCAP`, `JIT2_COLDPROP`, `JIT2_COLDEARLY`,
    `JIT2_SHRREF`, `JIT2_CMP32`, `JIT2_MISS`, `JIT2_COLDDBG`,
    `HXMC_SINK_CONSTS`.
  - **`JIT2_A64DIR=dir`** writes `.a64` code for every compile, from the same
    MIR lowered for arm. The x86 code is still built from it and runs.
    - To disassemble:
      `llvm-objcopy -I binary -O elf64-littleaarch64 --rename-section=.data=.text,alloc,load,readonly,code f.a64 f.o; llvm-objdump -d --triple=aarch64 f.o`.
  - Code dumps are named `<id>_<name>_<addr>_<n>.bin`.
- **Binaries:**
  - `res/jit2-p9`: everything.
  - `res/jit2-p7sym`: with symbols.
  - `res/jit2-miss`: logs IC misses.
- **Tools** (`res/tools`):
  - `cg.sh`: steady-state cachegrind.
  - `ss.sh`: steady-state wall time.
  - `hot.py`, `ann.py`, `mix.py`, `imm.py`: map callgrind's per-instruction
    data onto the code dumps.
  - `a64stat.py`, `kcg.sh`, `pir1.sh`.
- **Data:** `res/cgout`, `res/cgABCD.txt`, `res/mca`, `res/kern`, `res/pir`,
  `res/test-*.txt`.
