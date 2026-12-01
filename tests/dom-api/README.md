# dom-api

WPT's testharness.js tests of the DOM's API (dom/, uievents/,
pointerevents/) against helder.dom, run as a script runs them: through
helder's TypeScript frontend as plain JavaScript, natively, with the DOM's
bindings (src/js/helder/typescript/js/dom: the window is the global object,
every helder.dom object seen through its WebIDL interface). `bun run test
dom-api [part of a path...]` (`node tests/dom-api/run.mjs` the same). The
tests are bin/wpt's checkout (tests/css/import-wpt.mjs --checkout), never
vendored.

A program is a batch of test files: harness.js (testharness.js's API,
testdriver's as a stub that rejects) once, each file's scripts in a
function of their own, its page parsed into the window's document
(DOMParser, adopted) before they run, then DOMContentLoaded and load, then
until its tests are done or a second has passed; a line per subtest. A
batch helder does not build is built file by file (what it refuses is
listed in bin/dom-api/report.md); a crash or a hang ends the file that
started last, and the batch's rest runs again.

Out of scope, never run: manual tests, server substitutions (`.sub.`),
XHTML pages, frames and other windows, workers' globals.

**The gate** is manifest.json: the subtests that pass; one of them not
passing fails the run, until `BLESS=1` writes it from the results (with a
path filter: those files' alone). bin/dom-api/report.md has every failure.

<!-- counts -->
| suite | subtests pass | subtests | files run |
| --- | --- | --- | --- |
| dom | 112 | 142 | 9 |
| dom/abort | 33 | 35 | 4 |
| dom/collections | 24 | 53 | 11 |
| dom/events | 303 | 526 | 88 |
| dom/lists | 181 | 189 | 5 |
| dom/nodes | 7405 | 8640 | 309 |
| dom/observable | 0 | 235 | 25 |
| dom/ranges | 11929 | 17129 | 50 |
| dom/traversal | 68 | 74 | 15 |
| pointerevents | 210 | 350 | 75 |
| uievents | 78 | 148 | 41 |
| all | 20343 | 27521 | 632 |
<!-- /counts -->
