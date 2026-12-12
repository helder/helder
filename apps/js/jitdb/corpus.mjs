#!/usr/bin/env node
// The programs jitdb measures: real libraries at pinned versions, each
// bundled by bun into one file, then put through bun's transpiler (which
// gives the same text back), so that node and helder-js see the same source,
// position for position. (bun transforms a file again as it runs it, not
// quite as its transpiler API does: false as !1.) A program's last line is __jitdb(N): N runs of its
// workload, the only difference between a short and a long run.
//
//   node apps/js/jitdb/corpus.mjs            # bin/jitdb/corpus/<name>.mjs
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'

const HERE = import.meta.dirname
export const ROOT = path.resolve(HERE, '../../..')
export const OUT = path.join(ROOT, 'bin/jitdb')
const NPM = path.join(OUT, 'npm')
const SRC = path.join(NPM, 'src')
export const CORPUS = path.join(OUT, 'corpus')

// the node whose V8 is measured: pinned, and one built with Maglev (node 22's V8 is built without it), so its
// tiers are the ones Chrome runs. (Its own npm folder: the package installs the binary in a script.)
export const NODE_VERSION = '24.24.0'
const NODE_DIR = path.join(OUT, 'node')
export const V8_NODE = path.join(NODE_DIR, 'node_modules/node/bin/node')

// (exact versions: a corpus that changes changes every number)
const PACKAGES = {acorn: '8.19.2', 'acorn-walk': '8.3.5', react: '19.3.1', 'react-dom': '19.3.1', parse5: '8.1.1'}

// each program's workload: a function of nothing whose result says the run
// was the same everywhere; `inputs` are files it gets as strings
export const PROGRAMS = {
  acorn: {
    inputs: {source: 'parse5.bundle.js'},
    entry: `import {parse} from 'acorn'
import source from './input-source.js'
export function work() {
  const ast = parse(source, {ecmaVersion: 'latest', sourceType: 'module', locations: true})
  return ast.body.length + ':' + ast.end
}`
  },
  parse5: {
    inputs: {page: 'tests/pages/mdn-grid/index.html'},
    entry: `import {parse, serialize} from 'parse5'
import page from './input-page.js'
function count(node) {
  let n = 1
  for (const child of node.childNodes ?? []) n += count(child)
  return n
}
export function work() {
  const doc = parse(page)
  return count(doc) + ':' + serialize(doc).length
}`
  },
  react: {
    inputs: {},
    entry: `import React from 'react'
import {renderToString} from '${'NPM'}/node_modules/react-dom/cjs/react-dom-server-legacy.browser.production.js'
const h = React.createElement
function Cell({v}) { return h('td', {className: v % 2 ? 'odd' : 'even'}, String(v)) }
function Row({i, cols}) {
  const cells = []
  for (let c = 0; c < cols; c++) cells.push(h(Cell, {key: c, v: i * cols + c}))
  return h('tr', {'data-i': i}, cells)
}
function Header({title, n}) {
  const [x] = React.useState(n)
  return h('header', null, h('h1', null, title), h('p', null, 'rows: ', x))
}
function App({rows, cols}) {
  const body = []
  for (let i = 0; i < rows; i++) body.push(h(Row, {key: i, i, cols}))
  return h('div', {id: 'app'}, h(Header, {title: 'Table <&>', n: rows}),
    h('table', null, h('tbody', null, body)),
    h('ul', null, ['a', 'b', 'c'].map(s => h('li', {key: s, style: {color: 'red', marginTop: 2}}, s))))
}
export function work() {
  return String(renderToString(h(App, {rows: 200, cols: 8})).length)
}`
  }
}

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, {encoding: 'utf8', ...opts})
  if (r.status !== 0) throw new Error(`${cmd} ${args.join(' ')}:\n${r.stdout}\n${r.stderr}`)
  return r.stdout
}

function install() {
  const pkg = path.join(NPM, 'package.json')
  const want = JSON.stringify({private: true, dependencies: PACKAGES}, null, 2)
  if (fs.existsSync(pkg) && fs.readFileSync(pkg, 'utf8') == want && fs.existsSync(path.join(NPM, 'node_modules'))) return
  fs.mkdirSync(NPM, {recursive: true})
  fs.writeFileSync(pkg, want)
  run('npm', ['install', '--no-audit', '--no-fund', '--ignore-scripts'], {cwd: NPM})
}

export function installNode() {
  const pkg = path.join(NODE_DIR, 'package.json')
  const want = JSON.stringify({private: true, dependencies: {node: NODE_VERSION}}, null, 2)
  if (fs.existsSync(pkg) && fs.readFileSync(pkg, 'utf8') == want && fs.existsSync(V8_NODE)) return
  fs.mkdirSync(NODE_DIR, {recursive: true})
  fs.writeFileSync(pkg, want)
  run('npm', ['install', '--no-audit', '--no-fund'], {cwd: NODE_DIR})
}

// a file bundled with bun: one ESM file, production React
function bundle(entry, out) {
  run('bun', ['build', entry, '--format=esm', '--target=browser', `--outfile=${out}`,
    '--define', 'process.env.NODE_ENV="production"'], {cwd: NPM})
}

export function build() {
  install()
  installNode()
  fs.mkdirSync(SRC, {recursive: true})
  fs.mkdirSync(CORPUS, {recursive: true})
  // (acorn's input: parse5's own bundle, a real module of 8k lines)
  const p5 = path.join(SRC, 'parse5.bundle.js')
  fs.writeFileSync(path.join(SRC, 'parse5-entry.mjs'), `export * from 'parse5'\n`)
  bundle(path.join(SRC, 'parse5-entry.mjs'), p5)
  const out = {}
  for (const [name, prog] of Object.entries(PROGRAMS)) {
    for (const [key, file] of Object.entries(prog.inputs)) {
      const text = fs.readFileSync(file.includes('/') ? path.join(ROOT, file) : path.join(SRC, file), 'utf8')
      fs.writeFileSync(path.join(SRC, `input-${key}.js`), `export default ${JSON.stringify(text)}\n`)
    }
    const entry = path.join(SRC, `${name}-entry.mjs`)
    fs.writeFileSync(entry, prog.entry.replaceAll('NPM', NPM) + `
globalThis.__jitdb = n => {
  let r
  for (let i = 0; i < n; i++) r = work()
  console.log('jitdb ${name} ' + n + ' ' + r)
}
`)
    const bundled = path.join(SRC, `${name}.bundle.mjs`)
    bundle(entry, bundled)
    // (bun's transpiler, as bun runs it: the text JavaScriptCore hashes)
    const tr = path.join(SRC, 'transpile.mjs')
    fs.writeFileSync(tr, `const fs = require('fs')
const t = new Bun.Transpiler({loader: 'js'})
const a = t.transformSync(fs.readFileSync(process.argv[2], 'utf8'))
if (t.transformSync(a) !== a) throw new Error('bun transpile not idempotent: ' + process.argv[2])
fs.writeFileSync(process.argv[3], a)
`)
    const base = path.join(CORPUS, `${name}.base.js`)
    run('bun', [tr, bundled, base])
    out[name] = base
  }
  return out
}

// a program run n times: its base text and the one call at its end
export function variant(name, n) {
  const file = path.join(CORPUS, `${name}.${n}.mjs`)
  const text = fs.readFileSync(path.join(CORPUS, `${name}.base.js`), 'utf8') + `__jitdb(${n});\n`
  if (!fs.existsSync(file) || fs.readFileSync(file, 'utf8') != text) fs.writeFileSync(file, text)
  return file
}

if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const built = build()
  for (const name of Object.keys(built)) console.log(variant(name, 2))
}
