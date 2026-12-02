# helder.app.view

Signals and JSX-like markup for Haxe and TypeScript, on every target:
a reactive graph based on Solid 2 (helder.app.view.graph) and markup
literals compiled to direct calls on a renderer, with no virtual DOM.
`helder.ui` renders it into its nodes, drawn or native.

```haxe
import helder.app.view.*;
import helder.app.view.Flow.*;
import helder.app.view.graph.Graph.*;
import helder.app.view.graph.Signal;

function Checkbox(props:{checked:Signal<Bool>, label:String})
	return <button role="checkbox" aria-checked={props.checked} onPress={() -> props.checked(c -> !c)}>
		<Show when={props.checked()}><icon name="check"/></Show>
	</button>;

function main() {
	var items = signal(["a", "b"]);
	Render.render(<view>
		<Checkbox checked={signal(false)} label="Remember"/>
		<For each={items}>{i -> <text>{i}</text>}</For>
	</view>, root);
}
```

The same in TypeScript (TSX), but for `const` and `=>`: helder.js
compiles TSX through the same planner (helder.markup), its declarations
(`helder/app`'s) generated from these classes' types (what is marked
`@:typescript`: helder.tools.tsc.api.Libraries).

## Signals

`helder.app.view.graph.Graph`: `signal(v)` (called to read, `count()`, tracked
in a computation; with a value to write, `count(5)`; with a function to
update, `count(c -> c + 1)`; `peek()` reads untracked; a signal never
holds a function, `signal(fn)` is a value derived from what fn reads that
can be written: the write or the update is chosen by the argument's static
type, and a Dynamic that is a function at run time, written, is an error, as
is a derived signal of a function, `signal(() -> fn)`), `memo(fn)` (derived, lazy, its readers marked only when
its value differs), `effect(compute, apply)` (compute runs now and when
what it read changes, apply after the commit with its value),
`renderEffect` (the same, its apply in the render phase: what renderers
bind), `flush()` and `flush(fn)`, `untrack`, `root`, `onCleanup`,
`onSettled` (once the commit has landed: the nodes in the tree),
`getOwner` and `runWithOwner`, contexts (`context`, `provide`, `use`,
`setContext`), `isPending` and `latest`. Writes are deferred: a write
lands at the next flush, reads seeing the committed value until then,
`count(c -> c + 1)` twice adds two. helder's loop flushes at the end of
each event and frame (App.run, UiWindow, a page's listeners, a native
control's callbacks) and at the end of a turn of helder.core.async's loop;
`Render.render` at the top flushes before it returns; elsewhere (a test)
`flush()`. A write inside a computation (a component's body, a memo, an
effect's compute) is an error, unless the signal is made with
`ownedWrite`. Signals belong to no owner: they live in any object graph
(a game's state), computations in the ownership tree, disposed with their
owner and before they run again. A steady write and flush through a memo
to an effect allocates nothing (tests/view/graph/Alloc.test.hx).

`Read<T>` is a prop that reads: a constant, a signal, a memo or a
function, each read by calling it (`props.step()`).

## Markup

Built by helder's CLI (`helder build`, `run`, `test`, `dev`: helder's
compiler), markup compiles in any function, a module-level one too
(`function Label(props:{text:String}):View return <span>{props.text}</span>;`).
Built by plain `haxe`, a class that `implements Markup` has its literals
compiled (one alone: `View.view(<...>)`). A literal's value is a `View`: its holes (`{expr}`
children and attribute values) are evaluated where the literal is; mounting
it makes its nodes, each time it is mounted.

- Lowercase names are the renderer's elements (ui's: helder.app.view.Vocabulary,
  helder's own and HTML's names that mean something, `<button>`, `<h2>`,
  `<nav>`; their attributes camel as React Native writes them, CSS's names
  for the style, ARIA's as HTML writes them; another name or spelling an
  error naming the one meant); capitalized or dotted names
  are components, `Name(props)`, called once when mounted, untracked, in an
  owner of their own; props are one object. Haxe checks the props: a wrong
  type or an unknown prop is an error at the attribute. Content is the
  `children` prop, a `View` (a function alone, for a component whose
  children are one: For's row).
- Attributes: `name="text"`, `name={expr}`, `name` (true), `{...object}`;
  `on...` are listeners (one may take no event: `onPress={() -> ...}`),
  `ref={n -> ...}` gets the node (typed by the element: ui's image an
  `ImageNode`), `key` is ignored, `style` is the renderer's style.
- Listeners are typed by the renderer's events (`@:events`, "Renderers"
  below): ui's `onPress` gives a `helder.app.ui.Event`, `onPan` a `Pan`, the
  DOM's `onKeyDown` a `js.html.KeyboardEvent`, a scene node's `onTap` a
  `SceneEvent`; a neutral element's are ui's in every renderer. A handler
  takes that event or none; an untyped parameter is typed as it
  (`onInput={e -> name(e.text)}`: a String written); another type, a value
  of no static type (Dynamic) or an event the renderer does not declare is
  an error at the attribute:
  `markup: onPress's handler takes a String, but a neutral element (its
  events ui's, helder.app.ui.view.NodeEvents) gives onPress a helder.app.ui.Event:
  a function of a helder.app.ui.Event or of none (helder.app.ui.Event -> Void, or
  Void -> Void)`. An agnostic literal's own elements (not neutral: `<div>`
  in a plain `View`) have no renderer to check against: their handlers
  only need to be functions of one argument or none.
- As in Solid, a hole or attribute that may read (a call, a field read
  through a getter: `{count()}`, `{user().name}`) is bound, its expression
  run again when what it read changes; a constant, a local or a plain
  field is evaluated once, where the literal is (`{count}`, a node itself,
  is bound by the runtime). A component's prop of type `Read<T>` is bound
  the same way (given as a function of its expression, read where the
  component uses it); a prop of another type is evaluated once. Text
  follows JSX's whitespace rule; a run of text and text holes is one text
  node.
- helder's builds read the code in a literal's braces as code, as JSX does
  (`-D hxmc.markup-braces`, the CLI's default): `<Rows when={i < n}
  render={i -> <Card/>}/>`; a `{` in text is written `&lbrace;`. Without
  it (plain `haxe`, `-D helder.markup-stock`) Haxe's lexer ends a literal
  at its root's `/>` only while it is in the root's opening tag, which any
  `<` in an attribute leaves: such a root is closed by its closing tag.
- Control flow (`helder.app.view.Flow`, Solid 2's): `For` (its row a child
  function given the item as a Read: keyed by the item, rows kept and
  moved; `keyed={false}`, a row per index, its Read what is there),
  `Repeat` (a row per number), `Show`, `Switch` and `Match` (`when`
  truthy: not null and not false; Show's child a function of one, given
  when's value as a Read: `<Show when={user()}>{u -> <text>{u().name}</text>}</Show>`),
  `Provider`, `Errored`, `Loading`.

## The graph

One node type underneath, three roles: a signal holds a value, a memo
derives one lazily when read and stale, an effect computes in the graph
and applies after the commit. Each node's value has a status beside it:
ready, pending (its previous value still there) or errored. Status
propagates like a value: a memo reading a pending node is pending.
Reading a pending value in a tracked computation stops it there (the
one exception the runtime uses, internally); `peek()` never throws.

### Holds

The rules are Solid 2's async fundamentals (its
`packages/signals/docs/RULES-FUNDAMENTALS.md`, F-1 to F-12): the screen
is whole (F-1); a change that needs async to be shown is held, the
screen keeping what it showed (F-2); only render effects are readers,
and one holds only while it is the display (F-3); an armed `<Loading>`
catches what is pending under it (F-4), a disarmed one forwards (F-5);
`latest` and `isPending` read ahead of a hold and never hold it (F-6),
nothing else reveals ahead (F-7); a first load is loading, not pending
(F-9); a write is visible at its flush, to every channel (F-10); an
error sends a boundary to its fallback, pending is not an error (F-12).
F-11 (optimistic values) comes with actions, later.

The mechanism is helder's: a flush is a transaction over the nodes its
writes reach. Each node keeps its committed value (the screen's, and
what untracked reads see) and, while a transaction holds it, a staged
one beside it. A render effect that reads a value not ready, with no
armed boundary above it, parks the transaction: its stagings stay
staged, no apply runs. A computation that reads a node another parked
transaction holds joins it, so the two land as one; transactions over
disjoint nodes stay independent. Once nothing it renders waits, the
transaction commits: every staging becomes the committed value and the
applies run in one frame, render effects first. Once it parked on an
answer a render effect waited on, the transaction waits for that answer
even if nothing reads it any more (the render effect moved off it in a
later flush); one asked and moved off in the same flush, a later ask of
the same computation and one a boundary caught hold nothing, as Solid
2.0.4 does (tests/view/graph/solid-oracle.mjs runs these cases against
the package).

### Async work

An async computation returns an `Awaitable<T>`, the core's whole
contract with async work, so the core needs no loop:

```haxe
interface Awaitable<T> {
  function onAnswer(value:T->Void, error:Dynamic->Void):Void; // once
  function cancel():Void; // superseded, or its owner disposed
}
```

helder.core.async's tasks, helder.app.asset's loads and TypeScript's promises
are all Awaitables. `task(coroutine)` starts a helder.core.async task now,
inside the computation, so its reads up to the first suspension are
tracked. A superseded run is cancelled, its task tree with it: the work
stops, not only its result.

### Effects in two halves

All `compute` halves of a commit run before any `apply`, so side
effects see a complete graph. `apply` runs every time `compute` does
(put a memo in front to skip unchanged values) and may return a
cleanup. Renderers' bindings are effects with the renderer's `apply`:
the graph never touches nodes outside one.

### Ownership

Computations made while another runs belong to it and are disposed
before it runs again. `root(fn)` made inside an owner is owned by it,
`runWithOwner(null, fn)` detaches. Disposal unwinds children first,
later cleanups before earlier ones. An async run's task is a child of
its node.

## Values not ready yet

As Solid 2 has it: an async memo (one whose function returns an
Awaitable: `memo(task(() -> ...))`, helder.app.asset's `Asset`) is pending
until its answer lands, a status of the node, not an exception on each
read. A render effect that reads a pending value under an armed
`<Loading>` shows its fallback; with none above it, the change that made
it pending is held: the screen keeps what it showed until the value lands
(no torn frames).

```haxe
<Loading fallback={<text>loading</text>}>
  <image src={icon}/>                       // an Asset bound as a value
  <text>{intro.read().toString()}</text>
  <Card/>                                   // reads an asset while it is made
</Loading>
```

- `<Loading fallback>` shows its fallback while what its children read on
  their first load is pending, then its children. Its children are made
  once: what reads a pending value waits inside the graph, their nodes
  taken out while the fallback shows and put back after. Once it has shown
  them it keeps them: a later change (a reload) is held until it lands,
  with no fallback between. Boundaries nest: the nearest armed one waits.
- A component whose body reads a value not ready is made once it is ready
  (a region waiting for that value, under the boundary above).
- `isPending(() -> expr)`: whether a value `expr` reads has a new one on
  its way (a held change, a reload in flight); false on a first load (the
  fallback says that one). `latest(fn)` reads ahead of the hold.
- A failure (an asset that did not load) is an error: an `<Errored>` above
  shows its fallback, `reset` tries again.

Each literal compiles to straight-line code: the elements made by tag,
put in their parents, their static attributes set as they are, holes
through the runtime (which binds the reactive ones), static text joined at
compile time. Nothing walks a template at run time.

## Renderers in markup

No defines: a literal's renderer comes from where it is, react-three-fiber's
`<Canvas>` model. helder.app.view knows no renderer by name; a renderer package
declares its own with types and metadata the macro reads:

- **Nodes**: a node class names its renderer, `@:rendered(helder.app.ui.view.NodeRenderer)`
  on `helder.app.ui.Node` (subclasses inherit it). `Render.render(content,
  parent)` and `insert` pick the renderer from the parent's type; a type
  with no `@:rendered` is matched against the renderers reached so far,
  else an error naming it. A renderer may give an entry of its own for node
  types it cannot mark (`DomRenderer.render`: `Render.renderAs`).
- **Pinned views**: `helder.app.view.ViewOf<R>` (an abstract over `View`, `R` the
  renderer's class) is a View of R's markup; packages name theirs
  (`helder.app.ui.view.UiView`, `helder.scene.view.SceneView`).
- **Boundary tags** are ordinary components: their `children` prop typed
  `ViewOf<S>` makes their content S's markup, their return type (`ViewOf<R>`,
  or R's node type) the renderer whose markup they go in. `<Scene>` is
  `(props:{?camera:..., ?children:SceneView}):helder.app.ui.Node`: a ui node
  whose children are scene nodes. They mount their children with
  `Render.insert`, in their own owner: contexts reach across them.
- **Roots**: `RootView` (`ViewOf<Root>`, `Root` no renderer) is content
  with no parent, components only; a component returning one is a root
  (`<Surface>`: a window). `Render.open(<>...</>)` calls them in a root of
  their own (a Show among them opens and closes them), its dispose closes
  them; `UiWindow.run(content)` opens it and runs the loop.
- **Elements**: a renderer with a closed set lists it, `@:elements("node",
  "mesh", ...)` on its class; another name in its markup is an error.
- **Events**: a renderer declares its elements' events, `@:events(T)` on its
  class, T a structure of each event attribute's event type (ui's
  `helder.app.ui.view.NodeEvents`, the DOM's and the static renderer's
  `helder.web.DomEvents`, `helder.scene.view.SceneEvents`; a field `on`
  types custom events, `on:name`); markup checks handlers against it. Data,
  not code: helder.js's manifest and its declarations read it
  (see [TypeScript declarations](../../../helder/tools/tsc/README.md)). Without it any `on*` name is taken, its event unknown.

The macro compiles each literal when it is typed (an expression macro,
`View.literal`; the `Markup` build macro only wraps the literals) and
tracks the renderer down the tree: a literal's renderer is, in order, the
one given by the literal around it (nested markup in its holes, a
component's children unless the component's `children` prop names
another), by `Render.render`'s parent, by the expected type (`ViewOf<R>`),
by the enclosing function's return type (`ViewOf<R>` or R's node: a
component pinned to R), by its class's `@:renderer` when it names one. A
literal so placed is compiled once, for that renderer; a component's call
in it is checked against the component's pin. A literal with none of these
(a component returning plain `View`, a literal held in a variable) is
agnostic, compiled for each renderer the program reaches: its code for each
is generated after typing (`Context.onAfterTyping`), from a template kept
in its class's metadata (so a cached module keeps it), into a class per
renderer (`Late_<hash>`, named by its code) whose `__init__` hands it to
that renderer's runtime; on JavaScript each literal's code is a function
of its own, kept by DCE only with the field the literal is in
(`@:ifFeature`). Its holes, component factories included, are evaluated
where the literal is, as before. A renderer is reached when markup is
compiled for it or content is mounted into its nodes; only those get a
runtime (`ViewRuntime_<name>`). Renderer identity at run time is a hash of
the class path (`Render.idOf`), stable across builds.

Errors, at the tag or the literal (tests/view/reject):

- `helder.app.view: <Mark> is OtherRenderer's markup (it returns
  helder.app.view.ViewOf<OtherRenderer>), not TestRenderer's` (a component
  pinned to another renderer; `<Scene>` in a page's markup: ui's);
- `helder.app.view: <Window> is a root (it returns helder.app.view.RootView):
  UiWindow.run's or Render.open's content, not TestRenderer's markup`;
- `markup: <div> needs a renderer's parent: a root (RootView: UiWindow.run's,
  Render.open's) holds components only (<Surface>...)`;
- `helder.app.view: WebTags.Surface has no version for
  helder.app.ui.view.NodeRenderer (@:renderer names none)` (a component of a
  class limited to other renderers);
- `markup: <view> is no element of helder.scene.view.SceneRenderer (node,
  mesh, light, camera)`;
- `markup: onKeyDown's handler takes a js.html.MouseEvent, but
  helder.web.DomRenderer gives onKeyDown a js.html.KeyboardEvent: a function
  of a js.html.KeyboardEvent or of none (...)`, from the attribute's name to
  its value's end; `markup: onPres is no event of ... (onBlur, onClick, ...)`
  at its name; `markup: onClick's handler is of no static type (Dynamic): ...`;
- `helder.app.view: String is no renderer's node (its class names its renderer
  with @:rendered(...); ...)`;
- at run time, a View compiled for one renderer mounted into another's
  node: `helder.app.view: View(File.hx:12) is markup for another renderer than
  TestRenderer, whose node it is mounted into`.

Measured against the defines (origin/main 4dc6a10), `helder build` (cold:
an empty module cache; warm: built again; seconds, wall clock with bun):

| | before | after |
| --- | --- | --- |
| Todo, native: cold, warm, size | 2.21, 0.44, 1867352 B | 2.20, 0.87, 1887904 B |
| Todo, web: cold, warm, size | 2.05, 0.56, 1525583 B | 2.25, 0.93, 1541137 B |
| Showroom (no markup), native | 1.62, 0.33, 973032 B | 1.62, 0.33, 973096 B |
| Planets (`<Scene>`), native, web | (new) | 2.51, 0.89, 2272880 B; 2.45, 1.15, 1884962 B |
| web demo: counter.js, islands.js | 43066 B, 61935 B | 46863 B, 66970 B |

The compiler's own warm build of Todo is 0.40 s before, 0.64-0.70 s after:
the runtimes (`ViewRuntime_<name>`) and the late code are made by macros
each build, where the module cache served `ViewRuntime` before, so a warm
build loads the macro context. The sizes grow by the late code (kept
whole by DCE natively), the agnostic literals' holes arrays and, on
JavaScript, `Island.render` (the static renderer's, chosen at run time).

On hxmc da5aa2b (#94: what an `onAfterTyping` callback defines is no
longer restored with the module that typed it), Todo's and Planets' warm
native builds by `helder build` went from 0.76 and 0.73 s to 0.55 and
0.55 s. The late classes keep their hash names, no longer needed for
correctness, for stable names; reusing them across builds waits on hxmc's
"one cache".

## Renderers

A renderer is a class of static functions over its node type that
implements `Renders<N>` (the list is in `Renders.hx`, checked at compile
time): `createElement`, `createText`, `createMarker`, `setText`,
`holdsText`, `setProperty`, `setStyle`, `listen`, `insert`, `remove`,
`parentOf`, `arrange`, `isNode` (optional: `setter`, the neutral
elements', `markEnds`: a marker for a region that ends its parent, which
a page's hydration reads; and on its class `@:elements` and `@:events`). Its node class names it (`@:rendered(R)`); a
program may reach several. Its runtime (ViewRuntime) binds what reads
with render effects whose apply touches the nodes: the graph never
touches them outside an apply.

Components are renderer-agnostic unless pinned: an agnostic literal is
compiled for each renderer reached, and the runtime (`ViewRuntime`, written
against placeholders) is copied for each. `Render.render(content, parent)` picks the renderer by
the parent's type when compiling; everything mounted there is made by
that renderer, every node operation a direct call to it. A component that
makes a node of one renderer and renders its children into it with
another is a boundary:

```haxe
// <Scene>: ui's node, scene nodes inside it (helder.scene.view.SceneTags)
static function Scene(props:{?world:World, ?children:SceneView}):helder.app.ui.Node {
	var box = new SceneBox(props.world ?? new World("scene"));
	Render.insert(props.children, box.root, null);
	return box;
}
```

A class's literals may be limited to some renderers, those whose
widgets only make sense there: `@:renderer(helder.app.ui.view.NodeRenderer)`
(renderers by their classes) compiles its markup for those only (another
renderer's code a throw), and `Render.render` and `insert` into nodes of a
renderer the program lacks a throw too. Its components, in another
renderer's markup, are the functions of the same name of the class it
names for that renderer: with `@:renderer(helder.app.ui.view.NodeRenderer,
helder.web.DomRenderer => DomControls)` on a class of drawn controls,
`<Button/>` with them imported is `DomControls.Button` in a page's markup (`helder.app.view.Pick`, when the literal is typed); a component
with none for a renderer is an error naming it and the renderer.

A function of such a class marked `@:neutral` is for every renderer, one
definition for all (a single-source component): its elements are the neutral
ones (`helder.app.view.Vocabulary`: `view`, `text`, `scroll`, `icon`, `field`,
and HTML's names, `button`, `p`, `h2`..., each a page's element of that
name), which a renderer with
`neutralElement`, `neutralProperty`, `neutralSetter`, `neutralListen`
and `part` (macros: helder.web's DomRenderer) realises its own way at
compile time, and any other as its own elements (ui's, whose vocabulary
they are). A neutral element's `ref` gets a part (`helder.app.ui.Part`: the
Node, or the page's element wrapped when a ref is given), its `tag` and
`id` are compiled into the passes that use them only.

## Where a node was written

In dev builds (`-D hxmc.dev`) and headless runs (`-D helder.headless`)
the planner tells each element it makes where its tag is written, Haxe
markup and TSX alike (`helder.app.view.Source`: the file's full path, byte
offsets from `<` to the closing tag's `>`, 1-based lines and columns),
and each component's factory its call's span and its function's
definition, a context of the component's owner: a node made later (a
For's new row) knows the innermost component mounting it too. A
renderer whose nodes implement `Source.Located` keeps them (helder.app.ui's
Node: the devtools' `Ui.getTree` and `Ui.nodesAt`, `helder inspect
--tree` and `--at file:line`, a headless run's `--tree`). A release build
has none of it, byte for byte (no call is written, Node has no field; the
code that writes them, SourceMap and the end of HaxeTarget, is placed so
that no line of the code above it moves).

## Tests

`bun run test view`: `tests/view/ViewCheck.hx` on two test renderers (the
graph's own tests, Solid 2's ported, are `tests/view/graph`, the test lane's)
(boundaries between them, a component under both, roots: several windows
by `Render.open`), on Eval, natively and in JavaScript, and the programs the
macro rejects (`tests/view/reject`: a component of another renderer, a
root in markup, an element in a root, helder.web's `<Surface>` in ui's
markup). The test renderers name themselves as a package's do
(`@:rendered`), the one mechanism there is: no define, no exception. The core uses no hxmc-only
feature, so components compile to JavaScript unchanged.
