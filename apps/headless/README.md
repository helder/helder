# `@helder.build/headless`

Standalone, zero-Chromium precompiled headless HTML/CSS/JS/SVG renderer and CDP server powered by the Helder engine.

- **Zero runtime npm dependencies** — ships a single precompiled native binary per platform.
- **Fast & lightweight** — ~25 MB RSS per worker vs ~400 MB+ for headless Chrome.
- **Deterministic** — pixel-exact PNG/PDF output, accessibility tree extraction, and deterministic `Clock.tick(t)` animation frame export.
- **3-layer API** — zero-config helpers + `@vercel/og`-compatible `ImageResponse`, pooled persistent `Renderer`, and a standalone CDP server (`launchCdp`).

## Installation

```bash
npm install @helder.build/headless
```

On Linux it needs glibc (`node:24-slim`, not Alpine) and no other library. An image without fonts draws with a built-in Inter. Loading `https:` pages needs the system's certificates: `apt-get install ca-certificates`.

### Binary Resolution & Platform Packages

At runtime, `@helder.build/headless` locates the native `helder-headless` binary in this order:

1. Explicit `binaryPath` option or `HELDER_HEADLESS_BIN` environment variable.
2. Optional platform-specific npm package (`optionalDependencies`):
   - `@helder.build/headless-darwin-arm64`
   - `@helder.build/headless-darwin-x64`
   - `@helder.build/headless-linux-x64`
   - `@helder.build/headless-linux-arm64`
   - `@helder.build/headless-win32-x64`
3. Local development binary at `apps/headless/bin/helder-headless` (adjacent to `index.mjs`).

Each platform package is published with `os` and `cpu` fields in its `package.json` containing the precompiled `bin/helder-headless` executable so npm/pnpm/bun automatically installs only the host platform's binary without requiring a Haxe toolchain.

## Quick Start

### Layer 1: Zero-Config Helpers

Top-level helpers share a lazily created persistent worker that automatically `unref()`s when idle so Node/Bun scripts exit cleanly.

```js
import { render, png, pdf, tree, frames } from "@helder.build/headless";

// PNG (HTML string or URL)
const card = await png("<h1>Hello Helder</h1>", { width: 1200, height: 630, scale: 2 });

// PDF
const invoice = await pdf("<h1>Invoice #42</h1>", { format: "A4" });

// Accessibility / layout tree
const snapshot = await tree("https://example.com", { width: 1280, height: 800 });

// Generic render()
const bytes = await render("<div>Hi</div>", { format: "png", width: 800, height: 400 });

// Deterministic 60fps animation frame stream
for await (const frame of frames(animatedHtml, { width: 640, height: 360, fps: 60, count: 60 })) {
  console.log(frame.frame, frame.t, frame.png.length);
}
```

### Drop-in `ImageResponse` (`@vercel/og` / `next/og` compatible)

```js
import { ImageResponse } from "@helder.build/headless";

export function GET() {
  return new ImageResponse(
    {
      type: "div",
      props: {
        style: {
          display: "flex",
          width: 1200,
          height: 630,
          alignItems: "center",
          justifyContent: "center",
          background: "linear-gradient(135deg, #0f172a, #1e293b)",
          color: "#f8fafc",
          fontSize: 64,
          fontWeight: 700
        },
        children: "Hello from Helder"
      }
    },
    { width: 1200, height: 630, scale: 2 }
  );
}
```

### Layer 2: Pooled Persistent `Renderer`

Use `Renderer` for high-throughput servers, multi-worker concurrency, `eval()`, and explicit lifecycle control:

```js
import { Renderer } from "@helder.build/headless";

const renderer = new Renderer({ concurrency: 4 });
try {
  const [a, b] = await Promise.all([
    renderer.png("<h1>Card A</h1>", { width: 1200, height: 630 }),
    renderer.pdf("<h1>Report</h1>", { format: "A4" })
  ]);
  const title = await renderer.eval("<title>Hi</title>", "document.title");
  const stats = await renderer.stats();
  console.log({ renders: stats.renders, heapMb: stats.heapMb, a: a.length, b: b.length, title });
} finally {
  await renderer.close();
}
```

### Layer 3: Standalone CDP Server

Launch a Chrome DevTools Protocol server for Playwright, Puppeteer, or raw CDP clients:

```js
import { launchCdp } from "@helder.build/headless";

const cdp = await launchCdp({ port: 9222 });
console.log("Connect Playwright/Puppeteer to:", cdp.wsUrl);
// ...
await cdp.close();
```

## CLI

```bash
helder-headless png card.html -o card.png --width 1200 --height 630 --scale 2
helder-headless pdf invoice.html -o invoice.pdf --format A4 --landscape
helder-headless tree https://example.com --pretty
helder-headless frames anim.html -o ./out-frames --width 640 --height 360 --fps 60 --count 60
helder-headless cdp --port 9222
```

## Testing & Benchmarks

```bash
# Run SDK & CLI test suite (uses mock worker, plus real native binary when present)
node apps/headless/test.mjs

# Run head-to-head benchmark vs Chrome
node tests/bench/headless.mjs --vs-chrome
```
