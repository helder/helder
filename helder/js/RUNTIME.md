# One runtime: retiring the old object model

Goal (owner, Dec 16): helder.js on `jit3` becomes one runtime, the
NaN-boxed engine (`Val`, `Heap`, `Gc`, `Ir`, `Vm`, `Rt`, `PromiseRt`,
`ProxyRt`, `RegExpRt`, `Host`, `jit/`), end to end. No bridge, no second
object model, no adapters, no performance regression.

This file is the inventory and the plan. It is updated as steps land.

## Decisions that are the owner's

What is not marked decided below is open. Work that depends on an answer waits for it;
everything else proceeds.

1. ~~What `helder/tools/tsc/lower` targets~~ **Decided by the owner,
   Dec 16:** the engine's `Heap` objects, the clean way. Compiled
   TypeScript makes and reads the engine's own objects, arrays, strings
   and functions; what TypeScript's checker infers and Haxe's static types
   say is used to compile ahead of time. No hxmc class per TS class, no
   second representation. Design: [Compiled TypeScript on the
   engine](#compiled-typescript-on-the-engine).
2. **How DOM bindings get their objects.** Today a wrapper is `JsDom
   extends JsObject` cached in the engine node's `script` field
   (`dom/Dom.hx:332-393`). `Host.newHostObj` stores the Haxe object in a
   side slot table keyed by a hidden symbol property (`Host.hx:118`).
   Options: (a) keep `Host`'s side table; (b) a host-object kind in
   `Val`'s header with an inline traced Haxe reference (one load, no
   property lookup, no slot table). Recommendation: (b). It is a
   GC/layout change visible to the JIT (coordinate with the JIT
   session).
3. **Intl, Regex, Dates, URL: ported or kept as pure-Haxe libraries.**
   `RegExpRt` already runs on the old `Regex`/`RegexParser`/`RegexMatcher`
   compiled code (`RegExpRt.hx:6-8`): those are pure Haxe over strings,
   not over `JsObject`. Recommendation: keep `Regex*`, `Intl`'s data and
   algorithms, `Dates`' calendar arithmetic, `Urls`/`UrlPatterns`'
   parsers as pure-Haxe libraries over Haxe types, with thin bindings in
   `Rt`. What must go is their `JsObject`/`Lib` surface, not their
   algorithms (AGENTS.md: never approximate a standard's data or
   algorithm, so these are reused, not rewritten).
4. **Frozen built-ins in compiled programs.** The old runtime freezes the
   built-ins' members for compiled TS (`Builtins.freezeBuiltins`, TSHX001
   at build time); the new one does not. Keep freezing on the new engine
   for compiled programs, or drop it?
5. ~~BigInt in the value encoding~~ **Decided by the owner, Dec 17:** a
   heap cell, as symbols are: a BigInt is a GC-allocated cell holding a
   sign and 30-bit limbs, the least first, with `BigInts.hx`'s limb
   arithmetic kept as the engine's (`BigNum.hx`). The value encoding does
   not change (its eight 16-bit tags are all taken: seven in use,
   `0xFFF8` reserved for x86-64's NaN). As built (Dec 17): the value is
   `T_SPEC | pointer`, exactly as a symbol's, told apart by its GC kind
   (`GC_BIGINT`), not `T_CELL` as first written: `T_CELL` marks a captured
   variable's box at run time (GET_CELL/SET_CELL, in both JIT tiers), so
   a BigInt there would be read as one. A faster path for small BigInts
   can come later inside the cell, without a new tag.

### Safety-relevant behaviour that moves (AGENTS.md)

Each is ported to preserve main's behaviour exactly, and listed here so
it can be checked. Any change of behaviour is a question for the owner.

- **CSP `'unsafe-eval'`**: main asks `Eval.allows` before `eval`, the
  `Function` constructors and string timers compile a string. On `jit3`
  the new VM's `eval`/`Function` (`Rt` `B_EVAL`/`B_FN_CTOR` →
  `Vm.evalCode`) did not ask. **Restored** (step 1 below): `Vm.canCompileStrings`,
  set by the host to `Eval.allows`; the Function constructor asks with
  main's source text. String timers throw a TypeError on the new engine
  (stricter than main): ported with the gate when timers move.
  WebAssembly's `'wasm-unsafe-eval'` check is in `wasm/WebAssembly.hx`
  and moves with it.
- **Realms and workers**: `structuredClone`, `postMessage`
  (`Globals.hx`, `dom/Messages.hx`, `dom/Workers.hx`, `dom/Shared.hx`):
  what crosses, what is copied, what is transferred and detached.
- **Users' data**: `dom/Cookies.hx`, `dom/Storages.hx`,
  `dom/IndexedDb.hx`, `dom/CacheStorage.hx`, `dom/ServiceWorkers.hx`:
  bindings only move; storage, clearing and partitioning stay where they
  are (`helder/web`, `helder/engine`).
- **What leaves the machine**: `dom/Fetches.hx`, `dom/Xhrs.hx`,
  `dom/WebSockets.hx`, `dom/EventSources.hx`, `dom/Navigators.hx`
  (sendBeacon): bindings only move.
- **Trust**: `crypto.getRandomValues`/`randomUUID`/`subtle`
  (`WebGlobals.hx`, `dom/Cryptos.hx`): same entropy source, same
  algorithms.

## Where things stand (Dec 16, verified)

### The two runtimes

| | old (to retire) | new (keep) |
| --- | --- | --- |
| values | `Dynamic`: `JsObject`, `JsFunction`, `JsArray`, `Accessor`, Haxe `Float`/`String`/`Bool` | NaN-boxed `I64` (`Val.hx`), off-heap `Heap`, own `Gc` |
| objects | `Values.hx` (`JsObject` with `Shape`, `slots`, `bits`), `Shapes.hx` | `Val.hx` Obj/Arr/Fn, shapes, dict mode; attributes in side tables (`Rt.hx:344-351`) |
| built-ins | `Builtins`, `Objects`, `Arrays`, `Strings`, `Numbers`, `Dates`, `Json`, `Collections`, `Promises`, `Proxies`, `Iterators`, `TypedArrays`, `Buffers`, `BigInts`, `Globals`, `WebGlobals`, `Intl`, `Urls`, ... installed by `Seed` | `Rt.init` (`Rt.hx:800-1261`), `PromiseRt`, `ProxyRt`, `RegExpRt` |
| code | `helder.js.eval.Run` (tree/bytecode interpreter, 3966 lines) | `Parser`→`Resolve`→`Ir`→`Vm`, Tier 1/2 JIT |

`Bridge.hx` joins them: browser, headless and edge run scripts on the new
VM, and every global outside `Bridge.NATIVE_ES` is an old object copied
or wrapped per value (`Bridge.toVal`/`toHaxe`): arrays, typed arrays and
buffers are **copied** across, plain VM objects **snapshotted**, so
neither side sees the other's later writes.

### The new engine alone (what test262 `--engine` measures)

- ~~**No global object.**~~ Done Dec 16: `Rt.globalObj`, its own
  properties `Ir.globals`' slots (as V8's property cells), `this` and
  `globalThis` as the spec has them. In the browser the window is still
  the old object (`globalThis`, `window`, `self`) until the DOM moves.
- **No BigInt** (no tag, no type), no `Iterator`, `WeakRef`,
  `FinalizationRegistry`, `AggregateError`, `EvalError`, `URIError`,
  `encodeURI*`/`decodeURI*`, `escape`/`unescape`, `structuredClone`,
  `Float16Array`, `BigInt64Array`/`BigUint64Array`, `Intl`, `URL`, ...
- **Functions**: `f.name` is undefined for every JS function (never set;
  `Proto.name` exists), `length` is not an own, deletable property.
- **Object model bugs** (Dec 16 inventory): ~~`Object.create` ignores its
  properties and maps an array or function prototype to null; a
  function's `FN_PROTO == NULL` means "default", so
  `setPrototypeOf(fn, null)` is lost~~ (fixed Dec 16); freeze/seal/preventExtensions do
  nothing to arrays and functions, and `isFrozen` etc. answer wrongly for
  them; `setPrototypeOf(array)` ignores extensibility and resets
  `ARR_FLAGS`; no wrapper objects (`new String("x")` is a primitive); the
  native `new` path drops `newTarget`; ~~Boolean has no prototype~~
  (Dec 16: `Boolean.prototype` with `toString`/`valueOf`; wrapper objects
  still to come). ~~Built-ins' static methods and `Math`'s members are
  enumerable~~ (Dec 16: `defBuiltin`, `defBuiltinConst`, `defToStringTag`). No
  `%GeneratorFunction%`/`%AsyncGeneratorFunction%` prototypes (Dec 16:
  `%AsyncGeneratorPrototype%`, `%AsyncIteratorPrototype%` and
  `%AsyncFromSyncIteratorPrototype%` are there).
- ~~Every function was a constructor with a `prototype`~~ (fixed Dec 16:
  `Rt.isConstructor`, `Proto.isCtor`/`protoKind`; the prototype property
  not configurable, read-only for classes and built-ins).
- **Missing methods**, among others: `Object.is/fromEntries/groupBy`,
  `Object.prototype.isPrototypeOf/propertyIsEnumerable/toLocaleString`,
  `Array.of`, `Array.prototype.at/copyWithin/findLast*/flatMap/toReversed/toSorted/toSpliced/with`,
  `String.fromCodePoint/raw`, `String.prototype.at/codePointAt/normalize/matchAll/localeCompare/...`,
  most of `Math` (`cbrt`, trig inverses, hyperbolics, `log2/log10/log1p/expm1/hypot`),
  nearly all of `Date.prototype` and `Date.parse/UTC`, the Set methods,
  `Error.prototype.toString`/`cause`, `%TypedArray%` and its `from/of/sort/...`,
  ArrayBuffer `resize/transfer/detached`.
- **Modules**: `ModuleRt.hx` loads, links and evaluates them on the
  engine alone (test262, `helder-js`); the browser's module scripts are
  still linked by the old `eval.Modules` through `Bridge.linkModuleGraph`
  (`Run.Ref` cells) until their host moves (CSP, SRI, import maps).

### test262 on the engine alone

`node tests/test262/run.mjs --engine`, the same 41871 tests as `--interp`:

| | pass | rate |
| --- | --- | --- |
| old runtime (`--interp`, the bar) | 41562 | 99.3% |
| engine, Dec 16 baseline | 16566 | 39.6% |
| engine, after step 2's first fixes | 16765 | 40.0% |
| engine, with e76156a merged (Speedometer fixes) | 18021 | 43.0% |
| engine, with the global object | 18372 | 43.9% |
| engine, with attributes in the object model | 18377 | 43.9% |
| engine, with `%TypedArray%` | 19945 | 47.6% |
| engine, with the error model | 23180 | 55.4% |
| engine, with functions' name and length | 24511 | 58.5% |
| engine, with `for_of_next`'s stack offset | 25287 | 60.4% |
| engine, with [[Construct]], `prototype`, static private methods | 26548 | 63.4% |
| engine, with built-ins' properties not enumerable | 26699 | 63.8% |
| engine, with async generators, `for await`, async `yield*` | 30329 | 72.4% |
| engine, with Array's iteration methods by the spec, HasProperty | 31115 | 74.3% |
| engine, with BigInt (values, operators, BigInt and its prototype) | 31293 | 74.7% |
| engine, with BigInt64Array, BigUint64Array, DataView's BigInt methods | 31544 | 75.3% |
| engine, with ES modules (`ModuleRt`) | 32561 | 77.8% |
| engine, with array element attributes, the mutating Array methods by the spec | 33387 | 79.7% |
| engine, with strict-mode refused writes, frozen functions | 33615 | 80.3% |

Largest failure clusters at baseline (`bin/test262/report-engine.md`):
reads of `undefined` (8118, mostly no global object / top-level `this`),
"Value is not a function" (1783, missing methods), a private-member
receiver check (1771), IR ops the VM lacks (`for await`, async
generators: 1886), a Haxe null access inside the runtime (881), BigInt
(715 parse + 468 BigInt64Array), modules (692), RegExp property escapes
(526).

## Consumers of the old object model

| consumer | size | what it uses | what replaces it |
| --- | --- | --- | --- |
| `helder/js/dom` (90 files) | 56k lines | `Bind`/`WebBind` (~1.9k calls), `Lib.*` (~2k), `JsObject`/`setOwn`/`Attr`/`Accessor` (~1k), `Builtins.*` (~600), `Promises` (~275), `TypedArrays`/`Buffers` (~135), `Realm` (89). 18 `JsObject` subclasses (Streams' 16, `JsDom`, `CtxStyleState`); exotic objects by old Proxies (`NamedProxy`, `Locations`) and `Indexed` hooks; `Shared.hx` patches shapes/slots | `Bind` over `Host` (one choke point: `iface`/`attr`/`op`/`self`/`wrap`); per-file port of direct `Lib` use, heaviest first: Streams, Fetches, Styles, ServiceWorkers, Workers, Frames, Animations, Nodes, IndexedDb |
| `helder/tools/tsc/lower` | the browser chrome and every TS program | `Seed` helper ABI (~130), `JsObject` subclassing, `JsArray` fields, `Site`/`Shape`/`Layout`, `Interop`, `Script` natives, `Groups` | owner decision 1 |
| `helder/js/wasm` | WebAssembly.hx 827 lines + WasmExec, WasmGc | `JsObject` (41), `setOwn`+`Attr` (43), `nativeFunction`, `Promises`, `BigInts`, `Buffers` | `Rt`/`Host` |
| `helder/web/host` | Realm, WindowScript, ServiceWorkerHost, ModuleGraph | `Seed.libInit`, `Promises` loop, `Builtins` freeze, `Eval`/`Modules`/`Scripts`/`Run` hooks, `Bridge.reset` | a resettable engine realm; module loader on `Ir` cells |
| `apps/headless`, `apps/edge` (`WinterGlobals` 22 installers), `apps/browser/engine/ContentProcess.hx` | | `Builtins.globals`, `Eval.script`, `Modules`, `Promises.runEventLoop`, `Run.trace` | `Host` and the new loop (`PromiseRt.loop`) |
| `helder/core/jobs`, `engine/css/CssModule.hx`, `scene/view/SceneRenderer.hx` | few lines | `Interop.toJs/toHaxe/keeping/hostLoop`, `Lib.get` | `Interop` over `Val` |
| `helder/js/eval` | | old-only: `Run`, `Slots`, `Functions`, `MappedArguments`, `Operators`, `StrRope`, `BytecodeCache`, `Inspector`; shared front end: `Parser`, `Lexer`, `Emitter`, `Resolve`, `Def`, `Op`, `Coalesce`, `Liveness`, `CodeCache`; host: `Scripts`, `ImportMap`, `Modules`, `Eval` | keep the front end, drop the `!helder_jit3` branches, delete the old-only files |
| tests | `test262/Interp.hx`, `wpt-web/WptWeb.hx`, `eval/Corpus.hx`, `size/EvalSize.hx`, `devtools/Browser.hx`, `web/streams` tests | `Seed.libInstallAll`, `Lib`, `JsObject` | `test262/Engine.hx` (this plan's step 1); the rest follow their subjects |

Engine-only, no old model: `helder/engine/ui`, `helder/pdf`,
`helder/platform` (mentions in comments only).

## Attributes in the object model

The next engine step, before built-ins with accessors. Today a property's
attributes live in string-keyed Haxe maps keyed by the object's address
(`Rt.propDescMap`, `nonEnumMap`, `objFlagsMap`), and one global switch,
`Rt.hasAnyAccessor`, tells the slow paths whether any accessor or
read-only property exists anywhere. Its cost when on (the nine programs,
instructions, forced on from startup): query_engine +38%, text_stats +7%,
linalg_fft +4%, automata +3%. A real program turns it on with its first
getter, and every built-in accessor (`%TypedArray%.prototype.byteLength`,
`Map.prototype.size`, `RegExp.prototype.flags`, `Symbol.prototype.description`,
...) would turn it on for all: today they are faked in `Rt.getProp` instead,
and `propertyHelper.js` (most of test262's built-ins) fails on
`%TypedArray%`'s missing accessors (8158 tests).

The design (V8's: attributes are the object's own):

- A property's attributes (not enumerable, not configurable, read-only,
  accessor) are 4 bits of its key word: bits 48-51 of a shape's `SH_KEY`
  (transitions keyed by key and attributes) and of a dictionary entry's
  key. The JIT reads neither (its dictionary probe runs only on objects
  whose header bit 0 is clear, which no object with attributes is).
- Shaped objects carry not-enumerable and not-configurable (class
  statics, errors' `name`/`message`, functions' properties keep their
  shapes and the JIT's guards); read-only and accessor properties make the
  object a dictionary, as today. (Since Dec 16 a new read-only data
  property stays in the shape: the object is flagged, so `setProp` checks
  attributes and `setPropICSlow` caches none of its writes.)
- An accessor's value is its getter/setter pair.
- Extensibility (`preventExtensions`, sealed, frozen) is a word of the
  dictionary's header (spare at `[36]`); those objects are dictionaries.
- The side tables and `hasAnyAccessor` are deleted; the slow paths test
  each object's header bit and its key's bits on the way up the chain.

Stages, each green: room for the attributes (done, Dec 16); the attribute
API over them, the side tables and `hasAnyAccessor` deleted (done, Dec
16); then the built-ins' accessors, `%TypedArray%` first.

As built (it differs from the first sketch above where measuring said
so): a shape's attributes are its `SH_ATTRS` byte, not bits of
`SH_KEY` (masking every key compared in `shapeFind` cost up to +1%); a
dictionary's are a lazily made byte per entry (`DICT_ATTRS`), not bits of
the entry's key (masking every probe cost text_stats +0.35%); an
accessor's value is a closure cell holding its pair, so reads recognise
it by its tag and need no attribute lookup. A `[[Set]]` of a new key asks
the prototype chain only when some object of it is flagged (header bit
0), cached per prototype and `protoEpoch`.

Known gaps this does not close: a failed write, delete or add (read-only,
not configurable, not extensible) is silently ignored in strict code
instead of a TypeError (the VM's set paths do not know the site's
strictness); arrays' and functions' integrity (freeze/seal) and
attributes on array elements.

## Compiled TypeScript on the engine

The owner's decision 1. Today `lower/` already compiles from the checker's
types: a `number` is an `F64`, a class instance an hxmc class with typed
fields under `JsObject`, an array a `JsArray`, a property access a guard
(the class, not deopted) then a field load, a store into a typed slot
checked (TSHX100). The same type knowledge now targets the engine's
representation instead:

- **Values.** In compiled code's locals and parameters, what the checker
  proves stays unboxed (`number` as `F64`, `boolean` as `Bool`); anywhere
  else, and wherever the type is not proven, a value is the engine's
  `I64` (`Val`): doubles are their own bits, so boxing a number is free
  and unboxing one is a tag test. Strings are the engine's (`Heap` Str):
  one string type in the program; a Haxe API taking `String` converts at
  the call, which the manifest's Haxe types make a static, known
  conversion (lower/Haxe.hx), never a runtime type switch.
- **Class instances** are `Heap` objects. Each class has its root shape,
  its declared fields in declaration order as the first slots (inline,
  then overflow), made once at startup, the way the VM's constructors'
  `ctorShape` is. `o.x` where `o`'s type is the class is a shape-id compare
  and a load at a constant offset; a different shape (the object was
  changed by page code, or is structurally typed but of another class)
  takes the engine's generic path (`Rt.getProp`), never a crash. A field
  whose type is `number` keeps a double's bits in its slot.
- **Object literals** get a shape per (keys, order) as today's layouts do;
  their accesses guard on it the same way.
- **Arrays** are the engine's `Arr`: `number[]` starts as the DOUBLE
  elements kind, which compiled code reads and writes directly after a kind
  check (as the JIT's fast paths do), any other kind through `Rt`.
- **Functions** are the engine's `Fn`s with a native entry: a known callee
  is called directly (as compiled code does now), a function value
  through the engine's call path, so page code and compiled code call
  each other with the same `Fn`. This needs a native-entry function kind
  in the engine (`Host.newNativeFn` today allocates an `Array<I64>` per
  call): `(self, args:Ptr, argc, newTarget) -> I64`, the builtins' ABI.
- **Inline caches** for what the types do not settle are the engine's
  `PropIC`s, the same records the interpreter and JIT fill, so a site is
  warmed by whichever code runs first.
- **The collector**: the engine's `Gc` scans native stacks conservatively
  and never moves objects (`Gc.hx:27`), so compiled code's locals need no
  stack maps; `I64`s kept in Haxe-side objects are explicit roots
  (`Host`'s root table).
- **Field representations in shapes** (later, with the JIT session):
  shapes record "double", "small int" or "object" for a field, so the JIT
  and compiled code skip tag tests on fields that keep one kind, for page
  code too.
- **Helpers**: `Seed`'s ~130 `helder_js_Seed_*` helpers are replaced by
  the engine's (`Rt`/`Host`, named once in `lower/` instead of by
  mangled name); `Interop`'s conversions become typed, per the manifest.
- **Built-ins**: compiled code calls the engine's built-ins. The
  frozen-built-ins question (decision 4) decides whether calls like
  `array.map` may be compiled to direct calls (today's `Direct.hx`).

Order: compiled TS talks to the DOM bindings, so the browser chrome moves
with them (step 5) or after; programs without the DOM (CLI tools,
`tests/typescript`) move first, once the engine's built-ins are at the
old runtime's test262 rate. Each step's gate adds startup, RSS and frame
timings of the browser chrome.

## Every engine-like piece: part of the engine, or deleted

One engine, everything on it (owner, Dec 16): the browser, headless, edge,
compiled TypeScript, test262, the tests and benchmarks. Nothing else that
runs JavaScript is kept beside it.

**Becomes part of the engine** (kept: the engine's own, or a pure-Haxe
library it binds):

| piece | as |
| --- | --- |
| `Val.hx` (`Val`, `Heap`), `Gc`, `Ir`, `Vm`, `Rt`, `PromiseRt`, `ProxyRt`, `RegExpRt`, `Host`, `jit/*` | the engine |
| `eval/Lexer`, `Parser`, `Emitter`, `Resolve`, `Def`, `Op`, `Coalesce`, `Liveness`, `CodeCache` | its front end (the `#if !helder_jit3` sides go with the old runtime) |
| `eval/Scripts`, `eval/ImportMap`, `eval/Modules`, `eval/Eval` | the host's script and module loading, rewritten over `Host` and `Ir`'s cells (no `Run.Ref`) |
| `eval/Inspector` | devtools' Runtime/Debugger domains, over the VM's frames |
| `Regex`, `RegexParser`, `RegexMatcher`, `RegexCase`, `RegexEscapes`, `RegexProperties`, `UnicodeProperties`, `properties.bin` | RegExp's compiler and matcher (already `RegExpRt`'s), minus their `JsObject` surface |
| `Numbers` (number texts), `Cases`, `Normalization`, `BigInts` (limb arithmetic), `Dates` (calendar), `Intl` (data and algorithms), `Urls`, `UrlPatterns`, `Base64Arrays` (codecs) | pure-Haxe libraries under `Rt` bindings (decision 3); their `Lib`/`JsObject` parts deleted |
| `Inspect` (console formatting), `Frames` (stack text), `Lines` (TS positions) | ported to read `Val`s |
| `Interop`, `Script` (natives) | rewritten over `Val` (decision 1 sets the ABI) |
| `dom/*`, `wasm/*` | bindings over `Host` (decision 2) |
| `apps/js` | the engine's shell (was `apps/jit3`; `apps/jit2`'s corpus moved in) |

**Deleted:**

| piece | replaced by |
| --- | --- |
| `Values`, `Shapes`, `Sites`, `Kind`, `Exotics` | `Val`'s objects, shapes and ICs |
| `Objects`, `Arrays`, `Strings`, `Symbols`, `Json`, `RawJson`, `Collections`, `Sets`, `Weaks`, `Iterators`, `Steps`, `Promises`, `Async`, `AsyncArray`, `Proxies`, `TypedArrays`, `Buffers`, `Globals`, `WebGlobals`, `Timing`, `Builtins`, `Direct`, `Named`, `Groups` | `Rt`, `PromiseRt`, `ProxyRt`, `RegExpRt` and their bindings (ported from these first: they encode the spec's details) |
| `Lib`, `Seed` | `Rt`/`Host`; the tsc helper ABI rewritten (decision 1) |
| `Bridge` | nothing: one model |
| `eval/Run`, `Slots`, `Functions`, `MappedArguments`, `Operators`, `StrRope`, `BytecodeCache` | the VM (`Ir`/`Vm`), its `Function` constructor, its arguments objects |
| `tests/test262/Interp.hx`, `manifest-interp.json` | `tests/test262/Engine.hx`, `manifest-engine.json` |
| the `helder_jit3` define | nothing: one side of each `#if` remains |
| `apps/jit2` | deleted Dec 16 (its corpus is `apps/js/test`, `apps/js/bench/programs`) |

## Order of work

Each step lands green (`bun run test`, `apps/js/test` against node 24,
test262 `--engine` never down, browser probe and tests, V8-v7, the nine
programs, `validate.mjs`), independently, on `jit3`.

1. **Measure the engine that runs.** `node tests/test262/run.mjs
   --engine` (`tests/test262/Engine.hx`): the built-ins, language/ and
   annexB on `Val`/`Rt`/`Vm` alone, nothing of the old runtime, a
   process a test. Gate `manifest-engine.json`. The bar is the old
   runtime's `--interp` rate (README). Restore the CSP gate for
   `eval`/`Function` on the new VM.
2. **The engine's own gaps, ported from the old built-ins** (they encode
   the spec's details): the global object; `Function` name/length;
   `Object.create`/`defineProperties`, `setPrototypeOf(fn, null)`;
   errors (`EvalError`, `URIError`, `AggregateError`, `cause`,
   `Error.prototype`); URI functions; `Object`/`Array`/`String`/`Math`
   statics and methods; wrapper objects and `newTarget`; freeze/seal for
   arrays and functions; `Date`; `Iterator`; `WeakRef`/`FinalizationRegistry`;
   BigInt (decision 5); `%TypedArray%`; `structuredClone`. Each moves
   the global out of the Bridge (`NATIVE_ES`) as it lands.
3. **Module loading on the engine**: linking on `Ir` cells, without
   `Run.Ref`; then `Scripts`/`ImportMap` hosts call `Host`.
4. **`Interop` over `Val`**: `core/jobs`, `css`, `scene`.
5. **DOM bindings** (decision 2): `Bind` over `Host`, then the files,
   heaviest first, Streams' classes as host objects; `NamedProxy`/`Location`
   as `ProxyRt` or native exotic hooks; `Shared.hx` over `Val` shapes.
   Typed arrays and buffers become shared views, not copies.
6. **wasm**, **web/host**, **apps** (headless, edge, browser content
   process).
7. **tsc lowering** onto `Heap` objects ([design](#compiled-typescript-on-the-engine)) and `Seed`'s ABI replaced; the native-entry `Fn` kind lands with step 2.
8. **Delete**: `Values`, `Objects`, `Arrays`, `Strings`, `Builtins`,
   `Lib`, `Seed`, `Promises`, `Proxies`, `Collections`, `Json`, `Numbers`,
   `Iterators`, `Shapes`, `Inspect`, `Interop` (old), `Globals`,
   `WebGlobals`, `Bridge`, `eval.Run` and the old-only eval files,
   `test262/Interp.hx`; the `#if helder_jit3` branches in the front end.

## Log

- Dec 17: a refused write throws in strict code (PutValue): a read-only
  property or element, an accessor without a setter, an object, array or
  function not extensible, a read-only or non-shrinkable length, a
  primitive's property, a proxy's falsy `set`. Strictness comes from the
  write's inline cache (its function's id, `PIC_OWNER`/`EIC_OWNER`), kept
  in `Rt.writeOwner` by the slow write paths on the branches that can
  refuse and read only in `Rt.refusedWrite`; inline cache hits never cover
  a refused write, so the JIT needed no change (the JIT session's design).
  Reflect.set answers false for a refused write. Functions: writes honour
  their properties' attributes (they ignored them), freeze/seal/
  preventExtensions/isFrozen/isSealed/isExtensible. Math.min/max's -0.
  Not yet: strict `delete` of a non-configurable property (80.3%).

- Dec 17: array elements with attributes (reported by the JIT session):
  an array frozen, sealed or not extensible, or with an element of other
  attributes (an accessor, a read-only element) or a read-only length, has
  slow elements (`Val.ARR_FLAG_SLOW_ELEMS`, always `ELEM_HOLEY`, so only a
  store to that kind tests the flag). An element with attributes of its own
  lives in the array's properties object, a hole in the data; the array's
  state (`DF_*`) is that object's too. [[Set]], [[Delete]], ArraySetLength,
  ArrayDefineOwnProperty, descriptors, own keys (index order, `length`),
  SetIntegrityLevel/TestIntegrityLevel, preventExtensions for arrays; a
  typed array with elements cannot be frozen or sealed, its elements not
  deleted. Array.prototype's push, pop, shift, unshift, splice, reverse,
  fill and sort by the spec (Set/DeletePropertyOrThrow throw) for such
  arrays and for array-likes (`ArrayRt.mutate`; they returned undefined
  on an array-like); a plain array keeps the fast paths, moved out of
  `callBuiltin` into `Rt.arrayChange` (their code had grown every builtin
  call's frame). `a[-1]` a property; `super.x` by the spec. JSON.stringify
  dropped a dictionary object's index keys after a delete. One test262
  test now fails for a gap that was hidden: `arguments` is an array here,
  so `delete arguments.length` is refused (79.7%).

- Dec 17: ES modules on the engine (`ModuleRt.hx`): a module's bindings
  are the engine's cells (imports point at the exporter's cell, no
  `Run.Ref`); Link and Evaluate as ECMA-262 16.2.1.5 has them, cycles
  and top-level await included (InnerModuleLinking/Evaluation,
  AsyncModuleExecutionFulfilled/Rejected, GatherAvailableAncestors);
  ResolveExport with `export *` and ambiguity; `import()` and
  `import.meta`. A namespace object is, for now, a proxy with native
  traps over a non-extensible null-prototype target (its [[Get]],
  [[Set]], [[Delete]], [[DefineOwnProperty]], [[OwnPropertyKeys]] by
  the spec), until the object model has native exotic hooks. The host
  (`ModuleRt.host`: resolve and fetch) is the file system for
  `helder-js` and test262 (`ModuleFiles.hx`: relative and absolute
  specifiers, bare ones a TypeError). The browser does not use it yet:
  its module host (CSP, SRI, import maps, fetch) moves in its own
  commit. Also: `Object.keys`/`getOwnPropertyNames`/`isExtensible`/
  `preventExtensions` through proxies' traps; assignment to a constant
  or an import throws a TypeError (it threw a string).
  `language/module-code` 565/595; left: TDZ (the IR drops the `*_check`
  ops: next), strict-mode failed `delete`/writes not throwing, an
  anonymous default class's name (77.8%).

- Dec 16: inventory; test262 `--engine` runner (39.6%); CSP gate for
  `eval` and `Function` on the new VM restored (it was open on jit3:
  checked in the browser); `Object.create`'s properties,
  `ObjectDefineProperties`, `setPrototypeOf(fn, null)` (40.0%).
  Gate note for this machine: tests/browser's wheel-scroll check fails
  before and after.
- Dec 16: the global object (43.9%); computed keys in object literals
  are defines; GlobalDeclarationInstantiation's checks; eval's `this`
  and strictness. The JIT session is asked for the matching JIT paths
  (accessor/read-only globals, the define, `GLOBAL_DECL`).
- Dec 17: BigInt (decision 5): `BigNum.hx` (the limb arithmetic, from
  `BigInts.hx`), `BigIntRt.hx` (cells, operators, ToBigInt, `BigInt`,
  `asIntN`/`asUintN`, the prototype); literals (the parser's BigNum, Ir's
  constant); ToNumeric in every numeric operator (`Rt.numericBinary`,
  `Rt.numericUnary`: the JIT's slow paths are to call them); equality,
  comparison, Map keys, typeof, JSON, `Number(1n)`, the Bridge. Under
  the JIT, bitwise operators, shifts, unary `-`/`~`, `**`, `++`/`--` and
  `===` on two BigInts still need the JIT session's change (they have the
  list). Not yet: `Object(1n)` (no wrapper objects) (74.7%).
- Dec 17: BigInt64Array and BigUint64Array (element kinds 15 and 16:
  read as BigInts, written through ToBigInt), DataView's
  get/setBigInt64 and get/setBigUint64. A typed array's element write
  now converts its value (ToNumber, or ToBigInt) before the bounds are
  checked, as IntegerIndexedElementSet does: a string or an object was
  stored as 0. Reflect.set on a typed array with another receiver and an
  index outside it is true, nothing converted. Still missing for every
  typed array: `%TypedArray%.from`/`of` (75.3%).
- Dec 16: Array.prototype's iteration methods (forEach, map, filter, some,
  every, find*, reduce*, indexOf, lastIndexOf, includes, at) by the spec in
  `ArrayRt.hx`, ported from `Arrays.hx` (ToObject, LengthOfArrayLike,
  HasProperty/Get, ArraySpeciesCreate, CreateDataPropertyOrThrow), with
  dense-array fast paths; %TypedArray%'s with their own ids
  (ValidateTypedArray, TypedArraySpeciesCreate). `Rt.hasProperty`, which
  the `in` operator now uses (through prototypes that are arrays,
  functions or proxies; a host object's own items; a primitive a TypeError, now that both JIT tiers check after IN_OP). `@@species` getters;
  `constructor` on the eleven built-in prototypes that had none;
  `new Array` and subclasses honour newTarget. A built-in whose
  properties became a dictionary (an accessor) has them marked as a
  prototype's, so that reads are cached by value per epoch. Gaps: an array index defined with attributes other
  than the defaults stays in the side properties (dictionary elements
  are to come); `Array.from`/`of` ignore `this` (74.3%).
- Dec 16: async generators (a queue of requests; `next`/`return`/`throw`
  return promises; the body runs on the async functions' machinery, an
  await suspending it, a yield settling the head request), `for await`
  (GetIterator with the async hint, CreateAsyncFromSyncIterator), an
  async generator's `yield*`; their prototypes. The IR had no
  `for_await_of_start` (1984 tests) (72.4%).
- Dec 16: built-ins' properties as ECMA-262 18 has them: statics and
  `Math`/`JSON`/`Reflect` members not enumerable; `Math`'s and `Number`'s
  constants and the well-known symbols not writable or configurable;
  `@@toStringTag` on `Math` and `JSON`. A new read-only data property now
  stays in its object's shape (flagging the object, whose writes are
  then not cached) instead of turning it into a dictionary (63.8%).
- Dec 16: `for_of_next`'s stack offset (array-pattern rest and member
  targets crashed: 60.4%). [[Construct]]: only plain functions, classes,
  the built-in constructors, and bound functions and proxies of them;
  the `prototype` property by function kind (none on arrows, methods,
  async functions; generators' inherit `%GeneratorPrototype%` and their
  objects inherit it), not configurable, read-only for classes and
  built-ins; `class extends` reads it. Static private methods (the brand
  on the class), `#m in o` for methods; a class's brand is kept on its
  home object, not in a table keyed by address (63.4%). Host functions
  stay constructible until the DOM moves.
- Dec 16: functions' name and length as own properties (virtual until
  redefined), inferred names at compile time; methods defined, not
  assigned (58.5%).
- Dec 16: the errors (Error, the native errors, EvalError, URIError,
  AggregateError; prototypes, newTarget, cause, Error.prototype.toString),
  moved out of the Bridge (55.4%).
- Dec 16: `%TypedArray%`, its prototype's accessors, a prototype per
  kind (47.6%); typed arrays from the DOM get their kind's prototype.
- Dec 16: attributes in the object model (stages 1-2): the side tables
  and `hasAnyAccessor` deleted; SetIntegrityLevel/TestIntegrityLevel per
  property. Startup -8.9% instructions, automata RSS -21%.
- Dec 16: `apps/jit3` is `apps/js` (`bin/helder-js`), `apps/jit2`'s corpus
  moved into it; `apps/js/test` matches node 24 on all 240 runs.
