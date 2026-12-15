# vlam

Fast, tiny **WinterCG** JavaScript runtime powered by Helder's 64-bit NaN-boxed VM and Tier-1/Tier-2 SSA JIT.

- **Small footprint:** single native binary, low RSS, millisecond cold start
- **Modern JS:** ES6+ classes, private fields, `async`/`await`, generators, `Promise`, `Proxy`/`Reflect`, `Symbol`, `Map`/`Set`/`WeakMap`/`WeakSet`, `ArrayBuffer`/`DataView`/TypedArrays, ES Modules (`import`/`export`, top-level `await`, dynamic `import()`)
- **WinterCG Web APIs:** `console`, `performance`, `URL`/`URLSearchParams`, `TextEncoder`/`TextDecoder`, `crypto`, `structuredClone`, `atob`/`btoa`, `queueMicrotask`, timers

## Install

```sh
npm install -g vlam
```

## Usage

```sh
vlam script.js
vlam module.mjs
vlam -e "console.log(1 + 2)"
vlam --max-tier=0 script.js   # interpreter only
```

## Programmatic API

```js
import { evalCode, runFile, resolveBinary } from "vlam";

const res = evalCode("console.log('hello from vlam')");
console.log(res.stdout);
```

## Building from source

```sh
node apps/vlam/build.mjs --force
./bin/vlam -v
```
