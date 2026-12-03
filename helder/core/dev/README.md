# helder.app.dev

The program side of `helder dev`. A hosted build sends frames and logs
to the dev host. It can patch live literals, or reload the program and
restore its signals.

Use `keep(key, () => initial)` from `helder/app/dev` in TypeScript, or
`helder.core.dev.Keep.keep` in Haxe, for plain data that should survive a
reload. The initializer runs on a first build and when its source
changes. Use a stable key and store numbers, strings, booleans, null,
arrays or plain objects of those.

See [the dev command](../../../helder/tools/cli/README.md) and [the protocol](#the-devtools-protocol).

## The devtools protocol

The devtools protocol is the Chrome DevTools Protocol (CDP): Chrome's
DevTools, Puppeteer, Playwright (`connectOverCDP`) and Google's
chrome-devtools-mcp drive a helder program as they drive Chrome, to find
out why a page fails (its console, its uncaught errors, its requests, its
scripts) and to run it (evaluate, click, type, see). helder's own domains
(`Dev`, `Hot`, `Frame`, `Ui`, `Assets`, `Headless`) are domains beside
CDP's, on the same connections: there is one protocol.

```
program (Agent) ──JSON lines, each a client's (c)──▶ helder dev ◀──WebSocket── clients
program (Agent, DevtoolsServer) ◀────────────── WebSocket ───────────────── clients
```

A program `helder dev` runs speaks it on its dev connection, and `helder
dev` relays it (`helder.tools.cli.Devtools`). A program it does not run
(a release build of the browser) serves it itself where it is built with
`-D helder.devtools` and asked to (`--remote-debugging-port=<port>` or
`HELDER_REMOTE_DEBUGGING_PORT`; helder.web.devtools.DevtoolsServer). The
agent is linked only there: a release build without `helder.devtools` has
none of it.

### Connecting

Chrome's DevTools, to `helder dev` (its HTTP port, 4321 or the next free
one, as its `devtools` line says):

1. `bun run helder dev app/Main.hx` (or a TypeScript entry);
2. in Chrome, `chrome://inspect`, *Configure…*, add `localhost:4321`;
3. the program's windows are listed under *Remote Target*: *inspect*.
   Or open `devtools://devtools/bundled/inspector.html?ws=localhost:4321/devtools/page/<id>`
   with an id from `http://localhost:4321/json/list`.

The Console shows the page's and the program's `console.*` and uncaught
errors (with their scripts' stacks, kept from before DevTools opened), and
evaluates in the page; Network shows each request the engine made (the
document, scripts, modules, style sheets, images, fonts) and its body;
Sources lists the scripts that ran.

To the helder browser (a release build): build it with `-D helder.devtools`
and start it with `--remote-debugging-port=9222` (0: a free port); it says
`DevTools listening on ws://127.0.0.1:9222/devtools/browser/helder`, then
`chrome://inspect` with `localhost:9222` as above. Puppeteer and
Playwright: `puppeteer.connect({browserURL: "http://127.0.0.1:9222"})`,
`chromium.connectOverCDP("http://127.0.0.1:9222")`; chrome-devtools-mcp:
`npx chrome-devtools-mcp --browserUrl http://127.0.0.1:9222`.
tests/devtools/clients.mjs (the devtools-clients lane) drives all three.

### Framing

- **Messages** are CDP's: a request `{id, method, params, sessionId?}`, its
  answer `{id, result}` or `{id, error: {code, message}}`, an event
  `{method, params, sessionId?}`.
- **Endpoints**, as Chrome's: `GET /json/version` (`webSocketDebuggerUrl`:
  the browser's WebSocket, `/devtools/browser/helder`), `GET /json/list`
  (each target: its `webSocketDebuggerUrl`, `/devtools/page/<id>`). A
  connection's messages without a sessionId are its own session's: the
  browser's, or its target's. `Target.attachToTarget` and `setAutoAttach`
  (flat sessions) make sessions of a target on a connection.
- **Targets** are the program's windows (helder.app.ui.UiWindow: type
  `page`, the frame's id the target's); a program of no window is one
  target of its own.
- **Program and `helder dev`**: the TCP connection the program opens to
  `HXMC_DEV`, one message a line, each with `c`, the client's number in
  `helder dev` (0: helder dev itself). The program speaks the protocol
  when started with `HXMC_DEV_PROTOCOL=cdp` and says `Dev.hello
  {program}` first; otherwise (@hxmc/cli's `dev.mjs`) it speaks the older
  `{"type"}` lines (`reload` to it, `saved` and `frame` from it). When the
  connection closes the program goes on, unless it was started with
  `HXMC_DEV_EXIT_WITH_SERVER=1` (the studio's screens), which ends it.
- **The relay**: a client's setup (each `enable`, `Target.setDiscoverTargets`,
  `setAutoAttach`, `attachToTarget`) is sent again to each new build; a
  request in flight when a build ends is answered (-32002); between builds
  a request is answered -32001, a setup `{}`.
- **Unknown methods** are answered `{code: -32601, message: "'X.y' wasn't
  found"}`, as Chrome's, never left waiting, and the program says each one
  once on stderr (`devtools: X.y is not implemented`).
  `HELDER_DEVTOOLS_LOG=1` prints every method asked for.

### Domains

A domain's events flow to the sessions that enabled it (`X.enable`). A
library adds its methods (`Agent.handle("X.y", (params, session) ->
result)`, `Agent.later()` for an answer to come) and asks `Agent.enabled`
before it makes an event: a domain costs nothing until enabled.

| domain | where | what |
| --- | --- | --- |
| `Browser`, `Target` | Agent | `Browser.getVersion`; targets listed, discovered (`targetCreated`, `targetInfoChanged`, `targetDestroyed`), attached (`attachedToTarget`, sessions) |
| `Runtime` | helder.js.eval.Inspector | contexts (`executionContextCreated` per document, a world each `Page.createIsolatedWorld`), `consoleAPICalled` (page scripts' and compiled TypeScript's `console.*`), `exceptionThrown` (uncaught, and rejections nothing handled, with the interpreter's stack frames), `evaluate`, `callFunctionOn` (through the interpreter), `getProperties`, `releaseObject`, `compileScript`, `addBinding`; what was logged and thrown before `enable` sent then |
| `Debugger` | Inspector | `scriptParsed` for every script, module and eval compiled (its `sourceMapURL`), `getScriptSource`. Breakpoints and stepping are later: each Code keeps its statements' places (`positions`, from `line_num`) for them |
| `Log` | Agent | `entryAdded`: helder's warnings (a failed fetch or a 4xx/5xx, `Failed to load resource`), the program's traces, and from `helder dev` the program's output and the builds' errors |
| `Network` | helder.web.devtools.NetworkAgent | each request helder.web's client makes: `requestWillBeSent`, `responseReceived`, `dataReceived`, `loadingFinished`, `loadingFailed`, `getResponseBody` (64 MB kept while enabled) |
| `Page` | helder.app.ui.PageAgent | `getFrameTree`, `navigate` and `reload` (a window that loads pages says how: `PageAgent.hosts`), `frameNavigated`, `domContentEventFired`, `loadEventFired`, `lifecycleEvent`, `captureScreenshot` (the window's next frame, PNG), `getLayoutMetrics`, `createIsolatedWorld`, `addScriptToEvaluateOnNewDocument` |
| `DOM` | helder.js.dom.DomAgent | `getDocument`, `querySelector(All)`, `describeNode`, `resolveNode`, `requestNode`, `getBoxModel`, `getContentQuads`, `scrollIntoViewIfNeeded`, `focus`, `getOuterHTML` (a node's id its backendNodeId too) |
| `Input` | PageAgent | `dispatchMouseEvent`, `dispatchKeyEvent`, `insertText`, through the page's pointer, key and text entry points |
| `Accessibility` | PageAgent | `getFullAXTree`, `getPartialAXTree`: the window's tree (Page.accessTree) by ARIA's roles |
| `Emulation` | PageAgent | answered, not applied yet |
| `Dev` | helder dev, Hot | `Dev.hello` (client to helder dev: `{server, program, entry, target, build}`), `Dev.state` (the keys Hot keeps), `Dev.reload` (helder dev's alone); events to the clients that enable Dev: `connected`, `built`, `buildError`, `reloaded`, `patched`, `exited`, the program's `ready` |

#### Hot (live literals)

| method | params | result |
| --- | --- | --- |
| `Hot.literals` | `{}` | `{literals: [{id, file, line, column, kind, value, base, patched, live}]}`: the slots read so far (helder.view.Literals) |
| `Hot.literals` | `{set: [{id, value} or {id, source}]}` | `{set, stale, unknown}`: patched; `stale` read once, not bound (a patch cannot reach them: helder dev builds); `unknown` not read yet (kept for when they are) |

| notification | from | params |
| --- | --- | --- |
| `Hot.patched` | program | `{ms, ids}`: the first frame presented after a patch (a window's, after its present), ms from the patch |
| `Dev.patched` | CLI | `{ms, frameMs, changedAt, ids}`: a save's literals patched, nothing built; ms from the change seen to that frame |

A literal's id is `<file>:<line>:<column>:<kind>` (kind: color, length,
number, string, text, boolean); `value` is JSON of the slot's type,
`source` the literal as written (quotes and all, or a text's raw run).
Dev builds only (`-D hxmc.dev`): the method exists once a slot is read
(helder/tools/compiler/service/README.md, "Live literals").

#### Frame

| method | params | result |
| --- | --- | --- |
| `Frame.enable` | `{interval?}`: ms between batches, 100 by default (the first tool's) | `{interval, timed}` (`timed`: pauses have their time) |
| `Frame.disable` | `{}` | `{}` (the last batch sent first) |

| notification | params |
| --- | --- |
| `Frame.stats` | `{first, dt, work, gcBytes, gcCollections, gcPauseMs, agentBytes}` |

A batch is columns, one value per frame from frame number `first`: `dt`
the frame's time (ms, from the last frame's end), `work` from the turn's
start to its end (ms: `App`'s loop, `Hot.poll` to `Hot.framed`; the rest of
`dt` is waiting for vsync or the next event), `gcBytes` the bytes allocated
on the GC heap (large objects included), `gcCollections` and `gcPauseMs` the
collections and their pauses (stopping the world included). `agentBytes` is
the agent's own garbage since the last batch (the batch itself, the messages
read), taken out of `gcBytes`. A batch is sent per interval, or per 256
frames. The counters are hxmc.GcStats', natively and on wasm32 alike, kept
by the runtime without its stats on (nothing printed to stderr).

#### Assets

| notification | from | params |
| --- | --- | --- |
| `Assets.changed` | CLI to program | `{key}`: an asset's file changed (helder.app.asset: the program loads it again behind the same handle; no build) |

The method exists in a program that loads assets (helder.app.asset's
`Assets`, in dev builds); without it the notification is ignored. On
the web the page gets `{"type":"asset","key"}` on its WebSocket instead
and hands the key to the module.

#### Ui

| method | params | result |
| --- | --- | --- |
| `Ui.getTree` | `{}` | `{uis: [{width, height, root: node, overlay: node}]}` |
| `Ui.nodesAt` | `{file, line, col?}` | `{nodes: [{id, tag, source, component}]}` |
| `Ui.capture` | `{file}` | `{width, height}`: the first window's frame presented last (Metal's drawable, read back; dev builds, macOS), written to `file` as RGBA8 after its width and height (u32 LE each); null before a frame is presented or elsewhere |

A node is `{id, tag, x, y, width, height, style: {display, direction,
grow, opacity, background, color, fontSize}, text, source, component,
children}`: `x`, `y` in window pixels and the size after the last layout,
colours `#aarrggbb`, `text` a text node's, `source` where markup wrote it
(`{file, line, col, end: {line, col}, offsets: [start, end]}`: its tag,
`<` to its closing `>`, the file's full path, byte offsets, 1-based lines
and columns; null for a node made by code) and `component` the innermost
component mounting it (`{name, call, definition}`, two such spans:
helder.view.Source). `Ui.nodesAt` is the reverse: the nodes made from a
place (a file's full path or the end of one, a line and a column): the
innermost element or component call there, an element's every node (a
For's rows), a component's top ones. `helder inspect --at file:line[:col]`
prints them. An id stays the node's while it is in a tree (not
across a reload). The method exists only in a program with helder.app.ui:
`helder.engine.ui.DevTree`, which each `Ui` registers with (in dev builds), the
last 8 kept; helder.app.dev does not depend on ui.

### The agent

`Agent` (sessions, targets, dispatch, Browser, Target and Log), `Frames`
(the Frame domain) and `GcCounters` (the collector's counters).
`helder.core.dev.Hot` holds the dev connection: it hands the agent each
message but `Dev.reload`, calls `Agent.turn` and `Agent.frame` at each
turn's start and end, and `Agent.dispose` before a reload. Libraries add
their domains under `#if (hxmc.dev || helder.devtools)`: helder.js the
Runtime and Debugger (Builtins.init) and DOM (Dom.adopt), helder.web
Network (Client.request), helder.app Page, Input and Accessibility (each
UiWindow).

### Cost

- **Code**: 27 KB in a console program's dev build (Tally: 258 to 285 KB),
  27 KB in the counter example's (1885 to 1912 KB), 35 KB with ui's tree in
  Boxes (841 to 876 KB). Release builds unchanged, byte for byte (Tally,
  counter, todo).
- **A frame** (`bun run test devtools`, FrameCost): disabled 0.4 ns (two
  checks of a flag), enabled 60 ns and no garbage (two reads of the
  clock, `haxe.Timer.stamp`; the GC counters, five columns), a batch of 6
  frames 1.3 µs and 1.5 KB of the agent's garbage: 17 µs a second at 60
  fps. The
  console fixture's frames read 0 GC bytes while it allocates nothing, and
  4800 in every frame once it allocates 100 small arrays.

### Not yet

The Elements panel (the tree's changes, styles: `DOM`'s and `CSS`'s
rest), `Overlay`, the screencast, breakpoints and stepping, `Profiler`,
`fetch` and `XMLHttpRequest` for page scripts (helder.js has neither yet:
Network shows what the engine and the host fetch), `Emulation` applied,
the agent on the web, node ids kept across reloads.
