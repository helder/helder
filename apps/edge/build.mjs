#!/usr/bin/env node
// Builds bin/helder-edge with hxmc for this machine (or --target=<os-arch>).
// Skipped when the binary is newer than every source it reads.
//
//   node apps/edge/build.mjs [--force] [--symbols] [--target=<os-arch>] [--out=<path>]
//
// --define=NAME: -D NAME
// --symbols (or HXMC_SYMBOLS=1): a symbolicated build for macOS `sample` and
// Instruments, as bin/helder-edge-sym.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'

export const ROOT = path.resolve(import.meta.dirname, '../..')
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

// hxmc's sources: HXMC_SRC, else the hxmc submodule where it is checked out
// (the JIT's work on hxmc, before upstream has it), else the npm package's
export function hxmcSource() {
  if (process.env.HXMC_SRC) return path.resolve(process.env.HXMC_SRC)
  const sub = path.join(ROOT, 'hxmc')
  if (fs.existsSync(path.join(sub, 'hxmc/src/hxmc/Mir.hx'))) return sub
  return path.join(ROOT, 'node_modules/@hxmc/source')
}

// the binary's path, built first if it is older than its sources
export function build({
  force = false,
  symbols = !!process.env.HXMC_SYMBOLS,
  target = null,
  out = null,
  quiet = false,
  defines = []
} = {}) {
  const hostOs = {darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux'
  const os = target ? target.split('-')[0] : hostOs
  const arch = target ? target.split('-')[1] : (process.arch === 'arm64' ? 'arm64' : 'x86_64')
  const suffix = target ? `-${target}` : ''
  const base = out
    ? path.resolve(out)
    : path.join(ROOT, symbols ? `bin/helder-edge-sym${suffix}` : `bin/helder-edge${suffix}`)
  const exe = os == 'windows' ? `${base}.exe` : base
  const hxmc = hxmcSource()
  const mir = fs.existsSync(path.join(hxmc, 'hxmc/src/hxmc/Mir.hx'))
  const sources = ['apps/edge/src', 'helder/js', 'helder/web', 'helder/core']
    .map(p => path.join(ROOT, p))
  if (mir && !hxmc.includes('node_modules')) sources.push(path.join(hxmc, 'hxmc/src/hxmc'))
  if (!force && fs.existsSync(exe) && fs.statSync(exe).mtimeMs >= newest(sources))
    return exe
  fs.mkdirSync(path.dirname(base), {recursive: true})
  const args = [
    '-D', 'hxmc.markup-braces',
    '-cp', ROOT,
    '-cp', path.join(HERE, 'src'),
    ...(mir ? ['-cp', path.join(hxmc, 'hxmc/src'), '-cp', path.join(hxmc, 'haxe/src')] : []),
    '-main', 'Edge',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', 'helder.eval',
    '-D', 'helder_eval_dump',
    '-D', `helder.os=${os}`,
    // (always named, the host's by default: hxmc then defines hxmc.arch, which leaves the other processor's JIT untyped)
    '-D', `hxmc.target=${target ?? `${os}-${arch}`}`,
    ...(os == 'linux' ? ['-D', 'hxmc.libc=glibc'] : []),
    ...defines.flatMap(d => ['-D', d]),
    '--custom-target', `hxmc=${base}`
  ]
  const t0 = Date.now()
  if (!quiet) process.stderr.write(`helder-edge: building ${path.relative(ROOT, exe)}\n`)
  const env = {...process.env, ...(symbols ? {HXMC_SYMBOLS: '1'} : {})}
  const haxe = path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs')
  const res = spawnSync(process.execPath, [haxe, ...args], {
    cwd: ROOT, encoding: 'utf8', env, maxBuffer: 1 << 26
  })
  if (res.status !== 0) {
    process.stderr.write((res.stdout || '') + (res.stderr || ''))
    throw new Error('helder-edge: build failed')
  }
  if (!quiet) process.stderr.write(`helder-edge: built in ${((Date.now() - t0) / 1000).toFixed(1)}s\n`)
  return exe
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const argv = process.argv.slice(2)
  const out = argv.find(a => a.startsWith('--out='))?.slice(6) ?? null
  const target = argv.find(a => a.startsWith('--target='))?.slice(9) ?? null
  try {
    console.log(build({
      force: argv.includes('--force'),
      symbols: argv.includes('--symbols') || !!process.env.HXMC_SYMBOLS,
      target,
      out,
      defines: argv.filter(a => a.startsWith('--define=')).map(a => a.slice(9))
    }))
  } catch (e) {
    console.error(e.message)
    process.exit(1)
  }
}
