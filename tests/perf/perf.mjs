// The perf lane (bun run test perf): each page of tests/pages in helder's
// window (PerfWindow) and in Chromium (chrome.mjs), PERF_RUNS times each
// (3), one after another, the median of each number; then the table,
// helder | Chromium, and helder's numbers against tests/perf/budgets.json
// (a page's blank frames budgeted 0 in every phase: none ever). Results in
// bin/perf/<mode>/results.json and results.md.
//
//   node tests/perf/perf.mjs <PerfWindow> [page ...]
//   PERF_RUNS=1 PERF_CHROME=0 PERF_LOW=1 PERF_BLESS=1 PERF_RESULTS=<results.json>
//
// PERF_LOW=1: both under `taskpolicy -c background`, macOS's efficiency
// cores at their lower clocks, as a weaker device. PERF_BLESS=1 writes
// today's helder numbers as the budgets, with room for noise.
import fs from 'node:fs'
import path from 'node:path'
import { execFileSync, spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { PAGES, folder } from '../pages/save.mjs'
import { chrome } from './chrome.mjs'

const here = path.dirname(fileURLToPath(import.meta.url))
const [bin, ...asked] = process.argv.slice(2)
const env = process.env
const low = env.PERF_LOW === '1'

// (the whole run on the efficiency cores: what it starts inherits the clamp)
if (low && env.PERF_CLAMPED !== '1') {
  const r = spawnSync('taskpolicy', ['-c', 'background', process.execPath, ...process.argv.slice(1)], { stdio: 'inherit', env: { ...env, PERF_CLAMPED: '1' } })
  process.exit(r.status ?? 1)
}

const runs = Number(env.PERF_RUNS ?? 3)
const names = asked.length ? asked : (env.PERF_PAGES ? env.PERF_PAGES.split(',') : PAGES.map(p => p.name))
const script = JSON.parse(fs.readFileSync(path.join(here, 'script.json'), 'utf8'))
const mode = low ? 'low' : 'normal'
const out = `bin/perf/${mode}`
fs.mkdirSync(out, { recursive: true })

if (!env.PERF_RESULTS && PAGES.some(p => names.includes(p.name) && !fs.existsSync(path.join(folder(p), 'index.html'))))
  execFileSync(process.execPath, [path.join(here, '../pages/save.mjs')], { stdio: 'inherit' })

// (the pages scrolled as soon as they show, as well: long ones, laid out in part for a while)
const EARLY = ['html-spec', 'united-states']

function helder(dir, more = {}) {
  const r = spawnSync(bin, [dir], { encoding: 'utf8', maxBuffer: 1 << 26, env: { ...env, ...more, HELDER_BACKGROUND: '1', HELDER_TEXT_ENGINE: env.HELDER_TEXT_ENGINE ?? 'helder' } })
  const line = r.stdout.split('\n').find(l => l.startsWith('PERF '))
  if (!line) throw new Error(`${dir}: ${r.stdout.slice(-2000)}${r.stderr.slice(-2000)}`)
  return JSON.parse(line.slice(5))
}

// (the median of each number across runs, field by field)
function median(xs) {
  const x = xs[0]
  if (typeof x === 'number') return [...xs].sort((a, b) => a - b)[xs.length >> 1]
  if (x == null || typeof x !== 'object' || Array.isArray(x)) return x
  return Object.fromEntries(Object.keys(x).map(k => [k, median(xs.map(v => v?.[k]).filter(v => v !== undefined))]))
}

// (PERF_RESULTS=<results.json>: a run's results tabulated and checked again, nothing run)
const stored = env.PERF_RESULTS ? JSON.parse(fs.readFileSync(env.PERF_RESULTS, 'utf8')) : null
const results = stored ? stored.results : {}
if (!stored) for (const name of names) {
  const p = PAGES.find(q => q.name === name)
  if (!p) throw new Error(`no page ${name}`)
  const dir = path.resolve(folder(p)), h = [], c = []
  // (the long pages scrolled at once too, while laid out in part: PERF_EARLY, its phases with the others)
  const early = EARLY.includes(name) && env.PERF_EARLY !== '0'
  for (let i = 0; i < runs; i++) {
    const r = helder(dir)
    if (early) Object.assign(r.phases, helder(dir, { PERF_EARLY: '1' }).phases)
    h.push(r)
    process.stdout.write(`${name}: helder run ${i + 1}/${runs}\n`)
  }
  if (env.PERF_CHROME !== '0')
    for (let i = 0; i < runs; i++) {
      const r = await chrome(dir, script, h[0].scale)
      if (early) Object.assign(r.phases, (await chrome(dir, script, h[0].scale, true)).phases)
      c.push(r)
      process.stdout.write(`${name}: chromium run ${i + 1}/${runs}\n`)
    }
  results[name] = { helder: median(h), chrome: c.length ? median(c) : null }
}
if (!stored) fs.writeFileSync(`${out}/results.json`, JSON.stringify({ mode, runs, date: new Date().toISOString(), results }, null, 2) + '\n')

// ---- the table
const f = v => v == null ? '' : typeof v !== 'number' ? String(v) : Math.abs(v) >= 100 ? Math.round(v).toLocaleString('en') : String(Math.round(v * 10) / 10)
const ROWS = [
  ['load to the first frame, ms', r => r.load],
  ['laid out whole, ms', r => r.loadWhole],
  ['live heap after load, MB (Chromium: JS heap)', r => r.afterLoad?.liveMB],
  ['RSS after load, MB (Chromium: renderer + GPU process)', r => r.afterLoad?.rssMB],
  ['Chromium\'s renderer alone / all its processes, MB', r => r.afterLoad?.rendererMB != null ? `${r.afterLoad.rendererMB} / ${r.afterLoad.totalMB}` : null],
  ['RSS at peak, MB', r => r.rssPeakMB],
  ['live heap after interacting, MB', r => r.afterInteraction?.liveMB]
]
const PHASE_ROWS = [
  ['frame p50 / p95 / max, ms', p => `${f(p.p50)} / ${f(p.p95)} / ${f(p.max)}`],
  ['frames over 25 ms (helder: drawn back to back, some wait on the drawable)', p => p.dropped],
  ['helder: time between frames p95 / max, ms (its idle steps between them too); frames laid out in part', p => p.gap95 != null ? `${f(p.gap95)} / ${f(p.gapMax)}; ${p.partial}` : null],
  ['main thread a frame, ms (mean)', p => p.cpu],
  ['style + layout (+ paint) a frame, ms', p => `${f(p.style)} + ${f(p.layout)}${p.paint != null ? ` + ${f(p.paint)}` : ''}`],
  ['collections (major), longest pause ms', p => `${p.collections ?? ''} (${p.major ?? ''}), ${f(p.longestPause)}`],
  ['allocated, MB', p => p.allocatedMB],
  ['blank frames, offsets back', p => `${p.blank ?? '–'}${p.unlaid ? ` (+${p.unlaid} unlaid)` : ''}, ${p.back}`]
]
const md = [`# helder against Chromium (${mode}${low ? ': taskpolicy -c background' : ''})\n`, `${runs} runs each, medians; ${new Date().toISOString().slice(0, 10)}; window ${script.width}x${script.height}, scale ${Object.values(results)[0]?.helder.scale}.\n`]
for (const [name, { helder: h, chrome: c }] of Object.entries(results)) {
  md.push(`\n## ${name} (${f(h.height)} px tall)\n\n| | helder | Chromium |\n| --- | ---: | ---: |`)
  for (const [label, get] of ROWS) md.push(`| ${label} | ${f(get(h))} | ${c ? f(get(c)) : ''} |`)
  for (const ph of Object.keys(h.phases)) for (const [label, get] of PHASE_ROWS)
    md.push(`| ${ph}: ${label} | ${f(get(h.phases[ph]))} | ${c?.phases[ph] ? f(get(c.phases[ph])) : ''} |`)
}

// ---- the budgets: helder's numbers no worse than these; blank frames none
const budgetFile = path.join(here, 'budgets.json')
const budgets = fs.existsSync(budgetFile) ? JSON.parse(fs.readFileSync(budgetFile, 'utf8')) : {}
// (each key's room: times its value, at least plus its floor)
const KEYS = { load: [1.5, 50], loadWhole: [1.5, 50], 'afterLoad.liveMB': [1.15, 5], 'afterLoad.rssMB': [1.25, 20], rssPeakMB: [1.25, 20] }
const PHASE_KEYS = { cpu: [1.5, 2], cpu95: [2, 4], longestPause: [1.5, 10], allocatedMB: [1.5, 10] }
const get = (o, k) => k.split('.').reduce((v, p) => v?.[p], o)
const failures = []
for (const [name, { helder: h }] of Object.entries(results)) {
  for (const ph of Object.keys(h.phases)) if (h.phases[ph].blank + h.phases[ph].unlaid > 0) failures.push(`${name} ${ph}: ${h.phases[ph].blank + h.phases[ph].unlaid} blank frames (none allowed)`)
  if (env.PERF_BLESS === '1') {
    const b = budgets[name] = {}
    const room = (v, [k, floor]) => Math.ceil(Math.max(v * k, v + floor) * 10) / 10
    for (const [k, r] of Object.entries(KEYS)) b[k] = room(get(h, k), r)
    for (const ph of Object.keys(h.phases)) for (const [k, r] of Object.entries(PHASE_KEYS)) b[`phases.${ph}.${k}`] = room(h.phases[ph][k], r)
    continue
  }
  for (const [k, max] of Object.entries(budgets[mode === 'low' ? `${name}:low` : name] ?? {})) {
    const v = get(h, k)
    if (v != null && v > max) failures.push(`${name} ${k}: ${v} over ${max}`)
  }
}
if (env.PERF_BLESS === '1') {
  const keep = fs.existsSync(budgetFile) ? JSON.parse(fs.readFileSync(budgetFile, 'utf8')) : {}
  for (const [k, v] of Object.entries(budgets)) keep[mode === 'low' ? `${k}:low` : k] = v
  fs.writeFileSync(budgetFile, JSON.stringify(keep, null, 2) + '\n')
}
md.push(failures.length ? `\n## Over budget\n\n${failures.map(x => `- ${x}`).join('\n')}\n` : '\nWithin budget.\n')
fs.writeFileSync(`${out}/results.md`, md.join('\n') + '\n')
console.log(md.join('\n'))
if (failures.length) process.exit(1)
