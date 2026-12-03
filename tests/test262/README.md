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
| built-ins/Promise | 322 | 582 | 55.3% | 80 | 70 |
| built-ins/Set | 326 | 349 | 93.4% | 0 | 34 |
| built-ins/String | 1001 | 1076 | 93.0% | 46 | 101 |
| all | 7792 | 8594 | 90.7% | | |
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
| built-ins/Array | 2684 | 2821 | 95.1% | 0 | 262 |
| built-ins/JSON | 106 | 118 | 89.8% | 0 | 48 |
| built-ins/Map | 128 | 153 | 83.7% | 0 | 51 |
| built-ins/Math | 279 | 317 | 88.0% | 0 | 10 |
| built-ins/Number | 315 | 337 | 93.5% | 0 | 3 |
| built-ins/Object | 2982 | 3284 | 90.8% | 0 | 127 |
| built-ins/Promise | 338 | 715 | 47.3% | 0 | 17 |
| built-ins/Set | 328 | 358 | 91.6% | 0 | 25 |
| built-ins/String | 1067 | 1206 | 88.5% | 0 | 17 |
| language/arguments-object | 205 | 206 | 99.5% | 0 | 57 |
| language/asi | 102 | 102 | 100.0% | 0 | 0 |
| language/block-scope | 145 | 145 | 100.0% | 0 | 0 |
| language/comments | 25 | 29 | 86.2% | 0 | 23 |
| language/computed-property-names | 41 | 45 | 91.1% | 0 | 3 |
| language/destructuring | 17 | 17 | 100.0% | 0 | 2 |
| language/directive-prologue | 0 | 0 | -% | 0 | 62 |
| language/eval-code | 92 | 121 | 76.0% | 0 | 226 |
| language/export | 0 | 0 | -% | 0 | 3 |
| language/expressions | 9154 | 9366 | 97.7% | 0 | 1790 |
| language/function-code | 97 | 108 | 89.8% | 0 | 109 |
| language/future-reserved-words | 48 | 48 | 100.0% | 0 | 7 |
| language/global-code | 22 | 25 | 88.0% | 0 | 17 |
| language/identifier-resolution | 6 | 9 | 66.7% | 0 | 5 |
| language/identifiers | 264 | 268 | 98.5% | 0 | 0 |
| language/import | 0 | 0 | -% | 0 | 129 |
| language/keywords | 25 | 25 | 100.0% | 0 | 0 |
| language/line-terminators | 33 | 41 | 80.5% | 0 | 0 |
| language/literals | 339 | 380 | 89.2% | 0 | 156 |
| language/module-code | 1 | 1 | 100.0% | 0 | 598 |
| language/punctuators | 11 | 11 | 100.0% | 0 | 0 |
| language/reserved-words | 26 | 26 | 100.0% | 0 | 1 |
| language/rest-parameters | 11 | 11 | 100.0% | 0 | 0 |
| language/source-text | 1 | 1 | 100.0% | 0 | 0 |
| language/statementList | 80 | 80 | 100.0% | 0 | 0 |
| language/statements | 8504 | 8679 | 98.0% | 0 | 720 |
| language/types | 99 | 100 | 99.0% | 0 | 13 |
| language/white-space | 65 | 67 | 97.0% | 0 | 0 |
| all | 27640 | 29220 | 94.6% | | |
<!-- /interp-counts -->
