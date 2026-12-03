import fs from 'node:fs'
import os from 'node:os'
import vm from 'node:vm'
import net from 'node:net'
import path from 'node:path'
import readline from 'node:readline'
import {spawn, spawnSync} from 'node:child_process'
import {Server} from '../typescript/fuzz/Server.mjs'

// Standalone WPT Web APIs runner for helder (outside tests/dom-api/).
// Measures helder's WPT pass counts across:
//   encoding/, url/, urlpattern/, fetch/, WebCryptoAPI/, workers/, xhr/,
//   import-maps/, streams/, compression/, FileAPI/, console/, mimesniff/
//
// Usage:
//   node tests/wpt-web/run.mjs [suite-or-filter ...] [--jobs=N] [--batch=N] [--limit=MS] [--rebuild] [--verbose] [--compiled] [--checkout]
//
// Default mode pre-compiles ONE native interpreter binary (tests/wpt-web/WptWeb.hx ->
// bin/wpt-web-runner) and executes WPT files directly through helder.js.eval + Modules
// in parallel workers with O(1) per-file memory and compact summary streaming.
// Manages its own sparse WPT checkout at bin/wpt-web pinned to REVISION so it
// never conflicts with bin/wpt (owned by tests/css/import-wpt.mjs / tests/dom-api/).

const REVISION = 'bc5ea7a9006b77c12118534bf7d2953e530d811f'
const WPT_REPO = 'https://github.com/web-platform-tests/wpt.git'
const SPARSE = [
  '/resources/', '/common/', '/LICENSE.md',
  '/encoding/', '/url/', '/urlpattern/', '/fetch/',
  '/WebCryptoAPI/', '/workers/', '/xhr/', '/import-maps/',
  '/streams/', '/compression/', '/FileAPI/', '/console/', '/mimesniff/',
]
const SUITES = [
  'encoding', 'url', 'urlpattern', 'fetch', 'WebCryptoAPI',
  'workers', 'xhr', 'import-maps',
  'streams', 'compression', 'FileAPI', 'console', 'mimesniff',
]
const KITESURF_BASELINE = {
  encoding: '1,140,000 (100%)',
  url: '98.8%',
  urlpattern: '—',
  fetch: '—',
  WebCryptoAPI: '—',
  workers: '—',
  xhr: '—',
  'import-maps': '—',
  streams: '—',
  compression: '—',
  FileAPI: '—',
  console: '—',
  mimesniff: '—',
}
const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.htm': 'text/html; charset=utf-8',
  '.xhtml': 'application/xhtml+xml',
  '.xml': 'application/xml',
  '.svg': 'image/svg+xml',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json',
  '.txt': 'text/plain; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.png': 'image/png',
  '.gif': 'image/gif',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.wasm': 'application/wasm',
  '.ico': 'image/x-icon',
}
const STATUS_REASONS = {
  200: 'OK', 201: 'Created', 204: 'No Content', 206: 'Partial Content',
  301: 'Moved Permanently', 302: 'Found', 303: 'See Other', 304: 'Not Modified',
  307: 'Temporary Redirect', 308: 'Permanent Redirect',
  400: 'Bad Request', 401: 'Unauthorized', 403: 'Forbidden', 404: 'Not Found',
  405: 'Method Not Allowed', 410: 'Gone', 500: 'Internal Server Error',
  502: 'Bad Gateway', 503: 'Service Unavailable',
}

const args = process.argv.slice(2)
let wantCheckout = false
let compiled = false
let rebuild = false
let verbose = false
let BATCH = null
let LIMIT = 4000
let JOBS = Math.min(4, Math.max(1, os.cpus().length))
let MAX_RSS_MB = 1536
const filters = []
for (const a of args) {
  if (a === '--checkout') wantCheckout = true
  else if (a === '--compiled') compiled = true
  else if (a === '--rebuild') rebuild = true
  else if (a === '--verbose') verbose = true
  else if (a.startsWith('--batch=')) BATCH = Math.max(1, Number(a.slice(8)) || 20)
  else if (a.startsWith('--limit=')) LIMIT = Math.max(200, Number(a.slice(8)) || 4000)
  else if (a.startsWith('--jobs=')) JOBS = Math.max(1, Number(a.slice(7)) || 1)
  else if (a.startsWith('--max-rss=')) MAX_RSS_MB = Math.max(0, Number(a.slice(10)) || 0)
  else filters.push(a)
}
if (BATCH === null) BATCH = compiled ? 20 : 32

const wpt = path.resolve('bin/wpt-web')
const work = path.resolve(`bin/wpt-web-work/work-${process.pid}`)
const reportDir = path.resolve('bin/wpt-web-report')
const here = 'tests/wpt-web'
const HARNESS = fs.readFileSync(`${here}/harness.js`, 'utf8')
const SHIMMED = /\/(resources\/(testharness|testharnessreport|testdriver|testdriver-vendor|testdriver-actions)|common\/(subset-tests|subset-tests-by-key))\.js$/

ensureCheckout(wantCheckout)
if (wantCheckout && filters.length === 0) process.exit(0)

const httpServer = await startHttpServer(wpt)
const baseOrigin = `http://localhost:${httpServer.port}`

const selectedSuites = filters.length
  ? SUITES.filter(s => filters.some(f => f === s || f.startsWith(s + '/') || s.toLowerCase() === f.toLowerCase()))
  : SUITES
const suitesToWalk = selectedSuites.length ? selectedSuites : SUITES

const files = collect(suitesToWalk, httpServer.port)
const results = new Map(), skipped = new Map(), refused = new Map()
for (const f of files) if (f.skip) skipped.set(f.id, f.skip)
const runnable = files.filter(f => !f.skip && (!filters.length || filters.some(x => x === f.suite || x.toLowerCase() === f.suite.toLowerCase() || f.id.includes(x))))
console.log(`wpt-web: ${files.length} test files, ${skipped.size} skipped, ${runnable.length} to run (mode=${compiled ? 'compiled' : 'interp'}, jobs=${compiled ? 1 : JOBS}, server ${baseOrigin})`)

fs.mkdirSync(work, {recursive: true})
const activeWorkers = new Map()
let peakWorkerRssKb = 0
let peakWorkerFile = ''
let peakTotalWorkerRssKb = 0
const rssSampler = setInterval(() => sampleWorkerRss(), 250)
rssSampler.unref()

const t0 = Date.now()
let server = null
let compiler = null
try {
  if (compiled) {
    const built = spawnSync(process.execPath, ['helder/tools/compiler/build.mjs', '--quiet'], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit']})
    if (built.status !== 0) {
      await httpServer.close()
      process.exit(1)
    }
    compiler = built.stdout.trim()
    server = await Server.start(compiler, process.cwd())
    for (let i = 0; i < runnable.length; i += BATCH) {
      await runBatchCompiled(runnable.slice(i, i + BATCH), `b${Math.floor(i / BATCH)}`)
      const c = countAll()
      console.log(`${Math.min(i + BATCH, runnable.length)}/${runnable.length} files, ${c.pass.toLocaleString('en-US')}/${c.all.toLocaleString('en-US')} subtests pass (${((Date.now() - t0) / 1000).toFixed(1)} s)`)
    }
  } else {
    const runner = buildRunner(rebuild)
    await runAllInterp(runner, runnable)
  }
} finally {
  clearInterval(rssSampler)
  if (server) server.stop()
  await httpServer.close()
  fs.rmSync(work, {recursive: true, force: true})
}
const elapsedSec = (Date.now() - t0) / 1000
report(elapsedSec)

// ---- sparse checkout management

function ensureCheckout(force) {
  const needs = force || !fs.existsSync(path.join(wpt, '.git')) || !SUITES.every(s => fs.existsSync(path.join(wpt, s)))
  if (!needs) return
  fs.mkdirSync(wpt, {recursive: true})
  const git = (...a) => {
    const r = spawnSync('git', ['-C', wpt, ...a], {stdio: 'inherit'})
    if (r.status !== 0) throw new Error(`git ${a.join(' ')} failed`)
  }
  if (!fs.existsSync(path.join(wpt, '.git'))) {
    console.log(`wpt-web: cloning sparse checkout into ${wpt} at ${REVISION.slice(0, 12)}...`)
    git('init')
    git('remote', 'add', 'origin', WPT_REPO)
  }
  git('sparse-checkout', 'set', '--no-cone', ...SPARSE)
  git('fetch', '--depth', '1', 'origin', REVISION)
  git('checkout', '--force', 'FETCH_HEAD')
}

// ---- single-binary interpreter runner (WptWeb.hx)

function newestMtime(dir) {
  let max = 0
  const stack = [dir]
  while (stack.length) {
    const cur = stack.pop()
    let entries
    try { entries = fs.readdirSync(cur, {withFileTypes: true}) } catch (_) { continue }
    for (const e of entries) {
      const p = path.join(cur, e.name)
      if (e.isDirectory()) {
        if (e.name !== 'node_modules' && e.name !== 'bin' && e.name !== '.git') stack.push(p)
      } else if (e.name.endsWith('.hx') || e.name.endsWith('.bin')) {
        try {
          const mt = fs.statSync(p).mtimeMs
          if (mt > max) max = mt
        } catch (_) {}
      }
    }
  }
  return max
}

function buildRunner(force) {
  const osName = {darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux'
  const base = path.resolve('bin/wpt-web-runner')
  const exe = osName === 'windows' ? `${base}.exe` : base
  if (!force && fs.existsSync(exe)) {
    const exeMtime = fs.statSync(exe).mtimeMs
    const hxMtime = Math.max(fs.statSync(path.join(here, 'WptWeb.hx')).mtimeMs, newestMtime('helder'))
    if (exeMtime >= hxMtime) return exe
  }
  fs.mkdirSync(path.dirname(base), {recursive: true})
  const hxArgs = [
    '-D', 'hxmc.markup-braces',
    '-cp', '.', '-cp', here,
    '-main', 'WptWeb',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', 'helder.worker',
    '-D', 'helder.eval',
    '-D', `helder.os=${osName}`,
    ...(osName === 'linux' ? ['-D', 'hxmc.libc=glibc'] : []),
    '--custom-target', `hxmc=${base}`,
  ]
  const tb = Date.now()
  console.log(`wpt-web: building ${path.relative(process.cwd(), exe)}...`)
  const b = spawnSync(process.execPath, ['node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs', ...hxArgs], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']})
  if (b.status !== 0) {
    process.stderr.write((b.stdout || '') + (b.stderr || ''))
    process.exit(1)
  }
  console.log(`wpt-web: built ${path.relative(process.cwd(), exe)} in ${((Date.now() - tb) / 1000).toFixed(1)} s`)
  return exe
}

function makeBalancedBatches(list, batchSize) {
  if (list.length === 0) return []
  const count = Math.max(Math.min(JOBS, list.length), Math.ceil(list.length / batchSize))
  const buckets = Array.from({length: count}, () => [])
  // Interleave files across batches so heavy suites/files spread evenly across workers.
  for (let i = 0; i < list.length; i++) buckets[i % count].push(list[i])
  return buckets.filter(b => b.length > 0)
}

async function runAllInterp(runner, list) {
  const batches = makeBalancedBatches(list, BATCH)
  let nextIdx = 0
  let completedFiles = 0
  let lastLog = Date.now()
  const workerCount = Math.min(JOBS, Math.max(1, batches.length))
  const workers = Array.from({length: workerCount}, (_, w) => (async () => {
    while (true) {
      const bi = nextIdx++
      if (bi >= batches.length) break
      const batch = batches[bi]
      await runBatchInterp(runner, batch, `w${w}_b${bi}`)
      completedFiles += batch.length
      if (Date.now() - lastLog >= 2000 || completedFiles >= list.length) {
        lastLog = Date.now()
        const c = countAll()
        console.log(`${completedFiles}/${list.length} files, ${c.pass.toLocaleString('en-US')}/${c.all.toLocaleString('en-US')} subtests pass (${((Date.now() - t0) / 1000).toFixed(1)} s)`)
      }
    }
  })())
  await Promise.all(workers)
}

async function runBatchInterp(runner, list, name) {
  let pending = list
  let attempt = 0
  while (pending.length) {
    const batchFile = path.join(work, `${name}_${attempt++}.json`)
    const payload = {
      wptRoot: wpt,
      port: httpServer.port,
      harness: HARNESS,
      limit: LIMIT,
      verbose,
      maxFails: 25,
      tests: pending.map(f => ({
        id: f.id,
        page: f.page,
        url: `${baseOrigin}/${f.id}${f.search ?? ''}`,
        scripts: f.scripts,
        limit: LIMIT,
      })),
    }
    fs.writeFileSync(batchFile, JSON.stringify(payload))
    const r = await executeStreaming(runner, [batchFile], pending, 60000 + pending.length * (LIMIT + 1500))
    fs.rmSync(batchFile, {force: true})

    const done = new Set(r.ended)
    for (const f of pending) {
      if (r.summaries.has(f.id) || r.failures.has(f.id) || r.harness.has(f.id) || done.has(f.id)) {
        const s = r.summaries.get(f.id) ?? {pass: 0, fail: 0, timeout: 0, notrun: 0, precond: 0}
        results.set(f.id, {
          ...s,
          failures: r.failures.get(f.id) ?? [],
          harness: r.harness.get(f.id),
        })
      }
    }
    const firstUndone = pending.findIndex(f => !done.has(f.id))
    if (firstUndone < 0) return
    const bad = pending[firstUndone]
    const prev = results.get(bad.id) ?? {pass: 0, fail: 0, timeout: 0, notrun: 0, precond: 0, failures: []}
    results.set(bad.id, {
      ...prev,
      harness: r.rssExceeded ? `rss limit exceeded (>${MAX_RSS_MB} MB)` : r.hung ? 'hang' : `crash: ${firstLine(r.stderr) || 'exit ' + r.code}`,
    })
    pending = pending.slice(firstUndone + 1)
  }
}

function sampleWorkerRss() {
  if (activeWorkers.size === 0) return
  try {
    const pidList = [...activeWorkers.keys()].join(',')
    const out = spawnSync('ps', ['-o', 'pid=,rss=', '-p', pidList], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore']})
    if (out.status !== 0 || !out.stdout) return
    let total = 0
    for (const line of out.stdout.split('\n')) {
      const m = /^\s*(\d+)\s+(\d+)/.exec(line)
      if (!m) continue
      const pid = Number(m[1]), kb = Number(m[2])
      if (kb > 0) {
        const info = activeWorkers.get(pid)
        if (kb > peakWorkerRssKb) {
          peakWorkerRssKb = kb
          peakWorkerFile = info?.currentFile ?? ''
        }
        total += kb
        if (MAX_RSS_MB > 0 && kb > MAX_RSS_MB * 1024 && info && !info.rssExceeded) {
          info.rssExceeded = true
          try { info.child.kill('SIGKILL') } catch (_) {}
        }
      }
    }
    if (total > peakTotalWorkerRssKb) peakTotalWorkerRssKb = total
  } catch (_) {}
}

// ---- legacy AOT compiled mode (--compiled)

const BUILD_LIMIT = (n) => (180 + 18 * n) * 1000

async function runBatchCompiled(list, name) {
  let pending = list.filter(f => {
    try {
      const src = f.scripts.filter(s => s.kind !== 'importmap').map(s => s.code).join('\n;\n')
      new vm.Script(`(function () {\n${src}\n})`)
      return true
    } catch (e) {
      refused.set(f.id, `syntax: ${firstLine(e.message)}`)
      return false
    }
  })
  while (pending.length) {
    const r = await runHelder(pending, name)
    if (r.refused) {
      if (pending.length === 1) {
        refused.set(pending[0].id, r.refused)
        return
      }
      const bad = new Map(), at = e => r.ranges.findIndex(([from, to]) => e.line >= from && e.line <= to)
      const first = r.errors.findIndex(e => /TS1\d\d\d\b/.test(e.text))
      const errors = r.errors.filter((e, i) => first < 0 || i <= first || !/TS1\d\d\d\b/.test(e.text))
      const named = e => {
        const m = /unknown binding ([\w$]+)/.exec(e.text)
        return m ? pending.filter(f => new RegExp(`(^|[^\\w$.])${m[1].replace(/\$/g, '\\$')}\\b`).test(f.scripts.map(s => s.code).join('\n'))) : []
      }
      let placed = true
      for (const e of errors) {
        const f = pending[at(e)], by = f ? [f] : named(e)
        if (by.length === 0) placed = false
        for (const x of by) bad.set(x, (bad.get(x) ?? []).concat(e.text))
      }
      if (bad.size && bad.size < pending.length && placed) {
        for (const [f, texts] of bad) refused.set(f.id, firstLine(texts.join(' ')))
        pending = pending.filter(f => !bad.has(f))
        continue
      }
      const half = Math.ceil(pending.length / 2)
      await runBatchCompiled(pending.slice(0, half), name + 'a')
      await runBatchCompiled(pending.slice(half), name + 'b')
      return
    }
    const done = new Set(r.ended)
    for (const f of pending) if (r.summaries.has(f.id) || r.failures.has(f.id) || r.harness.has(f.id) || done.has(f.id)) {
      const s = r.summaries.get(f.id) ?? {pass: 0, fail: 0, timeout: 0, notrun: 0, precond: 0}
      results.set(f.id, {...s, failures: r.failures.get(f.id) ?? [], harness: r.harness.get(f.id)})
    }
    const last = pending.find(f => !done.has(f.id))
    if (!last) return
    const prev = results.get(last.id) ?? {pass: 0, fail: 0, timeout: 0, notrun: 0, precond: 0, failures: []}
    results.set(last.id, {...prev, harness: r.hung ? 'hang' : `crash: ${firstLine(r.stderr)}`})
    pending = pending.slice(pending.indexOf(last) + 1)
  }
}

async function runHelder(list, name) {
  const file = path.join(work, `${name}.mjs`), exe = path.join(work, name)
  const text = program(list)
  fs.writeFileSync(file, text)
  const tb = Date.now()
  let timer
  const b = await Promise.race([server.build(file, exe), new Promise(resolve => timer = setTimeout(() => resolve(null), BUILD_LIMIT(list.length)))])
  clearTimeout(timer)
  console.log(`  ${name}: ${list.length} files built in ${Math.round((Date.now() - tb) / 1000)} s${b ? '' : ' (stopped at limit)'}`)
  if (!b) {
    server.stop()
    server = await Server.start(compiler, process.cwd())
    return {refused: `compile ran past ${BUILD_LIMIT(list.length) / 1000} s`, errors: [], ranges: []}
  }
  if (!b.ok) {
    const lines = text.split('\n')
    const starts = list.map((_, i) => lines.indexOf(`function __body${i}() {`) + 1)
    const tail = lines.findIndex(l => l.startsWith('const __pages = ')) + 1
    const ranges = starts.map((from, i) => [from, (i + 1 < starts.length ? starts[i + 1] : tail) - 1])
    fs.writeFileSync(file + '.log', b.messages)
    const out = b.messages.split('\n'), errors = []
    for (let i = 0; i < out.length; i++) {
      const m = new RegExp(`${name}\\.mjs:(\\d+):`).exec(out[i])
      if (m) errors.push({line: Number(m[1]), text: out.slice(i, i + 4).join(' ')})
    }
    return {refused: firstLine(out.filter(l => /ERROR|error|TS\d|TSHX/.test(l)).join(' ')) || 'build failed', errors, ranges}
  }
  const r = await executeStreaming(exe, [], list, 30000 + list.length * (LIMIT + 1000))
  fs.rmSync(exe, {force: true})
  return r
}

function executeStreaming(exe, exeArgs, list, timeoutMs) {
  return new Promise(resolve => {
    const child = spawn(exe, exeArgs, {stdio: ['ignore', 'pipe', 'pipe']})
    const workerInfo = {child, currentFile: list[0]?.id ?? '', rssExceeded: false}
    if (child.pid) activeWorkers.set(child.pid, workerInfo)
    const summaries = new Map(), failures = new Map(), harness = new Map(), ended = []
    let stderr = '', hung = false
    const idleMs = Math.max(60000, LIMIT * 3)
    let idleTimer = null, doneTimer = null
    const bumpIdle = () => {
      if (idleTimer) clearTimeout(idleTimer)
      idleTimer = setTimeout(() => {
        if (ended.length < list.length) hung = true
        child.kill('SIGKILL')
      }, idleMs)
    }
    bumpIdle()
    const rl = readline.createInterface({input: child.stdout, crlfDelay: Infinity})
    rl.on('line', line => {
      bumpIdle()
      const m = /^([#RFHSE]) (\d+)(?:\t(.*))?$/.exec(line)
      if (!m) return
      const f = list[Number(m[2])]
      if (!f) return
      const tag = m[1]
      if (tag === '#') {
        workerInfo.currentFile = f.id
        return
      } else if (tag === 'E') {
        ended.push(f.id)
        if (ended.length >= list.length && !doneTimer) {
          doneTimer = setTimeout(() => child.kill('SIGKILL'), 250)
        }
      } else if (tag === 'H') {
        harness.set(f.id, m[3])
      } else if (tag === 'S') {
        const parts = (m[3] ?? '').split('\t').map(Number)
        summaries.set(f.id, {
          pass: parts[0] || 0,
          fail: parts[1] || 0,
          timeout: parts[2] || 0,
          notrun: parts[3] || 0,
          precond: parts[4] || 0,
        })
      } else if (tag === 'F') {
        const parts = (m[3] ?? '').split('\t')
        const status = parts[0], test = parts[1] ?? '', message = parts.slice(2).join('\t')
        let arr = failures.get(f.id)
        if (!arr) { arr = []; failures.set(f.id, arr) }
        arr.push({status, name: test, message})
      } else if (tag === 'R') {
        const parts = (m[3] ?? '').split('\t')
        const status = parts[0], test = parts[1] ?? '', message = parts.slice(2).join('\t')
        let s = summaries.get(f.id)
        if (!s) { s = {pass: 0, fail: 0, timeout: 0, notrun: 0, precond: 0}; summaries.set(f.id, s) }
        if (status === 'PASS') s.pass++
        else if (status === 'FAIL') s.fail++
        else if (status === 'TIMEOUT') s.timeout++
        else if (status === 'NOTRUN') s.notrun++
        else s.precond++
        if (status !== 'PASS') {
          let arr = failures.get(f.id)
          if (!arr) { arr = []; failures.set(f.id, arr) }
          if (verbose || arr.length < 25) arr.push({status, name: test, message})
        }
      }
    })
    child.stderr.on('data', d => {
      if (stderr.length < 32768) stderr += d.toString()
    })
    const timer = setTimeout(() => {
      hung = true
      child.kill('SIGKILL')
    }, timeoutMs)
    child.once('close', code => {
      if (child.pid) activeWorkers.delete(child.pid)
      clearTimeout(timer)
      if (idleTimer) clearTimeout(idleTimer)
      if (doneTimer) clearTimeout(doneTimer)
      rl.close()
      resolve({summaries, failures, harness, ended, hung, rssExceeded: workerInfo.rssExceeded, stderr, code})
    })
  })
}

function program(list) {
  const urls = list.map(f => `${baseOrigin}/${f.id}${f.search ?? ''}`)
  const bodies = list.map((f, i) => {
    const src = f.scripts.filter(s => s.kind !== 'importmap').map(s => s.code).join('\n;\n')
    const prologue = []
    if (!/\b(?:var|let|const|function)\s+location\b/.test(src)) {
      prologue.push(`const location = __makeLocation(__urls[${i}]);`)
    }
    if (/\bfetch\b/.test(src) && !/\b(?:var|let|const|function)\s+fetch\b/.test(src)) {
      prologue.push(`const fetch = __wrapFetch(__urls[${i}], globalThis.fetch);`)
    }
    if (/\bRequest\b/.test(src) && !/\b(?:var|let|const|function|class)\s+Request\b/.test(src)) {
      prologue.push(`const Request = __wrapRequest(__urls[${i}], globalThis.Request);`)
    }
    return `function __body${i}() {\n${prologue.join('\n')}\n${src}\n}`
  })
  return `${HARNESS}
${bodies.join('\n')}
const __pages = ${JSON.stringify(list.map(f => f.page))}
const __urls = ${JSON.stringify(urls)}
const __bodies = [${list.map((_, i) => `__body${i}`).join(', ')}]
async function __main() {
  for (let i = 0; i < __bodies.length; i++) await __run(i, __pages[i], __urls[i], __bodies[i], ${LIMIT})
}
__main()
export {}
`
}

// ---- test discovery & parsing

function collect(suites, port) {
  const out = []
  for (const suite of suites) {
    const dir = path.join(wpt, suite)
    if (!fs.existsSync(dir)) continue
    for (const file of walk(dir)) {
      const id = path.relative(wpt, file).split(path.sep).join('/')
      const base = path.basename(file)
      if (/\.(html?|xhtml)$/.test(base)) {
        const text = fs.readFileSync(file, 'utf8')
        if (!/testharness\.js/.test(text)) continue
        out.push({id, suite, ...parseHtml(file, text, port)})
      } else if (/\.(any|window)\.js$/.test(base)) {
        const text = fs.readFileSync(file, 'utf8')
        out.push({id, suite, ...parseJsTest(file, text, port)})
      }
    }
  }
  return out.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
}

function substitute(text, port) {
  const p = String(port)
  return text
    .replace(/\{\{host\}\}/g, 'localhost')
    .replace(/\{\{hosts\[\]\[\]\}\}/g, 'localhost')
    .replace(/\{\{hosts\[\]\[www1?\]\}\}/g, '127.0.0.1')
    .replace(/\{\{hosts\[\]\[www2\]\}\}/g, '127.0.0.1')
    .replace(/\{\{hosts\[alt\]\[\]\}\}/g, '127.0.0.1')
    .replace(/\{\{hosts\[alt\]\[www\d*\]\}\}/g, '127.0.0.1')
    .replace(/\{\{domains\[[^\]]*\]\}\}/g, '127.0.0.1')
    .replace(/\{\{ports\[http\]\[\d+\]\}\}/g, p)
    .replace(/\{\{ports\[https[^\]]*\]\[\d+\]\}\}/g, p)
    .replace(/\{\{ports\[ws\]\[\d+\]\}\}/g, p)
    .replace(/\{\{ports\[wss\]\[\d+\]\}\}/g, p)
    .replace(/\{\{location\[scheme\]\}\}/g, 'http')
    .replace(/\{\{location\[host\]\}\}/g, `localhost:${p}`)
    .replace(/\{\{location\[server\]\}\}/g, `http://localhost:${p}`)
}

function resolveScriptUrl(file, src, port) {
  const rel = path.relative(wpt, file).split(path.sep).join('/')
  const pageUrl = `http://localhost:${port}/${rel}`
  try { return new URL(src, pageUrl).href } catch (_) { return pageUrl }
}

function parseHtml(file, rawText, port) {
  if (/-manual\./.test(file)) return {skip: 'manual'}
  if (/\.xhtml$/.test(file)) return {skip: 'XHTML'}
  let text = rawText
  if (/\.sub\./.test(file)) {
    text = substitute(rawText, port)
    if (/\{\{[^}]+\}\}/.test(text)) return {skip: 'unsupported server substitution'}
  }
  if (/<iframe|window\.open\(|\.contentDocument|\.contentWindow/.test(text)) return {skip: 'frames or multiple windows'}
  const scripts = []
  for (const m of text.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)) {
    const attrs = m[1]
    const type = /\btype\s*=\s*["']?([^"'\s>]+)/i.exec(attrs)?.[1]?.toLowerCase()
    if (type === 'importmap') {
      scripts.push({kind: 'importmap', code: m[2]})
      continue
    }
    if (type && !/javascript|^module$/i.test(type)) continue
    const kind = type === 'module' ? 'module' : 'classic'
    const src = /\bsrc\s*=\s*["']?([^"'\s>]+)/i.exec(attrs)?.[1]
    if (src) {
      const s = includeScript(file, src, port)
      if (s === null) continue
      if (s === undefined) return {skip: `missing script ${src}`}
      scripts.push({kind, code: s, url: resolveScriptUrl(file, src, port)})
    } else {
      scripts.push({kind, code: m[2]})
    }
  }
  if (scripts.length === 0) return {skip: 'no runnable scripts'}
  return {page: text, scripts}
}

function parseJsTest(file, rawText, port) {
  let text = rawText
  if (/\.sub\./.test(file)) {
    text = substitute(rawText, port)
    if (/\{\{[^}]+\}\}/.test(text)) return {skip: 'unsupported server substitution'}
  }
  const globals = /^\/\/ META: global=(.*)$/m.exec(text)?.[1]
  if (globals && !/\b(window|default)\b/.test(globals)) return {skip: `globals ${globals.trim()}`}
  const scripts = []
  for (const m of text.matchAll(/^\/\/ META: script=(.*)$/gm)) {
    const src = m[1].trim()
    const s = includeScript(file, src, port)
    if (s === null) continue
    if (s === undefined) return {skip: `missing script ${src}`}
    scripts.push({kind: 'classic', code: s, url: resolveScriptUrl(file, src, port)})
  }
  scripts.push({kind: 'classic', code: text})
  const title = /^\/\/ META: title=(.*)$/m.exec(text)?.[1]?.trim() ?? path.basename(file)
  return {page: `<!doctype html><title>${title.replace(/</g, '&lt;')}</title><body>`, scripts}
}

function includeScript(file, src, port) {
  const cleanSrc = src.split('?')[0].split('#')[0]
  if (/^https?:\/\//i.test(cleanSrc)) return undefined
  const target = cleanSrc.startsWith('/') ? path.join(wpt, cleanSrc) : path.resolve(path.dirname(file), cleanSrc)
  const normalized = target.split(path.sep).join('/')
  if (SHIMMED.test(normalized)) return null
  if (!fs.existsSync(target) || !fs.statSync(target).isFile()) return undefined
  let code = fs.readFileSync(target, 'utf8')
  if (/\.sub\.js$/.test(cleanSrc)) {
    code = substitute(code, port)
  }
  return code
}

function* walk(dir) {
  for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) {
      if (!['resources', 'support', 'crashtests', 'tools', 'historical'].includes(e.name)) yield* walk(p)
    } else yield p
  }
}

// ---- lightweight raw HTTP/1.1 test server (arbitrary methods, raw .asis, .headers, emulated .py)

async function startHttpServer(rootDir) {
  const stash = new Map()
  const sockets = new Set()
  const srv = net.createServer(socket => {
    sockets.add(socket)
    socket.on('close', () => sockets.delete(socket))
    socket.on('error', () => {})
    handleSocket(socket, rootDir, stash, () => srv.address().port)
  })
  await new Promise(resolve => srv.listen(0, resolve))
  const {port} = srv.address()
  return {
    port,
    close: () => {
      for (const s of sockets) s.destroy()
      return new Promise(resolve => srv.close(resolve))
    },
  }
}

function handleSocket(socket, rootDir, stash, getPort) {
  let buf = Buffer.alloc(0)
  let handled = false

  const tryParse = () => {
    if (handled) return
    const headEnd = buf.indexOf('\r\n\r\n')
    if (headEnd < 0) return
    const headStr = buf.subarray(0, headEnd).toString('latin1')
    const lines = headStr.split('\r\n')
    const reqLine = lines[0] || ''
    const sp1 = reqLine.indexOf(' ')
    const sp2 = sp1 >= 0 ? reqLine.indexOf(' ', sp1 + 1) : -1
    if (sp1 <= 0 || sp2 <= sp1) {
      socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n')
      handled = true
      return
    }
    const method = reqLine.slice(0, sp1)
    const rawUrl = reqLine.slice(sp1 + 1, sp2)
    const rawPairs = []
    const headers = {}
    for (let i = 1; i < lines.length; i++) {
      const col = lines[i].indexOf(':')
      if (col <= 0) continue
      const k = lines[i].slice(0, col).trim()
      const v = lines[i].slice(col + 1).replace(/^[ \t]+/, '')
      rawPairs.push([k, v])
      const kl = k.toLowerCase()
      if (headers[kl] !== undefined) headers[kl] += ', ' + v
      else headers[kl] = v
    }

    const rest = buf.subarray(headEnd + 4)
    let body = null
    if ((headers['transfer-encoding'] || '').toLowerCase().includes('chunked')) {
      body = decodeChunked(rest)
      if (body === null) return // wait for more bytes
    } else if (headers['content-length'] !== undefined) {
      const cl = Number(headers['content-length']) || 0
      if (rest.length < cl) return // wait for more bytes
      body = rest.subarray(0, cl)
    } else {
      body = Buffer.alloc(0)
    }

    handled = true
    const req = {method, url: rawUrl, headers, rawPairs}
    const res = makeRawResponse(socket)
    dispatchRequest(req, res, body, rootDir, stash, getPort()).catch(e => {
      if (!res.headersSent && !socket.destroyed) {
        res.send(500, 'Internal Server Error', [['Content-Type', 'text/plain']], Buffer.from(String(e)))
      } else if (!socket.destroyed) {
        socket.end()
      }
    })
  }

  socket.on('data', chunk => {
    buf = Buffer.concat([buf, chunk])
    tryParse()
  })
}

function decodeChunked(buf) {
  const parts = []
  let pos = 0
  while (true) {
    const crlf = buf.indexOf('\r\n', pos)
    if (crlf < 0) return null
    const sizeHex = buf.subarray(pos, crlf).toString('latin1').split(';')[0].trim()
    const size = parseInt(sizeHex, 16)
    if (Number.isNaN(size)) return Buffer.concat(parts)
    pos = crlf + 2
    if (size === 0) {
      if (buf.length < pos + 2) return null
      return Buffer.concat(parts)
    }
    if (buf.length < pos + size + 2) return null
    parts.push(buf.subarray(pos, pos + size))
    pos += size + 2
  }
}

function makeRawResponse(socket) {
  let headersSent = false
  let ended = false
  return {
    get headersSent() { return headersSent },
    get destroyed() { return socket.destroyed || ended },
    send(status, reason, headerPairs, bodyBuf, isHead = false) {
      if (ended || socket.destroyed) return
      headersSent = true
      ended = true
      const body = bodyBuf == null ? Buffer.alloc(0) : (Buffer.isBuffer(bodyBuf) ? bodyBuf : Buffer.from(String(bodyBuf), 'utf8'))
      const statusText = reason ?? STATUS_REASONS[status] ?? ''
      let head = `HTTP/1.1 ${status} ${statusText}\r\n`
      let hasCL = false
      for (const [k, v] of headerPairs) {
        if (k.toLowerCase() === 'content-length') hasCL = true
        head += `${k}: ${v}\r\n`
      }
      if (!hasCL && status !== 204 && status !== 304) head += `Content-Length: ${body.length}\r\n`
      head += `Connection: close\r\n\r\n`
      const headBuf = Buffer.from(head, 'latin1')
      socket.end(isHead || status === 204 || status === 304 ? headBuf : Buffer.concat([headBuf, body]))
    },
    writeHeadStream(status, reason, headerPairs) {
      if (headersSent || socket.destroyed) return
      headersSent = true
      const statusText = reason ?? STATUS_REASONS[status] ?? ''
      let head = `HTTP/1.1 ${status} ${statusText}\r\n`
      for (const [k, v] of headerPairs) head += `${k}: ${v}\r\n`
      head += `Connection: close\r\n\r\n`
      socket.write(Buffer.from(head, 'latin1'))
    },
    write(chunk) {
      if (ended || socket.destroyed) return
      socket.write(Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), 'utf8'))
    },
    end() {
      if (ended || socket.destroyed) return
      ended = true
      socket.end()
    },
    rawEnd(rawBuf) {
      if (ended || socket.destroyed) return
      headersSent = true
      ended = true
      socket.end(rawBuf)
    },
  }
}

async function dispatchRequest(req, res, body, rootDir, stash, port) {
  const parsed = new URL(req.url || '/', `http://localhost:${port}`)
  const pathname = decodeURIComponent(parsed.pathname)
  const isHead = req.method === 'HEAD'

  if (pathname.endsWith('.py')) {
    if (await handlePyEndpoint(pathname, parsed, req, res, body, stash, port)) return
  }

  const safePath = path.normalize(pathname).replace(/^(\.\.(\/|\\|$))+/, '')
  const fullPath = path.join(rootDir, safePath)
  if (!fullPath.startsWith(rootDir) || !fs.existsSync(fullPath) || !fs.statSync(fullPath).isFile()) {
    res.send(404, 'Not Found', [['Content-Type', 'text/plain']], Buffer.from('Not Found'), isHead)
    return
  }

  if (fullPath.endsWith('.asis')) {
    let raw = fs.readFileSync(fullPath)
    // Ensure HTTP header block terminates cleanly with CRLF CRLF if file ends in a single newline.
    if (raw.indexOf('\r\n\r\n') < 0 && raw.indexOf('\n\n') < 0) {
      const normalized = raw.toString('latin1').replace(/\r?\n/g, '\r\n')
      raw = Buffer.from(normalized.endsWith('\r\n') ? normalized + '\r\n' : normalized + '\r\n\r\n', 'latin1')
    }
    res.rawEnd(raw)
    return
  }

  const hdrs = []
  const ext = path.extname(fullPath).toLowerCase()
  if (MIME_TYPES[ext]) hdrs.push(['Content-Type', MIME_TYPES[ext]])
  applyHeadersSidecar(path.join(path.dirname(fullPath), '__dir__.headers'), hdrs)
  applyHeadersSidecar(fullPath + '.headers', hdrs)

  let data = fs.readFileSync(fullPath)
  const pipe = parsed.searchParams.get('pipe') ?? ''
  if (/\.sub\./.test(fullPath) || pipe.split('|').includes('sub')) {
    let text = substitute(data.toString('utf8'), port)
    text = text.replace(/\{\{GET\[([^\]]+)\]\}\}/g, (_, k) => parsed.searchParams.get(k) ?? '')
    data = Buffer.from(text, 'utf8')
  }
  res.send(200, 'OK', hdrs, data, isHead)
}

function applyHeadersSidecar(filePath, hdrs) {
  if (!fs.existsSync(filePath)) return
  const text = fs.readFileSync(filePath, 'utf8')
  for (const line of text.split(/\r?\n/)) {
    const idx = line.indexOf(':')
    if (idx <= 0) continue
    const k = line.slice(0, idx).trim()
    const v = line.slice(idx + 1).trim()
    if (k.toLowerCase() === 'content-type') {
      const existing = hdrs.findIndex(([ek]) => ek.toLowerCase() === 'content-type')
      if (existing >= 0) { hdrs[existing][1] = v; continue }
    }
    hdrs.push([k, v])
  }
}

// Raw query-string percent-decoding preserving arbitrary byte sequences (e.g. %FE%FF, %FF, %00)
function rawQueryParamBytes(search, name) {
  if (!search || search.length <= 1) return null
  const pairs = search.slice(1).split('&')
  for (const p of pairs) {
    const eq = p.indexOf('=')
    const k = eq >= 0 ? p.slice(0, eq) : p
    if (k === name) {
      const raw = eq >= 0 ? p.slice(eq + 1) : ''
      return percentDecodeRaw(raw.replace(/\+/g, ' '))
    }
  }
  return null
}

function percentDecodeRaw(str) {
  const bytes = []
  for (let i = 0; i < str.length; i++) {
    if (str[i] === '%' && i + 2 < str.length) {
      const hex = str.slice(i + 1, i + 3)
      if (/^[0-9a-fA-F]{2}$/.test(hex)) {
        bytes.push(parseInt(hex, 16))
        i += 2
        continue
      }
    }
    const ch = str.charCodeAt(i)
    if (ch < 0x80) bytes.push(ch)
    else for (const b of Buffer.from(str[i], 'utf8')) bytes.push(b)
  }
  return Buffer.from(bytes)
}

async function handlePyEndpoint(pathname, parsed, req, res, body, stash, port) {
  const q = parsed.searchParams
  const base = path.basename(pathname)
  const isHead = req.method === 'HEAD'

  // xhr/resources/content.py
  if (pathname.endsWith('/xhr/resources/content.py') || base === 'content.py') {
    let ct = 'text/plain'
    if (q.has('response_charset_label')) ct += `;charset=${q.get('response_charset_label')}`
    const queryStr = parsed.search ? parsed.search.slice(1) : ''
    const rawContent = rawQueryParamBytes(parsed.search, 'content')
    const out = rawContent !== null ? rawContent : body
    res.send(200, 'OK', [
      ['Content-Type', ct],
      ['X-Request-Method', req.method],
      ['X-Request-Query', queryStr || 'NO'],
      ['X-Request-Content-Length', req.headers['content-length'] ?? 'NO'],
      ['X-Request-Content-Type', req.headers['content-type'] ?? 'NO'],
    ], out, isHead)
    return true
  }

  // xhr/resources/status.py & fetch/api/resources/status.py
  if (base === 'status.py') {
    const code = Number(q.get('code') ?? 200)
    const text = q.get('text') ?? 'OMG'
    const rawContent = rawQueryParamBytes(parsed.search, 'content')
    const content = rawContent !== null ? rawContent : Buffer.alloc(0)
    const type = q.get('type') ?? ''
    const hdrs = [['X-Request-Method', req.method]]
    if (type !== '') hdrs.push(['Content-Type', type])
    res.send(code, text, hdrs, content, isHead)
    return true
  }

  // xhr/resources/parse-headers.py
  if (base === 'parse-headers.py') {
    const hdrs = []
    const val = rawQueryParamBytes(parsed.search, 'my-custom-header')
    if (val !== null) hdrs.push(['My-Custom-Header', val.toString('latin1')])
    res.send(200, 'OK', hdrs, Buffer.alloc(0), isHead)
    return true
  }

  // xhr/resources/accept.py & accept-language.py
  if (base === 'accept.py') {
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(req.headers['accept'] ?? 'NO'), isHead)
    return true
  }
  if (base === 'accept-language.py') {
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(req.headers['accept-language'] ?? 'NO'), isHead)
    return true
  }

  // xhr/resources/headers.py
  if (pathname.endsWith('/xhr/resources/headers.py')) {
    res.send(200, 'OK', [
      ['Content-Type', 'text/plain'],
      ['X-Custom-Header', 'test'],
      ['Set-Cookie', 'test'],
      ['Set-Cookie2', 'test'],
      ['X-Custom-Header-Empty', ''],
      ['X-Custom-Header-Comma', '1'],
      ['X-Custom-Header-Comma', '2'],
      ['X-Custom-Header-Bytes', Buffer.from('…', 'utf8').toString('latin1')],
    ], Buffer.from('TEST'), isHead)
    return true
  }

  // xhr/resources/redirect.py
  if (pathname.endsWith('/xhr/resources/redirect.py')) {
    const code = Number(q.get('code') ?? 302)
    let loc = q.get('location') ?? `${pathname}?followed`
    if (loc.startsWith('redirect.py')) loc += `&code=${code}`
    if (q.has('delay')) await sleep(Number(q.get('delay')) || 0)
    if (q.has('followed')) {
      res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from('MAGIC HAPPENED'), isHead)
    } else {
      res.send(code, 'WEBSRT MARKETING', [['Location', loc]], Buffer.from('TEST'), isHead)
    }
    return true
  }

  // common/redirect.py
  if (pathname.endsWith('/common/redirect.py')) {
    const status = Number(q.get('status') ?? 302)
    const hdrs = []
    if (q.has('location')) hdrs.push(['Location', q.get('location')])
    if (q.has('enable-cors') && req.headers.origin) {
      hdrs.push(['Content-Type', 'text/plain'])
      hdrs.push(['Access-Control-Allow-Origin', req.headers.origin])
      hdrs.push(['Access-Control-Allow-Credentials', 'true'])
    }
    res.send(status, STATUS_REASONS[status] ?? 'Found', hdrs, Buffer.alloc(0), isHead)
    return true
  }

  // fetch/api/resources/redirect.py
  if (pathname.endsWith('/fetch/api/resources/redirect.py')) {
    const token = q.get('token')
    const stashed = (token && stash.get(token)) || {count: 0, preflight: '0'}
    const hdrs = [
      ['Content-Type', 'text/plain'],
      ['Cache-Control', 'no-cache'],
      ['Pragma', 'no-cache'],
      ['Access-Control-Allow-Origin', req.headers.origin ?? '*'],
    ]
    if (req.headers.origin) hdrs.push(['Access-Control-Allow-Credentials', 'true'])
    if (req.method === 'OPTIONS') {
      if (q.has('allow_headers')) hdrs.push(['Access-Control-Allow-Headers', q.get('allow_headers')])
      stashed.preflight = '1'
      if (!q.has('redirect_preflight')) {
        if (token) stash.set(token, stashed)
        res.send(200, 'OK', hdrs, Buffer.alloc(0), isHead)
        return true
      }
    }
    const status = Number(q.get('redirect_status') ?? 302)
    stashed.count++
    if (q.has('location')) {
      let url = q.get('location')
      if (!q.has('simple') && (!/^[a-z]+:/i.test(url) || /^https?:/i.test(url))) {
        const sep = url.includes('?') ? '&' : '?'
        url += sep + parsed.search.slice(1) + `&count=${stashed.count}`
      }
      hdrs.push(['Location', url])
    }
    if (q.has('delay')) await sleep(Number(q.get('delay')) || 0)
    if (token) {
      stash.set(token, stashed)
      if (q.has('max_count') && stashed.count > Number(q.get('max_count'))) {
        res.send(200, 'OK', hdrs, Buffer.from(String(stashed.count - 1)), isHead)
        return true
      }
    }
    res.send(status, STATUS_REASONS[status] ?? 'Found', hdrs, Buffer.alloc(0), isHead)
    return true
  }

  // fetch/api/resources/dump-authorization-header.py
  if (base === 'dump-authorization-header.py') {
    const hdrs = [
      ['Content-Type', 'text/html'],
      ['Cache-Control', 'no-cache'],
      ['Access-Control-Allow-Origin', req.headers.origin ?? '*'],
      ['Access-Control-Allow-Headers', 'Authorization'],
    ]
    if (req.headers.origin) hdrs.push(['Access-Control-Allow-Credentials', 'true'])
    res.send(200, 'OK', hdrs, Buffer.from(req.headers['authorization'] ?? 'none'), isHead)
    return true
  }

  // xhr/resources/infinite-redirects.py
  if (base === 'infinite-redirects.py') {
    const baseUrl = `http://localhost:${port}${pathname}`
    const page = q.get('page') === 'alternate' ? 'default' : 'alternate'
    let type = q.get('type') === '301' ? 301 : 302
    let mix = 0
    if (q.get('mix') === '1') {
      mix = 1
      type = type === 301 ? 302 : 301
    }
    const loc = `${baseUrl}?page=${page}&type=${type}&mix=${mix}`
    res.send(301, 'Moved Permanently', [['Cache-Control', 'no-cache'], ['Pragma', 'no-cache'], ['Location', loc]], Buffer.from(`Hello guest. You have been redirected to ${loc}`), isHead)
    return true
  }

  // xhr/resources/inspect-headers.py
  if (pathname.endsWith('/xhr/resources/inspect-headers.py')) {
    const hdrs = [['Content-Type', 'text/plain']]
    if (q.has('cors')) {
      hdrs.push(['Access-Control-Allow-Origin', '*'])
      hdrs.push(['Access-Control-Allow-Credentials', 'true'])
      hdrs.push(['Access-Control-Allow-Methods', 'GET, POST, PUT, FOO'])
      hdrs.push(['Access-Control-Allow-Headers', 'x-test, x-foo'])
      hdrs.push(['Access-Control-Expose-Headers', 'x-request-method, x-request-content-type, x-request-query, x-request-content-length'])
    }
    const filterValue = q.get('filter_value') ?? ''
    const filterName = (q.get('filter_name') ?? '').toLowerCase()
    let result = ''
    for (const [k, v] of req.rawPairs) {
      if (filterValue) {
        if (v === filterValue) result += `${k},`
      } else if (k.toLowerCase() === filterName) {
        result += `${k}: ${v}\n`
      }
    }
    res.send(200, 'OK', hdrs, Buffer.from(result), isHead)
    return true
  }

  // fetch/api/resources/inspect-headers.py
  if (pathname.endsWith('/fetch/api/resources/inspect-headers.py')) {
    const hdrs = [['Content-Type', 'text/plain']]
    const checked = q.has('headers') ? q.get('headers').split('|') : []
    for (const h of checked) {
      const val = req.headers[h.toLowerCase()]
      if (val !== undefined) hdrs.push([`x-request-${h}`, val])
    }
    if (q.has('cors')) {
      hdrs.push(['Access-Control-Allow-Origin', req.headers.origin ?? '*'])
      hdrs.push(['Access-Control-Allow-Credentials', 'true'])
      hdrs.push(['Access-Control-Allow-Methods', 'GET, POST, HEAD'])
      hdrs.push(['Access-Control-Expose-Headers', checked.map(h => `x-request-${h}`).join(', ')])
      hdrs.push(['Access-Control-Allow-Headers', q.get('allow_headers') ?? Object.keys(req.headers).join(', ')])
    }
    res.send(200, 'OK', hdrs, Buffer.alloc(0), isHead)
    return true
  }

  // echo-headers.py
  if (base === 'echo-headers.py') {
    const out = req.rawPairs.map(([k, v]) => `${k}: ${v}`).join('\n')
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(out), isHead)
    return true
  }

  // echo-content.py
  if (base === 'echo-content.py') {
    res.send(200, 'OK', [
      ['Content-Type', 'text/plain'],
      ['X-Request-Method', req.method],
      ['X-Request-Content-Length', req.headers['content-length'] ?? 'NO'],
      ['X-Request-Content-Type', req.headers['content-type'] ?? 'NO'],
    ], body, isHead)
    return true
  }

  // echo-content-type.py
  if (base === 'echo-content-type.py') {
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(req.headers['content-type'] ?? ''), isHead)
    return true
  }

  // echo-method.py
  if (base === 'echo-method.py') {
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(req.method), isHead)
    return true
  }

  // fetch/api/resources/method.py
  if (base === 'method.py') {
    const hdrs = [
      ['x-request-method', req.method],
      ['x-request-content-type', req.headers['content-type'] ?? 'NO'],
      ['x-request-content-length', req.headers['content-length'] ?? 'NO'],
      ['x-request-content-encoding', req.headers['content-encoding'] ?? 'NO'],
      ['x-request-content-language', req.headers['content-language'] ?? 'NO'],
      ['x-request-content-location', req.headers['content-location'] ?? 'NO'],
    ]
    if (q.has('cors')) {
      hdrs.push(['Access-Control-Allow-Origin', '*'])
      hdrs.push(['Access-Control-Allow-Credentials', 'true'])
      hdrs.push(['Access-Control-Allow-Methods', 'GET, POST, PUT, FOO'])
      hdrs.push(['Access-Control-Allow-Headers', 'x-test, x-foo'])
      hdrs.push(['Access-Control-Expose-Headers', 'x-request-method'])
    }
    res.send(200, 'OK', hdrs, body, isHead)
    return true
  }

  // xhr/resources/upload.py (multipart/form-data summary)
  if (base === 'upload.py') {
    const ct = req.headers['content-type'] ?? ''
    const m = /boundary=([^;\s]+)/i.exec(ct)
    const fields = [], files = []
    if (m) {
      const boundary = '--' + m[1].replace(/^"|"$/g, '')
      const parts = body.toString('latin1').split(boundary).slice(1, -1)
      for (const p of parts) {
        const sep = p.indexOf('\r\n\r\n')
        if (sep < 0) continue
        const pHead = p.slice(0, sep)
        const pBody = p.slice(sep + 4).replace(/\r\n$/, '')
        const nameM = /name="([^"]*)"/.exec(pHead)
        const fileM = /filename="([^"]*)"/.exec(pHead)
        const typeM = /Content-Type:\s*([^\r\n]+)/i.exec(pHead)
        if (!nameM) continue
        if (fileM) files.push([nameM[1], `${fileM[1]}:${typeM ? typeM[1].trim() : 'None'}:${pBody.length}`])
        else fields.push([nameM[1], pBody])
      }
    }
    fields.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
    files.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0))
    const out = fields.map(([k, v]) => `${k}=${v},`).join('') + '\n' + files.map(([k, v]) => `${k}=${v},`).join('')
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(out, 'latin1'), isHead)
    return true
  }

  // delay.py
  if (base === 'delay.py') {
    const ms = Math.min(Number(q.get('ms') ?? 500), 10000)
    await sleep(ms)
    res.send(200, 'OK', [
      ['Access-Control-Allow-Origin', '*'],
      ['Access-Control-Allow-Methods', 'YO'],
      ['Content-Type', 'text/plain'],
    ], Buffer.from('TEST_DELAY'), isHead)
    return true
  }

  // trickle.py
  if (base === 'trickle.py') {
    const chunk = Buffer.from('TEST_TRICKLE\n')
    const ms = Math.min(Number(q.get('ms') ?? 500), 5000)
    const count = Math.min(Number(q.get('count') ?? 50), 200)
    const hdrs = []
    if (!q.has('notype')) hdrs.push(['Content-Type', 'text/plain'])
    if (q.has('specifylength')) hdrs.push(['Content-Length', String(count * chunk.length)])
    await sleep(ms)
    if (res.destroyed) return true
    res.writeHeadStream(200, 'OK', hdrs)
    if (isHead) { res.end(); return true }
    await sleep(ms)
    for (let i = 0; i < count; i++) {
      if (res.destroyed) return true
      res.write(chunk)
      await sleep(ms)
    }
    res.end()
    return true
  }

  // requri.py
  if (base === 'requri.py') {
    const out = q.has('full') ? `http://localhost:${port}${req.url}` : req.url
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from(out), isHead)
    return true
  }

  // empty-div-utf8-html.py
  if (base === 'empty-div-utf8-html.py') {
    res.send(200, 'OK', [['Content-Type', 'text/html;charset=utf-8']], Buffer.from('<!DOCTYPE html><div></div>'), isHead)
    return true
  }

  // json-with-bom.py
  if (base === 'json-with-bom.py') {
    res.send(200, 'OK', [['Content-Type', 'application/json']], Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from('{"key":"value"}')]), isHead)
    return true
  }

  // authentication.py / auth*/auth.py
  if (base === 'authentication.py' || /\/auth\d*\/auth\.py$/.test(pathname)) {
    const authHeader = req.headers['authorization']
    const expectedUser = req.headers['x-user'] ?? ''
    if (!authHeader || !authHeader.startsWith('Basic ')) {
      if (expectedUser && stash.has('auth:' + expectedUser)) {
        stash.delete('auth:' + expectedUser)
        res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from('FAIL (did not authorize)'), isHead)
      } else {
        if (expectedUser) stash.set('auth:' + expectedUser, '1')
        res.send(401, 'Unauthorized', [['WWW-Authenticate', 'Basic realm="test"']], Buffer.from('FAIL (should be transparent)'), isHead)
      }
      return true
    }
    const decoded = Buffer.from(authHeader.slice(6), 'base64').toString('utf8')
    const colon = decoded.indexOf(':')
    const user = colon >= 0 ? decoded.slice(0, colon) : decoded
    const pass = colon >= 0 ? decoded.slice(colon + 1) : ''
    const hadChallenge = expectedUser && stash.get('auth:' + expectedUser) === '1'
    if (expectedUser) stash.delete('auth:' + expectedUser)
    res.send(200, 'OK', [
      ['Content-Type', 'text/plain'],
      ['XHR-USER', expectedUser],
      ['SES-USER', user],
      ['X-challenge', hadChallenge ? 'DID' : 'DID-NOT'],
    ], Buffer.from(`${user}\n${pass}`), isHead)
    return true
  }

  // access-control-basic-allow*.py
  if (base === 'access-control-basic-allow.py' || base === 'access-control-basic-allow-star.py') {
    const origin = base === 'access-control-basic-allow-star.py' ? '*' : (req.headers.origin ?? '*')
    res.send(200, 'OK', [
      ['Content-Type', 'text/plain'],
      ['Access-Control-Allow-Origin', origin],
      ['Access-Control-Allow-Credentials', 'true'],
    ], Buffer.from('PASS: Cross-domain access allowed.'), isHead)
    return true
  }

  // encoding/resources/single-byte-raw.py
  if (base === 'single-byte-raw.py') {
    const label = q.get('label') ?? ''
    const out = Buffer.alloc(255)
    for (let i = 0; i < 255; i++) out[i] = i
    res.send(200, 'OK', [['Content-Type', `text/plain;charset=${label}`]], out, isHead)
    return true
  }

  // hello.py
  if (base === 'hello.py') {
    res.send(200, 'OK', [['Content-Type', 'text/plain']], Buffer.from('Hello'), isHead)
    return true
  }

  return false
}

function sleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms))
}

// ---- reporting

function countAll() {
  let pass = 0, all = 0
  for (const r of results.values()) {
    pass += r.pass
    all += r.pass + r.fail + r.timeout + r.notrun + r.precond
  }
  return {pass, all}
}

function report(elapsedSec) {
  const bySuite = new Map()
  for (const s of suitesToWalk) bySuite.set(s, {pass: 0, all: 0, files: 0, refused: 0, skipped: 0})
  for (const f of files) {
    const row = bySuite.get(f.suite)
    if (!row) continue
    if (f.skip) row.skipped++
  }
  for (const [id] of refused) {
    const suite = SUITES.find(s => id.startsWith(s + '/'))
    if (suite && bySuite.has(suite)) bySuite.get(suite).refused++
  }
  for (const [id, r] of results) {
    const suite = SUITES.find(s => id.startsWith(s + '/'))
    const row = bySuite.get(suite)
    if (!row) continue
    row.files++
    row.pass += r.pass
    row.all += r.pass + r.fail + r.timeout + r.notrun + r.precond
  }

  const lines = [
    '| suite | helder pass | helder total | helder % | files run | refused | skipped | Kitesurf baseline |',
    '| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |',
  ]
  let totPass = 0, totAll = 0, totFiles = 0, totRefused = 0, totSkipped = 0
  for (const s of suitesToWalk) {
    const r = bySuite.get(s)
    totPass += r.pass
    totAll += r.all
    totFiles += r.files
    totRefused += r.refused
    totSkipped += r.skipped
    const pct = r.all > 0 ? ((100 * r.pass) / r.all).toFixed(1) + '%' : '—'
    lines.push(`| ${s} | ${r.pass.toLocaleString('en-US')} | ${r.all.toLocaleString('en-US')} | ${pct} | ${r.files} | ${r.refused} | ${r.skipped} | ${KITESURF_BASELINE[s] ?? '—'} |`)
  }
  const totPct = totAll > 0 ? ((100 * totPass) / totAll).toFixed(1) + '%' : '—'
  lines.push(`| **all** | **${totPass.toLocaleString('en-US')}** | **${totAll.toLocaleString('en-US')}** | **${totPct}** | **${totFiles}** | **${totRefused}** | **${totSkipped}** | |`)

  const table = lines.join('\n')
  const failing = []
  let totalNonPass = 0
  for (const [id, r] of results) {
    totalNonPass += r.fail + r.timeout + r.notrun + r.precond
    if (r.harness) failing.push(`${id}: harness ${r.harness}`)
    for (const t of r.failures) failing.push(`${id}: ${t.name}: ${t.status} ${t.message}`)
  }

  const nodeRssMb = (process.memoryUsage().rss / (1024 * 1024)).toFixed(1)
  const workerRssMb = (peakWorkerRssKb / 1024).toFixed(1)
  const totalWorkerRssMb = (peakTotalWorkerRssKb / 1024).toFixed(1)
  const peakNote = peakWorkerFile && peakWorkerRssKb > 256 * 1024 ? ` [${peakWorkerFile}]` : ''
  const perfLine = `Wall-clock: ${elapsedSec.toFixed(1)} s | Peak worker RSS: ${workerRssMb} MB${peakNote} (all workers combined: ${totalWorkerRssMb} MB, Node orchestrator: ${nodeRssMb} MB)`

  fs.mkdirSync(reportDir, {recursive: true})
  const sampleFailing = failing.slice(0, 500)
  fs.writeFileSync(
    path.join(reportDir, 'report.md'),
    `# WPT Web APIs Report\n\nWPT revision: \`${REVISION}\`\n\n${perfLine}\n\n${table}\n\n## Refused (${refused.size})\n\n${[...refused].map(([id, why]) => `- ${id}: ${why.slice(0, 300)}`).join('\n')}\n\n## Failing (${totalNonPass.toLocaleString('en-US')} non-pass subtests, ${failing.length} sampled entries${failing.length > sampleFailing.length ? `, showing first ${sampleFailing.length}` : ''})\n\n${sampleFailing.map(l => `- ${l}`).join('\n')}\n`
  )
  fs.writeFileSync(
    path.join(reportDir, 'summary.json'),
    JSON.stringify(Object.fromEntries(results), null, 0)
  )
  console.log('\n' + table + `\n\n${perfLine}\nReport written to bin/wpt-web-report/report.md (${totalNonPass.toLocaleString('en-US')} non-pass subtests, ${refused.size} refused files)`)
}

function firstLine(s) {
  return String(s ?? '').split('\n').map(l => l.trim()).find(Boolean)?.slice(0, 300) ?? ''
}
