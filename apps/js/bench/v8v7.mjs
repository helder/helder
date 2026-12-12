#!/usr/bin/env node
// The V8 benchmark suite, version 7 (richards, deltablue, crypto, raytrace,
// earley-boyer, regexp, splay, navier-stokes), the one js-engine-benchmark
// scores some fifty engines with: classic scripts (prototype methods,
// constructor functions, `var`, globals), the style of older libraries and of
// transpiled code. Fetched at a pinned commit into bin/v8v7, each benchmark
// with the suite's base.js in a file of its own.
//
//   node apps/js/bench/v8v7.mjs [--engines=helder,node] [--only=Richards,...]
//       the suite's own scores (higher is better; wall time, so a loaded machine moves them)
//   node apps/js/bench/v8v7.mjs --ir [--engines=helder,node] [--only=...]
//       steady instructions per iteration under callgrind: (long - short) / their difference
//   --helder=<path> (default bin/helder-js), --flags='--no-slots-jit ...' (helder's)
//
// A benchmark checks its own result (richards, deltablue, crypto, earley-boyer
// and splay throw on a wrong one, navier-stokes in its tear-down); a run that
// throws, or prints no "ok" line, counts as failed.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const ROOT = path.resolve(import.meta.dirname, '../../..')
const OUT = path.join(ROOT, 'bin/v8v7')
const SRC = path.join(OUT, 'src')
// github.com/ahaoboy/js-engine-benchmark: its v8-v7 folder, forked from mozilla/arewefastyet's
const REPO = 'https://github.com/ahaoboy/js-engine-benchmark'
const COMMIT = 'ef1377f78c19b0dbc2df528044e5b7c7ff0bb907'
const V8_NODE = path.join(ROOT, 'bin/jitdb/node/node_modules/node/bin/node')

// file, and the iterations of a short and a long --ir run (as many as keep a run under a minute under callgrind)
export const BENCHMARKS = {
  Richards: {file: 'richards', ir: [5, 25]},
  DeltaBlue: {file: 'deltablue', ir: [5, 25]},
  Crypto: {file: 'crypto', ir: [2, 8]},
  RayTrace: {file: 'raytrace', ir: [2, 6]},
  EarleyBoyer: {file: 'earley-boyer', ir: [2, 6]},
  RegExp: {file: 'regexp', ir: [1, 3]},
  Splay: {file: 'splay', ir: [2, 6]},
  NavierStokes: {file: 'navier-stokes', ir: [2, 6]},
}

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, {encoding: 'utf8', maxBuffer: 1 << 30, ...opts})
  if (r.status !== 0) throw new Error(`${cmd} ${args.join(' ')}: ${r.status}\n${(r.stderr || '').slice(-2000)}`)
  return r
}

export function fetchSuite() {
  if (fs.existsSync(path.join(SRC, '.commit')) && fs.readFileSync(path.join(SRC, '.commit'), 'utf8') == COMMIT) return
  fs.rmSync(SRC, {recursive: true, force: true})
  fs.mkdirSync(SRC, {recursive: true})
  run('git', ['init', '-q'], {cwd: SRC})
  run('git', ['fetch', '-q', '--depth', '1', REPO, COMMIT], {cwd: SRC})
  run('git', ['checkout', '-q', 'FETCH_HEAD'], {cwd: SRC})
  fs.writeFileSync(path.join(SRC, '.commit'), COMMIT)
}

const PRINT = 'if (typeof print === "undefined") var print = function () { console.log.apply(console, arguments) };\n'

// a benchmark's file: the suite's own runner (score), or each of its benchmarks run n times (iterations)
function file(name, mode) {
  const dir = path.join(SRC, 'v8-v7')
  const body = PRINT + fs.readFileSync(path.join(dir, 'base.js'), 'utf8') + '\n' +
    fs.readFileSync(path.join(dir, BENCHMARKS[name].file + '.js'), 'utf8') + '\n'
  const driver = mode == 'score'
    ? `var success = true;
BenchmarkSuite.RunSuites({
  NotifyResult: function (name, result) { print(name + ': ' + result) },
  NotifyError: function (name, error) { print(name + ': ' + error); success = false },
  NotifyScore: function (score) { if (success) print('ok') }
});`
    : `(function (n) {
  var suite = BenchmarkSuite.suites[0];
  for (var b = 0; b < suite.benchmarks.length; b++) {
    var bm = suite.benchmarks[b];
    bm.Setup();
    for (var i = 0; i < n; i++) bm.run();
    bm.TearDown();
  }
  print('ok ' + suite.name + ' ' + n);
})(N);`
  return body + driver + '\n'
}

function write(name, mode, n) {
  const f = path.join(OUT, mode == 'score' ? `${name}.js` : `${name}.${n}.js`)
  fs.writeFileSync(f, mode == 'score' ? file(name, mode) : file(name, mode).replace('})(N);', `})(${n});`))
  return f
}

function engineCmd(engine, opts) {
  if (engine == 'node') return {cmd: V8_NODE, args: [], env: {}}
  if (engine == 'helder') return {cmd: opts.helder, args: opts.flags, env: {RT_GC_THREADS: '1', HELDER_MIR_ASYNC: '0'}}
  throw new Error('engine ' + engine)
}

function score(engine, name, opts) {
  const {cmd, args} = engineCmd(engine, opts)
  const r = spawnSync(cmd, [...args, write(name, 'score')], {encoding: 'utf8', timeout: 900e3})
  const out = (r.stdout || '').trim().split('\n')
  const line = out.find(l => l.startsWith(name + ':'))
  return {score: line ? Number(line.split(': ')[1]) : NaN, ok: out.includes('ok') && r.status === 0, err: r.status ? (r.stderr || r.stdout).slice(-300) : ''}
}

// the main thread's instructions in a run under callgrind
function irOf(engine, f, opts, work) {
  const {cmd, args, env} = engineCmd(engine, opts)
  const base = path.join(work, 'cg')
  const r = spawnSync('valgrind', ['--tool=callgrind', '--smc-check=all', '--separate-threads=yes',
    `--callgrind-out-file=${base}.%p`, cmd, ...args, f], {encoding: 'utf8', env: {...process.env, ...env}, maxBuffer: 1 << 30})
  const ok = r.status === 0 && /^ok /m.test(r.stdout)
  let ir = 0
  for (const g of fs.readdirSync(work).filter(g => g.startsWith('cg.'))) {
    const p = path.join(work, g)
    const thread = Number((g.match(/-(\d+)$/) ?? [, '1'])[1])
    const m = thread == 1 && fs.readFileSync(p, 'utf8').match(/^(?:summary|totals): (\d+)/m)
    if (m) ir = Number(m[1])
    fs.rmSync(p, {force: true})
  }
  return {ir, ok, err: ok ? '' : (r.stderr || '').split('\n').filter(l => !l.startsWith('==')).join('\n').slice(-300)}
}

function irPer(engine, name, opts, work) {
  const [short, long] = BENCHMARKS[name].ir
  const a = irOf(engine, write(name, 'ir', short), opts, work), b = irOf(engine, write(name, 'ir', long), opts, work)
  return {ir: (b.ir - a.ir) / (long - short), ok: a.ok && b.ok, err: a.err || b.err}
}

if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const arg = (k, d) => process.argv.find(a => a.startsWith(`--${k}=`))?.slice(k.length + 3) ?? d
  const engines = arg('engines', 'helder,node').split(',')
  const names = arg('only', Object.keys(BENCHMARKS).join(',')).split(',')
  const opts = {helder: path.resolve(arg('helder', path.join(ROOT, 'bin/helder-js'))), flags: arg('flags', '').split(' ').filter(Boolean)}
  const irMode = process.argv.includes('--ir')
  fetchSuite()
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'v8v7-'))
  const unit = irMode ? 'instructions per iteration' : 'score'
  console.log(`| benchmark | ${engines.join(' | ')} | ${engines.slice(1).map(e => `${engines[0]} / ${e}`).join(' | ')} |`)
  console.log(`|---|${engines.map(() => '---:').join('|')}|${engines.slice(1).map(() => '---:').join('|')}|`)
  const all = Object.fromEntries(engines.map(e => [e, []]))
  for (const name of names) {
    const rows = engines.map(e => {
      const r = irMode ? irPer(e, name, opts, work) : score(e, name, opts)
      if (!r.ok) console.error(`${e} ${name}: FAILED ${r.err}`)
      return r
    })
    const v = rows.map(r => irMode ? r.ir : r.score)
    engines.forEach((e, i) => all[e].push(v[i]))
    // (a score is higher-better, instructions lower-better: the ratio is how many times slower the first engine is)
    const ratio = v.slice(1).map(x => (irMode ? v[0] / x : x / v[0]).toFixed(2) + '×')
    console.log(`| ${name} | ${rows.map((r, i) => (r.ok ? '' : 'FAILED ') + Math.round(v[i]).toLocaleString('en')).join(' | ')} | ${ratio.join(' | ')} |`)
  }
  if (names.length > 1) {
    const geo = xs => Math.exp(xs.reduce((s, x) => s + Math.log(x), 0) / xs.length)
    const g = engines.map(e => geo(all[e]))
    console.log(`| geomean | ${g.map(x => Math.round(x).toLocaleString('en')).join(' | ')} | ${g.slice(1).map(x => (irMode ? g[0] / x : x / g[0]).toFixed(2) + '×').join(' | ')} |`)
  }
  console.error(`(${unit})`)
  fs.rmSync(work, {recursive: true, force: true})
}
