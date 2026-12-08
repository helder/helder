**helder** is a toolkit for native apps built on its own web engine. It's written in Haxe and compiled ahead of time by hxmc to native code (macOS, iOS, Linux, Windows, Android) and to wasm. TypeScript is a second frontend that compiles the same way. It aims to be an Electron alternative: web-shaped APIs and real HTML and CSS, with no browser shipped, small binaries and native speed.

**What's there**

- **Engine:**

  - a WHATWG DOM, with an HTML parser within 2× of lexbor;
  - full CSS: cascade, selectors, flex, grid, tables, floats, bidi text;
  - its own text stack (OpenType, variable fonts, hyphenation);
  - Canvas 2D on CPU and GPU, paint layers, a compositor, accessibility;
  - paged media to PDF, scoring 98.5–100% per document against WeasyPrint.

  Measured on WPT: CSS values 19,924 of 20,206, reftests about 8,200 of 9,046, DOM API 61k of 77k subtests.
- **UI:** `helder/view`, a typed framework built on signals, is the app framework. CSS modules are typed and compiled at build time.
- **JS:**

  - compiled TS runs on helder/js's runtime, passing 90.7% of test262's built-ins;
  - an interpreter for `eval`, `<script>` and modules passes 94.8% of test262, in 361 KB;
  - DOM bindings are generated from the Haxe classes.
- **Toolchain:** `helder new`, `dev` (hot reload), `build`, `run`, `inspect`, `test` and `pack`. Devtools are moving to the Chrome DevTools Protocol, so Chrome and agents (Puppeteer, Playwright, MCP) can connect.
- **Also:** GPU backends, a 3D scene with glTF and physics, media, images and PDF.
- **Size and speed:** the counter app is 4.9 MB, against 5.6 MB for GPUI. Memory use is lower than Chromium's on almost every page measured, often half. Load time is still 3.7× slower on large documents.

**Principles**

- Web-shaped APIs, one to one with the web where possible, plus small helder APIs only where the web stops (windows, menus, tray, gestures).
- **Linked by use:** a program pays only for the features it touches. The build reports what it linked and why.
- **Two worlds:** compiled styles when everything is known at build time, a full cascade when the page is open.
- WPT and test262 measure conformance. No backward compatibility before 1.0.

**Next**

1. **MVP on helder.view:** the remaining paint layers, controls, the top layer, the first web APIs (fetch, crypto.subtle and Worker are in progress), and devtools over CDP.
2. **Performance:** collector pauses, load time, memory, and hxmc's value model (unboxed numbers, inline type tests: hxmc PRs #250 and #251).
3. **Platforms:** finishing Windows, Linux, mobile and the web, then custom elements and shadow DOM.
4. **Later:** running React and other npm code by compiling untyped JS ahead of time with guarded type guesses, Bun AOT-style.
