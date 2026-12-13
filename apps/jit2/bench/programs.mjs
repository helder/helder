#!/usr/bin/env node
// Whole programs (bench/programs/*.js, written apart from the engine and not
// tuned on): each run as a process from start to exit, cold, on jit2 and on
// node, its output checked against node's. Per program: the wall time (the
// median of --reps runs), the peak resident memory (getrusage's maxrss of the
// child), and from jit2's --stats its compile time, code bytes and versions;
// with --ir also jit2's instructions (callgrind, millions: deterministic where
// a shared machine's time is not). The last rows: geometric means of the
// ratios to node, and the worst.
//
//   node apps/jit2/bench/programs.mjs [--exe=path] [--reps=5] [--ir]
//     [--only=a,b] [--json=out.json] [-- jit2 flags]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build} from '../build.mjs'

const HERE = import.meta.dirname
const argv = process.argv.slice(2), dd = argv.indexOf('--')
const args = dd < 0 ? argv : argv.slice(0, dd), flags = dd < 0 ? [] : argv.slice(dd + 1)
const opt = (k, d) => args.find(a => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d
const reps = +opt('reps', 5), useIr = args.includes('--ir'), only = opt('only')?.split(',')
const nodeExe = opt('node', fs.existsSync('/opt/node24/bin/node') ? '/opt/node24/bin/node' : 'node')
const exe = opt('exe') ? path.resolve(opt('exe')) : build({quiet: true})
const dir = process.env.PDIR ?? path.join(HERE, 'programs')

// (a child's wall time and peak memory: python's wait4 gives its rusage)
const MEASURE = `
import os, sys, time, json
t = time.perf_counter()
r, w = os.pipe()
pid = os.fork()
if pid == 0:
    os.dup2(w, 1); os.close(r); os.close(w)
    fd = os.open(os.devnull, os.O_WRONLY); os.dup2(fd, 2)
    try: os.execv(sys.argv[1], sys.argv[1:])
    finally: os._exit(127)
os.close(w)
out = b''
while True:
    b = os.read(r, 65536)
    if not b: break
    out += b
_, status, ru = os.wait4(pid, 0)
ms = (time.perf_counter() - t) * 1000
print(json.dumps({"ms": ms, "rssKb": ru.ru_maxrss, "status": os.waitstatus_to_exitcode(status), "out": out.decode("utf8", "replace")}))
`
function measure(cmd) {
  const r = spawnSync('python3', ['-c', MEASURE, ...cmd], {encoding: 'utf8', timeout: 300000})
  if (r.status !== 0) return {status: -1, out: '', ms: NaN, rssKb: NaN}
  return JSON.parse(r.stdout)
}
const median = xs => [...xs].sort((a, b) => a - b)[xs.length >> 1]

function runs(cmd) {
  const rs = []
  for (let i = 0; i < reps; i++) rs.push(measure(cmd))
  return {out: rs[0].out.trim(), status: rs[0].status, ms: median(rs.map(r => r.ms)), rssKb: median(rs.map(r => r.rssKb))}
}

const names = fs.readdirSync(dir).filter(f => f.endsWith('.js')).map(f => f.slice(0, -3)).filter(f => !only || only.includes(f)).sort()
const rows = []
for (const name of names) {
  const file = path.join(dir, name + '.js')
  const row = {name}
  const nd = runs([nodeExe, file]), jt = runs([exe, ...flags, file])
  row.nodeMs = nd.ms
  row.nodeKb = nd.rssKb
  row.ms = jt.ms
  row.kb = jt.rssKb
  if (jt.status !== 0) row.error = `exit ${jt.status}`
  else if (jt.out !== nd.out) row.error = 'wrong output'
  const st = spawnSync(exe, [...flags, '--stats', file], {encoding: 'utf8', timeout: 300000})
  try {
    const s = JSON.parse(st.stderr.trim().split('\n').pop())
    row.compileMs = s.compileMs
    row.codeBytes = s.codeBytes
    row.versions = s.versions
  } catch (_) {}
  if (useIr) {
    const v = spawnSync('valgrind', ['--tool=callgrind', '--smc-check=all', '--callgrind-out-file=/dev/null', exe, ...flags, file], {encoding: 'utf8'})
    const m = /Collected : (\d+)/.exec(v.stderr)
    row.mi = m ? +m[1] / 1e6 : NaN
  }
  rows.push(row)
  process.stderr.write('.')
}
process.stderr.write('\n')

const geo = xs => xs.length ? Math.exp(xs.reduce((a, x) => a + Math.log(x), 0) / xs.length) : NaN
const f = (x, d = 1) => x == null || Number.isNaN(x) ? '-' : x.toFixed(d)
const head = ['program', 'jit2 ms', 'node ms', 'time x', 'jit2 MB', 'node MB', 'mem x', 'compile ms', 'code KB', 'versions', ...(useIr ? ['jit2 Mi'] : []), '']
const table = [head]
for (const r of rows) table.push([r.name, f(r.ms), f(r.nodeMs), f(r.ms / r.nodeMs, 2), f(r.kb / 1024), f(r.nodeKb / 1024), f(r.kb / r.nodeKb, 2),
  f(r.compileMs), f((r.codeBytes ?? NaN) / 1024), String(r.versions ?? '-'), ...(useIr ? [f(r.mi)] : []), r.error ?? ''])
const ok = rows.filter(r => !r.error)
const sum = k => ok.reduce((a, r) => a + (r[k] ?? 0), 0)
table.push([`geomean (${ok.length}/${rows.length} ok)`, f(geo(ok.map(r => r.ms))), f(geo(ok.map(r => r.nodeMs))), f(geo(ok.map(r => r.ms / r.nodeMs)), 2),
  f(geo(ok.map(r => r.kb / 1024))), f(geo(ok.map(r => r.nodeKb / 1024))), f(geo(ok.map(r => r.kb / r.nodeKb)), 2),
  f(sum('compileMs')), f(sum('codeBytes') / 1024), String(sum('versions')), ...(useIr ? [f(geo(ok.map(r => r.mi)))] : []), ''])
const widths = head.map((_, i) => Math.max(...table.map(r => r[i].length)))
for (const r of table) console.log(r.map((c, i) => i === 0 ? c.padEnd(widths[i]) : c.padStart(widths[i])).join('  '))
const worst = ok.reduce((a, r) => !a || r.ms / r.nodeMs > a.ms / a.nodeMs ? r : a, null)
if (worst) console.log(`worst time ratio: ${worst.name} ${(worst.ms / worst.nodeMs).toFixed(2)}`)
if (opt('json')) fs.writeFileSync(opt('json'), JSON.stringify({exe, flags, reps, rows}, null, 1) + '\n')
