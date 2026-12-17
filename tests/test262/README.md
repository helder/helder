# test262

tc39's conformance suite through helder's frontend as plain JavaScript:
`bun run test test262 [part of a path...]` (natively; `node
tests/test262/run.mjs` the same). The suite is a pinned checkout made in
bin/test262/checkout (run.mjs's REVISION, a sparse clone: the harness and
the directories in scope), never vendored.

Each directory's tests run in batches of 120, one program each: the harness
once (assert.js, sta.js and what the batch's tests include), each test a
function of its own called with the global `this`, the built-ins reachable
from the global object put back as they were after each test
(propertyHelper's verifyProperty deletes what it checks), a line per test.
An async test (`flags: [async]`) runs alone in its turn, its `$DONE` within
5 s; a runtime negative test passes when it throws its error's type. node
runs each batch first: a test that fails there fails the wrapping, not
helder, and is set aside. A batch helder does not build is built test by
test; a crash or a hang ends the test that started last, and the rest of
the batch runs again.

Out of scope, never run: flags noStrict, raw and CanBlock (a program is a
module: strict); module code and parse or resolution negatives (not yet);
features helder or a single realm leave out (BigInt, Intl, Temporal,
SharedArrayBuffer and Atomics, ShadowRealm, WeakRef and
FinalizationRegistry, cross-realm, explicit resource management, resizable
ArrayBuffers, Proxy, `__proto__`, setPrototypeOf, dynamic import, tail
calls, IsHTMLDDA, and stage 3 proposals); `$262`'s host hooks; eval and
Function in compiled code (the interpreter's mode below runs them); harness
files that need them (fnGlobalObject.js is replaced by `globalThis`).

**The gate** is manifest.json: every test that runs passes unless it is
pending there (with its failure); a failure not listed, or a pending test
that passes, fails the run, until `BLESS=1` writes the manifest from the
results (with a path filter: those tests alone). bin/test262/report.md has
the counts and the failure clusters.

First slice: built-ins Array, String, Object, JSON, Map, Set, Promise, Math
and Number. Not yet: the other built-ins, language/, module code, negative
parse tests.

<!-- counts -->
| area | pass | judged | rate | set aside (wrapping) | out of scope |
| --- | --- | --- | --- | --- | --- |
| built-ins/Array | 2533 | 2596 | 97.6% | 15 | 472 |
| built-ins/JSON | 113 | 116 | 97.4% | 0 | 50 |
| built-ins/Map | 123 | 136 | 90.4% | 10 | 58 |
| built-ins/Math | 280 | 317 | 88.3% | 0 | 10 |
| built-ins/Number | 318 | 331 | 96.1% | 0 | 9 |
| built-ins/Object | 2903 | 3091 | 93.9% | 52 | 268 |
| built-ins/Promise | 550 | 580 | 94.8% | 11 | 141 |
| built-ins/Set | 328 | 349 | 94.0% | 0 | 34 |
| built-ins/String | 1047 | 1076 | 97.3% | 46 | 101 |
| all | 8195 | 8592 | 95.4% | | |
<!-- /counts -->

## Through the interpreter

`bun run test test262 --interp` (`node tests/test262/run.mjs --interp
[part of a path...]`) runs the built-ins, test/language and test/annexB
through helder.js.eval instead: one program (Interp.hx, built once) is
given a batch's sources and runs each test's harness and source as one
eval, a crash or a hang ending the test that started last. Batches run
side by side (JOBS=n, 4 at most by default). Each test is a classic script
(onlyStrict ones strict, the others and noStrict sloppy, raw ones without
the harness) or, flagged module, a module whose fixtures are read from the
checkout. The built-ins are writable, as a page has them, and every object
the global one reaches is put back after each test.

It runs what compiled code refuses when built (eval, Function, with,
writes to built-ins' members, dynamic import), what compiled code leaves
out (BigInt, Proxy, `__proto__`, setPrototypeOf, WeakRef, resizable
buffers), parse and resolution negatives, and $262's evalScript and
detachArrayBuffer. What a test runs takes the lazy path (function bodies
parsed when called), a negative test Parser.lazyFrom's default: a source
under 16 KB is parsed whole, so its early errors are found before it runs;
a larger one's inner functions throw theirs when called. Still out: Intl,
Temporal, SharedArrayBuffer and Atomics, other realms ($262.createRealm),
explicit resource management, tail calls, and proposals no browser ships.

The gate is manifest-interp.json: the failing tests by directory (BLESS=1
writes it); bin/test262/report-interp.md has the clusters,
bin/test262/results-interp.json every verdict. JIT=0 runs the interpreter
alone, JIT=1 the JIT without its tier 2.

<!-- interp-counts -->
| area | pass | judged | rate | set aside (wrapping) | out of scope |
| --- | --- | --- | --- | --- | --- |
| annexB/built-ins | 225 | 225 | 100.0% | 0 | 16 |
| annexB/language | 812 | 819 | 99.1% | 0 | 26 |
| built-ins/AggregateError | 24 | 24 | 100.0% | 0 | 1 |
| built-ins/Array | 3056 | 3058 | 99.9% | 0 | 25 |
| built-ins/ArrayBuffer | 182 | 182 | 100.0% | 0 | 39 |
| built-ins/ArrayIteratorPrototype | 27 | 27 | 100.0% | 0 | 0 |
| built-ins/AsyncFromSyncIteratorPrototype | 37 | 38 | 97.4% | 0 | 0 |
| built-ins/AsyncFunction | 17 | 17 | 100.0% | 0 | 1 |
| built-ins/AsyncGeneratorFunction | 21 | 21 | 100.0% | 0 | 2 |
| built-ins/AsyncGeneratorPrototype | 45 | 48 | 93.8% | 0 | 0 |
| built-ins/AsyncIteratorPrototype | 4 | 4 | 100.0% | 0 | 9 |
| built-ins/BigInt | 76 | 76 | 100.0% | 0 | 1 |
| built-ins/Boolean | 50 | 50 | 100.0% | 0 | 1 |
| built-ins/DataView | 503 | 509 | 98.8% | 0 | 51 |
| built-ins/Date | 597 | 599 | 99.7% | 0 | 11 |
| built-ins/Error | 88 | 88 | 100.0% | 0 | 5 |
| built-ins/FinalizationRegistry | 46 | 46 | 100.0% | 0 | 1 |
| built-ins/Function | 494 | 496 | 99.6% | 0 | 13 |
| built-ins/GeneratorFunction | 21 | 21 | 100.0% | 0 | 2 |
| built-ins/GeneratorPrototype | 61 | 61 | 100.0% | 0 | 0 |
| built-ins/Infinity | 6 | 6 | 100.0% | 0 | 0 |
| built-ins/Iterator | 408 | 408 | 100.0% | 0 | 276 |
| built-ins/JSON | 164 | 164 | 100.0% | 0 | 2 |
| built-ins/Map | 203 | 203 | 100.0% | 0 | 1 |
| built-ins/MapIteratorPrototype | 11 | 11 | 100.0% | 0 | 0 |
| built-ins/Math | 326 | 327 | 99.7% | 0 | 0 |
| built-ins/NaN | 6 | 6 | 100.0% | 0 | 0 |
| built-ins/NativeErrors | 88 | 88 | 100.0% | 0 | 6 |
| built-ins/Number | 339 | 339 | 100.0% | 0 | 1 |
| built-ins/Object | 3407 | 3409 | 99.9% | 0 | 2 |
| built-ins/Promise | 642 | 642 | 100.0% | 0 | 90 |
| built-ins/Proxy | 271 | 274 | 98.9% | 0 | 37 |
| built-ins/Reflect | 152 | 153 | 99.3% | 0 | 0 |
| built-ins/RegExp | 1821 | 1867 | 97.5% | 0 | 12 |
| built-ins/RegExpStringIteratorPrototype | 17 | 17 | 100.0% | 0 | 0 |
| built-ins/Set | 382 | 382 | 100.0% | 0 | 1 |
| built-ins/SetIteratorPrototype | 11 | 11 | 100.0% | 0 | 0 |
| built-ins/String | 1219 | 1220 | 99.9% | 0 | 3 |
| built-ins/StringIteratorPrototype | 7 | 7 | 100.0% | 0 | 0 |
| built-ins/Symbol | 77 | 77 | 100.0% | 0 | 21 |
| built-ins/ThrowTypeError | 13 | 13 | 100.0% | 0 | 1 |
| built-ins/TypedArray | 1437 | 1438 | 99.9% | 0 | 15 |
| built-ins/TypedArrayConstructors | 655 | 658 | 99.5% | 0 | 86 |
| built-ins/Uint8Array | 68 | 68 | 100.0% | 0 | 2 |
| built-ins/WeakMap | 140 | 140 | 100.0% | 0 | 1 |
| built-ins/WeakRef | 28 | 28 | 100.0% | 0 | 1 |
| built-ins/WeakSet | 84 | 84 | 100.0% | 0 | 1 |
| built-ins/decodeURI | 55 | 55 | 100.0% | 0 | 0 |
| built-ins/decodeURIComponent | 56 | 56 | 100.0% | 0 | 0 |
| built-ins/encodeURI | 31 | 31 | 100.0% | 0 | 0 |
| built-ins/encodeURIComponent | 31 | 31 | 100.0% | 0 | 0 |
| built-ins/eval | 10 | 10 | 100.0% | 0 | 0 |
| built-ins/global | 29 | 29 | 100.0% | 0 | 0 |
| built-ins/isFinite | 15 | 15 | 100.0% | 0 | 0 |
| built-ins/isNaN | 15 | 15 | 100.0% | 0 | 0 |
| built-ins/parseFloat | 54 | 54 | 100.0% | 0 | 0 |
| built-ins/parseInt | 55 | 55 | 100.0% | 0 | 0 |
| built-ins/undefined | 8 | 8 | 100.0% | 0 | 0 |
| language/arguments-object | 261 | 263 | 99.2% | 0 | 0 |
| language/asi | 102 | 102 | 100.0% | 0 | 0 |
| language/block-scope | 145 | 145 | 100.0% | 0 | 0 |
| language/comments | 52 | 52 | 100.0% | 0 | 0 |
| language/computed-property-names | 44 | 48 | 91.7% | 0 | 0 |
| language/destructuring | 18 | 19 | 94.7% | 0 | 0 |
| language/directive-prologue | 62 | 62 | 100.0% | 0 | 0 |
| language/eval-code | 338 | 346 | 97.7% | 0 | 1 |
| language/export | 3 | 3 | 100.0% | 0 | 0 |
| language/expressions | 10572 | 10725 | 98.6% | 0 | 431 |
| language/function-code | 217 | 217 | 100.0% | 0 | 0 |
| language/future-reserved-words | 55 | 55 | 100.0% | 0 | 0 |
| language/global-code | 42 | 42 | 100.0% | 0 | 0 |
| language/identifier-resolution | 13 | 14 | 92.9% | 0 | 0 |
| language/identifiers | 264 | 268 | 98.5% | 0 | 0 |
| language/import | 6 | 21 | 28.6% | 0 | 108 |
| language/keywords | 25 | 25 | 100.0% | 0 | 0 |
| language/line-terminators | 41 | 41 | 100.0% | 0 | 0 |
| language/literals | 534 | 536 | 99.6% | 0 | 0 |
| language/module-code | 585 | 595 | 98.3% | 0 | 4 |
| language/punctuators | 11 | 11 | 100.0% | 0 | 0 |
| language/reserved-words | 27 | 27 | 100.0% | 0 | 0 |
| language/rest-parameters | 11 | 11 | 100.0% | 0 | 0 |
| language/source-text | 1 | 1 | 100.0% | 0 | 0 |
| language/statementList | 80 | 80 | 100.0% | 0 | 0 |
| language/statements | 9151 | 9176 | 99.7% | 0 | 223 |
| language/types | 110 | 111 | 99.1% | 0 | 2 |
| language/white-space | 65 | 67 | 97.0% | 0 | 0 |
| all | 41562 | 41871 | 99.3% | | |
<!-- /interp-counts -->

## On the engine that runs

`node tests/test262/run.mjs --engine [part of a path...]` runs the same
tests as `--interp` on helder.js's engine alone (`Val`/`Rt`/`Vm` and its
JIT, `Engine.hx`): nothing of the old runtime is installed, so a
built-in the engine lacks is a failure (helder/js/RUNTIME.md). Each test
is a process of its own (no realm to restore, a crash ends that test
alone); module tests fail until the engine has a loader. The gate is
manifest-engine.json (BLESS=1 writes it); the bar is the interpreter's
rate above, the old runtime's.

<!-- engine-counts -->
| area | pass | judged | rate | set aside (wrapping) | out of scope |
| --- | --- | --- | --- | --- | --- |
| annexB/built-ins | 52 | 225 | 23.1% | 0 | 16 |
| annexB/language | 795 | 819 | 97.1% | 0 | 26 |
| built-ins/AggregateError | 24 | 24 | 100.0% | 0 | 1 |
| built-ins/Array | 2419 | 3058 | 79.1% | 0 | 25 |
| built-ins/ArrayBuffer | 55 | 182 | 30.2% | 0 | 39 |
| built-ins/ArrayIteratorPrototype | 20 | 27 | 74.1% | 0 | 0 |
| built-ins/AsyncFromSyncIteratorPrototype | 32 | 38 | 84.2% | 0 | 0 |
| built-ins/AsyncFunction | 11 | 17 | 64.7% | 0 | 1 |
| built-ins/AsyncGeneratorFunction | 9 | 21 | 42.9% | 0 | 2 |
| built-ins/AsyncGeneratorPrototype | 29 | 48 | 60.4% | 0 | 0 |
| built-ins/AsyncIteratorPrototype | 4 | 4 | 100.0% | 0 | 9 |
| built-ins/BigInt | 65 | 76 | 85.5% | 0 | 1 |
| built-ins/Boolean | 40 | 50 | 80.0% | 0 | 1 |
| built-ins/DataView | 260 | 509 | 51.1% | 0 | 51 |
| built-ins/Date | 399 | 599 | 66.6% | 0 | 11 |
| built-ins/Error | 43 | 88 | 48.9% | 0 | 5 |
| built-ins/FinalizationRegistry | 0 | 46 | 0.0% | 0 | 1 |
| built-ins/Function | 347 | 496 | 70.0% | 0 | 13 |
| built-ins/GeneratorFunction | 9 | 21 | 42.9% | 0 | 2 |
| built-ins/GeneratorPrototype | 50 | 61 | 82.0% | 0 | 0 |
| built-ins/Infinity | 6 | 6 | 100.0% | 0 | 0 |
| built-ins/Iterator | 7 | 408 | 1.7% | 0 | 276 |
| built-ins/JSON | 118 | 164 | 72.0% | 0 | 2 |
| built-ins/Map | 113 | 203 | 55.7% | 0 | 1 |
| built-ins/MapIteratorPrototype | 9 | 11 | 81.8% | 0 | 0 |
| built-ins/Math | 298 | 327 | 91.1% | 0 | 0 |
| built-ins/NaN | 6 | 6 | 100.0% | 0 | 0 |
| built-ins/NativeErrors | 82 | 88 | 93.2% | 0 | 6 |
| built-ins/Number | 239 | 339 | 70.5% | 0 | 1 |
| built-ins/Object | 2921 | 3409 | 85.7% | 0 | 2 |
| built-ins/Promise | 398 | 642 | 62.0% | 0 | 90 |
| built-ins/Proxy | 185 | 274 | 67.5% | 0 | 37 |
| built-ins/Reflect | 137 | 153 | 89.5% | 0 | 0 |
| built-ins/RegExp | 970 | 1867 | 52.0% | 0 | 12 |
| built-ins/RegExpStringIteratorPrototype | 0 | 17 | 0.0% | 0 | 0 |
| built-ins/Set | 140 | 382 | 36.6% | 0 | 1 |
| built-ins/SetIteratorPrototype | 9 | 11 | 81.8% | 0 | 0 |
| built-ins/String | 881 | 1220 | 72.2% | 0 | 3 |
| built-ins/StringIteratorPrototype | 6 | 7 | 85.7% | 0 | 0 |
| built-ins/Symbol | 60 | 77 | 77.9% | 0 | 21 |
| built-ins/ThrowTypeError | 0 | 13 | 0.0% | 0 | 1 |
| built-ins/TypedArray | 472 | 1438 | 32.8% | 0 | 15 |
| built-ins/TypedArrayConstructors | 357 | 658 | 54.3% | 0 | 86 |
| built-ins/Uint8Array | 6 | 68 | 8.8% | 0 | 2 |
| built-ins/WeakMap | 98 | 140 | 70.0% | 0 | 1 |
| built-ins/WeakRef | 0 | 28 | 0.0% | 0 | 1 |
| built-ins/WeakSet | 71 | 84 | 84.5% | 0 | 1 |
| built-ins/decodeURI | 1 | 55 | 1.8% | 0 | 0 |
| built-ins/decodeURIComponent | 1 | 56 | 1.8% | 0 | 0 |
| built-ins/encodeURI | 1 | 31 | 3.2% | 0 | 0 |
| built-ins/encodeURIComponent | 1 | 31 | 3.2% | 0 | 0 |
| built-ins/eval | 9 | 10 | 90.0% | 0 | 0 |
| built-ins/global | 26 | 29 | 89.7% | 0 | 0 |
| built-ins/isFinite | 15 | 15 | 100.0% | 0 | 0 |
| built-ins/isNaN | 15 | 15 | 100.0% | 0 | 0 |
| built-ins/parseFloat | 54 | 54 | 100.0% | 0 | 0 |
| built-ins/parseInt | 55 | 55 | 100.0% | 0 | 0 |
| built-ins/undefined | 8 | 8 | 100.0% | 0 | 0 |
| language/arguments-object | 104 | 263 | 39.5% | 0 | 0 |
| language/asi | 102 | 102 | 100.0% | 0 | 0 |
| language/block-scope | 145 | 145 | 100.0% | 0 | 0 |
| language/comments | 52 | 52 | 100.0% | 0 | 0 |
| language/computed-property-names | 41 | 48 | 85.4% | 0 | 0 |
| language/destructuring | 17 | 19 | 89.5% | 0 | 0 |
| language/directive-prologue | 51 | 62 | 82.3% | 0 | 0 |
| language/eval-code | 125 | 346 | 36.1% | 0 | 1 |
| language/export | 3 | 3 | 100.0% | 0 | 0 |
| language/expressions | 9930 | 10725 | 92.6% | 0 | 431 |
| language/function-code | 211 | 217 | 97.2% | 0 | 0 |
| language/future-reserved-words | 55 | 55 | 100.0% | 0 | 0 |
| language/global-code | 35 | 42 | 83.3% | 0 | 0 |
| language/identifier-resolution | 13 | 14 | 92.9% | 0 | 0 |
| language/identifiers | 264 | 268 | 98.5% | 0 | 0 |
| language/import | 6 | 21 | 28.6% | 0 | 108 |
| language/keywords | 25 | 25 | 100.0% | 0 | 0 |
| language/line-terminators | 41 | 41 | 100.0% | 0 | 0 |
| language/literals | 517 | 536 | 96.5% | 0 | 0 |
| language/module-code | 566 | 595 | 95.1% | 0 | 4 |
| language/punctuators | 11 | 11 | 100.0% | 0 | 0 |
| language/reserved-words | 27 | 27 | 100.0% | 0 | 0 |
| language/rest-parameters | 10 | 11 | 90.9% | 0 | 0 |
| language/source-text | 1 | 1 | 100.0% | 0 | 0 |
| language/statementList | 80 | 80 | 100.0% | 0 | 0 |
| language/statements | 8576 | 9176 | 93.5% | 0 | 223 |
| language/types | 104 | 111 | 93.7% | 0 | 2 |
| language/white-space | 65 | 67 | 97.0% | 0 | 0 |
| all | 33615 | 41871 | 80.3% | | |
<!-- /engine-counts -->
