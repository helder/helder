#!/usr/bin/env node
// Seeded programs run by bin/helder-js at every tier and by node: where the
// outputs differ, the program shrunk to the fewest statements that still
// differ, written to bin/js-fuzz/<seed>.js.
//
//   node apps/js/fuzz.mjs [--seed=N] [--count=N] [--helder=<flag>]
//   node apps/js/fuzz.mjs --print=N   (seed N's program)
//
// A program is a few functions of loops over numbers, objects of several
// shapes, arrays and strings, each called often enough to reach every tier
// and then with other types, to make compiled code bail; and methods without
// loops on an object's own state, which call each other and return results
// of every kind, with paths that run only at the end (`late`), after they
// compiled.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build, ROOT} from './build.mjs'

const MODES = [['--max-tier=0'], ['--max-tier=1'], [], ['--mir-sync', '--mir-budget=64']]

function rng(seed) {
  let s = seed >>> 0 || 1
  return n => {
    s ^= s << 13
    s ^= s >>> 17
    s ^= s << 5
    return (s >>> 0) % n
  }
}

// a program: functions whose bodies are trees of statements, so they shrink
function generate(seed) {
  const r = rng(seed)
  const pick = xs => xs[r(xs.length)]
  const nums = ['0', '1', '2', '3', '7', '-1', '0.5', '-0', '1e9', '2147483647', '-2147483648', '4294967295', '1.5e-7', '255']
  const shapes = ['{x: 1, y: 2}', '{y: 2, x: 1}', '{x: 1.5, y: -3, z: 0}', '{a: 0, x: 4, y: 5}', '{x: "s", y: 1}']
  function num(d) {
    if (d > 2) return pick(['s', 't', 'i', pick(nums)])
    switch (r(12)) {
      case 0: return pick(nums)
      case 1: return 'a[i & 7]'
      case 2: return 'o.x'
      case 3: return 'o.y'
      case 4: return `(${num(d + 1)} ${pick(['+', '-', '*', '/', '%'])} ${num(d + 1)})`
      case 5: return `(${num(d + 1)} ${pick(['&', '|', '^', '<<', '>>', '>>>'])} ${num(d + 1)})`
      case 6: return `Math.${pick(['floor', 'abs', 'sqrt', 'round', 'trunc'])}(${num(d + 1)})`
      case 7: return `(${num(d + 1)} ${pick(['<', '<=', '===', '!=='])} ${num(d + 1)} ? ${num(d + 1)} : ${num(d + 1)})`
      case 8: return `h(${num(d + 1)}, ${num(d + 1)})`
      case 9: return ms.length ? `m.f${r(ms.length)}(${num(d + 1)})` : 'str.length'
      case 10: return `(${pick(['q', 'o', 'o.n', 'str'])} ${pick(['===', '!=='])} ${pick(['q', 'o', 'null', 'undefined', '"ab"', 'a', 'o.n', '1'])} ? ${num(d + 1)} : ${num(d + 1)})`
      default: return pick(['s', 't', 'i'])
    }
  }
  function stmt(d) {
    switch (r(d > 1 ? 7 : 10)) {
      case 0: return `s ${pick(['=', '+=', '-=', '*='])} ${num(0)};`
      case 1: return `t = ${num(0)};`
      case 2: return `o.${pick(['x', 'y'])} = ${num(0)};`
      case 3: return `a[i & 7] = ${num(0)};`
      case 4: return `if (i % ${r(5) + 2} == 0) o = ${pick(shapes)};`
      case 5: return `str ${pick(['+=', '='])} ${pick(['i', '"ab"', 's', 'str.slice(1, 9)', 'String(t)'])};`
      case 6: return pick([`s = (s ${pick(['|', '&', '^'])} 0) + ${num(1)};`, `q = ${pick(['o', 'null', 'undefined', '{x: i}', 'a', 'str', 'i'])};`, `o.n = ${pick(['q', '{x: i}', '[i]', 'null', 'str', 'o'])};`,
        ms.length ? `${pick(['q = ', 't = ', 's += ', ''])}m.f${r(ms.length)}(${num(1)});` : 's += 1;'])
      case 7: return {head: `if (${num(1)} ${pick(['<', '>', '==='])} ${num(1)})`, body: block(d + 1)}
      case 8: return {head: `for (let j = 0; j < ${r(4) + 1}; j++)`, body: block(d + 1)}
      default: return {head: 'try', body: block(d + 1), tail: ' catch (e) { s = -s; }'}
    }
  }
  function block(d) {
    return Array.from({length: r(4) + 1}, () => stmt(d))
  }
  // methods: fK(v) on m, calling only fJ (J < K)
  const ms = []
  function mnum(k, d) {
    if (d > 2) return pick(['v', 'this.x', 'this.n', pick(nums)])
    switch (r(8)) {
      case 0: return pick(nums)
      case 1: return `(${mnum(k, d + 1)} ${pick(['+', '-', '*', '%'])} ${mnum(k, d + 1)})`
      case 2: return k && d == 0 ? `this.f${r(k)}(${mnum(k, d + 1)})` : 'v'
      case 3: return `(${mnum(k, d + 1)} ${pick(['|', '&', '>>'])} ${r(9)})`
      default: return pick(['v', 'this.x', 'this.y', 'this.n'])
    }
  }
  function mret(k) {
    switch (r(8)) {
      case 0: return `'r' + this.n`
      case 1: return pick(['undefined', 'null', 'this', 'v'])
      case 2: case 3: return k ? `this.f${r(k)}(${mnum(k, 1)})` : 'this.n'
      default: return mnum(k, 0)
    }
  }
  function mstmt(k) {
    switch (r(7)) {
      case 0: return `this.x = ${mnum(k, 0)};`
      case 1: return `this.y ${pick(['+=', '-=', '='])} ${mnum(k, 0)};`
      case 2: return `this.n = ${pick(['this.n + 1', '(this.n + 1) % 1000', '(this.n * 7 + 3) % 977', 'this.n + 0.5'])};`
      case 3: return `if (late) { this.${pick(['x', 'y', 'z'])} = ${mnum(k, 0)}; }`
      case 4: return `if (${mnum(k, 1)} ${pick(['<', '===', '>'])} ${mnum(k, 1)}) return ${mret(k)};`
      case 5: return `if (late) return ${mret(k)};`
      default: return `${k ? `this.f${r(k)}(${mnum(k, 1)})` : 'this.n++'};`
    }
  }
  for (let k = 0, n = r(5); k < n; k++) ms.push([...Array.from({length: r(4) + 1}, () => mstmt(k)), r(4) ? `return ${mret(k)};` : ''])
  const fns = Array.from({length: r(3) + 1}, () => ({
    loop: r(4) + 1,
    body: block(0)
  }))
  const calls = r(2) ? 200 : 40
  const odd = pick(['[1, 2, "x", 4, 5, 6, 7, 8]', '[1.5, 2, 3, 4, 5, 6, 7, 8]', '{length: 8}', '[1, 2, 3, , 5, 6, 7, 8]', '[{}, null, 3, 4, 5, 6, 7, 8]'])
  return {fns, calls, odd, ms, strict: r(2) == 0}
}

function text(p) {
  const lines = [...(p.strict ? ["'use strict';"] : []), 'function h(x, y) { return x * 2 - y; }', 'let late = false;',
    'function M() { this.x = 1; this.y = 2; this.n = 0; }']
  p.ms.forEach((b, k) => lines.push(`M.prototype.f${k} = function (v) { ${b.join(' ')} };`))
  lines.push('const m = new M();')
  const body = (stmts, ind) => stmts.flatMap(s => typeof s == 'string'
    ? [ind + s]
    : [ind + s.head + ' {', ...body(s.body, ind + '  '), ind + '}' + (s.tail ?? '')])
  p.fns.forEach((f, n) => {
    lines.push(`function f${n}(a, o) {`)
    lines.push('  let s = 0, t = 1, str = "", q = null;')
    lines.push(`  for (let i = 0; i < a.length * ${f.loop}; i++) {`)
    lines.push(...body(f.body, '    '))
    lines.push('  }')
    lines.push('  return [s, t, str.length, str.slice(0, 8), o.x, o.y].join(" ");')
    lines.push('}')
  })
  lines.push('const out = [];')
  p.fns.forEach((_, n) => {
    lines.push(`for (let k = 0; k < ${p.calls}; k++) {`)
    lines.push(`  late = k >= ${p.calls - 3};`)
    lines.push(`  const r = f${n}(k < ${p.calls - 3} ? [1, 2, 3, 4, 5, 6, 7, 8] : ${p.odd}, k & 1 ? {x: 1, y: 2} : {y: k, x: 3});`)
    lines.push(`  if (k % 37 == 0 || k >= ${p.calls - 3}) out.push(r);`)
    lines.push('}')
  })
  lines.push('out.push([m.x, m.y, m.n, m.z].join(" "));')
  lines.push('console.log(out.join("\\n"));')
  return lines.join('\n') + '\n'
}

function run(cmd, args, file) {
  const res = spawnSync(cmd, [...args, file], {encoding: 'utf8', timeout: 20000})
  return {out: res.stdout ?? '', err: res.stderr ?? '', code: res.status}
}

// the modes whose output differs from node's
function differs(exe, extra, file) {
  const ref = run(process.execPath, [], file)
  if (ref.code !== 0) return null
  const bad = MODES.map(m => [m, run(exe, [...extra, ...m], file)])
    .filter(([, r]) => r.out !== ref.out || r.code !== 0)
  return bad.length ? {ref, bad} : null
}

// every statement, by its path in the tree
function paths(stmts, at = []) {
  return stmts.flatMap((s, i) => [[...at, i], ...(typeof s == 'string' ? [] : paths(s.body, [...at, i, 'body']))])
}

function without(p, n, path) {
  const fns = structuredClone(p.fns)
  let list = fns[n].body
  for (let i = 0; i < path.length - 1; i++) list = list[path[i]]
  list.splice(path[path.length - 1], 1)
  return {...p, fns}
}

function shrink(p, still) {
  for (let changed = true; changed;) {
    changed = false
    for (let n = p.fns.length - 1; n >= 0 && p.fns.length > 1; n--) {
      const q = {...p, fns: p.fns.filter((_, k) => k != n)}
      if (still(q)) {
        p = q
        changed = true
      }
    }
    for (let n = 0; n < p.fns.length; n++) {
      for (const path of paths(p.fns[n].body).reverse()) {
        const q = without(p, n, path)
        if (q.fns[n].body.length && still(q)) {
          p = q
          changed = true
          break
        }
      }
    }
  }
  return p
}

function main() {
  const argv = process.argv.slice(2)
  const arg = (k, d) => Number(argv.find(a => a.startsWith(`--${k}=`))?.split('=')[1] ?? d)
  const seed0 = arg('seed', Date.now() % 1e6)
  const count = arg('count', 100)
  const extra = argv.filter(a => a.startsWith('--helder=')).map(a => a.slice(9))
  if (argv.some(a => a.startsWith('--print='))) return process.stdout.write(text(generate(arg('print'))))
  const exe = build()
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-fuzz-'))
  const dir = path.join(ROOT, 'bin/js-fuzz')
  let found = 0
  try {
    for (let seed = seed0; seed < seed0 + count; seed++) {
      const p = generate(seed)
      const file = path.join(tmp, `${seed}.js`)
      fs.writeFileSync(file, text(p))
      const d = differs(exe, extra, file)
      if (!d) continue
      found++
      const modes = d.bad.map(([m]) => m.join(' ') || 'default').join(', ')
      const still = q => {
        fs.writeFileSync(file, text(q))
        return differs(exe, extra, file) != null
      }
      const small = shrink(p, still)
      fs.mkdirSync(dir, {recursive: true})
      const out = path.join(dir, `${seed}.js`)
      fs.writeFileSync(out, text(small))
      const e = differs(exe, extra, out)
      console.log(`seed ${seed}: differs (${modes}); shrunk: ${path.relative(ROOT, out)}`)
      if (e) for (const [m, r] of e.bad) {
        console.log(`  ${m.join(' ') || 'default'}: ${JSON.stringify(r.out.slice(0, 200))}${r.code ? ` exit ${r.code}: ${r.err.trim().split('\n')[0]}` : ''}`)
      }
      if (e) console.log(`  node: ${JSON.stringify(e.ref.out.slice(0, 200))}`)
    }
  } finally {
    fs.rmSync(tmp, {recursive: true, force: true})
  }
  console.log(`${count} programs from seed ${seed0}: ${found} differ`)
  process.exit(found ? 1 : 0)
}

main()
