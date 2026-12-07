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

# Run another checkout's suites (the DOM's, which dom-api compiles) through the interpreter, inline handlers and eval included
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

Measured against WPT revision `bc5ea7a9006b77c12118534bf7d2953e530d811f` (all 13 suites, `mode=interp`, `jobs=4`, wall-clock **214.2 s**):

<!-- results -->
| suite | helder pass | helder total | helder % | files run | refused | skipped | Kitesurf baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `encoding` | 11,757 | 779,417 | 1.5% | 114 | 0 | 39 | 1,140,000 (100%) |
| `url` | 5,288 | 7,575 | 69.8% | 30 | 0 | 5 | 98.8% |
| `urlpattern` | 688 | 817 | 84.2% | 8 | 0 | 1 | — |
| `fetch` | 980 | 3,503 | 28.0% | 345 | 0 | 141 | — |
| `WebCryptoAPI` | 34,326 | 35,089 | 97.8% | 134 | 0 | 3 | — |
| `workers` | 146 | 530 | 27.5% | 221 | 0 | 56 | — |
| `xhr` | 903 | 1,223 | 73.8% | 308 | 0 | 27 | — |
| `import-maps` | 40 | 94 | 42.6% | 49 | 0 | 0 | — |
| `streams` | 23 | 1,201 | 1.9% | 83 | 0 | 4 | — |
| `compression` | 2 | 319 | 0.6% | 19 | 0 | 1 | — |
| `FileAPI` | 8 | 382 | 2.1% | 56 | 0 | 24 | — |
| `console` | 13 | 28 | 46.4% | 11 | 0 | 1 | — |
| `mimesniff` | 18 | 1,988 | 0.9% | 6 | 0 | 0 | — |
| **all** | **54,192** | **832,166** | **6.5%** | **1,384** | **0** | **302** | |
<!-- /results -->

Notes:
- **`WebCryptoAPI`**: **34,326 / 35,089 (97.8%)** across all 134 files (up from 23,656 / 35,105 = 67.4%, +10,670 subtests; 0 refused; 73.7 s standalone). Covers classic WebCrypto, Curve25519 (Ed25519/X25519), Curve448 (Ed448/X448), AES-OCB, ChaCha20-Poly1305, SHA-3/cSHAKE/KMAC, `SubtleCrypto.supports()`/`getPublicKey()`, ML-KEM (512/768/1024), and Hybrid-KEM (MLKEM768-P256, MLKEM768-X25519, MLKEM1024-P384).
- **`encoding`**: **11,757** passing subtests in **5.1 s** (up from 3,613 with 69 refused files). Pure `TextDecoder`/`TextEncoder` JS tests pass 100% (excluding `SharedArrayBuffer` and `TextDecoderStream`/`TextEncoderStream`); the ~767K non-passing subtests are `legacy-mb-*` HTML `<form>`/`<iframe>` navigation submission tests and XHR charset decoding.
- **Peak worker RSS**: ~250 MB across `encoding/` (779K subtests); peaks briefly at 1,770 MB on `WebCryptoAPI/modern-algos/digest/kangarootwelve.https.any.js` (which allocates a 24.1M-byte JS pattern in test setup) and is cleanly recycled by `--max-rss`.

