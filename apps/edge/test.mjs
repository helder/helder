#!/usr/bin/env node
// Runs apps/js/test's scripts under bin/helder-js and node, at every tier,
// and fails where stdout or the exit code differs from node's. A script's
// first line `// helder-env: NAME=a|b|...` runs each tier once for each value.
//
//   node apps/js/test.mjs [name ...]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build} from './build.mjs'

const DIR = path.join(import.meta.dirname, 'test')
const TIERS = [['--max-tier=0'], ['--max-tier=1'], [], ['--mir-sync']]

// (the environments a script asks to be run in, from its first line)
function envs(file) {
  const m = /^\/\/ helder-env: (\w+)=(\S+)/.exec(fs.readFileSync(file, 'utf8'))
  return m ? m[2].split('|').map(v => ({[m[1]]: v})) : [null]
}

function files(dir) {
  return fs.readdirSync(dir, {withFileTypes: true}).flatMap(e => {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) return files(p).filter(f => f.endsWith('main.mjs'))
    return /\.m?js$/.test(e.name) ? [p] : []
  })
}

function run(cmd, args, env) {
  const r = spawnSync(cmd, args, {encoding: 'utf8', env: env ? {...process.env, ...env} : process.env})
  return {out: r.stdout, code: r.status, err: r.stderr}
}

const filters = process.argv.slice(2)
const exe = build()
let failed = 0
for (const file of files(DIR)) {
  const name = path.relative(DIR, file)
  if (filters.length && !filters.some(f => name.includes(f))) continue
  const ref = run(process.execPath, [file])
  const before = failed
  for (const env of envs(file)) for (const tier of TIERS) {
    const r = run(exe, [...tier, file], env)
    if (r.out === ref.out && r.code === ref.code) continue
    failed++
    console.log(`FAIL ${name} ${tier.join(' ') || '(default)'}${env ? ' ' + JSON.stringify(env) : ''}`)
    console.log(`  node (${ref.code}): ${JSON.stringify(ref.out)}`)
    console.log(`  helder (${r.code}): ${JSON.stringify(r.out)}`)
    if (r.err) console.log('  ' + r.err.trim().replace(/\n/g, '\n  '))
  }
  if (failed == before) console.log(`ok ${name}`)
}
process.exit(failed ? 1 : 0)
