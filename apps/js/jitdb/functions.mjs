// Every function of a corpus program, as acorn parses it: where it starts
// and ends, its line and column, a name, and the hash JavaScriptCore gives it
// (CodeBlockHash: SHA-1 of the text from the parameters' opening "(" to the
// end, the first 4 bytes little-endian, written as six base-62 digits; 1 more
// for a construct). Each engine names functions its own way; these are the
// keys every row joins on.
import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import {createRequire} from 'node:module'
import {OUT} from './corpus.mjs'

const require = createRequire(path.join(OUT, 'npm', 'x.js'))
const acorn = require('acorn')
const walk = require('acorn-walk')

const SIX = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'

// (as WebKit's CodeBlockHash and integerToSixCharacterHashString)
export function jscHash(text, construct = false) {
  const d = crypto.createHash('sha1').update(text, 'utf8').digest()
  let h = (d[0] | d[1] << 8 | d[2] << 16 | d[3] << 24) >>> 0
  if (h == 0 || h == 1) h = (h + 0x2d5a93d0) >>> 0
  h = (h ^ (construct ? 1 : 0)) >>> 0
  let s = ''
  for (let i = 0; i < 6; i++) { s = SIX[h % 62] + s; h = Math.floor(h / 62) }
  return s
}

// the "(" of a function's parameters (or, for an arrow without one, its
// parameter), past its name
function paramsStart(text, node) {
  if (node.type == 'ArrowFunctionExpression') {
    let i = node.start
    if (node.async) i += 5
    while (/\s/.test(text[i])) i++
    return i
  }
  let i = node.id ? node.id.end : node.start
  while (i < node.end && text[i] != '(') i++
  return i
}

export function functions(file) {
  const text = fs.readFileSync(file, 'utf8')
  const ast = acorn.parse(text, {ecmaVersion: 'latest', sourceType: 'module', locations: true})
  const out = []
  const names = new Map()
  // (a name from where the function is put: a variable, a property, a method)
  walk.full(ast, n => {
    if (n.type == 'VariableDeclarator' && n.init && /Function/.test(n.init.type) && n.id.type == 'Identifier') names.set(n.init, n.id.name)
    if ((n.type == 'Property' || n.type == 'MethodDefinition' || n.type == 'PropertyDefinition') && n.value && /Function/.test(n.value.type))
      names.set(n.value, n.key.type == 'Identifier' ? n.key.name : n.key.type == 'Literal' ? String(n.key.value) : '[computed]')
    if (n.type == 'AssignmentExpression' && /Function/.test(n.right.type)) {
      const l = n.left
      names.set(n.right, l.type == 'MemberExpression' && !l.computed ? l.property.name : l.type == 'Identifier' ? l.name : '')
    }
  })
  walk.full(ast, n => {
    if (!/^(FunctionDeclaration|FunctionExpression|ArrowFunctionExpression)$/.test(n.type)) return
    const ps = paramsStart(text, n)
    const src = text.slice(ps, n.end)
    out.push({
      start: n.start, end: n.end, line: n.loc.start.line, col: n.loc.start.column,
      params: ps, name: n.id?.name ?? names.get(n) ?? '',
      kind: n.type == 'ArrowFunctionExpression' ? 'arrow' : n.type == 'FunctionDeclaration' ? 'decl' : 'expr',
      jsc: jscHash(src), jscNew: jscHash(src, true)
    })
  })
  // (the parameters' line and column too: where V8 says a function is)
  const lineStarts = [0]
  for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) === 10) lineStarts.push(i + 1)
  for (const f of out) {
    let lo = 0, hi = lineStarts.length - 1
    while (lo < hi) { const m = (lo + hi + 1) >> 1; if (lineStarts[m] <= f.params) lo = m; else hi = m - 1 }
    f.paramsLine = lo + 1
    f.paramsCol = f.params - lineStarts[lo]
  }
  out.sort((a, b) => a.start - b.start)
  return {text, fns: out}
}
