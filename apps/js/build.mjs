#!/usr/bin/env node
// Builds bin/helder-js with hxmc for this machine, MirJit included where
// hxmc's sources are (node_modules/@hxmc/source, or HXMC_SRC: a checkout of
// hxmc). Skipped when the binary is newer than every source it reads.
//
//   node apps/js/build.mjs [--force] [--symbols] [--out=<path>]
//
// --define=NAME: -D NAME (e.g. helder_op_counts, jitdb's interpreter counts)
// --symbols (or HXMC_SYMBOLS=1): a symbolicated build for macOS `sample` and
// Instruments, as bin/helder-js-sym.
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
  out = null,
  quiet = false,
  defines = []
} = {}) {
  const os = {darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux'
  const base = out
    ? path.resolve(out)
    : path.join(ROOT, symbols ? 'bin/helder-js-sym' : 'bin/helder-js')
  const exe = os == 'windows' ? `${base}.exe` : base
  const hxmc = hxmcSource()
  const mir = fs.existsSync(path.join(hxmc, 'hxmc/src/hxmc/Mir.hx'))
  const sources = ['apps/js/src', 'helder/js', 'helder/web', 'helder/core']
    .map(p => path.join(ROOT, p))
  // (a checkout's compiler sources, edited between builds)
  if (mir && !hxmc.includes('node_modules')) sources.push(path.join(hxmc, 'hxmc/src/hxmc'))
  if (!force && fs.existsSync(exe) && fs.statSync(exe).mtimeMs >= newest(sources))
    return exe
  fs.mkdirSync(path.dirname(base), {recursive: true})
  const args = [
    '-D', 'hxmc.markup-braces',
    '-cp', ROOT,
    '-cp', path.join(HERE, 'src'),
    ...(mir ? [
      '-cp', path.join(hxmc, 'hxmc/src'),
      '-cp', path.join(hxmc, 'haxe/src'),
      '-D', 'helder.mir_jit'
    ] : []),
    '-main', 'Js',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', 'helder.eval',
    // (op names for --print-code and --trace-deopt; the tiers' trace hooks)
    '-D', 'helder_eval_dump',
    '-D', 'helder.jit_trace',
    '-D', `helder.os=${os}`,
    ...(os == 'linux' ? ['-D', 'hxmc.libc=glibc'] : []),
    ...defines.flatMap(d => ['-D', d]),
    '--custom-target', `hxmc=${base}`
  ]
  const t0 = Date.now()
  if (!quiet) process.stderr.write(`helder-js: building ${path.relative(ROOT, exe)}${mir ? '' : ' (no MirJit: no hxmc sources)'}\n`)
  const env = {...process.env, ...(symbols ? {HXMC_SYMBOLS: '1'} : {})}
  // (HXMC_TOOL: the compiler a checkout built, bin/hxmc/hxmc, with that checkout's std and runtime: a
  // branch's compiler before a nightly has it; else the npm package's)
  const tool = process.env.HXMC_TOOL ? path.resolve(process.env.HXMC_TOOL) : null
  let cmd = [process.execPath, path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs')]
  if (tool) {
    const src = path.resolve(path.dirname(tool), '../..')
    cmd = [tool]
    Object.assign(env, {HAXE_STD_PATH: path.join(src, 'haxe/upstream/std'), HXMC_STD: path.join(src, 'bin/hxmc/std'),
      HXMC_RT_DIR: path.join(src, 'bin/hxmc/rt')})
  }
  const res = spawnSync(cmd[0], [...cmd.slice(1), ...args], {
    cwd: ROOT, encoding: 'utf8', env, maxBuffer: 1 << 26
  })
  if (res.status !== 0) {
    process.stderr.write((res.stdout || '') + (res.stderr || ''))
    throw new Error('helder-js: build failed')
  }
  if (!quiet) process.stderr.write(`helder-js: built in ${((Date.now() - t0) / 1000).toFixed(1)}s\n`)
  return exe
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const argv = process.argv.slice(2)
  const out = argv.find(a => a.startsWith('--out='))?.slice(6) ?? null
  try {
    console.log(build({
      force: argv.includes('--force'),
      symbols: argv.includes('--symbols') || !!process.env.HXMC_SYMBOLS,
      out,
      defines: argv.filter(a => a.startsWith('--define=')).map(a => a.slice(9))
    }))
  } catch (e) {
    console.error(e.message)
    process.exit(1)
  }
}
