# Helder

Build apps and games with TypeScript or Haxe. Helder compiles to native code for
Windows, macOS, Linux, Android and iOS, and to WebAssembly for the web. The
toolkit includes a GPU-rendered UI, signals, 2D and 3D graphics, and a CLI that
builds, runs and packages your project. It uses [hxmc](https://github.com/benmerckx/hxmc)
as its compiler backend.

[Quickstart](https://helder.build/docs/start/install/) ·
[Docs](https://helder.build/docs/) ·
[Playable examples](https://helder.build/examples/) ·
[Helder Studio](https://helder.build/studio/)

**Early preview.** Expect APIs and CLI behavior to change between nightlies.

## Try it locally

In an npm project with Node.js 24, install Helder and the TypeScript checker:

```sh
npm i -D helder@next typescript@next
```

Save this counter as `src/main.tsx`:

```tsx
import {signal} from 'helder/app';
import {UiWindow, Surface} from 'helder/app';

const count = signal(0)

UiWindow.run(
  <Surface title='Counter' width={320} height={200}>
    <view flexGrow={1} alignItems='center' justifyContent='center' rowGap={12}>
      <text fontSize={32}>{count}</text>
      <button padding='8 16' onPress={() => count(c => c + 1)}>+1</button>
    </view>
  </Surface>
)
```

```sh
npx helder dev                          # desktop, with reload on save
npx helder dev --target web             # browser preview
npx helder build --target android       # package a debug-signed APK
```

See [TypeScript compatibility](https://helder.build/docs/start/typescript/)
for language features and project settings, and the
[publishing guide](https://helder.build/docs/ship/publishing/) for previews,
hosted web releases and store uploads.

## Packages

Libraries under `src/<library>/helder/<name>` (core, web, gfx, engine,
app, pdf, js; each target's code in `helder/platform/<target>`), the tools
under `helder/tools/<name>`, scene's under `helder/scene/<name>`, each
package with its own README:

| | |
| --- | --- |
| [os](helder/app/os/README.md) | windows, input, the app loop, audio, on every platform |
| [gfx](helder/gfx/README.md), [math](helder/core/math/README.md) | a GPU API over GL/GLES, Metal, D3D11, WebGPU, WebGL2 and the CPU; shaders in Haxe and TypeScript; the vectors, matrices and quaternions they share |
| [view](helder/app/view/README.md) | signals and markup, compiled to direct calls |
| [ui](helder/engine/ui/README.md) | CSS layout, text input, accessibility, keymaps, scrolling, drawn on gfx |
| [text](helder/engine/text/README.md) | fonts, shaping, bidi and layout in Haxe; the platform's text where asked |
| [image](helder/web/image/README.md), [canvas](helder/engine/canvas/README.md), [pdf](helder/pdf/README.md) | image codecs, 2D drawing, PDF rendering |
| [media](helder/web/media/README.md) | MP4 and Matroska read in Haxe, exact seeking, the playback clock |
| [scene](helder/scene/README.md), [physics](helder/scene/physics/README.md), [sprite](helder/scene/sprite/README.md) | 3D (glTF, PBR, shadows, post effects), rigid bodies, 2D sprites |
| [asset](helder/app/asset/README.md) | files checked at compile time, bundled by use, hot reloaded |
| [async](helder/core/async/README.md), [jobs](helder/core/jobs/README.md) | coroutines, sockets, HTTP and WebSocket; work on other threads |
| [parallel](helder/scene/parallel/README.md) | one body over many items, as SIMD lanes, across threads (and, next, the GPU) |
| [cli](helder/tools/cli/README.md), [pack](helder/tools/pack/README.md), [test](helder/tools/test/README.md) | the `helder` command, APKs and app bundles without an SDK, tests |
| [headless](helder/tools/headless/README.md) | scripted runs and snapshots |
| [dev](helder/core/dev/README.md) | live reload, preserved state, logs and inspection |
| [typescript](helder/tools/tsc/README.md), [compiler](helder/tools/compiler/README.md) | TypeScript and Haxe builds |
| [native](helder/js/README.md) | native calls and compile-time target checks from TypeScript |

## Working on helder

```sh
bun install
bun run test              # the lanes that need no GPU, display or browser (bun run test help: all)
bun run helder test       # the *.test.hx files
bun run helder examples/counter/Counter.hx   # an example, live
```

`examples/` has a program per folder, `apps/` whole apps, `docs/` the guide's
pages and `site/` the examples' site. An agent can check its own work
without a display: `helder run --headless` with a script, a snapshot and
the node tree ([cli](helder/tools/cli/README.md), "Headless runs").

## Roadmap

**Lately**: [video](helder/web/media/README.md) on every platform; layers
on macOS, iOS, Android, Windows, Wayland and the web, with Liquid Glass;
[software rendering](helder/gfx/README.md#on-the-cpu) for drawing,
compute and windows; [windows of any shape](docs/apps/windows.md),
with transparent backgrounds, click-through, backdrops, borderless and
on-top modes, taskbar control and work areas; [files](helder/app/os/README.md#dialogs-file-types-the-files-the-system-opens),
from folder grids to trash, thumbnails and dragging out of the viewer.

### Now

- **Software rendering:** TypeScript shaders and per-pixel speed at 1024×768.
- **Time tracker:** an example along the screen's edge, inside the work
  area, scrolling through days. Hairline hours, a stroke per project and
  ticks for switches and activity. An OS service reads the frontmost app
  and window, idle time and input counts, with the system's permission.

### Next

- **Packages:** push notifications, Game Center and Play Games, ads and
  analytics, with no Xcode or Android SDK needed.
- **Games:** more physics (mesh and convex colliders, layers, triggers,
  contact events, stable stacks), animation state machines and tweens,
  3D audio, richer particles, tilemaps and 2D physics, pathfinding, saves,
  ETC2 and KTX2 textures, and a profiler.
- **Parallel:** one function over a range or buffers, compiled to SIMD
  across jobs and GPU compute, picked per call. Workgroup memory and
  subgroups in `compute()`, with particles, cloth and soft bodies first.
- **helder.run:** `helder share --watch` sends each rebuild to the same
  address and open pages reload in place. Sharing again keeps the link.
- **Later:** decals, volumetric fog, a lightmap baker, soft bodies,
  multiplayer, Vulkan on Android and Linux, and io_uring for files and
  sockets on Linux.

## License

[MIT](LICENSE). helder.tools.pack's asset catalog and code signing are helder's own
code, written from the formats as
[viraptor/actool](https://github.com/viraptor/actool) (MIT) and
[rcodesign](https://github.com/indygreg/apple-platform-rs) (MPL-2.0, read
for the format only) document them.
