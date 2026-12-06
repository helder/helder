# Helder — Agent Guide & Living Roadmap

> **Living Document Rule (Mandatory for all agents):**
> Whenever you complete a roadmap item, change an architectural invariant, add a test/benchmark gate, or shift priorities, **update this file in the same commit**. Move finished items out of active phases, record new baseline metrics with commit SHAs/dates, and delete obsolete notes so this file never goes stale.

---

## 1. Architecture & Non-Negotiable Invariants

Helder is **one layered core engine** with thin shells and standalone packages built on top:

- **Layer 1 — Core Engine (`helder/core`, `helder/engine`, `helder/js`, `helder/gfx`, `helder/pdf`)**: pure capabilities, closed-world tree-shakable, zero browser-chrome assumptions.
- **Layer 2 — Thin Shells & Standalone Packages**:
  - `examples/browser` — interactive multi-process browser shell.
  - Separate precompiled packages (e.g., `helder-render` via N-API / WASM) built on the core engine without bloating `helder/app`.

### Invariants & Guard Checks
- Keep `helder/app` lean and closed-world tree-shaking intact (never pull the open-world HTML/CSS cascade or JS eval into closed-world apps).
- Before pushing engine/JS/CSS/UI/browser changes, verify:
  - `node tests/libraries.mjs`
  - `node helder/tools/tsc/api/declarations.mjs --check`
  - `node tests/typescript/run.mjs --css-modules`
  - `node tests/browser/run.mjs` (offline browser chrome + content-process interaction/pacing/RSS quality gate)
  - Relevant `node helder/tools/cli/run.mjs test <path>` unit tests (see `CONTRIBUTING.md`).

---

## 2. Current Baseline (`dom` @ `60356a5ab`, 2026-12-06)

- **CSS & Layout** (`helder/engine/css/support.json`): 429/833 properties (`366` supported, `63` compat), 95/165 functions, 38/55 at-rules, 65/160 selectors. Full Block, Inline/Bidi, Flex, Grid, Table, Float, Sticky/Fixed, Positioned, and Paged/PDF layout; real `@container` queries (`container`, `container-type`, `container-name`) + `cqw`/`cqh`/`cqi`/`cqb`/`cqmin`/`cqmax` container units; CSS `@keyframes` + `animation-*` integrated with the compositor fast path; `clip-path` (`inset`/`circle`/`ellipse`/`polygon`/`xywh`/`rect`, animatable) & `mask-image`/`mask-*`/`-webkit-mask-*` (tree-shaken out of closed-world apps, scroll-invariant mask cache & `opacity: 0` skip); `<video poster>` replaced-element fallback (`300×150` default); inline & `<img src="*.svg">` vector rendering; `object-fit` with rounded clip preservation; work-stealing parallel CSS selector matching + 64-bit Bloom fast-reject mask; persistent `LayeredCustomMap` custom-property inheritance (`CascadeStyles` `-96.5%` heap on `github.com`); narrowed `:has()` & `DocumentFragment` invalidation; `CssSheet` declaration/value interning + hash-keyed `prewarmUrl` cache; SIMD/SWAR HTML/CSS/JS lexing & UTF-8 decoding; direct-to-GPU zero-copy premultiplied RGBA image decode; tight bounds for both composited and non-composited GPU opacity groups (`0.02ms` CPU paint, `~2ms` GPU/frame); phase-locked 60/120Hz frame pacing (`HELDER_HZ`); clean per-navigation & recascade DOM/tree/style/bitmap/SVG/fragment/cache release (`DocumentView.releaseLayout()`).
- **JavaScript** (`helder/js/`): lazy pre-parse, ESM + dynamic `import()` + Import Maps, `BigInt`, ECMA-402 `Intl`, `Proxy`/`Reflect`, `TypedArrays`, RegExp Unicode properties, full `Named.only` built-ins preserved under `-D helder.eval` (`Symbol.for`/`keyFor`, `String.prototype.match`/`replace`), 3-tier Shape transition trees + 4 inline `JsObject` slots, exact-sized `Vector<Int>` bytecode metadata, ARM64 Baseline JIT (Tier 1A/1B + regalloc + OSR for hot loops, 11× single-call loop speedup).
- **DOM & Web APIs** (`helder/js/dom/`): Selection (~98.8% WPT), CSSOM-View (~87.5% WPT), Shadow DOM & Slots, Forms, Events (including `AnimationEvent`), Fetch/XHR/Streams, Canvas 2D, Custom Elements, Mutation/Resize/IntersectionObserver (scroll-wired), Web Crypto, Workers, Storage, `document.write`, CDP DevTools; zero-boxing fast paths for `el.style` (including canonical `transform`/`opacity`/length fast paths + cached `Attr` node), `el.classList`, `node.textContent`, and `getBoundingClientRect()`.
- **Browser Quality Gate** (`node tests/browser/run.mjs`): PASS (`rAF=60fps`, `wheelP95=9ms`, `hoverP95=11ms`, `RSS=112MB` on stress fixture). `codeurs.be` matches Chrome pixel-for-pixel on header, carousel, 21/21 SVG logos, and footer. Live `https://github.com` (`1240×736 @ 2×`): **0 JS errors**, full-page visual parity (except 2 `<video>` slots awaiting Phase 4 MP4/AV1), **`53.0 fps`** continuous scroll (`p50 16.7ms`, `p95 27.6ms`), **`484 MB`** load RSS (`340 MB` live heap) / **`908 MB`** post-scroll RSS (down from `3,208 MB` & `13.4 fps`).
- **Benchmark Suite vs Chrome** (`node tests/bench/browser.mjs --vs-chrome`, darwin-arm64, Chrome 158):
  - Heavy load (2,354 els): warm median `38.1ms` vs Chrome `35.6ms` (`1.07×`), cold `173.1ms` vs `41.5ms` (4.17×), RSS after 3 navs `136.7MB` vs Chrome `937.3MB` (**6.86× less**).
  - Compositor & interaction (2,283 els): animation `60.8 fps` vs Chrome `60.8 fps` (`113 fps` @ `HELDER_HZ=120`), scroll `5.3 / 13.3 / 19.0 ms` (p50/p95/max) vs `31.6 / 33.7 / 33.8 ms` (**5.96× / 2.53× faster**), hover `10.4 / 27.7 ms` vs `13.3 / 34.2 ms` (**1.28× / 1.23× faster**), jank frames (>32ms) **`0` vs Chrome `11`**, RSS `131.2MB` vs `1044.1MB` (**7.96× less**).
  - Hot DOM bridges: `getBoundingClientRect` `6.05M ops/s` vs Chrome `4.70M` (**1.29× faster**), `textContent` `5.55M` vs `9.12M` (1.64×), `el.style.transform` `3.39M` vs `8.74M` (2.57×), `classList` `2.07M` vs `5.94M` (2.87×).
  - Cross-site multi-nav RSS (Fixture D, 3 sites with images & scroll containers): peak/settled **`123.6 / 123.6 MB`** (`0 MB` growth) vs Chrome `908.0 MB` (**7.35× less**).

---

## 3. Sequenced Roadmap

### Phase 1 — "Fastest Engine" Core Wins *(Now)*
Do these first so the architecture stays simple and sets the speed ceiling before adding heavier platform features.

- [x] **Compositor-only `transform`, `opacity`, & `scroll`** — *(landed `416557f3c` + `5fe5b6c6d` + `fa59d0dc3`: retained compositor display-list layers with 0 restyle/layout/PaintOrder/re-record on `opacity`/`transform` transition ticks, tight layer-sized GPU opacity groups cutting GPU frame time `11ms → 2ms`, and phase-locked 60/120Hz deadline pacing in `ContentProcess.hx` hitting `59.9 fps` @ 60Hz / `113 fps` @ `HELDER_HZ=120` and `5.4ms` scroll p50).*
- [ ] **Retained GPU scene graph & damage tiles** — *(partial: `1878e799e` tightened ordinary non-composited `UiPainter.saveLayer` opacity groups to subtree bounds; remaining: retain GPU vertex/instance buffers per stacking context / scroll container and patch dirty tiles or transform matrices instead of re-walking the display list).*
- [ ] **Parallelize the three serial bottlenecks**:
  - [x] **Parallel CSS selector matching** — *(landed `d22b747fb`: work-stealing `Pool` parallel selector matching + per-thread `Tls` `CssReads` + 64-bit single-cache-line ancestor Bloom fast-reject mask; single-threaded WASM fallback & Shadow DOM safe).*
  - [ ] **Off-main-thread text shaping, glyph atlas uploads & direct-to-GPU premultiplied RGBA image decoding** — *(partial: `1878e799e` landed direct-to-GPU zero-copy premultiplied RGBA decode `Image.decodeBitmap` + opaque PNG/JPEG/WebP skip; remaining: off-main-thread text shaping & glyph atlas uploads).*
  - [ ] **Speculative streaming HTML + CSS** — begin parsing, building boxes, and prefetching subresources as network chunks arrive rather than waiting for the full HTML response.
- [ ] **Data-oriented / arena-allocated DOM & layout + memory ceiling** — *(partial: `f6c410e3d` landed `DocumentView.navigated()`, `Fragments.release()`, and `ContentProcess` per-nav cache rotation fixing cross-navigation DOM/bitmap/SVG leaks; remaining: flat SoA / per-document bump arenas for `Box`, `Fragments`, and `CssStyle` + cross-site `github.com` RSS verification).*
- [x] **Fast-path JS engine for real-page workloads**:
  - [x] **Zero-boxing DOM bridges** — *(landed `f51e8c678`: cached `el.style`/`el.classList` wrappers, parsed inline-style cache + hot property accessors, zero-alloc `classList.contains`/in-place mutate, single-text-child `textContent`, zero-intermediate-array `getBoundingClientRect`).*
  - [x] **Hidden-class (Shape) transition trees + inline object slots** — *(landed `a5061df27`: `JsObject` 4 inline slots `s0..s3` with overflow array, 3-tier `Shape.with()` transition tree, `Site` inline/overflow IC fast paths in interpreter & ARM64 JIT).*
  - [x] **OSR (On-Stack Replacement)** — *(landed `c869acb29`: Tier 1A + Tier 1B ARM64 OSR at hot loop back-edges with clean deopt, GC safety, and exception/`CatchMark` preservation; 11× speedup on single-call 2M loop).*
  - [x] **SIMD / SWAR lexing & UTF-8 decoding** — *(landed `4486dd520`: `U8x16`/`U16x8` SIMD + SWAR + 128-byte LUT fast paths across UTF-8/single-byte `TextDecoder`, HTML `Scan`/`Tokenizer`/`Attrs`, CSS `CssScan`/`Tokenizer`, and JS `Lexer`).*
- [ ] **Closed-world / AOT specialization** — extend compile-time tree-shaking to AOT-compiled CSS selectors / integer slot IDs (zero string hashing or selector matching in closed-world apps & CSS modules).

**Exit gate:** ~~Repeatable benchmark suite in `tests/bench/`~~ *(landed `03a5cf6c6` + `68128c834` in `tests/bench/browser.mjs` / `npm run bench:browser -- --vs-chrome`)* tracking cold load, warm load, scroll/hover p95, animation FPS, DOM bridge throughput, and peak RSS vs Chrome.

---

### Phase 2 — Correctness & Determinism Foundation *(Next)*
Close the remaining real-web gaps that affect every shell and package (browser, PDF, headless, agent sandboxes).

- [x] **Headless vs native hydration parity & `github.com` visual/memory/FPS parity** — *(landed `a8e74dd0a` + `29ea994fe` + `22684f45b` + `9205d5bde` + `cef0c1b1d` + `f9a8d4ecb` + `ab4413903` + `60356a5ab`: 0 JS errors, native & `--headless` hydration parity, `clip-path`/`mask-image`, `<video poster>`, `LayeredCustomMap` cutting `CascadeStyles` live heap `110 MB → 3.9 MB` `-96.5%`, narrowed `:has()`/`DocumentFragment` invalidation & scroll-invariant `ClipMask` lifting `github.com` scroll `13.4 → 53.0 fps`, p95 `214.9 → 27.6 ms`, load RSS `810 → 484 MB`, and post-scroll RSS `3,208 → 908 MB`).*
- [x] **Real `@container` queries & CSS `@keyframes` animations** — *(landed `483dd05f0`: `container`/`container-type`/`container-name`, `@container` range/`and`/`or`/`not` matching, `cqw`/`cqh`/`cqi`/`cqb`/`cqmin`/`cqmax` units, bounded relayout pass, `DocumentView.swap` fix, `@keyframes` + all 8 `animation-*` longhands, compositor-only `opacity`/`transform` fast path, `forwards`/`both` fill, and `animation*` events; remaining polish: pseudo-element animations & `-webkit-animation*` aliases).*
- [ ] **Subframes (`<iframe>` browsing contexts) + `WebSocket` / `EventSource`** — nested `Window` + origin isolation, cross-frame `postMessage`, and live streaming transports.
- [ ] **Expand `tests/browser/run.mjs` into a golden-site gate** — offline snapshots of 4–5 representative layouts (marketing site, SPA, docs, card grid, form-heavy app) asserting layout rects, pixels, and latency/RSS budgets.

**Exit gate:** Modern static and SPA sites render accurately and deterministically in both GUI and `--headless`.

---

### Phase 3 — Standalone Precompiled Packages *(Harvest)*
Package the engine into separate, zero-Chromium precompiled distributions (N-API native addon and/or WASM) without adding bloat to `helder/app`.

- [ ] **`helder-render` standalone precompiled package (N-API / WASM)** — HTML/CSS/JS/SVG → `.pdf`, `.png`, or accessibility tree (`--tree`):
  - Server-side PDF / invoice / report / OG-image generator (ms latency, ~25 MB RAM vs 400 MB headless Chrome).
  - Deterministic CI visual regression & accessibility auditing.
  - High-density AI agent visual sandbox (10×–20× density vs Chromium, deterministic `Clock.tick(t)`).
- [ ] **Frame-by-frame animation export** — drive CSS/SVG/Canvas/JS with deterministic `Clock.tick(t)` to output PNG sequences / video pipes natively.

**Exit gate:** Published/installable precompiled `helder-render` package tested end-to-end on Node/Bun without requiring a Haxe toolchain.

---

### Phase 4 — Deep Web Platform *(Demand-Driven)*
Tackle only after Phases 1–3 are rock-solid:

- [ ] **AVIF decoding** + full variable fonts & COLRv1 color/emoji fonts.
- [ ] **`<video>` / `<audio>`** media pipeline.
- [ ] **`IndexedDB` & `ServiceWorker`** + full HTTP/2 multiplexing.
- [ ] **x86_64 JIT backend** + ARM64 Tier 2 (inlining, polymorphic IC specialization) + **JS bytecode & shape disk cache** (keyed by URL + ETag alongside the HTTP disk cache).
- [ ] **WebGL / WebGPU** (or focused GPU scene-graph bridge).
- [ ] **Remaining CSS polish** — `subgrid`, `position: anchor`, multi-column, `mask-image`/`clip-path` shapes, `backdrop-filter`, `mix-blend-mode`.

---

## 4. Parked / Future Opportunities

Ideas unlocked by the same core engine — keep parked until Phases 1–3 land:
- **Email / rich-content / Markdown renderer** — safe, closed-world HTML/CSS/SVG rendering for mail, notes, chat, and RSS clients.
- **Edge / serverless SPA pre-rendering & hydration** — WASI/native worker executing real client JS for SEO/static snapshots.
- **Deterministic web archiving & replay** — vector-exact, searchable snapshots via `FrameArchive.hx` (smaller than PNGs, higher fidelity than raw HTML).
