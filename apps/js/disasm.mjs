#!/usr/bin/env node
// The machine code of a --print-code trace, disassembled: each "machine"
// line's bytes assembled as data by clang and read back by objdump.
//
//   bin/helder-js --print-code=f script.js 2>&1 | node apps/js/disasm.mjs
//   node apps/js/disasm.mjs trace.jsonl
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const arch = process.arch == 'arm64' ? 'arm64' : 'x86_64'
const input = fs.readFileSync(process.argv[2] ?? 0, 'utf8')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-disasm-'))
try {
  for (const line of input.split('\n')) {
    if (!line.startsWith('{"ev":"code"')) continue
    const e = JSON.parse(line)
    if (!e.what.startsWith('machine') && !e.what.startsWith('slots')) continue
    const bytes = e.text.match(/../g).map(b => '0x' + b)
    const asm = path.join(dir, 'code.s'), obj = path.join(dir, 'code.o')
    const rows = []
    for (let i = 0; i < bytes.length; i += 16) rows.push('.byte ' + bytes.slice(i, i + 16).join(','))
    fs.writeFileSync(asm, `.text\n.globl _f\n_f:\n${rows.join("\n")}\n`)
    const cc = spawnSync('clang', ['-c', '-arch', arch, '-o', obj, asm], {encoding: 'utf8'})
    if (cc.status !== 0) throw new Error(cc.stderr)
    const od = spawnSync('objdump', ['-d', '--no-show-raw-insn', obj], {encoding: 'utf8'})
    const at = e.what.split('@')[1]
    console.log(`; ${e.fn} (${e.loc}), ${e.what.split('@')[0]}${at ? ' at 0x' + BigInt(at).toString(16) : ''}, ${bytes.length} bytes`)
    console.log(od.stdout.split('\n').slice(6).join('\n'))
  }
} finally {
  fs.rmSync(dir, {recursive: true, force: true})
}
