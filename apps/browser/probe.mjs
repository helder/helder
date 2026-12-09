// A page in this checkout's browser, as a tab's content process runs it, for
// an agent to see a bug and its fix (AGENTS.md, "Changing the browser you
// run"):
//   bun run browser:probe <url> [steps...]
// Steps, in order:
//   --eval <file.js | expression>   evaluated in the page, awaited, printed
//   --click <selector | x,y>        a press and release there
//   --key <key>                     a key pressed and released (Enter, Tab, a)
//   --type <text>                   text typed into what has focus
//   --wait <ms>                     time passing
//   --shot <file.png>               the page drawn
// Also: --bin <browser> (a build to run instead of building this checkout),
// --size <w>x<h>. What the page reports as it runs is printed as it comes:
// errors, uncaught exceptions with their stack, console errors and warnings.
import {spawn, spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import process from 'node:process'

const root = path.resolve(import.meta.dirname, '../..')
const args = process.argv.slice(2)

function fail(message) {
  console.error(`browser:probe: ${message}`)
  process.exit(1)
}

const url = args.shift()
if (!url || url.startsWith('--')) fail('usage: bun run browser:probe <url> [steps...]')
let bin = '', width = 1240, height = 736
const steps = []
while (args.length > 0) {
  const flag = args.shift(), value = args.shift()
  if (value == null) fail(`${flag} needs a value`)
  if (flag === '--bin') bin = path.resolve(value)
  else if (flag === '--size') [width, height] = value.split('x').map(Number)
  else if (['--eval', '--click', '--key', '--type', '--wait', '--shot'].includes(flag))
    steps.push({kind: flag.slice(2), value})
  else fail(`unknown step ${flag}`)
}

if (!bin) {
  bin = path.join(root, 'apps/browser/bin/probe', process.platform === 'win32' ? 'browser.exe' : 'browser')
  const cli = path.join(root, 'helder/tools/cli/run.mjs')
  const built = spawnSync(process.execPath, [cli, 'build', 'apps/browser', '-o', bin], {cwd: root, stdio: ['ignore', 'ignore', 'inherit']})
  if (built.status !== 0) fail('the build failed')
}

const frames = fs.mkdtempSync(path.join(os.tmpdir(), 'helder-probe-'))
const proc = spawn(bin, ['--helder-web-content', '--no-net-proxy', '--remote-debugging-port=0', `--frame-dir=${frames}`, `--site=${url}`], {
  stdio: ['pipe', 'pipe', 'pipe']
})
let out = '', port = 0, target = '', loaded = false
const send = message => proc.stdin.write(JSON.stringify({pid: 1, ...message}) + '\n')
proc.stdin.on('error', () => {})
proc.stderr.on('data', () => {})
proc.on('exit', code => {
  if (!done) fail(`the content process ended (exit ${code})`)
})
proc.stdout.on('data', chunk => {
  out += chunk
  let at
  while ((at = out.indexOf('\n')) >= 0) {
    const line = out.slice(0, at)
    out = out.slice(at + 1)
    let m
    try {
      m = JSON.parse(line)
    } catch {
      continue
    }
    if (m.t === 'devtools') [port, target] = [m.port, m.targetId]
    else if (m.t === 'frame') send({t: 'ack', seq: m.seq})
    else if (m.t === 'state' && m.loading === false) loaded = true
    else if (m.t === 'err') console.log(`error: ${m.msg}`)
  }
})

let done = false
const sleep = ms => new Promise(wake => setTimeout(wake, ms))
async function until(ready, ms, what) {
  for (const end = Date.now() + ms; !ready(); await sleep(20))
    if (Date.now() > end) fail(`no ${what} in ${ms / 1000} s`)
}

send({t: 'create', w: width, h: height, s: 2, js: true, dark: false, vis: true})
send({t: 'nav', url})
await until(() => port > 0 && loaded, 30000, 'loaded page')

const ws = new WebSocket(`ws://127.0.0.1:${port}/devtools/page/${target}`)
await new Promise((open, error) => {
  ws.onopen = open
  ws.onerror = () => error(new Error('no DevTools'))
})
let id = 0
const calls = new Map()
function call(method, params = {}) {
  return new Promise(reply => {
    calls.set(++id, reply)
    ws.send(JSON.stringify({id, method, params}))
  })
}
ws.onmessage = async event => {
  const m = JSON.parse(event.data)
  if (calls.has(m.id)) {
    calls.get(m.id)(m)
    calls.delete(m.id)
  } else if (m.method === 'Runtime.exceptionThrown') console.log(`uncaught: ${await stack(m.params.exceptionDetails)}`)
  else if (m.method === 'Runtime.consoleAPICalled' && ['error', 'warning'].includes(m.params.type))
    console.log(`console.${m.params.type}: ${m.params.args.map(a => a.value ?? a.description ?? '').join(' ')}`)
}

// (an exception's stack, asked of the object thrown: its description can be a minified class's name alone)
async function stack(details) {
  const thrown = details.exception
  if (!thrown?.objectId) return thrown?.description ?? details.text
  const r = await call('Runtime.callFunctionOn', {
    objectId: thrown.objectId,
    returnByValue: true,
    functionDeclaration: 'function () { return String(this && (this.stack || this.message) || this) }'
  })
  return r.result?.result?.value ?? thrown.description
}

async function evaluate(expression) {
  const r = await call('Runtime.evaluate', {expression, returnByValue: true, awaitPromise: true})
  const result = r.result ?? {}
  if (result.exceptionDetails) return {error: await stack(result.exceptionDetails)}
  return {value: result.result?.value}
}

await call('Runtime.enable')
console.log(`loaded ${url}`)
for (const step of steps) {
  if (step.kind === 'eval') {
    const source = fs.existsSync(step.value) ? fs.readFileSync(step.value, 'utf8') : step.value
    const r = await evaluate(source)
    console.log(r.error ? `eval threw: ${r.error}` : `eval: ${JSON.stringify(r.value)}`)
  } else if (step.kind === 'click') {
    let [x, y] = step.value.split(',').map(Number)
    if (Number.isNaN(x) || Number.isNaN(y)) {
      const r = await evaluate(
        `(() => { const r = document.querySelector(${JSON.stringify(step.value)})?.getBoundingClientRect(); return r && [r.x + r.width / 2, r.y + r.height / 2] })()`
      )
      if (!r.value) fail(`nothing at ${step.value}`)
      ;[x, y] = r.value
    }
    send({t: 'pmove', x, y})
    send({t: 'pdown', x, y, b: 1, m: 0})
    send({t: 'pup', x, y, b: 1})
    await sleep(100)
  } else if (step.kind === 'key') {
    const key = step.value
    const code = /^[a-z]$/i.test(key) ? `Key${key.toUpperCase()}` : /^\d$/.test(key) ? `Digit${key}` : key
    send({t: 'kdown', key, code, m: 0})
    send({t: 'kup', key, code, m: 0})
    await sleep(100)
  } else if (step.kind === 'type') {
    send({t: 'text', text: step.value})
    await sleep(100)
  } else if (step.kind === 'wait') await sleep(Number(step.value))
  else if (step.kind === 'shot') {
    const r = await call('Page.captureScreenshot')
    if (!r.result?.data) fail('no screenshot')
    fs.writeFileSync(step.value, Buffer.from(r.result.data, 'base64'))
    console.log(`shot: ${path.resolve(step.value)}`)
  }
}

done = true
ws.close()
proc.kill()
fs.rmSync(frames, {recursive: true, force: true})
process.exit(0)
