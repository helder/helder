#!/usr/bin/env node
// Disassemble --print-opt-code output from helder-jit3 via llvm-objdump / objdump.
// Usage: node apps/jit3/disasm.mjs [--bin=bin/helder-jit3] [--last] <filter> <script.js>
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const args = process.argv.slice(2)
let bin = 'bin/helder-jit3'
let onlyLast = false
const pos = []
for (const a of args) {
  if (a.startsWith('--bin=')) bin = a.slice(6)
  else if (a === '--last') onlyLast = true
  else pos.push(a)
}
if (pos.length < 2) {
  console.error('usage: node apps/jit3/disasm.mjs [--bin=path] [--last] <filter> <script.js>')
  process.exit(2)
}
const [filter, script] = pos
const r = spawnSync(bin, [`--print-opt-code=${filter}`, script], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
const lines = (r.stderr || '').split('\n')

const entries = []
let cur = null
for (const l of lines) {
  if (l.startsWith('[opt-code] ')) {
    cur = {hdr: l, blocks: new Map(), hex: ''}
    entries.push(cur)
  } else if (cur && l.startsWith('[opt-blocks]')) {
    for (const m of l.matchAll(/B(\d+):0x([0-9a-f]+)/g)) {
      const off = parseInt(m[2], 16)
      if (!cur.blocks.has(off)) cur.blocks.set(off, [])
      cur.blocks.get(off).push(`B${m[1]}`)
    }
  } else if (cur && l.startsWith('[opt-hex] ')) {
    cur.hex = l.slice('[opt-hex] '.length).trim()
  }
}

const list = onlyLast && entries.length ? [entries[entries.length - 1]] : entries
const tmp = path.join(os.tmpdir(), `jit3_dis_${process.pid}.bin`)
for (const e of list) {
  console.log('\n' + '='.repeat(76))
  console.log(e.hdr)
  const isX64 = e.hdr.includes('arch=x64')
  const fastM = e.hdr.match(/fastOff=(-?\d+)/)
  const fastOff = fastM ? parseInt(fastM[1], 10) : -1
  fs.writeFileSync(tmp, Buffer.from(e.hex, 'hex'))
  const tmpO = tmp + '.o'
  const arch = isX64 ? 'x86_64' : 'arm64'
  let d
  if (process.platform === 'darwin') {
    const asmSrc = `.text\n.incbin "${tmp}"\n`
    spawnSync('xcrun', ['clang', '-x', 'assembler', '-target', `${arch}-apple-macos`, '-c', '-o', tmpO, '-'], {input: asmSrc, encoding: 'utf8'})
    d = spawnSync('xcrun', ['objdump', '-d', tmpO], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
    try { fs.unlinkSync(tmpO) } catch {}
  } else {
    d = spawnSync('objdump', ['-D', '-b', 'binary', '-m', isX64 ? 'i386:x86-64' : 'aarch64', tmp], {encoding: 'utf8', maxBuffer: 64 * 1024 * 1024})
  }
  for (const dl of (d.stdout || '').split('\n')) {
    const om = dl.match(/^\s*([0-9a-f]+):/)
    if (om) {
      const off = parseInt(om[1], 16)
      if (off === fastOff) console.log(`  --- FAST_ENTRY (0x${off.toString(16)}) ---`)
      const bs = e.blocks.get(off)
      if (bs) console.log(`  --- ${bs.join(',')} (0x${off.toString(16)}) ---`)
      console.log(dl)
    }
  }
}
try { fs.unlinkSync(tmp) } catch {}
