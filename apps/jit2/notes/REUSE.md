# Reusing helder's JS runtime in jit2: what exists, what's missing, and how to share it

Checkout: `/tmp/claude-0/s/968213425681/scratchpad/wt` at `c73cb28`. This was read-only research: nothing was built or run except
`grep`/`strings` on the existing `bin/helder-jit2`. Paths are relative to the checkout unless they start with `node_modules/@hxmc/source/`.
Line counts come from `wc -l`.

## 0. Three facts that shape everything else

1. **jit2 already compiles against all of helder.** `apps/jit2/build.mjs:45` passes `-cp ROOT` together with `-dce full`, so any
   `helder.js.*` module can be imported, and dead-code elimination drops what isn't used. jit2 already calls helder code
   directly: `Rt.toStr` uses `helder.js.Numbers.text` (`apps/jit2/src/Rt.hx:164`), and the bytecode comes from
   `helder.js.eval.Parser/Resolve`.
2. **A large part of helder's runtime is already linked into `bin/helder-jit2`.** The reason is that the shared parser
   validates regex literals at parse time with `Seed.libRegExp` → `Regex.compile` (`helder/js/eval/Parser.hx:976`,
   `helder/js/Seed.hx:730`), and it stores BigInt literals as `JsBigInt` constants (`Parser.hx:965`). Running `grep -c -a` on the
   stripped binary finds these strings: "Maximum regular expression backtracking exceeded" (RegexMatcher), "Invalid flags
   supplied to RegExp", "Maximum BigInt size exceeded", "Cannot mix BigInt", "toPrecision() argument" (Numbers.setup) and
   "NFKC". It does not find "Coordinated Universal Time" (Dates), "Do not know how to serialize a BigInt" (helder's JSON
   writer) or "Intl". So for RegExp, BigInt and Numbers, reuse costs **almost no extra binary size**. I can't fully attribute
   which call pulls each string in, because the binary is stripped.
   - Side note: `build.mjs:36` only watches `apps/jit2/src` and `helder/js/eval` to decide whether to rebuild. An edit to
     `helder/js/Numbers.hx`, or to any new shared module under `helder/js/`, won't trigger a jit2 rebuild unless `--force`
     is passed. This needs fixing before any extraction.
3. **Both engines use the same string type and the same word encoding.**
   - jit2 strings are hxmc `String` objects: `W.str(s) = cast s` (`Rt.hx:315`), and `isStr` tests type index 16/17 (`Rt.hx:47`).
     helder strings are the same Haxe `String` (`helder/js/Values.hx:4-5`). In both, a string is UTF-16 code units, stored
     either one byte per unit (`T_STRING1`=17, Latin-1) or two bytes per unit (`T_STRING`=16)
     (`node_modules/@hxmc/source/hxmc/std/hxmc/rt/Str.hx:13-24`).
   - So any helder function of type `String → String`, `String → Float` or `String → Array<Int>` works on jit2 strings with
     **zero conversion**. The one exception is helder's `StrRope` (`helder/js/eval/StrRope.hx`). It exists only inside
     helder's eval slots and is flattened before reaching built-ins, so it doesn't matter for jit2.
   - jit2's value word is hxmc's own encoding for type-parameter values (refs below 2^48, double+2^49, `0xFFFF<<48|int32`;
     hxmc docs "Values of type parameters", `scratchpad/hxup/docs/hxmc.md:891-1000`). jit2 adds small "special" words
     (2/6/7/10/0) inside the reference range. hxmc code must never dereference those, which is exactly what jit2's `W`
     abstract over `Dynamic` already guarantees (`Rt.hx:313-320`).

---

## A. Where helder implements each area, and how values get in and out

Legend: **pure** means only String/Float/Int/Array in and out. **Dynamic** means helder's value model (`Dynamic`: `Float`,
`String`, `Bool`, `null`, `Seed.undefinedValue`, `JsObject`). **objects** means it reads or writes `JsObject`, `Shape`, `JsArray`,
`Sites`. **throws** means it raises errors through `Lib.error`, which throws `Builtins.makeError(...)`, a helder `JsObject`
(`helder/js/Lib.hx:22`).

### A1. Number → string (including shortest round-trip)
| Function | file:line | Access |
|---|---|---|
| `Seed.numberText(v:Float):String`: int fast path, integers below 2^53 by digits, otherwise `Numbers.text` | `helder/js/Seed.hx:49` | pure |
| `Numbers.text(x:Float):String`: hxmc's `Std.string(Float)`, plus a power-of-two fix (17 → 16 digits when that round-trips) | `helder/js/Numbers.hx:271` | pure |
| `Numbers.format(digits, exponent)`, `digitsOf(text)`, `increment(d)` | `Numbers.hx:296, 304, 126` | pure (private) |
| The real shortest-digits engine: hxmc runtime `FloatText.format` (Schubfach, plus exact search for the 2 smallest subnormals; JS `Number::toString` layout) | `node_modules/@hxmc/source/hxmc/std/hxmc/rt/FloatText.hx:1-24, 752 (format), 642 (schubfach)`; 850 lines | pure (runtime) |

### A2. String → number
| Function | file:line | Access |
|---|---|---|
| `Seed.numberFromString(value:String):Float` (StringToNumber: Clinger fast path, 0x/0o/0b converted exactly, then `Std.parseFloat`) | `Seed.hx:165` (private) | pure |
| `Seed.whitespace(c:Int):Bool` | `Seed.hx:159` | pure |
| `Numbers.parseInteger(s:String, radixValue:Dynamic):Float` (parseInt) | `Numbers.hx:385` | radix is `Dynamic` (uses `toInt32(Dynamic)`) — a small seam |
| `Numbers.parseDecimalPrefix(s:String):Float` (parseFloat) | `Numbers.hx:417` | pure |
| Correctly rounded decimal parse: hxmc `FloatText.parse` (strtod-exact, big-int compare) | `FloatText.hx:248` | pure (runtime) |

### A3. toFixed / toPrecision / toExponential / toString(radix)
`Numbers.setup()` (`Numbers.hx:11-54`) wraps each of these in closures over `Dynamic` (it uses `toIntegerOrInfinity(Dynamic)`,
`Lib.hx:1315`, and `error`). The math underneath is pure but private:
- `fixed(x:Float, f:Int):String` (`Numbers.hx:142`). It has an exact Int64 fast path, `scaled(x, f)` (`:194`), for x·10^f below 2^63 and f ≤ 27,
  and otherwise falls back to `exact()` (`:57`), a base-10^7 limb expansion.
- `rounded(x, p):{digits, exponent}` (`:228`), `shortest(x)` (`:261`), `radixText(value:Float, radix:Int):String` (`:332`, V8's
  DoubleToRadixCString, which handles fractions).
- `half`, `round`, `math` (`:450, 473, 481`): pure Float math. `round` is the spec-correct Math.round.
- File size: 538 lines.

### A4. JSON (`helder/js/Json.hx`, 586 lines; `RawJson.hx`, 29 lines)
- **Parser (class `Json`)**
  - `new Json(s)`, then `document()`/`value()`/`bare()` (`Json.hx:61, 76, 84, 95`).
  - **Objects:** `parseObject()` (`:117`) builds `JsObject` and reuses recent helder `Shape`s, writing slots `s0..s3`/`slots` directly
    (`:117-173`, `shapeOf` `:188`).
  - `parseArray()` (`:199`) builds `Seed.libNumberArray`/`array`.
  - Revivers: `revive` (`:36`) with `context.source`.
  - **Pure leaves:** `number():Float` (`:229`, an exact path for ≤15 digits without an exponent, then `Std.parseFloat`), `digits()`
    (`:265`), `string():String` (`:275`, a zero-copy substring when there's no escape). These are instance methods sharing the
    `s`/`i` cursor, and `fail()` (`:65`) throws.
- **Writer (class `JsonWriter`, `:412-586`)**
  - Writes into one `StringBuf`.
  - `write(v:Dynamic, indent)` (`:445`); `prepare(holder, key, index, v)` (`:429`, toJSON via a `Sites` cache, replacer, wrapper unwrap).
  - `elements` (`:515`) reads `JsArray.nums/items` directly. `fields` (`:565`) iterates a plain object's `Shape` slots and caches
    quoted keys **per shape** (`quotedKeys`, `:553`, stored on `shape.json`).
  - **Pure leaves:** `Json.quoted(b:StringBuf, s:String)` (`:342`, which uses the hxmc intrinsic `StringBuf.addJsonString` and handles
    lone surrogates itself), `Json.quote(s)` (`:335`), `JsonWriter.digits(k:Int)` (`:495`) and `decimals(n:Float)` (`:469`)
    (≤3 decimals below 2e6, written without building a string).
  - Everything else is **Dynamic + objects + throws**.

### A5. Date (`helder/js/Dates.hx`, 467 lines; `helder/core/Now.hx`, 56 lines; Intl's DateTimeFormat)
- **Time math:** all pure `static function (Float...) : Float/Int`, but private. `day`, `yearFromTime`, `monthFromTime`,
  `dateFromTime`, `weekDay`, `makeTime`, `makeDay`, `makeDate`, `timeClip` (`Dates.hx:26-96`).
- **Local time zone:**
  - `offsetAt(t)` (`:99`): a 6.2-day block cache over `systemOffset` = `-Date.fromTime(t).getTimezoneOffset()` (`:109`), with an
    override from `helder.core.Now.zone/offset/system` (`Now.hx:23, 29`).
  - `localTime`, `utc` (`:119, 121`).
  - This is global state, not tied to helder's values: pure Float → Float.
- **Formatting:** `iso(t):String` (public, `:141`), `zone`, `zoneName`, `dateString`, `timeString`, `localeDate`, `localeTime`
  (`:147-176`). All pure Float → String.
- **Parsing:** `Dates.parse(s:String):Float` (public, `:179`), plus `parseIso` (`:197`) and `parseLoose` (`:264`). Pure.
- **Tied to helder:** only `JsDate extends JsObject` (`:6`), `thisTime(t:Dynamic)` (`:321`), `make` (`:326`) and `setup()` (`:332-467`:
  argument coercion, setters, toPrimitive).
- Intl (`helder/js/Intl.hx`, 1988 lines): `formatDateTimeParts(f:JsDateTimeFormat, utcMs)` (`:1067`) builds `JsObject` parts.
  `parseTimeZone`/`formatOffsetZone` (`:885, 916`) are pure.

### A6. Unicode
- **Case mapping:** `Cases.upper(s:String):String` / `Cases.lower(s:String):String` (`helder/js/Cases.hx:31, 42`; 111 lines). Pure.
  - BMP simple mappings come from hxmc's own `String.toUpperCase/toLowerCase` (runtime `hxmc/rt/CaseMap.hx`).
  - Cases adds SpecialCasing (`SEVERAL`), supplementary-plane runs (`RUNS`) and Final_Sigma.
  - **Caveat:** `ignorable()` (`Cases.hx:105-110`) is described as "Case_Ignorable's common ones", i.e. a hand-picked subset of
    the property. Under AGENTS.md ("never approximate a standard's data") this should be flagged before spreading it to a
    second engine, not quietly copied.
- **Normalization:** `Normalization.normalize(value:String, form:String):String` (`helder/js/Normalization.hx:72`; 114 lines). Pure.
  It reads UCD tables from `helder/engine/text/unicode/NormalizationData.hx` (decompositions.bin). Lone surrogates pass through.
- **Unicode property tables:** `UnicodeProperties.lookup(name):Null<Array<Int>>` (`helder/js/UnicodeProperties.hx:12`; 116 lines),
  backed by the embedded, compressed `RegexProperties.data()/aliases()` (`RegexProperties.hx`, `properties.bin`). Pure.
- **Identifier tables:** the lexer `helder/js/eval/Lexer.hx` (1300 lines) is already shared, because jit2 uses helder's parser.
  `RegexParser.identifier` uses `UnicodeProperties` ID_Start/ID_Continue (`RegexParser.hx:287-291`).
- **UTF-16 helpers:**
  - `Strings.wellFormed(s, test):Dynamic` (`helder/js/Strings.hx:217`): pure logic, but returns Bool or String as Dynamic, so it
    needs a trivial split into two functions.
  - `Strings.collate(a, b):Int` (`:346`, localeCompare): pure.
  - Surrogate handling is inlined in Cases, Normalization, RegexMatcher (`high/low/pair`, `RegexMatcher.hx:194-211`) and
    `Json.quoted`.

### A7. BigInt (`helder/js/BigInts.hx`, 477 lines)
- **Representation:** `JsBigInt { neg:Bool, mag:Array<Int> }`, 30-bit limbs (`BigInts.hx:9-20`). It is a plain Haxe class, not a `JsObject`.
- **Arithmetic is pure over `JsBigInt`:**
  - `parse(raw:String):Null<JsBigInt>` (`:139`), `format(b, radix):String` (`:186`).
  - `add/sub/mul/div/mod/pow/shift/bitwise/not/inc/negate/compare` (`:357-460`), plus `ofNumber`, `toFloat`, `ofInt64`, `toInt64`.
  - It **throws** through `error()` in `sized` (`:395`), `nonZero` (`:397`) and `mixed` (`:71`).
- **Dynamic:** `is(v:Dynamic)` (`:69`), `toBigInt(v:Dynamic)` (`:82`), `order(a, v:Dynamic)` (`:367`), `self(t:Dynamic)` (`:74`), `setup()`.

### A8. RegExp (helder/js: `RegexParser.hx` 637, `RegexMatcher.hx` 415, `RegexCase.hx` 105, `UnicodeProperties.hx` 116, `RegexProperties.hx` 18, `Regex.hx` 1411, `RegexEscapes.hx` 33)
- **Parser:** `RegexParser.parse(source:String, flags:String):{program:RxNode, groups:Int, names:Array<String>}` (`RegexParser.hx:94`).
  The AST `enum RxNode` is at `:5`. Errors are `throw new RegexSyntax(msg)` (`:25, 101`), a plain class. The Unicode property
  hook is the static `properties:String->Null<Array<Int>>` (`:39`). **Pure.**
- **Matcher:** `new RegexMatcher(program, groups, unicode)` (`RegexMatcher.hx:46`), `match(s:String, k:Int, groups):Null<Array<Int>>`
  (`:149`), `matchInPlace`, `capStart/End`. It is a backtracking VM with an explicit choice stack. The only coupling is
  `Lib.error("RangeError", "Maximum regular expression backtracking exceeded")` (`:371`).
- **Case folding:** `RegexCase.canonical/close/has` (`RegexCase.hx:22, 63, 95`). Pure.
- **Compiled pattern plus accelerators:** `class Compiled` (`Regex.hx:42-683`). It holds first-char sets, SIMD kernels over hxmc
  strings (`@:hxmc.kernel scanPairKernel/spanKernel/scanOneKernel`, `:423-538`), the literal prefix, the "linear" no-backtrack path,
  and `attempt(s:String, k:Int):Null<Array<Int>>` (`:673`). The coupling is **only** `groupShape:Null<Shape>`
  (`:94`, built with `Shapes.literal` at `:204`, used for helder's match-result `groups` object) and the constant `Regex.UNICODE` (`:101`).
- **The cache** `Regex.compiled(source, flags)` (`:728`, private) validates flags with `error()`.
- **Tied to helder:** `JsRegExp`/`JsMatches extends JsObject` (`:14, 23`), `exec`/`execCaps`/`result`/`captures`/`groupsOf`
  (`:779-966`), `split`/`replace`/`matches`/`replaceAll` (`:1142-1342`), `legacy()` RegExp.$1 and so on.
- **`expand` (GetSubstitution):** `expand(replacement:String, matched:String, str:String, position:Int, captures:Array<Dynamic>, named:Dynamic):String`
  (`Regex.hx:1344`). The logic is pure, but `captures` and `named` are Dynamic.

---

## B. What jit2 has today (`apps/jit2/src`; Lib.hx 2541, Rt.hx 327, Obj.hx 436 lines)

Natives are installed in `Lib.init()` (`Lib.hx:165-241`). Not present at all: RegExp, Date, BigInt, Map/Set, Symbol, Intl,
`String.prototype.{normalize, localeCompare, codePointAt, at, match, search, matchAll}`, `String.fromCodePoint`,
`Number.prototype.{toPrecision, toExponential}`, and `Number.isInteger` etc.

| Area | jit2 implementation | Gaps, rejections and correctness issues |
|---|---|---|
| Number → string | `Rt.toStr` (`Rt.hx:161-165`): ints via `Std.string(Int)`, doubles via **`helder.js.Numbers.text`**, ±0 → "0" | **Already shortest round-trip** (hxmc Schubfach plus helder's power-of-two fix). It skips `Seed.numberText`'s integer-double fast path (2^31 ≤ \|x\| < 2^53). This is a minor speed question only, and helder's comment at `Seed.hx:47-48` about slow big-int digits may predate Schubfach (unsure). |
| String → number | `Rt.stringToNumber` (`Rt.hx:199`), `strSpace` (`:246`), `radixValue` (`:250`); `parseFloatW` (`Lib.hx:1950`); `parseIntW` (`:1986`) | A near-duplicate of `Seed.numberFromString`/`Numbers.parseDecimalPrefix`/`parseInteger`, with its own correct handling. It lacks helder's no-allocation fast path for plain decimals (`Seed.hx:166-183`): jit2 always trims and runs `substring`, and inserts digits around "." before calling `Std.parseFloat`. |
| toString(radix) | `numberToString` (`Lib.hx:2040`) | **Rejects** non-integers and \|x\| ≥ 2^53 with a TypeError (`:2050`). helder's `radixText` (`Numbers.hx:332`) covers every case. |
| toFixed | `numberToFixed` (`Lib.hx:2110`) plus `exactDecimal` (`:2064`, base-10^4 limbs, always exact) | Correct, but always runs the slow path. helder's `fixed` has the Int64 `scaled` fast path. |
| toPrecision / toExponential | none | missing |
| Math.round | `mRound` (`Lib.hx:893`): `Math.ffloor(x + 0.5)` | **Wrong** for 0.49999999999999994 (gives 1, should be 0). Wrong for odd integers in [2^52, 2^53) (x+0.5 rounds to even). Gives +0 instead of **-0** for x in [-0.5, -0) (`ofNum` turns 0 into an int, `Rt.hx:36-41`). `helder.js.Numbers.round` (`Numbers.hx:473`) is correct and pure. |
| JSON.parse | `jsonParse` (`Lib.hx:1772`), `class JsonParser` (`:2354-2541`) builds jit2 objects with `Obj.newPlain`/`Obj.setProp`/`Obj.setElem` | Works. **Rejects** a reviver that returns undefined for an object property (`:1801`). Every key goes through `StringBuf`, so there is no zero-copy substring for unescaped keys and values. Every property goes through `setProp`, with a shape-transition map lookup each time and no reuse of recent shapes. Numbers go through `stringToNumber(substring)`. The error message differs from helder's/V8's. |
| JSON.stringify | `jsonStringify` (`Lib.hx:1810`), `serializeProperty` (`:1842`), `quoteJson` (`:1865`), `serializeObject` (`:1899`), `serializeArray` (`:1917`), `JsonState` (`:2320`) | Correct core, but structurally slower than helder's writer. It builds an `Array<String>` of parts per container and calls `join`; recomputes `enumerableOwnKeys` (with a sort) per object (`:1749`); quotes every key every time (no per-shape cache); goes through `getKey`→`getProp` per property instead of reading slots; and makes `Std.string(i)` per array index. No BigInt/RawJSON/wrapper unwrap (jit2 has no wrappers). |
| Date | none | missing (`Date` isn't a global) |
| Case mapping | `caseW` (`Lib.hx:2279`) | **Rejects** any non-ASCII text (`:2285`). `Cases.upper/lower` (pure) would replace it with a single call. |
| Normalization / localeCompare / well-formed | none | missing |
| BigInt | none. A literal reaches jit2 as a `JsBigInt` constant from helder's parser. `typeofW` (`Lib.hx:508-511`) would report it as "object" | missing |
| RegExp | none. `Op.regexp` (`helder/js/eval/Op.hx:54`) hits `throw "unsupported op " + ...` (`Jit.hx:3784`), so **any program containing a regex literal fails**. `replaceW` rejects object patterns (`Lib.hx:2240`) | missing |
| split | `stringSplit` (`Lib.hx:1587`) | `toUint32 = toInt32` (`Lib.hx:1622`), so an explicit limit ≥ 2^31 becomes negative and yields `[]`. Minor. |

---

## C. Classifying the algorithms by how much seam they need

### C1. Representation-independent: jit2 can call these today or after a visibility change only
Each of these takes hxmc String/Float/Int in and gives them out. The only change is `private` → `public`, or moving
them into a `helder/js/shared/` module with no change to their bodies.
- `Seed.numberText`, `Seed.whitespace`, `Numbers.text/format/digitsOf/increment`.
- `Numbers.fixed/scaled/exact/rounded/shortest/radixText/round/half/parseDecimalPrefix`.
  `Seed.numberFromString` needs to become public.
- `Json.quoted(b, s)`/`Json.quote(s)`; `JsonWriter.digits/decimals`. These are instance methods over `b`; making them static
  with a `StringBuf` argument is mechanical.
- All of `Dates`' time math, formatting and `parse` (`Dates.hx:26-320`, less `thisTime`/`make`). `offsetAt` depends only on
  `helder.core.Now` and `Date`.
- `Cases.upper/lower` (but see the Case_Ignorable caveat), `Normalization.normalize`, `UnicodeProperties.lookup`, `RegexCase.*`,
  `Strings.collate`.
- `RegexParser.parse` (throws a plain `RegexSyntax`).
- `BigInts` limb arithmetic (`addMag/subMag/mulMag/divMag/shift*`, `parse`, `format`).

### C2. A small seam (a callback, a constant, an exception type, or splitting a Dynamic signature)
- **RegexMatcher:** replace `Lib.error(...)` at `:371` with `throw new RegexLimit()`, a shared plain class that each host converts.
  This matters for jit2 because `Builtins.makeError` builds a helder `JsObject` and assumes helder's Builtins are
  initialised, which jit2 never does.
- **Compiled:**
  - Move `groupShape` out (helder computes it in `Regex.initialize` and keeps it in a side map, or on `JsRegExp`).
  - Move the flag-bit constants into the shared module.
  - Make `Regex.compiled` (the per-source cache) usable without `error()`, e.g. by returning a syntax-error string.
  - Then jit2 reuses the **same cache the parser already fills** at parse time.
- **expand (GetSubstitution):** change the signature to `captures:Array<Null<String>>` plus `named:Null<String->Null<String>>`, or
  `names:Array<String>` with `values:Array<Null<String>>`.
- **BigInts:** errors become a shared `BigIntError(kind, msg)` thrown by the shared code. `toBigInt(Dynamic)`/`order(Dynamic)`
  stay host-side.
- **parseInteger:** take `radix:Int` instead of `Dynamic`.
- **Numbers.setup closures (toPrecision/toExponential/toFixed):** extract them as `toPrecisionText(x, p)`, `toExponentialText(x, f:Null<Int>)`
  and `toFixedText(x, f)`. Range checks and argument coercion stay in each host.
- **Strings.wellFormed:** split into `isWellFormed(s):Bool` and `toWellFormed(s):String`.
- **JSON lexing** (`number`, `string`, `space`, `digits`): pull them into a `JsonLexer {s, i}` that throws a shared `JsonSyntax(pos)`.

### C3. Deeply tied to helder's value model. Re-specialise or keep per-engine.
- `Json.parseObject/parseArray/revive` (writes helder `Shape` slots, `JsArray.nums`).
- `JsonWriter.prepare/write/elements/fields` (`JsObject.shape`, `layout`, `Form`, `Sites`, `JsArray.items/nums`, `Proxies`).
- `Regex` built-ins (`exec` result objects, `lastIndex` via helder shapes, `Symbol.*` protocol, `legacy`).
- `Dates.setup`, `BigInts.setup`, `Intl.*` (option bags are `JsObject`).
- The *algorithms* in JSON read/write are representation-independent. Only their *object access* is tied. That is the case
  for a compile-time Host (D), so that JSON keeps helder's fast techniques (single buffer, per-shape quoted keys,
  zero-copy strings, recent-shape guessing) on jit2's own shapes.

---

## D. Zero-cost specialisation in Haxe/hxmc

### D1. What hxmc supports (checked)
- **`@:generic`** works under hxmc and is used in the repo: `helder/engine/text/IntTable.hx:11`, `helder/js/eval/jit/SlotsJit.hx:9456`
  (and in `helder/scene`, `helder/gfx`). The expansion is the Haxe typer's: hxmc ships a Haxe compiler written in Haxe at
  `node_modules/@hxmc/source/haxe/src/typing/Generic.hx`.
  - **The catch:** `genericSubstituteExpr` re-resolves a field only when it belongs to a `@:generic` class (`Generic.hx:144-168`,
    `case TField(e1, FInstance(c = {clKind: KGeneric}...))`). A call `h.isStr(v)` on `h:H` where `H:SomeInterface` stays a call
    to the *interface/base* field after expansion.
  - hxmc always dispatches interface calls (`node_modules/@hxmc/source/hxmc/src/hxmc/ir/Lower.hx:2512-2513`, `needsDispatch`:
    `if (c.hasClassFlag(CInterface)) return true`). It devirtualizes only calls on an object `New`'d in the same function and
    module (`.../hxmc/Inline.hx:284-296`).
  - So **plain `@:generic` plus a constraint is not zero-cost** for host accessors. It works for storage-type
    specialisation (as `IntTable<T>` does).
- **Class methods that nothing overrides** are lowered as direct calls (`Lower.hx:2509-2527`; `final` short-circuits at `:2516`).
  hxmc's Mir inliner then inlines small callees (default limits `hxmc.inline=16,48,3,40,2`, docs `hxmc.md:2151`).
- **Haxe `inline`** functions and `inline` abstract methods are inlined by the typer, but only when the callee is statically known
  at typing time.
- **Macros:** `@:genericBuild` plus `Context.defineType` with reification already work under hxmc. `helder/core/jobs/Channel.hx:15`
  uses `@:genericBuild(helder.core.jobs.Sendable.channel())`, which generates `class Channel_<sig> ...` (`Sendable.hx:333-373`).
  The hxmc docs say macro-built modules are cached and restored (`hxmc.md:1212-1216`).
- **No conversion needed:** hxmc's `T` words *are* jit2's encoding. Shared code typed on jit2's `W` (an abstract over `Dynamic`)
  needs no conversion and allocates nothing.

### D2. Proposed seam: macro-specialised templates over a static Host
Shared algorithms are written once as **templates** that refer to an abstract name `Host` (and `Host.V` for the value type). A
`@:genericBuild` macro clones the template's *untyped* fields with `Host` replaced by the concrete host class path, and the clone
is **re-typed**. As a result:
- every `Host.isStr(v)` becomes a static call to `JitHost.isStr` (or `HelderHost.isStr`);
- `inline` host functions are inlined by the Haxe typer, and non-inline small ones by hxmc's Mir inliner;
- there are no interfaces, no closures, no Dynamic, and no per-call dispatch.

Template capture can use a `@:build(Specialize.template())` on the template class. That macro stashes `Context.getBuildFields()`
in a macro-static map, and the genericBuild side clones them with `ExprTools.map`/`TypeTools`, renaming `Host`/`V`.

```haxe
// helder/js/shared/Specialize.hx  (macro)
//   Specialize.template(): stores the class's fields (untyped Expr) by template name
//   Specialize.build(name): Context.getLocalType() = Template<H>; clones fields,
//     rewrites EConst(CIdent("Host")) / TPath(Host) -> H, TPath(V) -> H.V,
//     copies H's class meta (e.g. @:hxmc.unsafe(gc) for jit2) and defines Template_<H>.

// helder/js/shared/JsonWrite.hx -- template (algorithm = helder's JsonWriter, host-neutral)
@:build(helder.js.shared.Specialize.template())
class JsonWriteT {
  final b = new StringBuf(); final gap:String; final stack:Array<V> = [];
  function write(v:V, indent:String):Bool {
    switch Host.kind(v) {                 // inline: a few tag compares on the word
      case K_STRING: JsonText.quoted(b, Host.str(v));
      case K_INT:    JsonText.int(b, Host.int(v));
      case K_NUMBER: JsonText.number(b, Host.num(v));      // decimals / numberText / "null"
      case K_NULL: b.add("null"); case K_TRUE: b.add("true"); case K_FALSE: b.add("false");
      case K_ARRAY:  enter(v); elements(v, indent); leave();
      case K_OBJECT: enter(v); fields(v, indent); leave();
      case K_BIGINT: Host.throwType("Do not know how to serialize a BigInt");
      case _: return false;                // undefined, function, symbol
    }
    return true;
  }
  function elements(a:V, indent:String) {
    for (i in 0...Host.arrayLength(a)) { ... write(prepareIndex(a, i, Host.elementOrGet(a, i)), inner) ... }
  }
  function fields(o:V, indent:String) {
    if (Host.plainFast(o)) {              // jit2: plain cls, no dict, no index keys
      var sh = Host.shapeOf(o), q = gap == "" ? Host.quotedKeys(sh) : null;
      for (j in 0...Host.shapeSize(sh)) if (Host.enumerable(sh, j)) field(o, Host.key(sh, j), Host.slot(o, sh, j), q?[j]);
    } else for (k in Host.ownEnumerableKeys(o)) field(o, k, Host.get(o, k), null);
  }
  // prepare(): toJSON via Host.getMethod(v, "toJSON"), replacer via Host.call(fn, holder, key, v)
}
@:genericBuild(helder.js.shared.Specialize.build("JsonWriteT")) class JsonWrite<H> {}
```

```haxe
// apps/jit2/src/JitHost.hx -- jit2's host: its own shapes, words, ICs
@:hxmc.unsafe(gc) class JitHost {
  public typedef V = W;
  public static inline function kind(v:W):Int
    return isInt(v) ? K_INT : isNum(v) ? K_NUMBER : isStr(v) ? K_STRING : is(v, NULL) ? K_NULL
         : is(v, TRUE) ? K_TRUE : is(v, FALSE) ? K_FALSE : Obj.isFn(v) || is(v, UNDEF) ? K_OTHER
         : Obj.isObj(v) ? (Obj.clsOf(v) == Obj.ARRAY ? K_ARRAY : K_OBJECT) : isBigInt(v) ? K_BIGINT : K_OTHER;
  public static inline function str(v:W):String return v.dyn();
  public static inline function num(v:W):Float return toNum(v);
  public static inline function shapeOf(o:W):Shape return Obj.shapeOf(o);
  public static inline function slot(o:W, s:Shape, j:Int):W return Obj.getOwn(o, s, j);
  public static function quotedKeys(s:Shape):Array<String> { /* cached on a new Shape.json field */ }
  public static function call(f:W, self:W, a:W, b:W):W {
    var r = W.of(Lib.callFn(f, self, [a, b]));
    if (is(r, HOLE)) throw JsAbort.instance;          // JIT frames already popped: safe
    return r;
  }
  public static function throwType(m:String):Dynamic { Rt.error("TypeError", m); throw JsAbort.instance; }
}
// Lib.jsonStringify: try { var w = new JsonWrite<JitHost>(gap, ...); ...; return W.str(w.b.toString()).bits(); }
//                   catch (_:JsAbort) return HOLE;   // exception already pending in roots[0]
```

**Errors across the seam.** helder raises a Haxe exception, while jit2 returns HOLE and leaves the exception pending in
`roots[0]` (`Rt.hx:150-157`). The shared code uses one internal `JsAbort` exception:
- jit2's host sets the pending error and then throws `JsAbort`; the native entry point catches it and returns HOLE;
- helder's host just calls `Lib.error` (which throws its JsObject).

A `try` at the entry point costs nothing on the normal path. Haxe exceptions must never unwind through JIT frames. In the design
above they don't: `callFn` returns HOLE into Haxe code before the host throws.

**JSON.parse** uses a template `JsonReadT` over the shared `JsonLexer`. The host calls are:
- `newObject():V`, `beginObject()/addProp(o,k,v)` (jit2: `Obj.setProp`; or better, buffer `k`/`v` and create the object
  directly with a cached shape from a "recent shapes" guess keyed by the first key, as helder does at `Json.hx:117-173`, using
  jit2's `Shape.add` transitions);
- `newArray(n)/push(a,v)`, `str(s)`, `num(f)` (jit2 `ofNum`), `nul()`/`bool(b)`.

The zero-copy substring for unescaped strings and the ≤15-digit number path come with it for free.

**RegExp needs no host for matching.** `Compiled.attempt(s:String, k:Int):Null<Array<Int>>` is already representation-free,
because jit2 strings are hxmc strings, so the SIMD kernels run on them unchanged. jit2 needs:
1. **An object:** a new `Obj` class id `REGEXP`, with slot 0 `lastIndex` (an ordinary writable own property) and a hidden word
   holding the `Compiled` reference. A Haxe object is a reference word below 2^48, so jit2's `T_WORDS` objects can store it.
   `source`/`flags`/`global`/... become getters on the prototype or plain own properties.
2. **`Op.regexp`** in `Jit.hx`/`Base.hx`: a helper `jit2_regexp(source, flags)` that gets the shared `Compiled` from the cache
   the parser already filled.
3. **Natives** `exec/test`, `String.prototype.match/matchAll/replace/replaceAll/split/search`, written on jit2 objects
   (match-result arrays with `index`/`input`/`groups` via a jit2 shape). They call `Compiled.attempt` and shared `expand`.

Only the result-object builders are jit2-specific, and they are small. No template is needed for regex. If one is wanted later
(e.g. for `@@replace` with a function over captures), the same Host pattern applies.

### D3. Alternatives considered
- **`@:generic` with an interface or base-class constraint.** Gives interface or virtual dispatch per access (see D1). Acceptable
  only for coarse callbacks (one per JSON node). It is simpler than a macro, but not zero-cost, so it should be measured
  against D2 if chosen.
- **Classpath shadowing**, i.e. the same module path `helder/js/shared/JsonHost.hx` provided by each app. Zero-cost, but it
  breaks as soon as one binary needs two hosts. jit2's binary already links a large part of helder's runtime (fact 0.2), so
  this is fragile. Rejected.
- **`inline` functions taking accessor closures.** Haxe doesn't reliably inline a call through a closure argument, and the JSON
  and regex algorithms are recursive, so they can't be fully inlined anyway. Rejected.
- **Dynamic bridges** (convert a jit2 W tree to helder `JsObject` and back). Ruled out by the brief.

Unverified points:
- I didn't build a prototype of the `Specialize` macro, so how hxmc's module cache behaves with a template-capture macro whose
  static state is shared across modules is untested. `hxmc.md:1212-1216` says macro state used during typing is tracked and
  a rebuild is triggered.
- `@:hxmc.unsafe(gc)` must be carried onto the generated jit2 specialisation (jit2's `Lib` relies on it). Values must only be
  held as `W` (Dynamic), never as raw `bits()` across an allocation.

---

## E. String representation
- **Same type in both:** hxmc `String`, UTF-16 code units, one byte per unit (type 17) where every unit is ≤ 0xFF, otherwise
  two (type 16). The hash lives in the header (`Str.hx:13-24`; `Types.hx` "16 of UTF-16 units, 17 of one byte per unit").
  - jit2: `W.str(s) = cast s` (`Rt.hx:315`), `isStr` = type 16‖17 (`Rt.hx:47`), `w.dyn()` gives back the `String`.
  - helder: JS strings *are* Haxe `String`s (`Values.hx:4-5`). `StrRope` exists only inside helder's eval slots and is
    flattened before built-ins.
- **Consequences:**
  - RegexMatcher, the `Compiled` SIMD kernels (`StrView`, `@:hxmc.kernel` over `String`), `Json.quoted` (via the hxmc
    intrinsic `StringBuf.addJsonString`), Cases, Normalization and number text all run directly on jit2 strings.
  - Indices are code-unit indices in both engines, so capture offsets mean the same thing.
  - Neither engine has a rope or slice string type that shared code would need to flatten.

---

## F. Ranked plan

**Held-out programs** (`apps/jit2/bench/programs/*.js`, 9 programs, 1674 lines) use:
- `JSON.stringify` once per document (json_roundtrip:192);
- `toString(16)`/`toString(36)` on integers (automata:73, 79; json_roundtrip:34);
- `toFixed` (linalg_fft:178; text_stats:133);
- ASCII `toUpperCase`/`toLowerCase` (bytecode_vm:35; text_stats:42, 88);
- `split`/`replace` with string patterns, and `parseInt`/`parseFloat`.

**None of them use RegExp, Date or BigInt.** All of them already run (EXPERIMENTS.md:1793). So for the held-out set, the
value of extraction is (a) a little speed in JSON and number paths and (b) avoiding divergence. The big wins are
**robustness on unseen programs**: a regex literal currently makes the whole program fail (`Jit.hx:3784`).

| # | Extraction | Value | Risk | Effort | What to measure |
|---|---|---|---|---|---|
| 1 | **Pure numeric helpers.** Make `Numbers.fixed/rounded/shortest/radixText/round` and `Seed.numberText/numberFromString` public, or move them to `helder/js/shared/NumberText.hx`. Point jit2's `toFixed` (and drop `exactDecimal`), `toString(radix)`, `Math.round` and `Rt.toStr` at them; add `toPrecision`/`toExponential`. Fix `build.mjs:36` to watch the shared directory. | Fixes the Math.round bugs, the radix rejection and the missing toPrecision/toExponential. A small speed gain in toFixed and integer-double toStr. | very low (pure functions, already in the binary) | ~0.5 day | the jit2 test suite plus the test262 Number/Math slices; `programs.mjs --only=linalg_fft,text_stats` (expect no change) |
| 2 | **Case mapping and Unicode text.** jit2's `caseW` → `Cases.upper/lower`; add `normalize` (`Normalization.normalize`), `localeCompare` (`Strings.collate`), `isWellFormed`/`toWellFormed`, `codePointAt`/`fromCodePoint`. | Removes the non-ASCII rejection. | low, but **the Case_Ignorable subset (`Cases.hx:105`) is an approximation that AGENTS.md says to raise before spreading.** Ask the user, or derive it from UCD. | ~0.5–1 day | text_stats (must be unchanged); non-ASCII test cases against node |
| 3 | **RegExp.** Seams: `RegexLimit` exception, `groupShape` and flag constants out of `Compiled`, a non-throwing cache accessor, a String-typed `expand`. Then a jit2 REGEXP object, `Op.regexp` in Jit/Base, and exec/test/match/matchAll/replace/split/search natives. | **Highest coverage gain.** Real-world programs routinely contain regex literals, and today they fail outright. Reuses the parse-time cache and the SIMD accelerators. | medium (the seam touches helder's Regex, so helder's Regex tests must stay green; jit2 needs a new object class and an op in both tiers) | 3–5 days | helder `Regex.test.hx` unchanged; a jit2 regex test file vs node; a regex-heavy program (e.g. a tokenizer) for jit2-vs-node time. Check that the Haxe exception never crosses a JIT frame. |
| 4 | **JSON via D2 templates.** Shared `JsonLexer` + `JsonText` (pure), then `JsonWriteT`/`JsonReadT` with `HelderHost` and `JitHost`, and a per-shape quoted-key cache on jit2's `Shape`. helder switches to the template only once its benchmarks show no change. | Speed on JSON-heavy programs: removes the parts arrays/joins, per-object key sort and per-key quoting from jit2. Lifts the reviver-delete rejection. One JSON implementation instead of two. | medium–high (the macro is new infrastructure; must prove the template has zero cost by comparing helder's JSON benchmark before and after) | 1 day for the lexer/text split and jit2 use of `quoted`; 3–4 days for the macro and both hosts | json_roundtrip wall time and `--ir` instruction counts; a JSON micro-bench (stringify/parse of a 1 MB document) on jit2, helder and node; hxmc `-D hxmc.verify-tags` build of jit2 |
| 5 | **Date.** Move `Dates.hx:26-320` (time math, local offset, formatting, parse) into `shared/DateMath.hx`. jit2 gets a `Date` class (one hidden time-value slot) plus natives. | Coverage (Date.now/new Date/getTime appear often in benchmarks and logging). | low for the extraction (pure); medium for the jit2 surface (~45 methods) | 2–3 days | Dates.test.hx unchanged; jit2 date tests vs node with TZ set |
| 6 | **BigInt.** Shared limb arithmetic with a `BigIntError` exception. jit2 needs `typeof` "bigint", binary-op dispatch in `Lib.binary` (`Lib.hx:786`), literals (the parser already makes `JsBigInt` constants), `BigInt()` and toString. | Coverage only. | medium (it touches the operator paths of both tiers, and must not slow number fast paths: put the BigInt test after the number checks) | 3–4 days | the jit2 arithmetic benchmarks must not regress (`bench/micro`); BigInt tests vs node |

How I'd order the work:
- Do 1 and 2 first: very low risk, about a day, and they fix real bugs.
- Then 3, the biggest increase in the set of programs that run.
- Then 4, if JSON performance matters.
  - The cheap part of 4 should go first regardless: jit2 calling `Json.quoted(b, s)` with one `StringBuf` per stringify call
    instead of parts arrays. It needs no macro.
  - The macro work should start with a two-function prototype that checks the generated code is identical to hand-written
    code (`--ir` counts) before porting the whole writer and reader.

### Places where I'm not certain
- Which call pulls each helder module into `bin/helder-jit2`. The binary is stripped, so the evidence is the presence of
  message strings only.
- Whether `Seed.numberText`'s integer fast path is still faster than hxmc's `FloatText.format` for integer doubles. hxmc's
  formatter has its own "integers below 2^53" path (`FloatText.hx` around line 793).
- Whether the `Specialize` macro behaves with hxmc's module cache. It's untested here; helder's `Channel` genericBuild suggests
  the approach is viable.
- I didn't check the exact V8 wording of JSON.parse error messages against jit2's (`Lib.hx:2373`). It only matters if outputs
  are compared character for character.
