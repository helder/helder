import fs from 'node:fs'
import vm from 'node:vm'
import path from 'node:path'
import {spawnSync} from 'node:child_process'
import {Server} from '../typescript/fuzz/Server.mjs'
import {execute} from '../typescript/fuzz/Runner.mjs'

// WPT's testharness.js tests of the DOM's API (dom/, uievents/,
// pointerevents/, html's forms and focus, selection/, webmessaging/, css/cssom's
// inline style, url/, Location, user-timing/, cookies/, error reporting) against helder.engine.dom, through helder's TypeScript frontend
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

const SUITES = ['dom', 'uievents', 'pointerevents', 'html/semantics/forms', 'html/interaction/focus', 'selection', 'webmessaging', 'css/cssom', 'url',
  'html/browsers/history/the-location-interface', 'user-timing', 'cookies', 'html/webappapis/scripting/processing-model-2',
  'custom-elements', 'domxpath', 'html/dom/elements/global-attributes', 'shadow-dom']
// (css/cssom's inline style alone: CSSStyleDeclaration and the style attribute, not its sheets or getComputedStyle)
const INLINE = /^css\/cssom\/(cssstyledeclaration|css-?style-|CSSStyleDeclaration|style-|cssom-(setProperty|cssText|getPropertyValue|cssstyledeclaration)|setproperty|inline-style|serialize-(values|custom-props|variable|whitespace)|serialization-CSSDeclaration|[a-z-]*shorthand|overflow-serialization|flex-serialization|property-accessors|variable-names|functional-values|computed-style-set-property)/i
const BATCH = 30, LIMIT = 1000
// (a work directory a run's own: runs of other suites at once)
const wpt = path.resolve('bin/wpt'), work = path.resolve(`bin/dom-api/work-${process.pid}`)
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
const compiler = built.stdout.trim()
let server = await Server.start(compiler, process.cwd())
// (a build's limit: a compile past it stopped, its server started again)
const BUILD_LIMIT = (files) => (240 + 20 * files) * 1000
// (a resident compiler keeps what it types: a new one before its old space is full)
const SERVER_BATCHES = 20
const t0 = Date.now()
try {
  for (let i = 0; i < runnable.length; i += BATCH) {
    if (i && i / BATCH % SERVER_BATCHES === 0) await restart()
    await batch(runnable.slice(i, i + BATCH), `b${i / BATCH}`)
    console.log(`${Math.min(i + BATCH, runnable.length)}/${runnable.length} files, ${count().pass} subtests pass (${Math.round((Date.now() - t0) / 1000)} s)`)
  }
} finally {
  server.stop()
  fs.rmSync(work, {recursive: true, force: true})
}
process.exit(report())

async function batch(list, name) {
  // (a file whose scripts node cannot parse: refused unbuilt, its syntax error not the batch's)
  let pending = list.filter(f => {
    try {
      new vm.Script(`(function () {\n${f.scripts.join('\n;\n')}\n})`)
      return true
    } catch (e) {
      refused.set(f.id, `syntax: ${firstLine(e.message)}`)
      return false
    }
  })
  while (pending.length) {
    const r = await runHelder(pending, name)
    if (r.refused) {
      // (a sloppy script's assignment to a name never declared: a global of its own, declared in its body and built again)
      if (implicit(pending, r.errors)) continue
      if (pending.length === 1) {
        refused.set(pending[0].id, r.refused)
        return
      }
      // (the files the errors are in set aside, the rest built again; else halves)
      // (a syntax error (TS1...) the first only: those after it may be its own)
      const bad = new Map(), at = e => r.ranges.findIndex(([from, to]) => e.line >= from && e.line <= to)
      const first = r.errors.findIndex(e => /TS1\d\d\d\b/.test(e.text))
      const errors = r.errors.filter((e, i) => first < 0 || i <= first || !/TS1\d\d\d\b/.test(e.text))
      // (an unknown binding placed outside the files: those that name it)
      // (an unknown binding: the files that use the name without declaring it)
      const named = e => {
        const m = /unknown binding ([\w$]+)/.exec(e.text)
        if (!m) return []
        const name = m[1].replace(/\$/g, '\\$')
        const uses = new RegExp(`(^|[^\\w$.])${name}\\b`), declares = new RegExp(`\\b(var|let|const|function|class)\\s+${name}\\b|[(,]\\s*${name}\\s*[,)=]|\\b${name}\\s*=>|[{,]\\s*${name}\\s*[,}]`)
        return pending.filter(f => {
          // (code alone: comments and strings out)
          const text = f.scripts.join('\n').replace(/\/\*[\s\S]*?\*\//g, '').replace(/(["'`])(?:\\[\s\S]|(?!\1)[^\\])*\1/g, '""')
            .replace(/\/\/[^\n]*/g, '')
          return uses.test(text) && !declares.test(text)
        })
      }
      let placed = true
      for (const e of errors) {
        // (an unknown binding's line is not where the name is: the compiler's place for it may be another file's)
        const unknown = /unknown binding/.test(e.text)
        const f = unknown ? null : pending[at(e)], by = f ? [f] : named(e)
        if (by.length === 0) placed = false
        for (const x of by) bad.set(x, (bad.get(x) ?? []).concat(e.text))
      }
      if (bad.size && bad.size < pending.length && placed) {
        for (const [f, texts] of bad) refused.set(f.id, firstLine(texts.join(' ')))
        pending = pending.filter(f => !bad.has(f))
        continue
      }
      const half = Math.ceil(pending.length / 2)
      await batch(pending.slice(0, half), name + 'a')
      await batch(pending.slice(half), name + 'b')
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

async function restart() {
  server.stop()
  server = await Server.start(compiler, process.cwd())
}

async function runHelder(list, name, again = false) {
  const file = path.join(work, `${name}.mjs`), exe = path.join(work, name)
  const text = program(list)
  fs.writeFileSync(file, text)
  const t0 = Date.now()
  let timer
  const b = await Promise.race([server.build(file, exe).catch(error => ({error})), new Promise(resolve => timer = setTimeout(() => resolve(null), BUILD_LIMIT(list.length)))])
  clearTimeout(timer)
  // (the compiler itself gone, out of memory: a new one tries once more)
  if (b?.error) {
    await restart()
    if (!again) return runHelder(list, name, true)
    return {refused: `the compiler stopped: ${firstLine(b.error.message)}`, errors: [], ranges: []}
  }
  console.log(`  ${name}: ${list.length} files built in ${Math.round((Date.now() - t0) / 1000)} s${b ? '' : ' (stopped at its limit)'}`)
  if (!b) {
    await restart()
    return {refused: `the compile ran past ${BUILD_LIMIT(list.length) / 1000} s`, errors: [], ranges: []}
  }
  if (!b.ok) {
    // (each error's line in the program: the file whose body it is in, ranges[i] file i's lines)
    const lines = text.split('\n')
    const starts = list.map((_, i) => lines.indexOf(`function __body${i}() {`) + 1), tail = lines.findIndex(l => l.startsWith('const __pages = ')) + 1
    const ranges = starts.map((from, i) => [from, (i + 1 < starts.length ? starts[i + 1] : tail) - 1])
    fs.writeFileSync(file + '.log', b.messages)
    // (each error a block: an [ERROR] line and what follows to the next, or a TypeScript one-line error; its line
    // the block's first line's, -1 where it names none: an unknown binding's, blamed on the files that name it)
    const out = b.messages.split('\n'), errors = []
    const where = new RegExp(`${name}\\.mjs(?::(\\d+):)?`), short = new RegExp(`${name}\\.mjs:\\d+:.*\\bTS\\d`)
    for (let i = 0; i < out.length; i++) {
      if (!out[i].includes('[ERROR]') && !short.test(out[i])) continue
      let j = i + 1
      while (j < out.length && !out[j].includes('[ERROR]') && !short.test(out[j])) j++
      const m = where.exec(out[i])
      errors.push({line: m && m[1] ? Number(m[1]) : -1, text: out.slice(i, Math.min(j, i + 6)).join(' ')})
    }
    return {refused: firstLine(out.filter(l => /ERROR|error|TS\d|TSHX/.test(l)).join(' ')) || 'the build failed', errors, ranges}
  }
  const r = await execute(exe, [], 30000 + list.length * LIMIT)
  const read = parse(r.stdout, list)
  // (a registry has no undefine: a file defining a name another of its batch did runs again, alone)
  for (const [i, f] of list.entries()) {
    const clash = [read.harness.get(f.id), ...(read.subtests.get(f.id) ?? []).map(t => t.message)]
    if (!clash.some(m => /has already been used with this registry/.test(m))) continue
    const again = parse((await execute(exe, [String(i)], 30000 + LIMIT)).stdout, list)
    if (!again.ended.includes(f.id) || passed(again.subtests.get(f.id)) < passed(read.subtests.get(f.id))) continue
    read.subtests.set(f.id, again.subtests.get(f.id) ?? [])
    if (again.harness.has(f.id)) read.harness.set(f.id, again.harness.get(f.id))
    else read.harness.delete(f.id)
  }
  fs.rmSync(exe, {force: true})
  return {...read, hung: r.hung, stderr: r.stderr}
}

function passed(subtests) {
  return (subtests ?? []).filter(t => t.status === 'PASS').length
}

function parse(stdout, list) {
  const subtests = new Map(), harness = new Map(), ended = []
  for (const line of stdout.split('\n')) {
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
  return {subtests, harness, ended}
}

// (the files assigning an unknown binding they never declare: it declared for them; false when none is new)
function implicit(list, errors) {
  let added = false
  for (const e of errors ?? []) {
    const m = /unknown binding ([A-Za-z_$][\w$]*)/.exec(e.text)
    if (!m) continue
    const name = m[1].replace(/\$/g, '\\$')
    // (a nested function's own declaration of it no matter: the compiler found none where it is assigned)
    const assigns = new RegExp(`(^|[;{}\\n(])\\s*${name}\\s*=(?!=)|\\bfor\\s*\\(\\s*${name}\\s+(of|in)\\b`)
    for (const f of list) {
      const text = f.scripts.join('\n')
      if (f.implicit?.has(m[1]) || !assigns.test(text)) continue
      f.implicit = new Set([...(f.implicit ?? []), m[1]])
      added = true
    }
  }
  return added
}

function program(list) {
  // (a file's fetch of a resource beside it: its text, inlined, answered by a fetch of its own)
  const bodies = list.map((f, i) => `function __body${i}() {\n${f.fetched && Object.keys(f.fetched).length ? `const fetch = __fetchFrom(${JSON.stringify(f.fetched)});\n` : ''}${f.implicit ? `var ${[...f.implicit].join(', ')};\n` : ''}${scoped(f.scripts.join('\n;\n'))}\n}`)
  return `import {args as __args} from 'helder/app'
${HARNESS}
${bodies.join('\n')}
const __pages = ${JSON.stringify(list.map(f => f.page))}
const __bodies = [${list.map((_, i) => `__body${i}`).join(', ')}]
async function __main() {
  // (one file alone: its index given)
  const only = __args()[0]
  for (let i = 0; i < __bodies.length; i++) if (only === undefined || only === String(i)) await __run(i, __pages[i], __bodies[i], ${LIMIT})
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
    if (suite === 'css/cssom' && !INLINE.test(id)) continue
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
  return {page: text, scripts, fetched: fetched(file, scripts)}
}

// (the resources a file's scripts fetch by a literal relative path: their text by that path)
function fetched(file, scripts) {
  const out = {}
  for (const m of scripts.join('\n').matchAll(/fetch\(\s*["']([^"':]+)["']\s*\)/g)) {
    const target = path.resolve(path.dirname(file), m[1])
    if (fs.existsSync(target)) out[m[1]] = fs.readFileSync(target, 'utf8')
  }
  return out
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
  return {page: `<!doctype html><title>${title.replace(/</g, '&lt;')}</title><body>`, scripts, fetched: fetched(file, scripts)}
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
    const suite = suiteOf(id)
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
  // (a manifest key's file: what a path filter picks, not its test's name)
  const picked = k => !filters.length || filters.some(x => k.slice(0, k.indexOf(': ')).includes(x))
  const lost = [...required].filter(k => !passed.has(k) && picked(k))
  for (const l of lost.slice(0, 50)) console.log(`${bless ? 'LOST' : 'FAIL'} (passed before) ${l}`)
  if (bless) {
    // (the manifest as it is now: a run of other suites at once may have written it)
    const now = fs.existsSync(manifestPath) ? JSON.parse(fs.readFileSync(manifestPath, 'utf8')).pass : []
    const next = filters.length ? new Set(now.filter(k => !picked(k))) : new Set()
    for (const p of passing) next.add(p)
    fs.writeFileSync(manifestPath, JSON.stringify({pass: [...next].sort()}, null, '\t') + '\n')
    readme(suites)
    console.log(`BLESS: ${manifestPath}`)
    return 0
  }
  return lost.length ? 1 : 0
}

// (dom by its parts, the others by their SUITES entry: html's forms and focus apart)
function suiteOf(id) {
  const parts = id.split('/')
  return parts[0] === 'dom' && parts.length > 2 ? parts.slice(0, 2).join('/') : SUITES.find(x => id.startsWith(x + '/')) ?? parts[0]
}

// (the counts table: this run's suites, a filtered run's merged into the rows it did not run)
function readme(suites) {
  const file = `${here}/README.md`
  if (!fs.existsSync(file)) return
  const text = fs.readFileSync(file, 'utf8')
  const start = text.indexOf('<!-- counts -->'), end = text.indexOf('<!-- /counts -->')
  if (start < 0 || end < 0) return
  const rows = new Map()
  if (filters.length) for (const m of text.slice(start, end).matchAll(/^\| ([^|]+?) \| (\d+) \| (\d+) \| (\d+) \|$/gm))
    if (m[1] !== 'all') rows.set(m[1], {pass: Number(m[2]), all: Number(m[3]), files: Number(m[4])})
  // (a filtered run's suite row only where it ran every file of the suite it could)
  for (const [suite, r] of suites) if (!filters.length || r.files + [...refused.keys()].filter(id => suiteOf(id) === suite).length >= files.filter(f => !f.skip && suiteOf(f.id) === suite).length) rows.set(suite, r)
  const lines = ['| suite | subtests pass | subtests | files run |', '| --- | --- | --- | --- |']
  const total = {pass: 0, all: 0, files: 0}
  for (const [suite, r] of [...rows].sort()) {
    lines.push(`| ${suite} | ${r.pass} | ${r.all} | ${r.files} |`)
    for (const k of ['pass', 'all', 'files']) total[k] += r[k]
  }
  lines.push(`| all | ${total.pass} | ${total.all} | ${total.files} |`)
  fs.writeFileSync(file, text.slice(0, start) + '<!-- counts -->\n' + lines.join('\n') + '\n' + text.slice(end))
}

function firstLine(s) {
  return String(s ?? '').split('\n').map(l => l.trim()).find(Boolean)?.slice(0, 300) ?? ''
}
