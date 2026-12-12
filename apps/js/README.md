# helder-js

A script or module run on helder's JS engine (`helder/js`: the interpreter,
SlotsJit and MirJit), with ECMAScript's globals and the Minimum Common Web
API's (WinterCG) that helder has, and none of node's. It is the lab for the
engine's speed: what it prints compares with node's, and its diagnostics
follow V8's flags.

    node apps/js/build.mjs              # bin/helder-js (hxmc: HXMC_SRC, else the hxmc submodule, else npm's)
    bin/helder-js script.js             # .mjs, or a top-level import/export: a module
    node apps/js/test.mjs               # apps/js/test at every tier, against node
    node apps/js/compare.mjs [--ladder] # apps/js/bench, compile-cost and parse5
                                        # against node, tier by tier
    node apps/js/fuzz.mjs [--seed=N]    # seeded programs against node, differences shrunk

## Tiers

| helder-js | node | |
| --- | --- | --- |
| `--max-tier=0` (`--jitless`) | `--jitless` | the interpreter |
| `--max-tier=1` | `--max-opt=1` | SlotsJit / Sparkplug |
| `--max-tier=2` | `--max-opt=2`, full | MirJit / Maglev, TurboFan |

`--no-slots-jit`, `--no-mir-jit` and `--no-osr` turn one off; `--mir-sync`
compiles MirJit's code on the main thread instead of the worker.

## Diagnostics

JSON lines on stderr (or `--trace-out=FILE`), `"ev"` their kind:

- `--trace-tier`: `tier` each tier entered (`slots`, `osr`, `mir`) with the
  calls and loop iterations so far, the bytecode's size, ms by phase
  (MirJit: prepare, opt, isel, regalloc, emit, install), whether it compiled
  on the worker and how long it waited; `reject` why a tier took none.
- `--trace-deopt`: `deopt` each bailout out of MirJit's code (pc, op, `entry`
  or `guard`, its count); `drop` code thrown away (after 8 bails).
- `--print-code=NAME` (`*`: all): `code` the bytecode, the MIR before
  (`mir`) and after Opt (`mir-opt`), the machine code (`machine`, hex:
  `node apps/js/disasm.mjs trace.jsonl`).
  Its static cost, without timing a run: `node apps/js/cost.mjs trace.jsonl`
  gives each loop's cycles per turn (llvm-mca, Apple M1), instructions,
  spills, moves, int/float conversions and calls.
- `--print-ic=NAME`: `ic` the inline caches' feedback when the program ends.
- `--jit-stats`: `stats` a summary when the program ends.

For macOS `sample` or Instruments: `node apps/js/build.mjs --symbols`
(`bin/helder-js-sym`).
