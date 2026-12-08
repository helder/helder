import {spawn, spawnSync} from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

// Khronos' WebGL conformance suite in apps/browser's content process, its
// counts in bin/webgl-report/summary.json:
//
//   node tests/webgl/run.mjs [--skip-build] [--jobs=n] [--version=1|2]
//     [part of a page's path]...

const REVISION = '39443210f7f81db4773eb104facadfb85d05dfa4'
const VERSIONS = [
  {version: 1, release: '1.0.4', list: 'conformance/00_test_list.txt'},
  {version: 2, release: '2.0.1', list: 'conformance2/00_test_list.txt'}
]
const LIMIT = 40_000
const MIME = {
  '.css': 'text/css',
  '.gif': 'image/gif',
  '.html': 'text/html',
  '.jpg': 'image/jpeg',
  '.js': 'text/javascript',
  '.json': 'application/json',
  '.mp4': 'video/mp4',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.webm': 'video/webm',
  '.webp': 'image/webp'
}

const root = path.resolve(import.meta.dirname, '../..')
const checkout = path.join(root, 'bin/webgl')
const suite = path.join(checkout, 'sdk/tests')
const out = path.join(root, 'bin/webgl-report')
const exe = process.platform === 'win32' ? '.exe' : ''
const browser = path.join(root, 'bin/browser-probe' + exe)

const args = process.argv.slice(2)
const option = name =>
  args.find(arg => arg.startsWith(`--${name}=`))?.slice(name.length + 3)
const only = args.filter(arg => !arg.startsWith('--'))
const jobs = Number(option('jobs') ?? Math.min(os.availableParallelism(), 6))
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

function sh(command, ...args) {
  const run = spawnSync(command, args, {cwd: root, stdio: 'inherit'})
  if (run.status !== 0) throw new Error(`${command} ${args[0]} failed`)
}

function fetchSuite() {
  const git = (...args) => sh('git', '-C', checkout, ...args)
  if (!fs.existsSync(checkout)) {
    fs.mkdirSync(checkout, {recursive: true})
    git('init', '-q')
    const left = ['!/sdk/tests/deqp/', '!/sdk/tests/closure-library/']
    git('sparse-checkout', 'set', '--no-cone', '/sdk/tests/', ...left)
    git('remote', 'add', 'origin', 'https://github.com/KhronosGroup/WebGL.git')
  }
  const head = path.join(checkout, '.git/HEAD')
  if (fs.readFileSync(head, 'utf8').trim() === REVISION) return
  git('fetch', '-q', '--depth=1', '--filter=blob:none', 'origin', REVISION)
  git('checkout', '-q', '--detach', REVISION)
}

function order(a, b) {
  const [x, y] = [a, b].map(v => v.split('.').map(Number))
  return x[0] - y[0] || x[1] - y[1] || (x[2] ?? 0) - (y[2] ?? 0)
}

// the pages a list file names, those of other releases left out
function pages(list, release) {
  return fs
    .readFileSync(path.join(suite, list), 'utf8')
    .split('\n')
    .map(line => line.trim())
    .filter(line => line && !/^(\/\/|#)/.test(line))
    .flatMap(line => {
      const words = line.split(/\s+/)
      const bound = name => words[words.indexOf(name) + 1 || words.length]
      const min = bound('--min-version')
      const max = bound('--max-version')
      if (min && order(release, min) < 0) return []
      if (max && order(release, max) > 0) return []
      const file = path.posix.join(path.posix.dirname(list), words.at(-1))
      return file.endsWith('.txt') ? pages(file, release) : [file]
    })
}

function serve() {
  const server = http.createServer((req, res) => {
    const url = decodeURIComponent(req.url.split('?')[0])
    const file = path.join(suite, path.normalize(url))
    fs.readFile(file, (error, body) => {
      const type = MIME[path.extname(file)] ?? 'text/plain'
      res.writeHead(error ? 404 : 200, {'content-type': type})
      res.end(body)
    })
  })
  return new Promise(resolve =>
    server.listen(0, '127.0.0.1', () =>
      resolve(`http://127.0.0.1:${server.address().port}/`)
    )
  )
}

// (a page's console.log comes out between the browser's messages)
function parse(line) {
  try {
    return JSON.parse(line) ?? {}
  } catch {
    return {}
  }
}

const open = new Set()
process.on('exit', () => {
  for (const tab of open) tab.close()
})

// a content process, driven over its pipe and its DevTools
class Tab {
  dead = false
  #calls = new Map()
  #dir = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-webgl-'))
  #process
  #socket

  static async open(site) {
    const tab = new Tab()
    open.add(tab)
    await tab.#start(site)
    return tab
  }

  async #start(site) {
    const child = (this.#process = spawn(
      browser,
      [
        '--helder-web-content',
        '--no-net-proxy',
        '--remote-debugging-port=0',
        `--frame-dir=${this.#dir}`,
        `--site=${site}`
      ],
      {stdio: ['pipe', 'pipe', 'ignore']}
    ))
    child.on('exit', () => (this.dead = true))
    child.stdin.on('error', () => {})
    const devtools = new Promise((resolve, reject) => {
      child.on('exit', () => reject(new Error('the browser did not start')))
      let text = ''
      child.stdout.on('data', data => {
        const lines = (text += data).split('\n')
        text = lines.pop()
        for (const line of lines) {
          const message = parse(line)
          if (message.t === 'devtools') resolve(message)
          if (message.t === 'frame')
            this.send({t: 'ack', pid: 1, seq: message.seq})
        }
      })
    })
    const shown = {w: 900, h: 700, s: 1, js: true, dark: false, vis: true}
    this.send({t: 'create', pid: 1, ...shown})
    const {port, targetId} = await devtools
    const url = `ws://127.0.0.1:${port}/devtools/page/${targetId}`
    this.#socket = new WebSocket(url)
    this.#socket.onmessage = event => {
      const {id, result} = JSON.parse(event.data)
      this.#calls.get(id)?.(result)
      this.#calls.delete(id)
    }
    await new Promise(resolve => {
      this.#socket.onopen = this.#socket.onerror = resolve
    })
  }

  send(message) {
    this.#process.stdin.write(JSON.stringify(message) + '\n')
  }

  async evaluate(expression) {
    const id = Math.random()
    const answer = new Promise(resolve => this.#calls.set(id, resolve))
    const params = {expression, returnByValue: true}
    this.#socket.send(JSON.stringify({id, method: 'Runtime.evaluate', params}))
    const result = await Promise.race([answer, sleep(LIMIT)])
    return result?.result?.value
  }

  close() {
    open.delete(this)
    this.#socket?.close()
    this.#process?.kill('SIGKILL')
    fs.rmSync(this.#dir, {recursive: true, force: true})
  }
}

// js-test-pre.js keeps the counts, and says when a page is done
const read = page => `(() => {
  if (!location.href.includes(${JSON.stringify(page)})) return null
  if (typeof RESULTS === 'undefined') return null
  const text = id => document.getElementById(id)?.textContent ?? ''
  const spans = [...document.querySelectorAll('#console span.fail')]
  const failed = spans.slice(0, 5)
  return {
    // (the description names the end too, with no colon)
    done:
      text('console').slice(-400).includes('TEST COMPLETE') ||
      text('description').includes('TEST COMPLETE:'),
    pass: RESULTS.pass,
    fail: RESULTS.fail,
    messages: failed.map(span => span.parentNode.textContent.slice(0, 300))
  }
})()`

async function check(tab, base, {page, version}) {
  const url = `${base}${page}?webglVersion=${version}&quiet=0`
  tab.send({t: 'nav', pid: 1, url})
  const end = Date.now() + LIMIT
  let last = null
  while (Date.now() < end && !tab.dead) {
    await sleep(40)
    last = (await tab.evaluate(read(page))) ?? last
    if (last?.done) return last
  }
  // (what it did not get to is a check failed)
  const {pass = 0, fail = 0, messages = []} = last ?? {}
  const why = tab.dead ? 'the browser crashed' : 'timed out'
  return {done: false, pass, fail: fail + 1, messages: [why, ...messages]}
}

async function worker(base, queue, results) {
  let tab = null
  let used = 0
  while (queue.length) {
    const test = queue.shift()
    if (!tab) {
      tab = await Tab.open(base)
      used = 0
    }
    const result = await check(tab, base, test)
    results.push({...test, ...result})
    if (results.length % 100 === 0) console.log(`${results.length} pages`)
    if (result.done && ++used < 25) continue
    tab.close()
    tab = null
  }
  tab?.close()
}

const sum = (results, key) => results.reduce((n, r) => n + r[key], 0)
const passes = result => result.done && !result.fail

// by version and folder: webgl1/textures
function suites(results) {
  const name = r => `webgl${r.version}/${r.page.split('/')[1]}`
  return [...new Set(results.map(name))].sort().map(suite => {
    const own = results.filter(r => name(r) === suite)
    const pass = sum(own, 'pass')
    return {
      name: suite,
      pass,
      total: pass + sum(own, 'fail'),
      files: own.length,
      filesPass: own.filter(passes).length,
      skipped: 0
    }
  })
}

fs.rmSync(out, {recursive: true, force: true})
fetchSuite()
const build = ['build', 'apps/browser', '-o', 'bin/browser-probe']
if (!args.includes('--skip-build'))
  sh(process.execPath, 'helder/tools/cli/run.mjs', ...build)
const queue = VERSIONS.filter(
  v => !option('version') || Number(option('version')) === v.version
)
  .flatMap(({version, release, list}) =>
    pages(list, release).map(page => ({page, version}))
  )
  .filter(({page}) => !only.length || only.some(part => page.includes(part)))
const results = []
const base = await serve()
await Promise.all(
  Array.from({length: jobs}, () => worker(base, queue, results))
)
results.sort((a, b) => a.version - b.version || a.page.localeCompare(b.page))
fs.mkdirSync(out, {recursive: true})
const report = {revision: REVISION, suites: suites(results)}
const write = (name, value) =>
  fs.writeFileSync(path.join(out, name), JSON.stringify(value, null, 1))
write('summary.json', report)
write('pages.json', results)
for (const {version, page, messages} of results.filter(r => !passes(r)))
  console.log(`webgl${version} ${page}: ${messages[0] ?? ''}`)
console.log(`${results.filter(passes).length} of ${results.length} pages pass`)
process.exit()
