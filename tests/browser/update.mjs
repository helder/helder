// A release updates itself before it is published (release-browser.yml):
//   node tests/browser/update.mjs <the macOS zip or the Windows exe>
// started with --update, it is told of a newer one (itself again), has to
// put that in its own place, end, and be running again from there.
import {execFileSync, spawn} from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import process from 'node:process'

const mac = process.platform === 'darwin'
const file = path.resolve(process.argv[2])
const bytes = fs.readFileSync(file)
const name = path.basename(file)
const temp = fs.realpathSync.native(os.tmpdir())
const dir = fs.mkdtempSync(path.join(temp, 'helder-update-'))

const server = http.createServer((req, res) => {
  console.log('asked for', req.url)
  if (req.url === '/' + name) return res.end(bytes)
  const url = `http://127.0.0.1:${server.address().port}/${name}`
  const sha256 = crypto.createHash('sha256').update(bytes).digest('hex')
  const ours = {url, sha256}
  const assets = {'darwin-arm64': ours, 'darwin-x64': ours, 'win32-x64': ours}
  res.end(JSON.stringify({version: 'test', sha: 'newer00', assets}))
})
await new Promise(done => server.listen(0, '127.0.0.1', done))

let exe = path.join(dir, 'Helder Browser.exe')
if (mac) {
  execFileSync('ditto', ['-xk', file, dir])
  exe = path.join(dir, 'Helder Browser.app/Contents/MacOS/browser')
} else fs.copyFileSync(file, exe)

const inode = () =>
  fs.statSync(exe, {bigint: true, throwIfNoEntry: false})?.ino
const before = inode()
const first = spawn(exe, ['--update'], {
  stdio: 'inherit',
  env: {
    ...process.env,
    HELDER_UPDATE_URL: `http://127.0.0.1:${server.address().port}/latest.json`
  }
})

// The processes running from the program's own path
function running() {
  const query = 'Get-Process | Where-Object Path -eq $env:EXE | % Id'
  const list = mac
    ? execFileSync('ps', ['-axo', 'pid=,command='], {encoding: 'utf8'})
        .split('\n')
        .filter(line => line.includes(exe))
    : execFileSync('powershell', ['-NoProfile', '-Command', query], {
        encoding: 'utf8',
        env: {...process.env, EXE: exe}
      }).split('\n')
  return list.map(line => parseInt(line)).filter(pid => pid > 0)
}

const sleep = ms => new Promise(done => setTimeout(done, ms))
const updated = () =>
  first.exitCode !== null &&
  inode() !== undefined &&
  inode() !== before &&
  running().length > 0
for (let i = 0; i < 60 && !updated(); i++) await sleep(1000)
// (still there a little later: it did not start only to fail)
await sleep(5000)
const ok = updated()
console.log({ended: first.exitCode, before, now: inode(), running: running()})
for (const pid of running())
  try {
    process.kill(pid)
  } catch {}
console.log(ok ? 'PASS: it updated itself' : 'FAIL: it did not update itself')
process.exit(ok ? 0 : 1)
