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

## Limits

- Inlining: V8 counts a function it inlined in its caller, so a function can
  show little or even a negative steady cost (its own code dropped between the
  runs). Compare the callers too.
- V8's interpreter is not shared out by function as helder-js's is (no
  bytecode counts), so a function V8 still interprets shows no cost of its
  own; it is in the program's `interp` kind.
- helder-js runs with one collector thread (`RT_GC_THREADS=1`): under valgrind
  parallel marking spins.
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
