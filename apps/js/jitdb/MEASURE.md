# Where helder-js's steady state goes, and what hxmc.Value would change

These numbers are instructions executed (Ir), per unit of work, from callgrind on
the main thread, with `RT_GC_THREADS=1 HELDER_MIR_ASYNC=0`. A unit is a table cell
for `react-cells` and a token for `acorn-words`. They are not time. Hardware
counters are not available on this machine, so cache misses and branch misses are
not measured. Valgrind counts a `rep stos` once per byte, so `hxmc_zero`'s count
is the young bytes zeroed.

Each section says which of its figures are measured and which are estimated. An
estimate says what it rests on.

Sources:
- `target.mjs` gives the official numbers.
- `mix.mjs` gives everything else here. React runs 40→80 rounds; the 20→40
  window has a compile in it. Acorn runs 5→15 rounds. Both use the tree at the
  commit that adds this file.
- V8 per function comes from node 24.24.0 under callgrind, with
  `--perf-basic-prof` and sync compiles, mapped as `collect.mjs` maps it.
- The V8 reverse benchmark gives V8's flag sensitivity.
- Tier shares and compile cost per word are in `TIERS.md`.

## Totals (measured)

| | React (a cell) | acorn (a token) |
|---|---:|---:|
| helder-js, `target.mjs` (20→40, 5→15) | 22,835 | 19,133 |
| helder-js, steady with nothing compiling (40→80) | 20,256 | 19,133 |
| V8, `target.mjs` | 4,776 | 2,928 |
| ratio | 4.8× (4.2× clean) | 6.5× |

V8's own count moved 7% between two runs on the same day (4,437 / 2,727 against
4,776 / 2,928). Read every V8 ratio here to about ±7%.

React's 20→40 window holds one whole-function compile of `work`, which `work`
reaches at its 8th call. The difference between the two React rows is that
compile (about 2,600 a cell, measured by difference).

## Buckets (measured, self Ir a unit)

| bucket | React | acorn |
|---|---:|---:|
| MirJit's code | 7,571 (37%) | 13,685 (72%) |
| bridges (mir_call, chainFrame, jitFrameAt, runLeaf, the Run entry points) | 4,799 | 1,270 |
| strings (with regex) | 2,426 | 2,416 |
| allocation (constructors, hx_arr/box, TLAB refill, hxmc_zero) | 1,749 | 934 |
| built-ins | 1,551 | 347 |
| inline caches (Shape_slotOf, Sites) | 1,408 | 133 |
| the step helpers (`SlowOps`, then in `SlotsJit.hx`) | 528 | 145 |
| gc | 56 | 5 |
| interpreter | 16 | 101 |

## MirJit's code by what the instruction is (measured, Ir a unit)

| kind | React | acorn |
|---|---:|---:|
| compare | 1,181 | 2,318 |
| branch | 914 | 1,806 |
| reload (from a spill slot) | 813 | 1,085 |
| store:frame (a slot's value) | 706 | 1,167 |
| store:frame-tag (a slot's kind byte) | 433 | 387 |
| load:frame | 221 | 151 |
| load:frame-tag | 26 | 33 |
| load:const | 540 | 932 |
| load:callonly (a call's target, a site) | 527 | 1,092 |
| alu | 548 | 1,168 |
| move | 453 | 964 |
| spill | 358 | 393 |
| prologue | 179 | 528 |
| load:field | 124 | 357 |

Ir by tag:

| tag | React | acorn |
|---|---:|---:|
| `#step` (op given to Haxe) | 517 | 29 |
| `#wb` (reference store + barrier) | 293 | 576 |
| `#box` | 35 | 409 |
| `#unbox` | 18 | 309 |

Frame traffic is every store:frame, store:frame-tag, load:frame and
load:frame-tag. It comes to 1,386 Ir a cell for React and 1,738 Ir a token for
acorn.

## Calls (measured)

Compiled-to-compiled calls happen about 44.7 times a token in acorn (entry ran
44.69 times a token) and 13 times a cell in React. The caller's call ops cost
5,306 (call_method), 881 (call) and 740 (call_constructor) Ir a token. The
callee's entry, prologue and returns cost 314 + 290 + 252. Together that is
about 7,800 Ir a token, around 175 Ir a call: 57% of acorn's MirJit code.

In call_method alone:

| kind | Ir a token |
|---|---:|
| store:frame | 866 |
| store:frame-tag | 325 |
| reload | 534 |
| spill | 237 |
| compare | 691 |
| branch | 455 |

Turning off V8's inlining takes acorn from 2,727 to 5,334, about 58 Ir a call
for the same calls. TurboFan inlines readToken, readWord, fullCharCodeAtPos,
fullCharCodeAt, curPosition, Position, finishToken and others into nextToken.

## Ranked: where hxmc.Value would have the largest impact

Value here means what hxmc's `Value` type is: one 64-bit word per JS value,
its kind inside it. A number is stored without allocating, and the collector
skips it. Today MirJit keeps a slot as two arrays, `nums` (f64) and `refs`
(pointers), plus a kind byte (`tags`). It guesses each value's kind, number or
reference, at compile time, and bails when the guess is wrong.

1. **The call protocol and frame traffic.** Acorn: about 7,800 Ir a token in
   call ops, entry and return. Frame traffic is 1,738 Ir a token for acorn
   and 1,386 a cell for React.
   - *Measured:* the kind-byte stores (387 acorn, 433 React) and loads
     (33 / 26) exist only because of the split. With one word a slot they go,
     about 2% of each total.
   - *Estimated:* each argument's guard on its kind and its store to one of
     two arrays become one store of a word. If half of call_method's
     compare/branch (1,146) is kind dispatch, that is about 570 more a token.
   - *Not Value's to fix:* the larger part is the call itself: ~175 Ir a call
     against V8's ~58 uninlined, and 0 where TurboFan inlines. That is
     inlining's (task #9).
2. **Number boxing at reference boundaries (acorn).**
   - *Measured:* 16.47 inline boxes a token; `#box` 409 Ir (about 25 a box),
     `#unbox` 309 Ir. `#wb` is 576 Ir, its part storing those boxes into
     fields (Token, Position, finishToken). The boxes are 263 young bytes a
     token of 687 zeroed (16 B each), and with them the share of TLAB refills
     (0.021 a token × 32,645 Ir).
   - *Estimated:* with Value, a number stored in a field is a word: no box,
     no unbox, no barrier for it. About 409 + 309 + ~250 of wb + ~260 of
     zeroing and refill, roughly 1,200 Ir a token (6% of acorn).
   - React boxes little in MirJit's code: 0.72 inline boxes a cell, 35 Ir.
     Its boxes come from Haxe (hx_box_float 2.0 a cell at 53 Ir,
     hx_box_int 0.36 at 79): about 135 Ir a cell.
3. **Kind guesses: bails and recompiles.**
   - *Measured:* every speculation bail in both kernels is a number-or-reference
     guess (see "Bails" below): 15 in React's first 40 rounds, 19 in acorn's
     first 5. Recompiles are 17 of 30 compiles (React) and 19 of 39 (acorn).
     They take 64% and 57% of compile time; compile time is 763M Ir and 725M
     Ir. Not every recompile follows a bail: `work`'s recompiles at its call
     counts do not.
   - *Estimated:* about 485M Ir (React) and 413M Ir (acorn) of compiling is
     recompiles, by their share of compile milliseconds. In the steady state
     that is 0. In `target.mjs`'s React window it is the 2,600 a cell of
     `work`'s late compile, which runs at a count, not after a bail.
   - With Value most of these become locally recoverable: the value is kept
     as a word and the code goes on.
4. **Code size.** Bail stubs are 52% of pushStartInstance's 18,432 bytes and
   13–19% of the others (see "Code size").
   - *Measured:* the stubs flush values back into split slots, writing both a
     value and a kind byte per slot.
   - *Estimated:* with one word a slot, and no bail where a guess no longer
     needs one, the stubs shrink: below half of today, if the kind bytes and
     masks go. This is about cold code and i-cache; it costs no steady-state
     Ir here.
5. **Steps that write the slots out and read them back (React).**
   - *Measured:* `#step` is 517 Ir in MirJit's code. The steps' callees,
     inclusive a cell, are: special_object (arguments) 1,429, put_array_el
     1,280, define_field 1,128, for_in_start 927, get_loc_array_el 790,
     get_loc_field 744, add 714.
   - *Estimated:* Value makes the flush cheaper (no tag bytes, no boxing on
     the way to Haxe). The callees stay: they are the arguments object, for-in
     and generic property paths, which need code in MirJit, not a value
     representation.
6. **Arrays' dual storage.** Small: hx_apush_slow 414 Ir a cell (React),
   133 a token (acorn). *Measured.*

What Value does not touch, ranked by size:
- the call cost against inlining (item 1's remainder, ~5,000+ Ir a token in
  acorn);
- the keyword regex in acorn (`readWord`'s `keywords.test`: 3,325 Ir a token
  through mir_native, against V8's 119 in its regex code);
- React's createElement (arguments object, for-in, hasOwnProperty: 1,225 own
  + 4,479 natives, against V8's 276);
- string machinery.

## Bails by reason (measured counts; classification from MirJit's code)

The bail kinds `entry`, `after` and `guard` are MirJit's. `noteBail`, `flip`
and `flipAfter` in `MirJit.hx` learn from each one. All three are a guess
between number and reference that failed:
- `entry`: an argument, or a local at a loop's entry, came in as the other
  kind.
- `after`: an op's result was the other kind (a bail after the op, the op
  done).
- `guard`: a check inside an op found the other kind, or a length of a
  non-array (`ELEM_SLOW`).

In the steady window, neither kernel bails on a guess. The only bails left are
YOUNG_FULL ones (below).

React, first 40 rounds (15 bails):

| reason | count | where | today | with a generic path / Value |
|---|---:|---|---|---|
| entry | 8 | ReactElement, pushStartInstance, startChunkForTag, pushAttribute, pushStringAttribute, endChunkForTag, createElement ×2 | deopt (the body is compiled for the kind) | recoverable: take a word, check at use |
| after | 4 | escapeTextForBrowser put_loc, pushStartInstance push_num, work add, work return_ | deopt (the following code holds an unboxed f64) | locally recoverable: the op is done, its value a word |
| guard | 3 | createElement goto_ (a loop's local), pushStartGenericElement goto_, createElement get_loc_length | goto_: deopt (the loop is compiled for the kind); get_loc_length: locally recoverable (a generic length) | goto_: recoverable with a word local |

Acorn, first 5 rounds (19 bails):

| reason | count | where | today | with a generic path / Value |
|---|---:|---|---|---|
| entry | 12 | next ×2, isIdentifierStart ×4 (two at cmp_loc_num_jump), finishToken, updateContext, SourceLocation ×2, the context closure at 2192 if_false ×2 | deopt | recoverable |
| after | 5 | nextToken call_method, readWord put_loc ×2, readWord1 return_, work return_ | deopt | locally recoverable |
| guard | 2 | readWord1 call, nextToken cmp_jump | deopt today; cmp_jump is locally recoverable with a generic compare | recoverable |

Cost:
- *Measured:* a YOUNG_FULL bail of a direct callee (mir_dnl_bail) costs about
  39,000 Ir in React and 36,000–48,000 in acorn: the interpreter runs the rest
  of the function. React has 0.0092 of them a cell (362 Ir a cell); acorn has
  101 + 65 Ir a token. A TLAB refill alone is 32,600–34,200 Ir (mostly zeroing
  32 KB).
- *Estimated:* per speculation bail, a recompile is about 25M Ir in React
  (763M / 30 compiles) and 19M in acorn (725M / 39). The bail's interpreted
  remainder is small next to that.

A YOUNG_FULL bail is not a failed guess. It is an inline allocation that found
the young space full. A call to a refill, with compiled code continuing, would
replace a ~39k bail with a ~33k refill. The difference is small, because the
zeroing dominates; zeroing on refill is the larger cost.

## Strings (measured, self Ir a unit)

| kind | React | acorn |
|---|---:|---:|
| regex | 723 (escapeTextForBrowser's `/["'&<>]/`) | 1,310 (acorn's keyword regex) |
| join | 468 (Arrays_joinFlat) | 0 |
| charCodeAt / charAt | 0 | 809 (Strings_at: 31.5 calls a token, 26 Ir each) |
| copy (memcpy) | 254 | 15 |
| compare / hash | 239 | 48 |
| number → string | 197 (Str_ofInt, 1 a cell) | 26 |
| concat | 173 (StrRope, Str_concat) | 86 |
| substring / slice | 0 | 114 (Str_range, 1 a token) |
| other | 373 | 8 |

How strings are stored:
- Strings are immutable UTF-16 values, held either one byte a unit (`T_STRING1`,
  when every unit fits) or two (`T_STRING`).
- The hash is cached in the header.
- `+` builds ropes (`StrRope`), but only in slots and references; a rope is
  flattened when read as a string.
- The lexer interns identifiers. Strings made at run time are not interned, so
  comparing them reads their bytes once the hashes match.

In acorn, charCodeAt is a call to a Haxe helper (26 Ir) where V8 does an
inline load. Inlining it would take about 800 Ir a token down to about 200.
That is an estimate; the 200 assumes a guard and a load.

## Allocations by source (measured, a unit; Ir is inclusive per allocation)

| source | React count | acorn count | path | Ir per allocation |
|---|---:|---:|---|---:|
| number box, MirJit inline | 0.72 | 16.47 | inline bump (young TLS pointer) | ~25 in acorn (`#box` 409 / 16.47); 49 in React |
| number box, Haxe `hx_box_float` | 2.01 | 0.011 | Haxe helper | 53 |
| number box, Haxe `hx_box_int` | 0.36 | — | Haxe helper (small-int table −128..1023 first) | 79 |
| object literal (`object` op) | 4.0 | — | inline bump, 72 B | ~18 (the op's 70.7 Ir / 4) |
| define_field on a known site | — | — | inline shape transition | (in the op) |
| arguments object | 1.0 | 0 | step → mir_call → jitArgumentsAt → JsArguments_new | 598 |
| for-in iterator | 2.0 | 0 | step → ForIn_new | 226 |
| Haxe array (`hx_arr_new_n`) | 2.02 | 1.0 | Haxe helper | 101 (React), 158 (acorn) |
| string, number → string (`Str_ofInt`) | 1.0 | — | Haxe helper | 53 |
| string, slice (`Str_range`) | — | 1.0 | Haxe helper | 104 |
| closures (`fclosure`) | 0 | 0 | step | — |
| TLAB refill (32 KB zeroed) | 0.029 | 0.021 | Gc_tlabRefill → hxmc_zero | 34,189 / 32,645 |
| young bytes zeroed | 988 B | 687 B | | |

Inline allocation in MirJit's code is limited to number boxes, object literals
and a known shape transition. Everything else goes through a step or a Haxe
call. For comparison, V8 with `--no-inline-new` (allocation through the
runtime) goes to 1.82× (React) and 2.73× (acorn).

## Code size (measured, the last compile of each hot function)

The total is 30 compiles and 243,498 bytes for React, and 39 compiles and
200,199 bytes for acorn.

| function | bytes | bail stubs | steps | guards / branches | spills / reloads | frame slots | wb | other |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| pushStartInstance (React; 3 compiles) | 18,432 | 52% | — | 13% | 11% | 8% | — | 16% |
| pushStartGenericElement | 16,471 | 15% | 4% | 15% | 24% | 13% | 3% | 25% |
| work (React) | 15,104 | 13% | 8% | 15% | 16% | 16% | 4% | 26% |
| createElement 341:21 | 14,160 | 18% | 16% | 13% | 22% | 7% | 3% | 20% |
| pushStringAttribute | 6,161 | 7% | 6% | 19% | 11% | 8% | 23% | 25% |
| readWord1 (acorn) | 16,416 | 13% | 14% | 15% | 16% | 14% | 1% | 25% |
| nextToken | 8,959 | 15% | — | 22% | 13% | 12% | 3% | 32% |
| readWord | 6,164 | 11% | — | 22% | 15% | 15% | — | 35% |
| Token | 5,340 | 17% | 2% | 19% | 6% | 5% | 26% | 19% |
| finishToken | 4,129 | 15% | — | 19% | 9% | 11% | 15% | 26% |

TurboFan's pushStartInstance is 5.4 KB. "Frame slots" means stores and loads of
the slots and their kind bytes outside bail stubs. "Calls" (≤1%) and prologue
are left out.

## V8 per function (measured; V8 counts inlined callees in their caller)

Each cell gives own Ir + the natives and builtins the function calls.

React:

| V8 function (and what it inlines) | V8 | helder-js, same functions |
|---|---:|---:|
| work | 178 + 1,939 | 773 + 1,047 |
| pushStartGenericElement (+ escapeTextForBrowser, startChunkForTag, …) | 437 + 270 | 1,851 + 1,325, escapeTextForBrowser 538 + 1,953, startChunkForTag 169 + 181 |
| pushAttribute (+ pushStringAttribute) | 136 + 487 | 211, pushStringAttribute 536 + 263 |
| pushStartInstance | 193 + 114 | 1,213 + 884 |
| $createElement (+ ReactElement) | 242 + 34 | 1,225 + 4,479, ReactElement 336 + 1,376 |
| the escape regex | 209 | 723 (regex in strings) |

Acorn:

| V8 function (and what it inlines) | V8 | helder-js, same functions |
|---|---:|---:|
| nextToken (+ readToken, readWord, fullCharCodeAtPos, fullCharCodeAt, curPosition, Position, finishToken, …) | 440 + 649 | 1,103 + 459 + 550 + 1,956 + 1,043 + 572 + 328 + 593 own, + 3,523 regex |
| readWord1 (+ fullCharCodeAt…, isIdentifierChar) | 539 + 173 | 3,704 + 949, isIdentifierChar 275 |
| work (+ next, getToken, Token, SourceLocation) | 264 + 299 | 384 + 483 + 382 + 630 + 193 |
| skipSpace | 126 + 24 | 397 |
| updateContext | 62 + 68 | 297 + 260 |
| keyword regex | 119 | (in readWord's 3,523) |

## V8's sensitivity to its optimizations (measured: the V8 reverse benchmark)

| variant | React | vs v8 | acorn | vs v8 |
|---|---:|---:|---:|---:|
| v8 | 4,436.8 | 1.00x | 2,727.3 | 1.00x |
| no-inline | 5,109.8 | 1.15x | 5,333.9 | 1.96x |
| no-escape | 4,745.6 | 1.07x | 2,793.8 | 1.02x |
| no-inline-no-escape | 5,324.2 | 1.20x | 5,266.1 | 1.93x |
| no-load-elim | 4,711.4 | 1.06x | 2,946.4 | 1.08x |
| no-inline-new | 8,073.2 | 1.82x | 7,432.9 | 2.73x |

The flags (beyond target.mjs's sync compiles):
- no-inline: `--no-turbo-inlining --no-maglev-inlining`
- no-escape: `--no-turbo-escape --no-maglev-escape-analysis`
- no-load-elim: `--no-turbo-load-elimination`
- no-inline-new: `--no-inline-new`

The output was identical in every variant. V8's baseline was 4,775.8 / 2,928
in the official run earlier that day, 7% apart, so differences under ~8% are
noise.

## Wall time and memory (measured, but noisy: load average ~13 on 4 cores)

| | helder-js | node |
|---|---:|---:|
| React, CPU ms at 40 / 400 rounds | 392 / 1,767 | 91 / 363 |
| React, µs a cell (steady) | ~2.39 | ~0.47 |
| acorn, CPU ms at 15 / 60 rounds | 831 / 3,477 | 152 / 344 |
| acorn, µs a token (steady) | ~2.79 | ~0.20 |
| peak RSS | 56–66 MB | 62–74 MB |

## Tiers

Tier shares, and the retired SlotsJit and tier1, are in `TIERS.md`. In these
steady states the interpreter is 16 and 101 Ir a unit, and the step helpers
(`SlowOps`, then in `SlotsJit.hx`) are 528 and 145.

## Regular expressions (claude/regexp-perf, measured)

Steady instructions under callgrind; "main" is claude/js-engine-perf at
d9bb27890, the branch's base, built the same way.

| workload | main | after | node |
|---|---:|---:|---:|
| acorn-words, Ir a token | 19,127 | 17,497 (-8.5%) | 2,928 |
| V8 v7 RegExp (`apps/js/bench/v8v7.mjs --ir`), Ir an iteration | 2,588M | 506M (÷5.1) | 113M |
| acorn's keyword test in a loop, Ir a test | 3,403 | ~2,080 | |

What did it, in order of gain (one commit each):
- a run of characters every match must hold, searched before any attempt
  (RegExp benchmark -75%: its Date pattern made 5.3M attempts, none matching);
- literal alternatives bucketed by their first code unit (acorn -7%);
- scanning only where a pattern's first consuming part can start, past parts
  that can match nothing (-10%);
- the backtracking matcher's stack and log no longer cut and zeroed (-8%), its
  program read from a Vector, and register writes logged only where a choice
  or a lookaround can undo them (-3%);
- RegExp.prototype.test as a fixed-entry built-in, no ToLength of a number
  lastIndex that does not move.

What remains (RegExp benchmark, after): the benchmark's own code runs mostly
in the interpreter (execLoop self ~79M an iteration: a MirJit coverage
question, not the regex engine's); the literal searches themselves
(hxmc's Str_find, ~70M); the backtracking interpreter (~140M); match arrays
and captures (~50M). Getting to node's 113M would take compiling patterns to
machine code (a regex-to-MIR compiler) on top of the coverage fix.
