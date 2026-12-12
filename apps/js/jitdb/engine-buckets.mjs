#!/usr/bin/env node
// Where an engine's steady instructions go on a target kernel (target/target.mjs's bundles), per unit of work, from
// callgrind on the thread that runs the script: its compiled code by tier (the regions its code map names, the rest
// as "jit ?"), and its natives by what engines.mjs's nativeKind says they do (interp, compile, gc, builtin, runtime,
// jit-helper).
//
//   node apps/js/jitdb/engine-buckets.mjs --kernel=react-cells --engines=ant,ant-interp,libjs [--short=20 --long=40]
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {OUT} from './corpus.mjs'
import {readCallgrind, attribute} from './callgrind.mjs'
import {ENGINES, nativeKind} from './engines.mjs'

const ROUNDS = {'react-cells': [20, 40], 'acorn-words': [5, 15]}

function buckets(engine, file, work) {
  const r = ENGINES[engine].run(file, path.join(work, `${engine}-${path.basename(file)}`))
  const out = {}
  const add = (k, ir) => { out[k] = (out[k] ?? 0) + ir }
  const main = r.threads.find(t => t.thread == 1)
  const cg = readCallgrind(main.file)
  for (const [key, ir] of cg.byFn) {
    const [obj, fn] = key.split('\t')
    add(nativeKind(engine, obj, fn), ir)
  }
  const {cost, unmapped} = attribute(cg.byAddr, r.regions)
  for (const [i, ir] of cost) add(`jit ${r.regions[i].tier}`, ir)
  add('jit ?', unmapped ?? 0)
  for (const t of r.threads) fs.rmSync(t.file, {force: true})
  return {out, line: r.stdout.trim().split('\n').pop()}
}

if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const arg = (k, d) => process.argv.find(a => a.startsWith(`--${k}=`))?.split('=')[1] ?? d
  const kernel = arg('kernel', 'react-cells')
  const [short, long] = [Number(arg('short', ROUNDS[kernel][0])), Number(arg('long', ROUNDS[kernel][1]))]
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'jitdb-buckets-'))
  for (const engine of arg('engines', 'ant,ant-interp').split(',')) {
    const a = buckets(engine, path.join(OUT, 'target', `${kernel}.${short}.mjs`), work)
    const b = buckets(engine, path.join(OUT, 'target', `${kernel}.${long}.mjs`), work)
    const units = Number(b.line.split(' ')[3].split(':')[0])
    const rows = [...new Set([...Object.keys(a.out), ...Object.keys(b.out)])]
      .map(k => [k, ((b.out[k] ?? 0) - (a.out[k] ?? 0)) / (long - short) / units])
      .filter(([, v]) => Math.abs(v) >= 0.5).sort((x, y) => y[1] - x[1])
    const total = rows.reduce((s, [, v]) => s + v, 0)
    console.log(`\n## ${engine} on ${kernel}: steady Ir per unit (${short}→${long} rounds, ${units} units): ${total.toFixed(1)}\n\n| bucket | per unit | share |\n|---|---:|---:|`)
    for (const [k, v] of rows) console.log(`| ${k} | ${v.toFixed(1)} | ${(100 * v / total).toFixed(1)}% |`)
  }
  fs.rmSync(work, {recursive: true, force: true})
}
