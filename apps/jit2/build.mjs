#!/usr/bin/env node
// Builds bin/helder-jit2 (apps/jit2: the experimental JIT-first engine) with
// hxmc for this machine. Skipped when the binary is newer than its sources.
//
//   node apps/jit2/build.mjs [--force] [--define=NAME]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {hxmcSource, ROOT} from '../js/build.mjs'

const HERE = import.meta.dirname

function newest(dirs) {
  let max = 0
  const stack = [...dirs]
  while (stack.length) {
    const dir = stack.pop()
    if (!fs.existsSync(dir)) continue
    for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
      const p = path.join(dir, e.name)
      if (e.isDirectory()) stack.push(p)
      else if (e.name.endsWith('.hx')) max = Math.max(max, fs.statSync(p).mtimeMs)
    }
  }
  return max
}

// the reference engine: $NODE_BIN, else node 24 where installed, else node on the path
export const NODE = process.env.NODE_BIN || (fs.existsSync('/opt/node24/bin/node') ? '/opt/node24/bin/node' : 'node')
export const nodeVersion = () => spawnSync(NODE, ['--version'], {encoding: 'utf8'}).stdout.trim()

export function build({force = false, defines = [], out = null, quiet = false} = {}) {
  const exe = out ? path.resolve(out) : path.join(ROOT, 'bin/helder-jit2')
  const hxmc = hxmcSource()
  // (helder/js: the shared runtime pieces jit2 calls, e.g. helder.js.Numbers)
  const sources = [path.join(HERE, 'src'), path.join(ROOT, 'helder/js')]
  if (!hxmc.includes('node_modules')) sources.push(path.join(hxmc, 'hxmc/src/hxmc'))
  if (!force && fs.existsSync(exe) && fs.statSync(exe).mtimeMs >= newest(sources)) return exe
  fs.mkdirSync(path.dirname(exe), {recursive: true})
  // (hxmc's Gc.addRootRange, apps/jit2/hxmc-patches/0003: a roots area that
  // grows, scanned as far as used; else the fixed one on the shadow stack)
  const gc = [path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/hxmc-std/hxmc/rt/Gc.hx'), path.join(hxmc, 'hxmc/std/hxmc/rt/Gc.hx')]
  const present = gc.filter(f => fs.existsSync(f))
  const rootRange = present.length > 0 && present.every(f => fs.readFileSync(f, 'utf8').includes('function addRootRange'))
  const args = [
    ...(rootRange ? ['-D', 'jit2_root_range'] : []),
    '-D', 'hxmc.markup-braces',
    '-cp', ROOT,
    '-cp', path.join(HERE, 'src'),
    '-cp', path.join(hxmc, 'hxmc/src'),
    '-cp', path.join(hxmc, 'haxe/src'),
    '-main', 'Main',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', 'helder.eval',
    '-D', 'helder_eval_dump',
    '-D', 'helder.os=linux',
    '-D', 'hxmc.libc=glibc',
    ...defines.flatMap(d => ['-D', d]),
    '--custom-target', `hxmc=${exe}`
  ]
  const t0 = Date.now()
  const haxe = path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs')
  const res = spawnSync(process.execPath, [haxe, ...args], {cwd: ROOT, encoding: 'utf8', maxBuffer: 1 << 26})
  if (res.status !== 0) {
    process.stderr.write((res.stdout || '') + (res.stderr || ''))
    throw new Error('helder-jit2: build failed')
  }
  if (!quiet) process.stderr.write(`helder-jit2: built in ${((Date.now() - t0) / 1000).toFixed(1)}s\n`)
  return exe
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const argv = process.argv.slice(2)
  try {
    console.log(build({force: argv.includes('--force'), defines: argv.filter(a => a.startsWith('--define=')).map(a => a.slice(9))}))
  } catch (e) {
    console.error(e.message)
    process.exit(1)
  }
}
