# Helder Browser

A native, multi-process desktop web browser written in TypeScript/TSX with Helder.

## Features

- **Site isolation & zero-copy GPU rendering** — Browser chrome runs in the parent process (`main.tsx` + `components/`) while web pages run in site-keyed isolated child processes (`engine/SitePool.hx`, `engine/SiteProcess.hx`, `engine/ContentProcess.hx`). Each site process hosts one headless GPU `Device` + `Renderer` and hands frames back over zero-copy shared GPU surfaces (`IOSurface` / `DXGI` / `dma-buf` via `SurfaceView`), backed by a centralized `NetworkService` (shared HTTP cache + cookie jar).
- **Shadow DOM chrome** — Encapsulated browser UI rendered directly into an open `ShadowRoot` with CSS scoping and automatic light/dark system appearance.
- **OS-native inset titlebar** — Native macOS traffic lights integrated into the left side of the tab strip; compact minimize/maximize/close controls on the right on Linux and Windows.
- **In-window crash & hang isolation** — Watchdog hang detection and crash recovery stay contained to the affected tab with a floating overlay (Reload / Open without JS / Dismiss) and full `.txt` diagnostic reports in `bin/crash-reports/`.
- **Desk, Command Bar and Settings** — Bookmarks on the Desk of a new tab, `Cmd/Ctrl + K` for tabs, bookmarks and actions, find in page, per-site data (cleared as a site closes unless kept) and JavaScript toggles in the address bar's popover, and **DevTools** (a built-in CDP inspector over standard Chrome DevTools Protocol WebSockets).

## Run

```bash
bun run browser
```

Or pass an initial URL or local HTML file:

```bash
bun run helder run apps/browser -- https://example.com
bun run helder run apps/browser -- --no-js https://codeurs.be/nl/projecten
```

## Shortcuts

- `Cmd/Ctrl + L` — Focus address bar
- `Cmd/Ctrl + D` — Save the site
- `Cmd/Ctrl + K` — Command Bar
- `Cmd/Ctrl + F` — Find in page
- `Cmd/Ctrl + R` — Reload tab
- `Cmd/Ctrl + T` — New tab
- `Cmd/Ctrl + W` — Close tab
- `Cmd/Ctrl + [` / `]` — Back / Forward
- `Cmd/Ctrl + .` — Stop loading
