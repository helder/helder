#!/usr/bin/env node
// Polymorphic property reads: N reads of o.x over 4 objects in a pattern of
// shapes (AAAA monomorphic, AABB and ABAB 2 shapes, ABCD 4, and 8 shapes for
// megamorphic), x at the same offset in some shapes and elsewhere in others.
// Each pattern a file run on jit2 and node; prints ms (in-process, from the
// program's own clock) per pattern.
//   node apps/jit2/bench/poly.mjs [--reps=3] [--n=3000000] [--only=jit2|node]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build, NODE, nodeVersion} from '../build.mjs'

const args = process.argv.slice(2)
const reps = +(args.find(a => a.startsWith('--reps='))?.slice(7) ?? 3)
const n = +(args.find(a => a.startsWith('--n='))?.slice(4) ?? 3000000)
const only = args.find(a => a.startsWith('--only='))?.slice(7)
const extra = args.filter(a => a.startsWith('--') && !/^--(reps|n|only)=/.test(a))

// shapes: x first in A, C, E, G (one offset), elsewhere in the others
const SHAPES = [
  'x: v, y: 1', 'y: 1, x: v', 'x: v, z: 2', 'a: 0, b: 1, x: v',
  'x: v, w: 3', 'q: 0, x: v', 'x: v, r: 1, s: 2', 'm: 0, n: 1, o: 2, x: v'
]
export const PATTERNS = {AAAA: [0, 0, 0, 0], AABB: [0, 0, 1, 1], ABAB: [0, 1, 0, 1], ACAC: [0, 2, 0, 2], ABCD: [0, 1, 2, 3], MEGA8: [0, 1, 2, 3, 4, 5, 6, 7]}

export function program(pattern, n) {
  const ks = PATTERNS[pattern]
  return `function mk(k, v) {
${SHAPES.map((s, k) => `  if (k == ${k}) return {${s}};`).join('\n')}
}
var objs = [${ks.map((k, i) => `mk(${k}, ${i + 1})`).join(', ')}];
function run(objs, n) {
  var s = 0;
  for (var i = 0; i < n; i++) s += objs[i % ${ks.length}].x;
  return s;
}
run(objs, 1000);
var t0 = performance.now();
var s = run(objs, ${n});
var t1 = performance.now();
console.log(s, Math.round((t1 - t0) * 10) / 10);
`
}

if (import.meta.main ?? process.argv[1] === import.meta.filename) {
  const exe = build({quiet: true})
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit2-poly-'))
  const engines = [['jit2', f => [exe, [...extra, f]]], ['node', f => [NODE, [f]]]].filter(e => !only || e[0] == only)
  console.log('node ' + nodeVersion())
  console.log('pattern ' + engines.map(e => e[0].padStart(8)).join(''))
  for (const p of Object.keys(PATTERNS)) {
    const file = path.join(dir, p + '.js')
    fs.writeFileSync(file, program(p, n))
    const cols = []
    let want = null
    for (const [name, cmd] of engines) {
      let best = Infinity
      for (let r = 0; r < reps; r++) {
        const [c, a] = cmd(file)
        const out = spawnSync(c, a, {encoding: 'utf8'})
        const [s, ms] = out.stdout.trim().split(' ')
        if (out.status !== 0 || (want !== null && s !== want)) { best = NaN; console.error(name, p, out.stdout, out.stderr.slice(0, 300)); break }
        want = s
        best = Math.min(best, +ms)
      }
      cols.push(best.toFixed(1).padStart(8))
    }
    console.log(p.padEnd(8) + cols.join(''))
  }
}
