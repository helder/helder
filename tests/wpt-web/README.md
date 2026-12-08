# WPT Web APIs Runner (`tests/wpt-web/`)

Standalone Web Platform Tests runner for helder's Web APIs, separate from `tests/dom-api/`.

Measures helder's WPT pass counts across these suites:
- `encoding/` (`TextEncoder`, `TextDecoder`)
- `url/` (`URL`, `URLSearchParams`)
- `urlpattern/` (`URLPattern`)
- `fetch/` (`fetch`, `Request`, `Response`, `Headers`, `AbortController`)
- `WebCryptoAPI/` (`crypto`, `SubtleCrypto`, `CryptoKey`)
- `workers/` (`Worker`)
- `xhr/` (`XMLHttpRequest`, `XMLHttpRequestUpload`, `ProgressEvent`, `FormData`)
- `import-maps/` (ES import maps)
- `streams/` (`ReadableStream`, `WritableStream`, `TransformStream`)
- `compression/` (`CompressionStream`, `DecompressionStream`)
- `FileAPI/` (`Blob`, `File`, `FileReader`)
- `console/` (`console`)
- `mimesniff/` (MIME sniffing)
- `wasm/`, `IndexedDB/`, `webstorage/`, `html/dom/`, `html/syntax/`, `html/semantics/popovers/`, `html/semantics/tabular-data/`

## Usage

```bash
# Run all suites (uses cached single-binary interpreter runner)
node tests/wpt-web/run.mjs

# Run specific suite(s)
node tests/wpt-web/run.mjs WebCryptoAPI encoding url urlpattern fetch xhr

# Filter by path substring
node tests/wpt-web/run.mjs WebCryptoAPI/encapsulate_decapsulate encoding/textdecoder

# Control worker parallelism, memory cap, and rebuild
node tests/wpt-web/run.mjs --jobs=4 --max-rss=1536 --rebuild

# Fall back to legacy AOT batch compilation mode
node tests/wpt-web/run.mjs xhr --compiled --batch=20 --limit=3000

# Run the full DOM/CSSOM/Editing/HTML suites from bin/wpt through the interpreter
node tests/wpt-web/run.mjs --dom

# Run specific suites from another checkout (e.g. bin/wpt) through the interpreter
node tests/wpt-web/run.mjs --root=bin/wpt dom shadow-dom

# Sync/refresh sparse WPT checkout only (bin/wpt-web)
node tests/wpt-web/run.mjs --checkout
```

### CLI Options
- `--jobs=N`: number of parallel worker processes (default `min(4, cpus)`).
- `--batch=N`: files per worker batch (default `32` in interpreter mode, `20` in `--compiled` mode).
- `--limit=MS`: per-file async event-loop timeout in milliseconds (default `4000`).
- `--max-rss=MB`: per-worker RSS ceiling in MB before recycling the worker cleanly (default `512`, `0` disables).
- `--rebuild`: force rebuilding the cached `bin/wpt-web-runner` binary.
- `--compiled`: run using the legacy AOT batch compiler (`tests/typescript/fuzz/Server.mjs`) instead of `WptWeb.hx`.
- `--dom`: run the 69 DOM, CSS, editing, HTML and SVG suites of `DOM_SUITES` (`run.mjs`) from `bin/wpt`.
- `--verbose`: print extra per-batch diagnostics, every failure in the report (else the first 500).
- `--checkout`: sync/refresh the sparse WPT checkout at `bin/wpt-web` and exit.

## How It Works

1. **Isolated sparse checkout**: Manages its own sparse WPT checkout at `bin/wpt-web` pinned to commit `bc5ea7a9006b77c12118534bf7d2953e530d811f` (independent of `bin/wpt`).
2. **Local HTTP test server**: Starts an ephemeral Node `http.createServer` on `127.0.0.1:0` serving static files from `bin/wpt-web`, `.headers` sidecars, `.asis` raw HTTP files, `.sub.*` host/port substitutions, and emulated WPT `.py` endpoints (`content.py`, `status.py`, `redirect.py`, `inspect-headers.py`, `echo-*.py`, `headers.py`, `delay.py`, `trickle.py`, `infinite-redirects.py`, `requri.py`, `authentication.py`, `json-with-bom.py`, etc.).
3. **Test formats**: Collects `.any.js` (including `.https.any.js`, respecting `// META: script=...` and `// META: global=...`), `.window.js`, and `.html`/`.htm` files using `testharness.js`. A file's `variant`s are each a test, its id the file's with the query; one that asks for WPT's long timeout has four times `--limit`. A file whose worker passes `--max-rss` runs again in a new one.
4. **Single-binary native interpreter (`WptWeb.hx`)**: Compiles `tests/wpt-web/WptWeb.hx` **once** via `hxmc` into `bin/wpt-web-runner` (rebuilt automatically only when runtime sources or `WptWeb.hx` change). Parallel worker processes stream JSON batch requests and execute each WPT file directly through `helder.js.eval.Eval` + `Modules`:
   - Between files, each worker resets DOM state, `location`/`document.URL`, module registry, promise/timer queues, lexical bindings, and leaked globals so RSS stays flat across 1,300+ files and 800K+ subtests.
   - `harness.js` aggregates high-count passing subtests into compact summary lines (`S i pass fail ...`) and caps per-file failure samples so 779K+ `encoding/` subtests finish in ~5 s with zero stdout bottleneck.
   - Zero AOT refusal rejections (all 1,384 runnable files execute directly; previously 175 files were refused).
5. **`test_driver`**: its clicks, keys and action sequences go to a real `Page` over the test's document (made by its first input, 800 by 600), so hit testing, focus, typing and default actions are the browser's; computed roles and labels are `HtmlAccess`'s. The checkout's images load from disk (`img` gets its `load` or `error` event), and Ahem is installed, as WPT asks.
6. **Reporting**: Prints a per-suite summary table with wall-clock time and peak RSS, and writes detailed failure diagnostics to `bin/wpt-web-report/report.md`.

## Results

Measured against WPT revision `bc5ea7a9006b77c12118534bf7d2953e530d811f` (all 13 suites, `mode=interp`, `jobs=4`, 2026-12-07):

<!-- results -->
| suite | helder pass | helder total | helder % | files run | refused | skipped | Kitesurf baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `encoding` | 779,187 | 779,429 | 100.0% | 114 | 0 | 39 | 1,140,000 (100%) |
| `url` | 7,553 | 7,575 | 99.7% | 30 | 0 | 5 | 98.8% |
| `urlpattern` | 817 | 817 | 100.0% | 8 | 0 | 1 | — |
| `fetch` | 2,423 | 3,754 | 64.5% | 345 | 0 | 141 | — |
| `WebCryptoAPI` | 34,326 | 35,089 | 97.8% | 134 | 0 | 3 | — |
| `workers` | 436 | 555 | 78.6% | 220 | 0 | 57 | — |
| `xhr` | 1,115 | 1,258 | 88.6% | 308 | 0 | 27 | — |
| `import-maps` | 44 | 94 | 46.8% | 49 | 0 | 0 | — |
| `streams` | 1,227 | 1,286 | 95.4% | 83 | 0 | 4 | — |
| `compression` | 303 | 319 | 95.0% | 19 | 0 | 1 | — |
| `FileAPI` | 632 | 658 | 96.0% | 56 | 0 | 24 | — |
| `console` | 21 | 27 | 77.8% | 11 | 0 | 1 | — |
| `mimesniff` | 1,934 | 1,988 | 97.3% | 6 | 0 | 0 | — |
| `IndexedDB` | 1,309 | 1,345 | 97.3% | 214 | 0 | 15 | — |
| `webstorage` | 1,243 | 1,270 | 97.9% | 43 | 0 | 11 | — |
| `html/dom` | 63,895 | 65,389 | 97.7% | 229 | 0 | 30 | — |
| `html/syntax` | 8,072 | 8,272 | 97.6% | 361 | 0 | 43 | — |
| `html/semantics/popovers` | 3,582 | 3,813 | 93.9% | 85 | 0 | — | — |
| `html/semantics/tabular-data` | 139 | 139 | 100.0% | 31 | 0 | 1 | — |
| **the first 13** | **830,018** | **832,849** | **99.7%** | **1383** | **0** | **303** | |
<!-- /results -->

Notes:
- **`WebCryptoAPI`**: **34,326 / 35,089 (97.8%)** across all 134 files (up from 23,656 / 35,105 = 67.4%, +10,670 subtests; 0 refused; 73.7 s standalone). Covers classic WebCrypto, Curve25519 (Ed25519/X25519), Curve448 (Ed448/X448), AES-OCB, ChaCha20-Poly1305, SHA-3/cSHAKE/KMAC, `SubtleCrypto.supports()`/`getPublicKey()`, ML-KEM (512/768/1024), and Hybrid-KEM (MLKEM768-P256, MLKEM768-X25519, MLKEM1024-P384).
- **`encoding`**: what doesn't pass needs `SharedArrayBuffer` or an iframe decoded by its response's charset.
- **Peak worker RSS**: ~250 MB across `encoding/` (779K subtests); peaks briefly at 1,770 MB on `WebCryptoAPI/modern-algos/digest/kangarootwelve.https.any.js` (which allocates a 24.1M-byte JS pattern in test setup) and is cleanly recycled by `--max-rss`.
- **`--dom` (69 suites from `bin/wpt`, 6,640 files, 157 s, 0 refused, 2026-12-08)**: **`366,577 / 379,390` (`96.6%`)** — `dom` `52,805/53,455` (`98.8%`), `custom-elements` `4,212/4,476` (`94.1%`), `shadow-dom` `14,776/15,199` (`97.2%`), `html/semantics/forms` `4,831/5,448` (`88.7%`), `html/dom` `63,895/65,389` (`97.7%`), `html/browsers/history` `139/158` (`88.0%`), `selection` `33,920/34,292` (`98.9%`), `css/cssom` `3,749/3,907` (`96.0%`), `css/cssom-view` `1,500/1,693` (`88.6%`), `css/selectors` `4,328/4,588` (`94.3%`), `css/css-variables` `509/586` (`86.9%`), `css/css-cascade` `1,030/1,135` (`90.7%`), `css/css-conditional` `2,817/3,149` (`89.5%`), `css/css-nesting` `123/126` (`97.6%`), `domxpath` `1,158/1,158` (`100.0%`), `uievents` `140/293` (`47.8%`), `pointerevents` `550/911` (`60.4%`), `user-timing` `578/585` (`98.8%`), `webmessaging` `163/178` (`91.6%`), `editing/run` `95,727/96,716` (`99.0%`), `editing/plaintext-only` `1,506/1,707` (`88.2%`), `accname` `470/490` (`95.9%`), `html-aam` `876/892` (`98.2%`), `wai-aria` `271/305` (`88.9%`), `css/geometry` `831/831` (`100.0%`), `css/css-animations` `1,195/1,338` (`89.3%`), `css/css-transitions` `3,136/3,360` (`93.3%`), `web-animations` `2,945/3,210` (`91.7%`), `resize-observer` `44/62` (`71.0%`), `intersection-observer` `222/309` (`71.8%`), `svg` `11,548/12,600` (`91.7%`), `html/rendering` `9,143/9,669` (`94.6%`), `html/semantics/grouping-content` `22/22` (`100.0%`), `html/semantics/text-level-semantics` `25/34` (`73.5%`), `html/semantics/selectors` `350/417` (`83.9%`), `html/semantics/disabled-elements` `279/329` (`84.8%`), `html/semantics/the-button-element` `695/762` (`91.2%`), `html/semantics/popovers` `3,582/3,813` (`93.9%`), `quirks` `71/75` (`94.7%`), `page-visibility` `13/15` (`86.7%`), `css/CSS2` `2,541/2,569` (`98.9%`), `css/css-backgrounds` `3,311/3,429` (`96.6%`), `css/css-box` `900/982` (`91.6%`), `css/css-break` `662/788` (`84.0%`), `css/css-color` `12,162/12,775` (`95.2%`), `css/css-contain` `376/459` (`81.9%`), `css/css-content` `271/276` (`98.2%`), `css/css-display` `621/669` (`92.8%`), `css/css-easing` `155/162` (`95.7%`), `css/css-env` `79/81` (`97.5%`), `css/css-fonts` `7,973/8,640` (`92.3%`), `css/css-images` `3,394/3,616` (`93.9%`), `css/css-lists` `919/974` (`94.4%`), `css/css-page` `133/148` (`89.9%`), `css/css-position` `1,304/1,563` (`83.4%`), `css/css-syntax` `355/439` (`80.9%`), `css/css-tables` `778/972` (`80.0%`), `css/css-text-decor` `1,318/1,376` (`95.8%`), `css/css-ui` `2,035/2,472` (`82.3%`), `css/filter-effects` `2,617/2,793` (`93.7%`), `html/semantics/edits` `2/2` (`100.0%`), `html/webappapis/atob` `285/286` (`99.7%`), `html/webappapis/microtask-queuing` `7/7` (`100.0%`), `html/webappapis/structured-clone` `129/152` (`84.9%`), `html/webappapis/the-windoworworkerglobalscope-mixin` `6/6` (`100.0%`), `core-aam` `8/8` (`100.0%`), `dpub-aam` `39/39` (`100.0%`), `ecmascript` `19/21` (`90.5%`), `timing-entrytypes-registry` `4/4` (`100.0%`). `<link>` and `@import` sheets load from the test server (`Styles.load`); `document.currentScript` is the page's own script element. `editing/run/multitest.html`'s 299 failures expect state left by the page its data was generated in (`styleWithCSS` off, `<p>` paragraphs), which its own setup turns off.
- **`scroll-animations` and `svg` (`--root=bin/wpt`, 2026-12-08; `git -C bin/wpt sparse-checkout add /scroll-animations/`)**: `1,222/2,119` (`57.7%`; `1,051/1,164`, `90.3%`, without `animation-trigger/`, which helder does not have) and `11,545/12,624` (`91.5%`).
