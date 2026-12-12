# ant and LibJS next to Helder

Two more engines whose choices bear on Helder's plan: NaN-boxed values, an
interpreter, and a JIT tier where MIR or an SSA compiler of their own does the
code generation.

- **ant**: github.com/theMackabu/ant at `d3bc8ef54738eabb85477b69af4cbe43ab002546`.
  It is C23, with a stack-bytecode interpreter called Silver. Its first JIT
  tier is an SSA compiler of its own (`src/jit/opt`). Its MIR JIT
  (`src/jit/emit_*.c`, on its own fork of MIR) is the fallback.
- **LibJS**: Ladybird at `c6ceede0ef1738e0395205be27b1136943a14e93`. It is
  now mostly Rust (`Libraries/LibJS/Rust`, `libjs_jit`). Its interpreter is
  written in a DSL called Flap and assembled at build time. It has one
  optimizing JIT with no baseline tier.

Each claim below is marked by where it comes from:

- **[measured]**: measured here, with callgrind or wall time.
- **[source]**: read in the engine's source at the commit above.
- **[estimate]**: a guess, labelled as one.

## Building them

    ENGINES_SRC=/home/user/engines node apps/js/jitdb/build-engines.mjs ant libjs

The script clones each engine at its pinned commit into `ENGINES_SRC` (default
`~/engines`). It builds there and copies the binary, with a `COMMIT` file,
into `bin/jitdb/ant/ant` and `bin/jitdb/libjs/js`. Both are optimized and keep
their symbols. Nothing of theirs is vendored into this repo.

### ant

- **Toolchain.** ant needs clang ≥ 22 for C23 `-fdefer-ts`, from apt.llvm.org,
  and meson ≥ 1.4 for `gnu23`. The script installs meson 1.12 into a venv
  under `ENGINES_SRC`.
- **Build.** meson runs with `--buildtype=release -Doptimization=3
  -Ddebug=true -Dstrip=false` and LTO, PGO and native tuning turned off. The
  optional parts the kernels don't reach are turned off: temporal, intl,
  encoding_rs, sandbox, sqlite. TLS comes from the system's OpenSSL.
- **Dependencies.** The meson wraps that point at github.com release
  tarballs can't be fetched here, because the proxy refuses
  github.com/codeload. The script clones those repos at the wrap's tag
  instead and applies the wrap's overlay and patches. Their `source_hash`
  goes unchecked, and the script says so when it runs.
- **c-ares.** Its release tarball ships a configure-generated
  `ares_build.h`; the script copies meson's generated one into place instead.

### LibJS

- **What the script builds.** It builds the `js` tool and only what `js`
  links: AK, LibCore, LibTextCodec, LibThreading, LibUnicode, LibGC, LibMain
  and the Rust runtime crate with features `allocator jit`. This uses
  Ladybird's own CMake files, under a reduced root CMakeLists that the script
  writes.
- **Dependencies.** vcpkg isn't used. The script builds the dependencies at
  the versions in Ladybird's `vcpkg.json` overrides, with its overlay ports'
  patches and options:
  - fast_float 8.3.3, simdutf 9.5.0, zmij 1.2 (with Ladybird's patch).
  - mimalloc 2.2.7, built secure with no padding, as Ladybird's port builds
    it.
  - llvm-libc headers at Ladybird's pinned commit.
  - ICU 78.3, built static from source.
- **Rust.** Rust 1.98.0, the channel in `rust-toolchain.toml`, comes from
  static.rust-lang.org.
- **Build type.** It is a Release build (`-O3`, Ladybird's flags, which
  include `-march=native`). The symbol table is kept; there is no DWARF.
- **Refused hosts.** github.com pages and release assets, and
  codeload.github.com, are refused here. Every GitHub dependency is
  therefore a `git clone` at its tag. crates.io's web API is refused too, but
  cargo only needs index.crates.io and static.crates.io, which are allowed.

**LibJS can't run under valgrind [measured].** At start-up, LibGC reserves
2 × 32 GiB of address space so that it can align its 32 GiB heap region
(`LibGC/HeapRegion.h`). Valgrind refuses that mmap (EINVAL), and `js` traps
in `GC::HeapRegion::HeapRegion()`. The region's size is a `constexpr` that
the compressed 32-bit cell offsets depend on, so it can't be changed without
patching LibGC. So there are no callgrind numbers for LibJS below, only
native wall time. engines.mjs still defines `libjs` and `libjs-interp`, with
its perf map (`LIBJS_JIT=perf-map`), for a valgrind that can run it.

## How they are run

| engine | command | what runs |
|---|---|---|
| `ant` | `ant --gc-threads=0 f.mjs` | as it ships: the opt tier first, MIR where that declines |
| `ant-mir` | the same, with `ANT_DEBUG=opt:off` | the MIR JIT alone |
| `ant-interp` | `ant --gc-threads=0 --jitless f.mjs` | the Silver interpreter alone |
| `libjs` | `js -m f.mjs`, with `LIBJS_JIT=sync,perf-map` | its JIT, compiling on the script's thread |
| `libjs-interp` | `js -m f.mjs`, with `LIBJS_JIT=off` | the Flap interpreter alone |
| `helder-interp` | `helder-js --jitless f.mjs` | Helder's interpreter alone |
| `v8-ignition` | `node --jitless f.mjs` | V8's interpreter alone |

Both engines run the kernel bundles (`bin/jitdb/target/*.mjs`) as ES modules
with no adapter. Both print the same result lines as node:
`1600:39690:118` and `21048:1912882202` **[measured]**.

Notes on running them:

- **ant's script thread.** ant runs the script on a thread of its own; its
  first thread only loads. engines.mjs's `jsThreadFirst` therefore counts
  the thread that ran the most.
- **ant's code map.** `ANT_DEBUG=jit:perf-map` writes
  `/tmp/perf-<pid>.map`, with `opt:` and `jit:` entries, so its code is
  attributed to a tier.
- **ant-mir under valgrind.** It fails every time with "Fatal failure in
  matching insn: sub hr4, hr4, 88" in MIR's `target_translate`, even under
  `--tool=none`. Natively it runs fine. So it has wall time only.

## Steady instructions per unit [measured]

Each number is callgrind Ir on the script's thread:
(Ir at the long run − Ir at the short run) / Δrounds / units. React runs
20→40 rounds over 1600 cells; acorn runs 5→15 rounds over 21048 tokens.
Compiles land on the measured thread for every engine: V8 runs without
concurrent recompilation, helder-js with `HELDER_MIR_ASYNC=0`, and ant
compiles on its own thread.

| engine | acorn-words | react-cells |
|---|---:|---:|
| v8 (node 24, all tiers) | 2,808.5 | 4,795.2 |
| **ant** (opt tier + MIR fallback) | **6,061.5** | **23,013.4** |
| helder (the main tree's bin/jitdb/helder-js, same day) | 19,133.0 | 22,834.7 |
| v8-ignition (`--jitless`) | 33,629.4 | 20,139.6 |
| **ant-interp** (Silver) | **98,794.3** | **57,924.1** |
| helder-interp (`--jitless`) | 72,392.2 | 48,912.1 |

How the interpreters compare:

- **Ir.** Helder's interpreter runs fewer instructions than ant's (0.73× on
  acorn, 0.84× on React). It runs 2.2–2.4× more than V8's Ignition.
- **Wall time.** Helder's interpreter is no faster than ant's natively (see
  below), so Ir alone flatters it. LibJS's interpreter can't be counted
  here, but natively it is about 3× faster than either.

## Where ant's instructions go [measured]

`engine-buckets.mjs` splits the cost by bucket. Natives are bucketed by
engines.mjs's `nativeKind`; compiled code is bucketed by tier from the perf
map.

| bucket | ant acorn | ant-interp acorn | ant react | ant-interp react |
|---|---:|---:|---:|---:|
| jit opt (opt-tier code) | 3,684.6 (61%) | – | 2,711.5 (12%) | – |
| jit ? (code outside the map) | 239.7 | 251.0 | 178.3 | 179.3 |
| interp (`sv_*`) | 157.8 | 79,691.2 (81%) | 1,872.7 (8%) | 33,163.1 (57%) |
| runtime (everything else native) | 1,356.4 (22%) | 17,456.9 (18%) | **15,751.6 (68%)** | 21,911.7 (38%) |
| builtin (`builtin_*`) | 289.2 | 321.3 | 1,306.1 | 2,061.7 |
| gc | 303.6 (5%) | 1,073.8 | 212.1 | 608.4 |
| compile | 30.2 | – | 981.0 (4%) | – |
| **total** | **6,061.5** | **98,794.3** | **23,013.4** | **57,924.1** |

What the buckets show:

- **ant on React** spends 68% in native runtime and only 12% in compiled
  code. Its opt code calls out to generic property paths: the `for…in` over
  props and generic GET_FIELD described below.
- **ant on acorn** spends 61% in its own code.
- **Compiling on React.** React still spends 4% compiling between rounds 20
  and 40, so the opt tier recompiles after exits. The `compile` bucket's
  name patterns may also catch some runtime functions **[estimate]**.
- **"jit ?"** stays at about 180–250 per unit even with `--jitless`, so it
  is generated code outside the perf map, presumably regexp code (pcre2's
  sljit) **[estimate]**.

## Native wall time and memory [measured]

Each figure is the minimum of 5 runs. The machine was shared with other
agents' valgrind runs (load average 10–17 on 4 cores), so treat these as
rough, ±30%. The empty script gives start-up. RSS is the peak, for one run.

| engine | empty | react 5 | react 40 | acorn 5 | acorn 15 | peak RSS acorn 15 |
|---|---:|---:|---:|---:|---:|---:|
| node 24 | 0.066 s | 0.108 | 0.232 | 0.189 | 0.318 | 64 MB |
| ant | 0.009 | 0.116 | 0.273 | 0.184 | 0.320 | 32 MB |
| ant-mir | 0.008 | 1.302 | 1.487 | 0.644 | 1.324 | 40 MB (140 MB on react) |
| ant-interp | 0.010 | 0.109 | 0.626 | 1.277 | 3.377 | 29 MB |
| libjs (JIT, async) | 0.014 | 0.046 | 0.189 | 0.126 | 0.253 | 91 MB |
| libjs-interp | 0.010 | 0.061 | 0.254 | 0.627 | 1.260 | 86 MB |
| helder | 0.009 | 0.140 | 0.731 | 0.754 | 1.411 | 54 MB |
| helder-interp | 0.009 | 0.114 | 0.532 | 1.269 | 3.820 | 29 MB |

What the wall times show:

- **LibJS's interpreter.** It is the fastest interpreter here by far: on acorn
  it is 2.7× faster than ant's and 3× faster than Helder's. LibJS with its
  JIT is the fastest engine on both kernels, node included, at these short
  run lengths.
- **ant-mir.** Its MIR-only mode spends over a second before react's first
  round (1.30 s for 5 rounds against 1.49 s for 40), and 140 MB. MIR's
  compile time and memory, at ant's thresholds, cost more than anything the
  code wins back. That is presumably why ant made its own SSA tier primary
  **[estimate]**.

## Insights for Helder

### (a) Values, and how the collector finds them

**Both engines NaN-box, with compressed payloads [source].**

- **ant** (`include/value.h`):
  - Tagged values are the words above `0xFFF0000000000000`.
  - A 5-bit type sits at bits 51–47, with a 47-bit payload.
  - A reference is an offset into a cage of up to 2^44 bytes, so a pointer is
    the cage base plus the offset, and offset 0 is null.
  - Every other word is a raw double. **There is no int32 tag.** Integers are
    doubles, and the opt tier's representation and truncation passes recover
    int32 inside compiled code.
- **LibJS** (`LibJS/ABI`, `GC/NanBoxedValue.h`):
  - The base tag is `0x7FF8` at bit 48, and the sign bit marks a cell.
  - Cell tags: object, string, symbol, accessor, bigint. Non-cell tags:
    boolean `0x7FF9`, **int32 `0x7FFA`**, empty `0x7FFB`, undefined
    `0x7FFE`, null `0x7FFF`.
  - A cell payload is its offset in the one 32 GiB, size-aligned heap region.
  - Heap-to-heap pointers that aren't Values (`GC::Member`, such as an
    object's shape) are **32-bit**: an offset in units of 8 bytes.
  - So a LibJS object header is 32 bytes. It holds the shape (u32), flags, a
    pointer to named properties (inline storage at first), and a pointer to
    the indexed elements.

**Numbers never allocate in fields or arrays, in either engine [source].**

- ant's objects hold `ant_value_t` slots: 4 inline, plus wider cell sizes and
  an overflow array. Its arrays are a dense `ant_value_t*` with len and cap.
- LibJS's named properties are a `Value[]`, inline after the header first.
  Its elements are `Packed`, `Holey` or `Dictionary`.
- Neither has an unboxed-double array kind like V8's
  `PACKED_DOUBLE_ELEMENTS`. With NaN-boxing, a boxed double is already a
  double, so such a kind would only save the tag check.

**Finding pointers.** Both scan the native stack conservatively, which means
compiled code needs no stack maps.

- **ant [source]** (`src/gc/objects.c`):
  - It scans the interpreter's own stack and frames precisely
    (`gc_scan_vm_stack`).
  - It scans the C stack, after a `setjmp` that spills the registers,
    conservatively (`gc_scan_range`). A word counts if it is a raw pointer
    into the cage that lands in an object, closure or upvalue arena, or a
    NaN-boxed reference whose payload does.
  - It never moves anything, so conservative roots cost nothing extra.
  - Generations: young objects sit on `js->objects`. A minor GC promotes the
    survivors **in place**: a generation bit is set and the object moves to
    `objects_old`. The write barrier (`include/gc.h`) checks the writer's
    generation first, then whether the value stored is a young heap reference,
    and puts the writer in a remembered set. Large arrays get a card table
    instead.
  - A number stored into a field fails the first `is_tagged` test, so it
    never reaches the barrier's slow part.
- **LibGC [source]** (`LibGC/Heap.cpp`, `HeapRegion.h`, `JIT/ARCHITECTURE.md`
  §3.5):
  - It marks and sweeps, with no generations that I found.
  - It scans the native stack and saved registers conservatively
    (`add_possible_value`). A word counts if it is a NaN-boxed cell, a raw
    address into a cell, or either 32-bit half read as a compressed offset.
  - **It moves cells only in collections that don't scan the stack.** Those
    run on an outermost event-loop turn, when the embedder vouches that no
    cells are on the stack. Cells reached by value rather than through a
    slot it can update are pinned (`PinReason::Edge`, `Root`).
  - So JIT code is never moved under, and the JIT needs no stack maps. Its
    one rule is that a node that accesses memory through a derived address
    (for now, only a typed array's data) also takes the owning cell as an
    input, so the cell stays live up to the access.

**For Helder [estimate]:**

- NaN-boxing with compressed payloads is what both of these recent engines
  chose. A 32 GiB size-aligned region, with offsets that are also 32-bit
  compressed `Member` pointers, gets V8-style pointer compression for
  heap-to-heap edges while keeping 64-bit NaN-boxed Values. That shrinks
  shapes and object headers.
- LibJS keeps an int32 tag; ant has none. ant's opt tier needs truncation
  and representation passes to get int32 back, and its interpreter does
  integer work in doubles. An int32 tag costs one tag value and makes the
  interpreter's integer paths, and array indexes, cheap without a JIT.
  That favours keeping int32 in hxmc.Value.
- Conservative stack scanning with no moves while the stack is live, as both
  do, is the cheapest way to let MIR or SSA code keep Values in registers
  without stack maps. LibGC's "compact only when the stack is empty" gets
  compaction anyway.

### (b) ant's MIR JIT as an analogue of Helder's interpreter → MIR plan

**[source]:**

- ant's MIR JIT emits MIR per Silver bytecode (`src/jit/emit_*.c`, about
  22k lines with `sv_asm.c`, a thin layer over `MIR_new_insn`). MIR's
  generator then compiles that.
- Tier-up happens at 100 calls (`SV_JIT_THRESHOLD`), or by OSR at 500 back
  edges, scaled by code size.
- At this commit, though, ant tries its **opt tier first**, and keeps the
  MIR JIT only for functions the opt tier declines. The opt tier is
  `src/jit/opt`, about 27k lines. It has its own SSA IR, a builder from
  bytecode plus feedback, and passes: allocation sinking, escape analysis,
  bounds-check elimination, boxed arithmetic, check elimination, GVN, LICM,
  representation, truncation, simplify, branch fusion and DCE. It has its
  own linear-scan register allocator and x64/a64 assembler, plus exits and
  watchpoints for invalidation.

**[measured]:**

- With the opt tier on, both kernels run in opt code only. The perf map has
  no `jit:` (MIR) entries.
- Opt-tier statistics (`ANT_DEBUG=dump/opt:stats`, native):
  - acorn 15 rounds: 19 functions compiled, 46 calls inlined, 4 exits,
    15.6 ms compiling (51 ms on a cold first run), 93 KB of code.
  - react 40 rounds: 16 compiled, 11 inlined, 5 exits, 41.9 ms, 104 KB.
- MIR alone, natively, is 3.7× slower than the opt tier on acorn 15 (1.32 s
  against 0.32 s) and 5.4× slower on react 40 (1.49 s against 0.27 s). On
  react, 1.3 s of that comes before round 5: compile time. It also takes
  140 MB.
- On React, ant (23,013 Ir/unit) is about level with Helder. On acorn it is
  2–3× better. The React gap is one generic site: the props `for…in` in
  `pushStartGenericElement` (bc 64, line 746) ran the generic `GET_FIELD`
  step 255,193 times.

**For Helder [estimate]:**

- ant is a team that went exactly the "interpreter → MIR" way and then built
  an SSA tier of their own in front of it. Their MIR tier compiled slowly
  and big enough, at a 100-call threshold, to lose to their own interpreter
  on short runs (react 5: ant-mir 1.30 s against ant-interp 0.11 s).
- If Helder's MIR tier stays, it should compile less, or later, than ant's
  did:
  - Raise the threshold, or compile only the hot loops by OSR.
  - Keep MIR's optimization level low.
  - Measure compile time per function the way `opt:stats` does.
- The real gains on these kernels come from what ant's opt tier does that a
  per-bytecode MIR translation can't: inlining (46 call sites on acorn),
  representation selection, and check elimination.
- React stays bound by a generic keyed or `for…in` property path in every
  engine but V8. A fast path for `for…in` over own enumerable properties,
  through an enum cache keyed by shape, pays off whichever tier runs it.

### (c) LibJS's interpreter

**[source]:**

- **The bytecode** is register-based with an accumulator. A Call takes
  7 bytes plus 1 byte per argument.
- **The handlers** are written in **Flap**
  (`LibJS/Interpreter/interpreter.flap`, 4,858 lines). Flap is a typed DSL
  with `handler`, `inline fn`, `guard … else label`, `@cold` closures for
  slow paths, and `dispatch_next`.
- **flapc** (`LibJS/Flap`, about 56k lines of Rust) compiles the handlers to
  x86-64 or aarch64 at build time. It does SSA, register allocation and
  emission, so the interpreter loop's state stays in fixed registers
  (`pc`, `pb`, `values`, `exec_ctx`, `dispatch`). That is the same idea as
  V8's Ignition handlers (CSA) or JSC's offlineasm, but typed and with a
  real register allocator.
- **Two builds from one source.** The interpreter is assembled twice: plain,
  and profiling (`@profiling` functions). Each executable has a dispatch
  table by its tier (`InterpreterTier`):
  - `Plain`: the JIT is off, and nothing counts or profiles.
  - `WarmingUp`: function entry, back edges, calls and returns use the
    profiling handlers, which count the tier-up budget. Everything else is
    plain, so "code that only runs a few times never pays for profiling".
  - `Profiling`: all profiling handlers, after `warmup` (8) invocations.
  - `Unprofiled`: for executables the JIT never compiles.
- **Inline caches** are side tables per executable
  (`property_lookup_caches`), indexed by an operand. `GetById` tries the
  cache inline and falls back through `asm_try_get_by_id_cache`, then the
  `get_by_id` slow path. Getter calls can switch to the callee's frame and
  `goto_handler` with no native recursion
  (`asm_try_inline_get_by_id_accessor`).
- **No baseline JIT.** "The interpreter's caches are the baseline"
  (`JIT/ARCHITECTURE.md`). The one optimizing JIT has these defaults:
  threshold 400, warm-up 8, compiles on cores−1 threads, callee boost 16,
  inline budget 250, size 30, depth 5. It works from a plain-data snapshot
  (the compiler never touches the heap), builds an SSA graph with inlining
  and frame states, then runs passes, register allocation and code
  generation, and installs the code with its dependencies.

**[measured]:** LibJS's interpreter runs acorn 15 in 1.26 s natively, ant's
in 3.38 s and Helder's in 3.82 s. On react 40 the times are 0.25, 0.63 and
0.53 s.

**For Helder [estimate]:**

- A fast interpreter is worth more than a baseline JIT here. LibJS gets
  within 2× of its JIT on react with the interpreter alone, and skips the
  baseline tier altogether.
- The ingredients are:
  - handlers generated with real register allocation;
  - register bytecode;
  - side-table inline caches checked inline in the handler;
  - JS-to-JS calls with no native recursion;
  - profiling only once code is warm.
- The two-dispatch-table trick is cheap to copy in any interpreter whose
  dispatch goes through a table pointer. It pays for profiling only where
  it's needed.

### (d) Ir by bucket

See "Where ant's instructions go" above **[measured]**.

- **ant on acorn:** 61% is opt-tier code, 22% native runtime, 5% the
  collector. Before the split, the top natives were `gc_objects_run_minor`,
  `builtin_string_slice`, `regexp_exec_internal` and `vstr`.
- **ant on React:** 68% is native runtime and only 12% compiled code.
- **ant-interp:** 81% (acorn) and 57% (React) is `sv_execute_frame` and its
  inline caches. The rest of its react profile is `vstr`,
  `strict_eq_values`, the GET_FIELD inline cache and `js_obj_ptr` (cage
  decode).
- **LibJS:** no buckets, because it won't run under valgrind.
