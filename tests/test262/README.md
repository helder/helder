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
| built-ins/Array | 2492 | 2596 | 96.0% | 15 | 472 |
| built-ins/JSON | 105 | 116 | 90.5% | 0 | 50 |
| built-ins/Map | 119 | 136 | 87.5% | 10 | 58 |
| built-ins/Math | 279 | 317 | 88.0% | 0 | 10 |
| built-ins/Number | 310 | 331 | 93.7% | 0 | 9 |
| built-ins/Object | 2838 | 3091 | 91.8% | 52 | 268 |
| built-ins/Promise | 550 | 580 | 94.8% | 11 | 141 |
| built-ins/Set | 326 | 349 | 93.4% | 0 | 34 |
| built-ins/String | 1001 | 1076 | 93.0% | 46 | 101 |
| all | 8020 | 8592 | 93.3% | | |
<!-- /counts -->

## Through the interpreter

`bun run test test262 --interp` (`node tests/test262/run.mjs --interp
[part of a path...]`) runs the same built-ins and test/language through
helder.js.eval instead: one program (Interp.hx, built once) is given a
batch's sources and runs each test's harness and source as one eval, a
crash or a hang ending the test that started last. Each test is a classic
script (onlyStrict ones strict, the others and noStrict sloppy, raw ones
without the harness) or, flagged module, a module whose fixtures are read
from the checkout; its global names are removed after it. It runs what
compiled code refuses when built (eval, Function, with, writes to
built-ins' members, dynamic import) and parse and resolution negatives.
Still out: what the runtime leaves out as above. The gate is manifest-interp.json: the failing tests by directory
(BLESS=1 writes it); bin/test262/report-interp.md has the clusters.

<!-- interp-counts -->
| area | pass | judged | rate | set aside (wrapping) | out of scope |
| --- | --- | --- | --- | --- | --- |
| built-ins/Array | 2721 | 2855 | 95.3% | 0 | 228 |
| built-ins/JSON | 107 | 118 | 90.7% | 0 | 48 |
| built-ins/Map | 132 | 154 | 85.7% | 0 | 50 |
| built-ins/Math | 279 | 317 | 88.0% | 0 | 10 |
| built-ins/Number | 315 | 337 | 93.5% | 0 | 3 |
| built-ins/Object | 3003 | 3295 | 91.1% | 0 | 116 |
| built-ins/Promise | 579 | 637 | 90.9% | 0 | 95 |
| built-ins/Set | 335 | 359 | 93.3% | 0 | 24 |
| built-ins/String | 1076 | 1209 | 89.0% | 0 | 14 |
| language/arguments-object | 261 | 263 | 99.2% | 0 | 0 |
| language/asi | 102 | 102 | 100.0% | 0 | 0 |
| language/block-scope | 145 | 145 | 100.0% | 0 | 0 |
| language/comments | 43 | 52 | 82.7% | 0 | 0 |
| language/computed-property-names | 41 | 45 | 91.1% | 0 | 3 |
| language/destructuring | 17 | 17 | 100.0% | 0 | 2 |
| language/directive-prologue | 62 | 62 | 100.0% | 0 | 0 |
| language/eval-code | 337 | 345 | 97.7% | 0 | 2 |
| language/export | 3 | 3 | 100.0% | 0 | 0 |
| language/expressions | 10147 | 10504 | 96.6% | 0 | 652 |
| language/function-code | 217 | 217 | 100.0% | 0 | 0 |
| language/future-reserved-words | 55 | 55 | 100.0% | 0 | 0 |
| language/global-code | 29 | 29 | 100.0% | 0 | 13 |
| language/identifier-resolution | 13 | 14 | 92.9% | 0 | 0 |
| language/identifiers | 264 | 268 | 98.5% | 0 | 0 |
| language/import | 6 | 21 | 28.6% | 0 | 108 |
| language/keywords | 25 | 25 | 100.0% | 0 | 0 |
| language/line-terminators | 41 | 41 | 100.0% | 0 | 0 |
| language/literals | 351 | 394 | 89.1% | 0 | 142 |
| language/module-code | 577 | 590 | 97.8% | 0 | 9 |
| language/punctuators | 11 | 11 | 100.0% | 0 | 0 |
| language/reserved-words | 27 | 27 | 100.0% | 0 | 0 |
| language/rest-parameters | 11 | 11 | 100.0% | 0 | 0 |
| language/source-text | 1 | 1 | 100.0% | 0 | 0 |
| language/statementList | 80 | 80 | 100.0% | 0 | 0 |
| language/statements | 9012 | 9143 | 98.6% | 0 | 256 |
| language/types | 109 | 109 | 100.0% | 0 | 4 |
| language/white-space | 65 | 67 | 97.0% | 0 | 0 |
| all | 30599 | 31922 | 95.9% | | |
<!-- /interp-counts -->
