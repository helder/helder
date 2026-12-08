# One CSS engine: the plan

helder is growing one CSS engine for apps and documents alike. There is one
tree, helder.engine.dom, and helder.engine.ui becomes the engine that styles, lays out,
paints and handles input for helder.engine.dom documents: an app's screens, an HTML
page in a window, an HTML document printed to PDF. In the end there is no
separate ui Node. Backward compatibility isn't kept; the goal is spec
compliance, measured by web-platform-tests, with apps staying small (DCE)
and fast.

## The pipeline

    helder.engine.dom Document
      → CSS cascade (helder.engine.css): UA sheet, compiled theme sheets, author CSS, inline styles
      → computed styles (typed, interned style groups by property id)
      → box tree (helder.engine.ui.box): display → boxes, anonymous boxes, ::before/::after/::marker, text runs
      → layout per formatting context (helder.engine.ui.flow): block, inline, table, flex, grid; floats; positioned
        into a fragmentainer: a window (endless) or pages (PagedView: @page, margin boxes)
      → fragments (flat struct-of-arrays)
      → paint on a helder.engine.canvas Painter (CPU canvas → PNG, Recorder → PdfWriter;
        helder.engine.ui's DisplayList at the port), hit testing, selection

## Steps

| Step | What | State |
| --- | --- | --- |
| 1 | Size gate: binary sizes with a per-class map | done: the `size` lane (#459), CI-only, per-OS baselines |
| 2 | Style storage: property ids, interned groups, typed reads, impact classes | done (#339; #346 sharing: the HTML Standard styled in 238 ms) |
| 3 | Box tree, block and inline flow, paint, hit testing; the WPT reftest gate | done (#341–#348, #358, #360); flex and grid in the engine (#391, #395), aspect-ratio and grid tracks (#403) |
| 4 | Live styling: rule index, Bloom filter, state, invalidation, compiled sheets, CSS modules | done (#332, #337, #352, #354); unsupported-CSS diagnostics and the support table open |
| 5 | The port: the box tree is the base layer; a `helder.engine.ui.Node` is a box made from code with an immutable typed `Style` (no DOM, no cascade), DOM documents build the same boxes; one tree for selection, hit testing, focus and accessibility | done: 5a (#447–#503: a live document in a window, its benches, exact layout); the box layer (#498–#516: Box off the DOM, typed BoxStyle, paint reuse, `Style`); helder.engine.ui's nodes on it (#542–#548 and the style sweep: NodeBoxes lays them out, EngineText their text; Layout, StyleSheet and Rules, DrawText gone) |
| 6 | Floats, positioning, tables, lists, generated content, containment | done (#349, #351, #355, #363, #366, #414, #417) |
| 7 | Paged media: fragmentation, PagedView, margin boxes, GCPM | done for checkpoint 1 (#375–#442): pages, margin boxes, running heads, cross-references, tables, floats, flex and grid across pages, monolithic overflow |
| 8 | HTML→PDF end to end | done: `PagedView.toPdf()`; real text, outline, links, colour fonts, SVG as vectors, deduplicated images |

## Where it stands (2026-11-29)

- **WPT gate (`css-reftests`):** 8,124 of 9,046 pass (main after #581; #582 brings 8,229); box conformance (Taffy) 4,792 of 5,232. WPT's css/ has ~39,450 tests (~25,800 reftests); the gate's 9,046 are the reftests in scope.
- **Values:** 19,924 of 20,206 WPT value rows; interpolation 3,500 of 4,456.
- **Against WeasyPrint** (tests/pdf-docs): 98.5–100% per document with exact metrics (#453), identical page breaks.
- **Documents in a window, against browsers** (tests/bench/results/document.md, measured on one Mac, pages served locally): the HTML Standard loads in 1.9 s (Chromium 1.8, Ladybird 4.2), relayouts at a new width in ~207 ms (Chromium 139, Ladybird 294), and holds 843 MB RSS (Chromium 1,176, Ladybird 2,298). On the ECMAScript spec, War and Peace and Japanese pitch accent helder uses less memory than both browsers; load is faster than both on the first two.
- **Apps:** before the switch, nodes on the box tree were within 1.43× of helder.engine.ui's own layout on every todo/mail operation (most at or under 1.35×), a todo of them alone +15% in size (6.31 MB native); the same screens through the DOM +45% / +53% wasm.
- **Size work** (#456 sheets as data, #458 tables as data, #462 no run-time parsers, #474–#478 layouts, counters and the matcher only when used) ended at the engine's core; the rest is hxmc's code generation.

## Next

The goal: a very fast UI kit on top of the DOM, with every platform API web
shaped (ideally one to one with the web's), and clean helder APIs only for
what the web has no shape for. Everything is built in Haxe, with the same
typed DOM there; TypeScript stays an alternative frontend onto it, as now.
A TypeScript user writes `<div>`, CSS, `addEventListener('pointerdown')`,
`element.animate()`; where the web stops (windows, menus, tray, native
look) there is a small helder API, and a helder API may sit on top of web
ones (gestures over Pointer Events).

**How we work:** everything happens on the `dom` branch: agents push to it
directly, no PRs, no waiting on CI; local lanes are the gate. Tests are
WPT, unit tests and property tests. Cleanup is part of every step: what
the new shape makes redundant is deleted, not kept beside it. **The local gate**
(2026-12-03, the user's): `bun run test` alone, the unit lane: every
*.test.hx natively, no wasm, no TypeScript test build, the tests marked
slow left out (about 30 s warm). Everything else is CI's: the wasm and
TypeScript unit tests and the slow ones (the test lane, HELDER_SLOW=1),
the typescript, ui, css, css-reftests, size, platform and browser lanes;
WPT and test262 join the lanes later. A CI failure
found later is fixed in a follow-up commit. **macOS
first:** Windows, Linux, the web (wasm) and mobile are finished on those
platforms later. **Examples, the site and the docs are the user's**, built
once the package is ready; agents don't rebuild them.

**Port first:** what the node world's deletion (dcf44ac1a) took comes
back from main, ported onto the document, not re-derived.

**Platform layout** (until the restructure below moves it all into
`platform/<target>`):
- `helder.app.os.<platform>` is the raw OS: windows, events, input-method
  sources (MacWindow's text view, windows/Tsf, wayland/WaylandTextInput,
  android/TextInput, the browser's textarea), fling physics (os/Glide,
  android/Fling).
- `helder.app.os.Window` is the one seam Page talks to: text through
  `textInput(on, caret, surrounding text, selection, kind)` with
  TextEditing, TextReplace and TextSelect back; scrolling through Scroll
  events with their phase and momentum. No platform `#if` in Page,
  helder.engine.dom or helder.engine.css.
- UI behaviour that differs per platform and needs the engine is in
  `helder.engine.ui.<area>.<platform>`, as `ui/access/*` is: a neutral type in
  `ui/<area>/`, one factory picking the target's implementation when
  compiled, so only that target's code links. `ui/scroll/`: Scroller,
  ScrollHost, Trackpad (macOS's and Wayland's), Glide; `apple/IosScroll`,
  `android` (Stretch, TouchScroll over os/android/Fling), `web` (the
  browser's own scrolling). `ui/text/`: the text-input mirror (TextInput:
  the focused drawn field to Window.textInput, its kind from its
  attributes). `ui/layers/<platform>` later.
- Verify: run macOS; type-check the web (wasm) and Linux builds; Linux
  runs in one Docker container (--cpus=2, timeout 600, --rm); Windows,
  Android and iOS not run.

### Done (2026-11-30 – 12-01)

- **Archive:** `examples/`, `apps/`, `site/`, `docs/` tagged
  (`archive/examples`) and removed with their lanes and benches.
- **HTML everywhere:** lowercase tags are HTML in one document per window,
  capitalised names components, one JSX renderer onto helder.engine.dom;
  helder.engine.ui's own elements (`view` included) gone. An HTML tag's UA rules
  and what they need (tables, markers, controls) are linked by the code
  that creates the tag.
- **The document is the window's root:** `UiWindow.run(<App/>, …)` shows
  its document through Page (input as DOM events, focus, the viewport's
  scrolling, paint onto the window's canvas). helder.engine.ui.Node and its
  tree, layout, paint, scrollers, popups, glass, gestures, motions and
  actions are deleted (owed list below). `<Scene>`, `<Sprites>` (a
  `<canvas>` whose ReplacedContent a program draws) and HTML's `<video>`.
- **Styles:** literal `style="…"` compiled at build time (CssInline).
  Closed-world styles, one tree: DocumentView and BoxTree take their
  styles from a source, the cascade's (CascadeStyles) or compiled ones
  (CompiledStyles). What opens the world (a run-time style string,
  `<style>`, `innerHTML`/the parser, `createElement` of a run-time name,
  a module the closed world can't hold) swaps the source on the same
  view. Images, SVG, WOFF, colour glyphs and accname's full names linked
  by use.
- **Step 4, the build-time cascade (2026-12-01):** one mapping and one
  matcher for both worlds.
  - At build time CompiledSheet compiles each CSS module, literal style
    and HTML UA part (ua/html.css, then helder's ua/controls.css: the
    controls' look and a closed details' content, read by both worlds).
    A value that reads nothing of the element is computed then by
    helder.engine.css (CssResolver.contextFree: `Computed` terms, colours as
    sRGB); the rest is kept with its kind.
  - World links each kind's run-time computing only where a sheet has
    one (CompiledValues): relative lengths, helder.engine.css's computing,
    calc(), media queries, and the grid, table and marker layouts.
  - At run time CompiledStyles matches with helder.engine.css's CssRuleIndex
    and CssMatcher over the decoded selectors. It ranks with the
    cascade's order (CssResolver.candidate and rank) and merges per
    property: inherit, initial, unset, revert, logical properties by
    direction, blockification and overflow pairing from CssResolver's
    statics. ComputedBoxStyle reads the result into a box's style, as
    it reads the cascade's.
  - One CompiledBoxStyle per (matched rules, literal, parent style).
    Siblings and cousins share styles through CssSharing (Stylo's
    cache, out of CssStyles, which uses it too). Invalidation is the
    cascade's (CssRestyle, CssInvalidation).
  - StyleModule's per-property switch, HtmlStyles, Resolve and
    CompiledTransitions are gone. CompiledStyles.test checks the
    compiled styles against CascadeStyles in states, contexts and
    inheritance. SUPPORT.md: every supported property held.
  - Counter: 4,867,232 B (+207 KB on macOS, +140 KB on wasm). Bench
    divs, update ms against origin/dom under the same load: load 15.6
    (16.8), 1,000 rows added 19.8–22.2 (24.1), hover 0.03 (0.01), a
    class toggled 0.08–0.1 (0.01), a text change 0.85 (0.66).
  - **Owed:**
    - a slimmer decoder for compiled data, and a per-element memo for
      restyles: a class toggle 0.08 ms against 0.01, a text change 0.85
      against 0.66;
    - what still opens the world: custom properties and var(),
      transitions above 0 s (their easing is the cascade's Transitions),
      :has(), and at-rules other than @media and @layer;
    - the UA base's em padding (popover, dialog) links "relative
      lengths" into every closed world.
- **Events and accessibility:** EventTarget, Event, UI and Pointer Events;
  the accessibility tree from HTML-AAM, ARIA 1.2 and accname 1.2 (the
  `aria` lane, 1,028 of 1,121), NSAccessibility on it. MutationObserver,
  NodeIterator, TreeWalker, Range; WebIDL bindings for TypeScript.
- **Numbers:** the counter 4.44 MB (main's 5.74, GPUI's 5.61); bench divs
  (1,000 rows, a frame in ms, its CSS module's classes registered again
  since 2026-12-01: the numbers before measured unstyled rows): load 72,
  a text change 2.9, hover 2.2, a class toggled 1.5, scroll 1.3, resize
  2.3, 1,000 rows added 13.8 (GPUI: 18.3, 15, 14.9, 15, —, 14.9, 34.4).

### Now, in order (macOS)

The dom agent:
1. **Paint layers and the compositor:** a layer per stacking context and
   scroll container, damage per layer, one paint walk; async scroll,
   scrollbars (overlay, macOS's look, dragged), momentum and elastic
   overscroll. Done (2026-12-01) but a layer per stacking context: the
   document's layer recorded over the viewport and one each way, a scroll
   container's content a layer of its own, damage per layer from
   paint-only restyles (its tiles elsewhere kept), the compositor
   (helder.engine.ui.layers: CompositeFrame, ScrollMirror, Compositor) on Page,
   overlay thumbs that fade, dragged, glides (Glide, main's ScrollGlide)
   and main's Trackpad ported (helder.engine.ui.scroll: Scroller and ScrollHost,
   the page's viewport and scroll containers and the compositor's copies
   of them). Port first: what dcf44ac1a deleted comes back from main, not
   rewritten. Still owed: stacking contexts and animated elements as
   layers, the system's layers (Core Animation...), the macOS thumb's
   own look.
2. **The closed world as a build-layer API** (World): one place the
   compiler feeds what a program can do to its documents, every fact with
   its source position, and that decides what is linked and how styles
   are found. Today the decisions are scattered `use()` calls (the tag
   factories, `HtmlRenderer.createElement`, `setInner`, `HtmlOpen`)
   linked by DCE, with no record of which line caused them, and a single
   `<ul>`, `<table>` or `<input>` opens the whole world (HtmlTags.OPENS).
   - **In** (from producers, each fact with a position): stylesheets (CSS
     modules, the UA parts), tags (JSX literals, literal `createElement`,
     constant templates), classes and class sets, literal inline styles,
     constant HTML strings, and openers (a run-time tag name, `innerHTML`
     of a run-time string, a run-time style string, `<style>`, run-time
     CSS), each with why.
   - **Out:** the rule index (tag and class → rules with specificity and
     order, states as variants; simple descendant selectors as targeted
     checks), with precomputed per-(tag, classes, state) styles as a
     cache; the engine features to link (table layout, markers and
     counters, controls, images, SVG, parsers) and, only for openers, the
     cascade and every tag.
   - **Report:** after DCE, so dead code doesn't count, short: a small
     list of the features linked ("linked: table layout, markers"). Only
     openers carry positions, as compiler warnings where the whole DOM and
     cascade get linked ("src/App.tsx:40:7: innerHTML of a run-time
     string links the whole DOM and cascade"), shown in editors and
     `helder build`. Positions are kept for every fact, so a verbose mode
     (each feature with the places that activated it, sizes) can come
     later.
   - **Producers now:** the JSX renderer's macros (HtmlRenderer,
     HtmlTags), CssModule, CssInline, the TS frontend's JSX. **Later:**
     compiled JS scanned (React's `jsx()` calls, Solid's and Svelte's
     templates), scoped CSS from other compilers, a Vite plugin: each one
     more producer, the engine unchanged.
   - **First use:** lists and counters, tables and controls become
     features rather than openers; simple descendant selectors through
     the rule index.
   - **Landed (2026-12-01), helder.engine.ui.World:** the engine marks what
     decides the link on its functions, `@:world.links("table layout")`
     (TableFlow.use, ListCounters.use, DocumentView.useCounters,
     useImages, the controls' attach: text editing, select, checkbox and radio, HtmlOpen.use, CompiledValues' kinds) and
     `@:world.opens("innerHTML of a run-time string")` (HtmlOpen.use and
     .module, HtmlRenderer's createElement, setNamed, setStyleNamed,
     setInner, styleValue, styleCascaded, and the factories of the tags
     only the cascade styles: svg, style, link, math, summary, details).
     Once the program is typed (onGenerate; `--no-output` too), World
     finds the code it can run from main (a rapid type analysis over the
     typed AST: hxmc's own DCE runs later and gives the macros nothing)
     and prints `helder: linked: table layout, markers`, with a warning at
     each live call of an opener from code that is no opener itself.
     **A producer** is anything that makes calls at the source's position:
     a macro reifying `@:pos(at)` (HtmlRenderer.setProperty, styleOf), or
     a frontend lowering with its own positions (the TS frontend's
     markup); facts with no call (a stylesheet, a class set) go to
     `World.fact(kind, value, pos)`, kept for the verbose report. The
     rule index is CompiledStyles' (step 4 above: helder.engine.css's
     CssRuleIndex over each compiled sheet's selectors, a style per
     distinct set of rules); tables, list items (ListCounters) and the
     controls' looks are closed-world features. Next
     here: constant HTML strings parsed at build time rather than
     opening, World's verbose report (each feature's places, sizes).
3. **Controls:** `button`, text `input`, `textarea`, checkbox, radio,
   `select` (its popup on the top layer), `details`, with `appearance` and
   real editing: selection, copy and paste, IME.

The platform agent:
4. **The web APIs an app needs first:** typed DOM events in TypeScript
   (lib.dom's types on handlers and `addEventListener`),
   `requestAnimationFrame`, `matchMedia` and `prefers-color-scheme`,
   ResizeObserver, CSS transitions on helder's motion clock, the
   Clipboard API.
5. **The top layer:** `dialog` (`showModal`, `::backdrop`, inert) and
   `popover` (`showPopover`, light dismiss), CSS anchor positioning if it
   fits; ready before the controls' `select`.

The conformance agent:
6. **What CSS works, as a known fact, and errors for what doesn't.**
   helder.engine.css's `scope.json` already lists every property of
   @webref/css as in or out with a reason (generate.mjs fails on one left
   unexplained), but it was scoped for checkpoint 1's still pages ("a
   page is still", "a page doesn't scroll", "a page takes no input"), so
   it is wrong for apps: transitions are in now, and animations,
   scrolling, interaction, `color-scheme`, `@container`, anchor
   positioning, masks and clip paths are listed as out for print's
   reasons.
   - **Re-scoped for apps:** each property, at-rule, selector
     (pseudo-classes and elements) and value function has a status, in
     one registry: supported, planned (with what's missing), or out
     (with why). Vendor prefixes and WebKit compat properties a compat
     list, ignored quietly as browsers do.
   - **Errors:** in CSS a program compiles (CSS modules, theme sheets,
     literal styles), an unsupported or planned feature is a build error
     at file:line:col; in third-party or generated CSS (a package's
     sheets, Tailwind's output) one warning per feature with how often
     it's used. CSS parsed when the program runs (documents) drops what
     it doesn't know, as browsers do. A supported property must never
     fail to compile for the closed world (since step 4 none does: the
     closed world holds every supported property).
   - **The support table, generated:** per spec module and property, its
     status and its WPT results (reftests and value tests mapped to the
     properties they test by spec directory and `<link rel=help>`), as
     `helder/engine/css/SUPPORT.md`, regenerated by the css lane; a feature
     marked supported must have passing WPT cases.
   - Then the question "does Tailwind work?" is answered by compiling
     its output: the diagnostics are the list.
7. Engine gaps by the gate's pending reasons (tables, generated content
   and positioning tails, inline and bidi, floats, paged, SVG).

### The restructure (finished 2026-12-02: parts 1–5)

The package into its final shape (the user's review, 2026-12-01). One
agent does it alone while the other is paused at a clean commit: it moves
files under everyone. It starts after step 4 (which deletes the old Style
path and ui's ~40 style enums, so they aren't moved for nothing) and after
the pdf size program is back under its limit. Moves keep history (`git
mv`), each part its own commit with the build, unit tests, css-reftests,
ui, ui-web, typescript and size lanes green.

**Target shape:** one npm package, a few Haxe libraries inside it, each
its own classpath and manifest, linked by what a program imports.

| Library | Holds | On |
|---|---|---|
| core | async and streams, codecs (Deflate, Inflate, Brotli: one small lib shared by text, image, pack, pdf), math (Vec, Mat, Quat; gfx and ui use it), the one Color and the one Bitmap; the signal graph (core.graph), the dev reload (core.dev), input and geometry values (core.input, core.geom), Now, Random, Seal, Idle | nothing |
| web | the web's non-DOM APIs: `fetch`, `Request`, `Response`, `Headers`, `AbortController`, `WebSocket`, `URL`, streams, `TextEncoder`, `crypto.subtle`, `Worker` and `MessageChannel` (over jobs), `CompressionStream`, image decoding and WebCodecs, Web Audio | core |
| gfx | the GPU API shaped as WebGPU (`GPUDevice`…) over Metal, D3D11, GL, WebGPU and soft; WGSL translated per backend, the shaders-in-Haxe path kept | core |
| view | the framework: markup (JSX) compiled per renderer, control flow, the runtime, the renderer contract (Renders), live literals; knows no DOM | core |
| engine | dom, css, text (shaping, layout, fonts), layout (box, flow), paint (Painter, with the CPU, GPU and browser-canvas backends; Canvas 2D the web face over it), layers and the compositor, scroll, access, controls, World; HtmlRenderer, view's DOM renderer | core, gfx, web, view |
| app | the window and the page host, small helder APIs where the web stops (menus, tray, keymaps, gestures, system materials) | engine, view |
| pdf | reading and writing (the writer a Painter backend: canvas/doc moves here) | engine, web |
| js | the TypeScript runtime (JavaScript's built-ins), linked by use through World | core, web |
| platform/\<target\> | every implementation for that target: apple, windows, linux, android, web, headless | the libraries it implements |
| tools (never linked into apps) | cli, compiler (with tsc, null safety, the language service), pack, the test library, the dev host and macros, native modules | |

Open: dom in engine (layout reads it directly; a non-UI program carries
no DOM) or in web; the app library's name.

**view (2026-12-03, the user's):** helder's own view is the UI framework;
React, Solid and Vite are not supported for now (a bundler's output has
no types for the AOT compiler, and keeping them through each framework's
compiler is more plumbing than it earns). view sits on core alone, as
React does on no DOM: engine implements its renderer contract
(HtmlRenderer, the DOM's `@:rendered`), scene its own (SceneRenderer).
Renderers mix through boundary components: `<Scene>` in DOM markup makes
a `<canvas>` and renders its children with the scene's renderer, one
graph and one owner tree across. Later, the other way: DOM inside a 3D
world (a scene node hosting a DOM subtree at its projected place, as a
`<canvas>`'s children are now allowed to be), also a scene component.
TypeScript's default renderer for markup whose types name none (lowercase
TSX is HTML) is the compiler's (`@:typescript.markup`,
helder.tools.tsc.api.Libraries.MARKUP), not view's.

**Platform code:** all of a target's implementations together in
`platform/<target>` (window and events, http, crypto, text, scroll,
access, layers, decoders, purchases…), each area keeping only its neutral
type and a factory that picks the target's when compiled. This replaces
the `helder.app.os.<platform>` and `helder.engine.ui.<area>.<platform>` layout above,
and os stops being a package of its own: its neutral APIs go where the
web has them (`navigator`, `window`), its bindings to `platform/<target>`.
Platform-only features: a shared concept with a native look per platform
where one exists (a system material: `-helder-material` in CSS, listed in
the registry with status helder, and the window's backdrop; Liquid Glass
on Apple, Mica and Acrylic on Windows, a backdrop blur elsewhere; main's
Glass ported); otherwise a module only that target imports
(`helder.platform.apple.X`), a compile error elsewhere.

**Parts, in order:**
1. **Archive** (tag, then delete): `helder/tools/`, markdown, syntax, scenario
   (its rules kept: clock, environment and state deterministic, os/Seal and
   Seed), story (with the story-shared lane, the CLI's shots and publish),
   async's Home, cli's pdf command.
2. **Out of the package:** scene, physics, sprite and parallel to their
   own root, shipped later; tools: compiler (with typescript's compiler
   part as tsc; null safety checked in our lanes, not in users' builds),
   pack, native, test (a library of its own), dev's host and macros (its
   run-time hooks stay as the hot-reload API), cli (Deps gone if the
   resident compiler keeps it in memory), headless's overlay.
3. **platform/\<target\>:** os's platform folders, async/http's, text's,
   ui/scroll's and ui/access's, media's, store's (purchases into os's
   features first), image's system decoders.
4. **The libraries:** core, web, gfx, engine, app, pdf, js as above, with
   their manifests; the consolidations: one Color, one Bitmap, one codec
   lib, one SVG renderer (an SVG image a document through the engine;
   canvas's Svg and SvgBuild deleted), canvas/dom into dom
   (`HTMLCanvasElement.getContext('2d')`), pdf's Jpx into image, image
   and media as folders per format and kind (`media/audio`,
   `media/video`).
5. **TypeScript mapping generated:** `import {X} from 'helder/<lib>'`
   resolved to the Haxe modules by path, types from Haxe's, what is
   public decided by one marker; the `*/TypeScript.hx` manifests deleted;
   `CssModule.defineTypeScript` a World fact.

**Right after part 3, first: speed and memory brought back to main's**
(the user's, 2026-12-01; from a read-only audit of origin/main against
dom). The engine's own memory work (#466, 6f6c8cda3: fonts mapped, box
side tables, inline content cut, fragments as vectors) is still in
box/flow/text; what dcf44ac1a took is the host side (Ui, DocumentNode,
Mover, LayerSplit, virtual lists), and what dom added costs too. The
baseline is main's exact layout, not its estimated one (311 MB live came
from #471's estimated heights, which #482 removed): about 620 MB live and
790 MB RSS for the HTML Standard, to measure again on origin/main. In order,
each with its gate:
1. Measure, no port: main's document-window with memory, on origin/main
   and on dom on the same Mac, plus a layout-only probe on both; log
   MacAccess.active, collections, the heap by kind (DOM, styles, boxes,
   fragments, text, access). Gate: main's real numbers, written here.
   **Done** (2026-12-01, one Mac, origin/main 7acfe5633 against dom
   4d6ded94d). In the window (main's DocumentWindowCheck --real, dom's
   with DOCUMENT_MEMORY=1), laid out whole, a frame drawn, before any
   step: live heap after a full collection, RSS before and after it:

   | page | main | dom |
   | --- | ---: | ---: |
   | the HTML Standard (341,289 elements) | 899 MB; 1,241 / 1,072 MB | 680 MB; 872 / 814 MB |
   | Telemann (Wikipedia's longest, 30,033) | 173 MB; 372 / 377 MB | 173 MB; 354 / 314 MB |
   | Japanese pitch accent (Wikipedia, 25,849) | 87 MB; 275 / 276 MB | 114 MB; 298 / 266 MB |

   main's exact layout today is 899 MB live for the HTML Standard, not
   619 MB; after its drags 956 to 1,072 MB live, 1,232 to 1,701 MB RSS.
   dom's after its steps (scroll, hover, 25 widths): 875 MB live. The
   engine alone (a layout-only census, DocumentView laid out whole, a
   full collection after each stage), dom against main:

   | stage | HTML Standard, main | dom | Telemann main / dom | pitch accent main / dom |
   | --- | ---: | ---: | ---: | ---: |
   | DOM | 98 MB, 138 B a node | 103 MB, 146 B a node | 11 / 11 MB | 8 / 8 MB |
   | the cascade | 2 MB | 2 MB | | |
   | styles (924 / 934 distinct for 341,289) | 25 MB, 75 B an element | 25 MB, 77 B | | |
   | the box tree (688,578 boxes) | 143 MB, 218 B a box | 128 MB, 195 B | 17 / 15 MB | 18 / 16 MB |
   | the layout whole (756,634 fragments) | 365 MB, 506 B a fragment | 377 MB, 522 B | 52 / 57 MB | 31 / 32 MB |
   | a paint recorded | 67 MB | 67 MB | | |
   | all told | 730 MB, 2,243 B an element | 733 MB, 2,253 B | 101 / 105 MB | 78 / 78 MB |

   So dom's engine is at main's per node (the DOM's 8 bytes a node more:
   Node's three new fields), and the layout is the most of it (fragments,
   lines, inline content: half the heap); the rest is the window's
   (layers, recordings, the compositor's frames) and churn. MacAccess
   was never active on this Mac (no client asked). The 2.4 GB seen while
   scrolling the HTML Standard in the helder-browser was its live heap
   uncollected, its RSS 2.3 GB: churn, step 4's.
2. The accessibility tree cached by accessEpoch, sent only when it moved,
   no bump for a scroll that moves no tree node (main's Ui.hx:2645,
   UiWindow.hx:520). dom walks the whole document every frame once any
   accessibility client has connected (MacAccess.active never resets);
   then window the tree to what is seen plus a margin. Gate: with a client
   active, a hover frame builds no tree; the heap the same with and
   without one. (Started early, with the conformance agent's scrolling
   fixes.)
3. Engine regressions: the attr() hint key (CssStyles.hx:431: a string per
   element once any rule uses attr(), and less sharing), Element slimmed
   as Node was on main (d98fa6064), the three new Node fields (listeners,
   script, registered) in a rare record. Gate: the HTML Standard at or
   under main's exact-layout 619 MB live / 787 MB RSS; a Wikipedia
   article under 150 MB.
4. Churn: slices that resume from their cut instead of re-walking above
   it; collection paced by allocation between busy frames. Gate: load at
   or under 1.68 s; collections while loading no worse than main's (the
   user's lead, 2026-12-01: once "down 10x"); RSS while dragging at most
   1.5x RSS after load. **Done in part** (1c74d0560): a window's paint
   order made again from a spare one (a jump 13 -> 5 MB allocated) and a
   collection between turns at three quarters of the live heap allocated:
   the HTML Standard scrolled through at 1.44 times RSS after load (was
   1.98), 6 major collections, 1.4 s paused. Loading, dom against main,
   one Mac, the HTML Standard, a full collection between stages:

   | stage | collections, main / dom | allocated, main / dom |
   | --- | ---: | ---: |
   | the DOM | 9 / 9 | 167 / 167 MB |
   | styles | 16 / 16 | 272 / 273 MB |
   | the box tree | 20 / 20 | 371 / 329 MB |
   | the layout whole | 76 / 76 | 1,284 / 1,287 MB |
   | a paint recorded | 7 / 7 | 149 / 149 MB |

   A window's load on dom (Page): parse 111 MB, insert 285 MB, its first
   update 512 MB (30 collections), the rest in 103 slices 1,793 MB (101
   collections, 1.32 s), where laid out in one go it is 1,285 MB (77,
   1.05 s): resuming from the cut is worth about a quarter of the load's
   collections and 0.3 s. **The walk above the cut made cheap** instead
   of a resume (main has none to port): a slice laid out again with
   nothing new allocated 6 MB at 2M px and made 3,787 fragments, the
   root's absolutely positioned boxes (MDN's annotations, never taken
   from the cache) and tables holding a self-link laid out afresh each
   time, and a Space a child; now 1 MB and 3 fragments. The slices 1,789
   -> 1,349 MB (101 -> 80 collections), the live heap after them 714 ->
   655 MB, the whole layout's (a positioned span's absolutely positioned
   box had been placed in it again each layout, a copy a slice). Ten
   times fewer would take a nursery of about
   150 MB while loading (hxmc's own, at most 16 MB a thread; RT_MINOR_KB
   sets it), or layout allocating less than its 1.3 GB for 380 MB kept
   (the fragments' design, after).
5. Paint reuse with scroll containers (PaintSpans also when the page has
   one: Page.record's `if (!any)`) and damage for layout changes; a small
   change in a fixed element re-records only it. Gate: main's dom-column
   hover 1.73/1.99 ms and typing 2.33/2.13 ms (todo/mail), toward
   helder.engine.ui's 1.28/1.41.
6. Movers and the system's layers (the next item). Gate: a transform or
   opacity transition records nothing per tick; main's
   AsyncScrollWindowCheck and SystemLayersWindowCheck pass on Page.
7. Live resize's gradients stretched, not rebuilt (main's Ui.hx:464);
   `content-visibility: auto` with `contain-intrinsic-size`, or a
   virtual-list element, for main's VirtualScroll, GridScroll and
   HeightIndex. Gate: drag-resize at or under 4.12 ms (todo), 1,020 rows
   scrolled at or under 1.92 ms.

**Flat fragments (step 4's item d, the user's, 2026-12-01).** A major
collection costs per live object, not per byte (hxmc #244): measured
here, a full collection of 4M small objects 85-145 ms, of 4M arrays of 6
ints 75-100 ms, of the same ints in 4 columns 15-18 ms (it copies, ~0.2 ms
a MB); the heap after the HTML Standard's layout (7.25M objects) 171 ms
quiet, 22-27 ns an object. Before (hxmc's census, `-D hxmc.census`, the
layout's diff against the box tree's), the HTML Standard's layout
allocated 1,289 MB to keep 379 MB in 4.08M objects (525 B a fragment):
Fragments already flat (16 columns, ~112 B a fragment with slack) but
grown by copying (219 MB); an InlineContent a block (57k kept) with ~30
arrays of its own (2.03M native arrays kept); building it 652 MB (a
RawItem an item, columns doubling then cut, strings); a BlockText, its
constraints and 3 closures a block. Wikipedia: 98 MB for 29 MB, 228k
objects, 818 B a fragment. The design and where it stands:

1. Fragments' columns in pages (Column), none copied to grow. Done.
2. Inline content built in scratch (Raw's columns, the pieces' and code
   points' reused), copied once at its size. Done.
3. A content's columns packed: 11 ints an item, 5 floats where any is
   not 0, 4 ints and 2 bytes a piece; ~12 arrays a block. Done.
4. BlockText without its constraints and closures (those kept beside
   floats or below a br's clear), its lines laid out again into 32
   layouts reused. Done, as that rather than hit tests read from the
   fragments: the same objects gone, carets and bidi as they were.
5. Pools and methods in BlockFlow: a container's floats, positioned
   boxes and children's spaces made by a state object's methods (Block,
   given again), a child's space given again once laid out,
   InlineContent's dropPending inline. Done: layout 811 -> 752 MB, 50 ->
   46 collections; closures 339k -> 168k, captured cells 2.06M -> 0.9M,
   spaces 141k -> 103k. Left, each 3-5%: BlockLines' build and layout
   closures (its walk, the constraints' callbacks), 1.5M short strings,
   2.26M temporary Arrays, Exclusions and Positioned not pooled yet.
6. Immutable fragments: children as links (child, x, y) written once, no
   adopt, spoil, save or restore; positioned boxes' static places passed
   up as offsets (LayoutNG's candidates).
7. BoxState's cache fields in columns by box rank.

After 1-4: the HTML Standard's layout 811 MB allocated (-37%), 50
collections (77), 2.48M objects kept (-39%), 326 MB, 451 B a fragment;
Wikipedia 76 MB (-22%), 185k objects (-19%), 748 B. The window, loaded
by slices (DocumentWindowCheck, DOCUMENT_MEMORY=1, a busy Mac): 72-83 ->
58 collections, the live heap after load 672 -> 620 MB, RSS 890 -> 751
MB; paused as long all told (~460 ms) and the longest pause the same
(~190 ms: a major copying the whole heap, which these barely shrink).
Code: helder.engine.ui.box +29 KB (each column's read two loads, a page then
its slot, inlined), helder.engine.ui.flow +6 KB. Layout still allocates 11.8M
objects, step 5's kind 160 MB and ~4M of them: closures 339k, Space
141k, captured cells 2.06M, Arrays 2.26M. Left of what layout
keeps: 1.0M native arrays (a content's ~12), 449k Arrays (its styles,
paragraphs and isolates; Built's), 200k strings, 200k Len.Px, 159k Bytes
(a content's levels and breaks), 98k BoxState. Packing alone, tried on
the heap after layout, took 1.63M objects off and a full collection
about 10% (its bytes copied still): the objects matter most where many
small ones are made and die (allocation, minor collections) and for
majors once the old space's bytes are fewer too. Prior art: Blink's
FragmentItems (an inline formatting context's items, one vector of
value records and one text), WebKit's InlineDisplay::Content (its lines
and boxes per inline content). Not taken: a native arena (would need
`hxmc.unsafe` in helder.engine.ui.box; GC'd number columns get most of it),
helder.scoped (frees at a scope's end, layout's results outlive it).
Images (the user's, 2026-12-01): an img's source chosen by its srcset,
sizes and picture at the window's pixel ratio (ImageSource), loading=lazy
(loaded within 1250 px of the viewport, those in view before the first
frame), then decode at display size. Decoded pixels released once uploaded
(decoded again from the file) is parked: they are a quarter of what is
live and a few ms of a full collection (helder-browser, 1100x800 at 2x, a
full collection 12-15 s after load): Zen Garden 221 58 MB live, 11.4 MB
pixels in 1 bitmap, full collection 7-11 ms; codeurs.be 91 MB, 24.8 MB in
6, 11 ms; Wikipedia's Kitesurfing 64 MB, 17.8 MB in 43, 16 ms (longest
pause 20 ms). The heap's peaks before a collection (112-213 MB) are
garbage, the old space grown to about 3x what is live: the allocators per
interaction are the next item.
For hxmc: the census does not compile in this nightly
(hxmc/rt/Census.hx reads raw memory without `@:hxmc.unsafe` on its
class); patched locally for these numbers, not committed.

**Right after part 3, the system's layers ported from main** (the user's,
2026-12-01; port first, about 6,000 lines deleted with the node world):
LayerSplit and LayerPlane (a frame split in paint order into the system's
layers, each buffer's damage history), then platform/apple's Core
Animation layers and LayerViews and the web's, the others (Android's
SurfaceControl, DirectComposition, Wayland subsurfaces) ported and
type-checked. On dom they map so: the page's document and scroll-container
layers are main's top-level scrollers; elements animating transform or
opacity are its movers; `<video>` and native views are LayerSlots. Video
stays drawn by helder by default (VideoTexture: every CSS effect applies,
as in a browser), and is promoted to the system's video layer
(AVSampleBufferDisplayLayer and the others: zero copy, HDR, smooth while
the program is busy) automatically, as browsers promote to overlays, where
its effects allow it (no filter or blend, an axis-aligned transform, a
clip the system can do, opacity), and taken back to the texture when they
don't; no `layer` attribute.
**Done:** part 1 (5a5075ec4); part 2: scene, physics, sprite and parallel
in `helder/scene/` (caec56661); the tools in `helder/tools/` (helder.tools.cli, the compiler
program, helder.tools.tsc: TypeScript's frontend, pack, the test library, the
dev host, headless's overlay), all three roots on the checkout's class
path (package.json's haxe.classPath; helder.tools.compiler.Roots, the lanes'
cps), `helder/scene/` not published. What libraries' macros expand to stays in
src: helder.tools.compiler's Kernel, HaxeAdapter and Os (the definitions'
support), helder.app.dev's HotMacro, KeepDefinition, HostedMacro and
HostState; helder.js too (its Script is linked into the programs that
call native code). What apps linked of pack moved out of it: Der, Rsa and
Entropy to helder.web.crypto, Android's permission names to
helder.app.os.Permissions. Null safety runs where HELDER_NULL_SAFETY is set
(tests/Run.hx sets it), not in users' builds. Red already at d835bdc58,
before the restructure: the 3d lane's khrclearcoat, pack's Counter dex
(classes.json without dex); compiler-web, red since examples/ went, builds fixtures of its own now
(tests/compiler-web: todo, ts-todo). Green since 2026-12-02: dev-host's
dylib (it asked for libc.so.6 on macOS: Linux's externs named it outside
glibc's mode, a36cfea9d); cli's "an edit while building" and native-nohost's
"broken: the last good build keeps running" (not timing: macOS killed a
program whose executable a build renamed away as it started, b49c99b7e; a
second hand-over asked during the first, 2c854ac3b; a reload's time taken
by the next build's, 1bd90779b); dev's web build (green in the cli lane at
1bd90779b, no commit of these aimed at it). Found by a property since, not the
restructure's (the files byte for byte as they were): Encoders.test.hx's
"jpeg: a smooth image decoded back within a tolerance" fails for a 1x2
image at quality 65 (rgba 000000ff000016ff), 4.33 off on average where 4
is allowed; replay {replay: "0 1 0 0 0 0 0 65 5"}.

**Part 4 (2026-12-01, the user's choices: dom in engine, the window's
library `app`):** each library a root of its own, `src/<library>/helder/…`
(packages keep their names; a package may span roots, helder.engine.ui does),
each target's `helder/platform/<target>`, all listed in package.json's
haxe.classPath for now (4c: a build joins only the roots it needs). 4a's
map: core: async (not http), compress, math, jobs, compiler's macros; web:
async/http, image, media (not media/ui), crypto; gfx; engine: css, dom,
text, canvas (not doc), ui (Page and what it reads, layers, scroll,
access, box, flow, draw, controls), media/ui; app: os, view, dev, asset,
ui's UiWindow, SafeArea and TypeScript surface; pdf: pdf, canvas/doc; js:
typescript (the JS runtime), native.

**4c, the manifests:** each root's library.json (its name, what it is,
its `uses` as its code has them: tests/libraries.mjs checks them, the
`libraries` lane); a program's build (helder.tools.cli.Entry) joins a platform
root only for its targets and scene only when the program names it. The
rest join every build while the libraries reach each other: today engine
and app use each other (helder.app.os, view and asset from engine, Page
from app), gfx uses app's helder.app.os (windows, surfaces), core's Loop app's
helder.view, web's Image engine's canvas and ui; the web shape (os's
neutral APIs where the web has them, its bindings in platform) untangles
them, and the check shows each cycle gone.

**Part 5 (2026-12-01):** TypeScript programs import by library
(`helder/core`, `web`, `gfx`, `engine`, `app`, `pdf`, `js`, `js/platform`,
`scene`, `test`), each module made from its root's code: what is marked
`@:typescript` (a class, or one with marked members; `@:typescript(opaque)`
a class whose values only pass; an abstract, typedef or enum; a
module-level function, by its name; `@:typescript(functions)` a class
whose marked statics are functions, Render's macros) and its library.json's
`typescript` extras (jsx, renderers, references, internal, packages);
helder.tools.tsc.api.Libraries makes its declaration class (helder.lib.<Name>)
when looked up, typing only the modules with the marker. The twelve
`*/TypeScript.hx` manifests are gone; the functions they renamed are
module-level ones (each package's Script.hx).

**Part 5 done (2026-12-02).** No declaration file is in the tree: each
library's is written into helder's cache (`Generator.dir`:
`<cache>/declarations/<hash>.d/app.d.ts`), a package installed's too, and
each root has an `index.helder` that package.json's exports and the
entries name. helder is tsgo's content mapper (`helder.tools.tsc.Mapper`, the
compiler's `--content-mapper`, `helder/tools/tsc/mapper.mjs`; package.json's
`typescript.contentMapper`, named by `helder/tsconfig.json`'s
`contentMappers` by path, so a project only extends it): it answers for
`index.helder` (from the cache, written again when stale), `.module.css`
(CssScope.typescript) and a program's own Haxe module
(`import {Score} from './game/Score.hx'`: its public types and functions,
declared by a compile of `helder.lib.hx.<module>`). tsgo runs it given
`--runExternalCode`; its answers are `.ts` and checked whole, which found
three stale names in the declarations (helder/app/os's Mod, engine's Cursor
aliasing itself, the asset imports' modules). helder's own builds drive
tsgo through its API, where no mapper runs: they lay the same text over
tsgo's files (`index.d.helder.ts`, `X.d.hx.ts`, the CSS modules' as before)
and add an imported Haxe module's class path; TypeScript calling user Haxe
runs natively and as wasm (tests/typescript/helder/haxe-modules). Kept,
not deleted as planned: Generator's stamp (the cache's freshness check:
without it every build compiles the declarations, 2.5 s) and CssModules'
overlay (the build's way in, where no mapper runs). The review's fixes:
tsgo's per-item queries batched (`Tsgo.batch`: Types' contextual types,
signatures, return types, the unions', constraints' and arrays' rounds,
assignability; each file's module resolutions); a compilation server's
build with nothing changed returns the last project (no walk, no load),
its CSS and Haxe modules kept while their files are unchanged, so the
snapshot is reused; tsgo's stderr drained; `.d.mts` (any declaration
file, the overlays' too) followed; a diagnostic without a position;
`SourceFile.text` cached. Not done: symbols keyed by file and id, Config's
and Tables' caches stamped, Node.child's allocation, ApiCalls asking
`callable` after tsgo stopped. `CssModule.define` (Haxe's `load` and the
TypeScript frontend's modules) gives World a `stylesheet` fact.

**The restructure is finished (2026-12-02, dom at 3d0df1fb7, reviewed by
the lead).** Kept on purpose, not deleted: Generator's stamp (the cache's
freshness check; without it every TypeScript build compiles the
declarations, 2.5 s) and CssModules' overlay (helder's builds drive tsgo
through its API, where no content mapper runs). Known reds at the end, none
the restructure's: unit tests' jpeg property case (Encoders.test.hx, a
random input, replay above), the cli lane's dev native-nohost "an edit
while building" and "broken: the last good build keeps running" (both red
on origin/dom before part 5), and tests/typescript's frames.ts (x 8, not
0: layout, red on origin/dom; with the conformance agent). Next is the web
shape, its own item.

**One SVG renderer: done (2026-12-02).** An SVG image is a document
through the engine (XmlParser, cascaded alone: its `<style>` sheets,
style and presentation attributes), drawn by the builder inline `<svg>`
uses (helder.engine.ui.svg: SvgTree, Svg, SvgCanvas); canvas's Svg and SvgBuild
deleted (991b6d232; 547 SVGs against the old: 529 the same pixels, 18
their own sheets now read). Images without a sheet of their own and with
a viewBox share one cascade, its root style resolved once (2f189b3a4:
reading the 547 38 -> 17 ms, the old parser's 8). An inline `<svg>` links
its drawing, not SVG image reading (2a1b897b0, useSvg: the css lane's
EngineProbe). The document's `<canvas>` an HTMLCanvasElement, its
`getContext('2d')` helder.engine.dom.canvas's context, shown the next frame,
linked by use (067e2689a). One colour parser (91452fb61): helder.engine.css's
syntax layer, CssCalc and the colours in core (helder/core/css, the
same package), Color and Canvas 2D reading through CssColors; core's
CssColor deleted.

**The web shape, step 0: web interfaces reached from script without
hand-written bindings** (agreed with the user, 2026-12-02). One access
layer, the JS runtime's (helder.js): compiled TypeScript and,
one day, a page's scripts run by an interpreter go through it. A web
interface's binding is made from the Haxe class that implements it when
compiled (WebBind: its public members as WebIDL's attributes and
operations, WebIDL's conversions, its constructor where public, one
script object an object, kept on it), not written member by member as
`Nodes.hx` is; each group of interfaces has an installer
`@:world.links("<group>")`, installed where needed (compiled TypeScript:
by the names a program spells, `Features`; an interpreter: all, or a
build's `include`). Groups nest and split by size (`canvas`, `css`,
`css.tables`, `navigator.geolocation`), listed in one place. First
group: `canvas` (the element's width, height, getContext, toDataURL;
CanvasRenderingContext2D, Path2D, ImageData, DOMMatrix, CanvasGradient,
CanvasPattern, TextMetrics).

**Groups, done (2026-12-02).** One list, `helder/js/Groups.hx`: each
group's dotted name (`dom`, `dom.frames`, `dom.open`, `clipboard`,
`canvas`, `regexp`, `promise`...), its installer and the names that need
it; the frontend's Features reads it. Every TypeScript build reports the
groups it installs with each one's first reason (`canvas (getContext,
src/main.ts:4)`), and what of the engine it links as hxmc's reach keeps
it (`helder.tools.tsc.Linked`: the reach run once more after the
lowering, about 35 ms; World's line counted Seed.main's every installer).
package.json's `"helder": {"include", "exclude"}` adds a group or keeps
one out (its dotted parts too); a name a program spells of a group kept
out is a warning at its line. Still to come: a typed path (a lib.dom
interface's symbol mapped to the helder class implementing it: direct
calls, an unchecked cast checked at the boundary); a runtime error naming
the group of a name a script reaches by a computed name when it is not
installed; then `Nodes.hx`'s bindings generated one interface at a time.

**One tree, helder/ (2026-12-02, the user's).** Every library is a folder
of one top-level `helder/`: `helder/core`, `web`, `gfx`, `engine`, `app`,
`pdf`, `js`, `platform/<target>`, `scene` and `tools`. The checkout is
the one class path (package.json's `haxe.classPath` is `["."]`), and every
Haxe package is named by its library (`helder.ui.Page` is now
`helder.engine.ui.Page`, `helder.asset.Asset` is now
`helder.app.asset.Asset`). A few exceptions:
- A package that is its library already keeps its name: `helder.gfx`,
  `helder.pdf`, `helder.scene` and `helder.platform.<target>`. scene's
  other packages are now `helder.scene.physics`, `.sprite` and so on.
- `helder.typescript.js` and `helder.native` are one package, `helder.js`.
- core's lone classes sit at core's top: `helder.core.Bitmap`,
  `helder.core.Color`.
- pdf's `canvas.doc` is `helder.pdf.doc`.

Six packages that earlier parts split across two libraries are now two
packages: css (core/css and engine/css), canvas (engine/canvas, core's
Bitmap, pdf/doc), ui (engine/ui and app/ui), dev (app/dev and tools/dev),
compiler (core/compiler and tools/compiler) and media (web/media and
engine/media). A file in one half, or a package under it, imports what
it names of the other half. Each half's `@:allow` and `@:access` name
both halves.

Defines keep their names (`-D helder.os=web`, `#if helder.typescript`,
`helder.asset.keep`).

No code changed: counter's `__text` is byte for byte the same. The
binaries grow by about 0.8% (counter +39 KB on macOS, +24 KB as wasm),
all of it longer names in the type-name strings and the symbol table.

The rename is one script, `tests/restructure/rename.mjs`, run on dom at
b335f93ca, plus hand edits for what reads the folders or spells a name
in pieces: Roots, TestCommand's project, Page, DevCommand, Libraries, the
web compiler's bundle, run.mjs's list of the CLI's sources, SoftShaders,
the test pages' package paths (page-imports.mjs, web.mjs), stamp.mjs, the
libraries and imports checks, null safety's list, markup's callee
(`helder.view.View.literal`), two reject tests' columns, and the
marker length in `Assets.key`. Two of the three TypeScript reds
of CI run 46882145818 are fixed with it:
- The TS test runner is now `helder/tools/test/Script.hx`.
- `property.test.ts`'s `bool` comes from helder/test again.

**Step 1, an `index.ts` per library: done (2026-12-02).** There is no
`library.json` and no `index.helder` any more. Each library's `index.ts`
re-exports its Haxe modules one line each (`export * from './os/App.hx';`;
core, gfx, js, scene and the test library name what they take from each
module), and package.json's exports all point at an `index.ts`.

- **Declarations are per module.** Each module's declaration class is
  `helder.lib.hx.<module>` (helder.tools.tsc.api.Libraries), written into
  helder's cache as `helder_<path>.d.ts`. Generator makes them for every
  module with a `@:typescript` line and for what an `index.ts` re-exports
  unmarked (web's http package). A build lays all of helder's over their
  `.hx` files at once (HaxeModules), and the content mapper answers from
  the same files. A program's own declarations name helder's types through
  the library's package (`helder/gfx`).
- **The checkout's own `tsconfig.json`** (it extends `helder/js/tsconfig.json`)
  includes every library's `index.ts` and `examples/`. An editor, or
  `tsc -p . --runExternalCode`, checks all of helder's declarations through
  the content mapper, the `.hx` modules as TypeScript source, so an error
  in one points at its `.hx`. The typescript lane's editor check runs it
  (it found `strings`, `render` and `MaterialShader`'s hand-written types
  naming another module's type without importing it).
- **`@:typescript.internal`:** a module declared for the signatures that
  name it, re-exported by no library (core's `Job`, gfx's Haxe `Shader`).
- **Known gap:** web's http package, exported as unmarked modules (all
  that is public), failed compiler-web's check after a failed one in the
  same warm compiler (`Type not found : helder.web.async.http._Http.Http`,
  a private pack the module does not have); its types are marked
  `@:typescript` now, as the rest of helder's are. A program's own unmarked
  `.hx` module may meet the same in a warm compiler; the cause is not found.
- **What `library.json` held:**
  - `targets` and `when` did nothing after the rename (one class path,
    platform code under `#if`, scene linked by use), so Entry's check is
    gone;
  - JSX's namespace is declared beside `Read` (`@:typescript.jsx(base)`,
    with `ReadFrom`), and the renderers sit on `View`;
  - app's asset import types are a reference in its `index.ts`;
  - `uses` is a report: the libraries lane prints each library's uses and
    the cycles, and fails when a marked module is not re-exported by its
    library's `index.ts` (tests/libraries.mjs).

**Moving work from before the rename.** The script reads the old tree's
folders, so it runs in a checkout from before the rename. It is
deterministic, so the same input gives the same names. To move a branch,
a stash or a tag (`wip/box-extras`, the #386 port in `stash@{0}`, the
conformance agent's `143d3d85f`):
1. Rebase the work onto b335f93ca (apply a stash onto it), then commit.
2. Rename a plain b335f93ca:
   `git worktree add ../base b335f93ca && cp tests/restructure/rename.mjs ../base/ && (cd ../base && node rename.mjs && git add -A && git commit -qm base)`
3. Rename your work the same way, in its own worktree, and commit.
4. On dom, apply the difference between the two:
   `git diff <base's commit> <yours> | git apply --3way`.

   The hand edits are in neither renamed commit, so the diff carries only
   your work.

For a file outside the checkout (a program of your own), run
`node rename.mjs --files path/to/Main.hx` in a pre-rename checkout. It
rewrites that file's names and leaves the tree alone.

**After it, the web shape one library at a time** (each its own item, its
script interfaces made by WebBind from the start):
`fetch` over the platform HTTP stacks (`helder.web.fetch`: `fetch`, `Headers`, `Request`, `Response` over `Client.request`, bound by `WebBind` in the `"fetch"` group — done); `crypto.subtle` **done on macOS**
(2026-12-03: neutral `helder.web.crypto.{Crypto,SubtleCrypto,CryptoKey,CryptoError}`
over `helder.platform.apple.Crypto` via CommonCrypto + `Security.framework`, with
`libcrypto` Linux, CNG Windows, Android, web, and headless backends; `NotSupportedError`
where the system lacks an algorithm; `WebBind` script bindings in the lazy
`crypto.subtle` group hung off `WebGlobals.crypto` so `getRandomValues`/`randomUUID`
link none of `SubtleCrypto`; pdf keeps its RC4 and MD5); images and WebCodecs over system decoders
(ImageIO, WIC, Android's, the browser's), ours the reference for Linux,
headless, wasm and snapshots; workers over jobs (**done**: `helder/web/Worker.hx`
over `helder/core/jobs` with structured cloning and `hxmc.Buffer` transfer,
`helder/js/dom/Workers.hx` via `WebBind` reusing `Messages` and `Globals.cloneWithTransfer`
with isolated `Run.Realm`s, classic/module scripts, `id`/`name`, and lazy `worker` group in `Groups`);
os's features onto
`navigator` (Notification, Share, Gamepad, Permissions, Geolocation,
History, `Intl`, File System Access pickers, `onLine`, `localStorage`,
Digital Goods for purchases); the web build painting through WebCanvas
(the browser's canvas, no rasterizer shipped). Then shadow roots, and the
controls rebuilt as user-agent shadow trees styled by user-agent CSS (the
field's text laid out by the engine, TextEdit's own line layout gone).
Then gfx as WebGPU, after a research pass; WebGL left open.

### After that

- **The GPU back end linked by use** (the user, 2026-12-02): a program
  that draws pages on the CPU links no GPU back end. Today gfx's `Impl`
  forwards to the system's back end statically (Metal, D3D11, GL), so
  `Replay`'s calls link GLBackend's EGL calls though no GL device is made
  (`GLBackend.new` not live): a Linux TypeScript program drawing a page
  (tests/typescript's toplayer.ts) needs libEGL.so.1 to load, unused.
  The back end installed by what makes a GPU device for a surface (a
  window), as useImages installs images; on Linux EGL and GL opened with
  dlopen at a GL device's first use (helder.app.os.Dl), so a windowed program
  without them falls back to the CPU's renderer rather than failing to
  load. Checked by the size lane and a Linux build's imports.
- **The rest of the closed world** on the World API: the full cascade
  run at build time into the rule index (pseudo-elements, structural
  and sibling selectors as targeted checks, `composes` across files),
  only inheritance and values resolved when the program runs; style
  sharing and static subtrees as templates; shadow roots as the cascade
  boundary; helder.engine.dom's Element slimmed as Node was (#580).
- **Components browsers don't have** (data grid, code editor, virtual
  list, tabs, split panes): custom elements with a shadow root, slots and
  `part`s.
- **The rest of the web APIs:** WPT's `dom/`, `uievents/`,
  `pointerevents/` as lanes; `@keyframes`, the Web Animations API, View
  Transitions; IntersectionObserver; `content-visibility: auto`; drag and
  drop, File System Access pickers, Notification, Fullscreen, Pointer
  Lock, Gamepad, Web Audio, `<canvas>` with 2D and WebGPU contexts,
  `fetch`, storage. Small helder APIs where the web stops: windows,
  menus, tray and dock, global shortcuts, native backdrops, gestures over
  Pointer Events, actions and keymaps over keyboard events.
- **Devtools as the Chrome DevTools Protocol (CDP)**, replacing helder's
  own devtools protocol (helder.core.dev.Agent, cli/Devtools.hx: JSON-RPC in
  its own domains, Runtime, Log, Frame and Ui), so Chrome's DevTools
  inspect and debug a helder app. The relay and the domain model stay;
  the methods become CDP's: `Target` and `Page` lifecycle (windows as
  targets), `DOM` and `CSS` (helder.engine.dom's tree, helder.engine.css's matched and
  computed rules: the Elements and Styles panels), `Overlay` (highlight),
  `Page.captureScreenshot` and `screencast` (the page's frame), `Input`
  (Page's pointer and key entry points), `Emulation` (size, scale, the
  media features), `Accessibility` (access's tree), `Log` and the console.
  None of these needs a JavaScript engine. Puppeteer and Playwright drive
  pages through `Runtime.evaluate` and `callFunctionOn` with JavaScript
  source (locators, waits, element handles), so automating a helder app
  with them waits on `eval`: the system's engine (JavaScriptCore on Apple,
  the browser's) or our own (a lean JavaScript-to-Mir path on hxmc's
  interpreter, no executable memory, one object model with compiled code).
- **Hot reload as an API** other libraries build on (signals stay as they
  are; React, Preact or Solid on the DOM later). Styles reload in place:
  a changed sheet or CSS module is diffed by rule, and only the elements
  its old and new rules' selectors match (through the rule index; a
  changed `@media`, `@property`, `@keyframes`, `@font-face` or custom
  property by what reads it) are restyled, the rest's styles kept. Today
  any sheet change restyles the whole document from a new cascade
  (cf513073d, DocumentChanges.sheets), fine for an app's page but not for
  a long document. In a closed world a CSS module's edit installs its new
  compiled data (CssModule.reload) without a rebuild; a dev build links
  every value kind's computing, so an edit that brings a new one (a first
  `calc()`) still reloads, and the release build's World report says
  what it links.
- **The other platforms**, finished on them: Windows, Linux, the web,
  mobile, with their accessibility bridges and IME.

**Owed: what the node world's deletion dropped** (2026-12-01), to come
back on the document; the "restore what was dropped" step starts here:

- from a port of Rune's todo app (2026-12-01): a growing list kept at
  its bottom (`overflow-anchor`, or a `column-reverse` scroller); boot
  measurable by launch marks (process start, first layout, first frame
  encoded, first frame presented), and boot and memory with the layout
  and allocation pass (first frame 121 ms against Rune's 96, 148 against
  108 with 1,000 rows; 97 MB against 91 with 3 rows, 139 against 111 with
  1,000);
- the top layer as a layer of its own, painted above the rest, with
  `::backdrop` boxes (BoxTree); the closed world's dialog and popover
  sit above the rest by z-index meanwhile, not centred; and the top layer
  linked by use: today TopLayer, EventTarget.listen and its listeners are
  reached through Element.activate (popover) from the parser's element
  creation, so every program that parses DOM carries them (a World feature
  from a popover attribute or dialog seen at build time, or the parser's
  run-time path opening it);

- with the paint layers: the compositor (async scroll on the display's
  rate, the system layers: Core Animation, DirectComposition, Wayland
  subsurfaces, Android's SurfaceControl, the browser's), scrollbars
  (overlay, macOS's look, dragged), momentum and elastic overscroll,
  damage per layer; video's system layers (AVSampleBufferDisplayLayer,
  SurfaceControl, DirectComposition) with them;
- gestures: a small helder API over Pointer Events (tap, pan, pinch,
  long press), `touch-action`; OrbitControls and TransformGizmo over
  `<Scene>` on it;
- motion: Web Animations (CSS transitions and `@keyframes` animations are
  in: helder.engine.ui.box.Transitions and Animations, together Motions,
  the open world's; a closed world's module with a transition opens the
  world; animations of pseudo-elements not yet); ResizeObserver's
  `contentRect` is the border box, not the content box (PageHost has
  only border boxes);
- actions and keymaps: a small helder API over keyboard events (no web
  shape), the native menu bar's model with it;
- popups, menus, context menus and tooltips as top-layer elements
  (`popover`, `dialog`);
- native text views (macOS, iOS, Windows, the browser's editors) with
  item 4's text editing; text selection by the pointer across elements
  beyond the drag Page has;
- Liquid Glass and the system backdrops on elements;
- bench document against Chromium on Page (long documents are laid out
  in slices on it again, with scroll anchoring; the document-window lane
  has the HTML Standard alone, timing load, scroll, hover and resize, not
  main's wheel, jumps, anchors and drags over six pages);
- the scenario monkey (random exploration) on Page;
- PDF text selection (PdfText) on a document;
- the devtools' source positions (Ui.nodesAt);
- checks deleted with the node world: window layers (macOS, Windows,
  Wayland, Android, the browser), glass, snapping, shapes and
  transparency, two windows, the dark frame, ui-draw goldens, async and
  iOS scroll, web scroll and glass pages, key click, Android touch,
  Taffy's layout fixtures on documents, the soft, thread and motion
  benches, the ui workloads of the bench lane, the Android video still,
  the menus' check.

**The user's, later:** examples, the site, the docs and the
getting-started (`examples/ts-document`), built on the package; then green
CI and the merge into main.

**Not now:** resizing long documents without estimates (#588's options),
the WeasyPrint features still missing (footnotes, multi-column, http(s)
resources, PDF/UA and PDF/A), async scrolling ahead of recording.

## JavaScript at run time: eval, Function, a page's scripts (research, 2026-12-02)

Everything is compiled ahead of time today, so `eval`, `new Function` and
a page's `<script>` have nothing to run them (test262's eval and Function
tests are out of scope, `Function` throws EvalError but for `"return
this"`). Measured on macOS arm64, code bytes as the size lane counts them
(tests/size/syms.mjs), hxmc 0.1.0-nightly.20261127, QuickJS 2026-06-04
built by clang.

**The recommendation: a bytecode interpreter in helder.js, over its own
object model, its front half following QuickJS.** Only the lexer, the
parser, the bytecode compiler and the opcode loop are new; values,
objects, shapes, built-ins, the DOM bindings and the collector are
helder.js's and hxmc's. Target 350 KB of code, gated at 512 KB by a size
program; a program that never names `eval` or `Function` links none of it.

### What was measured

| | code | notes |
| --- | --- | --- |
| QuickJS, whole engine, `-Os` | 519 KB (file 732 KB) | `-O2`: 710 KB (file 947 KB) |
| of which its parser | 64 KB | `js_parse_*`, `next_token` |
| its bytecode compiler | 45 KB | `js_create_function`, `resolve_labels`, `resolve_scope_var` |
| its interpreter | 35 KB loop, about 50 KB with calls, closures, generators | `JS_CallInternal` |
| its regexp and Unicode | 43 KB | |
| its built-ins, objects, collector | 304 KB | what helder.js already is |
| helder.js, `Builtins.init` alone | 376 KB (program 641 KB) | hxmc.rt 183 KB |
| helder.js, every installer but the DOM's | 739 KB (program 1,044 KB) | what a program with `eval` links: names are looked up when it runs |
| **the prototype** (below) | **+70 KB** (wasm32: +58 KB) | parser 47 KB, evaluator 16 KB, 5 KB of helder.js newly reached |
| hxmc's Mir pipeline in the compiler | about 730 KB | MirBuild 198, DataGen 103, InterpGen 104, MemLower 85, the pools 81 (hxmc's docs, x86-64), Loader 80, HostTable 33, BundleFacts 31, `rt.Interp` 19; Opt 213 more |

So QuickJS's front half and loop are 150–175 KB in C; the rest of its
megabyte is a runtime helder.js has, and helder.js's is the larger one.

### The options

| | code added | reuses helder.js | speed against QuickJS | DOM and objects | test262 | JIT later |
| --- | --- | --- | --- | --- | --- | --- |
| (a) JS → Mir → `hxmc.rt.Interp` | 730 KB of hxmc, a JS → IR lowering (helder.tools.tsc's is 14.8k lines and needs tsgo's types) and a parser: over 1 MB | yes, through `Seed` | slower than (b): each JS operation is a `CALLN` out through a register image | same objects | as (b) | hxmc's native tier, linux-x86_64 only |
| (b) an interpreter in helder.js, tree-walking | 250–350 KB (prototype × 4–5) | all | 2.7–7× slower, measured | same objects, same bindings | language/, eval, Function | none: no frames to resume or compile |
| **(b) an interpreter in helder.js, bytecode, QuickJS's front half ported** | **300–450 KB** | all | 1.5–3× slower until values are cheaper (below) | same objects, same bindings | language/, eval, Function, negative parse tests | bytecode is its input |
| (c) the system's engine | 0 | none: a second object model | JavaScriptCore with its JIT 1.3–7× faster; without (an iOS app's) 1–5× slower | every value wrapped both ways, two collectors, cycles across them leak | the engine's | the engine's, where allowed |
| (d) QuickJS linked as C | 519 KB | none | 1× | as (c), on every platform | QuickJS's | none |
| (d) constant strings compiled when built | 0 | all | compiled code's | same | — | — |

**(a), hxmc's Mir interpreter.** It runs word-level code after MemLower:
loads, stores and calls, 200 operations. JavaScript lowered to it is a
chain of calls to `Seed`, so the level buys nothing and each call pays the
crossing (`InterpAbi`'s register image and call-out). Three things rule it
out as it stands. Size: the pipeline from IR to descriptors is 730 KB
before a parser and a lowering. Linking: a Mir host is all or nothing
(`Driver.run`: Reach does not run, every function stays, the host table
names every symbol loaded code may bind: 212 KB for the compiler), so a
program with `eval` would keep everything, against linking by use. Targets:
no WebAssembly (`Main`: `!abi.wasm`), and the native tier is linux-x86_64
alone. The limit found before, every callable known and built ahead, is
that loaded code binds calls by symbol through the host table when it is
loaded. There is a way around it: JavaScript needs only `Seed`'s entry
points as symbols (179 today), everything else is reached through values
(`JsFunction`), so a table of `Seed` alone, kept as roots, would do. That
is a new mode in hxmc (a partial host) for a slower interpreter. Not
worth it.

**(c), the system's engine.** Apple: JavaScriptCore, a system framework,
no bytes, synchronous C API, no JIT in an iOS app. Windows: nothing
current in-process (jscript9 is legacy ES5; WebView2 is another process,
asynchronous, strings across). Linux: none to count on
(libjavascriptcoregtk where WebKitGTK is installed). Android: none public
in-process (WebView and androidx.javascriptengine are asynchronous,
strings across). Web: the page's own, through an import. Everywhere it is
a second object model: a helder.engine.dom node seen by the engine is a
wrapper, a script's object seen by compiled TypeScript another, identity
and prototype chains differ, two collectors hold each other's cycles. The
system's WebAssembly runtime does not help: something must still compile
JavaScript to it when the program runs. Kept out; a program that wants
the host's engine on Apple or the web can call it through `native`.

**(d).** QuickJS linked as C costs more than the interpreter and has
(c)'s two worlds. MicroQuickJS is 100 KB but an ES5 subset. What does
earn a place: `eval` or `Function` of a string the frontend can read is
compiled when built, as `Function("return this")` already is, and costs
nothing.

### The prototype

Not pushed (proto/evalproto in the research worktree, 946 lines): a lexer
and a recursive descent parser to a tree, and an evaluator over
`Lib`/`Seed`/`Builtins`. Expressions, functions, arrows, closures,
`this`, `new`, object and array literals, `var`/`let`/`const` (function
scope), `if`, loops, `try`. `eval("1+2")` is 3, `new Function("a", "b",
"return a+b")(3, 4)` is 7, `[3, 1, 2].map(x => x * 2).sort().join('-')`
runs through the compiled built-ins, a `TypeError` thrown by the runtime is
caught by interpreted code.

- An interpreted function is a `JsFunction` whose `native` is the
  evaluator's closure, so compiled code, built-ins and bindings call it
  as any function, and it calls them through `Lib.call`. Nothing else was
  needed for interop.
- Size: 65 KB of its own for 910 lines (72 bytes a line). Without
  `-D evalproto` the same program has none of its symbols.
- Speed, best of three, seconds: fib(30) 0.22 against QuickJS's 0.05, ten
  million loop steps 0.76 against 0.11, two million `new` and method
  calls 1.23 against 0.43, array push, sum, map, filter 0.74 against
  0.20, strings and keys 0.11 against 0.04, three million closure calls
  0.31 against 0.07. JavaScriptCore without its JIT: 0.05, 0.52, 0.34,
  0.34, 0.06, 0.12.
- Where the loop's time goes (`sample`): the tree walk 60%, and the value
  model a third: `Dyn.isOf` 19% (each `Std.isOfType` on a Dynamic is a
  call), `hx_box_float` 7% (a number stored as Dynamic is allocated),
  `Seed.numeric`/`modulo` 10%. A bytecode loop removes the first; the
  second stays whatever is ported and is hxmc's to fix (numbers unboxed in
  a Dynamic, a type test inline). fib's is the call: the arguments' and
  the variables' arrays (`hx_apush_slow` 15%), which frames in one stack
  remove.

### The design

- **Where**: `helder.js.eval` (Lexer, Parser, Compiler, Bytecode, Run),
  installed by `Seed.libInstallEval`, `@:world.links("eval")`: the
  frontend installs it where a program names `eval`, or calls `Function`
  with a string it cannot read; the engine installs it for a document
  that may have scripts. Otherwise `Function` stays the stub it is.
- **The front half follows QuickJS** (quickjs.c's `next_token` to
  `js_create_function`, 15k lines, and `JS_CallInternal`, 3k): one pass
  from tokens to stack bytecode, then scopes and labels resolved. Its
  order gives the early errors, TDZ, `with`, direct eval's scopes and
  the completion values test262 checks, and it is the fastest interpreter
  of its kind (boajs.dev/benchmarks). Ported by structure, not line by
  line: its opcodes that touch objects become the calls compiled
  TypeScript makes (`Seed.libGetAt`, `libPutAt`, `libCallAt`, `add`,
  `libIterator`...), atoms become strings and `Site`s, refcounts go.
  Its runtime half is not ported.
- **Budget**: lexer and parser 150 KB, compiler 80 KB, the loop and
  frames 100 KB, glue 20 KB. A size program `eval` in the size lane holds
  it; the gate is 512 KB.
- **Functions**: a third body in `JsFunction` beside `impl` and `native`
  (`code`: its bytecode and scope), so `prototype`, `name` and `length`
  stay lazy (the prototype makes a prototype object for every closure).
  Frames are objects (pc, stack, scope), so generators and async
  functions suspend by returning; `Async`'s step protocol is compiled
  code's.
- **Scopes**: `eval` from compiled code is indirect: global scope, strict
  (compiled locals have no names when the program runs; a direct `eval`
  there is refused when built, as now). Inside interpreted code direct
  `eval` sees its scopes. A script's top-level `var` and functions are
  the global object's properties (`Builtins.globals`).
- **The DOM**: nothing of its own. A binding is a `JsFunction` on an
  interface's prototype, a platform object a `JsDom`; the interpreter
  finds them by name (`Builtins.global`) and calls them as built-ins.
  Since names are read when the program runs, linking is by group: all
  installers, or the build's `include` (above). `on*` attributes and
  `<script>` are `Function` and the global scope.
- **Sloppy mode** is needed by a page's scripts and not by `eval` from a
  module: `this` as the global object, `arguments` aliasing, `with`,
  undeclared assignment. helder.js is strict only today (test262's
  noStrict is out); it comes with scripts, not before.
- **test262**: the runner gains a mode that runs each test through the
  interpreter. That brings in language/, eval-code, the Function
  constructor's tests, negative parse tests and the harness files that
  need eval, and it runs the built-ins' tests a second way over the same
  runtime: a difference between compiled and interpreted is a bug in one
  of the two halves.

### The order

1. `libInstallEval`, `JsFunction.code`, the lexer, parser and compiler
   for the prototype's subset plus `switch`, labels, `for in`/`of`,
   templates, regular expression literals, getters and setters, block
   scopes; the loop; the size program; the test262 mode on language/.
2. Classes, destructuring, spread, optional chaining, generators, async
   functions; constant strings compiled when built.
3. Sloppy mode and global scripts; `<script>` and `on*` attributes
   through the bindings; modules.
4. Speed: `Site`s at the property and call opcodes (the records compiled
   code uses), frames in one stack; with hxmc, numbers unboxed in a
   Dynamic and the type test inline. Bench against QuickJS on the six
   programs above; the aim is within 2×.

### Where it stands (2026-12-03, branch js-interp)

Steps 1 to 3 are on branch js-interp (not dom): helder/js/eval (Lexer,
Emitter, Parser, Resolve, Run, Eval, MappedArguments, Modules, Scripts;
QuickJS's MIT notice in each ported file). The size lane's eval program
holds it under 512 KB: 334 KB of code native (Run 98, Parser 96,
Resolve 44, Emitter 28, Lexer 22, Modules 21, MappedArguments 6), 353 KB
wasm; the counter is unchanged.

Step 3, as ported from QuickJS:

- **Sloppy code**: code is sloppy unless "use strict", a class or a
  module; a sloppy function's `this` is the global object or an object,
  its arguments object aliases its simple parameters (an exotic on the
  runtime's proxy hooks), `with`, undeclared assignment, `delete` of a
  name, sloppy writes and deletes that fail answer false.
- **Global code**: a script's vars and functions are the global object's
  properties, its lexical names the global scope's (Run.lexicals), after
  GlobalDeclarationInstantiation's checks; an indirect sloppy eval's vars
  are the global object's.
- **Direct eval sees its caller's scopes**: a function with one has every
  variable it sees in cells (add_eval_variables), each call site its
  scope list (add_closure_variables); a sloppy eval's vars go to the
  caller's variables object, with EvalDeclarationInstantiation's checks.
- **Modules**: import and export, live bindings (the module function's
  closure cells, shared), namespaces, import.meta, top-level await,
  dynamic import(), their early errors.
- **A page's scripts** (Scripts.load): classic inline and src scripts in
  document order, deferred and module scripts after, on* attributes as
  handlers in the element, form and document's scope (with statements),
  DOMContentLoaded and load, through helder.js.dom's bindings (which adopt
  the parsed document). Scripts.test.hx checks a page of all four.

test262 --interp now runs every test as a script, sloppy unless
onlyStrict, noStrict and raw included, and module tests as modules:
30,335 of 32,003 (94.8%); before step 3 it was 27,640 of 29,220 (94.6%),
strict only, no modules. What fails is mostly the runtime's (frozen
built-ins' members, descriptors, Promise's combinators). Not done:

- references for `with`: an assignment resolves its name again after its
  value (`with (o) x = (delete o.x, 2)`), QuickJS's scope_make_ref is not
  ported (about 60 tests);
- a module namespace's properties are accessors, not its exotic object's
  data properties (an uninitialized binding read through
  hasOwnProperty, defineProperty);
- yield* in an async generator over a sync iterator (about 25 tests);
- Annex B: functions in blocks as vars (QuickJS leaves them out too) and
  HTML-like comments in scripts (QuickJS has them; not ported yet);
- scripts run after the whole document is parsed, not as the parser
  reaches them: no document.write, no parser-blocking order with the
  tree half built.

Step 4, the interpreter's side (done; hxmc's part re-measured when its
#248 and #249 land):

- frames in one values stack, each function's deepest operand stack
  computed (after QuickJS's compute_stack_size), frames pooled by call
  depth: no locals, stack, argument arrays or frame object per call;
- interpreted functions called from the loop without lists, built-ins
  through Lib's fixed entries;
- Sites' records at property reads and writes (proxy-backed objects left
  to the runtime);
- global names cached per place: a script's top-level vars are the global
  object's properties, a dictionary no site caches, so its slot is checked
  by the shape and the shape's version (Shape.version, moved when a
  dictionary changes a slot in place), as QuickJS's global variables are
  cells;
- get_length, an integer remainder, a comparison fused with its branch.

Seconds, best of five, the machine shared (load 6):

| | fib(30) | loop | new + methods | arrays | strings | closures |
| --- | --- | --- | --- | --- | --- | --- |
| before step 4 (sloppy globals) | 0.63 | 5.65 | 3.70 | 2.90 | 0.57 | 2.05 |
| after step 4 | 0.23 | 0.99 | 1.18 | 0.98 | 0.14 | 0.44 |
| QuickJS | 0.06 | 0.14 | 0.51 | 0.27 | 0.05 | 0.08 |
| JavaScriptCore without its JIT | 0.07 | 0.65 | 0.44 | 0.39 | 0.07 | 0.17 |

That is 2.3 to 7 times QuickJS. What `sample` shows left is hxmc's: the
loop's stores into an `Array<Dynamic>` (each a write barrier,
`hxmc_barrier_slow`), `Dyn.isOf` behind every type test, boxed floats and
the collector's copying of them, `fmod` in hxmc's libm; the loop's own
dispatch is the rest. hxmc's tagged words (Values of type parameters)
cannot hold the frames today: an `Array<T>`'s elements are always
Dynamic, and every call into helder.js's runtime takes Dynamic.

**For hxmc, the value model where it shows** (`sample` of the
bytecode loop, macOS arm64; the lead deferred it to after the
interpreter, nothing in the interpreter works around it):

- A loop of number arithmetic (`s = s + i % 7`, 80M steps): the loop's
  own code 56% of the samples; `Dyn.isOf` 14% (every `Std.isOfType` and
  `Lib.isNumber` on a Dynamic is a call); `hx_box_float` 7% (a Float stored
  in an `Array<Dynamic>`, the operand stack, is an allocation); the
  collector's forwarding and write barrier 12% (those boxes, stored into
  the stack array); `Seed.numeric` and `modulo` 10%. A number unboxed in a
  Dynamic (NaN-boxing or a tagged word) and the type test inline would
  remove the first three.
- fib(35), calls: growing arrays 29% (`Boxes.arrGrow`, `hx_apush_slow`,
  `grownCap`, `hx_aset_slow`, `storeConv`: a frame's locals and stack made
  by push and grown by stores past their end), `Dyn.isOf` 7%, the frame
  allocated. Sized arrays (`new Array` with a length, no growth) are the
  interpreter's to do in step 4; the store conversion of a boxed Float
  into `Array<Dynamic>` is hxmc's.

### The JIT, left open

Nothing is built. What keeps it possible: bytecode as the one input, its
object opcodes the same `Seed` calls the ahead-of-time frontend emits (so
a function's bytecode maps onto hxmc's IR as compiled TypeScript does),
and `Site` records at each property and call for feedback. Then hxmc's
plan for code made at run time (hxmc's docs/plans/compiler.md, "A JIT
library for interpreters written in Haxe", about 0.5 ms a function, hot
ones only) on the desktops, a WebAssembly module per hot function on the
web, and the interpreter alone on iOS and consoles.

## Decisions

- **One tree, helder.engine.dom**, modelled on the WHATWG DOM spec's names and
  algorithms (as Ladybird and Quaxe do). Engine state lives beside nodes;
  helder.engine.dom keeps only small extras (source offsets, `Element.state`,
  `Document.observer`).
- **Formatting contexts are objects picked by display**, so programs link only
  the ones they create; paged code (Breaks, BreakToken, PagedView, PageMargins)
  is linked only by programs that use PagedView, which the `css-paged` lane
  checks with `nm`.
- **CSS modules for TypeScript and Haxe** (`import s from './card.module.css'`,
  `CssModule.load`): compiled at build time, exactly typed, and unsupported
  CSS is a build error with file:line:col.
- **Targets:** native and wasm32-wasi. Eval only for code that runs inside
  macros (helder.engine.css's parsing half, for compiled sheets).
- **Deterministic screens** (helder.scenario's rules, kept when it was
  archived): a screen's clock, environment and state are its own and
  repeatable: its clock and zone (ScreenContext, os/Now), its locale and
  settings (os/Locale, os/Settings), `Math.random` seeded (os/Seed), the
  machine's files sealed off (os/Seal).
- **No hxmc.unsafe** in parsers of untrusted input (helder.engine.dom, helder.engine.css,
  WOFF/Brotli); hxmc.kernel and hxmc.simd where measured.
- **One layout.** helder.engine.ui's nodes are the engine's boxes (NodeBoxes), laid
  out by its FlexFlow and GridFlow (helder.engine.ui's own Layout, ported to the box
  tree, is gone), held to Taffy's Chrome fixtures through both doors
  (`layout-conformance` for helder.engine.ui's nodes, `box-conformance` for the
  engine's boxes).
- **The app UA sheet** reproduces helder.engine.ui's defaults, so the port changes no
  look: `<text>` is a block (nested runs stay inline), and the window's
  background stays the window's clear colour, not the root's.

## Gates

- `css`: syntax, values (WPT), cascade, selectors, counters, GCPM, interpolation.
- `css-reftests`: WPT CSS2, css-page, css-break, css-fonts and css-values
  reftests, plus noref tests against Chromium goldens, plus print reftests on
  pages; bundled fonts only, one manifest for every OS.
- `dom`: html5lib and WPT tree construction, parse5 differential, XML.
- `flow-differential`: the inline engine against Chromium with Ahem.
- `css-geometry`: the reftests' layouts against Chromium's, box by box; not a
  gate: each pending test's likely cause, the first node off from its parent.
- `layout-conformance`: helder.engine.ui's nodes (NodeBoxes) against Taffy's Chrome fixtures.
- `box-conformance`: the same fixtures through the engine (FlexFlow,
  GridFlow); part of the `css-reftests` whole run.

Any PR touching helder.engine.css, helder.engine.dom or helder.engine.ui runs `css-reftests`
before it's pushed; font or asset changes also run `web`.

## Performance

Interned and shared style groups, a style-sharing cache, property ids, flat
fragments, a layout cache keyed on constraints, break opportunities once per
text, a shaped-word cache, glyph runs shared by layout, paint and PdfWriter.
References: Chromium LayoutNG, Ladybird LibWeb, Servo/Stylo, WeasyPrint, Taffy.

### The perf lane (2026-12-01)

`bun run test perf` (tests/perf/README.md; one page:
`PERF_PAGES=rows bun run test perf`, one phase: `PERF_PHASES=resize`): the
frozen pages of tests/pages in helder's window and in Chromium, the same
script (load, wheel, trackpad, thumb, hover, resize, typing, and wheel and
trackpad with the program busy 50 ms a frame), 3 runs each, medians.
**Budgets:** tests/perf/budgets.json, today's helder numbers with room for
noise, so that a regression fails; **no blank frame on any page, ever**
(budget 0: compositor frames past their tiles, frames showing what is not
laid out). The target is Chromium's. Full run, one M4 Mac at dom 4bdfad9ec,
other agents busy, a 1024 x 768 window at scale 1; main thread ms a frame
are means (helder: its thread's CPU clock; Chromium: CDP's TaskDuration);
RSS: helder's process, Chromium's renderer and GPU process:

| page | load to first frame, ms (helder / Chromium) | RSS after load, MB | RSS at peak | wheel, ms a frame | thumb | hover | resize | longest pause, ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| html-spec | 1,362 / 368 | 785 / 1,253 | 996 / 3,386 | 0.8 / 2.1 | 3.4 / 9.0 | 1.2 / 10.5 | 9.9 / 448 | 322 / 7 |
| kitesurfing | 117 / 168 | 168 / 338 | 258 / 403 | 1.3 / 0.7 | 2.0 / 1.2 | 1.2 / 0.8 | 10.7 / 8.9 | 14 / 1 |
| united-states | 481 / 320 | 253 / 395 | 402 / 578 | 4.2 / 1.0 | 6.6 / 2.3 | 4.5 / 1.5 | 53 / 34 | 56 / 1 |
| ar-main | 243 / 228 | 173 / 355 | 218 / 378 | 0.0 / 0.7 | 0.4 / 0.4 | 1.0 / 0.7 | 17.6 / 4.5 | 23 / 1 |
| zen-221 | 19 / 49 | 95 / 310 | 156 / 339 | 0.6 / 0.4 | 0.4 / 0.4 | 0.1 / 0.5 | 1.6 / 2.2 | 1 / 1 |
| zen-214 | 30 / 86 | 101 / 317 | 143 / 338 | 0.8 / 0.6 | 0.9 / 0.6 | 0.3 / 0.6 | 2.9 / 1.9 | 1 / 0 |
| hacker-news | 38 / 52 | 103 / 310 | 144 / 338 | 0.6 / 0.6 | 0.9 / 0.3 | 0.6 / 0.7 | 3.0 / 1.5 | 2 / 0 |
| mdn-grid | 71 / 107 | 121 / 312 | 162 / 333 | 0.1 / 0.7 | 0.2 / 2.7 | 1.2 / 0.7 | 11.9 / 4.1 | 9 / 3 |
| codeurs | 326 / 80 | 348 / 311 | 426 / 345 | 0.5 / 0.6 | 0.7 / 0.5 | 0.9 / 0.7 | 6.0 / 2.5 | 24 / 0 |
| rows (typing 3.1 / 3.0) | 122 / 83 | 135 / 309 | 212 / 380 | 1.1 / 1.1 | 1.9 / 2.0 | 1.5 / 0.9 | 16.4 / 11.2 | 21 / 3 |

No blank frame on any page, busy phases included, since 6e2b5f5e2
(CompositeFrame.fit): 1,119 in the busy phases over five pages before.
(The HTML Standard's resize is cheap in helder because only what is seen
and a screen past it is laid out again; Chromium lays out all 2.5M px.)
**Where helder is furthest behind, in order:** (1) the collector's pauses
on a long document: 322 ms against Chromium's 7 (the HTML Standard), 56 ms
on United States; (2) load to the first frame: the HTML Standard 3.7
times Chromium's, codeurs 4 times, United States 1.5; (3) resize: Arabic
main page 3.9 times, MDN 2.9, Hacker News 2, United States and rows 1.5;
(4) scrolling and hovering Wikipedia's long articles (a sticky header:
the document layer replayed, not tiled): United States wheel 4.2 against
1.0 ms, thumb 6.6 against 2.3, hover 4.5 against 1.5; (5) codeurs'
memory, the one page over Chromium's (348 against 311 MB after load, 91
MB live for a 2,323 px page). helder is under Chromium's RSS on every
other page, half of it on most.

**Low power** (`PERF_LOW=1`: `taskpolicy -c background`, the efficiency
cores; budgets under `<page>:low`), five pages, helder / Chromium, main
thread ms a frame:

| page | load, ms | wheel | thumb | hover | resize | longest pause, ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| html-spec | 4,649 / 364 | 0.8 / 22.7 | 7.6 / 38.2 | 1.9 / 40.9 | 11.7 / 1,505 | 499 / 860 |
| kitesurfing | 361 / 348 | 3.3 / 2.1 | 4.7 / 3.4 | 2.2 / 2.4 | 24.5 / 31.7 | 26 / 5 |
| zen-221 | 63 / 124 | 1.3 / 1.1 | 1.0 / 1.0 | 0.1 / 1.3 | 5.2 / 5.7 | 5 / 1 |
| rows | 344 / 255 | 2.1 / 3.7 | 3.9 / 8.8 | 1.9 / 4.1 | 37.8 / 56.3 | 36 / 20 |
| codeurs | 962 / 285 | 0.9 / 1.4 | 1.5 / 1.2 | 1.1 / 1.8 | 11.8 / 7.4 | 37 / 2 |

On the efficiency cores helder's frames cost 1.2 to 3.2 times as much,
Chromium's 2.6 to 5 (its many threads clamped too); helder's load suffers
most (3 to 3.4 times: one thread). A stand-in for a weaker CPU only: the
GPU, memory and display are the same (tests/perf/README.md).

**The scroll's RSS on the HTML Standard** (DocumentWindowCheck,
DOCUMENT_MEMORY=1 DOCUMENT_SCROLL=1, medians of 3): at 370e48830 1.56 times
RSS after load (1,183 MB at most, 759 after load), at 1c74d0560 1.46
(1,283; 881). The ratio rose because RSS after load fell 122 MB (the flat
fragment steps); the peak fell 100 MB too. The longest pause rose: 449 ms
against 270 (5 majors against 6; 1,863 against 1,551 ms paused).

**Handed over (2026-12-01), for the next memory and speed work**, each
measured with the lane:
- The compositor, busy program: CompositeFrame.fit holds the compositor
  at its tiles' edge, so on tiled pages (the HTML Standard, Zen Garden) it
  draws 3 frames of its own in the busy phases where it drew 570 blank
  ones; async scrolling there wants tiles rastered ahead
  (Renderer.layerTiles' prefetch: one ring, one tile a frame while moving);
  a direction-weighted prefetch three rings out was tried and cost main
  thread time without bringing frames back. Measure: `wheel-busy`,
  `trackpad-busy`: composited, blank, cpu.
- Collections: App.collectIdle's full collections between turns are the
  majors mid-scroll. Local branch `perf-handover` (worktree
  t3-05220870): majors only after 0.5 s idle, minors after a frame past 3
  MB: the HTML Standard's longest pause 248 -> 0.9 ms (wheel), 218 -> 6.9
  ms (thumb), but RSS at peak 1,048 -> 1,411 MB and the frame-end minors
  cost main thread (Kitesurfing's resize 16 -> 32 ms a frame); keep the
  idle-only major, tune or drop the minor. Measure: longestPause, major,
  rssMB per phase.
- Paint reuse with sticky and fixed boxes (Page.record's `if (!any)`):
  item (4) above; UiPainter.raster's CPU rasters keyed on geometry
  (Backgrounds.paint's no-repeat image Pattern and gradients re-rastered at
  each width; was codeurs' 137 ms resize before the image work).
- Live resize: MacWindow.frameLive gives up after LIVE_WAIT (0.1 s) and
  the last frame shows at the top left beside the window's grey; on
  `perf-handover`, Window.fill gives the layer the window's clear colour
  (untested on screen: a real drag is the case, the lane's resize is
  scripted).

**Memory census of the whole HTML Standard (2026-12-02, hxmc's census,
a full collection before each stage)**: 582 MB live laid out whole. DOM
+98 MB (Element 136 B, Text 96 B a node; the parser's lazy attributes
keep the whole source, so one Element pins it: 30.5 MB here, a known
cost); cascade +2; styles +26 (931 distinct of 341k elements); box tree
+99 (Box 96 B, 657k); layout +327, of which InlineContent's packed
arrays about 170 MB (items 83: 11 slots of 8 bytes an item; pieces 53
and widths 13: one a word) and Fragments' 16 columns about 97 MB (8
bytes a slot). Next memory target: 32-bit slots there, positions and
sizes as Int32 fixed point (1/64 px, Blink's LayoutUnit: Float32's 0.25
px steps past 2M px are too coarse for a long document), Float32 only
for small values (advances, widths within a line), about 120 MB.
Allocation: styling 277 -> 228 MB, building 206 -> 192 MB (id and class
read once an element, CssReads; hints parsed once a text; no attribute
nodes made by matching; no closures in fill), layout 754 MB (native
arrays 446, 1.5M short strings 73, 2.3M arrays 52, closures and their
cells 37, Space objects 23).

**Layout's live memory, a design note (2026-12-02, parked for the
restructure; no code yet)**. *Unbounded first:* paint's glyph runs are
never let go. A text fragment's run is made when it is first drawn
(Fragments.glyphs, from lazyContent) and kept in `runs` for good. On the
HTML Standard laid out whole (574 MB live), scrolling top to bottom a
screen at a time and painting each screen (3,246 screens, 2.6 s) took the
runs made from 6.3k to 312k of 358k, and the live heap from 575 to 780 MB.
It stayed at 776 MB back at the top. That is about 400 B a run once warm
(31-33 MB per 80k runs), plus about 75 MB in the first 600k px that is
not yet broken down (font and glyph caches, likely). The perf lane shows
the same growth after its interactions: the HTML Standard's live heap 665
-> 764 MB, United States 80 -> 164, kitesurfing 31 -> 78. First fix,
cheap and independent of the rest: let go of runs outside a window
around the viewport (they are remade from lazyContent on the next
glyphs()), and bound the made runs.
*Done (dcf5fcb2c and after):*
- The made runs are capped at Fragments.keep, 16,384.
- The "75 MB not broken down" was a long document's paint order made
  over the whole document whenever it was read before a paint set a
  window: about a million steps, kept by both orders' arrays. It now
  takes a window around the viewport (DocumentView.seen).
- PaintOrder's contexts by fragment are a map.
- Scrolled through and back: 575 -> 594 MB, and a second pass adds 0.
- A resize leaked: InlineFonts' lookups by style kept every style a
  restyle swapped out, about 9 MB a resize of the HTML Standard. They
  are now two generations (InlineFonts.restyled), so what isn't asked
  for again is let go at the next restyle.
- Each interaction phase of the perf lane, alone and repeated on the
  HTML Standard (live after a full collection, from 583 MB after load),
  levels off. These are bounded, not leaks:
  - thumb: 622, 633, 635, 635 (paint's paragraphs and runs around
    where the drag ends);
  - hover: 635, 635, 635;
  - resize: 640, 658, 659 (it was 645, 672, 679, 688).
*What the 327 MB of layout is still needed for once lines are built and
painted* (the census above):
- InlineContent, about 170 MB of packed arrays plus 14 MB of objects
  (73k blocks). It is held from three places:
  - the block's `inlineCache` (BlockLines.Built: the content kept for a
    layout at another width, so a resize does not shape again);
  - the block's `lines` (BlockText: hit tests, carets, selection;
    BoxTexts);
  - Fragments' `lazyContent` (a text fragment's run made on first paint).
  Far from the viewport, none of the three is needed until the block
  comes near again, or a hit test, selection or geometry query lands in
  it.
- Fragments' columns, about 97 MB (757k fragments, 16 columns of 8 B).
  The 88k box fragments (about 11 MB) carry the scroll extent, anchors,
  scrollIntoView, positioned and sticky boxes, and every element's
  geometry: keep them all. The 669k line, span and text fragments (about
  86 MB) are paint's and hit testing's only.
- Small change: BoxState 14 MB (block caches, margins), Built 5,
  BlockText 4, InlineBasicStyle 5.5, BoxInline 3.

*Proposal, in steps, each measured like the census:*
1. Runs let go of outside the window (above).
2. A far block's inline layout let go of: its InlineContent, Built and
   BlockText dropped; its block fragment and height kept. It is rebuilt
   on demand at its kept constraints: BlockText already keeps them
   (InlineConstraints, floats' line widths included). Rebuilding the
   content gives the same items and units, so the same lazyItem, start
   and end indices. Requested by paint's glyphs() (its content rebuilt,
   the lines not broken again), a hit test or selection (BlockText
   again), and resize (shaping again, in the idle steps: the whole
   layout after a resize as slow as the first, off the frame). The cost
   is shaping, about 22 µs a block (1.6 s for 73k), so a screen's 50 to
   100 blocks take about 2 ms. Expected: about -190 MB on the HTML
   Standard.
3. Far line, span and text fragments let go of, about -85 MB. Fragments
   are append-only, and ids are kept by caches (Box.cacheFragment,
   BlockText.fragment, Lazy's stops). So:
   - refill in place: a block re-laid at the same constraints makes the
     same fragment sequence, written back into its old id range
     (checked: same count, else appended);
   - or a free list of id ranges. A block's inline subtree is one
     contiguous range when it has no atomic inline reused from a cache
     (the common case).
   Do this after 2, and only if 32-bit columns (fixed point, the census
   note) don't make it unnecessary.
The window is the painted area plus a few screens each way, plus
anything pinned: selection, caret, focus, hover target, find-in-page
match.
*Parked with it:* the box slimming, commit `cabf4af0c` (local, branch
`spec` of the perf worktree; not gated, not pushed). `pseudo` is three
flag bits and `context` is unset where it is the flow's, so a Block
needs no BoxExtra: 124,675 -> 14,212 of them, the HTML Standard laid out
whole 580 -> 568 MB live. Whitespace-only text between blocks already
makes no box (0 on the HTML Standard), and 353,324 of the 353,436 Text
boxes share their parent's style object. Next there:
- a Text box without first, last, extra and state: 96 -> 64 B, about
  11 MB (its 11 leaders' fill and 53 min-content widths moved);
- the DOM against main's slimmed Element (d06219a3e);
- items' kind, level and flags in one slot.
*hxmc's low-latency collector* (#246, `-D hxmc.gc=low-latency`, with
collectIdle a 3 ms majorSlice a turn; the perf lane at 2ad6ec627 against
the copying collector of the same compiler and Chromium, 3 runs):
- the HTML Standard's longest pause while loading 51 -> 16.5 ms, and its
  resize main-thread time a frame p95 44 -> 18 ms;
- load to the first frame 0-8% longer, laid out whole within 1%;
- the interactions' longest pause unchanged (2-8 ms, minor collections);
- peak RSS +8% on the HTML Standard (1,004 -> 1,081 MB) and up to +10%
  on small pages (zen 163 -> 180 MB).
