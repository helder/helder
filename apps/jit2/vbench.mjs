#!/usr/bin/env node
// Specialization policies on generated kernels (gen/kernels.mjs): each kernel
// run once per configuration, its output checked against node's; reports per
// configuration the geometric mean of the in-process time (totalMs: compile
// and run, no process start), the worst ratio to the best configuration of
// each kernel, and total code bytes, versions and compile time.
//
//   node apps/jit2/vbench.mjs [--holdout] [--n=24] [--reps=1] [-v] [config ...]
// a config: policy:cap, e.g. 0:4 1:4 (the default set when none given), then
// +flag for more of jit2's flags, e.g. 1:8+ways=1+no-mega
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build, NODE, nodeVersion} from './build.mjs'
import {kernel as numKernel} from './gen/kernels.mjs'
import {kernel as objKernel} from './gen/okernels.mjs'

const args = process.argv.slice(2)
// (--gen=objects: gen/okernels.mjs's programs, the same seeds)
const kernel = args.includes('--gen=objects') ? objKernel : numKernel
const holdout = args.includes('--holdout'), verbose = args.includes('-v')
// --ir: instructions (callgrind, millions, compilation included) for the time:
// deterministic, where a shared machine's time is not
const useIr = args.includes('--ir')
const n = +(args.find(a => a.startsWith('--n='))?.slice(4) ?? 24)
const reps = args.includes('--ir') ? 1 : +(args.find(a => a.startsWith('--reps='))?.slice(7) ?? 1)
let configs = args.filter(a => /^\d+:\d+(\+[\w=-]+)*$/.test(a))
if (!configs.length) configs = ['0:4', '0:8', '1:2', '1:4', '1:8']
// (--exe=path: an existing build, not this checkout's)
const exe = args.find(a => a.startsWith('--exe='))?.slice(6) ?? build({quiet: true})
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit2-kernels-'))
const rows = []
let wrong = 0
for (let i = 0; i < n; i++) {
  const seed = (holdout ? 1000 : 1) + i
  const file = path.join(dir, `k${seed}.js`)
  fs.writeFileSync(file, kernel(seed))
  const want = spawnSync(NODE, [file], {encoding: 'utf8'}).stdout
  const row = {seed}
  for (const c of configs) {
    const [pc, ...flags] = c.split('+')
    const [p, cap] = pc.split(':')
    let r, st
    for (let k = 0; k < reps; k++) {
      // (the fastest of reps runs: the least disturbed by the machine)
      const jargs = [`--policy=${p}`, `--ver-cap=${cap}`, ...flags.map(f => '--' + f), '--stats', file]
      const log = path.join(dir, 'vg.log')
      const rk = useIr
        ? spawnSync('valgrind', ['--tool=callgrind', '--smc-check=all', '--callgrind-out-file=/dev/null', `--log-file=${log}`, exe, ...jargs], {encoding: 'utf8'})
        : spawnSync(exe, jargs, {encoding: 'utf8'})
      const sk = JSON.parse(rk.stderr.trim().split('\n').pop())
      if (useIr) sk.totalMs = +/Collected : (\d+)/.exec(fs.readFileSync(log, 'utf8'))[1] / 1e6
      if (!st || sk.totalMs < st.totalMs) [r, st] = [rk, sk]
    }
    if (r.stdout !== want) {
      wrong++
      console.log(`WRONG seed ${seed} ${c}: got ${JSON.stringify(r.stdout.slice(0, 80))} want ${JSON.stringify(want.slice(0, 80))}`)
    }
    row[c] = st
  }
  rows.push(row)
  if (verbose) console.log(`seed ${seed}: ` + configs.map(c => `${c} ${row[c].totalMs.toFixed(0)}ms/${row[c].compileMs.toFixed(0)}c/${row[c].versions}v`).join('  '))
}
const geo = xs => Math.exp(xs.reduce((a, x) => a + Math.log(x), 0) / xs.length)
console.log(`${n} kernels (${holdout ? "held out" : "development"}), ${wrong} wrong (reference: node ${nodeVersion()})`)
console.log(`config   geomean ${useIr ? 'Mi' : 'ms'}  worst/best  code bytes  versions  compile ms`)
for (const c of configs) {
  const t = rows.map(r => r[c].totalMs)
  const worst = Math.max(...rows.map(r => r[c].totalMs / Math.min(...configs.map(d => r[d].totalMs))))
  const sum = k => rows.reduce((a, r) => a + r[c][k], 0)
  console.log(`${c.padEnd(8)} ${geo(t).toFixed(1).padStart(10)}  ${worst.toFixed(2).padStart(10)}  ${String(sum('codeBytes')).padStart(10)}  ${String(sum('versions')).padStart(8)}  ${sum('compileMs').toFixed(1).padStart(10)}`)
}
fs.rmSync(dir, {recursive: true})
