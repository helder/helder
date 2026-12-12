#!/usr/bin/env node
// What bin/jitdb/jit.db says, per program: each engine's steady state (the
// long run minus the short one, per run of the workload) in thousands of
// instructions executed (ki) by kind, then the functions by how much more
// helder-js spends on them than V8: each one's JIT code with the natives it
// calls, and (helder-js) its share of the interpreter's instructions, shared
// out by the bytecodes it ran there (an estimate: every bytecode costing the
// same).
//
// --vs names the V8 run to measure against: v8 (node as it ships), or one held
// to a tier, the target of the tier we build (v8-sparkplug, v8-maglev,
// v8-full).
//
//   node apps/js/jitdb/report.mjs [--top=25] [--vs=v8] [--json]
import fs from 'node:fs'
import path from 'node:path'
import {DatabaseSync} from 'node:sqlite'
import {DB, SHORT, LONG} from './collect.mjs'
import {ROOT} from './corpus.mjs'

// (helder's op numbers by name, as Op.hx has them: a reject's "op47" is regexp)
const OPS = new Map()
for (const m of fs.readFileSync(path.join(ROOT, 'helder/js/eval/Op.hx'), 'utf8').matchAll(/static inline var (\w+) = (\d+);/g)) OPS.set(m[2], m[1])

// a reject's reason as a class: the gate's counts dropped, an op named
export function reasonClass(r) {
  if (/^calls=/.test(r)) return 'call gate (calls out through Haxe)'
  const op = r.match(/^op(\d+)$/)
  if (op) return 'unsupported op: ' + (OPS.get(op[1]) ?? r)
  if (r == 'blk_ty') return 'number/ref mix at a join (blk_ty)'
  if (r == 'cmp_ref') return 'compare of a ref (cmp_ref)'
  if (r == 'len') return 'function too long'
  return r.replace(/\d+/g, 'N')
}

const arg = (k, d) => process.argv.find(a => a.startsWith(`--${k}=`))?.split('=')[1] ?? d
const top = Number(arg('top', 25))
const vs = arg('vs', 'v8')
const db = new DatabaseSync(DB, {readOnly: true})
const per = (long, short) => (long - short) / (LONG - SHORT) / 1000
const ki = x => (x >= 100 ? Math.round(x) : x.toFixed(1)).toString()

export function report() {
  const out = {}
  for (const {name: program} of db.prepare('select name from programs order by name').all()) {
    const runs = db.prepare('select * from runs where program = ?').all(program)
    const engines = [...new Set(runs.map(r => r.engine))].sort()
    const run = (e, n) => runs.find(r => r.engine == e && r.n == n)
    const kinds = {}
    for (const e of engines) {
      const L = run(e, LONG), S = run(e, SHORT)
      if (!L || !S) continue
      const k = {}
      for (const [id, sign] of [[L.id, 1], [S.id, -1]])
        for (const r of db.prepare("select kind, sum(ir) ir from run_kinds where run = ? and thread = 'main' group by kind").all(id))
          k[r.kind] = (k[r.kind] ?? 0) + sign * r.ir
      kinds[e] = Object.fromEntries(Object.entries(k).map(([kk, v]) => [kk, v / (LONG - SHORT) / 1000]))
    }
    // (each function's steady JIT cost and helpers, per engine; its best tier by Ir)
    const fns = new Map()
    const fnRow = start => {
      if (!fns.has(start)) {
        const f = db.prepare('select name, line, col, kind from functions where program = ? and start = ?').get(program, start)
        fns.set(start, {start, name: f?.name || '(anonymous)', line: f?.line, col: f ? f.col + 1 : 0, e: {}})
      }
      return fns.get(start)
    }
    for (const e of engines) {
      const L = run(e, LONG), S = run(e, SHORT)
      if (!L || !S) continue
      for (const [id, sign] of [[L.id, 1], [S.id, -1]])
        for (const c of db.prepare('select start, tier, ir, helper_ir from costs where run = ?').all(id)) {
          const x = (fnRow(c.start).e[e] ??= {jit: 0, helpers: 0, interp: 0, tiers: {}})
          x.jit += sign * c.ir / (LONG - SHORT) / 1000
          x.helpers += sign * c.helper_ir / (LONG - SHORT) / 1000
          if (sign > 0 && c.ir > 0) x.tiers[c.tier] = (x.tiers[c.tier] ?? 0) + c.ir
        }
      // (the interpreter's steady Ir, shared by the bytecodes each function ran there)
      const opsL = db.prepare('select start, ops from ops where run = ?').all(L.id)
      const opsS = new Map(db.prepare('select start, ops from ops where run = ?').all(S.id).map(o => [o.start, o.ops]))
      const steady = opsL.map(o => ({start: o.start, ops: o.ops - (opsS.get(o.start) ?? 0)})).filter(o => o.ops > 0)
      const total = steady.reduce((s, o) => s + o.ops, 0)
      const interpKi = kinds[e]?.interp ?? 0
      if (total > 0) for (const o of steady) {
        const x = (fnRow(o.start).e[e] ??= {jit: 0, helpers: 0, interp: 0, tiers: {}})
        x.interp = interpKi * o.ops / total
        x.ops = o.ops / (LONG - SHORT)
      }
    }
    const rows = [...fns.values()].map(f => {
      const tot = e => { const x = f.e[e]; return x ? x.jit + x.helpers + x.interp : 0 }
      return {...f, v8: tot(vs), helder: tot('helder'), gap: tot('helder') - tot(vs),
        tiers: Object.fromEntries(engines.filter(e => e.startsWith('v8')).map(e => [e, tot(e)]))}
    }).filter(r => Math.abs(r.v8) + Math.abs(r.helder) > 0.5).sort((a, b) => b.gap - a.gap)
    // (why: what helder did with it in the long run; what V8 did)
    const L = run('helder', LONG), V = run(vs, LONG)
    const evs = (r, start) => r ? db.prepare('select kind, detail, sum(n) n from events where run = ? and start = ? group by kind, detail order by n desc').all(r.id, start) : []
    for (const f of rows) {
      const h = f.e.helder, he = evs(L, f.start), ve = evs(V, f.start)
      const interpShare = h ? h.interp / Math.max(1e-9, f.helder) : 0
      const rej = he.filter(e => e.kind == 'reject')
      const bails = he.filter(e => e.kind == 'deopt')
      const tiered = he.some(e => e.kind == 'tier')
      f.why = !h ? 'not run'
        : interpShare < 0.5 ? 'compiled: slower code'
        : rej.length ? 'rejected: ' + reasonClass(rej[0].detail)
        : tiered ? 'compiled, then bails: ' + (bails[0] ? bails[0].detail.replace(/\d+/g, 'N') : 'dropped')
        : 'interpreted (never compiled)'
      const inl = ve.filter(e => e.kind == 'inlined').map(e => e.detail)
      const dv = ve.filter(e => e.kind == 'deopt').reduce((s, e) => s + e.n, 0)
      f.v8notes = [inl.length ? 'inlined into ' + [...new Set(inl)].slice(0, 3).join(', ') : '', dv ? dv + ' deopts' : ''].filter(Boolean).join('; ')
    }
    // (the gap by why: what to build, in ki a run)
    const byWhy = {}
    for (const f of rows) if (f.gap > 0) byWhy[f.why] = (byWhy[f.why] ?? 0) + f.gap
    out[program] = {kinds, rows, byWhy}
  }
  return out
}

// (each V8 run's steady total, per tier it was held to, next to helder-js's)
const V8S = ['v8-sparkplug', 'v8-maglev', 'v8', 'v8-full']

const tierOf = x => x ? Object.entries(x.tiers).sort((a, b) => b[1] - a[1]).map(t => t[0]).slice(0, 2).join('+') || (x.interp ? 'interp' : '-') : '-'

if (process.argv[1] == import.meta.filename) {
  const r = report()
  if (process.argv.includes('--json')) { console.log(JSON.stringify(r, null, 1)); process.exit(0) }
  // (all programs: the gap by why)
  const all = {}
  for (const {byWhy} of Object.values(r)) for (const [w, g] of Object.entries(byWhy)) all[w] = (all[w] ?? 0) + g
  console.log(`## Steady state, ki a run: helder-js and V8 held to each tier\n`)
  const has = V8S.filter(e => Object.values(r).some(p => p.kinds[e]))
  const total = k => k ? Object.values(k).reduce((s, v) => s + v, 0) : NaN
  console.log(`| program | helder | ${has.join(' | ')} |\n|---|---:|${has.map(() => '---:').join('|')}|`)
  for (const [program, {kinds}] of Object.entries(r)) {
    const h = total(kinds.helder)
    console.log(`| ${program} | ${ki(h)} | ${has.map(e => kinds[e] ? `${ki(total(kinds[e]))} (${(h / total(kinds[e])).toFixed(1)}×)` : '-').join(' | ')} |`)
  }
  console.log(`\n## Where helder-js's extra instructions go (all programs, ki a run, functions where it spends more than ${vs})\n`)
  console.log(`| why | ${Object.keys(r).join(' | ')} | total |\n|---|${Object.keys(r).map(() => '---:').join('|')}|---:|`)
  for (const [w, g] of Object.entries(all).sort((a, b) => b[1] - a[1]))
    console.log(`| ${w} | ${Object.values(r).map(p => ki(p.byWhy[w] ?? 0)).join(' | ')} | ${ki(g)} |`)
  for (const [program, {kinds, rows}] of Object.entries(r)) {
    console.log(`\n## ${program}: ki a run, steady state (runs ${SHORT} to ${LONG})\n`)
    const allKinds = [...new Set(Object.values(kinds).flatMap(k => Object.keys(k)))].sort()
    const engines = Object.keys(kinds)
    console.log(`| kind | ${engines.join(' | ')} |\n|---|${engines.map(() => '---:').join('|')}|`)
    for (const k of allKinds) console.log(`| ${k} | ${engines.map(e => ki(kinds[e][k] ?? 0)).join(' | ')} |`)
    console.log(`| **total** | ${engines.map(e => ki(Object.values(kinds[e]).reduce((s, v) => s + v, 0))).join(' | ')} |`)
    const others = V8S.filter(e => e != vs && kinds[e])
    console.log(`\n| function | line | ${vs} ki | tier | notes | ${others.map(e => e + ' ki').join(' | ')}${others.length ? ' | ' : ''}helder ki | interp ki (est.) | gap ki | why |\n|---|---:|---:|---|---|${others.map(() => '---:|').join('')}---:|---:|---:|---|`)
    for (const f of rows.slice(0, top))
      console.log(`| ${f.name} | ${f.line} | ${ki(f.v8)} | ${tierOf(f.e[vs])} | ${f.v8notes} | ${others.map(e => ki(f.tiers[e] ?? 0) + ' | ').join('')}${ki(f.helder)} | ${ki(f.e.helder?.interp ?? 0)} | ${ki(f.gap)} | ${f.why} |`)
  }
}
