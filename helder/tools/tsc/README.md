# helder.js

TypeScript for helder apps: the program is checked by TypeScript 7.1's
compiler (tsgo, the native one, from the app's own `typescript` package: a
peer dependency, 7.1 or later) and lowered straight to hxmc's IR, then
compiled by hxmc as any helder program, native or wasm, with no JavaScript
in the output and no Haxe source in between.

```
.ts ──► tsgo ──binary AST──► helder.tools.tsc.lower ──► hxmc IR ──► native / wasm
```

## In helder's compiler

This frontend is a plugin of helder's compiler (helder.tools.compiler,
helder/tools/compiler: hxmc's compiler with helder's hooks, markup's among
them; see its README). The plugin is `Frontend.hx` here (the compiler's
`Plugin`: the short form, the start of a build, its generation); the
lowering it runs is `lower/Frontend.hx`. A build given
`-D helder.typescript=<entry.ts>` also checks that program (before Haxe
types the build, which types the declaration classes of the modules it
imports with it: their manifest, below) and lowers it into the program's
IR after the Haxe side (`helder.js`, the JavaScript runtime,
helder's API and whatever they use) is lowered and before code generation
(hxmc's seam for frontends: `hxmc.Main.generate`'s beforeCodegen). So it runs where hxmc's
compiler runs: one-shot builds, and a compilation server, where its tsgo
stays up between builds. `<compiler> <entry.ts> [-o out] [--target t]` is
the short form.

```sh
node helder/tools/compiler/build.mjs          # builds helder's compiler, prints its path
$(node helder/tools/compiler/build.mjs --quiet) app.ts -o bin/app && bin/app
```

`HELDER_TS_TIMES=1` prints a build's phases, `HELDER_TS_DEBUG=1` the stack of
a compiler error.

## In the CLI

`helder build`, `run` and `dev` take a TypeScript entry (helder/tools/cli:
a `.ts`/`.tsx` file, a project's `src/main.ts(x)`, a directory's
`main.ts(x)`) and build it with helder's compiler, built first if needed:

```sh
bun run helder run examples/ts-hello
bun run helder dev examples/ts-ticker   # edit label.ts: rebuilt, swapped in
bun run helder run examples/ts-todo     # helder.engine.ui in TSX: a todo list
```

Under `helder dev` the build lists the program's files for the watcher
(`-D helder.typescript.deps`, also when the check failed), tsgo's errors
come back as the compiler's, at their file, line and columns, and the
JavaScript event loop answers the dev server between its timers
(`helder.core.dev.Hot.poll`, as helder.app.os.App's loop does), so a reload swaps the
new build in. A reload starts the program afresh and its signals where they were, as
Haxe's (helder.core.graph.Refresh): a signal made by `signal(value)` is kept by
where it is made (the module, the function or class, the variable; a
component instance's scope around it, as the markup's), its value saved
on each snapshot when it is data (numbers, strings, booleans, null,
undefined, arrays and plain objects of them), read back when the next
build makes it again, unless the initial value's source changed (an edit
to it starts afresh) or its type argument did (`ApiCalls.hotSignal`,
`Interop.hotSignal`). A plain variable starts over, as in Haxe.

## Checking (`check/`)

`Config.hx`: the project's `tsconfig.json` (the nearest from the entry up to
its package.json's directory, parsed by tsgo, `extends` too), else helder's
own, `tsconfig.json` here: the package's `helder/tsconfig.json`, which a
project extends (`{"extends": "helder/tsconfig.json"}`, as the examples,
apps/tables, `helder new`'s and the Studio's starter do), so an editor's
TypeScript checks what the build does. It names helder as tsgo's content
mapper (`contentMappers`; helder's package.json's
`typescript.contentMapper`: `helder/tools/tsc/mapper.mjs`, the compiler's
`--content-mapper`, `Mapper.hx`), which answers for what TypeScript cannot
read: a Haxe module and a `.module.css` (its names, `CssScope.typescript`).
A library's `index.ts` re-exports its Haxe modules
(`export * from './os/App.hx'`, one line each); a module's declarations are
what it marks `@:typescript` (else what it has public), made by a compile
of its declaration class (`helder.lib.hx.<module>`): helder's own written
into helder's cache (every marked module, and what an `index.ts` re-exports
unmarked; `tests/libraries.mjs` checks each marked module is re-exported,
but one marked `@:typescript.internal` too), a program's own
(`import {Score} from "./game/Score.hx"`) when imported. Its answers carry
`mappings` (TypeScript 7's: `[text start, length, file start, length,
kind]` tuples in UTF-8 bytes), each declaration's name in the text to its
name in the `.hx` (the declarations record them, beside each module's
`.d.ts` as `.d.ts.mappings.json`), a CSS module's each class to its first
rule: an editor's go to definition lands on the `.hx` or `.module.css`
(the typescript lane's `definition.mjs`, through `tsc --lsp`). tsgo runs a content mapper only when
given `--runExternalCode` (`tsc -p`, an editor's setting); helder's own
builds drive tsgo through its API, where no mapper runs: they lay the same
text over tsgo's files themselves (TypeScript's arbitrary-extension
declarations: `X.d.hx.ts` beside each module, helder's all at once; `HaxeModules.hx` adds an
imported module's class path to the build). Its options are the defaults
(read from it, not a second copy), its `files` brings `globals.d.ts` in
for the editor (the build adds it itself) and its `include` is the
extending project's (`${configDir}`). Options that only add checks or
name emit settings pass through; those that change what the program
means or what it can use must be helder's or absent, else the build stops
at their line: strict, ES modules (esnext, es2022, preserve) resolved as a
bundler does, a target of ES2022 or later, defined class fields, lib.dom (the
window's globals: helder.engine.dom through its bindings, `js/dom`), no ambient `types`, `jsx` preserve, no legacy decorators. The
typescript lane runs the package's tsc on the examples, apps/tables,
`helder new`'s project and a program using `document` (no errors).

Packages (`Project.walk`, `Packages.hx`): TypeScript resolves an import of
a package to its types, a `.d.ts`, which runs nothing. Each import the
entry reaches whose target is a declaration file other than helder's
(those under its sources, naming a `__module`, or in the helder package),
or a package's JavaScript, is resolved again by tsgo's resolver without
the types condition (`noDtsResolution`, the `module` condition added;
`module` read where a package has no `exports`; else the declaration's
sibling `.js`/`.mjs`). Both resolutions recognize `browser` in `exports`
and `imports` maps, in the package's condition order, excluding `node`
and `require`. The implementation file is one of the program's roots, as
an allowJs file is, its own imports followed the same way (a second
snapshot when the first found new ones; a compilation server starts from
the last build's roots). The declaration file stays the importer's types;
an untyped package is typed as tsgo types its JavaScript. JavaScript's
types are not used for its values (its JSDoc and inference go unchecked,
checkJs off: lodash's `@param {string} key` is given objects), so a
JavaScript file's values are the runtime's. As a bundler does,
`process.env.NODE_ENV` where nothing binds `process` is the build's mode
(`"production"`, `"development"` under `helder dev`), with no process
global, and `Function("return this")` (that body alone: how libraries
find the global object) is a function returning globalThis; other source
given to `Function`, and `eval`, is compiled and run when the program
runs (below). CommonJS (a
`.cjs`, or a file of no import or export that uses `require`,
`module.exports` or `exports`) is refused at the import naming the
package; so is a package of values whose JavaScript is not there (one of
types only, or an `import type`, needs none). The lowering sees the
implementation as one more module; what it excludes (Proxy...) is
refused at the package file's line.

`Tsgo.hx` starts the `typescript` package's tsgo (`tsc --api`, found from the
entry's directory up) and speaks its protocol over the pipes: msgpack
`[type, method, payload]` tuples, JSON requests. It speaks 7.1.0-beta's
and the 7.1 nightlies' (helder's tests run the nightly of 2026-11-06),
which name a project by its handle, a node by its file's identity
(`index.#id`) and keep the enums in `enums/`. `Project.hx` creates a
snapshot of the entry, with `globals.d.ts` (what the runtime provides beyond
ECMAScript: console, timers, UTF-8 text codecs, system randomness, a
monotonic clock and Base64), reports tsgo's diagnostics, then fetches each
source file in tsgo's binary AST encoding, the symbols of its identifiers (one
request a file), the types of its expressions and declared names (one request
a file, then the members of the unions and the elements of the arrays among
them, and its functions' results: `Types.hx`) and the files its module
specifiers resolve to. `Ast.hx`
reads that encoding in place: a pre-order table of fixed-size node records
(kind, pos, end, next sibling, parent, data, flags), node objects made on
first use and unique per index. Positions are UTF-16 offsets; the text is
UTF-8, mapped when it is not ASCII.

`Kind.hx` and `Syntax.hx` are generated (`generate.mjs`) from the
`typescript` this was written against: the SyntaxKind names the frontend
uses, the binary layout's constants, an accessor per child property name.
What a version numbers differently (its SyntaxKind values, each kind's child
properties) `Tables.hx` reads from the installed package by name, so a newer
TypeScript works unchanged; a different binary layout is refused with its
version. Regenerating is only needed to use new syntax.

## Lowering (`lower/`, `ir/`)

`lower/Frontend.hx` lowers the checked AST to hxmc IR in evaluation order,
one class in layers, each a file extending the one before: `Core.hx` (the
state, bindings, coercions; what a layer calls in a later one declared
abstract), `Functions.hx` (parameters, patterns, closures, generators'
and async functions' step functions), `Statements.hx` (control flow),
`Expressions.hx` (operators, literals, calls, chains), `ClassValues.hx`
(classes, those with a layout), `ApiCalls.hx` (helder's API, Math), and
`Frontend.hx` itself (the modules, their imports and exports). Values
are JavaScript values (`js/`): objects with prototypes, sparse arrays,
closures, classes, iterators, generators, promises with an event loop,
RegExp, Date, Map/Set, iterator helpers, ArrayBuffer/DataView and the
typed arrays (`TypedArrays.hx`: Int8Array to Float64Array, Float16Array,
over haxe.io.Bytes), JSON and node's `console.log` formatting; `Builtins.hx` installs the built-ins,
each family's in a file of its own (`Objects.hx`, `Arrays.hx`,
`Strings.hx`, `Collections.hx`, `Globals.hx`, and `Dates.hx`, `Regex.hx`...
for the optional ones). `ir/` has the IR builder, a verifier for the frontend's
functions and a text form (`--dump-ir`, the tests' round trip).

### Strict: types are what values look like

The checker's types decide how values are represented (`Reps.hx`): a
`number` is an F64, a `boolean` a Bool, a `string` a String; an instance of a class with a layout (`Classes.hx`: a
top-level class whose fields have plain names, extending nothing or another
such class) is an object of its own hxmc class under the runtime's
JsObject, its fields in typed slots; an array is the runtime's JsArray,
its length and dense elements read in place. A branded
number (`number & {__brand: "m"}`: an intersection with a number among its
parts) is an F64 as well, a branded string a String, and a type parameter
constrained to one (`T extends number`) its constraint's representation
(Types: an intersection's parts, a type parameter's base constraint), so
units and generics over numbers cost nothing. Everything else is a dynamic
JavaScript value. Bindings, parameters, direct functions' results and
fields of those types are typed slots, and code on them is plain native
code: arithmetic on F64s, fields at fixed offsets, for-of over an array by
index (its binding, and a pattern's names, typed as the elements' type
says; a regular expression's match's left loose, its groups possibly
undefined), for-of over a Map or Set (or its keys(), values(), entries())
by its table, `[k, v]` bound without a pair, an array pattern over an
array by index, `Math`'s functions called directly (Math is frozen). Such a class's
constructor and methods are direct functions on a typed `this`: `new C(...)`
makes and initializes the instance in place (C its declaration's name or an
import of it: helder/core/math's Vec3 in a program's module, 64 bytes where the
runtime's construct took 424), and `o.m(...)` calls the
method o's class runs (found by o's prototype among C and its subclasses
with layouts), the prototype keeping thin wrappers for dynamic calls; its
getters and setters (`o.x`, `o.x = v`) and `super.m(...)` and `super.x` in
its methods are direct calls the same way, and `x instanceof C` is a test
of x's hxmc class (the runtime's way where it fails: an object made from
C's prototype otherwise, a class's own Symbol.hasInstance). Its
prototype is locked: replacing a method, or hiding one with an instance's
own property, diverges (TSHX100), but for a method whose name the program
writes as a property (`this.parse = this.parse.bind(this)`, zod's
constructor: `Classes.written`): such a method is not called directly,
and an instance may hide it (`JsObject.shadowable`). A binding no
closure captures is a plain local (`Captures.hx`); a captured one is a
shared box. A string local a loop only appends to (`s += x`, no other use
of it in the loop) is built in a buffer while the loop runs, so the loop is
linear; a template or a chain of `+` making a string is one string made of
its pieces' text (four at a time), not a concat a piece; `s.charCodeAt(i)` on a string is String.prototype's own (made
read-only, as Math is frozen).

Every other object is the runtime's JsObject with a shape (`js/Shapes.hx`,
V8's hidden classes): its own properties' keys in insertion order with
their attributes, each the slot of its value in the object's `slots`.
Objects given the same keys in the same order share a shape, made once
from its parent by a transition; an array's, a function's, a typed
array's and each typed class's instances' grow from roots of their own,
so a shape also says which kind of object it is. An object of many keys,
one given more than 32 by computed names (a map), or one a key other than
the last was deleted from is a dictionary, its shape its own and changed
in place. An object literal of static keys is made with its final shape,
in one allocation. Each `o.name`, `o.name = v` and `o.name(...)` in the
program is a site with a record (`js/Sites.hx`: Bun's and JSC's inline
caches, without patched code): compiled code compares the object's shape
with the record's and reads or writes the slot in place, else calls the
site's stub, which looks the property up and records what it found for
that shape (an own property, a typed class's field, a prototype's
property or accessor, nothing; at most 4 shapes a site). What it found on
a prototype holds while the receiver's prototype is the one it saw and
no object it looked through changed its keys or its prototype (those are
watched: such a change moves `Shapes.epoch`). A dictionary is never a
site's. A spread of an ordinary object of plain data properties into an
empty one copies its shape and its values. A key is its string: hxmc's
strings keep their hash, and `==` compares their addresses and lengths
first, so no table interns them.

An object literal whose properties have plain names (none computed, no
method or accessor, no `__proto__`, no index), one of them typed (a
number, a boolean, a string, an array, a class's instance, by its type),
is an instance of an object type's layout (`Reps.objectLayout`, made for
each keys and representations): an hxmc class of its own under JsObject,
its properties in typed slots, its shapes grown from the layout's root (a
property added later, an optional one the literal lacks, is the shape's).
So is `{...x, k: v}` where x's type's values are one layout's: where x is
exactly an instance of it, nothing beyond its slots, its slots are copied.
A layout's instances are values of each literal's own type, of its
contextual type, and of the types its literals' types are assignable to
among those the program reads properties through (tsgo's
`isTypeAssignableTo`, asked during the check). A read `o.k` where o's type
is one of those (of at most three layouts) checks the instance is one,
still laid out, then reads its slot, else takes the site's way; a write
that fits the slot is stored in it. Structural typing lets any object
arrive where such a type is: the check is always made. A number's slot is
read unboxed where a number is wanted (arithmetic, a relation of numbers
compared unboxed when both are, a number's typed slot, a sum of such
reads computed unboxed and boxed once), else boxed. A value a slot does
not take (through `any`, `as`, `JSON.parse`), a delete, an accessor or an
attribute other than the default makes that instance an ordinary object
of the same properties in their order (`JsObject.deopt`): plain objects
never diverge, only typed classes' instances do. hxmc's escape analysis
does not replace an instance that never leaves its function yet: each
guarded read's other way, the site's stub, takes the object (an escape);
it would need the instance's never-written `bits` folded first.

A function value is called at its arity: every compiled function's code
takes `this` and its parameters as the runtime's values, so `Lib.call`
calls it with up to four as they are (no list, no reflection), and a call
of up to three arguments in compiled code, or of a callback by the
runtime's array and collection methods, passes them so too. The built-ins'
members are frozen (`Builtins.freeze`: those of Object, Array, String,
Number, Boolean, Symbol, Map, Set, WeakMap, WeakSet, Promise, RegExp,
Date, JSON, Math, Reflect and the typed arrays, their constructors and
prototypes): one written, redefined or deleted throws a TypeError (where
the compiler sees the write, `Array.prototype.includes = ...`, it is
rejected, TSHX001), its descriptor says it is neither writable nor
configurable, new members may be added, and an object inheriting one may
still have its own (`o.toString = ...`; unlike a read-only property, a
frozen member does not stop that). Node differs: there they are writable
(standards/frozen-builtins.ts checks helder's). So compiled code calls them
as they are: `a.filter(x => e)` (filter, map, forEach, some, every, find,
findIndex; reduce with an initial value) on an array, its arrow's body an
expression, is a loop over the elements as the method visits them (the
length at the start, those it has, find and findIndex every index) with e
lowered in place and the arrow's parameters bound to the element (unboxed
from a number array), its index and the array (so, as an inlined
function's, the arrow and the method have no frames of their own in an
error's stack), where the array is plain
(Array.prototype's, nothing of its own beyond its elements), else the
method called with the arrow; `m.get(k)`, `m.set(k, v)`, `m.has(k)` on a
Map, `s.has(v)`, `s.add(v)` on a Set and `a.includes(v)`, `a.indexOf(v)` on
an array call their implementation directly where the receiver is plain
(`js/Direct.hx`).

An array literal of numbers (number[], a branded number's, T extends
number's; an empty one by the type it is given) is a number array: the
JsArray's `nums`, its elements unboxed while each is a number and the
array dense. Reading `items` makes it an ordinary array first (a value
that is no number, a hole, a length past the end, freezing all do), so
the runtime's code over items holds for both, and number[] widened to
unknown[] or any is JavaScript's array; Lib's get and put, push, pop,
shift and the iteration read and write nums in place. Compiled code reads
an element unboxed where a number is wanted (arithmetic, a relation, a
typed slot, for-of's binding), writes or appends one in place, copies
`a[i] = b[j]`, and pushes a number while Array.prototype's push is the
built-in (its writes are watched). A for loop's counter (`for (let i = 0;
i < n; i++)`: an integer start, stepped by one, written nowhere else,
captured by no closure) is an Int64, its values the double's (from below
2^31 by one it would reach 2^53 only after 2^52 steps), read as a number
and used as the integer for an index, a remainder and `charCodeAt`. A
direct generic function called with number for each of its type
parameters (explicitly, or as an argument's type for a parameter of type
T or T[]) runs a copy lowered with them taken as number
(`Types.numberParams`): one copy a function, at most 64, of functions of
at most 4000 nodes. Its T slots are typed, so a T that is undefined there
(`last([])`) diverges, as a number's slot does.

TypeScript's types can be wrong about values (`any`, `as`, a missing
argument, `JSON.parse`). A value enters a typed slot only through a check:
where it is not what the type says, the program stops with a TypeError
(TSHX100) at the line where it entered, rather than computing something
JavaScript would not. A typed class's field cannot be deleted, made
read-only or turned into an accessor (TSHX100 as well).

### helder's API and TSX (`api/`, `lower/Api.hx`, `lower/Haxe.hx`, `lower/Tsx.hx`)

A program calls helder's Haxe API through declarations: `helder/view`,
`helder/engine/ui`, `helder/web`, `helder/core`, `helder/core/async` (helder.core.async's tasks,
each a promise: a Task<T> is a Promise<T>), `helder/app/dev`,
`helder/core/jobs` and `helder/app/asset`, generated from the Haxe types (below).
Other modules use declaration files internally. Each declares its
classes, each the Haxe class `__haxe` names, its functions and components
(`function f`, the static `__haxe` names: `f: "pack.Class.f"`, its class
not declared) and the module's declaration class (`__module`). TSX is helder.view's markup.

`helder/core/math` and `helder/gfx` are TypeScript themselves
(`helder/core/math/index.ts` and `helder/gfx/index.ts`, written by their
`typescript.mjs`), compiled with the program: the math types as CPU code
(Vec2, Vec3, Vec4, Mat4, Quat; the operators as methods, `a.mul(b)`),
then the shader builtins (Texture2D, ShaderMath's builtins by their names) and
`shader({vertex, fragment})`, a definition (helder/tools/compiler/README.md).
Its call is compiled when the program is (`lower/Definitions.hx`): the
argument's kernel tree from the AST, its stages lowered to helder.gfx's
shader IR by their annotations (type aliases of object types are the
structs, named after the alias; a stage's object of parameters, `(i, p:
{sky: SkyParams, image: Texture2D})`, its fields the parameters, read as
`p.sky`), the handler Haxe's macro runs
(`ShaderDefinition`), and its output, JSON, passed to `shader` as its last
argument. The same functions print the same text as in Haxe, and a rejected
argument the same diagnostic (tests/typescript/definitions).

Definitions of declared modules are recognised the same way, by their
import: `keep(key, () => initial)` from `helder/app/dev` (a value kept across a
reload under `helder dev`, as a signal is: its key in Hot's scope, its
initial value's source hashed; Interop.hotKeep under -D hxmc.dev, else the
initial value) and `job(f)` from
`helder/core/jobs` (f, a module-level function, run on a worker: its input,
result and the constants it reads checked Sendable, `TsJobAdapter`; a
function of the lowering's own calls it there, by its number, through
`helder.core.jobs.script.Entry`). `image(path)`, `font`, `model`, `sound` and `bytes` from `helder/app/asset`,
and `import icon from "./icon.png" with {type: "image"}`, are Haxe's
`Asset.*` (the file found and bundled when the build starts: `TsAssets`).
A model's type is helder/scene's Model where the program has helder/scene
(its index.ts adds `model` to helder/app/asset's `Models`), else unknown: so
helder/app/asset's declarations name no type of helder/scene's, and a program
of helder/engine/ui alone (which reaches helder/app/asset) neither reads helder/scene's
declarations nor types its declaration class and manifest (examples/ts-todo's
Haxe typing about half as long).
`helder/native/platform` (helder/js/platform.ts) is the build's target as
constants: `platform.os` (linux, macos, windows, wasi, android, ios),
`platform.target` (hxmc's name) and `platform.arm` are literals where they
are read, and so is a condition of them (`===`, `!==`, `!`, `&&`, `||`):
an `if` or a `?:` on one lowers only the branch it takes (`lower/Platform.hx`),
as hxmc folds Haxe's `Platform.os()`. A function the program only calls by its
name (not exported, never a value) has no function object, so what only
the other branch calls is not reached and not linked (tests/typescript/platform:
a Windows branch's kernel32 import absent from the Linux and WASI builds,
in TypeScript and Haxe).

`helder/scene` (helder/scene/index.ts, which
re-exports the scene API by name from its own `runtime.d.ts`) is
helder.scene: World, Node, Camera, Light, Material, MeshRenderer, Shapes,
Model (helder/app/asset's `model(path)` loads one), Renderer, InputMap and
Bindings, FixedStep, and what a scene is drawn with: helder.app.os's Window,
App, Event and Surface (a headless one too), helder.gfx's Device, each of
these by the members marked `@:typescript`.

helder/scene's `material(pbr.with({...}))` is a definition too, Haxe's
`MaterialShader.material`: `pbr` (helder/scene/pbr.ts) is the standard
material's slot object in TypeScript, the same text as PbrShader.hx's in
each variant (tests/typescript/definitions/pbr.ts), and the call is
compiled into its five variants and the blocks of its own as Haxe's are
(`Definitions.material`; material.ts and Material.hx print the same), the
JSON given to `MaterialShader.script`. In a shader, `vec3(s).sub(v)` and
`.div(v)` of a number's vector are the number's, `s - v`, as Haxe's prints
(TypeScript has no number method).

`helder/js` (helder/js/index.ts) calls C, Objective-C, COM and
Java: `native.c`, `native.objc`, `native.com` and `native.jni` are
definitions whose functions' annotations are their signatures
(helder/js's `i8` ... `u64`, `isize`, `usize`, `f32`, `f64`, `bool`,
`cstring`, `pointer`, `buffer`, `id`, `jstring`, `Java<"a/b/C">`; `number`,
`boolean`, `string`, `void`), their bodies never run. Each is lowered
(`lower/Natives.hx`) to a direct function calling through hxmc's own
extern machinery, as Haxe's interop does (`hxmc.ir.CInterop`'s tables:
the signature, the library, the safe region), its arguments converted (a
string a malloc'd UTF-8 copy for the call, a Uint8Array's bytes copied in
and back: `helder.js.Script`), and the result an object of those
functions. Pointers are numbers; `native.string`, `native.bytes`,
`native.free` and `native.guid` read, free and make C's memory.

- `native.c({lib, fns: {strlen: (s: cstring): usize => 0}})`: each a call
  of the symbol (a Haxe `@:hxmc.c @:hxmc.lib(lib)` extern's). No `lib` is
  libc (in Linux's glibc mode libc.so.6; `m` and `c` there are libm.so.6
  and libc.so.6); wasm32-wasi has no C library, so a function there needs
  the module its host imports it from.
- `native.objc({class, lib, statics, methods})`: messages through
  objc_msgSend's address (dlsym's), one indirect C signature per shape as
  helder.platform.apple.objc.Msg's, to the class (objc_getClass) or the first argument;
  a key's selector its name with each `_` a colon (a quoted key as it is);
  the class and the selectors found once; `lib` a framework loaded with
  the program.
- `native.com({iid, clsid, base, methods})`: an interface's methods by
  their vtable slots, in order after `base` (IUnknown's three, the
  default), each taking the interface's pointer first (helder.app.os.VTable's
  calls through `word(word(self, 0), slot)`); QueryInterface, AddRef and
  Release, `iid` (the IID in C's memory) and, with a CLSID, `create()`
  (CoInitializeEx, CoCreateInstance; a failure thrown with its HRESULT).
- `native.jni({class, statics, methods, fields, staticFields})`: a Java
  class's methods (`new` a constructor) and fields' reads by their JNI
  descriptors, made from the annotations, each ID found once; called
  through JNIEnv's table (the program's thread attached to the
  activity's VM: `Script`'s ScriptJni, as helder.platform.android.Jni's are the
  main thread's) with their arguments as jvalues (`Call<T>MethodA`); a
  Java exception thrown with its text; strings as java.lang.Strings. Such
  a program's main keeps its thread's own stack, as one of hxmc's Java
  calls does (ART checks a thread attaching against the stack it was
  given, and aborts on hxmc's reserved one).

Each is refused at its line where its system is not (objc but on Apple's,
com but on Windows, jni but on Android: a platform test of helder/native/platform
leaves the call out elsewhere). `tests/typescript/native.mjs` (the
typescript-native lane, in the typescript lane too): libc.ts (getpid,
strlen, memset into a buffer, strdup and strchr, libm) natively,
statically and with glibc; corefoundation.ts and objc.ts (NSProcessInfo's
processName, NSString) on a Mac (CI's desktop-macos); com.ts (WIC's
factory by its CLSID, a bitmap made, its size read through
IWICBitmapSource) on Windows (desktop-windows) and under Wine; jni.ts
(Build.VERSION.SDK_INT, System's properties, a StringBuilder) on
Android's emulator (the android job, `native/android.sh`). Not yet:
callbacks (a TypeScript object implementing a COM interface, an
Objective-C delegate class, a Java interface's proxy: Haxe's
`@:hxmc.callback` entries are static functions with a fixed symbol, which
the frontend does not make), structs by value, variadic functions.

`helder/ui/actions` (helder/engine/ui/actions/index.ts, TypeScript over
its own `runtime.d.ts`) is helder.engine.ui's actions: `actions("viewer",
{next() {}, zoomTo(percent: number) { return {percent}; }})` is a
definition (the handler Haxe's `actions("viewer", ViewerAction)` runs,
`ActionsDefinition`; the methods read by `TsActionsAdapter`), its values
`{type: "zoomTo", percent: 100}` objects the module makes and helder.engine.ui's
keymaps, dispatch and menus recognise (helder/engine/ui/README.md, "Actions
and keymaps").

`helder/test` (helder/tools/test/index.ts, TypeScript over
its own `runner.d.ts`) is helder.tools.test for `*.test.ts(x)`: its assertions'
calls are given their file and line as their last argument, as Haxe's
PosInfos (helder/tools/test/README.md, "TypeScript").
Their handlers are Haxe's (`helder.core.dev.KeepDefinition`,
`helder.core.jobs.JobDefinition`,
`helder.app.asset.AssetCheck`).

```tsx
import {signal} from 'helder/view';
import {UiWindow, Surface} from 'helder/app';

const count = signal(0)
UiWindow.run(<Surface title="Counter">
  <button onPress={() => count(c => c + 1)}>{count() * 2}</button>
</Surface>)
```

**Modules.** A TypeScript module is a Haxe class, its package's
`TypeScript` (helder/view/TypeScript.hx...), whose metadata names what
it exports (`api/Modules.hx`): `@:typescript("helder/view")`, its classes
(`@:typescript.classes`: their public members, or those marked
`@:typescript`), its functions (`@:typescript.functions(signal =
helder.core.graph.Graph.signalValue, ...)`), its types
(`@:typescript.types`: Signal, Memo and Read, View, an enum abstract's
values), the renderers its markup reaches that its types do not name
(`@:typescript.renderers`), its part of JSX (`@:typescript.jsx`). A
program's own Haxe classes are declared the same way (tests/view's
TestTypeScript).

**The manifest** (`api/Manifest.hx`, the format there): the
declaration class's build macro writes its module's manifest, from the
Haxe types, as the class's metadata (`@:helder.manifest`, JSON): each
class's members (methods, fields, properties' accessors, inline constants'
values) and their Haxe types, and each renderer the module reaches (its
`@:rendered` nodes, ViewOf<R> in its types, those it names): its id, node
class, runtime (`ViewRuntime_<name>`, made by HostMacro) and that
runtime's functions, its elements (`@:elements`), its events (`@:events`:
each attribute's event type), whether it realises the neutral elements,
its functions and, where its setter is a macro (ui's), the function for
each attribute name (Renders' `setterTable`). Keeps name every function
the manifest lists, each a class's `__init__` under a condition never true
(`Interop.keeping()`): the module's own (its renderers' contracts and
runtimes, what the lowering itself calls) and one per class of the module
(`<declaration class>_<its type path>`). hxmc lowers what code names, so
each is in the program's IR; the frontend leaves the keeps of the classes
the program does not name out of what hxmc lowers (`@:helder.keep`: a
program of helder/engine/ui's `Key` alone lowers no window), drops the others'
`__init__`s after the lowering, and hxmc's reach leaves out what the
program does not call. Nothing in it depends on the program: a build adds
the declaration classes the program's declaration files name (`__module`)
to what it types, as any class of helder's (no macro on the command line:
one would defeat hxmc's module cache for the whole build). Its macro runs
in each build (helder/engine/ui's 0.15 s warm: it names the renderers' runtimes,
which HostMacro makes in each).

**Calls** (`lower/Haxe.hx`): a call of helder's (a static, `new`, an
instance's method), a member read or written, compile to the function
Haxe's typing lowered (its IR name, the class's ident and the field's), the
program's values converted by the manifest's types: a number into an Int
or a Float, a string, a Bool, a Read (`Interop.reader`), an instance
checked (TSHX100 where it is not one), an array's elements, a function as
a closure of the parameter's signature (its arguments made the program's,
its result Haxe's), a structure field by field, the rest untyped
(`Interop.toHaxe`); the result back (`Interop.toJs`, numbers as they are). helder's `haxe.io.Bytes` is a
Uint8Array sharing them (a field's `@:typescript.type("Uint8ClampedArray")`
another kind: ImageData's `data`), and a typed array, a DataView or an
ArrayBuffer given for Bytes its bytes (shared when it views all its
buffer, else copied).
helder's math types, helder.core.math's Vec2, Vec3, Vec4, Mat4 and Quat
(abstracts over `@:hxmc.struct` classes: values, immutable), are
helder/core/math's classes of those names (the program's own, immutable too:
the declarations import them from helder/core/math) and cross by
value (`Haxe.mathToHaxe`, `mathToJs`): a value given has its components
copied into a slot of the caller's frame, the struct Haxe's function takes;
a struct result (written where the call says, its sret) or a struct field
(read in the object) becomes a new instance of helder/core/math's class, so
neither side sees the other change; a struct field written is copied in
(tests/typescript/helder/math.ts, tests/view's MathProbe). The manifest's
keep calls a function taking or returning one rather than naming it as a
value, which hxmc refuses for struct values (a method on a receiver of its
own, a struct result into a local of its own, each in a block of its own:
hxmc lowers the struct result of a method on a receiver shared with
another's as the other's). An optional one (`?up:Vec3`, a Null<Vec3>) is
given as its struct's box, or null. helder/core/math runs first where the
program has it; where only helder's declarations import it, it runs only
if a math value crosses (`Frontend.lazy`), else its classes are left out
(helder/scene's too).
helder.scene's Node (a handle: an abstract over Int) is helder/scene's
class Node (helder/scene/index.ts, the program's), an object of the
handle (`id`), made where helder gives a node and read where it takes one
(`Haxe.nodeToJs`, `nodeToHaxe`); its members call `helder.scene.Script`'s
functions, as Node's own are inline (tests/typescript/helder/scene.ts).
An argument the program leaves out is its default where the Haxe function
has a constant one (the manifest's `value`: hxmc's call sites give
defaults, not the callee), else null, 0 or false.
helder's objects pass as they are, opaque to the program. A signal's call
is chosen by its static type: `count()` its node read, `count(v)` written,
`count(c => c + 1)` (an argument of a function type) updated;
`render(content, parent)` mounts with the runtime of the renderer
whose node parent is (its class's `@:rendered`). The `Interop` functions are
where values cross.

**TSX** (`lower/Tsx.hx`) goes through helder.markup's planner
(`helder.view.Plan`), its TypeScript target, so a literal
means what the same Haxe markup means: renderer boundaries, components,
neutral elements, keys, refs and handlers, and holes that read bound
(3.3): a hole or an attribute whose expression may read, a call or a read
through a get accessor (the program's or a Haxe property's), is given as a
function of it, which the runtime binds, so `{count() * 2}` follows count
with no `() =>`; a literal, a name or an expression of them is set once,
and one of a type never reactive (a string, a number, a boolean) straight
to the renderer; a literal value naming `env()` is bound to ui's safe
area (SafeArea, NodeRenderer.bindEnv), as Haxe's markup. A component's prop of a type that reads (`Read<T>`,
helder's components' and the program's) whose value may read is given as
a function of it too. The planner's facts come from the manifest (a
renderer's elements, a component's props that read, whether its children
are a function, the renderer they are for, the renderer it is pinned to)
and from TypeScript's types. A literal's holes are evaluated where it is
(the program's values made Haxe's; a component's factory and a bound hole
the program's functions, its bindings captured as an arrow's); its mount
is IR on Haxe values, calling its renderer and its runtime directly
(createElement, put, prop, the setter for a literal attribute name...), as
the markup macro's code does. A literal's renderer is the one where it is:
a call's parameter of type `ViewOf<R>` (`UiWindow.run`'s, a root's),
`render`'s parent, the literal around it (its holes), a component's
children's; else it is agnostic and its mount is made for each renderer
the manifest has, installed at the start (ViewRuntime's late, as HostMacro's
late code is). Handlers are checked by tsgo against the declarations' JSX
types (an event attribute of a neutral element typed by ui's events: its
untyped parameter is an `Event`).

**The declarations** (`api/Declarations.hx`, `api/dts/`): written from the
Haxe types by helder's compiler (`Generator.hx`), with the `//` comment
above each declaration in its Haxe source. Every TypeScript build (the
CLI's, the short form's, a compilation server's) writes helder's again
before tsgo reads them when the stamp of the last generation is stale (in
helder's cache, by the real path of helder's sources: the Haxe files and
directories it read, by size and time, and the compiler): a stat per file
when it is not (8 ms), a generation when it is (2.5 s). They are written
into helder's cache, by library (`<cache>/declarations/<hash>.d/app.d.ts`:
`Generator.dir`), never into the package, a file written only when it
differs, whole (a temporary renamed over it). A compilation server tells tsgo of the files
written (the program's declaration files are among those it compares).
The generation is a compile of the modules' declaration classes that types
signatures only: under `-D helder.declarations` the manifest's macro does
nothing and a method whose type is written in full (a Void result left
out, an argument's type its literal default's) is not typed
(`Signatures.hx`, hxmc's untypedBodyHook), so no shader or material macro
runs, and the compile ends once the files are written. `node
helder/tools/tsc/api/declarations.mjs [--check] [--cp dir]...
[pack.Module]...` runs it at once (`<compiler> --declarations`):
`--check` fails when one differs (CI's declarations lane, the backstop),
and a program's own modules (tests/view's TestTypeScript) are written so,
not by its builds. A module's file is the same whichever are written:
helder's modules are all typed and printed, the typedefs found there of
theirs only. The printer and the type mapping are
benmerckx/genes' declaration typing (its TypeEmitter and
DefinitionEmitter, MIT: `api/dts/LICENSE.genes`), reworked: Haxe's typed
classes from the module, a type named only where a module declares it (an
import of another module's; a typedef of a module's package it names, its
`export type`, as taken where its text differs given: `SurfaceProps`,
`NodeOptions<T>`), else written out (an
abstract's @:from types or the type under it, an enum abstract's values, a
class no module declares `unknown`), `@:typescript.type("...")` on a type,
a field or an argument its text (genes' `@:genes.type`), the type's
parameters substituted (`@:typescript.input`/`output` for one side: a
`ViewOf<R>` taken is `unknown`, any content), an abstract called as a
function (`@:op(a())`) an interface of its call signatures (Signal, Memo),
one made from other values (Read) branded, its `ReadFrom<T>` what TSX's
component props take (`JSX.LibraryManagedAttributes`), and helder/view's
and helder/engine/ui's part of JSX (the neutral elements of helder.view.Vocabulary,
an interface per element: the style properties typed as StyleProps,
its own attributes and ref typed by its node, `aria-*` and `data-*` any,
its handlers typed by ui's events and its own; no other name; helder/web/media's
`<video>`). What tsgo lets pass the planner checks as Haxe's does, with
the same diagnostics (a kebab or old name, `onClick`, a tag: the pairs of
tests/typescript/definitions/reject).

### Built-ins

The runtime's optional built-ins (RegExp, its Unicode property escapes'
tables, normalize's Unicode tables,
Date, ArrayBuffer/DataView, the typed arrays, JSON, iterator helpers, Promise and the timers
with the event loop, `Array.fromAsync`, Set's algebra, the URI functions,
`structuredClone`, Proxy, Reflect) are installed by a program that uses them (`Features.hx`:
the globals it names, the method names it calls, its syntax); hxmc leaves
the rest out. A hello world is 538 KB instead of 904 KB. A program that
names `globalThis` or calls a method by a computed name installs them all.
They are groups, listed in one place (`helder/js/Groups.hx`: a name, its
installer, the names that need it; a dotted name a part of another's,
`dom.frames`), the DOM's and the web's too (`dom`, `dom.open`, `canvas`,
`clipboard`, `messaging`, `navigator`, `storage`). A group within another
(`dom.forms` within `dom`) is installed by its names only where that one
is: names as common as `value` or `style` then link no DOM into a program
that has none. The web's are helder's own APIs as
a script sees them: `localStorage` and `sessionStorage` are
`helder.web.storage.Storage`'s (kept in the app's data folder, the
browser's localStorage on the web), `navigator.language` and `languages`
`helder.web.Navigator`'s; a program can import them typed instead
(`import {Storage, Navigator} from "helder/web"`). Each build says which it installs and each one's first
reason, and what of the engine it links as hxmc's reach keeps it
(`helder/tools/compiler/World.hx`):

    helder: script groups: canvas (getContext, src/main.ts:4), dom (document, src/main.ts:1)
    helder: linked: canvas

Within the built-ins every program has (Object, Array, String, Number,
Map and Set, Math, console), a member is installed where the program
spells its name (`helder.js.Named`: `-D helder.names`, Features.names; a
string literal counts, `o["map"]`), or where the runtime calls it by name
itself (`toString`, `then`, `next`, `join`...): a program that never
writes `replace` links no regular expressions, one that never writes
`console` no inspector (an uncaught value it threw is printed as a
string). A program that reflects on members (`getOwnPropertyNames`,
`Reflect`, `Proxy`) or installs every group has them all. An untyped
value crossing from helder's API is a promise (a task, an awaitable) or a
typed array (Bytes) once the program has those; until then it passes as
it is. The TypeScript counter (`tests/cli/ts-counter`) is in the size
lane beside the Haxe one.

package.json's `"helder": {"include": ["date"], "exclude": ["canvas"]}`
installs a group the names do not show (a script reaching it by a computed
name) or keeps one out (a dotted name's parts too); a name a program
spells of a group kept out is a warning at its line, as the call fails
when it runs.

`\p{...}` and `\P{...}` (u and v flags) read `js/RegexProperties.hx`,
generated by `js/properties.mjs` from node's own RegExp (the oracle's
Unicode version, 17.0 with node 24.16): every General_Category value and
group, Script and Script_Extensions, ECMAScript's binary properties, with
their aliases (84 KB of ranges; a program with an escape grows by about
100 KB native and wasm, others not at all: Features installs them where a
regular expression literal or a string has `\p{`). A regular expression
literal is parsed at compile time by the runtime's own parser
(`Regex.check`): one tsgo accepts and the runtime would refuse (the v
flag's set operations, properties of strings) is a TSHX001 at its line.

A `.json` file the program imports (`import data from "./data.json"`,
resolveJsonModule's) is a module whose default export is its value.

**Proxy** (`js/Proxies.hx`) is an object of its own kind (JsObject's
PROXY bit), callable where its target is, with an empty dictionary shape of
its own, so no site records one: every access takes the runtime's way,
which finds the bit and runs the handler's trap (all thirteen, each
result checked against the target's invariants as the specification does),
or the target's own operation without one. The runtime reaches a proxy's
internal methods through `Exotics`, set when Proxy is installed, so a
program that names no Proxy links none of them. A proxy of an array, or of
a typed class's instance, held where its type says an array or that
class's instance is a value of the type's representation, not one: it
diverges there (TSHX100); an `any` or `object` slot takes it. Reflect is
complete beside it: each function takes an object (else a TypeError) and
answers a refusal with false, `Reflect.set` with a receiver writing the
receiver's own property as the specification's [[Set]] does.
`Object.setPrototypeOf` and `__proto__` change an object's prototype (a
cycle, or an object that is not extensible, refused; a typed class's
locked prototype diverges), which moves the epoch the sites' records hold
by where the object was looked through.

`eval` and `Function` of source run it through an interpreter in the
runtime (`helder.js.eval`, helder/js/eval: a parser to bytecode and a loop
after QuickJS's, over the runtime's own values, objects and built-ins, so
compiled and interpreted code share them and call each other). A program
that names `eval`, or calls `Function` with anything but `"return this"`,
installs it (`Features`: `Seed.libInstallEval`) with every built-in, as
what the source names is known only when it runs; a program that does not
links none of it. The source is strict code in the global scope: `eval`
does not see the locals of the compiled code that calls it, and its own
declarations stay its own.

Excluded, with a diagnostic: `with`, `Intl`, dynamic
`import()`, `WeakRef` and `FinalizationRegistry`. WeakMap and WeakSet are
Map and Set underneath, their entries held strongly. hxmc's collector has
weak cells for foreign references only (`hxmc.rt.Foreign`: an Objective-C
or JNI object's), none for its own heap's. A WeakRef needs a cell the
collector does not trace and clears when its referent dies, in a minor
collection (or moves with the referent where it survives) and a major one,
natively and on wasm. A FinalizationRegistry needs to learn which
referents died: the cleared cells with their held values queued, drained
by the event loop between turns (cleanup callbacks never run inside the
collector). Weak semantics for WeakMap and WeakSet need ephemerons: a
value marked only once its key is, to a fixed point, the entry cleared
with the key. `deref`'s keeping its target alive until the job ends is
the runtime's own list, cleared at the microtask checkpoint. Not yet:
BigInt (and so BigInt64Array), `process` and node's other globals.

### CSS modules

Import a `*.module.css` file by a relative path or a `tsconfig.json` path
alias. The default export is a frozen map of scoped names. Its keys are
read-only and keep their CSS spelling, including dashes.

```tsx
import styles from './card.module.css'

const card = <div class={styles.card}>Card</div>
```

The build checks the generated types and registers the precompiled sheet
with the CSS cascade when the module runs. `composes` includes the
composed classes and registers their sheets first. Errors such as an
unknown composed class are reported in the CSS file. CSS imports require
the `.module.css` file extension.

A literal style attribute (`<div style="gap: 12px">`) is compiled when
the program is built, as Haxe's markup has it (`api/Styles.hx`: the
renderer's `styleOf`, CompiledSheet's for helder.engine.ui): no cascade is
linked for it. One a closed world can't hold, or a style made when the
program runs, opens the cascade.

Under `helder dev`, edits to a module or a composed sheet swap the sheet
in the running program. Changes to the exported names or the classes
they compose trigger a rebuild.

### Errors' stacks

```
RangeError: too few sides: 2
    at new Shape (src/shape.ts:3:19)
    at Shape.of (src/shape.ts:9:13)
    at async main (src/main.ts:4:9)
```

An error's stack is V8's, in the program's terms: the frames of the
program's own functions innermost first, their files
from the working directory of the build (as its diagnostics name them),
their lines and UTF-16 columns tsgo's, a frame's name as V8 makes it (a
function's, `Class.method`, `Class.get x`, `new Class`, `Object.m`, an
arrow's binding's or `<anonymous>`, the module's code `<anonymous>`). The
lowering gives each statement, call, construction, property and element
read and `await` its position (`Stmt.SPos`, its line and column in one
number: `js/Lines.hx`, as hxmc's table of lines has no columns) and each
function its name (`FuncInfo.display`), and hxmc's table of the program's
functions and lines (hxmc.StackTable, the one Haxe's stacks are named by)
names the frames. An error keeps its native stack when made (`new Error`,
and every error the runtime throws: a TypeError of a read of null, a
TSHX100 divergence) and writes its stack when first read (`js/Frames.hx`):
the runtime's frames left out, a run of helder's API between two of the
program's one `at <helder>` (a callback helder called). An error thrown
again keeps its stack, across awaits too. An async function waiting adds
its frame, `at async f (file:line:column)`, as V8's async stack traces do:
each awaits the one before (the promise it awaits knows it, its pending
await's frame is a constant the lowering wrote).

Uncaught, an error prints `Uncaught ` and its stack (the program's last
catch, an unhandled rejection's report), a value that is no error the value
and where it was thrown (kept at its `throw`, whatever catches and throws
it again on its way out: `Frames.throwing`); `helder dev`
shows them as the program writes them. `Error.stackTraceLimit` (10, read
when a stack is written) and `Error.captureStackTrace(o)` (o's stack from
here; constructorOpt is not honoured) are V8's. A small direct function or
method that hxmc inlines into its caller has no frame of its own (the copy
is named by the call's place in the caller): one with a `throw` of its own
is not inlined (marked as a try function, which hxmc never inlines), so the
frame making an error is kept. WebAssembly has no table of lines: there an
error's one frame is where its `new` ran (`Frames.site`, which `new` and
`throw` set) and then the async functions awaiting; an error the runtime
throws has only those. `console.log(error)` writes its text without the
stack (node writes the stack).

## What is built

- **TSX through the shared markup planner**: helder.markup's `Plan<E>`
  compiles Haxe's markup (`MarkupMacro.HaxeTarget`) and TSX (`lower/Tsx.hx`'s
  `TsTarget`) with the same decisions, so the two read the same, the
  lambdas aside. A hole that reads is bound (`{count() * 2}`), a
  component's Read prop is given as a function of its value, a renderer's
  boundary, a neutral element and a handler mean what they mean in Haxe.
- **The manifest** of the API, made from the Haxe types while the build is
  typed (each module's declaration class's), read by the lowering instead
  of generated call sites: no glue module, no Haxe written per program.
- **Generated declarations**: the `.d.ts` files come from the same Haxe
  types, with benmerckx/genes' declaration typing as the base.
- **Signals by static type**: a call of a value of type `Signal` reads,
  writes or updates by its argument's type; the function a signal comes to
  the program as, called dynamically, reads or writes (a function written
  into it a TSHX100 divergence, never an update).

```tsx
function Checkbox(props: {checked: Signal<boolean>, label: string}) {
  return <button role="checkbox" aria-checked={props.checked} onPress={() => props.checked(c => !c)}>
    <Show when={props.checked()}><icon name="check"/></Show>
  </button>
}
```

**Async:** a program of helder's API with promises or
timers runs its event loop on helder.core.async's (`Interop.hostLoop`: its
microtasks a checkpoint on the loop, its timers the loop's), which
helder.app.os's App turns between its frames and which commits helder.view's
writes at the end of each turn, so a write after an `await` commits
without a `flush()`. A promise is an Awaitable to the graph: a
computation returning one (`memo(async () => ...)`) is async, its value
the answer, what it reads before its first `await` tracked. A run
superseded cancels the async function's promise: the function resumes at
its pending `await` with an `AbortError` (its `finally` blocks run), the
async call it awaits is cancelled with it, and its rejection is nobody's
to handle. helder's own Awaitables (a task, an asset's load) come to the
program as promises.

```ts
const user = memo(async () => {
  const n = id()                      // tracked
  const r = await load(n)             // cancelled when id changes meanwhile
  return r.name
})
```

## Tests

`bun run test typescript` (tests/typescript): the IR checks, then every
program of `cases/` and `modules/` compiled by tsc and run on node (24), and
by helder's compiler natively and as wasm32-wasi, the outputs compared
(a module program's `node_modules` beside the JavaScript tsc writes:
`modules/packages`, packages typed by exports, by `main` and `types`,
untyped, importing a package, a subpath and a `module` field;
`modules/npm-*`, real packages as published, valibot 1.1.0, marked 15.0.12
and date-fns 4.1.0, MIT, their LICENSE.md kept, only the files the program
reaches, valibot's types a short file of what it uses); `standards/`
check themselves where node still differs from the specification;
`reject/` must fail with a diagnostic at the line it names; `diverge/` must
compile and stop with TSHX100 at the line it names. The declaration
files must be as the Haxe types make them (`declarations.mjs --check`,
helder's and tests/view's TestTypeScript's `helder/test-renderer.d.ts`),
and a build writes helder's again when stale (`stamp.mjs`: a copy
of src edited, built, written; built again, untouched; linked or installed
under node_modules, written into the cache).
`stacks/` (stacks.mjs) checks errors' stacks: each program compiled by tsc
with source maps and run by node, its frames in the program's files (name,
file, line, column) and the rest of its output the same as helder's, natively
(WebAssembly: where the `new` ran); `api.ts`, a callback helder's API calls,
against its output beside it.
`helder/` programs call helder's API and render TSX headless (tests/view's
TestRenderer), their output checked against `<name>.out`: `view.tsx`
(signals, a component, control flow, events), `holes.tsx` (holes and
attributes that read bound, a Read prop, a getter), `static.tsx` (helder.web's
static renderer, an island), `ui.tsx` (helder.engine.ui headless, `env()`), `async.ts`
(async functions on the graph: an async memo, a run cancelled, writes after
an await), `bytes.ts` (Bytes as typed arrays: ImageData, a PNG), `math.ts`
(helder's math types as helder/core/math's classes, by value), `scene.ts`
(helder/scene without a GPU: nodes, a camera, a light, a material and its
constructor's defaults, a fixed step). The 3d lane draws helder/scene's
frames from TypeScript (tests/3d/ts/frames.ts: examples/ts-scene's scenes,
against Haxe's goldens).

The lane needs node 24 or later. It also runs the TypeScript fuzzer's
seed 0 (tests/typescript/fuzz, its README: random programs that
type-check by construction, run by node and by helder, a difference
shrunk to a case of `cases/`); the fuzz lane runs it for minutes from a
random seed. A known failure in `cases/` is marked `// skip: <why>`.

`node tests/typescript/bench.mjs [--runs N] [--save dir] [--base dir] [names]`
times the programs of `bench/` compiled by helder's compiler against node,
bun's JIT (`bun build --compile`, when bun is installed) and their Haxe
versions (`bench/<Name>.hx`, by the same compiler), the minimum of N runs
each, interleaved; `--save` keeps the executables, `--base` times an
earlier `--save` beside them. The `app-*` programs are app-style code
(objects, strings, JSON, Map/Set, callbacks, classes, regular
expressions), with no Haxe version.
Linux x86-64, TypeScript's time over Haxe's: binary-trees 2.05, branded
21.5 (46.5 before branded numbers and constrained parameters were typed:
229 ms from 495), fibonacci 1.09, nbody 2.60, numeric-loop 3.89, primes
2.43, strings 2.82, vectors 2.03. What is left is mostly numbers in arrays
(a JavaScript array's elements are values, each a number boxed: Haxe's
Array<Float> holds them unboxed), integer loops (a TS number is a double;
Haxe's Int an int32) and allocation; small functions are inlined by hxmc's
inliner already (hxmc.Inline, on the IR this frontend makes: fibonacci is
at Haxe's speed).
