// node apps/jit2/gcsweep.mjs --exe=bin/helder-jit2 [--from=6] [--to=41] [--step=1]
//   [--flags=G|F|none|"..."]... [program.js...]
// Runs each program at each nursery size (RT_MINOR_KB) from..to, under
// `setarch -R` where it exists (no address randomization: a crash repeats),
// and compares stdout and the exit status with node's. Prints each failure
// and the counts. A stale shadow-stack root (EXPERIMENTS E32-A9) crashed
// richards at a few sizes only, which sizes moving with any change to when
// collections happen: so many sizes, not one.
import {spawnSync} from 'node:child_process'
import path from 'node:path'
import url from 'node:url'
const here = path.dirname(url.fileURLToPath(import.meta.url))
const args = process.argv.slice(2)
const opt = (k, d) => { const a = args.find(a => a.startsWith(`--${k}=`)); return a ? a.slice(k.length + 3) : d }
const exe = opt('exe', path.join(here, '../../bin/helder-jit2'))
const from = +opt('from', 6), to = +opt('to', 41), step = +opt('step', 1)
const G = '--tiers --base-emit --base-any-pc --compile-share=0 --tier-up=2 --tier-per-op=0 --loop-facts --miss-exits --builtins --num-check --graph'
const named = {G, F: G.replace(' --graph', ''), GR: G + ' --field-reps', none: ''}
let flagSets = args.filter(a => a.startsWith('--flags=')).map(a => a.slice(8))
if (!flagSets.length) flagSets = ['none', 'F', 'G', 'GR']
let progs = args.filter(a => !a.startsWith('--'))
if (!progs.length) progs = ['gcrichards.js', 'gcleafdeep.js'].map(p => path.join(here, 'test', p))
const setarch = spawnSync('setarch', ['-R', 'true']).status === 0
let runs = 0, fails = 0
for (const p of progs) {
  const ref = spawnSync('node', [p], {encoding: 'utf8'})
  for (const fs of flagSets) {
    const flags = (named[fs] ?? fs).split(' ').filter(x => x)
    const bad = []
    for (let kb = from; kb <= to; kb += step) {
      const cmd = setarch ? ['setarch', ['-R', exe, ...flags, p]] : [exe, [...flags, p]]
      const r = spawnSync(cmd[0], cmd[1], {encoding: 'utf8', env: {...process.env, RT_MINOR_KB: String(kb)}, timeout: 120000})
      runs++
      if (r.status !== ref.status || r.stdout !== ref.stdout) { fails++; bad.push(`${kb}:${r.status ?? r.signal}`) }
    }
    console.log(`${path.basename(p)} [${fs}] ${bad.length ? 'FAIL ' + bad.join(' ') : 'ok'}`)
  }
}
console.log(`${runs} runs, ${fails} failed${setarch ? '' : ' (no setarch: addresses randomized)'}`)
process.exit(fails ? 1 : 0)
