import fs from 'node:fs'
import path from 'node:path'
import {spawnSync} from 'node:child_process'
import {Server} from '../typescript/fuzz/Server.mjs'
import {execute} from '../typescript/fuzz/Runner.mjs'

// WPT's testharness.js tests of the DOM's API (dom/, uievents/,
// pointerevents/) against helder.engine.dom, through helder's TypeScript frontend
// as plain JavaScript, natively: the checkout in bin/wpt (tests/css/import-wpt.mjs
// --checkout); manifest.json the gate (README.md).
//
//   node tests/dom-api/run.mjs [part of a path...]   (BLESS=1 writes the manifest)
//
// A program is a batch of test files: harness.js once (testharness.js's
// API), each file's scripts a function, its page parsed into the window's
// document before they run; a line per subtest. A batch helder does not
// build is built file by file; a crash or a hang ends the file that started
// last, and the rest of the batch runs again.

const SUITES = ['dom', 'uievents', 'pointerevents']
const BATCH = 30, LIMIT = 1000
const wpt = path.resolve('bin/wpt'), work = path.resolve('bin/dom-api/work')
const here = 'tests/dom-api', manifestPath = `${here}/manifest.json`
const filters = process.argv.slice(2)
const bless = process.env.BLESS === '1'
const HARNESS = fs.readFileSync(`${here}/harness.js`, 'utf8')
// (scripts the harness stands in for)
const SHIMMED = /\/resources\/(testharness|testharnessreport|testdriver|testdriver-vendor|testdriver-actions)\.js$/

if (!fs.existsSync(path.join(wpt, 'dom'))) spawnSync(process.execPath, ['tests/css/import-wpt.mjs', '--checkout'], {stdio: 'inherit'})
const files = collect()
const manifest = fs.existsSync(manifestPath) ? JSON.parse(fs.readFileSync(manifestPath, 'utf8')) : {pass: []}
const required = new Set(manifest.pass)
const results = new Map(), skipped = new Map(), refused = new Map()
for (const f of files) if (f.skip) skipped.set(f.id, f.skip)
const runnable = files.filter(f => !f.skip && (!filters.length || filters.some(x => f.id.includes(x))))
console.log(`dom-api: ${files.length} test files, ${skipped.size} out of scope, ${runnable.length} to run`)

fs.mkdirSync(work, {recursive: true})
const built = spawnSync(process.execPath, ['helder/tools/compiler/build.mjs', '--quiet'], {encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit']})
if (built.status !== 0) process.exit(1)
const server = await Server.start(built.stdout.trim(), process.cwd())
const t0 = Date.now()
try {
  for (let i = 0; i < runnable.length; i += BATCH) {
    await batch(runnable.slice(i, i + BATCH), `b${i / BATCH}`)
    console.log(`${Math.min(i + BATCH, runnable.length)}/${runnable.length} files, ${count().pass} subtests pass (${Math.round((Date.now() - t0) / 1000)} s)`)
  }
} finally {
  server.stop()
}
process.exit(report())

async function batch(list, name) {
  let pending = list
  while (pending.length) {
    const r = await runHelder(pending, name)
    if (r.refused) {
      if (pending.length === 1) {
        refused.set(pending[0].id, r.refused)
        return
      }
      for (const f of pending) await batch([f], name + '_one')
      return
    }
    const done = new Set(r.ended)
    for (const f of pending) if (r.subtests.has(f.id)) results.set(f.id, {subtests: r.subtests.get(f.id), harness: r.harness.get(f.id)})
    const last = pending.find(f => !done.has(f.id))
    if (!last) return
    // (the file that started last crashed or hung: its results so far, the rest again)
    results.set(last.id, {subtests: r.subtests.get(last.id) ?? [], harness: r.hung ? 'hang' : `crash: ${firstLine(r.stderr)}`})
    pending = pending.slice(pending.indexOf(last) + 1)
  }
}

async function runHelder(list, name) {
  const file = path.join(work, `${name}.mjs`), exe = path.join(work, name)
  fs.writeFileSync(file, program(list))
  const b = await server.build(file, exe)
  if (!b.ok) return {refused: firstLine(b.messages.split('\n').filter(l => /ERROR|error|TS\d|TSHX/.test(l)).join(' ')) || 'the build failed'}
  const r = await execute(exe, [], 30000 + list.length * LIMIT)
  fs.rmSync(exe, {force: true})
  const subtests = new Map(), harness = new Map(), ended = []
  for (const line of r.stdout.split('\n')) {
    const m = /^([RHE]) (\d+)(?:\t(.*))?$/.exec(line)
    if (!m) continue
    const f = list[Number(m[2])]
    if (!f) continue
    if (m[1] === 'E') ended.push(f.id)
    else if (m[1] === 'H') harness.set(f.id, m[3])
    else {
      const [status, test, message] = m[3].split('\t')
      if (!subtests.has(f.id)) subtests.set(f.id, [])
      subtests.get(f.id).push({status, name: test, message})
    }
  }
  return {subtests, harness, ended, hung: r.hung, stderr: r.stderr}
}

function program(list) {
  const bodies = list.map((f, i) => `function __body${i}() {\n${scoped(f.scripts.join('\n;\n'))}\n}`)
  return `${HARNESS}
${bodies.join('\n')}
const __pages = ${JSON.stringify(list.map(f => f.page))}
const __bodies = [${list.map((_, i) => `__body${i}`).join(', ')}]
async function __main() {
  for (let i = 0; i < __bodies.length; i++) await __run(i, __pages[i], __bodies[i], ${LIMIT})
}
__main()
export {}
`
}

// (eval of a string: harness.js's __eval, given the file's declared names)
function scoped(text) {
  if (!/\beval\b/.test(text)) return text
  const names = new Set()
  for (const m of text.matchAll(/\b(?:var|let|const)\s+([^;=]+?)(?:=|;|\bin\b|\bof\b)/g))
    for (const n of m[1].split(',')) if (/^\s*[A-Za-z_$][\w$]*\s*$/.test(n)) names.add(n.trim())
  for (const m of text.matchAll(/\bvar\s+([\w$\s,]+);/g)) for (const n of m[1].split(',')) if (n.trim()) names.add(n.trim())
  for (const m of text.matchAll(/\bfunction\s+([A-Za-z_$][\w$]*)/g)) names.add(m[1])
  const cases = [...names].filter(n => !/^(eval|arguments)$/.test(n)).map(n => `case ${JSON.stringify(n)}: return ${n}`).join('\n    ')
  return text.replace(/\beval\s*\(/g, '__eval(__scope, ').replace(/\.map\(eval\)/g, '.map(x => __eval(__scope, x))') + `
function __scope(name) {
  switch (name) {
    ${cases}
  }
  return globalThis[name]
}`
}

// ---- the tests

function collect() {
  const out = []
  for (const suite of SUITES) for (const file of walk(path.join(wpt, suite))) {
    const id = path.relative(wpt, file)
    const base = path.basename(file)
    if (/\.(html?|xhtml)$/.test(base)) {
      const text = fs.readFileSync(file, 'utf8')
      if (!/testharness\.js/.test(text)) continue
      out.push({id, ...page(file, text)})
    } else if (/\.(any|window)\.js$/.test(base)) {
      const text = fs.readFileSync(file, 'utf8')
      out.push({id, ...worker(file, text)})
    }
  }
  return out.sort((a, b) => a.id < b.id ? -1 : 1)
}

function page(file, text) {
  if (/-manual\./.test(file)) return {skip: 'manual'}
  if (/\.sub\./.test(file)) return {skip: 'server substitutions'}
  if (/\.xhtml$/.test(file)) return {skip: 'XHTML (not yet)'}
  if (/<iframe|window\.open\(|\.contentDocument|\.contentWindow/.test(text)) return {skip: 'frames or windows (one window: not yet)'}
  const scripts = []
  for (const m of text.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)) {
    const attrs = m[1]
    const type = /\btype\s*=\s*["']?([^"'\s>]+)/i.exec(attrs)?.[1]
    if (type && !/javascript|^module$/i.test(type)) continue
    const src = /\bsrc\s*=\s*["']?([^"'\s>]+)/i.exec(attrs)?.[1]
    if (src) {
      const s = include(file, src)
      if (s === null) continue
      if (s === undefined) return {skip: `script ${src} not in the checkout`}
      scripts.push(s)
    } else scripts.push(m[2])
  }
  return {page: text, scripts}
}

function worker(file, text) {
  if (/\.sub\./.test(file)) return {skip: 'server substitutions'}
  const globals = /^\/\/ META: global=(.*)$/m.exec(text)?.[1]
  if (globals && !/\b(window|default)\b/.test(globals)) return {skip: `globals ${globals}`}
  const scripts = []
  for (const m of text.matchAll(/^\/\/ META: script=(.*)$/gm)) {
    const s = include(file, m[1].trim())
    if (s === null) continue
    if (s === undefined) return {skip: `script ${m[1]} not in the checkout`}
    scripts.push(s)
  }
  scripts.push(text)
  const title = /^\/\/ META: title=(.*)$/m.exec(text)?.[1] ?? path.basename(file)
  return {page: `<!doctype html><title>${title.replace(/</g, '&lt;')}</title><body>`, scripts}
}

// a script's source by its src (null: the harness's own; undefined: missing)
function include(file, src) {
  const target = src.startsWith('/') ? path.join(wpt, src) : path.resolve(path.dirname(file), src)
  if (SHIMMED.test(target)) return null
  if (!fs.existsSync(target)) return undefined
  return fs.readFileSync(target, 'utf8')
}

function* walk(dir) {
  for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
    const p = path.join(dir, e.name)
    if (e.isDirectory()) {
      if (!['resources', 'support', 'crashtests', 'tools'].includes(e.name)) yield* walk(p)
    } else yield p
  }
}

// ---- the gate

function count() {
  let pass = 0, all = 0
  for (const r of results.values()) for (const s of r.subtests) {
    all++
    if (s.status === 'PASS') pass++
  }
  return {pass, all}
}

// the subtests that pass are manifest.json's: one of them not passing fails
// the run, until BLESS=1 writes the manifest from the results
function report() {
  const suites = new Map(), passing = []
  for (const [id, r] of results) {
    const parts = id.split('/')
    const suite = parts[0] === 'dom' && parts.length > 2 ? parts.slice(0, 2).join('/') : parts[0]
    const s = suites.get(suite) ?? suites.set(suite, {pass: 0, all: 0, files: 0}).get(suite)
    s.files++
    for (const t of r.subtests) {
      s.all++
      if (t.status === 'PASS') {
        s.pass++
        passing.push(`${id}: ${t.name}`)
      }
    }
  }
  const lines = ['| suite | subtests pass | subtests | files run |', '| --- | --- | --- | --- |']
  let pass = 0, all = 0
  for (const [suite, s] of [...suites].sort()) {
    pass += s.pass
    all += s.all
    lines.push(`| ${suite} | ${s.pass} | ${s.all} | ${s.files} |`)
  }
  lines.push(`| all | ${pass} | ${all} | ${results.size} |`)
  const table = lines.join('\n')
  const failing = []
  for (const [id, r] of results) {
    if (r.harness) failing.push(`${id}: harness ${r.harness}`)
    for (const t of r.subtests) if (t.status !== 'PASS') failing.push(`${id}: ${t.name}: ${t.status} ${t.message}`)
  }
  fs.mkdirSync('bin/dom-api', {recursive: true})
  fs.writeFileSync('bin/dom-api/report.md', `# WPT DOM API\n\n${table}\n\n## Not built (${refused.size})\n\n${[...refused].map(([id, why]) => `- ${id}: ${why.slice(0, 300)}`).join('\n')}\n\n## Failing\n\n${failing.map(l => `- ${l}`).join('\n')}\n`)
  console.log(table + `\n\n${refused.size} files not built; bin/dom-api/report.md has the failures`)
  console.log(`dom-api: ${pass} of ${all} subtests pass`)
  if (!filters.length) fs.writeFileSync('bin/dom-api/last.json', JSON.stringify(passing))
  const passed = new Set(passing)
  const lost = [...required].filter(k => !passed.has(k) && (!filters.length || filters.some(x => k.includes(x))))
  if (bless) {
    const next = filters.length ? new Set([...required].filter(k => !filters.some(x => k.includes(x)))) : new Set()
    for (const p of passing) next.add(p)
    fs.writeFileSync(manifestPath, JSON.stringify({pass: [...next].sort()}, null, '\t') + '\n')
    readme(table)
    console.log(`BLESS: ${manifestPath}`)
    return 0
  }
  for (const l of lost.slice(0, 50)) console.log(`FAIL (passed before) ${l}`)
  return lost.length ? 1 : 0
}

function readme(table) {
  const file = `${here}/README.md`
  if (!fs.existsSync(file)) return
  const text = fs.readFileSync(file, 'utf8')
  const start = text.indexOf('<!-- counts -->'), end = text.indexOf('<!-- /counts -->')
  if (start < 0 || end < 0) return
  fs.writeFileSync(file, text.slice(0, start) + '<!-- counts -->\n' + table + '\n' + text.slice(end))
}

function firstLine(s) {
  return String(s ?? '').split('\n').map(l => l.trim()).find(Boolean)?.slice(0, 300) ?? ''
}
