# Engine library: spikes and measurements

Evidence for [docs/engine-library.md](../../docs/engine-library.md). Nothing
here is part of the engine or of hxmc; each piece builds on its own with
hxmc's tool (`make -C hxmc hxmc`).

| | |
| --- | --- |
| `richards/Richards.hx` | V8-v7's richards ported line by line to typed Haxe: the same algorithm for hxmc's native tier (`HXMC_RUN=mir --run Richards`), its AOT backend, and jit3's Tier 2 (`richards.js`) |
| `onedef/` | one operation (shape check, slot load, add with overflow) written once against a `Stage`, instantiated by `@:generic` + `inline` as an interpreter and as an x64 emitter over `hxmc.x64.Asm` |
| `measure.sh` | builds the fixed-iteration V8-v7 drivers and prints every table of the design: `measure.sh baseline|jit|hxmc|onedef|all` (results in `bin/engine-library`) |

Notes on method:

- Callgrind instruction counts (Ir) are the stable metric; wall times are
  single runs on a 4-vCPU container.
- hxmc's native tier maps code at fixed addresses that valgrind occupies,
  so the backend is measured on an AOT build through the same
  `Driver.compileFunc`. The tool re-executes itself, hence
  `--trace-children`; `--fair-sched` avoids a spin under valgrind's
  thread serialization.
- jit3's Tier-2 cost is `SsaX64.compileAt` inclusive. Its callees are
  `SsaBuilder.build` (inline, SRA, opt), `SsaRegAlloc.run` and
  `SsaX64.emit`.

Results of Dec 16 2026 (jit3 `a35db04`, hxmc `771afbe`):

```
onedef:
  interp: o.f + 2 = 42 ok=true
  interp: wrong shape -> slow path: ok=false
  interp: overflow -> slow path: ok=false
  x64: 44 8B 07 41 83 F8 07 75 0D 44 8B 4F 08 41 01 F1 70 04 44 89 C8 C3 0F 0B
       mov (%rdi),%r8d; cmp $7,%r8d; jne deopt; mov 8(%rdi),%r9d; add %esi,%r9d; jo deopt; mov %r9d,%eax; ret; deopt: ud2

richards x2000: hxmc AOT (typed Haxe) ~125 ms, helder-js 200-215 ms, node 22 185 ms
hxmc native tier, all 39 reached functions: 10239 bytes of code in 5-8 ms
```

The tables are in the design document.
