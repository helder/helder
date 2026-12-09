#!/usr/bin/env node
// Runs apps/js/test's scripts under bin/helder-js and node, at every tier,
// and fails where stdout or the exit code differs from node's.
//
//   node apps/js/test.mjs [name ...]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {build} from './build.mjs'

const DIR = path.join(import.meta.dirname, 'test')
const TIERS = [['--max-tier=0'], ['--max-tier=1'], [], ['--mir-sync']]

function files(dir) {
  return fs.readdirSync(dir, {withFileTypes: true}).flatMap(e => {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) return files(p).filter(f => f.endsWith('main.mjs'))
    return /\.m?js$/.test(e.name) ? [p] : []
  })
}

function run(cmd, args) {
  const r = spawnSync(cmd, args, {encoding: 'utf8'})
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
  for (const tier of TIERS) {
    const r = run(exe, [...tier, file])
    if (r.out === ref.out && r.code === ref.code) continue
    failed++
    console.log(`FAIL ${name} ${tier.join(' ') || '(default)'}`)
    console.log(`  node (${ref.code}): ${JSON.stringify(ref.out)}`)
    console.log(`  helder (${r.code}): ${JSON.stringify(r.out)}`)
    if (r.err) console.log('  ' + r.err.trim().replace(/\n/g, '\n  '))
  }
  if (failed == before) console.log(`ok ${name}`)
}
process.exit(failed ? 1 : 0)
