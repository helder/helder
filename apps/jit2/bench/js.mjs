#!/usr/bin/env node
// apps/js/bench's workloads (written for helder's engine, not for jit2) as
// scripts: bench.mjs's harness inlined, its import and exports dropped, its
// report written with what jit2 has (join, not JSON or spread). Each run as a
// process, per configuration: the result (checked against node's), the first
// run's ms (compilation included: the cold cost), the steady ms (median of the
// samples), the process's wall time and peak resident memory, and from
// --stats the compile time, code bytes and versions. Compile time and code are
// acceptance criteria with speed: the last rows give their geometric means.
//
//   node apps/jit2/bench/js.mjs [--exe=path] [--only=a,b] [--json=out.json]
//     [config ...]       a config: jit2 flags joined by '+', e.g. eager or
//                        no-inline+eager; 'default' for none (the default set)
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build, NODE} from '../build.mjs'

const HERE = import.meta.dirname, SRC = path.join(HERE, '../../edge/bench')
const args = process.argv.slice(2)
const opt = (k, d) => args.find(a => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d
const only = opt('only')?.split(',')
const exe = opt('exe') ? path.resolve(opt('exe')) : build({quiet: true})
let configs = args.filter(a => !a.startsWith('--'))
if (!configs.length) configs = ['default', 'eager']
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit2-js-'))

const harness = fs.readFileSync(path.join(SRC, 'bench.mjs'), 'utf8')
  .replace(/^export /gm, '')
  .replace(/report\(name, check, \[\.\.\.first, \.\.\.times\], 2\)/, 'report(name, check, first, times, 2)')
  .replace(/function report\(name, result, times, warmup\) \{[^]*?\n\}/,
    `function report(name, result, first, times, warmup) {
  console.log(name + ' ' + result)
  console.error('__TIME__ ' + warmup + ' ' + first.join(',') + (times && times.length ? ',' + times.join(',') : ''))
}`)
  .replace(/report\(name, r, \[performance.now\(\) - t0\], 0\)/, 'report(name, r, [performance.now() - t0], null, 0)')

const MEASURE = `
import os, sys, time, json, subprocess
t = time.perf_counter()
p = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
out, err = p.communicate(timeout=900)
_, _, ru = os.wait4(p.pid, 0) if False else (0, 0, None)
import resource
ms = (time.perf_counter() - t) * 1000
print(json.dumps({"ms": ms, "rssKb": resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss, "status": p.returncode,
  "out": out.decode("utf8", "replace"), "err": err.decode("utf8", "replace")}))
`
function run(cmd) {
  const r = spawnSync('python3', ['-c', MEASURE, ...cmd], {encoding: 'utf8', maxBuffer: 1 << 26})
  const m = JSON.parse(r.stdout)
  const row = {wallMs: m.ms, rssMb: m.rssKb / 1024, out: m.out.trim(), status: m.status}
  for (const l of m.err.split('\n')) {
    if (l.startsWith('__TIME__ ')) {
      const [w, ts] = l.slice(9).split(' '), t = ts.split(',').map(Number), steady = t.slice(+w).sort((a, b) => a - b)
      row.firstMs = t[0]
      row.steadyMs = steady.length ? steady[steady.length >> 1] : NaN
    } else if (l.startsWith('{')) {
      try { Object.assign(row, {stats: JSON.parse(l)}) } catch (_) {}
    } else if (l.trim() && !row.error) row.error = l.trim().slice(0, 120)
  }
  return row
}

const names = fs.readdirSync(SRC).filter(f => f.endsWith('.mjs') && f !== 'bench.mjs').map(f => f.slice(0, -4)).filter(n => !only || only.includes(n)).sort()
const results = {}
for (const name of names) {
  const file = path.join(dir, name + '.js')
  fs.writeFileSync(file, harness + '\n' + fs.readFileSync(path.join(SRC, name + '.mjs'), 'utf8').replace(/^import .*$/gm, ''))
  const res = results[name] = {node: run([NODE, file])}
  for (const c of configs) {
    const fl = c === 'default' ? [] : c.split('+').map(f => '--' + f)
    const r = res[c] = run([exe, ...fl, '--stats', file])
    if (!r.error && r.out !== res.node.out) r.error = `got ${r.out.slice(0, 40)}, node ${res.node.out.slice(0, 40)}`
  }
  process.stderr.write('.')
}
process.stderr.write('\n')
if (!process.env.KEEP) fs.rmSync(dir, {recursive: true}); else console.error(dir)

const f = (x, d = 1) => x == null || Number.isNaN(x) ? '-' : x.toFixed(d)
const geo = xs => xs.length ? Math.exp(xs.reduce((a, x) => a + Math.log(Math.max(x, 1e-3)), 0) / xs.length) : NaN
const head = ['workload', 'config', 'first ms', 'steady ms', 'x node', 'wall ms', 'RSS MB', 'code KB', 'compile ms', 'versions', '']
const table = [head]
for (const name of names) {
  const nd = results[name].node
  table.push([name, 'node', f(nd.firstMs), f(nd.steadyMs, 3), '', f(nd.wallMs, 0), f(nd.rssMb), '', '', '', nd.error ?? ''])
  for (const c of configs) {
    const r = results[name][c], s = r.stats ?? {}
    table.push(['', c, f(r.firstMs), f(r.steadyMs, 3), f(r.steadyMs / nd.steadyMs, 2), f(r.wallMs, 0), f(r.rssMb), f(s.codeBytes / 1024, 0),
      f(s.compileMs, 0), String(s.versions ?? '-'), r.error ?? ''])
  }
}
// (geometric means over the workloads every configuration ran correctly)
const ok = names.filter(n => configs.every(c => !results[n][c].error))
for (const c of configs) {
  const rs = ok.map(n => results[n][c])
  table.push([`geomean ${ok.length}/${names.length}`, c, f(geo(rs.map(r => r.firstMs))), f(geo(rs.map(r => r.steadyMs)), 3),
    f(geo(ok.map(n => results[n][c].steadyMs / results[n].node.steadyMs)), 2), f(geo(rs.map(r => r.wallMs)), 0), f(geo(rs.map(r => r.rssMb))),
    f(geo(rs.map(r => (r.stats?.codeBytes ?? 0) / 1024)), 0), f(geo(rs.map(r => r.stats?.compileMs ?? 0)), 1), f(geo(rs.map(r => r.stats?.versions ?? 1)), 0), ''])
}
const w = head.map((_, i) => Math.max(...table.map(r => r[i].length)))
for (const r of table) console.log(r.map((c, i) => i < 2 ? c.padEnd(w[i]) : c.padStart(w[i])).join('  ').trimEnd())
if (opt('json')) fs.writeFileSync(opt('json'), JSON.stringify({exe, configs, results}, null, 1) + '\n')
