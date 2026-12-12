# jitdb

What other engines' JITs do with real programs, function by function, next to
what helder-js does: a database to decide what to build from, and to measure it
by once built.

The unit is instructions executed (Ir, from valgrind's callgrind), in thousands
(ki): the same for every engine, with no timing noise. It misses what the
hardware does with them (caches, branch prediction), so a change still needs a
wall-clock check.

    node apps/js/jitdb/collect.mjs [--engines=v8,helder] [--programs=acorn,react] [--jobs=3]
    node apps/js/jitdb/report.mjs [--top=25] [--vs=v8] [--json]

`collect` builds the corpus, runs each program on each engine under callgrind
and writes `bin/jitdb/jit.db` (SQLite); `report` prints, per program, each
engine's steady state by kind and the functions ranked by how many more
instructions helder-js spends on them than V8, with why.

## V8 by tier

V8 is node 24.24.0's, pinned and installed in `bin/jitdb/node` (node 22's V8
is built without Maglev). Each tier we build has a target: V8 held to that
tier (`--max-opt`), function by function. `--engines=` takes any of them;
`report --vs=` measures against one.

| engine | node flags | V8's tiers | target of |
|---|---|---|---|
| `v8` | (none) | Ignition, Sparkplug, Maglev, TurboFan | the optimizing tier, at peak |
| `v8-maglev` | `--max-opt=2` | Ignition, Sparkplug, Maglev | the optimizing tier, first |
| `v8-sparkplug` | `--max-opt=1` | Ignition, Sparkplug | the baseline tier |

## The corpus

`corpus.mjs`: acorn parsing parse5's bundle, parse5 parsing and serializing a
saved page, React 19 rendering a table to a string, at pinned versions. Each is
one file bundled by bun and put through bun's transpiler (which gives the
same text back), so node and helder-js see the same source, position for
position. (bun itself transforms a file again as it runs it, not quite as
its transpiler API does: see JavaScriptCore below.) Its last line, `__jitdb(N)`, runs
the workload N times.

## How a run is measured

Each program runs twice, 5 and 15 times its workload; the difference over 10 is
the steady state, once what compiles has (every engine compiles in the
background, which valgrind slows). Only the main thread counts; compile
threads are recorded apart.

- Code a JIT wrote is mapped to functions by the engine's own record: node's
  `--perf-basic-prof` map (V8 names a function by its parameters' "(",
  line:col), helder-js's `--print-code=*` (its start, line:col), bun's
  `BUN_JSC_dumpDisassembly` (JavaScriptCore's `name#hash`, its CodeBlockHash,
  which `functions.mjs` computes for every function).
- Natives are sorted by name into the interpreter, builtins, the collector,
  the compilers and the rest (`nativeKind` in `engines.mjs`).
- A function's cost is its JIT code's own instructions plus the natives it
  calls (inline caches, string operations, helpers). A native's inclusive cost
  is counted at its share that is not JIT code it calls back into, as gprof
  shares a callee's cost (`nativeShares`).
- helder-js's interpreter is one loop for every function: its instructions are
  shared out by the bytecodes each function ran there, counted by a build with
  `-D helder_op_counts`. An estimate: it takes every bytecode to cost the same.
- Why: helder-js's `--trace-tier --trace-deopt` (rejects, bails) and node's
  `--trace-opt --trace-deopt --trace-turbo-inlining`, from native runs.

## Hand-written target code

`target/` holds the design's "proving it early" step: for a hot part of a
corpus program, the code `helder/js/eval/jit/DESIGN.md` would emit, written
by hand in C, run against V8 at each tier and helder-js on the same work and
input, in steady instructions per unit of work:

    node apps/js/jitdb/target/target.mjs [--kernels=acorn-words,react-cells] [--engines=...]

Two other engines, ant and Ladybird's LibJS, are built by `build-engines.mjs` and measured there too: see [ENGINES.md](ENGINES.md).

HXMC_BIN=hxmc/bin/hxmc/hxmc builds `hxmc-opt` with a compiler built from the
hxmc submodule instead of npm's.

Each kernel is written three times. `c-baseline` is a baseline tier: every property
access goes through its site's side-table inline cache, and every JS function
is a call. `c-opt` is an optimizing tier: feedback's shapes and slots are
constants, and calls may be inlined. Both use NaN-boxed values, a nursery with a
write barrier, and checked int32 arithmetic. cc -O2 stands in for the back end.
It still allocates registers within a function, which a baseline tier does
not, so `c-baseline` is a lower bound. `hxmc-opt` is `c-opt` line for line in
Haxe on raw memory (`AcornWords.hx`), compiled by hxmc. It is what hxmc's back
end (MirBuild, Opt, Regalloc, x64) makes of the same operations. The output
line must match acorn's on node.

First kernel, `acorn-words`: acorn's tokenizer on the identifiers and keywords
of parse5's bundle (21,048 tokens):

| engine | instructions a token | |
|---|---:|---|
| c-baseline | 2,686 | 0.12× v8-sparkplug |
| c-opt | 1,222 | 0.41× v8, 0.31× v8-maglev |
| hxmc-opt | 1,235 | 0.41× v8, 1.01× c-opt |
| v8-sparkplug | 23,048 | |
| v8-maglev | 3,840 | |
| v8 | 2,928 | |
| helder-js | 18,984 | 6.5× v8 |

About 840 of V8's instructions a token are dictionary lookups. acorn's
`options` object is in dictionary mode in V8 because getOptions adds
its ~20 properties by keyed stores, more than V8 keeps fast (on node 24, 12 such properties stay fast and 20 do not). Every
`this.options.x` (about 12 a token) then goes through the generic LoadIC.
`c-opt` keeps the object shaped. Without those lookups, V8 would be about
2,160 and `c-opt` 0.57× of it.

What hxmc lost against cc on `hxmc-opt`, from its machine code, and what
closed it (1,562 to 1,235):

- A deopt has to be an exit. Written as a call that returns, it rejoins the
  code after every check, and the optimizer forgets what the check proved
  and which loads are still valid. A first version was 2,468 instructions a
  token. Written as a throw, it is 1,562.
- Raw memory was any memory to Opt (`MOther`), so every store killed every
  load, the shape word's included. hxmc's `Mem.field*`, `Mem.elem*` and
  `Mem.const*` now say a field's class (by its literal offset), an
  element's and a constant's, as a JIT's own MIR says of its slots: 1,490.
- Shapes at fixed (bss) addresses with their offsets folded into the symbol,
  byte loads' ranges deciding compares, `spanUlt` and indexed loads, a
  repeated test dropped after a jump, 64-bit constants hoisted, and an index's
  extension folded into the address: 1,235.
- Still open: `finishToken` (139 instructions a token against cc's 97), from
  threading jumps across merges and shape checks repeated after the
  allocation's slow path; a field stored at the bottom of a loop and loaded at
  the top (`this.pos`); loop invariants spilled to the stack.

Second kernel, `react-cells`: React's server renderer on table cells (Cell
with React's createElement, then react-dom's own pushStartInstance,
pushStartGenericElement, pushAttribute, escapeTextForBrowser and
endChunkForTag, taken verbatim from its production build), 200 rows of 8:

| engine | instructions a cell | |
|---|---:|---|
| c-baseline | 4,176 | 0.33× v8-sparkplug |
| c-opt | 1,682 | 0.35× v8 |
| v8-sparkplug | 12,779 | |
| v8-maglev | 5,541 | |
| v8 | 4,866 | |
| helder-js | 43,453 | 8.9× v8 |

The bundle defines `process.env.NODE_ENV` as a site's does: with React's
development build V8 spends most of its time in defineProperty and stack
traces. pushStartInstance (6,040 bytecode words, a switch of ~50 tag names, its
147 locals sharing 20 slots) compiles because MirJit leaves out each branch's
side the interpreter never took (about 14 ms and 29 KB of code; TurboFan's is
11.5 ms and 5.4 KB). `react-cells.c` is its C model.

## Limits

- Inlining: V8 counts a function it inlined in its caller, so a function can
  show little or even a negative steady cost (its own code dropped between the
  runs). Compare the callers too.
- V8's interpreter is not shared out by function as helder-js's is (no
  bytecode counts), so a function V8 still interprets shows no cost of its
  own; it is in the program's `interp` kind.
- helder-js runs with one collector thread (`RT_GC_THREADS=1`): under valgrind
  parallel marking spins.
- Both engines compile on the main thread (V8 with
  `--no-concurrent-recompilation --no-concurrent-sparkplug`, helder-js with
  `HELDER_MIR_ASYNC=0`): under valgrind a background compile lands at a
  different point each run, and the numbers with it.
- JavaScriptCore (`--engines=jsc`, not in the default set): its code is mapped
  from `BUN_JSC_dumpDisassembly` (under valgrind its jitdump loses what the
  compile threads write), but two things keep its rows from meaning much yet.
  Under callgrind it hardly tiers up past Baseline (one DFG function in all
  three programs), so its steady state is not JavaScriptCore's. And bun's
  runtime transform is not its transpiler API's (it writes `false` as `!1`),
  so the text JavaScriptCore hashes is not the corpus's and the hashes of
  most functions do not match. Next: take the corpus from bun's runtime
  transform, and run JavaScriptCore long enough (or with lower tier-up
  thresholds, which changes what it does) to reach DFG and FTL.
- SpiderMonkey: its release shell is built without `JS_ION_PERF`, so it writes
  no map of its code; a build with `--enable-perf` is needed.
