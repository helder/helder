#!/usr/bin/env node
// The micro suite (bench/micro/*.js): instructions per iteration under
// valgrind (callgrind's Ir) on jit2 and on node, their ratio and its
// geometric mean; what jit2 spends that does not grow with n (start-up and
// compilation, "fixed Mi": millions of instructions; the last row sums it) and
// its versions, code bytes and compile time from --stats.
// Deterministic for jit2. Node's count moves a few instructions with its
// tiering under valgrind: read its column as a reference, not a measurement.
//
//   node apps/jit2/bench/suite.mjs [--exe=path] [--only=a,b] [--n=1000000]
//     [--node=/opt/node24/bin/node] [--node-n=10000000] [--refresh] [--no-node]
//     [--json=out.json] [--base=earlier.json] [--jobs=3] [-- jit2 flags]
//
// A program reads its iteration count from the text __N__ and prints its
// result first. Per iteration: (Ir(3n) - Ir(n)) / 2n, so that start-up and
// compilation cancel. Node needs a large n (--node-n, then 4 times it) for its
// tiers to settle: at small n its total goes down as n goes up. Its baseline
// is kept in bench/node-baseline.json by program text, node version and n
// (--refresh measures again). Results are checked against node's.
// --json saves this run; --base prints the change from a saved one.
import {spawn, spawnSync} from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build} from '../build.mjs'

const HERE = import.meta.dirname
const argv = process.argv.slice(2), dd = argv.indexOf('--')
const args = dd < 0 ? argv : argv.slice(0, dd), flags = dd < 0 ? [] : argv.slice(dd + 1)
const opt = (k, d) => args.find(a => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d
const n = +opt('n', 1000000), nodeN = +opt('node-n', 10000000), jobs = +opt('jobs', 3)
const nodeExe = opt('node', process.env.JIT2_NODE ?? (fs.existsSync('/opt/node24/bin/node') ? '/opt/node24/bin/node' : 'node'))
const noNode = args.includes('--no-node'), refresh = args.includes('--refresh')
const only = opt('only')?.split(',')
const exe = opt('exe') ? path.resolve(opt('exe')) : build({quiet: true})
const basePath = path.join(HERE, 'node-baseline.json')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit2-suite-'))

const run = (cmd, a) => new Promise(done => {
  const p = spawn(cmd, a, {stdio: ['ignore', 'pipe', 'pipe']})
  let out = '', err = ''
  p.stdout.on('data', d => out += d)
  p.stderr.on('data', d => err += d)
  p.on('close', status => done({status, out, err}))
  p.on('error', e => done({status: -1, out, err: String(e)}))
})

// a program's Ir at k iterations, and what it printed first
async function ir(cmd, pre, src, k, tag) {
  const file = path.join(dir, `${tag}-${k}.js`)
  fs.writeFileSync(file, src.replaceAll('__N__', String(k)))
  const r = await run('valgrind', ['--tool=callgrind', '--smc-check=all', '--callgrind-out-file=/dev/null', cmd, ...pre, file])
  const m = /Collected : (\d+)/.exec(r.err)
  if (!m || r.status !== 0) throw new Error(`${tag} at ${k}: ${(r.err || r.out).slice(-300)}`)
  return {ir: +m[1], result: r.out.trim().split(/\s+/)[0]}
}

const version = (cmd, a) => {
  const r = spawnSync(cmd, a, {encoding: 'utf8'})
  return r.status === 0 ? r.stdout.trim().split('\n')[0] : null
}
const nodeVersion = noNode ? null : version(nodeExe, ['--version'])
if (!noNode && !nodeVersion) throw new Error(`no node at ${nodeExe} (--node=path, or --no-node)`)
const valgrind = version('valgrind', ['--version'])
if (!valgrind) throw new Error('valgrind is not installed')

const baseline = fs.existsSync(basePath) ? JSON.parse(fs.readFileSync(basePath, 'utf8')) : {}
let baselineChanged = false

async function bench(name) {
  const src = fs.readFileSync(path.join(HERE, 'micro', name + '.js'), 'utf8')
  const row = {name}
  try {
    const a = await ir(exe, flags, src, n, name + '-j'), b = await ir(exe, flags, src, 3 * n, name + '-j')
    row.jit2 = (b.ir - a.ir) / (2 * n)
    // (what does not grow with n: start-up, compilation and warm-up, in millions)
    row.fixedMi = (a.ir - row.jit2 * n) / 1e6
    row.result = a.result
    // (versions, code and compile time: a plain run)
    const file = path.join(dir, `${name}-j-${n}.js`)
    const st = await run(exe, [...flags, '--stats', file])
    try {
      const s = JSON.parse(st.err.trim().split('\n').pop())
      row.versions = s.versions
      row.codeBytes = s.codeBytes
      row.compileMs = s.compileMs
    } catch (_) {}
  } catch (e) {
    row.error = e.message
  }
  if (!noNode) {
    const key = crypto.createHash('sha1').update(src).digest('hex').slice(0, 12) + ` ${nodeVersion} ${nodeN} ${n}`
    let nb = baseline[name]
    if (refresh || !nb || nb.key !== key) {
      try {
        const a = await ir(nodeExe, ['--single-threaded'], src, nodeN, name + '-n'), b = await ir(nodeExe, ['--single-threaded'], src, 4 * nodeN, name + '-n')
        // (what node prints at jit2's n, for the check: a plain run)
        const file = path.join(dir, `${name}-n-check.js`)
        fs.writeFileSync(file, src.replaceAll('__N__', String(n)))
        const want = (await run(nodeExe, [file])).out.trim().split(/\s+/)[0]
        nb = baseline[name] = {key, ir: (b.ir - a.ir) / (3 * nodeN), result: want}
        baselineChanged = true
      } catch (e) {
        row.nodeError = e.message
        nb = null
      }
    }
    if (nb) {
      row.node = nb.ir
      if (row.result !== undefined && row.result !== nb.result) row.wrong = `got ${row.result}, node ${nb.result}`
    }
  }
  return row
}

const names = fs.readdirSync(path.join(HERE, 'micro')).filter(f => f.endsWith('.js')).map(f => f.slice(0, -3)).filter(f => !only || only.includes(f)).sort()
const rows = new Array(names.length)
let next = 0
await Promise.all(Array.from({length: Math.max(1, jobs)}, async () => {
  while (next < names.length) {
    const i = next++
    rows[i] = await bench(names[i])
  }
}))
if (baselineChanged) fs.writeFileSync(basePath, JSON.stringify(baseline, null, 1) + '\n')
fs.rmSync(dir, {recursive: true})

const base = opt('base') ? Object.fromEntries(JSON.parse(fs.readFileSync(opt('base'), 'utf8')).rows.map(r => [r.name, r])) : null
const geo = xs => xs.length ? Math.exp(xs.reduce((a, x) => a + Math.log(x), 0) / xs.length) : NaN
const f1 = x => x === undefined || Number.isNaN(x) ? '-' : x.toFixed(1)
console.log(`jit2 ${exe}${flags.length ? ' ' + flags.join(' ') : ''}; node ${nodeVersion ?? '(none)'} at ${nodeExe}; ${valgrind}; n=${n}`)
const head = ['bench', 'jit2 i/it', 'node i/it', 'ratio', ...(base ? ['before', 'change'] : []), 'fixed Mi', 'versions', 'code B', 'compile ms']
const table = [head]
for (const r of rows) {
  const b = base?.[r.name]
  table.push([r.name, f1(r.jit2), f1(r.node), r.jit2 && r.node ? (r.jit2 / r.node).toFixed(2) : '-',
    ...(base ? [f1(b?.jit2), b?.jit2 && r.jit2 ? ((r.jit2 / b.jit2 - 1) * 100).toFixed(1) + '%' : '-'] : []),
    f1(r.fixedMi), String(r.versions ?? '-'), String(r.codeBytes ?? '-'), f1(r.compileMs)])
}
const ok = rows.filter(r => r.jit2 && r.node)
const both = base ? rows.filter(r => r.jit2 && base[r.name]?.jit2) : []
table.push(['geomean', f1(geo(rows.filter(r => r.jit2).map(r => r.jit2))), f1(geo(ok.map(r => r.node))), ok.length ? geo(ok.map(r => r.jit2 / r.node)).toFixed(2) : '-',
  ...(base ? ['', both.length ? ((geo(both.map(r => r.jit2 / base[r.name].jit2)) - 1) * 100).toFixed(1) + '%' : '-'] : []),
  f1(rows.reduce((a, r) => a + (r.fixedMi ?? 0), 0)), String(rows.reduce((a, r) => a + (r.versions ?? 0), 0)), String(rows.reduce((a, r) => a + (r.codeBytes ?? 0), 0)), f1(rows.reduce((a, r) => a + (r.compileMs ?? 0), 0))])
const w = head.map((_, c) => Math.max(...table.map(t => t[c].length)))
for (const t of table) console.log(t.map((x, c) => c ? x.padStart(w[c]) : x.padEnd(w[c])).join('  '))
if (ok.length) {
  const worst = ok.reduce((a, r) => r.jit2 / r.node > a.jit2 / a.node ? r : a)
  console.log(`worst ratio: ${worst.name} ${(worst.jit2 / worst.node).toFixed(2)}`)
}
let bad = 0
for (const r of rows) {
  if (r.error) { bad++; console.log(`FAILED ${r.name}: ${r.error}`) }
  if (r.nodeError) console.log(`node failed ${r.name}: ${r.nodeError}`)
  if (r.wrong) { bad++; console.log(`WRONG ${r.name}: ${r.wrong}`) }
}
if (opt('json')) fs.writeFileSync(opt('json'), JSON.stringify({exe, flags, node: nodeVersion, n, rows}, null, 1) + '\n')
process.exit(bad ? 1 : 0)
