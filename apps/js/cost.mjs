#!/usr/bin/env node
// The static cost of a --print-code trace's machine code, without timing a
// run: each loop (a backward branch, its body from the target to the branch)
// is read by llvm-mca for its cycles per turn on an Apple core, next to what
// it holds: instructions, stack spills and reloads, register moves, int/float
// conversions and calls. The body is the whole address range, so the arms a
// turn skips count too: a measure to compare builds by, not a time.
//
//   bin/helder-js --print-code=f script.js 2>&1 | node apps/js/cost.mjs
//   node apps/js/cost.mjs trace.jsonl [--json]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const args = process.argv.slice(2)
const json = args.includes('--json')
const file = args.find(a => !a.startsWith('--'))
const input = fs.readFileSync(file ?? 0, 'utf8')
const mca = ['llvm-mca', '/opt/homebrew/opt/llvm@22/bin/llvm-mca', '/opt/homebrew/opt/llvm/bin/llvm-mca']
  .find(p => spawnSync(p, ['--version']).status === 0)
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-cost-'))

function disasm(hex) {
  const bytes = hex.match(/../g).map(b => '0x' + b)
  const rows = []
  for (let i = 0; i < bytes.length; i += 16) rows.push('.byte ' + bytes.slice(i, i + 16).join(','))
  const asm = path.join(dir, 'code.s'), obj = path.join(dir, 'code.o')
  fs.writeFileSync(asm, `.text\n${rows.join('\n')}\n`)
  const cc = spawnSync('clang', ['-c', '-arch', 'arm64', '-o', obj, asm], {encoding: 'utf8'})
  if (cc.status !== 0) throw new Error(cc.stderr)
  const od = spawnSync('objdump', ['-d', '--no-show-raw-insn', '--no-leading-addr', obj], {encoding: 'utf8'})
  const ins = []
  let at = 0
  for (const line of od.stdout.split('\n')) {
    const m = line.match(/^\s+([a-z][\w.]*)\s*(.*?)\s*(;.*)?$/)
    if (!m || line.endsWith(':')) continue
    ins.push({at, op: m[1], args: m[2]})
    at += 4
  }
  return ins
}

function target(i) {
  if (!/^(b|b\.\w+|cbn?z|tbn?z)$/.test(i.op)) return -1
  const m = i.args.match(/0x([0-9a-f]+)/)
  return m ? parseInt(m[1], 16) : -1
}

function cycles(body) {
  if (!mca) return null
  // (branches out of the body read as plain instructions: mca has no flow)
  const text = body.map(i => target(i) >= 0 ? 'nop' : `${i.op} ${i.args}`).join('\n')
  const r = spawnSync(mca, ['-mtriple=arm64-apple-macos', '-mcpu=apple-m1', '-iterations=100'],
    {input: text + '\n', encoding: 'utf8'})
  const m = r.stdout.match(/Block RThroughput:\s*([\d.]+)/)
  return m ? Number(m[1]) : null
}

function count(body) {
  const sp = i => /\[sp[,\]]/.test(i.args)
  return {
    ins: body.length,
    spills: body.filter(i => i.op.startsWith('st') && sp(i)).length,
    reloads: body.filter(i => i.op.startsWith('ld') && sp(i)).length,
    moves: body.filter(i => /^(mov|fmov)$/.test(i.op) && !/#|x16/.test(i.args)).length,
    converts: body.filter(i => /^(fcvtz[su]|[su]cvtf)$/.test(i.op)).length,
    calls: body.filter(i => /^(bl|blr)$/.test(i.op)).length
  }
}

const out = []
try {
  for (const line of input.split('\n')) {
    if (!line.startsWith('{"ev":"code"')) continue
    const e = JSON.parse(line)
    if (!e.what.startsWith('machine')) continue
    const ins = disasm(e.text)
    const back = new Map()
    for (const i of ins) {
      const t = target(i)
      if (t >= 0 && t <= i.at) back.set(t, [...back.get(t) ?? [], i.at])
    }
    // (a header has one or two edges back; more is a join many slow paths
    // return to, not a loop)
    const loops = [...back]
      .filter(([, to]) => to.length <= 2)
      .map(([from, to]) => ({from, to: Math.max(...to)}))
      // (innermost first: no other loop inside)
      .sort((a, b) => (a.to - a.from) - (b.to - b.from))
      .map(l => {
        const body = ins.filter(i => i.at >= l.from && i.at <= l.to)
        return {at: l.from, ...count(body), cycles: cycles(body)}
      })
    out.push({fn: e.fn, loc: e.loc, bytes: ins.length * 4, ...count(ins), loops})
  }
} finally {
  fs.rmSync(dir, {recursive: true, force: true})
}

if (json) console.log(JSON.stringify(out))
else for (const f of out) {
  console.log(`${f.fn} (${f.loc}): ${f.bytes} bytes, ${f.ins} ins, ${f.spills} spills, ${f.reloads} reloads, ${f.moves} moves, ${f.converts} converts, ${f.calls} calls`)
  for (const l of f.loops)
    console.log(`  loop @${l.at.toString(16)}: ${l.cycles ?? '?'} cycles/turn, ${l.ins} ins, ${l.spills}+${l.reloads} spill/reload, ${l.moves} moves, ${l.converts} converts, ${l.calls} calls`)
}
