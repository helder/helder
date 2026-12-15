#!/usr/bin/env node
// Builds bin/helder-jit3 with hxmc for this machine.
//
//   node apps/jit3/build.mjs [--force] [--symbols] [--define=NAME]
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {hxmcSource, ROOT} from '../vlam/build.mjs'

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

export const NODE = process.env.NODE_BIN || (fs.existsSync('/opt/node24/bin/node') ? '/opt/node24/bin/node' : 'node')
export const nodeVersion = () => spawnSync(NODE, ['--version'], {encoding: 'utf8'}).stdout.trim()

export function build({force = false, symbols = !!process.env.HXMC_SYMBOLS, defines = [], out = null, quiet = false, target = null} = {}) {
  const os = target
    ? (target.startsWith('macos') ? 'macos' : target.startsWith('windows') ? 'windows' : 'linux')
    : ({darwin: 'macos', win32: 'windows'}[process.platform] ?? 'linux')
  const arch = target
    ? (target.includes('arm64') || target.includes('aarch64') ? 'arm64' : 'x86_64')
    : (process.arch === 'arm64' ? 'arm64' : 'x86_64')
  const base = out ? path.resolve(out) : path.join(ROOT, symbols ? 'bin/helder-jit3-sym' : (target ? `bin/helder-jit3-${target}` : 'bin/helder-jit3'))
  const exe = os == 'windows' ? `${base}.exe` : base
  const hxmc = hxmcSource()
  const sources = [path.join(HERE, 'src'), path.join(ROOT, 'helder/js')]
  if (!hxmc.includes('node_modules')) sources.push(path.join(hxmc, 'hxmc/src/hxmc'))
  if (!force && fs.existsSync(exe) && fs.statSync(exe).mtimeMs >= newest(sources)) return exe
  fs.mkdirSync(path.dirname(exe), {recursive: true})
  const allDefines = [...defines]
  if (target && !allDefines.some(d => d.startsWith('hxmc.target='))) allDefines.push(`hxmc.target=${target}`)
  const archDefine = arch === 'arm64' ? 'helder_jit_arm64' : 'helder_jit_x64'
  if (!allDefines.includes('helder_jit_arm64') && !allDefines.includes('helder_jit_x64')) allDefines.push(archDefine)
  const args = [
    '-D', 'hxmc.markup-braces',
    '-cp', ROOT,
    '-cp', path.join(HERE, 'src'),
    '-cp', path.join(hxmc, 'hxmc/src'),
    '-cp', path.join(hxmc, 'haxe/src'),
    '-main', 'Main',
    '-dce', 'full',
    '-D', 'helder.release',
    '-D', 'helder.eval',
    '-D', 'helder_jit3',
    '-D', `helder.os=${os}`,
    ...(os == 'linux' && !allDefines.some(d => d.startsWith('hxmc.libc=')) ? ['-D', 'hxmc.libc=glibc'] : []),
    ...allDefines.flatMap(d => ['-D', d]),
    '--custom-target', `hxmc=${base}`
  ]
  const t0 = Date.now()
  // A checkout of the hxmc submodule built (`make -C hxmc hxmc` or `hxmc/bin/port/haxe`): its compiler
  // matches jit3's sources (@:hxmc.fast callbacks without a GC-region wrapper), else npm's.
  const tool = path.join(ROOT, 'hxmc/bin/hxmc/hxmc')
  const localPort = path.join(ROOT, 'hxmc/bin/port/haxe')
  const useTool = !process.env.HXMC_USE_NPM && fs.existsSync(tool)
  const usePort = !process.env.HXMC_USE_NPM && !useTool && fs.existsSync(localPort)
  const upstreamStd = path.join(ROOT, 'hxmc/haxe/upstream/std')
  const npmStd = path.join(ROOT, 'node_modules/@hxmc/cli/haxe/upstream/std')
  const env = {
    ...process.env,
    ...(symbols ? {HXMC_SYMBOLS: '1'} : {}),
    ...((useTool || usePort) ? {
      HAXE_STD_PATH: process.env.HAXE_STD_PATH || (fs.existsSync(upstreamStd) ? upstreamStd : npmStd),
      HXMC_RT_DIR: process.env.HXMC_RT_DIR || path.join(ROOT, 'hxmc/bin/hxmc/rt')
    } : {})
  }
  const res = useTool
    ? spawnSync(tool, [base, ...args.slice(0, -2), '-cp', path.join(ROOT, 'hxmc/bin/hxmc/std'), '--custom-target', 'hxmc'],
      {cwd: ROOT, encoding: 'utf8', env, maxBuffer: 1 << 26})
    : usePort
      ? spawnSync(localPort, ['-cp', path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/hxmc-std'), ...args],
        {cwd: ROOT, encoding: 'utf8', env, maxBuffer: 1 << 26})
      : spawnSync(process.execPath, [path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs'), ...args], {cwd: ROOT, encoding: 'utf8', env, maxBuffer: 1 << 26})
  if (res.status !== 0) {
    process.stderr.write((res.stdout || '') + (res.stderr || ''))
    throw new Error('helder-jit3: build failed')
  }
  if (!quiet) process.stderr.write(`helder-jit3: built in ${((Date.now() - t0) / 1000).toFixed(2)}s\n`)
  return exe
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const argv = process.argv.slice(2)
  const targetArg = argv.find(a => a.startsWith('--target='))?.slice(9) ?? null
  try {
    console.log(build({
      force: argv.includes('--force'),
      symbols: argv.includes('--symbols') || !!process.env.HXMC_SYMBOLS,
      defines: argv.filter(a => a.startsWith('--define=')).map(a => a.slice(9)),
      target: targetArg
    }))
  } catch (e) {
    console.error(e.message)
    process.exit(1)
  }
}
