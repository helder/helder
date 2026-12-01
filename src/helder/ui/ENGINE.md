# One CSS engine: the plan

helder is growing one CSS engine for apps and documents alike. There is one
tree, helder.dom, and helder.ui becomes the engine that styles, lays out,
paints and handles input for helder.dom documents: an app's screens, an HTML
page in a window, an HTML document printed to PDF. In the end there is no
separate ui Node. Backward compatibility isn't kept; the goal is spec
compliance, measured by web-platform-tests, with apps staying small (DCE)
and fast.

## The pipeline

    helder.dom Document
      → CSS cascade (helder.css): UA sheet, compiled theme sheets, author CSS, inline styles
      → computed styles (typed, interned style groups by property id)
      → box tree (helder.ui.box): display → boxes, anonymous boxes, ::before/::after/::marker, text runs
      → layout per formatting context (helder.ui.flow): block, inline, table, flex, grid; floats; positioned
        into a fragmentainer: a window (endless) or pages (PagedView: @page, margin boxes)
      → fragments (flat struct-of-arrays)
      → paint on a helder.canvas Painter (CPU canvas → PNG, Recorder → PdfWriter;
        helder.ui's DisplayList at the port), hit testing, selection

## Steps

| Step | What | State |
| --- | --- | --- |
| 1 | Size gate: binary sizes with a per-class map | done: the `size` lane (#459), CI-only, per-OS baselines |
| 2 | Style storage: property ids, interned groups, typed reads, impact classes | done (#339; #346 sharing: the HTML Standard styled in 238 ms) |
| 3 | Box tree, block and inline flow, paint, hit testing; the WPT reftest gate | done (#341–#348, #358, #360); flex and grid in the engine (#391, #395), aspect-ratio and grid tracks (#403) |
| 4 | Live styling: rule index, Bloom filter, state, invalidation, compiled sheets, CSS modules | done (#332, #337, #352, #354); unsupported-CSS diagnostics and the support table open |
| 5 | The port: the box tree is the base layer; a `helder.ui.Node` is a box made from code with an immutable typed `Style` (no DOM, no cascade), DOM documents build the same boxes; one tree for selection, hit testing, focus and accessibility | done: 5a (#447–#503: a live document in a window, its benches, exact layout); the box layer (#498–#516: Box off the DOM, typed BoxStyle, paint reuse, `Style`); helder.ui's nodes on it (#542–#548 and the style sweep: NodeBoxes lays them out, EngineText their text; Layout, StyleSheet and Rules, DrawText gone) |
| 6 | Floats, positioning, tables, lists, generated content, containment | done (#349, #351, #355, #363, #366, #414, #417) |
| 7 | Paged media: fragmentation, PagedView, margin boxes, GCPM | done for checkpoint 1 (#375–#442): pages, margin boxes, running heads, cross-references, tables, floats, flex and grid across pages, monolithic overflow |
| 8 | HTML→PDF end to end | done: `helder pdf` and `PagedView.toPdf()`; real text, outline, links, colour fonts, SVG as vectors, deduplicated images |

## Where it stands (2026-11-29)

- **WPT gate (`css-reftests`):** 8,124 of 9,046 pass (main after #581; #582 brings 8,229); box conformance (Taffy) 4,792 of 5,232. WPT's css/ has ~39,450 tests (~25,800 reftests); the gate's 9,046 are the reftests in scope.
- **Values:** 19,924 of 20,206 WPT value rows; interpolation 3,500 of 4,456.
- **Against WeasyPrint** (tests/pdf-docs): 98.5–100% per document with exact metrics (#453), identical page breaks.
- **Documents in a window, against browsers** (tests/bench/results/document.md, measured on one Mac, pages served locally): the HTML Standard loads in 1.9 s (Chromium 1.8, Ladybird 4.2), relayouts at a new width in ~207 ms (Chromium 139, Ladybird 294), and holds 843 MB RSS (Chromium 1,176, Ladybird 2,298). On the ECMAScript spec, War and Peace and Japanese pitch accent helder uses less memory than both browsers; load is faster than both on the first two.
- **Apps:** before the switch, nodes on the box tree were within 1.43× of helder.ui's own layout on every todo/mail operation (most at or under 1.35×), a todo of them alone +15% in size (6.31 MB native); the same screens through the DOM +45% / +53% wasm.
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
the new shape makes redundant is deleted, not kept beside it. **macOS
first:** Windows, Linux, the web (wasm) and mobile are finished on those
platforms later. **Examples, the site and the docs are the user's**, built
once the package is ready; agents don't rebuild them.

**Port first:** what the node world's deletion (dcf44ac1a) took comes
back from main, ported onto the document, not re-derived.

**Platform layout:**
- `helder.os.<platform>` is the raw OS: windows, events, input-method
  sources (MacWindow's text view, windows/Tsf, wayland/WaylandTextInput,
  android/TextInput, the browser's textarea), fling physics (os/Glide,
  android/Fling).
- `helder.os.Window` is the one seam Page talks to: text through
  `textInput(on, caret, surrounding text, selection, kind)` with
  TextEditing, TextReplace and TextSelect back; scrolling through Scroll
  events with their phase and momentum. No platform `#if` in Page,
  helder.dom or helder.css.
- UI behaviour that differs per platform and needs the engine is in
  `helder.ui.<area>.<platform>`, as `ui/access/*` is: a neutral type in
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
  capitalised names components, one JSX renderer onto helder.dom;
  helder.ui's own elements (`view` included) gone. An HTML tag's UA rules
  and what they need (tables, markers, controls) are linked by the code
  that creates the tag.
- **The document is the window's root:** `UiWindow.run(<App/>, …)` shows
  its document through Page (input as DOM events, focus, the viewport's
  scrolling, paint onto the window's canvas). helder.ui.Node and its
  tree, layout, paint, scrollers, popups, glass, gestures, motions and
  actions are deleted (owed list below). `<Scene>`, `<Sprites>` (a
  `<canvas>` whose ReplacedContent a program draws) and HTML's `<video>`.
- **Styles:** literal `style="…"` compiled at build time (CssInline).
  Closed-world styles, one tree: DocumentView and BoxTree take their
  styles from a source, the cascade's (CascadeStyles) or compiled ones
  (CompiledStyles: tag defaults, module classes and literal style per
  state, resolved by `Resolve.of`; an element restyled when its class,
  style, hidden or state changes). What opens the world (a run-time style
  string, `<style>`, `innerHTML`/the parser, `createElement` of a run-time
  name, a module class StyleModule can't hold) swaps the source on the
  same view. Images, SVG, WOFF, colour glyphs and accname's full names
  linked by use.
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
   (helder.ui.layers: CompositeFrame, ScrollMirror, Compositor) on Page,
   overlay thumbs that fade, dragged, glides (Glide, main's ScrollGlide)
   and main's Trackpad ported (helder.ui.scroll: Scroller and ScrollHost,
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
   - **Landed (2026-12-01), helder.ui.World:** the engine marks what
     decides the link on its functions, `@:world.links("table layout")`
     (TableFlow.use, ListCounters.use, DocumentView.useCounters,
     useImages, the controls' attach: text editing, select, checkbox and radio, HtmlStyles.details, HtmlOpen.use) and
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
     rule index is HtmlStyles (CssModule's classes in order, their
     states as Style variants, classes under classes as checks up the
     ancestors), its per-(tag, classes, style) Styles and Resolve's per
     state the cache; tables (Resolve's HTML table kinds), list items
     (ListCounters) and controls' looks are closed-world features. Next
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
   helder.css's `scope.json` already lists every property of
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
     fail to compile for the closed world (StyleModule's "a style has no
     property box-sizing" is a bug, not a limit).
   - **The support table, generated:** per spec module and property, its
     status and its WPT results (reftests and value tests mapped to the
     properties they test by spec directory and `<link rel=help>`), as
     `src/helder/css/SUPPORT.md`, regenerated by the css lane; a feature
     marked supported must have passing WPT cases.
   - Then the question "does Tailwind work?" is answered by compiling
     its output: the diagnostics are the list.
7. Engine gaps by the gate's pending reasons (tables, generated content
   and positioning tails, inline and bidi, floats, paged, SVG).

### After that

- **The rest of the closed world** on the World API: the full cascade
  run at build time into the rule index (pseudo-elements, structural
  and sibling selectors as targeted checks, `composes` across files),
  only inheritance and values resolved when the program runs; style
  sharing and static subtrees as templates; shadow roots as the cascade
  boundary; helder.dom's Element slimmed as Node was (#580).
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
- **Hot reload as an API** other libraries build on (signals stay as they
  are; React, Preact or Solid on the DOM later).
- **Packages restructured** into a few Haxe libraries inside the one npm
  package, each its own classpath and manifest, linked by what a program
  imports: core (math, async, codecs), engine (dom, css, text, layout,
  paint), pdf, os, gfx, ui (ui, view, web), scene (with physics and
  sprites; 3D opt in), dev, and the host-side tools.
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
  sit above the rest by z-index meanwhile, not centred;

- with the paint layers: the compositor (async scroll on the display's
  rate, the system layers: Core Animation, DirectComposition, Wayland
  subsurfaces, Android's SurfaceControl, the browser's), scrollbars
  (overlay, macOS's look, dragged), momentum and elastic overscroll,
  damage per layer; video's system layers (AVSampleBufferDisplayLayer,
  SurfaceControl, DirectComposition) with them;
- gestures: a small helder API over Pointer Events (tap, pan, pinch,
  long press), `touch-action`; OrbitControls and TransformGizmo over
  `<Scene>` on it;
- motion: the Web Animations API (element.getAnimations(), CSSAnimation;
  CSS transitions are in, both worlds: helder.ui.box.Transitions,
  CompiledTransitions; CSS animations in the cascade's, helder.ui.box.Animations,
  a closed world's owed); ResizeObserver's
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
- long documents laid out in slices on Page (the document-window lane,
  bench document against Chromium);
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

## Decisions

- **One tree, helder.dom**, modelled on the WHATWG DOM spec's names and
  algorithms (as Ladybird and Quaxe do). Engine state lives beside nodes;
  helder.dom keeps only small extras (source offsets, `Element.state`,
  `Document.observer`).
- **Formatting contexts are objects picked by display**, so programs link only
  the ones they create; paged code (Breaks, BreakToken, PagedView, PageMargins)
  is linked only by programs that use PagedView, which the `css-paged` lane
  checks with `nm`.
- **CSS modules for TypeScript and Haxe** (`import s from './card.module.css'`,
  `CssModule.load`): compiled at build time, exactly typed, and unsupported
  CSS is a build error with file:line:col.
- **Targets:** native and wasm32-wasi. Eval only for code that runs inside
  macros (helder.css's parsing half, for compiled sheets).
- **No hxmc.unsafe** in parsers of untrusted input (helder.dom, helder.css,
  WOFF/Brotli); hxmc.kernel and hxmc.simd where measured.
- **One layout.** helder.ui's nodes are the engine's boxes (NodeBoxes), laid
  out by its FlexFlow and GridFlow (helder.ui's own Layout, ported to the box
  tree, is gone), held to Taffy's Chrome fixtures through both doors
  (`layout-conformance` for helder.ui's nodes, `box-conformance` for the
  engine's boxes).
- **The app UA sheet** reproduces helder.ui's defaults, so the port changes no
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
- `layout-conformance`: helder.ui's nodes (NodeBoxes) against Taffy's Chrome fixtures.
- `box-conformance`: the same fixtures through the engine (FlexFlow,
  GridFlow); part of the `css-reftests` whole run.

Any PR touching helder.css, helder.dom or helder.ui runs `css-reftests`
before it's pushed; font or asset changes also run `web`.

## Performance

Interned and shared style groups, a style-sharing cache, property ids, flat
fragments, a layout cache keyed on constraints, break opportunities once per
text, a shaped-word cache, glyph runs shared by layout, paint and PdfWriter.
References: Chromium LayoutNG, Ladybird LibWeb, Servo/Stylo, WeasyPrint, Taffy.
