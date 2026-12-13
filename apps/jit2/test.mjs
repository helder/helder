#!/usr/bin/env node
// apps/jit2/test/*.js on jit2 against node: the same stdout and exit status.
// Each runs three times: as is, with a 16 KB nursery (a collection every few
// allocations: GC stress), and with one specialization per loop header (the
// widened and generic versions' code). node apps/jit2/test.mjs [filter]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build, NODE} from './build.mjs'

// (--exe=path: an existing build, not this checkout's)
const exeArg = process.argv.find(a => a.startsWith('--exe='))?.slice(6)
const exe = exeArg ?? build({quiet: true})
const dir = path.join(import.meta.dirname, 'test')
const filter = process.argv.slice(2).find(a => !a.startsWith('--')) ?? ''
let pass = 0, fail = 0
for (const f of fs.readdirSync(dir).filter(f => f.endsWith('.js') && f.includes(filter)).sort()) {
  const file = path.join(dir, f)
  const want = spawnSync(NODE, [file], {encoding: 'utf8'})
  for (const [lane, env, flags] of [['', {}, []], ['gc', {RT_MINOR_KB: '16'}, []], ['cap1', {}, ['--ver-cap=1', '--no-miss-call']], ['lazy', {}, ['--lazy=1']], ['opt', {}, ['--opt']], ['eager', {}, ['--eager']], ['ways1', {}, ['--ways=1', '--no-mega']], ['nolearn', {}, ['--no-learn']], ['tiers', {}, ['--tiers', '--compile-share=0']], ['tiersgate', {}, ['--tiers']], ['nolayout', {}, ['--no-layout-guards']], ['tiers0', {}, ['--tiers', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gctiers0', {RT_MINOR_KB: '16'}, ['--tiers', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['be', {}, ['--tiers', '--base-emit']], ['be0', {}, ['--tiers', '--base-emit', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcbe', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['ba', {}, ['--tiers', '--base-emit', '--base-any-pc']], ['ba0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcba', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['ie0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--inl-exits', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcie', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--inl-exits', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['lf0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gclf', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--inl-exits', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['lf', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits']], ['bi0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcbi', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--inl-exits', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['bi', {}, ['--builtins']], ['nc0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--cap-num', '--budget-join', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcnc', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--num-check', '--cap-num', '--budget-join', '--ver-cap=1', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['sv', {}, ['--tiers', '--compile-share=0', '--single-version']], ['sv0', {RT_MINOR_KB: '16'}, ['--tiers', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1', '--single-version']], ['gr0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['gcgr', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0']], ['grg0', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--deopt-limit=1']], ['fr0', {}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--field-reps', '--deopt-limit=1']], ['gcfr', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--field-reps']], ['g2', {}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--graph2']], ['gcg2', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--graph2', '--deopt-limit=1']], ['da', {JIT2_CHECK_DBL: '1'}, ['--dbl-arrays']], ['da0', {JIT2_CHECK_DBL: '1'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--dbl-arrays', '--deopt-limit=1']], ['gcda', {RT_MINOR_KB: '16', JIT2_CHECK_DBL: '1'}, ['--tiers', '--base-emit', '--base-any-pc', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--dbl-arrays', '--field-reps']], ['g2i', {RT_MINOR_KB: '16'}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--graph2', '--graph2-inline', '--deopt-limit=1']], ['g2da', {JIT2_CHECK_DBL: '1'}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--graph2', '--dbl-arrays', '--field-reps', '--deopt-limit=1']], ['gcg2da', {RT_MINOR_KB: '16', JIT2_CHECK_DBL: '1'}, ['--tiers', '--base-emit', '--base-any-pc', '--compile-share=0', '--tier-up=2', '--tier-per-op=0', '--loop-facts', '--miss-exits', '--builtins', '--num-check', '--graph', '--graph2', '--dbl-arrays', '--field-reps']]]) {
    // (TEST_LANES=a,b: only those lanes; 'main' the default one)
    if (process.env.TEST_LANES && !process.env.TEST_LANES.split(',').includes(lane || 'main')) continue
    const got = spawnSync(exe, [...flags, file], {encoding: 'utf8', env: {...process.env, ...env}})
    const ok = got.stdout === want.stdout && (got.status === 0) === (want.status === 0)
    if (ok) pass++
    else {
      fail++
      console.log(`FAIL ${f}${lane ? ' [' + lane + ']' : ''} (status ${got.status}, node ${want.status})`)
      const g = got.stdout.split('\n'), w = want.stdout.split('\n')
      for (let i = 0; i < Math.max(g.length, w.length); i++)
        if (g[i] !== w[i]) {
          console.log(`  line ${i + 1}: got ${JSON.stringify(g[i])} want ${JSON.stringify(w[i])}`)
          break
        }
      if (got.stderr) console.log('  ' + got.stderr.trim().split('\n').slice(0, 3).join('\n  '))
    }
  }
}
console.log(`${pass} passed, ${fail} failed`)
process.exit(fail ? 1 : 0)
