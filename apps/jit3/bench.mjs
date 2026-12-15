#!/usr/bin/env node
// Benchmarks bin/helder-jit3 against Node v24 on apps/jit2/bench/programs/*.js
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build, NODE, nodeVersion} from './build.mjs'
import {ROOT} from '../edge/build.mjs'

const args = process.argv.slice(2)
const reps = +(args.find(a => a.startsWith('--reps='))?.slice(7) ?? 3)
const noJit = args.includes('--no-jit')
const filter = args.filter(a => !a.startsWith('--'))

const exe = build()
const progDir = path.join(ROOT, 'apps/jit2/bench/programs')
let progs = fs.readdirSync(progDir).filter(f => f.endsWith('.js')).sort()
if (filter.length) progs = progs.filter(p => filter.some(f => p.includes(f)))

function measure(cmd, argv) {
  const times = []
  let maxRss = 0, out = '', err = '', status = 0
  for (let i = 0; i < reps; i++) {
    const t0 = performance.now()
    const r = spawnSync('/usr/bin/time', ['-l', cmd, ...argv], {encoding: 'utf8', maxBuffer: 1 << 24, timeout: 15000})
    const dt = performance.now() - t0
    times.push(dt)
    status = r.error && r.error.code === 'ETIMEDOUT' ? -1 : r.status
    out = r.stdout || ''
    err = r.stderr || (r.error ? String(r.error) : '')
    const m = /(\d+)\s+maximum resident set size/.exec(r.stderr)
    if (m) maxRss = Math.max(maxRss, +m[1] / (1024 * 1024))
  }
  times.sort((a, b) => a - b)
  const med = times[times.length >> 1]
  // extract stats JSON line if present
  let st = null
  for (const line of err.split('\n')) {
    if (line.startsWith('{') && line.endsWith('}')) {
      try { st = JSON.parse(line) } catch {}
    }
  }
  return {med, rss: maxRss, out, err, status, st}
}

const binSizeKB = (fs.statSync(exe).size / 1024).toFixed(1)
console.log(`helder-jit3 (${binSizeKB} KB, ${noJit ? 'interp' : 'jit'}) vs node ${nodeVersion()} (median of ${reps} runs)\n`)
console.log(
  'program'.padEnd(18) +
  'jit3 ms'.padStart(9) +
  'node ms'.padStart(9) +
  'ratio'.padStart(8) +
  'j3 MB'.padStart(8) +
  'nd MB'.padStart(8) +
  '  status'
)
console.log('-'.repeat(72))

const ratios = [], rssRatios = []
let okCount = 0
for (const f of progs) {
  const fp = path.join(progDir, f)
  const name = f.replace(/\.js$/, '')
  const nd = measure(NODE, [fp])
  const j3 = measure(exe, [...(noJit ? ['--no-jit'] : []), '--stats', fp])
  const same = j3.status === 0 && j3.out === nd.out
  const ratio = j3.med / nd.med
  if (same) {
    okCount++
    ratios.push(ratio)
    if (nd.rss > 0) rssRatios.push(j3.rss / nd.rss)
  }
  let note = same ? 'OK' : `FAIL(rc=${j3.status})`
  if (j3.st) note += ` [c=${j3.st.compiled} ${j3.st.codeBytes}B p=${j3.st.parseMs}ms]`
  console.log(
    name.padEnd(18) +
    j3.med.toFixed(1).padStart(9) +
    nd.med.toFixed(1).padStart(9) +
    (ratio.toFixed(2) + 'x').padStart(8) +
    j3.rss.toFixed(1).padStart(8) +
    nd.rss.toFixed(1).padStart(8) +
    '  ' + note
  )
  if (!same) {
    console.log('  GOT :', JSON.stringify(j3.out.slice(0, 140)))
    console.log('  WANT:', JSON.stringify(nd.out.slice(0, 140)))
    const errLines = j3.err.split('\n').filter(l => l.includes('Uncaught') || l.includes('Error') || l.includes('jit3:')).slice(0, 3)
    if (errLines.length) console.log('  ERR :', errLines.join(' | '))
  }
}

const geo = xs => xs.length ? Math.exp(xs.reduce((a, x) => a + Math.log(x), 0) / xs.length) : 0
console.log('-'.repeat(72))
console.log(`passed: ${okCount}/${progs.length} | geomean time: ${geo(ratios).toFixed(2)}x node | geomean RSS: ${geo(rssRatios).toFixed(2)}x node`)
