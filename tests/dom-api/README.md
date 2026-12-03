# dom-api

WPT's testharness.js tests of the DOM's API (dom/, uievents/,
pointerevents/, html/semantics/forms/, html/interaction/focus/,
selection/, webmessaging/, and css/cssom/'s inline style: its
CSSStyleDeclaration and style attribute files) against helder.engine.dom, run as a script runs them: through
helder's TypeScript frontend as plain JavaScript, natively, with the DOM's
bindings (helder/js/dom: the window is the global object,
every helder.engine.dom object seen through its WebIDL interface). `bun run test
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

A batch the compiler refuses is not built file by file: a file whose
scripts node cannot parse is refused unbuilt, the files the errors are in
(by their lines, or the files naming an unknown binding) are set aside,
else the batch is halved. A build past its limit (240 s and 20 s a file)
is stopped and its server started again.

Out of scope, never run: manual tests, server substitutions (`.sub.`),
XHTML pages, frames and other windows, workers' globals.

**The gate** is manifest.json: the subtests that pass; one of them not
passing fails the run, until `BLESS=1` writes it from the results (with a
path filter: those files' alone). bin/dom-api/report.md has every failure.

<!-- counts -->
| suite | subtests pass | subtests | files run |
| --- | --- | --- | --- |
| cookies | 8 | 645 | 42 |
| css/cssom | 853 | 970 | 66 |
| dom | 112 | 142 | 9 |
| dom/abort | 33 | 35 | 4 |
| dom/collections | 29 | 53 | 11 |
| dom/events | 352 | 533 | 93 |
| dom/lists | 181 | 189 | 5 |
| dom/nodes | 8127 | 9366 | 310 |
| dom/observable | 0 | 235 | 25 |
| dom/ranges | 14733 | 17179 | 61 |
| dom/traversal | 70 | 76 | 15 |
| html/browsers/history/the-location-interface | 31 | 94 | 24 |
| html/interaction/focus | 28 | 179 | 51 |
| html/semantics/forms | 1280 | 4304 | 434 |
| html/webappapis/scripting/processing-model-2 | 22 | 82 | 25 |
| pointerevents | 224 | 521 | 127 |
| selection | 31024 | 33890 | 112 |
| uievents | 81 | 262 | 54 |
| url | 3680 | 7538 | 30 |
| user-timing | 134 | 166 | 27 |
| webmessaging | 20 | 91 | 42 |
| all | 61022 | 76550 | 1567 |
<!-- /counts -->
