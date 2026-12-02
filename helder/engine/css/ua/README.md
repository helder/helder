# User agent sheets

- `html.css`, `html-quirks.css`, `html-hints.css`: the HTML Standard's
  Rendering section and print's defaults, written by `ua.mjs`.
  `CssUserAgent` parses them when first asked; `CssUserAgentTheme` has
  them compiled at build time (CssTheme), so that a program styling
  documents with them and compiled sheets alone links no CSS parser.
## Properties of our own, and the rethinks (a design note)

What app trees need that CSS has no property for, each as helder.engine.ui has
it today, so the port maps 1:1. All are `-helder-` properties in the
support table as ours.

- **`-helder-material: none | glass [ regular | clear ]?`**, not
  inherited, initial none, computed as keywords. Today the `<glass>`
  element (Glass.hx), `variant="clear"`. app.css gives `glass {
  -helder-material: glass }` beside its capsule radius. The host
  chooses how it renders: the system's glass where the host has it
  (macOS 26), helder's shader glass on the GPU elsewhere, and a blur
  or a plain tint as the last fallback (PDF and print: the tint over
  the background). Its siblings:
  **`-helder-material-tint: <color>`** (initial transparent, a computed
  colour; today `tint`, its alpha how far) and
  **`-helder-material-spacing: none | <length [0,∞]>`** (initial none,
  an absolute length; today a view's `glassSpacing`, GlassGroup.hx:
  glass inside it nearer than this merge). `interactive` and `active`
  stay attributes: behaviour and window state, not style.
- **`-helder-backdrop: none | auto | sidebar | popover`**, on the root,
  not inherited, computed as a keyword. Today `<Surface backdrop>`
  (UiWindow.hx:55, helder.app.os's WindowBackdrop): the window's material,
  seen through a transparent clear colour. The values say what the
  surface is; the host picks the material, and no platform's name
  (mica, glass, blur) is in CSS:
  - `auto`, the host's standard window material: Liquid Glass on
    macOS 26 and later, under-window vibrancy before; Mica on Windows
    11; KDE's blur; none elsewhere.
  - `sidebar`, the sidebar's: macOS's sidebar vibrancy; Mica Alt on
    Windows, else Mica; KDE's blur.
  - `popover`, a transient surface's: macOS's menu and popover
    material (glass on 26); Acrylic on Windows; KDE's blur.

  Where the host has none, the element's `background-color` alone
  shows. The port maps today's values: blur to popover, mica and
  glass to auto, sidebar to sidebar.
- **`-helder-scrollbar: system | overlay | always`**, inherited, initial
  system, computed as a keyword. Today `<Surface scrollbars>`
  (UiWindow.hx:77-81) choosing `Ui.scrollbarLook` (Plain, MacOverlay,
  MacLegacy) and `Ui.overlayBars`: system follows macOS's setting
  (always shown elsewhere), overlay shows them while scrolling. In app
  trees no bar takes room, as today (Layout reserves no gutter);
  `scrollbar-width` and `scrollbar-color` stay CSS's.
- **`text-overflow: -helder-middle`**, a keyword of our own in CSS's
  property (Overflow 4 has none for it): TextOverflow.Middle, the text's
  start and end with "…" between ("E07-uitzonderingen…ster.xlsx"),
  over the lines `line-clamp` allows.
- **Part shaders: `background-image: paint(<name>)`**, the CSS Painting
  API's function, so no property of our own: Recipe.hx's `draw:
  PartShader.of(shader)` registers the shader under a name, and the
  part's eased states and look reach it as its arguments and custom
  properties, as `paint()` passes them.

The rethinks, as decided:

- **Rings** (`ring*`, composed over `boxShadow`): drop them as
  properties. The port writes each ring as `box-shadow` layers (`0 0
  0 offset offsetColor, 0 0 0 offset+width color`, `inset` for
  ringInset) ahead of the shadow, per state, since it compiles the
  theme's states anyway. Shadows interpolate (CssInterpolate), so rings
  still ease.
- **A shadow's default colour** (`#00000040`, not currentcolor): drop
  it; the port writes the colour where a shadow leaves it out.
- **Sibling-only `zIndex`**: CSS's stacking, as standard; app.css adds
  no `isolation`. The port writes `isolation: isolate` only where an
  app relies on z-index ordering siblings alone: on a node whose
  descendants set z-index, so they stay inside it as today.
- **`order` in paint and hit order**: standard already. Flexbox paints
  in order-modified document order, and hit testing follows paint; the
  engine has to implement that, nothing more.
- **`lineHeightPx` over `lineHeight`**: one `line-height` (a number or
  a length), the effective one per node written by the port. Markup's
  `"normal"` (today inherited, 1.25 at the root) is written as nothing,
  not CSS's `normal` (the font's metrics).
- **A default-valued own field counting as unset** (Rules.keep): drop
  it. The style attribute wins whatever its value.

Others the port keeps as they are: motion and layout animation, window
chrome (`dragRegion`, `titleHit`, `<WindowControls>`), `host="native"`,
`<icon name>` (elements and attributes, not style); safe areas and the
titlebar area are CSS's (`env(safe-area-inset-*)`,
`env(titlebar-area-*)`); `display: block` as a non-growing column
becomes CSS's block in the port only where it lays out alike.
