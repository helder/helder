#!/usr/bin/env node
// Runs the upstream V8-v7 benchmark suite (from ahaoboy/js-engine-benchmark)
// against helder-jit3 and Node 24 on this machine, reporting per-suite scores,
// overall score, binary size, and Score/MB.
//
//   node apps/jit3/v8v7.mjs [--bin=path] [--no-node] [--suite=dir] [--no-jit]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build, NODE, nodeVersion} from './build.mjs'
import {ROOT} from '../edge/build.mjs'

const SUITES = [
  ['Richards', 'richards.js'],
  ['DeltaBlue', 'deltablue.js'],
  ['Crypto', 'crypto.js'],
  ['RayTrace', 'raytrace.js'],
  ['EarleyBoyer', 'earley-boyer.js'],
  ['RegExp', 'regexp.js'],
  ['Splay', 'splay.js'],
  ['NavierStokes', 'navier-stokes.js'],
]

const argv = process.argv.slice(2)
const binArg = argv.find(a => a.startsWith('--bin='))?.slice(6) ?? null
const suiteArg = argv.find(a => a.startsWith('--suite='))?.slice(8) ?? null
const targetArg = argv.find(a => a.startsWith('--target='))?.slice(9) ?? null
const skipNode = argv.includes('--no-node')
const noJit = argv.includes('--no-jit')

function resolveSuiteDir() {
  if (suiteArg) return path.resolve(suiteArg)
  if (process.env.V8V7_DIR) return path.resolve(process.env.V8V7_DIR)
  const localCache = path.join(ROOT, 'bin/js-engine-benchmark/v8-v7')
  if (fs.existsSync(path.join(localCache, 'base.js'))) return localCache
  const repoDir = path.join(ROOT, 'bin/js-engine-benchmark')
  fs.mkdirSync(path.dirname(repoDir), {recursive: true})
  process.stderr.write('Cloning ahaoboy/js-engine-benchmark into bin/js-engine-benchmark...\n')
  const cl = spawnSync('git', ['clone', '--depth', '1', 'https://github.com/ahaoboy/js-engine-benchmark.git', repoDir], {
    encoding: 'utf8',
    stdio: 'inherit',
  })
  if (cl.status !== 0) throw new Error('Failed to clone ahaoboy/js-engine-benchmark')
  return localCache
}

function buildBundle(suiteDir) {
  const parts = [fs.readFileSync(path.join(suiteDir, 'base.js'), 'utf8')]
  for (const [, file] of SUITES) {
    parts.push(fs.readFileSync(path.join(suiteDir, file), 'utf8'))
  }
  parts.push(`
BenchmarkSuite.RunSuites({
  NotifyResult: function(name, result) { console.log(name + ': ' + result); },
  NotifyError: function(name, e) { console.log(name + ' ERROR: ' + (e && e.name ? e.name + ': ' + e.message : String(e))); },
  NotifyScore: function(score) { console.log('Score: ' + score); }
});
`)
  const tmp = path.join(os.tmpdir(), `helder-v8v7-${process.pid}.js`)
  fs.writeFileSync(tmp, parts.join('\n'))
  return tmp
}

function parseOutput(stdout) {
  const scores = {}
  const errors = []
  let total = NaN
  for (const line of stdout.split(/\r?\n/)) {
    const errM = line.match(/^(\w+) ERROR: (.*)$/)
    if (errM) { errors.push(`${errM[1]}: ${errM[2]}`); continue }
    const scM = line.match(/^Score:\s*([0-9.]+|NaN)$/)
    if (scM) { total = Number(scM[1]); continue }
    const m = line.match(/^([A-Za-z]+):\s*([0-9.]+)$/)
    if (m) scores[m[1]] = Number(m[2])
  }
  return {scores, total, errors}
}

function runEngine(cmd, args, label) {
  const t0 = Date.now()
  const res = spawnSync(cmd, args, {encoding: 'utf8', maxBuffer: 1 << 24, timeout: 300_000})
  const secs = (Date.now() - t0) / 1000
  if (res.status !== 0) {
    process.stderr.write(`[${label}] exited with status ${res.status}\n${res.stdout}\n${res.stderr}\n`)
    return {scores: {}, total: NaN, errors: [`exit ${res.status}`], secs}
  }
  const parsed = parseOutput(res.stdout)
  return {...parsed, secs}
}

const suiteDir = resolveSuiteDir()
const exe = binArg ? path.resolve(binArg) : build({target: targetArg})
const binMB = fs.statSync(exe).size / (1024 * 1024)
const bundle = buildBundle(suiteDir)

try {
  const hArgs = noJit ? ['--no-jit', bundle] : [bundle]
  const helder = runEngine(exe, hArgs, 'helder-jit3')
  const node = skipNode ? null : runEngine(NODE, [bundle], 'node')

  console.log(`\nV8-v7 Benchmark (${path.basename(exe)}, ${binMB.toFixed(2)} MB${noJit ? ', --no-jit' : ''})`)
  if (node) console.log(`Baseline: Node ${nodeVersion()} (${NODE})`)
  console.log('')

  if (node) {
    console.log('| Suite | helder-jit3 | Node 24 | Gap | % of V8 |')
    console.log('|---|---:|---:|---:|---:|')
    for (const [name] of SUITES) {
      const hv = helder.scores[name]
      const nv = node.scores[name]
      const gap = hv && nv ? `${(nv / hv).toFixed(2)}x` : 'ERR'
      const pct = hv && nv ? `${((hv / nv) * 100).toFixed(1)}%` : 'ERR'
      console.log(`| ${name} | ${hv ?? 'ERR'} | ${nv ?? 'ERR'} | ${gap} | ${pct} |`)
    }
    const tGap = helder.total && node.total ? `${(node.total / helder.total).toFixed(2)}x` : 'ERR'
    const tPct = helder.total && node.total ? `${((helder.total / node.total) * 100).toFixed(1)}%` : 'ERR'
    console.log(`| **Score (v7)** | **${helder.total}** | **${node.total}** | **${tGap}** | **${tPct}** |`)
  } else {
    for (const [name] of SUITES) console.log(`${name}: ${helder.scores[name] ?? 'ERR'}`)
    console.log(`Score: ${helder.total}`)
  }

  const scorePerMB = Number.isFinite(helder.total) ? (helder.total / binMB).toFixed(0) : 'NaN'
  console.log(`\nBinary: ${binMB.toFixed(2)} MB | Score/MB: ${scorePerMB} | Wall: ${helder.secs.toFixed(1)}s${node ? ` (Node ${node.secs.toFixed(1)}s)` : ''}`)
  if (helder.errors.length) {
    console.error('\nErrors:', helder.errors)
    process.exit(1)
  }
  const passed = SUITES.filter(([name]) => Number.isFinite(helder.scores[name])).length
  if (passed !== SUITES.length) {
    console.error(`\nOnly ${passed}/${SUITES.length} suites produced scores`)
    process.exit(1)
  }
} finally {
  fs.rmSync(bundle, {force: true})
}
