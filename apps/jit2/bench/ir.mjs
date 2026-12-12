#!/usr/bin/env node
// Instructions per iteration under valgrind (callgrind's Ir): a program run
// with N = n and N = 2n, the difference / n, so that start-up and compilation
// cancel. Deterministic where wall time on a shared machine is not.
//   node apps/jit2/bench/ir.mjs [--n=200000] [--exe=path] [--node] file.js|poly:PATTERN ... [-- jit2 flags]
// A file's program reads its iteration count from the text __N__.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build} from '../build.mjs'
import {program} from './poly.mjs'

const argv = process.argv.slice(2), dd = argv.indexOf('--')
const args = dd < 0 ? argv : argv.slice(0, dd), flags = dd < 0 ? [] : argv.slice(dd + 1)
const n = +(args.find(a => a.startsWith('--n='))?.slice(4) ?? 200000)
const exe = args.find(a => a.startsWith('--exe='))?.slice(6) ?? build({quiet: true})
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit2-ir-'))

function ir(src, k) {
  const file = path.join(dir, `p${k}.js`)
  fs.writeFileSync(file, src)
  const out = spawnSync('valgrind', ['--tool=callgrind', '--smc-check=all', '--callgrind-out-file=/dev/null', exe, ...flags, file], {encoding: 'utf8'})
  const m = /Collected : (\d+)/.exec(out.stderr)
  if (!m || out.status !== 0) throw new Error(`${src.slice(0, 60)}: ${out.stderr.slice(-400)}`)
  return +m[1]
}

for (const a of args.filter(a => !a.startsWith('--'))) {
  const text = a.startsWith('poly:') ? null : fs.readFileSync(a, 'utf8')
  const src = k => text ? text.replaceAll('__N__', String(k)) : program(a.slice(5), k)
  const i1 = ir(src(n), 1), i2 = ir(src(2 * n), 2)
  console.log(`${a.padEnd(24)} ${((i2 - i1) / n).toFixed(1).padStart(8)} instr/iter   (total ${(i1 / 1e6).toFixed(1)}M at n=${n})`)
}
