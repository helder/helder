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

## MVP: December 8, 2026

`helder new` → TSX with plain HTML and CSS modules → a fast, small,
accessible app with working form controls, on macOS, Windows, Linux and
the web (wasm); `dom` merged into main, released to npm, with a new
minimal site.

In:
1. **Core:** paint layers and the compositor (async scroll, scrollbars,
   momentum); closed-world styles for what apps use (classes, states,
   lists, simple descendant selectors; tables and exotic selectors may
   take the cascade path).
2. **Controls:** button, text input, textarea, checkbox, radio, select,
   with real editing (selection, copy/paste, IME on each platform);
   `dialog` and `popover` in the top layer.
3. **Web APIs for day one:** typed DOM events in TypeScript,
   requestAnimationFrame, matchMedia/prefers-color-scheme,
   ResizeObserver, CSS transitions, the Clipboard API.
4. **Signals as they are; `helder dev` hot reload on the DOM.**
5. **Getting started:** the `helder new` template, `examples/ts-document`,
   todo and counter rebuilt, a README-level guide.
6. **Shipped:** the lanes that matter back on, CI green on every desktop
   and wasm, `dom` merged into main, an npm release (published by the
   user), a minimal site (getting started, the guide, the examples
   running on the web).

Out (after): the package/lib restructure, shadow roots and custom
elements, Web Animations and `@keyframes`, gestures, actions/keymaps,
other platform APIs (file pickers, notifications, `<canvas>` contexts),
React/Preact, the other archived examples, most owed checks,
accessibility bridges beyond macOS, mobile.

Schedule: Dec 1–2 compositor and closed-world lists (dom agent); typed
events, rAF, observers, matchMedia (platform agent). Dec 3–5 controls and
text editing (dom); transitions, clipboard, popover/dialog (platform).
Dec 5–6 `helder dev`, the template, ts-document, todo, the guide. Dec 6–7
Windows/Linux/wasm passes (CI, Docker for Linux), the site. Dec 7 lanes
and CI green, merge. Dec 8 release. If late, cut first: select's
popup (native `<select>` look), IME beyond macOS and web (to CI-checked
basics), the site to one page.

## Next

The goal: a very fast UI kit on top of the DOM, with every platform API web
shaped (ideally one to one with the web's), and clean helder APIs only for
what the web has no shape for. Everything is built in Haxe, with the same
typed DOM there; TypeScript stays an alternative frontend onto it, as now.
A TypeScript user writes `<div>`, CSS,
`addEventListener('pointerdown')`, `element.animate()`; where the web stops
(windows, menus, tray, native look) there is a small helder API, and a
helder API may sit on top of web ones (gestures over Pointer Events).

**How we work:** everything happens on the `dom` branch: agents push to it
directly, no PRs, no waiting on CI; local lanes are the gate, CI once when
`dom` merges into main. Tests are WPT, unit tests and property tests;
benches and tests that lean on the archived programs are archived with
them, not ported. Cleanup is part of every step: what the new shape
makes redundant is deleted, not kept beside it.

1. **Archive the examples and apps first.** `examples/` and `apps/` are
   tagged (`archive/examples`) and removed from `dom`, with the benches,
   goldens and lanes that only exist for them. They are rebuilt only once
   the APIs below have settled, by hand, in the new shape.
2. **HTML everywhere.** Markup's lowercase tags are HTML (`helder.dom`
   elements in one document per window, styled by the cascade;
   `UiWindow.run(<App/>, {title, width, height})` takes them directly,
   `<Surface>` opens further windows);
   capitalised names are components; an HTML tag in JSX links the DOM and
   the cascade by use, as grid and calc() are (#578, #579). There are only
   DOM nodes and components: today's fast nodes become `div`s (and other
   elements) with styles compiled ahead of time; helder.ui's own lowercase
   elements, `view` included, go. One JSX renderer onto `helder.dom`.
   **The document is the window's root:** a window shows its
   `helder.dom` document directly, not as a DocumentNode inside a tree
   of helder.ui Nodes. helder.ui.Node, its tree, its layout and paint
   walks and Ui's node-based hosting go; scrolling, compositing, damage
   and per-element paint layers work on the document's boxes (one paint
   walk). Extra windows, popups and overlays are documents (or top-layer
   elements: `dialog`, `popover`) too. Steps, each leaving the lanes
   green:
   1. what draws itself in a document: a replaced element whose content
      a program paints and hits (scene, sprite, video, a web view),
      DocumentView's replaced content in place of their Nodes;
   2. the node-only programs gone: window checks and benches of ui
      Nodes deleted (owed: restored on the document, later), story,
      scenario and the inspector on the document's elements;
   3. popups, menus and overlays as top-layer elements (`popover`,
      `dialog`);
   4. a window's host on the document, Page (beside Ui until it goes):
      DocumentNode's input, focus, selection and accessibility, the
      viewport's scrolling, frames and paint onto the window's canvas;
      UiWindow and UiEvents on it, story, scenario and the inspector
      after; then its subsystems one at a time: input (DOM
      events, focus, capture, touch-action), scrolling (the viewport
      and scroll containers, momentum, scrollbars, the compositor's
      async scroll), accessibility (DocumentAccess to the bridges),
      paint (one walk over PaintOrder: layers per stacking context and
      scroll container, damage per layer, the compositor fed by them);
   5. DocumentNode folded into Ui; helder.ui.Node, TextNode,
      ImageNode, NodeBoxes, NodePaint, Popup and the node scrollers,
      gestures, motions and key contexts deleted. Done (2026-12-01):
      Page is the window's host, the node world deleted; <Scene>,
      <Sprites> and <video> on ReplacedContent.
3. **The speed bar: on par with GPUI.** A simple document of plain `div`s
   with AOT-compiled styles should perform like GPUI (Zed's UI framework):
   startup, a frame after a change, adding many rows, scrolling, resize,
   memory, binary size. GPUI is a guide to check against as we go, not a
   ported bench suite (`bun run test bench divs`: tests/bench/results/divs.md).
   The DOM is made cheap where its power isn't used, in the profile's
   order: layout and allocations first (fewer boxes for plain text,
   per-box and per-run temporaries, inline layout cached across widths
   past the text's), then closed-world styles (for size and certainty),
   then paint layers per element (a change records its subtree alone):
   1. a literal inline `style` compiled at build time (done: CssInline);
   2. closed-world styles: when an app's styles are all CSS modules (and
      the UA sheet), every rule and class is known at build time, so an
      element's style per state (`:hover`, `:focus`, `:active`...) is
      computed then; at run time only state changes, inheritance, `var()`
      and media/container queries remain. Typed module classes (`s.card`)
      keep the world closed. What opens it (combinators and structural
      selectors, class names from strings, CSS or HTML loaded at run
      time) is compiled to targeted checks or links the full matcher by
      use, and the build reports what each such selector costs.
      Design (2026-11-30), one tree: the window's document is laid out
      and painted by the engine's boxes whether its styles are compiled
      or cascaded. DocumentView and BoxTree take their styles from a
      source (DocumentStyles; BoxTree's part BoxStyles): the cascade's
      (CascadeStyles) or compiled ones (CompiledStyles: HtmlStyles' tag
      defaults, module classes by StyleModule and literal style, per
      state, resolved by `Resolve.of` with CSS's defaults, Resolve.HTML;
      an element styled again when its class, style, hidden or state
      changes, its children where what they inherit changed). The
      run-time cascade is installed only by what opens the world (a
      style string made at run time, `<style>`, `innerHTML`/the parser,
      `createElement` of a name known at run time, a module class
      StyleModule can't hold), which swaps the source on the same
      DocumentView (HtmlOpen.use, DocumentNode.recascade).
      Done (2026-11-30): images, SVG, colour glyphs on a CPU canvas,
      collapsed table borders, WOFF and accname's full names are linked
      by use. The counter is 5.70 MB (4.26 MB wasm); bench divs' load
      lays out in about 8 ms and 1,000 rows add in about 13 ms of
      restyle (the cascade's 20–30). Splicing inserted rows' boxes in
      place of remaking the tree measured slower (33 ms: a flex
      container's relayout over 2,000 cached rows costs more than a
      fresh one), left for the layout pass.
      Pseudo-elements, lists and counters, tables and form controls,
      SVG, descendant selectors and `composes` across files open the
      world for now. Later: the cascade run at build time per (tag,
      classes, state), its winning declarations stored and only
      inheritance and values resolved when the program runs, for full
      CSS fidelity on selectors keyed by tag, class and state;
   3. style sharing for repeated elements (Blink's matched-properties
      cache), static subtrees as templates;
   4. shadow roots as the cascade boundary for components;
   5. `helder.dom`'s Element slimmed as Node was (#580).
4. **Controls.** What browsers have is HTML and CSS: `button`, `input`,
   `textarea`, `select`, checkbox and radio, `dialog`, `details`, with
   `appearance` and real text editing (IME, selection). What browsers
   don't have (data grid, code editor, virtual list, tabs, split panes) is
   a component: a custom element with a shadow root, slots and `part`s,
   styled from outside as the web does.
5. **Web-shaped platform APIs.** One to one with the web where it has a
   shape (typed in Haxe; lib.dom's types in TypeScript), tested against
   WPT's `dom/`, `uievents/`, `pointerevents/` and friends as the CSS side
   is against its reftests:
   - events: EventTarget, Pointer Events (with `touch-action`, pointer
     capture), keyboard, focus, `input`/`beforeinput`, wheel, drag and drop;
   - observers: ResizeObserver, IntersectionObserver, MutationObserver;
     `matchMedia`, `prefers-color-scheme`, `requestAnimationFrame`;
   - motion: CSS transitions and `@keyframes`, the Web Animations API
     (`element.animate`, the document timeline), View Transitions; helder's
     motion clock drives the timeline (deterministic in tests);
   - long lists: `content-visibility: auto` and `contain-intrinsic-size`;
   - Clipboard API, File System Access pickers, Notification, Fullscreen,
     Pointer Lock, Gamepad, Web Audio, `<canvas>` with 2D and WebGPU
     contexts (helder.scene inside a page), `fetch`, storage;
   - accessibility first, right after item 3's first measurements: the
     tree built from HTML semantics and ARIA as the W3C specs define it
     (HTML-AAM's implicit roles, WAI-ARIA 1.2's roles, states and
     properties, accname 1.2's names and descriptions, core-aam's mapping
     to platform APIs), gated by WPT's `accname/`, `wai-aria/` and, where
     it fits, `html-aam/` as a lane. The platform bridges kept from
     helder.ui (AT-SPI, UI Automation, NSAccessibility, Android, iOS:
     `helder.ui.access`) read the new tree, their checks restored from
     `archive/examples` or history; helder.ui's tree model is its internal
     form if it fits, and the scenario and story tests find what they tap
     through it again.
   Outside the web (windows, menus, tray, dock, global shortcuts, native
   blur and vibrancy, multi-window): small helder APIs, designed once.
   Gestures (pinch, pan, swipe) are a helder API over Pointer Events.
**Owed: what the node world's deletion dropped** (2026-12-01), to come
back on the document; the "restore what was dropped" step starts here:

- with the paint layers: the compositor (async scroll on the display's
  rate, the system layers: Core Animation, DirectComposition, Wayland
  subsurfaces, Android's SurfaceControl, the browser's), scrollbars
  (overlay, macOS's look, dragged), momentum and elastic overscroll,
  damage per layer; video's system layers (AVSampleBufferDisplayLayer,
  SurfaceControl, DirectComposition) with them;
- gestures: a small helder API over Pointer Events (tap, pan, pinch,
  long press), `touch-action`; OrbitControls and TransformGizmo over
  `<Scene>` on it;
- motion: transitions and Web Animations (the platform agent's item 5);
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

**Later, to discuss first** (items 6 and 7, and restoring the checks
dropped on `dom`: scenario and story tests, the damage, render-thread and
async-scroll window checks, the controls gallery): how the examples,
the website and the docs are rebuilt, then green CI and the merge into
main.

6. **State and reactivity:** helder's signals stay as they are. Once the
   DOM is good enough, libraries like React or Solid can run on it; for
   that, hot reloading is an API other libraries build on (or are patched
   to use), not something tied to helder's signals.
7. **The getting-started:** `examples/ts-document` (plain TSX, CSS modules
   registered with the window's cascade), then the archived programs
   rebuilt by hand.
8. **Engine gaps by stage** (the gate's pending reasons), one agent
   chipping away: tables (~580), generated content and positioning tails,
   inline and bidi, floats, the rest of paged, SVG.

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
