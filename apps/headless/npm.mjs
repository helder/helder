// @helder.build/headless's packages:
//   node apps/headless/npm.mjs <version> [<os>-<cpu> ...]
// the main package and those platforms' (all of them by default), built by
// hxmc from any host, packed into bin/npm-headless/*.tgz
import {execFileSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import process from 'node:process'
import {fileURLToPath} from 'node:url'

const here = path.dirname(fileURLToPath(import.meta.url))
const root = path.resolve(here, '../..')
const out = path.join(root, 'bin/npm-headless')
const targets = {
  'darwin-arm64': 'macos-arm64',
  'darwin-x64': 'macos-x86_64',
  'linux-x64': 'linux-x86_64',
  'linux-arm64': 'linux-arm64',
  'win32-x64': 'windows-x86_64'
}
const read = file => JSON.parse(fs.readFileSync(file, 'utf8'))
const shell = process.platform === 'win32'
const npm = (...args) =>
  execFileSync('npm', args, {cwd: root, encoding: 'utf8', shell}).trim()

const [version, ...rest] = process.argv.slice(2)
if (!version) throw new Error('npm.mjs: no version')
const platforms = rest.length > 0 ? rest : Object.keys(targets)
for (const p of platforms)
  if (!targets[p]) throw new Error(`npm.mjs: no platform ${p}`)

const pkg = read(path.join(here, 'package.json'))
const hxmc = read(path.join(root, 'node_modules/@hxmc/cli/package.json'))

// The target's runtime objects and their licenses
function runtime(p) {
  const dir = path.join(out, 'rt', `${p}-${hxmc.version}`)
  if (fs.existsSync(path.join(dir, 'package.json'))) return dir
  fs.mkdirSync(dir, {recursive: true})
  const spec = `@hxmc/${p}@${hxmc.version}`
  const tgz = npm('pack', spec, '--silent', '--pack-destination', dir)
    .split('\n')
    .pop()
  execFileSync('tar', ['xzf', tgz, '--strip-components=1'], {cwd: dir})
  fs.rmSync(path.join(dir, tgz))
  return dir
}

function stage(name, manifest) {
  const dir = path.join(out, name)
  fs.rmSync(dir, {recursive: true, force: true})
  fs.mkdirSync(dir, {recursive: true})
  const text = JSON.stringify(manifest, null, 2) + '\n'
  fs.writeFileSync(path.join(dir, 'package.json'), text)
  fs.copyFileSync(path.join(root, 'LICENSE'), path.join(dir, 'LICENSE'))
  return dir
}

function pack(dir) {
  console.log(npm('pack', dir, '--silent', '--pack-destination', out))
}

const repository = {
  type: 'git',
  url: 'git+https://github.com/helder/helder.git',
  directory: 'apps/headless'
}

fs.mkdirSync(out, {recursive: true})
for (const f of fs.readdirSync(out))
  if (f.endsWith('.tgz')) fs.rmSync(path.join(out, f))

for (const p of platforms) {
  const [os, cpu] = p.split('-')
  const name = `@helder.build/headless-${p}`
  const dir = stage(p, {
    name,
    version,
    description: `@helder.build/headless's binary for ${p}`,
    license: 'MIT',
    homepage: pkg.homepage,
    repository,
    os: [os],
    cpu: [cpu],
    libc: os === 'linux' ? ['glibc'] : undefined,
    files: ['bin/', 'LICENSE*']
  })
  const rt = runtime(p)
  for (const f of ['LICENSE.libuv', 'LICENSE.mbedtls'])
    fs.copyFileSync(path.join(rt, f), path.join(dir, f))
  fs.writeFileSync(
    path.join(dir, 'README.md'),
    `# ${name}\n\nThe ${p} binary of \`@helder.build/headless\`, which installs it.\n`
  )
  if (os === 'linux')
    fs.copyFileSync(
      path.join(root, 'helder/engine/text/fonts/Inter-OFL.txt'),
      path.join(dir, 'LICENSE.inter')
    )
  const exe = os === 'win32' ? 'helder-headless.exe' : 'helder-headless'
  const bin = path.join(dir, 'bin', exe)
  fs.mkdirSync(path.dirname(bin))
  execFileSync(
    process.execPath,
    ['helder/tools/cli/run.mjs', 'build', 'apps/headless']
      .concat(['--target', targets[p], '-o', bin]),
    {cwd: root, stdio: 'inherit', env: {...process.env, HXMC_RT_DIR: rt}}
  )
  fs.chmodSync(bin, 0o755)
  pack(dir)
}

const optional = Object.keys(targets).map(p => [
  `@helder.build/headless-${p}`,
  version
])
const main = stage('headless', {
  ...pkg,
  version,
  repository,
  scripts: undefined,
  optionalDependencies: Object.fromEntries(optional)
})
for (const f of pkg.files) fs.copyFileSync(path.join(here, f), path.join(main, f))
pack(main)
