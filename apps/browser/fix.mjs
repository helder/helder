// Change Helder's last step (AGENTS.md, "Changing the browser you run"):
//   bun run browser:fix <folder the browser handed out>
// builds the browser from this checkout for this machine alone, opens the
// build once as the system would (macOS: open -n, its own profile under
// HELDER_HOME) on a test page that runs a script in a sandboxed content
// process, and fails if that never reports back or the browser ends. Then
// it writes the app and build.json into the folder, build.json last (a
// temporary name, renamed), so the browser never sees half a build.
import {execFileSync, spawn} from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import process from 'node:process'

const root = path.resolve(import.meta.dirname, '../..')
const mac = process.platform === 'darwin'
const windows = process.platform === 'win32'
const arg = process.argv[2]

function fail(message) {
  console.error(`browser:fix: ${message}`)
  process.exit(1)
}

if (!arg) fail('usage: bun run browser:fix <folder>')
if (!mac && !windows) fail('macOS and Windows only for now')
const named = /^helder-build-([0-9a-z]+)-[0-9a-f]{32}$/.exec(path.basename(arg))
if (!named || !fs.statSync(arg, {throwIfNoEntry: false})?.isDirectory())
  fail(`${arg}: not a build folder the browser handed out (helder-build-<commit>-<token>)`)
// (macOS' temporary folder is under a link: the processes' paths are the real one's)
const folder = fs.realpathSync(path.resolve(arg))

const git = (...args) =>
  execFileSync('git', args, {cwd: root, encoding: 'utf8'}).trim()
let base
try {
  base = git('rev-parse', '--verify', `${named[1]}^{commit}`)
} catch {
  fail(`commit ${named[1]} (what the browser runs) is not in this checkout: fetch it`)
}
const head = git('rev-parse', 'HEAD')
const info = {
  base,
  head,
  branch: git('rev-parse', '--abbrev-ref', 'HEAD'),
  changes: git('log', '--format=%s', `${base}..${head}`)
    .split('\n')
    .filter(Boolean),
  dirty: git('status', '--porcelain') !== '',
  baseTime: Number(git('show', '-s', '--format=%ct', base)),
  builtAt: ''
}

const label = JSON.parse(
  fs.readFileSync(path.join(root, 'apps/browser/helder.json'), 'utf8')
).name
const arch = os.arch() === 'arm64' ? 'arm64' : 'x86_64'
const target = mac ? `macos-${arch}` : `windows-${arch}`
const app = path.join(folder, mac ? `${label}.app` : `${label}.exe`)
const json = path.join(folder, 'build.json')

fs.rmSync(json, {force: true})
for (const f of fs.readdirSync(folder))
  if (f.endsWith('.app') || f.endsWith('.exe'))
    fs.rmSync(path.join(folder, f), {recursive: true, force: true})

console.log(`browser:fix: building ${target} from ${head.slice(0, 7)}`)
const cli = path.join(root, 'helder/tools/cli/run.mjs')
const build = ['build', 'apps/browser', '--target', target, '--bundle', '-o', app]
try {
  execFileSync(process.execPath, [cli, ...build], {cwd: root, stdio: 'inherit'})
} catch {
  fail('the build failed')
}

await check()

info.builtAt = new Date().toISOString()
const temp = path.join(folder, `.build.json.${process.pid}`)
fs.writeFileSync(temp, JSON.stringify(info, null, 2) + '\n')
fs.renameSync(temp, json)
console.log(`browser:fix: ready in ${folder}; the browser offers to restart into it`)

// The build opened once, on its own profile: a page whose script reports back
async function check() {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-fix-check-'))
  const log = path.join(home, 'browser.log')
  let reported = false
  const server = http.createServer((req, res) => {
    if (req.url === '/ok?42') reported = true
    res.setHeader('content-type', 'text/html')
    res.end(
      '<!doctype html><title>browser:fix</title><p>Checking this build.</p>' +
        "<script>fetch('/ok?' + 6 * 7)</script>"
    )
  })
  await new Promise(done => server.listen(0, '127.0.0.1', done))
  const page = `http://127.0.0.1:${server.address().port}/`
  const exe = mac ? path.join(app, 'Contents/MacOS/') : app
  const env = {...process.env, HELDER_HOME: home}
  if (mac)
    execFileSync('open', ['-n', '-g', '--env', `HELDER_HOME=${home}`,
      '--stdout', log, '--stderr', log, app, '--args', page])
  else
    spawn(app, [page], {env, detached: true, stdio: 'ignore'}).unref()

  const sleep = ms => new Promise(done => setTimeout(done, ms))
  let ok = false
  try {
    for (let i = 0; i < 90 && !reported; i++) {
      await sleep(1000)
      if (i > 10 && running(exe).length === 0) break
    }
    // (still there a moment later: the page did not take it down)
    if (reported) await sleep(3000)
    ok = reported && running(exe).length > 0
  } finally {
    for (const pid of running(exe))
      try {
        process.kill(pid)
      } catch {}
    server.close()
  }
  if (ok) return fs.rmSync(home, {recursive: true, force: true})
  const output = fs.existsSync(log) ? fs.readFileSync(log, 'utf8') : ''
  console.error(output.split('\n').slice(-40).join('\n'))
  fail(
    reported
      ? 'the build ended after loading the test page'
      : 'the build never loaded the test page: it crashed, or its content process did ' +
          `(its profile and log: ${home})`
  )
}

// The processes running from the build's own executable (a tab's too)
function running(exe) {
  if (mac)
    return execFileSync('ps', ['-axo', 'pid=,comm='], {encoding: 'utf8'})
      .split('\n')
      .map(line => line.trim().match(/^(\d+) (.*)$/))
      .filter(m => m && m[2].startsWith(exe))
      .map(m => Number(m[1]))
  const query = 'Get-Process | Where-Object Path -eq $env:EXE | % Id'
  return execFileSync('powershell', ['-NoProfile', '-Command', query], {
    encoding: 'utf8',
    env: {...process.env, EXE: exe}
  })
    .split('\n')
    .map(line => parseInt(line))
    .filter(pid => pid > 0)
}
