// The shipped apps' release binaries held under a number of bytes, whatever
// their last size: `bun run test size apps`, or
//
//   node tests/size/apps.mjs [target]   (another target: its runtime objects in HXMC_RT_DIR)
//
// Built as released, without symbols. Where the bytes are: build with
// HXMC_SYMBOLS=1, then tests/size/syms.mjs's measure() on the binary.
import { spawnSync } from 'node:child_process'
import { mkdirSync, statSync } from 'node:fs'

// (the sizes of 2026-12-08 and 2%: lower them with the sizes; Linux's browser
// the size of 2026-12-09 and 1%, bless now, trim later)
const budgets = {
  browser: { 'macos-arm64': 22_560_000, 'macos-x86_64': 20_710_000, 'linux-x86_64': 23_600_000, 'windows-x86_64': 21_100_000 },
  headless: { 'macos-arm64': 19_860_000 }
}
const os = { darwin: 'macos', linux: 'linux', win32: 'windows' }[process.platform]
const target = process.argv[2] ?? `${os}-${process.arch === 'x64' ? 'x86_64' : process.arch}`
const env = { ...process.env }
delete env.HXMC_SYMBOLS
const fmt = n => n.toLocaleString('en-US')

mkdirSync('bin/size', { recursive: true })
for (const [app, limits] of Object.entries(budgets)) {
  const limit = limits[target]
  if (!limit) {
    console.log(`${app} / ${target}: no budget`)
    continue
  }
  const out = `bin/size/app-${app}-${target}${target.startsWith('windows-') ? '.exe' : ''}`
  const args = ['helder/tools/cli/run.mjs', 'build', `apps/${app}`, '--target', target, '-o', out]
  const built = spawnSync('node', args, { env, encoding: 'utf8' })
  if (built.status !== 0) {
    console.error(built.stdout + built.stderr)
    process.exit(1)
  }
  const bytes = statSync(out).size, ok = bytes <= limit
  console.log(`${app} / ${target}: ${fmt(bytes)} of ${fmt(limit)} bytes${ok ? '' : ', over budget'}`)
  if (!ok) process.exitCode = 1
}
