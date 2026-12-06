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

## 2. Current Baseline (`dom` @ `c089a10c1`, 2026-12-06)

- **CSS & Layout** (`helder/engine/css/support.json`): 402/828 properties (`331` supported, `71` compat), 89/165 functions, 35/55 at-rules, 64/160 selectors. Full Block, Inline/Bidi, Flex, Grid, Table, Float, Sticky/Fixed, Positioned, and Paged/PDF layout; inline & `<img src="*.svg">` vector rendering; `object-fit` with rounded clip preservation; `cqw`/`cqi` inline percentage fallback.
- **JavaScript** (`helder/js/`): lazy pre-parse, ESM + dynamic `import()` + Import Maps, `BigInt`, ECMA-402 `Intl`, `Proxy`/`Reflect`, `TypedArrays`, RegExp Unicode properties, ARM64 Baseline JIT (Tier 1B + regalloc).
- **DOM & Web APIs** (`helder/js/dom/`): Selection (~98.8% WPT), CSSOM-View (~87.5% WPT), Shadow DOM & Slots, Forms, Events, Fetch/XHR/Streams, Canvas 2D, Custom Elements, Mutation/Resize/IntersectionObserver (scroll-wired), Web Crypto, Workers, Storage, `document.write`, CDP DevTools.
- **Browser Quality Gate** (`node tests/browser/run.mjs`): PASS (`load=563ms`, `rAF=57fps`, `wheelP95=20ms`, `hoverP95=20ms`, `RSS=111MB` on stress fixture). `codeurs.be` matches Chrome pixel-for-pixel on header, carousel, 21/21 SVG logos, and footer.

---

## 3. Sequenced Roadmap

### Phase 1 — "Fastest Engine" Core Wins *(Now)*
Do these first so the architecture stays simple and sets the speed ceiling before adding heavier platform features.

- [ ] **Compositor-only `transform`, `opacity`, & `scroll`** — assign stable layer IDs so animations/transitions and scrolling update a flat GPU uniform buffer directly without re-entering `DocumentView.restyle()` or rebuilding `PaintOrder` (target: 0 layout/style work during scroll & animations, 120Hz capable).
- [ ] **Retained GPU scene graph & damage tiles** — retain GPU vertex/instance buffers per stacking context / scroll container and patch only dirty tiles or transform matrices instead of re-walking the full display list every frame.
- [ ] **Parallelize the three serial bottlenecks**:
  - **Parallel CSS selector matching** across independent sibling subtrees via a work-stealing thread pool (3–4× faster style on 2,000+ element pages).
  - **Off-main-thread text shaping, glyph atlas uploads & direct-to-GPU premultiplied RGBA image decoding** (eliminate extra CPU buffer copies).
  - **Speculative streaming HTML + CSS** — begin parsing, building boxes, and prefetching subresources as network chunks arrive rather than waiting for the full HTML response.
- [ ] **Data-oriented / arena-allocated DOM & layout + memory ceiling** — move `Box`, `Fragments`, and `CssStyle` hot fields into flat SoA / per-document bump arenas so navigation resets in a single arena free (better L1/L2 locality, zero GC churn; target `github.com` peak RSS from ~400 MB down toward `< 150 MB`).
- [ ] **Fast-path JS engine for real-page workloads**:
  - **Zero-boxing DOM bridges** — direct native getters/setters for hot DOM props (`style`, `classList`, `getBoundingClientRect`, `textContent`) without allocating temporary wrapper objects.
  - **Hidden-class (Shape) transition trees + inline object slots** so React/Next.js fiber objects avoid hash-map allocations.
  - **OSR (On-Stack Replacement)** into the ARM64 JIT for hot framework loops.
  - **SIMD / SWAR** for HTML/CSS/JS lexing and UTF-8 decoding.
- [ ] **Closed-world / AOT specialization** — extend compile-time tree-shaking to AOT-compiled CSS selectors / integer slot IDs (zero string hashing or selector matching in closed-world apps & CSS modules).

**Exit gate:** Repeatable benchmark suite in `tests/bench/` tracking cold load, warm load, scroll/hover p95, and peak RSS vs Chrome.

---

### Phase 2 — Correctness & Determinism Foundation *(Next)*
Close the remaining real-web gaps that affect every shell and package (browser, PDF, headless, agent sandboxes).

- [ ] **Headless vs native hydration parity** — ensure `examples/browser --headless` matches native macOS 1:1 on Next.js/React hydration & CSS transitions (e.g. `codeurs.be` hero fade-in, `github.com`).
- [ ] **Real `@container` queries & CSS `@keyframes` animations** — evaluate `@container` rules against ancestor container dimensions, full `cqw`/`cqh` resolution, and continuous `@keyframes` + WAAPI transform/color timelines.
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
