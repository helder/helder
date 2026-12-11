#!/usr/bin/env node
// Runs each corpus program under callgrind on each engine, twice (SHORT and
// LONG runs of its workload), and writes bin/jitdb/jit.db: what each run
// executed (instructions, Ir) by kind (JIT code, interpreter, builtins,
// collector, compiler, the rest), and each function's JIT code's Ir by tier.
// LONG minus SHORT is what LONG - SHORT more runs cost once everything that
// compiles has: the steady state, per run.
//
//   node apps/js/jitdb/collect.mjs [--engines=v8,helder] [--programs=acorn,react] [--jobs=3]
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {Worker, isMainThread, parentPort, workerData} from 'node:worker_threads'
import {build, variant, CORPUS, OUT, PROGRAMS} from './corpus.mjs'
import {functions} from './functions.mjs'
import {ENGINES, nativeKind} from './engines.mjs'
import {readCallgrind, attribute, nativeShares, helperCost} from './callgrind.mjs'

export const SHORT = 5, LONG = 15
export const DB = path.join(OUT, 'jit.db')

export function open() {
  const db = new DatabaseSync(DB)
  db.exec(`
create table if not exists programs (name text primary key, file text, bytes int, built text);
create table if not exists functions (program text, start int, end_ int, line int, col int, params int,
  name text, kind text, jsc text, jsc_new text, primary key (program, start));
create table if not exists runs (id integer primary key, engine text, version text, program text, n int,
  output text, at text);
create table if not exists run_kinds (run int, thread text, kind text, ir int);
create table if not exists costs (run int, program text, start int, tier text, ir int, helper_ir int, code_bytes int, regions int);
create table if not exists unmatched (run int, tier text, name text, ir int);
create table if not exists ops (run int, program text, start int, ops int);
create table if not exists events (run int, program text, start int, name text, kind text, detail text, n int);
create index if not exists costs_fn on costs (program, start);
`)
  return db
}

// one engine's runs of one program: its costs, keyed to the functions' starts
function measure(engine, program, n, work) {
  const file = variant(program, n)
  const base = path.join(work, `${engine}-${program}-${n}`)
  const r = ENGINES[engine].run(file, base)
  const out = {engine, program, n, version: ENGINES[engine].version(), stdout: r.stdout.trim(), kinds: [], costs: [], unmatched: []}
  for (const t of r.threads) {
    const cg = readCallgrind(t.file)
    const thread = t.thread == 1 ? 'main' : 'other'
    const kinds = {}
    for (const [k, ir] of cg.byFn) {
      const [obj, fn] = k.split('\t')
      const kind = nativeKind(engine, obj, fn)
      kinds[kind] = (kinds[kind] ?? 0) + ir
    }
    const {cost, unmapped} = attribute(cg.byAddr, r.regions)
    // (the interpreter's natives are no helper's: what they run is shared out by bytecodes)
    const excluded = k => { const [o, f] = k.split('\t'); return nativeKind(engine, o, f) == 'interp' }
    const help = attribute(helperCost(cg.helpers, nativeShares(cg.edges, excluded), excluded), r.regions).cost
    let jitFn = 0, jitOther = 0
    for (const [i, ir] of cost) {
      const reg = r.regions[i]
      if (reg.key) jitFn += ir
      else jitOther += ir
      if (thread == 'main') out.costs.push({i, ir, helper: 0})
    }
    if (thread == 'main') for (const [i, ir] of help) out.costs.push({i, ir: 0, helper: ir})
    kinds['jit-fn'] = jitFn
    kinds['jit-other'] = jitOther
    kinds['jit-unmapped'] = unmapped
    for (const [kind, ir] of Object.entries(kinds)) out.kinds.push({thread, kind, ir})
    fs.rmSync(t.file, {force: true})
  }
  out.ops = r.ops ?? []
  out.events = r.events ?? []
  out.regions = r.regions.map(x => ({start: x.start.toString(), size: x.size, tier: x.tier, key: x.key, name: x.name}))
  return out
}

function store(db, fnByKey, m) {
  for (const {id} of db.prepare('select id from runs where engine = ? and program = ? and n = ?').all(m.engine, m.program, m.n))
    for (const t of ['run_kinds', 'costs', 'unmatched', 'ops', 'events']) db.prepare(`delete from ${t} where run = ?`).run(id)
  db.prepare('delete from runs where engine = ? and program = ? and n = ?').run(m.engine, m.program, m.n)
  const runId = Number(db.prepare('insert into runs (engine, version, program, n, output, at) values (?,?,?,?,?,?) returning id')
    .get(m.engine, m.version, m.program, m.n, m.stdout, new Date().toISOString()).id)
  const insK = db.prepare('insert into run_kinds (run, thread, kind, ir) values (?,?,?,?)')
  const kinds = new Map()
  for (const k of m.kinds) kinds.set(k.thread + '\t' + k.kind, (kinds.get(k.thread + '\t' + k.kind) ?? 0) + k.ir)
  for (const [k, ir] of kinds) if (ir > 0) insK.run(runId, ...k.split('\t'), ir)
  // (a region's function: its line:col, or JavaScriptCore's hash)
  const agg = new Map(), un = new Map()
  for (const {i, ir, helper} of m.costs) {
    const reg = m.regions[i]
    const fn = reg.key ? fnByKey.get(reg.key) : null
    if (!fn) {
      const k = reg.tier + '\t' + reg.name.replace(/0x[0-9a-f]+/g, '')
      un.set(k, (un.get(k) ?? 0) + ir)
      continue
    }
    const k = fn.start + '\t' + reg.tier
    const a = agg.get(k) ?? {ir: 0, helper: 0, bytes: 0, regions: 0}
    a.ir += ir
    a.helper += helper
    agg.set(k, a)
  }
  // (code bytes and regions per function and tier, of every region the run wrote)
  for (const reg of m.regions) {
    const fn = reg.key ? fnByKey.get(reg.key) : null
    if (!fn) continue
    const k = fn.start + '\t' + reg.tier
    const a = agg.get(k) ?? {ir: 0, helper: 0, bytes: 0, regions: 0}
    a.bytes += reg.size
    a.regions++
    agg.set(k, a)
  }
  const ins = db.prepare('insert into costs (run, program, start, tier, ir, helper_ir, code_bytes, regions) values (?,?,?,?,?,?,?,?)')
  for (const [k, a] of agg) {
    const [start, tier] = k.split('\t')
    ins.run(runId, m.program, Number(start), tier, a.ir, a.helper, a.bytes, a.regions)
  }
  const insO = db.prepare('insert into ops (run, program, start, ops) values (?,?,?,?)')
  for (const o of m.ops) { const fn = fnByKey.get(o.key); if (fn) insO.run(runId, m.program, fn.start, o.ops) }
  // (a function's events: by its line:col, else by a name only one of the program's functions has)
  const byName = new Map()
  for (const f of new Set(fnByKey.values())) byName.set(f.name, byName.has(f.name) ? null : f)
  const ev = new Map()
  for (const e of m.events) {
    const fn = e.key ? fnByKey.get(e.key) : byName.get(e.name)
    const k = [fn ? fn.start : -1, e.name, e.kind, e.detail].join('\t')
    ev.set(k, (ev.get(k) ?? 0) + 1)
  }
  const insE = db.prepare('insert into events (run, program, start, name, kind, detail, n) values (?,?,?,?,?,?,?)')
  for (const [k, n] of ev) { const [start, name, kind, detail] = k.split('\t'); insE.run(runId, m.program, Number(start), name, kind, detail, n) }
  const insU = db.prepare('insert into unmatched (run, tier, name, ir) values (?,?,?,?)')
  for (const [k, ir] of un) if (ir > 0) { const [tier, name] = k.split('\t'); insU.run(runId, tier, name, ir) }
}

if (!isMainThread) {
  const {engine, program, n, work} = workerData
  try {
    parentPort.postMessage({ok: true, m: measure(engine, program, n, work)})
  } catch (e) {
    parentPort.postMessage({ok: false, error: String(e.stack ?? e)})
  }
} else if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const arg = (k, d) => (process.argv.find(a => a.startsWith(`--${k}=`))?.split('=')[1] ?? d)
  const engines = arg('engines', 'v8,helder').split(',')
  const programs = arg('programs', Object.keys(PROGRAMS).join(',')).split(',')
  const jobs = Number(arg('jobs', Math.max(1, os.availableParallelism() - 1)))
  build()
  // (helder-js as this checkout builds it, with symbols: its natives by name)
  if (engines.includes('helder')) {
    const {spawnSync} = await import('node:child_process')
    for (const extra of [[], ['--define=helder_op_counts']]) {
      const out = ENGINES.helder.bin + (extra.length ? '-ops' : '')
      const b = spawnSync('node', [path.join(import.meta.dirname, '../build.mjs'), `--out=${out}`, '--symbols', ...extra], {encoding: 'utf8'})
      if (b.status !== 0) throw new Error('helder-js build: ' + b.stderr)
    }
  }
  const db = open()
  // (the functions, from the corpus as built now)
  const fnByProgram = {}
  for (const p of programs) {
    const file = path.join(CORPUS, `${p}.base.js`)
    const {text, fns} = functions(file)
    db.prepare('insert or replace into programs (name, file, bytes, built) values (?,?,?,?)').run(p, file, text.length, new Date().toISOString())
    db.prepare('delete from functions where program = ?').run(p)
    const ins = db.prepare('insert into functions values (?,?,?,?,?,?,?,?,?,?)')
    const byKey = new Map()
    for (const f of fns) {
      ins.run(p, f.start, f.end, f.line, f.col, f.params, f.name, f.kind, f.jsc, f.jscNew)
      byKey.set(`${f.line}:${f.col + 1}`, f)
      byKey.set(`p${f.paramsLine}:${f.paramsCol + 1}`, f)
      byKey.set(f.jsc, f)
      byKey.set(f.jscNew, f)
    }
    fnByProgram[p] = byKey
  }
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'jitdb-'))
  const tasks = []
  for (const e of engines) for (const p of programs) for (const n of [SHORT, LONG]) tasks.push({engine: e, program: p, n, work})
  let next = 0, failed = 0
  await Promise.all(Array.from({length: jobs}, async () => {
    while (next < tasks.length) {
      const t = tasks[next++]
      const t0 = Date.now()
      const res = await new Promise(resolve => {
        const w = new Worker(new URL(import.meta.url), {workerData: t})
        w.once('message', resolve)
        w.once('error', e => resolve({ok: false, error: String(e.stack ?? e)}))
      })
      if (!res.ok) { failed++; console.error(`${t.engine} ${t.program} ${t.n}: ${res.error}`); continue }
      // (the run's output is the program's own, the same on every engine)
      console.log(`${t.engine} ${t.program} ${t.n}: ${res.m.stdout} (${((Date.now() - t0) / 1000).toFixed(0)}s)`)
      store(db, fnByProgram[t.program], res.m)
    }
  }))
  fs.rmSync(work, {recursive: true, force: true})
  if (failed) process.exitCode = 1
}
