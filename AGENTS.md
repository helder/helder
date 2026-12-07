# Helder — Agent Guide & Living Roadmap

> **Living Document Rule (Mandatory for all agents):**
> Whenever you complete a roadmap item, change an architectural invariant, add a test/benchmark gate, or shift priorities, **update this file in the same commit**. Move finished items out of active phases, record new baseline metrics with commit SHAs/dates, and delete obsolete notes so this file never goes stale.

---

## 1. Architecture & Non-Negotiable Invariants

Helder is **one layered core engine** with thin shells and standalone packages built on top:

- **Layer 1 — Core Engine (`helder/core`, `helder/engine`, `helder/js`, `helder/gfx`, `helder/pdf`, opt-in `helder/web/host`)**: pure capabilities, closed-world tree-shakable, zero browser-chrome assumptions. `helder/web/host/` shares JS/module boot, subresource loading/prefetch, font resolution, and accessibility tree serialization between `apps/browser` and `apps/headless` without being linked into closed-world `helder/app` builds.
- **Layer 2 — Thin Shells & Standalone Packages**:
  - `apps/browser` — interactive multi-process browser shell.
  - `apps/headless` (`@helder.build/headless`) — standalone precompiled headless renderer + CDP package built on the core engine without bloating `helder/app`.

### Invariants & Guard Checks
- In `helder/js`, annotate locals and ternaries that hold JS values: `var v:Dynamic = get(o, k)`. Haxe leaves `var v = <Dynamic>` open and a later use as `Float`/`Int`/`Bool` types it so, making an earlier `Std.isOfType(v, Float)` always true (it broke Tier 2 property reads and `Number.isInteger`); `c ? dynamic : false` is a `Bool` the same way.
- Keep `helder/app` lean and closed-world tree-shaking intact (never pull the open-world HTML/CSS cascade or JS eval into closed-world apps).
- Before pushing engine/JS/CSS/UI/browser changes, verify:
  - `node tests/libraries.mjs`
  - `node helder/tools/tsc/api/declarations.mjs --check`
  - `node tests/typescript/run.mjs --css-modules`
  - `node tests/browser/run.mjs` (offline browser chrome + content-process interaction/pacing/RSS quality gate)
  - Relevant `node helder/tools/cli/run.mjs test <path>` unit tests (see `CONTRIBUTING.md`).

---

## 2. Current Baseline (`dom`, 2026-12-07)

- **CSS & Layout** (`helder/engine/css/support.json`): 439/833 properties (`376` supported, `63` compat), 97/165 functions, 38/55 at-rules, 65/160 selectors; WPT `CssValuesCheck` `25,463/25,826` (`98.6%`, including `css-conditional-5` `147/147`, `css-masking-1` `512/512`, `css-animations-1` `290/295`), `CssInterpolationCheck` `3,987/4,949` (`+428` clip/mask cases). Full Block, Inline/Bidi, Flex, Grid + `subgrid`, Multi-Column (`column-count`/`column-width`/`columns`/`column-rule`/`column-span`/`break-inside`), CSS Anchor Positioning (`anchor-name`/`position-anchor`/`anchor()`/`anchor-size()`), Table (cached per-table `PagedTable` pagination — 8× faster), Float, Sticky/Fixed, Positioned, and Paged/PDF layout; `@layer` presentational-hint precedence (`HINT_LAYER = -1`); leak-free scoped `<style>` cache (`CssCascade`); real `@container` queries (`container`, `container-type`, `container-name`) + `cqw`/`cqh`/`cqi`/`cqb`/`cqmin`/`cqmax` container units; CSS `@keyframes` + `animation-*` integrated with the compositor fast path; `clip-path`, GPU `Blend.DestinationIn` `mask-image`/`-webkit-mask-*`, `backdrop-filter`, and `mix-blend-mode` + `isolation: isolate`; native `<video>` & `<audio>` playback (HEVC/4K AV1 via VideoToolbox/Media Foundation OS decoders + `<video poster>` fallback); native AVIF decoding (ImageIO/WIC/`libavif`), full variable fonts (`avar`/`gvar` IUP/`HVAR`/`MVAR`), & COLRv1 color/emoji paint graph + `GlyphAtlas.getColor`; work-stealing parallel CSS selector matching + parallel off-main-thread text shaping (`TextShaper.shapeBatch`) & batched GPU glyph atlas uploads; per-document `LayoutArena` (`Box`/`CssBoxStyle`/`CssStyle`) + flat 6-buffer SoA `Fragments`; closed-world AOT dense integer CSS slot IDs (`CompiledStyles`); persistent `LayeredCustomMap` custom-property inheritance (`CascadeStyles` `-96.5%` heap on `github.com`); SIMD/SWAR HTML/CSS/JS lexing & UTF-8 decoding; speculative streaming HTML + CSS prefetch (`Remote.stream` + `StreamPreload`); direct-to-GPU zero-copy premultiplied RGBA image decode; retained GPU opacity-group textures; phase-locked 60/120Hz frame pacing (`HELDER_HZ`).
- **JavaScript** (`helder/js/`): Test262 `--interp` `41,562/41,871` (`99.3%`, 2026-12-07: built-ins, language, annexB; was `37,230` before this pass), lazy pre-parse (sources from `16 KB` on; smaller ones are parsed whole, early errors included), ESM + dynamic `import()` + Import Maps, arbitrary-precision `BigInt` with its operators, backtracking-VM `RegExp` (own stack; named-group duplicates, modifiers, `v` sets), `WeakRef`/`FinalizationRegistry` (held strongly), `BigInt64Array`/`BigUint64Array` + `DataView` 64-bit BigInt accessors, ECMA-402 `Intl`, Annex B `escape()`/`unescape()`, ES6 `class` `IsCallable` compliance, `Proxy`/`Reflect`, `TypedArrays`, RegExp Unicode properties, full `Named.only` built-ins preserved under `-D helder.eval`, 3-tier Shape transition trees + 4 inline `JsObject` slots, exact-sized `Vector<Int>` bytecode metadata, `"HLBC"` binary JS bytecode & shape disk cache (`BytecodeCache`, `1.9×` faster warm bundle compile), **ARM64 (Baseline + Tier 2 Optimizing) & x86_64 Baseline JIT** (`Arm64.hx`/`Jit.hx` + `X64.hx`/`JitX64.hx`, Tier 1A/1B + regalloc + OSR + ARM64 Tier 2 polymorphic IC specialization `5.5×` & hot callee inlining, strict W^X via `MAP_JIT`/`VirtualAlloc`+`VirtualProtect`/`mmap`+`mprotect`; 11× ARM64 & 26–38× x86_64 hot-loop speedups).
- **DOM & Web APIs** (`helder/js/dom/`): Selection (~98.8% WPT), CSSOM-View (~87.5% WPT), `requestAnimationFrame` monotonic `performance.now()` time-origin parity, Shadow DOM & Slots, Forms, Events (including `AnimationEvent`), dynamic `<script>` execution (`classic`/`module`/`importmap`/`data:` + `onload`/`onerror` + `innerHTML` suppression), `document.scripts`/`images`/`links`/`embeds`/`plugins`/`anchors`/`referrer`/`visibilityState`/`hidden`/`lastModified`, Fetch/XHR/Streams, OS HTTP/2+HTTP/3 streaming (`Client.stream()` on Apple `NSURLSession`, Windows `WinHTTP`, Linux `dlopen("libcurl.so.4")` + `Remote.stream()`), RFC 6455 `WebSocket`, `EventSource` (SSE), nested `<iframe>` browsing contexts, Canvas 2D, **WebGPU** (`navigator.gpu`, `canvas.getContext("webgpu")`, WGSL→MSL/GLSL/HLSL translator, render + compute pipelines on Metal/D3D11/Soft), **`HTMLMediaElement` / `<video>` / `<audio>`**, **`IndexedDB`** (`libsqlite3`/`winsqlite3.dll`-backed WAL B-tree + `IdbKey` + `IdbCodec` + `MemoryIdbBackend`, tree-shaken under `idb`), **`ServiceWorker` & Cache API** (`caches`/`Cache`, `navigator.serviceWorker`, `FetchEvent` interception, `ServiceWorkerHost`, tree-shaken under `serviceworker`), Custom Elements, Mutation/Resize/IntersectionObserver, Web Crypto, Workers, Storage (unified per-site ephemeral-by-default `SiteStore` in `apps/browser` covering cookies, `localStorage`, and `IndexedDB` with live URL-bar Save/Forget toggle), `document.write`, CDP DevTools; zero-boxing fast paths for `el.style`, `el.classList`, `node.textContent`, and `getBoundingClientRect()`.
- **Browser Quality Gate** (`node tests/browser/run.mjs`):
  - **macOS arm64**: PASS in `70.0s` — redesigned OS-native shell (unified Desk surface, connected liquid-fillet active tabs, `26px` floating parked/inactive tabs, borderless address bar with inline nav & Site Data popover, Bookmarks Desk, Settings, `⌘K` Command Bar, Light & Dark) + chrome smoke + stress gate (`rAF=61fps`, `wheelP95=9ms`, `hoverP95=5ms`, `RSS=93MB`) + 5-site offline golden regression suite (`332MB` settled, `+0MB` revisit delta).
  - **Windows x86_64** (`PC-004`, D3D11 + x86_64 JIT): PASS in `63.5s` — chrome smoke + stress gate (`rAF=60fps`, `RSS=102MB`) + 5-site offline golden regression suite (peak `349MB`, settled `308MB`, `+0MB` revisit delta); native `apps/browser` (`browser.exe`, `20.1 MB`) with D3D11 WebGPU render+compute, D3D11 `Blend.DestinationIn` masking, Media Foundation + DXVA + WASAPI, WinHTTP HTTP/2 streaming, `winsqlite3.dll` IndexedDB, Windows Job Object sandboxing, Win32 mouse-capture/DPI/live-resize/Snap-Layouts/cursor polish, and 129/129 `helder/js/` tests (x86_64 JIT `38×` hot-loop & `26×` OSR); closed-world `helder/app` binaries stay `363–410 KB`.
- **Real-World Live Sites** (`1240×736 @ 2×`, all **0 JS errors**):
  - `codeurs.be`: pixel-for-pixel match with Chrome (header, carousel, 21/21 SVG logos, footer; aligned `rAF`/`performance.now()` counters, per-corner rounded clip intersection, JS-promoted compositor `transform` scroll tracking).
  - `twitch.tv`, `youtube.com`, `x.com`: all hydrate with **0 JS errors** (`twitch.tv` `227` els / `1,089` chars; `youtube.com` `226` els / `312` chars; `x.com` `272` els / `746` chars).
  - `en.wikipedia.org/wiki/Web_browser` (`4,065` els): `659ms` load, **`75.0 fps`** scroll (`14.9 / 20.0 ms` p50/p95), `178.8 → 184.3 MB` RSS.
  - `github.com` (`2,117` els): **100% full-page visual parity including live HEVC + 4K AV1 `<video>` playback**, **`60 / 115 fps`** idle, **`66.1 / 113 fps`** scroll (`p50 9.7ms`, `p95 19–23ms`), `538 MB` load RSS / `775 MB` post-scroll RSS (down from `3,208 MB` & `13.4 fps`).
  - `stripe.com` (`2,632` els): **`50–52 fps`** @ 60Hz / **`94–95 fps`** (`p95 15 ms`) @ 120Hz scroll (up from `5.6 fps` / `537ms` p95).
  - `linear.app` (`4,785` els): **`33.2 fps`** scroll (`p50 13.2ms` frame, `p95 82.9ms` latency, `1,214 MB` RSS — **9.8× faster** & **-1.84 GB less RAM** via GPU `Blend.DestinationIn` masking, up from `1.2–3.4 fps` / `3,049 MB`).
- **Standalone Headless Package (`apps/headless`, `@helder.build/headless`, `18.1 MB` darwin-arm64 native binary vs Chrome `1,500 MB` & Takumi `7.8 MB` static-only, 15/15 SDK+native tests pass, Puppeteer & Playwright verified):**
  - Static OG card (`1200×630` PNG, gradient + flex): `4.9 ms` p50 @ 1× (`66.5 KB` PNG, `34.1 MB` worker heap vs Takumi `2.19 ms`, `50.6 KB`, `79.4 MB` Node+Takumi RSS); `15.8 ms` p50 @ 2× (`51.9 ms` cold, `241.4 MB` peak RSS vs Chrome `146.4 ms`, `636.9 ms` cold, `929.4 MB` RSS — **9.3× faster warm, 12.3× faster cold, 3.85× less RAM**).
  - Paged PDF: 1-page invoice **`3.6 ms`** (`17.3 KB`) vs Chrome `71.7 ms` (`142.1 KB`, **19.9× faster, 8.2× smaller**); 20-page table report **`92.4 ms`** (`177.7 KB`) vs Chrome `237.3 ms` (`1,788.8 KB`, **2.57× faster, 10.1× smaller**); peak PDF RSS **`145.1 MB`** vs Chrome **`1,163.9 MB`** (**8.02× less RAM**).
  - JS-hydrated SPA + a11y tree + 4-worker density: `59.8 ms` vs Chrome `225.7 ms` (**3.77× faster**); 4× concurrent RSS **`256.3 MB`** vs Chrome **`3,566.0 MB`** (**13.9× less RAM**).
  - Deterministic 60fps animation export (60 frames @ `640×360`): **`67.8 ms`** (`1.13 ms/frame`, `885 fps`, SHA-256 byte-for-byte deterministic, `51.5 MB` RSS) vs Chrome `2,945.5 ms` (`972.6 MB` RSS — **43.4× faster, 18.9× less RAM**).
- **Benchmark Suite vs Chrome** (`node tests/bench/browser.mjs --vs-chrome`, darwin-arm64, Chrome 158):
  - Heavy load (2,354 els): warm median `36.1ms` vs Chrome `29.4ms` (`1.23×`), cold `156.4ms` vs `50.0ms` (3.13×), RSS after 3 navs `137.6MB` vs Chrome `933.0MB` (**6.78× less**).
  - Compositor & interaction (2,283 els): animation `59.9 fps` vs Chrome `60.0 fps` (`113 fps` @ `HELDER_HZ=120`), scroll `5.5 / 15.0 / 19.0 ms` (p50/p95/max) vs `20.2 / 33.4 / 33.4 ms` (**3.67× / 2.23× faster**), hover `12.4 / 21.8 ms` vs `14.6 / 34.0 ms` (**1.18× / 1.56× faster**), jank frames (>32ms) **`0` vs Chrome `7`**, RSS `127.0MB` vs `1059.3MB` (**8.34× less**).
  - Hot DOM bridges: `getBoundingClientRect` `6.10M ops/s` vs Chrome `4.59M` (**1.33× faster**), `textContent` `5.61M` vs `9.74M` (1.74×), `el.style.transform` `3.47M` vs `8.95M` (2.58×), `classList` `2.06M` vs `5.78M` (2.81×).
  - Cross-site multi-nav RSS (Fixture D, 3 sites with images & scroll containers): peak/settled **`114.4 / 114.4 MB`** (`0 MB` growth) vs Chrome `911.5 MB` (**7.97× less**).

---

## 3. Sequenced Roadmap

### Phase 1 — "Fastest Engine" Core Wins *(Done)*
Do these first so the architecture stays simple and sets the speed ceiling before adding heavier platform features.

- [x] **Compositor-only `transform`, `opacity`, & `scroll`** — *(landed `416557f3c` + `5fe5b6c6d` + `fa59d0dc3`: retained compositor display-list layers with 0 restyle/layout/PaintOrder/re-record on `opacity`/`transform` transition ticks, tight layer-sized GPU opacity groups cutting GPU frame time `11ms → 2ms`, and phase-locked 60/120Hz deadline pacing in `ContentProcess.hx` hitting `59.9 fps` @ 60Hz / `113 fps` @ `HELDER_HZ=120` and `5.4ms` scroll p50).*
- [x] **Retained GPU scene graph & GPU `destination-in` masking** — *(landed `1878e799e` + `7c58d3096` + `0ba56de9e`: retained GPU opacity-group textures, empty-group skip, in-place single-quad groups, `Blend.DestinationIn` across Metal/GL/D3D11/Soft/WebGPU, single-pass GPU `pushMask`/`popMask` with cached coverage textures — lifting `github.com` to `60/115 fps` idle & `66.1/113 fps` scroll, `stripe.com` to `94–95 fps` @ 120Hz, and `linear.app` from `3.4 → 33.2 fps` with `-1.84 GB` RSS).*
- [x] **Parallelize the three serial bottlenecks**:
  - [x] **Parallel CSS selector matching** — *(landed `d22b747fb`: work-stealing `Pool` parallel selector matching + per-thread `Tls` `CssReads` + 64-bit single-cache-line ancestor Bloom fast-reject mask; single-threaded WASM fallback & Shadow DOM safe).*
  - [x] **Off-main-thread text shaping, glyph atlas uploads & direct-to-GPU premultiplied RGBA image decoding** — *(landed `1878e799e` + `8394e2870`: direct-to-GPU zero-copy premultiplied RGBA decode `Image.decodeBitmap` + work-stealing `TextShaper.shapeBatch()`, `InlineShaper.preShapeBatch()`, parallel `GlyphAtlas.prepareBatch()` + thread-safe staging queue and coalesced batched GPU uploads, bit-identical to serial with clean WASM/single-thread fallback).*
  - [x] **Speculative streaming HTML + CSS** — *(landed `d63084331`: `Remote.stream` with streaming gzip/deflate/brotli + UTF-8 decode and chunk-boundary-safe `StreamPreload.hx` scanner wired into `apps/browser` and `apps/headless`, `1.68×` faster on chunked-HTTP load with zero duplicate fetches).*
- [x] **Data-oriented / arena-allocated DOM & layout + memory ceiling** — *(landed `f6c410e3d` + `e5e52d95a`: per-document bounded `LayoutArena` pooling `Box`/`CssBoxStyle`/`CssStyle` with zero-leak `reset()`/`trim()`, 6-buffer contiguous flat SoA `Fragments` with inline flags, `DocumentView.navigated()`/`releaseLayout()`, cutting golden media/forms RSS `-12 MB` with `+0 MB` revisit delta).*
- [x] **Fast-path JS engine for real-page workloads**:
  - [x] **Zero-boxing DOM bridges** — *(landed `f51e8c678`: cached `el.style`/`el.classList` wrappers, parsed inline-style cache + hot property accessors, zero-alloc `classList.contains`/in-place mutate, single-text-child `textContent`, zero-intermediate-array `getBoundingClientRect`).*
  - [x] **Hidden-class (Shape) transition trees + inline object slots** — *(landed `a5061df27`: `JsObject` 4 inline slots `s0..s3` with overflow array, 3-tier `Shape.with()` transition tree, `Site` inline/overflow IC fast paths in interpreter & JIT).*
  - [x] **OSR (On-Stack Replacement)** — *(landed `c869acb29` + `eeebb1dc1`: Tier 1A + Tier 1B ARM64 & x86_64 OSR at hot loop back-edges with clean deopt, GC safety, and exception/`CatchMark` preservation; 11× ARM64 & 26× x86_64 speedup on single-call 2M loop).*
  - [x] **SIMD / SWAR lexing & UTF-8 decoding** — *(landed `4486dd520`: `U8x16`/`U16x8` SIMD + SWAR + 128-byte LUT fast paths across UTF-8/single-byte `TextDecoder`, HTML `Scan`/`Tokenizer`/`Attrs`, CSS `CssScan`/`Tokenizer`, and JS `Lexer`).*
- [x] **Closed-world / AOT specialization** — *(landed `e7f1f58e7`: compile-time dense integer slot IDs `0..N-1` emitted by `helder/tools/tsc/` for `--css-modules` + O(1) `Vector`-indexed `SlotTable`, 64-bit compound/pseudo-state bitmask matching, cached media-query evaluation, and integer-trie style caching in `CompiledStyles.hx` with zero runtime string hashing or `CssMatcher` walking on fast-path rules, preserving full `className`/`classList` DOM interop and closed-world tree-shaking).*

**Exit gate:** ~~Repeatable benchmark suite in `tests/bench/`~~ *(landed `03a5cf6c6` + `68128c834` in `tests/bench/browser.mjs` / `npm run bench:browser -- --vs-chrome`)* tracking cold load, warm load, scroll/hover p95, animation FPS, DOM bridge throughput, and peak RSS vs Chrome.

---

### Phase 2 — Correctness & Determinism Foundation *(Done)*
Close the remaining real-web gaps that affect every shell and package (browser, PDF, headless, agent sandboxes).

- [x] **Headless vs native hydration parity & `github.com` / `stripe.com` / `linear.app` parity** — *(landed `a8e74dd0a` + `29ea994fe` + `22684f45b` + `9205d5bde` + `cef0c1b1d` + `f9a8d4ecb` + `ab4413903` + `60356a5ab` + `1d24682c3`: 0 JS errors across `github.com`, `stripe.com`, `linear.app`, and `wikipedia.org`; native & `--headless` hydration parity; `clip-path`/`mask-image` with per-SVG caching & GPU clip fast path; `<video poster>`; `LayeredCustomMap` cutting `CascadeStyles` `-96.5%`; narrowed `:has()`/`DocumentFragment`/detached-node invalidation lifting `github.com` scroll `13.4 → 54.0 fps`, `stripe.com` `5.6 → 44.3 fps`, and `linear.app` `p50 897 → 14–16 ms`).*
- [x] **Real `@container` queries & CSS `@keyframes` animations** — *(landed `483dd05f0`: `container`/`container-type`/`container-name`, `@container` range/`and`/`or`/`not` matching, `cqw`/`cqh`/`cqi`/`cqb`/`cqmin`/`cqmax` units, bounded relayout pass, `DocumentView.swap` fix, `@keyframes` + all 8 `animation-*` longhands, compositor-only `opacity`/`transform` fast path, `forwards`/`both` fill, and `animation*` events; remaining polish: pseudo-element animations & `-webkit-animation*` aliases).*
- [x] **Subframes (`<iframe>` browsing contexts) + `WebSocket` / `EventSource`** — *(landed `38b78916d`, same-origin painting & input routing landed via `FrameView.hx`: RFC 6455 `WebSocket`, `EventSource` SSE, nested `<iframe>` browsing contexts with `about:blank`/`srcdoc`/`blob:`/`document.write`, per-frame globals/timers/`eval`, `parent`/`top`/`frames`/`frameElement`, cross-frame `postMessage`, same-origin `<iframe>` painting + pointer/wheel/key/cursor routing + `getBoundingClientRect()`, closed-world tree-shaking intact; remaining future polish: `Iframes.fetch` wiring in browser shell).*
- [x] **Expand `tests/browser/run.mjs` into a golden-site gate** — *(landed `d14497469`: 5 offline layouts in `tests/browser/fixtures.mjs` — marketing, `:has()` SPA, dense docs/tables, `mask-image`/`<video poster>` media grid, forms — asserting rects, pixels, latency, and cross-site RSS budgets in 28.8s `--skip-build`).*

**Exit gate:** Modern static and SPA sites render accurately and deterministically in both GUI and `--headless`.

---

### Phase 3 — Standalone Precompiled Packages *(Done)*
Package the engine into separate, zero-Chromium precompiled distributions (precompiled native binary + persistent IPC + CDP) without adding bloat to `helder/app`.

- [x] **`@helder.build/headless` standalone precompiled package (`apps/headless`)** — *(landed `e9aa23c5c` + `3a1f0360a` + `ba8fbfc7a` + `2397124d1` + `6dc773dc6`: `18.0 MB` darwin-arm64 binary, zero runtime npm deps, shared opt-in `helder/web/host/` cutting `ContentProcess.hx` `-756` lines, 3-layer ESM/TS SDK `render`/`png`/`pdf`/`tree`/`frames`/`ImageResponse` + pooled `Renderer` + `launchCdp` verified with Puppeteer & Playwright, 4.6× faster 20-page PDF tables beating Chrome `92.4 ms` vs `237.3 ms`, dynamic-Huffman `Png.hx` cutting 1× OG PNG `-68%`, 15/15 tests, and `tests/bench/headless.mjs --vs-chrome`).*
- [x] **Frame-by-frame animation export** — *(landed `e9aa23c5c` + `3a1f0360a` + `6dc773dc6`: deterministic `Clock.tick(t)` `frames()` async generator streaming PNGs at `885–992 fps` / `1.0–1.1 ms/frame`, SHA-256 verified byte-for-byte deterministic across runs).*

**Exit gate:** Published/installable precompiled `helder-render` package tested end-to-end on Node/Bun without requiring a Haxe toolchain.

---

### Phase 4 — Deep Web Platform *(Done)*
Tackle only after Phases 1–3 are rock-solid:

- [x] **AVIF decoding + full variable fonts & COLRv1 color/emoji fonts** — *(ISOBMFF `AvifDecoder.hx` + native OS AVIF decode via Apple ImageIO, Windows WIC, and Linux `libavif`/`libheif`; full OpenType `avar`/`gvar` IUP/`HVAR`/`MVAR` variable fonts + `instanceFor` CSS axis propagation; full COLRv1 `ColrRasterizer.hx` paint graph with `VarIndexMap` deltas & `GlyphAtlas.getColor` caching).*
- [x] **`<video>` / `<audio>`** media pipeline — *(landed `d56454956`, verified on Windows `6de4b2b43`: `MediaController`, `HTMLMediaElement`/`HTMLVideoElement`/`HTMLAudioElement`, `<source>` selection, `canPlayType`, `TimeRanges`, `play()`/`pause()` Promises & lifecycle events, native VideoToolbox/Media Foundation + DXVA + WASAPI HEVC/AV1 playback & live GPU/software frame painting in `apps/browser`, closed-world tree-shaking intact).*
- [x] **`IndexedDB` & OS HTTP/2 streaming + Per-Site Ephemeral `SiteStore`** — *(landed `502957f30` + `6ca3a4a33` + `0753e7dbd`, Windows x64 verified `2e5632581`: `Client.stream()` across Apple `NSURLSession` HTTP/2+3, Windows `WinHTTP` HTTP/2, and Linux `dlopen("libcurl.so.4")` wired into `Remote.stream()`; `libsqlite3`/`winsqlite3.dll`-backed WAL `IndexedDB` + `IdbKey` + `IdbCodec` binary structured clone + `MemoryIdbBackend` fallback gated under `idb` group; unified top-level-site ephemeral-by-default `SiteStore` in `apps/browser` for cookies, `localStorage`, and `IndexedDB` with live URL-bar Save/Forget toggle).*
- [x] **`ServiceWorker` & Cache API** — *(`CacheStorage.hx` (`caches`/`Cache` + optional disk persistence), `ServiceWorkers.hx` (`navigator.serviceWorker`, full lifecycle `install`/`activate`/`skipWaiting`/`clients.claim`/`postMessage`/`FetchEvent`), `ServiceWorkerHost.hx` scope-matched interception, gated under `"serviceworker"` group).*
- [x] **x86_64 Baseline JIT + ARM64 Tier 2 Optimizing JIT (inlining, polymorphic IC) + JS bytecode & shape disk cache** — *(`X64.hx`/`JitX64.hx` strict W^X Win64+SysV AMD64 Tier 1A/1B/OSR `38×` hot-loop & `26×` OSR; GC-safe ARM64 Tier 2 polymorphic IC chains 1–4 shapes `5.5×` faster + monomorphic hot leaf callee inlining with callee-swap guard; `"HLBC"` binary `BytecodeCache.hx` keyed by URL + ETag/hash `1.9×` faster on warm bundle compile).*
- [x] **WebGPU (`navigator.gpu` + `canvas.getContext("webgpu")` + WGSL)** — *(landed `4859dea40`, D3D11 compute + HLSL fixed `6de4b2b43`: `WebGpu.hx` + `Wgsl.hx` WGSL→MSL/GLSL/HLSL translator on top of `helder/gfx`, end-to-end render + compute pipelines verified on Metal, D3D11, and Soft, gated under `canvas` group for closed-world tree-shaking).*
- [x] **Remaining CSS polish** — *(landed `70ba667d3`: `subgrid`, CSS Anchor Positioning `anchor-name`/`position-anchor`/`anchor()`/`anchor-size()`, Multi-Column `column-count`/`column-width`/`columns`/`column-rule`/`column-span`/`break-inside`, `backdrop-filter`, and `mix-blend-mode` + `isolation: isolate`; `376` supported CSS properties).*

---

## 4. Parked / Future Opportunities

Ideas unlocked by the same core engine — keep parked until Phases 1–3 land:
- **Email / rich-content / Markdown renderer** — safe, closed-world HTML/CSS/SVG rendering for mail, notes, chat, and RSS clients.
- **Edge / serverless SPA pre-rendering & hydration** — WASI/native worker executing real client JS for SEO/static snapshots.
- **Deterministic web archiving & replay** — vector-exact, searchable snapshots via `FrameArchive.hx` (smaller than PNGs, higher fidelity than raw HTML).
