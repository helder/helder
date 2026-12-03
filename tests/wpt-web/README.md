# WPT Web APIs Runner (`tests/wpt-web/`)

Standalone Web Platform Tests runner for helder's Web APIs, separate from `tests/dom-api/`.

Measures helder's WPT pass counts across:
- `encoding/` (`TextEncoder`, `TextDecoder`)
- `url/` (`URL`, `URLSearchParams`)
- `urlpattern/` (`URLPattern`)
- `fetch/` (`fetch`, `Request`, `Response`, `Headers`, `AbortController`)
- `WebCryptoAPI/` (`crypto`, `SubtleCrypto`, `CryptoKey`)
- `workers/` (`Worker`)
- `xhr/` (`XMLHttpRequest`, `XMLHttpRequestUpload`, `ProgressEvent`, `FormData`)
- `import-maps/` (ES import maps)

## Usage

```bash
# Run all 8 suites
node tests/wpt-web/run.mjs

# Run specific suite(s)
node tests/wpt-web/run.mjs xhr WebCryptoAPI fetch url encoding

# Filter by path substring
node tests/wpt-web/run.mjs xhr/data-uri WebCryptoAPI/digest

# Sync/refresh sparse WPT checkout only (bin/wpt-web)
node tests/wpt-web/run.mjs --checkout

# Tune batch size and per-file async timeout (ms)
node tests/wpt-web/run.mjs xhr --batch=20 --limit=3000
```

## How It Works

1. **Isolated sparse checkout**: Manages its own sparse WPT checkout at `bin/wpt-web` pinned to commit `bc5ea7a9006b77c12118534bf7d2953e530d811f` (independent of `bin/wpt`).
2. **Local HTTP test server**: Starts an ephemeral Node `http.createServer` on `127.0.0.1:0` serving static files from `bin/wpt-web`, `.headers` sidecars, `.asis` raw HTTP files, `.sub.*` host/port substitutions, and emulated WPT `.py` endpoints (`content.py`, `status.py`, `redirect.py`, `inspect-headers.py`, `echo-*.py`, `headers.py`, `delay.py`, `trickle.py`, `infinite-redirects.py`, `requri.py`, `authentication.py`, `json-with-bom.py`, etc.).
3. **Test formats**: Collects `.any.js` (including `.https.any.js`, respecting `// META: script=...` and `// META: global=...`), `.window.js`, and `.html`/`.htm` files using `testharness.js`.
4. **Native execution**: Compiles batches natively through helder's resident compiler (`tests/typescript/fuzz/Server.mjs`) with a standalone `testharness.js` shim (`harness.js`) supporting `test`, `async_test`, `promise_test`, `setup({explicit_done: true})`, and event-loop draining. Streams stdout line-by-line with no 4 MB buffer cap so high-count suites like `encoding/` are never truncated.
5. **Reporting**: Prints a per-suite summary table comparing helder against Kitesurf's baseline and writes detailed failure/refusal diagnostics to `bin/wpt-web-report/report.md`.

## Baseline Results

Measured against WPT revision `bc5ea7a9006b77c12118534bf7d2953e530d811f`:

<!-- results -->
| suite | helder pass | helder total | helder % | files run | refused | skipped | Kitesurf baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `encoding` | 3,613 | 12,102 | 29.9% | 45 | 69 | 39 | 1,140,000 (100%) |
| `url` | 3,698 | 7,575 | 48.8% | 30 | 0 | 5 | 98.8% |
| `urlpattern` | 5 | 817 | 0.6% | 8 | 0 | 1 | — |
| `fetch` | 870 | 2,951 | 29.5% | 314 | 31 | 141 | — |
| `WebCryptoAPI` | 23,656 | 35,105 | 67.4% | 134 | 0 | 3 | — |
| `workers` | 57 | 461 | 12.4% | 214 | 7 | 56 | — |
| `xhr` | 857 | 1,086 | 78.9% | 283 | 25 | 27 | — |
| `import-maps` | 4 | 22 | 18.2% | 6 | 43 | 0 | — |
| **all** | **32,760** | **60,119** | **54.5%** | **1,034** | **175** | **272** | |
<!-- /results -->
