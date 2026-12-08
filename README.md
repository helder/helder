**helder** is a toolkit for native apps, a browser, and a headless renderer built on its own web engine. It's written in Haxe and compiled ahead of time by [hxmc](https://github.com/hxmc-project/hxmc) to native code (macOS, iOS, Linux, Windows, Android) and to WebAssembly. TypeScript is a second frontend that compiles the same way: web-shaped APIs, real HTML and CSS, small binaries, and native speed.

[helder.io](https://helder.io) · [Conformance](https://helder.io/conformance/)

**What's there**

- **Engine:**

  - WHATWG HTML parser and DOM, Shadow DOM, Custom Elements, `contenteditable`, selection, and Mutation/Resize/Intersection observers;
  - CSS cascade, nesting, `@scope`, `@layer`, `@container`, flex, grid and subgrid, multi-column, anchor positioning, tables, floats, sticky/fixed, transitions, animations, scroll-driven animations, `clip-path`, masks, `filter: blur()`, `backdrop-filter`, and `mix-blend-mode`;
  - its own text stack (OpenType shaping, bidi, variable fonts, COLRv1 color/emoji, hyphenation);
  - Canvas 2D on CPU and GPU, WebGL 1.0, WebGPU (WGSL), SVG, `<video>`/`<audio>`, AVIF/PNG/JPEG/WebP, paint layers, a compositor, and accessibility;
  - paged media to PDF.

- **JavaScript & WebAssembly:**

  - a bytecode interpreter with ARM64 (baseline + Tier 2 optimizing) and x86_64 baseline JITs, ESM and import maps, `BigInt`, `Intl`, `Proxy`, `RegExp` VM, `Worker`, `Fetch`, `WebSocket`, `EventSource`, `IndexedDB`, `ServiceWorker`, and Web Crypto;
  - a WebAssembly 2.0 runtime (SIMD, relaxed SIMD, memory64, multi-memory, GC types, exceptions) with ARM64 and x86_64 baseline JITs;
  - compiled TypeScript runs on the same runtime.

- **Conformance** (measured on WPT and test262):

  - test262: 41,562 / 41,871 (99.3%);
  - WPT Web APIs & Wasm: 1,063,582 / 1,068,319 (99.6%);
  - WPT DOM, CSS, editing & SVG (`--dom`, 69 suites): 366,577 / 379,390 (96.6%);
  - CSS values: 25,623 / 25,986 (98.6%).

- **UI:** `helder/view`, a typed framework built on signals. CSS modules are typed and compiled at build time.
- **Apps & packages:**

  - `apps/browser`: multi-process desktop browser (~20.9 MB binary, per-tab processes, ephemeral-by-default per-site storage, downloads, find-in-page, command bar, DevTools);
  - `apps/headless` (`@helder.build/headless`): standalone CPU headless renderer for PNG, PDF, accessibility trees, deterministic animation frames, and CDP (~18.0 MB binary, zero runtime dependencies);
  - `helder/app`: closed-world native apps (~360–410 KB binaries).

- **Toolchain:** `helder new`, `dev` (hot reload), `build`, `run`, `inspect`, `test`, and `pack` (native app bundles and code signing).
- **Also:** GPU backends (Metal, D3D11, OpenGL/GLES, WebGPU, CPU), a 3D scene with glTF and physics, media, image codecs, and PDF.

**Principles**

- Web-shaped APIs, one to one with the web where possible, plus small helder APIs only where the web stops (windows, menus, tray, gestures).
- **Linked by use:** a program pays only for the features it touches. The build reports what it linked and why.
- **Two worlds:** compiled styles when everything is known at build time, a full cascade when the page is open.
- WPT and test262 measure conformance. No backward compatibility before 1.0.

**License**

[MIT](LICENSE).
