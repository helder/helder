# dom-api

WPT's testharness.js tests of the DOM's API (dom/, uievents/,
pointerevents/, html/semantics/forms/, html/interaction/focus/,
selection/, webmessaging/, css/cssom/'s inline style (its
CSSStyleDeclaration and style attribute files), url/, the Location
interface, user-timing/, cookies/, error reporting, custom-elements/,
domxpath/ and html's global attributes) against helder.engine.dom, run as a script runs them: through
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
else the batch is halved; a sloppy
script's assignment to a name it never declares (a global of its own)
has the name declared in its file's body instead. A build past its limit (240 s and 20 s a file)
is stopped and its server started again. Each file runs as a page of
its own: before it, the listeners an earlier file left on the window,
the document, its root and body are removed, every interface's
constructor and prototype and the global object put back as they were,
the timeline's marks and the selection cleared (custom element
definitions stay: a registry has no undefine).

Out of scope, never run: manual tests, server substitutions (`.sub.`),
XHTML pages, frames and other windows, workers' globals.

**The gate** is manifest.json: the subtests that pass; one of them not
passing fails the run, until `BLESS=1` writes it from the results (with a
path filter: those files' alone). bin/dom-api/report.md has every failure.

<!-- counts -->
| suite | subtests pass | subtests | files run |
| --- | --- | --- | --- |
| cookies | 8 | 645 | 42 |
| css/cssom | 932 | 1051 | 68 |
| custom-elements | 2238 | 3742 | 156 |
| dom | 130 | 142 | 9 |
| dom/abort | 33 | 35 | 4 |
| dom/collections | 34 | 53 | 11 |
| dom/events | 360 | 569 | 102 |
| dom/lists | 181 | 189 | 5 |
| dom/nodes | 8148 | 9379 | 318 |
| dom/observable | 0 | 235 | 25 |
| dom/ranges | 16419 | 17179 | 61 |
| dom/traversal | 70 | 76 | 15 |
| domxpath | 117 | 134 | 31 |
| html/browsers/history/the-location-interface | 30 | 94 | 24 |
| html/dom/elements/global-attributes | 125 | 246 | 44 |
| html/interaction/focus | 32 | 203 | 56 |
| html/semantics/forms | 1341 | 4449 | 452 |
| html/webappapis/scripting/processing-model-2 | 22 | 86 | 27 |
| pointerevents | 224 | 539 | 128 |
| selection | 32097 | 33881 | 113 |
| uievents | 81 | 349 | 54 |
| url | 3680 | 7538 | 30 |
| user-timing | 145 | 178 | 30 |
| webmessaging | 27 | 139 | 84 |
| all | 66474 | 81131 | 1889 |
<!-- /counts -->
