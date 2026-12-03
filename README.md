# Helder

Native apps on a web engine of their own. Helder is written in Haxe and
compiled ahead of time by [hxmc](https://github.com/benmerckx/hxmc) to native
code for macOS, iOS, Linux, Windows and Android, and to WebAssembly.
TypeScript is a second frontend, compiled the same way. Apps use real HTML,
CSS and web-shaped APIs, with no browser shipped.

[Quickstart](https://helder.build/docs/start/install/) ·
[Docs](https://helder.build/docs/) ·
[Playable examples](https://helder.build/examples/)

**Early preview.** APIs and CLI behavior change between nightlies.

## Try it

In an npm project with Node.js 24:

```sh
npm i -D helder@next typescript@next
```

`src/main.tsx`:

```tsx
import {signal} from 'helder/view'
import {UiWindow} from 'helder/app'

const count = signal(0)

UiWindow.run(
  <div style="display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 24px">
    <span style="font-size: 32px">{count}</span>
    <button onClick={() => count(c => c + 1)}>+1</button>
  </div>,
  {title: 'Counter', width: 320, height: 200}
)
```

```sh
npx helder dev                      # desktop, hot reload on save
npx helder dev --target web         # browser preview
npx helder build --target android   # a debug-signed APK
```

## What's there

- **Engine:**
  - a WHATWG DOM with HTML and XML parsers;
  - CSS: cascade, selectors, flex, grid, tables, floats, positioning, bidi text;
  - its own text stack: OpenType, variable fonts, hyphenation;
  - Canvas 2D on CPU and GPU;
  - paint layers and a compositor;
  - accessibility;
  - paged media to PDF.
- **Conformance:** checked against the standard suites, WPT for CSS and the DOM and test262 for JavaScript.
- **UI:** `helder/view`, a typed framework on signals. CSS modules are typed and compiled at build time.
- **JavaScript:**
  - compiled TypeScript runs on `helder/js`'s runtime;
  - a bytecode interpreter runs `eval`, `<script>` and modules;
  - the DOM bindings are generated from the Haxe classes.
- **Tools:** `helder new`, `dev`, `build`, `run`, `inspect`, `test` and `pack`. `pack` makes APKs and app bundles without an SDK. Devtools speak the Chrome DevTools Protocol, so Chrome and automation tools can attach.
- **Also:**
  - GPU backends: GL/GLES, Metal, D3D11, WebGPU, WebGL2 and the CPU;
  - a 3D scene with glTF and physics;
  - video and audio;
  - image codecs;
  - PDF rendering.

## Principles

- **Web-shaped APIs,** one to one with the web where possible. Small helder APIs only where the web stops: windows, menus, tray, gestures.
- **Linked by use:** a program pays only for the features it touches. The build reports what it linked and why.
- **Two style worlds:** styles are compiled when everything is known at build time, and the full cascade runs when the page is open.
- **No backward compatibility before 1.0.**

## Next

1. **The MVP on `helder/view`:**
   - the remaining paint layers;
   - controls;
   - the top layer;
   - the first web APIs: `fetch`, `crypto.subtle`, `Worker`;
   - devtools over CDP.
2. **Performance:** collector pauses, load time, memory, and hxmc's value model (unboxed numbers, inline type tests).
3. **The platforms, finished:**
   - Windows, Linux, mobile and the web;
   - then custom elements and shadow DOM.
4. **Later:** npm code such as React, by compiling untyped JavaScript ahead of time with guarded type guesses.

## Working on helder

```sh
bun install
bun run test                # unit tests: the local check before a push
gh workflow run ci --ref dom    # everything else runs in CI
```

## License

[MIT](LICENSE). helder.tools.pack's asset catalog and code signing are helder's
own code, written from the formats as
[viraptor/actool](https://github.com/viraptor/actool) (MIT) and
[rcodesign](https://github.com/indygreg/apple-platform-rs) (MPL-2.0, read for
the format only) document them.
