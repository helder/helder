# hxmc.Value in Helder: the field-slot experiment

This is the representative integration experiment that was asked for before any
wider migration to hxmc.Value. It covers object field slots only: a JsObject's
inline slots `s0..s3` and its overflow `slots`. Frames are not converted. The
design note for frames is at the end.

**Status:** correct and measured, but partial.
- MirJit's numeric `put_field` stores a number word: no box, no barrier.
- Every MirJit slot read handles both a number word and a reference.
- Three other paths still store boxes: the add-field paths (`storable`), the
  inlined callee's put and `define_field`.
- The interpreter and runtime read a number word back through `toDynamic`,
  which allocates a box.

## How to build it

Word fields need hxmc's `claude/hxmc-value` compiler, and Helder's own JIT
library code needs `claude/jit-codegen`. The experiment uses a local merge of
the two in the submodule (`value-jit`). That merge is not committed: the
gitlink stays at e47bc79.

```
# in hxmc/: git fetch origin claude/hxmc-value && git merge it into claude/jit-codegen; make hxmc
(ulimit -s unlimited; HXMC_TOOL=hxmc/bin/hxmc/hxmc node apps/js/build.mjs --force --out=bin/v1-js --define=helder_word_fields)
```

`HXMC_TOOL` builds with a checkout-built compiler and that checkout's std and
runtime. Without `-D helder_word_fields`, the build is the same program as
before. In that case `Word` is `Dynamic` and `WordSlots` is `Array<Dynamic>`.

### Where the layout lives

The layout is option A: an Int has the 0xFFFF prefix, null is 0, a Float is
its bits + 2^49, and a reference is below 2^49. It is known in two places,
so switching to option B touches only those:

- `helder/js/Word.hx`: an abstract over `hxmc.Value` with `@:from` and `@:to`
  Dynamic.
- MirJit's word helpers (`slotWord`, `slotsData`, `slotsLen`, `wordRef`,
  `wordNum`, `numWord`), next to `unboxNum`.

`JitRt.checkWordLayout` checks the derived offsets on a real object at
start-up. If they are wrong, the JIT is turned off.

## Results

Binaries:
- `val2-js`: the same source and the same compiler, without the define.
- `v1-js`: with `helder_word_fields`.

Both kernels' outputs are identical
(`1600:39690:118`, `21048:1912882202`).

| | val2-js | v1-js | change |
|---|---:|---:|---:|
| react-cells steady Ir/cell | 22,853.3 | 23,054.7 | **+201 (+0.9%)** |
| acorn-words steady Ir/token | 19,107.8 | 18,906.3 | **−202 (−1.1%)** |
| react-cells start-up Ir (20 rounds) | 1,685.2M | 1,711.8M | +1.6% |
| acorn-words start-up Ir (5 rounds) | 2,996.1M | 3,041.3M | +1.5% |
| react-cells.40 nursery allocated | 155 MB | 123 MB | −21% |
| acorn-words.15 nursery allocated | 283 MB | 219 MB | −23% |
| minor GCs (react / acorn) | 7 / 11 | 6 / 9 | |
| GC time, s (react / acorn) | 0.09 / 0.13 | 0.10 / 0.11 | noise level |
| RSS peak (react / acorn) | 56 / 54 MB | 57 / 54 MB | ≈ |
| binary | 5,222,616 | 5,247,288 | +24,672 B |

How these were measured:
- Steady Ir comes from callgrind with the same method as `target.mjs`:
  (long − short) / rounds / units, using `RT_GC_THREADS=1` and
  `HELDER_MIR_ASYNC=0`.
- Start-up is the short run's total Ir.
- GC figures come from `RT_STATS=1`, one run each.

**V8 v7 suite**, steady instructions per iteration from `node apps/js/bench/v8v7.mjs --ir`:

| benchmark | val2-js | v1-js | change |
|---|---:|---:|---:|
| Richards | 20,042,837 | 20,247,540 | +1.0% |
| DeltaBlue | 91,996,023 | 94,776,498 | +3.0% |
| Crypto | 2,467,837,505 | 2,499,897,439 | +1.3% |
| RayTrace | 418,076,678 | 430,681,198 | +3.0% |
| EarleyBoyer | 1,376,866,833 | 1,395,313,570 | +1.3% |
| RegExp | 2,571,631,709 | 2,583,868,029 | +0.5% |
| Splay | 27,521,974 | 28,605,934 | +3.9% |
| NavierStokes | 439,720,578 | 439,570,649 | −0.0% |
| geomean | 308,252,939 | 313,651,414 | **+1.7%** |

The partial conversion is a net loss across the suite. The losers are the
field-heavy, class-style benchmarks: DeltaBlue, RayTrace and Splay. Their
fields are written by constructors (the add-field path, which still boxes)
and read by helpers (which box again). So the half-converted state costs on
both sides. It must not become the default as it stands.

The baseline is the same against `claude/hxmc-value` as against the
submodule. The value branch changes nothing for a program that does not use
Value:

| (steady Ir/unit) | npm nightly 206487e | tool built from e47bc79 | value-jit tool |
|---|---:|---:|---:|
| react-cells | 22,925.0 | 22,876.1 | 22,876.1 |
| acorn-words | 19,131.3 | 19,099.2 | 19,099.2 |

These three were built from the tree before the SlotsJit removal. `val2-js`
above is the current tree.

### Measured vs estimated

MEASURE.md estimated that word fields would save about **1,200 Ir a token** in
acorn: the box (409), the unbox (309), ~250 of write barrier and ~260 of
zeroing and refill.

The measurement is **−202 Ir a token**, about 17% of that. Nursery allocation
fell by about a fifth, so the boxing that was removed is real. The rest of
the estimate is still on the table, for these reasons:

1. **Only MirJit's numeric `put_field` was converted.**
   - Acorn's Token and Position fields are mostly written when the object is
     built, through the add-field and construct paths (`storable`).
   - They are also written through inlined callees' puts (finishToken).
   - All of these still box. They are the next conversion.
2. **Number words read outside MirJit are boxed again.**
   - `JsObject.getSlot` returns `Dynamic`, so a number word read by the
     interpreter or a runtime helper allocates a box on every read.
   - This is the start-up cost (+1.5%).
   - It is also very likely React's +0.9%: React reads fields through helpers
     (215k slow-helper calls in 15 rounds) more than through compiled code.
3. **The read side keeps three ways.**
   - A slot can hold a number word, or a reference to a box written by the
     unconverted paths.
   - So `wordNum` tests the word, and then still tests the box's type (Int
     or Float).
   - Once all writers store words, the box branch goes cold.

### Machine code

This is A.prototype.two, `this.a = this.a + 1`, from `--print-code`. It shows
the inline tag test, the decode, and the encode with NaN canonicalisation.
The store has no box and no barrier.

```
  3a: movabs $0x2000000000000,%rsi       ; 2^49
  44: movabs $0xfffe000000000000,%r9     ; −2^49
  4e: mov    0x10(%rcx),%r10             ; s0
  52: cmp    %rsi,%r10
  55: jae    0x8a                        ; a number word
  57: test %r10,%r10 / je bail; movzwl -0x8(%r10) ...  ; a box (still written by other paths)
  8a: movabs $0xffff000000000000,%r11
  94: cmp %r11,%r10 / jae int
  99: add %r9,%r10 / movq %r10,%xmm0     ; Float word -> double
  ac: addsd 0x10c(%rip),%xmm0            ; + 1
  b4: ucomisd / setne / setp / or        ; NaN?
  c8: movabs $0x7ff8000000000000,%rax
  d5: movq %xmm0,%r11 / cmovne %rax,%r11
  e1: add %rsi,%r11                      ; + 2^49
  e4: mov %r11,0x10(%rcx)                ; store, no barrier
```

The encode takes 9 instructions. Most of them are the NaN check, so it is
worth an `ordered` fast path when the operation cannot make a NaN, as with
an add of two non-NaN values.

## Correctness

- `apps/js/test.mjs` on `v1-js`, with `HELDER_MIR_ASYNC=0` and `=1`, at every
  tier: all pass.
  - One bug was found and fixed. The number word store first used
    `MFieldAt + 1`. The old path stored through `setRef`, and the barrier
    call there ended load forwarding. A plain store let later loads of the
    same slot see stale values: enums, fieldkind, inlinewrites and
    sloppycalls failed. The store now uses `Opt.MOther`.
- `apps/js/bench/*.mjs` against node, ignoring `__TIME__` lines: all 14 are
  identical.
- `--jitless` and `--no-mir-jit`: both kernels are correct.
- `RT_VERIFY=1`: 11 of 88 test scripts segfault. The same 11 fail on the
  baseline `val2-js` (addprop, hofs, joinkind, joins, rejects, retkind,
  setters, streq, throws, truthiness, typeofcmp), so this is not caused by
  word fields. It needs its own look, with the value-jit compiler.
- `bun run test` runs Haxe's interpreter on the default build, where `Word`
  is `Dynamic`. It does not exercise this experiment.

## hxmc issues found (reported here, not fixed)

1. `Struct.fieldOffset` on a field of type `hxmc.Value` causes an internal
   error: "a type parameter's tagged word is an operand of LSub
   (EFieldAddr(local a)) without conversion" (`hxmc.ir.TagCheck`).
   - The workaround is the offset of `shape` + 8, checked at start-up.
2. A static function that takes a `Vector<hxmc.Value>` gets a `__sclos`
   wrapper. The wrapper fails the "NativeArray<hxmc.Value> cannot be
   converted" check, and the error has no source position.
   - The workaround is to make it `inline`. A local patch that adds the
     function's name to that error made it findable.
3. There is no way to get a `Vector<Value>`'s raw address (`Mem.wordBits(v)`
   is refused). The layout check reads it back through the object instead.

## What landing needs

1. hxmc merges `claude/hxmc-value` (and `claude/jit-codegen`, which Helder
   already pins).
2. The submodule is bumped to that merge.
3. An npm nightly is published with Value, so `build.mjs` works without
   `HXMC_TOOL`.
4. `helder_word_fields` becomes the default once the read side no longer
   boxes (see below). `Word.hx`'s non-Value branch can then go.

Until then the experiment builds only with `HXMC_TOOL`, and the default build
is unchanged.

## Recommendation

A wider migration is **justified as an experiment that continues, not yet as a default**: only acorn gains (−1.1%), while React (+0.9%) and the V8 v7 suite (+1.7% geomean) lose. Continue in this order.

The field experiment shows the mechanism works:
- it is correct across the suites;
- the inline tag test is cheap;
- nursery allocation fell by more than 20%.

It does not yet show the win, because half the writers and all the
non-JIT readers still box. Converting frames before fixing that would repeat
the same pattern at a larger scale.

What to convert next, in order:

1. **All field writers store words.** That means `storable` on the add-field
   and construct paths, the inlined callee's put, and `define_field` and
   `Shapes`' writers in Haxe (`setSlot` taking a `Word` from a Float without
   a box).
   - This is where acorn's remaining ~1,000 Ir a token of estimated boxing
     is.
2. **Readers that don't box.**
   - The interpreter's `get_field` takes the word and writes it straight to
     the frame: number words go to `Slots.nums` with tag NUM, references to
     `refs`.
   - Runtime helpers get a `getSlotNum` / `getWord` API, so that
     `toDynamic` is called only where a Dynamic is truly needed.
   - This removes the start-up cost and React's regression.
3. **Then frames** (the note below). By then the read and write helpers for
   words exist and are tested, and frames reuse them.

## Frames: why they were not done first

Frames are entangled with MirJit's calling convention and its bail stubs:

- Slots are split three ways. `Slots.refs` is on the shadow stack;
  `Slots.nums` and `Slots.tags` (bytes) are malloc'd arrays.
- Run.hx has about 776 uses of them, SlowOps.hx 102, and MirJit about 107
  `pNums`/`pTags` sites.
- MirJit's direct calls keep a child's refs in the off-heap bail buffer
  (`CTX_BAIL_REFS`, or `pRefs` in slotRefs mode) and its nums at
  `pNums + off`.
- Room checks are baked from `Slots.nums.ptr(0) + LIMIT*8`.
- The context carries separate pointers for each array.

A workable path:
1. Make `nums` and `tags` views over the refs words.
2. In MirJit, rewrite loads and stores on pointers derived from nums or tags:
   - F64 is encoded and decoded.
   - A tag store of REF means "zero the word if it holds a number".
   - A tag store of NUM is a no-op.
   - A tag load means `w >= 2^49`.
   - Tag offsets are scaled ×8.
3. Unify the bail buffer and nums for direct calls.

Frames need no compiler support beyond what exists: the GC already skips
number words in shadow-stack slots.

MEASURE.md's frame estimate (about 420–460 Ir per unit measured, plus ~570
per acorn token estimated) is still unmeasured.
