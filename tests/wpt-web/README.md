# WPT Web APIs Runner (`tests/wpt-web/`)

Standalone Web Platform Tests runner for helder's Web APIs, separate from `tests/dom-api/`.

Measures helder's WPT pass counts across 13 suites:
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

## Usage

```bash
# Run all 13 suites (uses cached single-binary interpreter runner)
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
- `--max-rss=MB`: per-worker RSS ceiling in MB before recycling the worker cleanly (default `1536`, `0` disables).
- `--rebuild`: force rebuilding the cached `bin/wpt-web-runner` binary.
- `--compiled`: run using the legacy AOT batch compiler (`tests/typescript/fuzz/Server.mjs`) instead of `WptWeb.hx`.
- `--dom`: run the 21 DOM/CSS/Editing/HTML suites from `bin/wpt` (`dom`, `custom-elements`, `shadow-dom`, `html/semantics/forms`, `html/dom`, `html/browsers/history/the-location-interface`, `selection`, `css/cssom`, `css/cssom-view`, `css/selectors`, `css/css-variables`, `css/css-cascade`, `css/css-conditional`, `css/css-nesting`, `domxpath`, `uievents`, `pointerevents`, `user-timing`, `webmessaging`, `editing/run`, `editing/plaintext-only`).
- `--verbose`: print extra per-batch diagnostics.
- `--checkout`: sync/refresh the sparse WPT checkout at `bin/wpt-web` and exit.

## How It Works

1. **Isolated sparse checkout**: Manages its own sparse WPT checkout at `bin/wpt-web` pinned to commit `bc5ea7a9006b77c12118534bf7d2953e530d811f` (independent of `bin/wpt`).
2. **Local HTTP test server**: Starts an ephemeral Node `http.createServer` on `127.0.0.1:0` serving static files from `bin/wpt-web`, `.headers` sidecars, `.asis` raw HTTP files, `.sub.*` host/port substitutions, and emulated WPT `.py` endpoints (`content.py`, `status.py`, `redirect.py`, `inspect-headers.py`, `echo-*.py`, `headers.py`, `delay.py`, `trickle.py`, `infinite-redirects.py`, `requri.py`, `authentication.py`, `json-with-bom.py`, etc.).
3. **Test formats**: Collects `.any.js` (including `.https.any.js`, respecting `// META: script=...` and `// META: global=...`), `.window.js`, and `.html`/`.htm` files using `testharness.js`.
4. **Single-binary native interpreter (`WptWeb.hx`)**: Compiles `tests/wpt-web/WptWeb.hx` **once** via `hxmc` into `bin/wpt-web-runner` (rebuilt automatically only when runtime sources or `WptWeb.hx` change). Parallel worker processes stream JSON batch requests and execute each WPT file directly through `helder.js.eval.Eval` + `Modules`:
   - Between files, each worker resets DOM state, `location`/`document.URL`, module registry, promise/timer queues, lexical bindings, and leaked globals so RSS stays flat across 1,300+ files and 800K+ subtests.
   - `harness.js` aggregates high-count passing subtests into compact summary lines (`S i pass fail ...`) and caps per-file failure samples so 779K+ `encoding/` subtests finish in ~5 s with zero stdout bottleneck.
   - Zero AOT refusal rejections (all 1,384 runnable files execute directly; previously 175 files were refused).
5. **Reporting**: Prints a per-suite summary table with wall-clock time and peak RSS, and writes detailed failure diagnostics to `bin/wpt-web-report/report.md`.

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
| **all** | **830,018** | **832,849** | **99.7%** | **1383** | **0** | **303** | |
<!-- /results -->

Notes:
- **`WebCryptoAPI`**: **34,326 / 35,089 (97.8%)** across all 134 files (up from 23,656 / 35,105 = 67.4%, +10,670 subtests; 0 refused; 73.7 s standalone). Covers classic WebCrypto, Curve25519 (Ed25519/X25519), Curve448 (Ed448/X448), AES-OCB, ChaCha20-Poly1305, SHA-3/cSHAKE/KMAC, `SubtleCrypto.supports()`/`getPublicKey()`, ML-KEM (512/768/1024), and Hybrid-KEM (MLKEM768-P256, MLKEM768-X25519, MLKEM1024-P384).
- **`encoding`**: what doesn't pass needs `SharedArrayBuffer` or an iframe decoded by its response's charset.
- **Peak worker RSS**: ~250 MB across `encoding/` (779K subtests); peaks briefly at 1,770 MB on `WebCryptoAPI/modern-algos/digest/kangarootwelve.https.any.js` (which allocates a 24.1M-byte JS pattern in test setup) and is cleanly recycled by `--max-rss`.
- **`--dom` (21 suites from `bin/wpt`, 3,405 files, 101.5 s, 0 refused, 2026-12-08)**: **`221,864 / 227,386` (`97.6%`)** — `dom` `52,732/53,425` (`98.7%`), `custom-elements` `4,083/4,488` (`91.0%`), `shadow-dom` `14,707/15,153` (`97.1%`), `html/semantics/forms` `4,594/5,314` (`86.5%`), `html/dom` `240/248` (`96.8%`), `html/browsers/history/the-location-interface` `93/97` (`95.9%`), `selection` `33,794/34,018` (`99.3%`), `css/cssom` `3,736/3,902` (`95.7%`), `css/cssom-view` `1,492/1,693` (`88.1%`), `css/selectors` `4,190/4,580` (`91.5%`), `css/css-variables` `425/562` (`75.6%`), `css/css-cascade` `943/1,115` (`84.6%`), `css/css-conditional` `2,609/3,142` (`83.0%`), `css/css-nesting` `119/126` (`94.4%`), `domxpath` `1,158/1,158` (`100.0%`), `uievents` `110/230` (`47.8%`), `pointerevents` `433/619` (`70.0%`), `user-timing` `180/180` (`100.0%`), `webmessaging` `163/173` (`94.2%`), `editing/run` `95,708/96,704` (`99.0%`), `editing/plaintext-only` `355/459` (`77.3%`). `<link>` and `@import` sheets load from the test server (`Styles.load`); `document.currentScript` is the page's own script element. `editing/run/multitest.html`'s 299 failures expect state left by the page its data was generated in (`styleWithCSS` off, `<p>` paragraphs), which its own setup turns off.

