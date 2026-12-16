#!/usr/bin/env node
// The machine code a build installs, hashed per piece, to check that a change of the backends
// (SsaX64, SsaA64, the stubs) leaves the code byte-identical: run it on the build before and after,
// then compare the two folders.
//
//   node apps/jit3/codehash.mjs <bin> <out dir> [--qemu=<sysroot>] [extra.js ...]
//   node apps/jit3/codehash.mjs --compare <dir a> <dir b>
//
// Each program of apps/jit2/test and apps/jit2/bench/programs (and the extra ones) runs with
// HELDER_CODE_HASH=1 (JitMem.printCodeHash: the code with the stubs' function addresses replaced by
// their index), ASLR off and every malloc an mmap (MALLOC_MMAP_THRESHOLD_=0), so that the heap
// addresses the code embeds do not move with the binary's size. --qemu runs an ARM64 build under
// qemu-aarch64 with that sysroot (-L). Programs that run for a time rather than a count of
// iterations (the V8 suites' drivers) compile differently each run: give fixed-count ones.
import {spawn} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const ROOT = path.resolve(import.meta.dirname, '../..')
const args = process.argv.slice(2)

if (args[0] === '--compare') {
  const [a, b] = args.slice(1)
  const names = [...new Set([...fs.readdirSync(a), ...fs.readdirSync(b)])].sort()
  let same = 0
  const differ = []
  for (const n of names) {
    const read = d => (fs.existsSync(path.join(d, n)) ? fs.readFileSync(path.join(d, n), 'utf8') : null)
    if (read(a) === read(b)) same++
    else differ.push(n)
  }
  console.log(`${same}/${names.length} programs install the same code` + (differ.length ? `; differ: ${differ.join(' ')}` : ''))
  process.exit(differ.length ? 1 : 0)
}

const qemu = args.find(a => a.startsWith('--qemu='))?.slice(7)
const [bin, out, ...extra] = args.filter(a => !a.startsWith('--'))
if (!bin || !out) {
  console.error('usage: codehash.mjs <bin> <out dir> [--qemu=<sysroot>] [extra.js ...] | --compare <a> <b>')
  process.exit(2)
}
fs.mkdirSync(out, {recursive: true})
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'codehash-'))
const programs = []
for (const dir of ['apps/jit2/test', 'apps/jit2/bench/programs'])
  for (const f of fs.readdirSync(path.join(ROOT, dir)).sort())
    if (f.endsWith('.js')) {
      let p = path.join(ROOT, dir, f)
      const src = fs.readFileSync(p, 'utf8')
      // (a count to fill in: the suite's, apps/jit2/bench/suite.mjs)
      if (src.includes('__N__')) fs.writeFileSync((p = path.join(tmp, f)), src.replaceAll('__N__', '10000'))
      programs.push([f, p])
    }
for (const e of extra) programs.push([path.basename(e), path.resolve(e)])

const run = ([name, file]) =>
  new Promise(done => {
    const cmd = qemu ? ['qemu-aarch64', '-L', qemu, path.resolve(bin), file] : [path.resolve(bin), file]
    const env = {...process.env, HELDER_CODE_HASH: '1', MALLOC_MMAP_THRESHOLD_: '0'}
    const p = spawn('setarch', ['-R', ...cmd], {cwd: ROOT, env, stdio: ['ignore', 'ignore', 'pipe']})
    let err = ''
    p.stderr.on('data', d => (err += d))
    const timer = setTimeout(() => p.kill(), 600_000)
    p.on('close', () => {
      clearTimeout(timer)
      const lines = err.split('\n').filter(l => l.startsWith('code '))
      fs.writeFileSync(path.join(out, name), lines.join('\n') + '\n')
      done(lines.length)
    })
  })

let pieces = 0
const queue = [...programs]
await Promise.all(
  Array.from({length: Math.max(1, os.availableParallelism())}, async () => {
    while (queue.length) {
      const n = await run(queue.shift())
      pieces += n
    }
  }),
)
fs.rmSync(tmp, {recursive: true})
console.log(`${programs.length} programs, ${pieces} pieces of code in ${out}`)
