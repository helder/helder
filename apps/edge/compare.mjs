#!/usr/bin/env node
// Runs apps/js/bench's scripts under bin/helder-js and node, tier against
// tier, and fails when any run's stdout differs from node's.
//
//   node apps/js/compare.mjs [--ladder] [--json] [--helder=<flag>] [name ...]
//
// --ladder       every tier: helder --max-tier=0|1|2 against node --jitless,
//                --max-opt=1 (Sparkplug), --max-opt=2 (Maglev) and full
// --helder=FLAG  a flag for every helder-js run (e.g. --helder=--mir-sync)
// --json         one JSON object on stdout
//
// Each cell is the least of a script's timed runs in ms (its first run for a
// once() script), and the process's wall time beside it.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build, ROOT} from './build.mjs'

const HERE = import.meta.dirname
const BENCH = path.join(HERE, 'bench')

const HELDER = {
  'helder-0': ['--max-tier=0'],
  'helder-1': ['--max-tier=1'],
  'helder-2': []
}
const NODE = {
  'node-jitless': ['--jitless'],
  'node-sparkplug': ['--max-opt=1'],
  'node-maglev': ['--max-opt=2'],
  'node': []
}
// (each helder tier beside its V8 counterpart)
const PAIRS = [
  ['helder-0', 'node-jitless'],
  ['helder-1', 'node-sparkplug'],
  ['helder-2', 'node-maglev'],
  ['helder-2', 'node']
]

function scripts(filters) {
  const all = fs.readdirSync(BENCH)
    .filter(f => f.endsWith('.mjs') && f !== 'bench.mjs')
    .map(f => path.join(BENCH, f))
  all.push(compileCost(), parse5())
  const named = all.map(file => ({file, name: path.basename(file, '.mjs')}))
  return filters.length == 0
    ? named
    : named.filter(s => filters.some(f => s.name.includes(f)))
}

// many structurally distinct loop functions, each called 4 times: what
// compiling costs, and whether the tiers wait for code to be hot
function compileCost() {
  const dir = path.join(ROOT, 'bin/js-bench')
  const file = path.join(dir, 'compile-cost.mjs')
  const ops = ['s+=a[i]*2', 's-=a[i]*0.25', 's+=(i&3)', 't=t*1.0001+a[i]',
    'u^=i', 's+=a[i]/(i+1)', 'u=(u+i)|0', 't-=a[i]*a[i]', 's=s*0.5+i',
    'u+=a.length-i', 't+=i%5', 's+=a[(i*7)&63]']
  const fns = []
  for (let n = 1; fns.length < 3000; n++) {
    const body = ops.filter((_, k) => n & (1 << k)).join(';')
    const extra = Math.floor(fns.length / 4095)
    fns.push(`(a)=>{let s=${extra},t=1,u=0;for(let i=0;i<a.length;i++){${body}}return s+t+u}`)
  }
  const src = `import {once} from ${JSON.stringify(path.join(BENCH, 'bench.mjs'))}
const fns = [
${fns.join(',\n')}
]
const a = []
for (let i = 0; i < 64; i++) a.push(i * 0.5)
once('compile-cost', () => {
  let r = 0
  for (const f of fns) for (let k = 0; k < 4; k++) r += f(a)
  return Math.round(r)
})
`
  fs.mkdirSync(dir, {recursive: true})
  if (!fs.existsSync(file) || fs.readFileSync(file, 'utf8') != src)
    fs.writeFileSync(file, src)
  return file
}

// a real program, not a kernel: parse5 (8.5k lines once bundled, its
// node_modules imports resolved) parsing and serializing a 280 KB page
function parse5() {
  const dir = path.join(ROOT, 'bin/js-bench')
  const lib = path.join(dir, 'parse5.lib.mjs')
  const file = path.join(dir, 'parse5.mjs')
  const entry = path.join(ROOT, 'node_modules/parse5/dist/index.js')
  fs.mkdirSync(dir, {recursive: true})
  if (!fs.existsSync(lib) || fs.statSync(lib).mtimeMs < fs.statSync(entry).mtimeMs) {
    const res = spawnSync('bun', ['build', entry, '--format=esm', `--outfile=${lib}`],
      {encoding: 'utf8'})
    if (res.status !== 0) throw new Error(`bun build parse5:\n${res.stderr}`)
  }
  const page = fs.readFileSync(path.join(ROOT, 'tests/pages/mdn-grid/index.html'), 'utf8')
  const src = `import {bench} from ${JSON.stringify(path.join(BENCH, 'bench.mjs'))}
import {parse, serialize} from './parse5.lib.mjs'
const page = ${JSON.stringify(page)}
function count(node) {
  let n = 1
  for (const child of node.childNodes ?? []) n += count(child)
  return n
}
bench('parse5', () => {
  const doc = parse(page)
  return count(doc) + ' ' + serialize(doc).length
})
`
  if (!fs.existsSync(file) || fs.readFileSync(file, 'utf8') != src)
    fs.writeFileSync(file, src)
  return file
}

// (the median, not the least: a tier that lands during the last sample alone
// shows in the least as if it ran the whole time)
function median(xs) {
  const s = [...xs].sort((a, b) => a - b)
  return s[s.length >> 1]
}

function run(cmd, args) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, {encoding: 'utf8', maxBuffer: 1 << 26})
  const wall = performance.now() - t0
  const times = []
  for (const line of (res.stderr ?? '').split('\n')) {
    if (!line.startsWith('__TIME__ ')) continue
    const {warmup, times: t} = JSON.parse(line.slice(9))
    times.push(median(t.slice(warmup)))
  }
  const err = (res.stderr ?? '').split('\n')
    .filter(l => l && !l.startsWith('__TIME__ ')).join('\n')
  return {
    ok: res.status === 0,
    stdout: res.stdout ?? '',
    err,
    ms: times.length == 0 ? null : times.reduce((a, b) => a + b, 0),
    wall
  }
}

function main() {
  const argv = process.argv.slice(2)
  const ladder = argv.includes('--ladder')
  const json = argv.includes('--json')
  const extra = argv.filter(a => a.startsWith('--helder=')).map(a => a.slice(9))
  const filters = argv.filter(a => !a.startsWith('--'))
  const exe = build({quiet: json})
  const helders = ladder ? Object.keys(HELDER) : ['helder-2']
  const nodes = ladder ? Object.keys(NODE) : ['node']
  const results = []
  let mismatches = 0
  for (const {file, name} of scripts(filters)) {
    const row = {name, runs: {}}
    const ref = run(process.execPath, [file])
    if (!ref.ok) throw new Error(`node failed on ${name}:\n${ref.err}`)
    for (const n of nodes)
      row.runs[n] = n == 'node' ? ref : run(process.execPath, [...NODE[n], file])
    for (const h of helders)
      row.runs[h] = run(exe, [...extra, ...HELDER[h], file])
    for (const [k, r] of Object.entries(row.runs)) {
      r.match = r.ok && r.stdout === ref.stdout
      if (r.match) continue
      mismatches++
      if (!json) {
        console.error(`MISMATCH ${name} ${k}${r.ok ? '' : ' (failed)'}`)
        console.error(`  node: ${ref.stdout.trim().slice(0, 300)}`)
        console.error(`  ${k}: ${r.stdout.trim().slice(0, 300)}`)
        if (r.err) console.error('  ' + r.err.slice(0, 600).replace(/\n/g, '\n  '))
      }
    }
    results.push(row)
    if (!json) print(row, helders, nodes)
  }
  const pairs = PAIRS.filter(([h, n]) => helders.includes(h) && nodes.includes(n))
  const geo = Object.fromEntries(pairs.map(([h, n]) => {
    const ratios = results
      .map(r => r.runs[h].ms / r.runs[n].ms)
      .filter(x => Number.isFinite(x) && x > 0)
    const g = Math.exp(ratios.reduce((a, x) => a + Math.log(x), 0) / ratios.length)
    return [`${h}/${n}`, round(g, 3)]
  }))
  if (json) {
    console.log(JSON.stringify({
      results: results.map(r => ({
        name: r.name,
        runs: Object.fromEntries(Object.entries(r.runs).map(([k, v]) =>
          [k, {ms: round(v.ms, 3), wall: round(v.wall, 1), match: v.match}]))
      })),
      geomean: geo,
      mismatches
    }))
  } else {
    console.log('\ngeomean (helder/node, lower is better): ' +
      Object.entries(geo).map(([k, v]) => `${k} ${v}x`).join(', '))
    if (mismatches) console.log(`${mismatches} output mismatch(es) against node`)
  }
  process.exit(mismatches ? 1 : 0)
}

let header = false
function print(row, helders, nodes) {
  const cols = [...helders, ...nodes]
  if (!header) {
    header = true
    console.log('ms (least timed run; wall in parens)')
    console.log(['bench'.padEnd(16), ...cols.map(c => c.padStart(22))].join(''))
  }
  console.log([row.name.padEnd(16), ...cols.map(c => {
    const r = row.runs[c]
    const cell = `${fmt(r.ms)} (${fmt(r.wall)})${r.match ? '' : '!'}`
    return cell.padStart(22)
  })].join(''))
}

function fmt(x) {
  return x == null ? '-' : x < 10 ? x.toFixed(2) : x.toFixed(1)
}

function round(x, d) {
  return x == null ? null : Math.round(x * 10 ** d) / 10 ** d
}

main()
