import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
import {spawn, spawnSync} from 'node:child_process'
import {dejavu} from '../dejavu.mjs'

// Parallel WPT reftest runner for helder.io/conformance.
// Runs WPT reftests (<link rel=match|mismatch>, screen 800x600 and -print 5in x 3in)
// through CssReftestCheck --batch against each test's WPT reference page(s), using
// exact pixel equality or the test's own <meta name=fuzzy> tolerance.
//
// Usage:
//   node tests/css/reftest-conformance.mjs [suite...] [--jobs=N] [--batch=N] [--limit=MS] [--root=DIR] [--rebuild] [--shard=I/N]

export const REFTEST_SUITES = [
  'css/CSS2',
  'css/WOFF2',
  'css/compositing',
  'css/css-align',
  'css/css-anchor-position',
  'css/css-backgrounds',
  'css/css-borders',
  'css/css-box',
  'css/css-break',
  'css/css-cascade',
  'css/css-color',
  'css/css-conditional',
  'css/css-contain',
  'css/css-content',
  'css/css-counter-styles',
  'css/css-display',
  'css/css-flexbox',
  'css/css-fonts',
  'css/css-grid',
  'css/css-images',
  'css/css-inline',
  'css/css-lists',
  'css/css-masking',
  'css/css-multicol',
  'css/css-nesting',
  'css/css-overflow',
  'css/css-page',
  'css/css-position',
  'css/css-pseudo',
  'css/css-sizing',
  'css/css-tables',
  'css/css-text',
  'css/css-text-decor',
  'css/css-transforms',
  'css/css-ui',
  'css/css-values',
  'css/css-variables',
  'css/filter-effects',
  'css/selectors',
  'html/rendering',
  'html/semantics',
  'svg',
]

const SKIP_FLAGS = new Set(['interact', 'dom', 'animated', 'history', 'userstyle', 'http', 'asis', 'scroll'])
const SKIP_DIRS = new Set(['support', 'resources', 'reference', 'references', 'ref', 'crashtests', 'tools'])

const args = process.argv.slice(2)
let root = 'bin/wpt'
let JOBS = Math.min(4, Math.max(1, os.cpus().length))
let BATCH = 120
let LIMIT = 10000
let rebuild = false
let shard = null
const filters = []

for (const a of args) {
  if (a === '--rebuild') rebuild = true
  else if (a.startsWith('--root=')) root = a.slice(7)
  else if (a.startsWith('--jobs=')) JOBS = Math.max(1, Number(a.slice(7)) || 1)
  else if (a.startsWith('--batch=')) BATCH = Math.max(1, Number(a.slice(8)) || 120)
  else if (a.startsWith('--limit=')) LIMIT = Math.max(1000, Number(a.slice(8)) || 10000)
  else if (a.startsWith('--shard=')) shard = a.slice(8)
  else filters.push(a)
}

const wpt = path.resolve(root)
const reportDir = path.resolve('bin/wpt-reftest-report')
const work = path.resolve(`bin/wpt-reftest-work/work-${process.pid}`)

await dejavu()

let selected = filters.length
  ? filters.filter(f => fs.existsSync(path.join(wpt, f)) && fs.statSync(path.join(wpt, f)).isDirectory())
  : REFTEST_SUITES.filter(s => fs.existsSync(path.join(wpt, s)))

if (shard) {
  const [idx, total] = shard.split('/').map(Number)
  if (!total || idx < 0 || idx >= total) throw new Error(`bad --shard=${shard}`)
  selected = selected.filter((_, i) => i % total === idx)
}

const revision = spawnSync('git', ['-C', wpt, 'rev-parse', 'HEAD'], {encoding: 'utf8'}).stdout.trim()
const runner = buildRunner(rebuild)

const all = collect(selected)
const runnable = all.filter(t => !t.skip)
const skippedCount = all.length - runnable.length
console.log(`wpt-reftests: ${selected.length} suites, ${all.length} reftest files (${runnable.length} to run, ${skippedCount} skipped, jobs=${JOBS})`)

fs.mkdirSync(work, {recursive: true})
const results = new Map()
const t0 = Date.now()
try {
  await runAll(runner, runnable)
} finally {
  fs.rmSync(work, {recursive: true, force: true})
}
const elapsedSec = (Date.now() - t0) / 1000
report(elapsedSec)

// ---- build CssReftestCheck release binary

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
      } else if (e.name.endsWith('.hx')) {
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
  const base = path.resolve('bin/css/CssReftestCheck-conformance')
  const exe = osName === 'windows' ? `${base}.exe` : base
  if (!force && fs.existsSync(exe)) {
    const exeMtime = fs.statSync(exe).mtimeMs
    const hxMtime = Math.max(
      fs.statSync('tests/css/CssReftestCheck.hx').mtimeMs,
      fs.statSync('tests/css/WptPage.hx').mtimeMs,
      newestMtime('helder')
    )
    if (exeMtime >= hxMtime) return exe
  }
  fs.mkdirSync(path.dirname(base), {recursive: true})
  const hxArgs = [
    '-D', 'hxmc.markup-braces',
    '-cp', '.', '-cp', 'tests/css',
    '-main', 'CssReftestCheck',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', `helder.os=${osName}`,
    ...(osName === 'linux' ? ['-D', 'hxmc.libc=glibc'] : []),
    '--custom-target', `hxmc=${base}`,
  ]
  const tb = Date.now()
  console.log(`wpt-reftests: building ${path.relative(process.cwd(), exe)}...`)
  const b = spawnSync(process.execPath, ['node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs', ...hxArgs], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe']})
  if (b.status !== 0) {
    process.stderr.write((b.stdout || '') + (b.stderr || ''))
    process.exit(1)
  }
  console.log(`wpt-reftests: built in ${((Date.now() - tb) / 1000).toFixed(1)} s`)
  return exe
}

// ---- test discovery

function* walk(dir) {
  for (const e of fs.readdirSync(dir, {withFileTypes: true}).sort((a, b) => a.name < b.name ? -1 : 1)) {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) {
      if (!SKIP_DIRS.has(e.name)) yield* walk(p)
    } else yield p
  }
}

function attr(tag, name) {
  const m = new RegExp(`\\b${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i').exec(tag)
  return m ? (m[1] ?? m[2] ?? m[3]) : null
}

function resolveRef(from, href) {
  if (!href) return null
  const clean = href.split('?')[0].split('#')[0]
  if (!clean || /^https?:\/\//i.test(clean)) return null
  if (clean.startsWith('/')) return path.posix.normalize(clean.slice(1))
  return path.posix.normalize(path.posix.join(path.posix.dirname(from), clean))
}

function collect(suites) {
  const out = []
  const refScriptCache = new Map()
  const refHasScript = refRel => {
    if (refScriptCache.has(refRel)) return refScriptCache.get(refRel)
    const full = path.join(wpt, refRel)
    let has = false
    try {
      const s = fs.readFileSync(full, 'utf8')
      has = /<script\b/i.test(s) || /reftest-wait/.test(s)
    } catch (_) {}
    refScriptCache.set(refRel, has)
    return has
  }

  for (const suite of suites) {
    const dir = path.join(wpt, suite)
    if (!fs.existsSync(dir)) continue
    for (const file of walk(dir)) {
      const base = path.basename(file)
      if (!/\.(html?|xht|xhtml|svg)$/.test(base)) continue
      if (/(^|[-_])(not)?ref([-_.]|\d|$)|-ref\d*\.|\.(ref|notref)\./.test(base)) continue
      if (/-manual\.|-crash\./.test(base)) continue
      const text = fs.readFileSync(file, 'utf8')
      if (/testharness\.js/.test(text)) continue

      const rel = path.relative(wpt, file).split(path.sep).join('/')
      const links = [...text.matchAll(/<(?:[\w-]+:)?link\b[^>]*>/gi)].map(m => m[0])
      const rawRefs = []
      for (const l of links) {
        const r = (attr(l, 'rel') ?? '').toLowerCase()
        if (r === 'match' || r === 'mismatch') rawRefs.push([attr(l, 'href'), r])
      }
      if (rawRefs.length === 0) continue

      const fileDir = path.posix.dirname(rel)
      const metas = [...text.matchAll(/<(?:[\w-]+:)?meta\b[^>]*>/gi)].map(m => m[0])
      const meta = name => metas.filter(m => (attr(m, 'name') ?? '').toLowerCase() === name).map(m => attr(m, 'content') ?? '')
      const flags = meta('flags').flatMap(f => f.split(/\s+/)).filter(Boolean)
      const fuzzy = meta('fuzzy')

      let skip = null
      if (/\.sub\./.test(base)) skip = 'sub'
      else if (flags.some(f => SKIP_FLAGS.has(f))) skip = 'flag'
      else if (/<script\b/i.test(text) || /reftest-wait/.test(text)) skip = 'script'

      const refs = []
      if (!skip) {
        for (const [href, kind] of rawRefs) {
          const resolved = resolveRef(rel, href)
          if (!resolved) { skip = 'missing reference'; break }
          const fullRef = path.join(wpt, resolved)
          if (!fs.existsSync(fullRef) || fs.statSync(fullRef).isDirectory()) { skip = 'missing reference'; break }
          if (refHasScript(resolved)) { skip = 'script'; break }
          refs.push([path.posix.relative(fileDir, resolved), kind])
        }
      }

      const isPrint = /-print\.|\/print\//.test(rel)
      out.push({
        id: rel,
        suite,
        dir: fileDir,
        name: base,
        refs,
        fuzzy,
        needs: isPrint ? ['print'] : [],
        skip,
      })
    }
  }
  return out
}

// ---- parallel batch execution

function makeBatches(list, size) {
  if (!list.length) return []
  const count = Math.max(Math.min(JOBS, list.length), Math.ceil(list.length / size))
  const buckets = Array.from({length: count}, () => [])
  // Group consecutive tests in the same folder together so shared reference bitmaps stay warm in cache,
  // while spreading folders across workers.
  let b = 0
  for (let i = 0; i < list.length; i += 16) {
    const slice = list.slice(i, i + 16)
    buckets[b % count].push(...slice)
    b++
  }
  return buckets.filter(x => x.length > 0)
}

async function runAll(exe, list) {
  const batches = makeBatches(list, BATCH)
  let nextIdx = 0
  let completed = 0
  let passed = 0
  let lastLog = Date.now()
  const workerCount = Math.min(JOBS, Math.max(1, batches.length))
  const workers = Array.from({length: workerCount}, (_, w) => (async () => {
    while (true) {
      const bi = nextIdx++
      if (bi >= batches.length) break
      const batch = batches[bi]
      const res = await runBatch(exe, batch, `w${w}_b${bi}`)
      for (const [id, r] of res) {
        results.set(id, r)
        completed++
        if (r.pass) passed++
      }
      if (Date.now() - lastLog >= 3000 || completed >= list.length) {
        lastLog = Date.now()
        console.log(`${completed}/${list.length} reftests, ${passed} pass (${((Date.now() - t0) / 1000).toFixed(1)} s)`)
      }
    }
  })())
  await Promise.all(workers)
}

async function runBatch(exe, list, tag) {
  const out = new Map()
  let pending = list
  let attempt = 0
  while (pending.length) {
    const batchFile = path.join(work, `${tag}_${attempt++}.json`)
    fs.writeFileSync(batchFile, JSON.stringify({
      wptRoot: wpt,
      tests: pending.map(t => ({dir: t.dir, name: t.name, refs: t.refs, fuzzy: t.fuzzy, needs: t.needs})),
    }))
    const r = await execWorker(exe, batchFile, pending)
    fs.rmSync(batchFile, {force: true})
    for (const [idx, val] of r.done) out.set(pending[idx].id, val)
    if (r.done.size >= pending.length) break
    // Find first test that did not finish (crashed or hung) and resume after it.
    let badIdx = r.currentIdx
    if (badIdx < 0 || badIdx >= pending.length || r.done.has(badIdx)) {
      badIdx = pending.findIndex((_, i) => !r.done.has(i))
    }
    if (badIdx < 0) break
    out.set(pending[badIdx].id, {pass: false, why: r.hung ? 'hang' : `crash: ${r.stderr.split('\n')[0] || 'exit ' + r.code}`})
    pending = pending.slice(badIdx + 1)
  }
  return out
}

function execWorker(exe, batchFile, list) {
  return new Promise(resolve => {
    const child = spawn(exe, ['--batch', batchFile], {stdio: ['ignore', 'pipe', 'pipe']})
    const done = new Map()
    let currentIdx = -1
    let hung = false
    let stderr = ''
    let idleTimer = null
    const bump = () => {
      if (idleTimer) clearTimeout(idleTimer)
      idleTimer = setTimeout(() => {
        hung = true
        child.kill('SIGKILL')
      }, LIMIT)
    }
    bump()
    const rl = readline.createInterface({input: child.stdout, crlfDelay: Infinity})
    rl.on('line', line => {
      bump()
      if (line.startsWith('# ')) {
        currentIdx = Number(line.slice(2))
      } else if (line.startsWith('P ')) {
        done.set(Number(line.slice(2)), {pass: true, why: ''})
      } else if (line.startsWith('F ')) {
        const rest = line.slice(2)
        const tab = rest.indexOf('\t')
        const idx = Number(tab >= 0 ? rest.slice(0, tab) : rest)
        const why = tab >= 0 ? rest.slice(tab + 1) : 'failed'
        done.set(idx, {pass: false, why})
      }
    })
    child.stderr.on('data', d => {
      if (stderr.length < 4096) stderr += d.toString()
    })
    child.once('close', code => {
      if (idleTimer) clearTimeout(idleTimer)
      rl.close()
      resolve({done, currentIdx, hung, stderr: stderr.trim(), code})
    })
  })
}

// ---- reporting

function report(elapsedSec) {
  const bySuite = new Map()
  for (const s of selected) bySuite.set(s, {files: 0, filesPass: 0, skipped: 0})
  for (const t of all) {
    const row = bySuite.get(t.suite)
    if (!row) continue
    if (t.skip) { row.skipped++; continue }
    row.files++
    if (results.get(t.id)?.pass) row.filesPass++
  }

  const lines = [
    '| suite | files pass | files run | pass % | skipped |',
    '| --- | ---: | ---: | ---: | ---: |',
  ]
  let totPass = 0, totFiles = 0, totSkip = 0
  const suites = []
  for (const s of selected) {
    const r = bySuite.get(s)
    totPass += r.filesPass
    totFiles += r.files
    totSkip += r.skipped
    const pct = r.files > 0 ? ((100 * r.filesPass) / r.files).toFixed(1) + '%' : '—'
    lines.push(`| ${s} | ${r.filesPass.toLocaleString('en-US')} | ${r.files.toLocaleString('en-US')} | ${pct} | ${r.skipped.toLocaleString('en-US')} |`)
    if (r.files === 0 && r.skipped === 0) continue
    suites.push({name: s, files: r.files, filesPass: r.filesPass, skipped: r.skipped, reftest: true})
  }
  const totPct = totFiles > 0 ? ((100 * totPass) / totFiles).toFixed(1) + '%' : '—'
  lines.push(`| **all** | **${totPass.toLocaleString('en-US')}** | **${totFiles.toLocaleString('en-US')}** | **${totPct}** | **${totSkip.toLocaleString('en-US')}** |`)

  const table = lines.join('\n')
  const failing = []
  for (const [id, r] of results) if (!r.pass) failing.push(`${id}: ${r.why}`)

  fs.mkdirSync(reportDir, {recursive: true})
  fs.writeFileSync(
    path.join(reportDir, 'report.md'),
    `# WPT Reftests Report\n\nWPT revision: \`${revision}\`\n\nWall-clock: ${elapsedSec.toFixed(1)} s\n\nComparison: each test and its WPT \`rel=match\` / \`rel=mismatch\` reference pages are rendered at 800×600 on CPU canvas (print reftests at 5in×3in with 0.5in margins) with DejaVu 2.37, Ahem, and WPT test fonts, compared pixel-for-pixel within the test's own \`<meta name=fuzzy>\` tolerance (default exact match).\n\n${table}\n\n## Failing (${failing.length}, showing first 500)\n\n${failing.slice(0, 500).map(l => `- ${l}`).join('\n')}\n`
  )
  fs.writeFileSync(
    path.join(reportDir, 'summary.json'),
    JSON.stringify({revision, suites}, null, 1) + '\n'
  )
  console.log('\n' + table + `\n\nWall-clock: ${elapsedSec.toFixed(1)} s | Report written to bin/wpt-reftest-report/report.md`)
}
