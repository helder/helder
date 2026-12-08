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

## Sandbox

A content process shuts itself in before it reads its first message (`engine/Sandbox.hx`). It reads the system's libraries and fonts, writes in its own frame directory, and reaches nothing else: no user files, programs or sockets. What a page needs is asked of the browser over the pipe, and the browser checks each message (`engine/Untrusted.hx`) against the site the process is locked to (`SiteProcess.siteKey`, scheme and eTLD+1).

- **Network**: `fetch`, XHR, `EventSource` and `WebSocket` are made by the browser (`engine/PageNet.hx`). Cookies are added there, `HttpOnly` ones never reach the process, and another origin's answer is passed on only where CORS allows it.
- **Storage**: `localStorage` (`engine/LocalStores.hx`) and IndexedDB (`engine/IdbServer.hx`) live in the browser process, for the process's own site alone.
- **DevTools**: no port is open until a tab's DevTools are. The browser then serves them at an address with a random token in it (`engine/DevtoolsRelay.hx`).

How, on each system:

| | Confined by | Left open |
| --- | --- | --- |
| macOS | Seatbelt, `(deny default)` | The GPU's drivers, Metal's compiler service and `dirhelper`. No shader cache on disk: the spare process compiles its shaders before it is needed |
| Linux | Landlock and seccomp | The GPU's devices. Without Landlock (kernels before 5.13, or built without it) files stay open |
| Windows | A restricted token at low integrity, in a job | Sockets: a token does not stop them. Without a GPU under the restricted token it falls back to low integrity alone, then to the job alone |

A frame's `IOSurface` id or DXGI handle is one any process can look up, so a process taken over could see other tabs' frames.

`TabState.sandbox` says how a tab is confined. `node tests/browser/sandbox.mjs <browser>` tries what a confined process can reach.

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
