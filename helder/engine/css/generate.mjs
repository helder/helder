// Writes CssData.hx from @webref/css (pinned below) and scope.json; run from
// the repository's root: node helder/engine/css/generate.mjs
import fs from 'node:fs'
import path from 'node:path'
import crypto from 'node:crypto'
import {spawnSync} from 'node:child_process'

const version = '8.7.10'
const url = `https://registry.npmjs.org/@webref/css/-/css-${version}.tgz`
const dir = path.resolve('bin/webref/' + version)
const out = 'helder/engine/css'
const at = ['@page', '@font-face', '@media', '@font-palette-values']

const tgz = path.join(dir, 'css.tgz')
fs.mkdirSync(dir, {recursive: true})
if (!fs.existsSync(tgz)) sh('curl', ['-fsSL', '--max-time', '120', url, '-o', tgz])
if (!fs.existsSync(path.join(dir, 'package/css.json'))) sh('tar', ['xzf', tgz, '-C', dir, 'package/css.json'])
const sha256 = crypto.createHash('sha256').update(fs.readFileSync(tgz)).digest('hex')
const manifestFile = out + '/manifest.json'
if (fs.existsSync(manifestFile)) {
  const old = JSON.parse(fs.readFileSync(manifestFile, 'utf8'))
  if (old.version === version && old.sha256 !== sha256) throw Error('@webref/css hash changed: ' + version)
}

const css = JSON.parse(fs.readFileSync(path.join(dir, 'package/css.json'), 'utf8'))
const scope = JSON.parse(fs.readFileSync(out + '/scope.json', 'utf8'))
// (helder's own properties, scope.json's ours: defined as webref defines a spec's)
for (const [name, p] of Object.entries(scope.ours)) if (name !== 'about') css.properties.push({name, ...p})
const spec = href => href.split('#')[0].replace(/\/$/, '').split('/').pop()
const byName = list => {
  const map = new Map()
  // (a name defined again for one rule or function, `for`, keeps the general one)
  for (const x of list) if (!map.has(x.name) || map.get(x.name).for) map.set(x.name, x)
  return map
}
const properties = byName(css.properties), types = byName(css.types), functions = byName(css.functions)

const module = new Map()
for (const [m, names] of Object.entries(scope.modules))
  for (const name of names) {
    if (!properties.has(name)) throw Error('no such property: ' + name)
    if (module.has(name)) throw Error('listed twice: ' + name)
    module.set(name, m)
  }
// (each property, at-rule, selector and value function's status: supported, planned (what's missing), out (why),
// or compat: a vendor prefix or WebKit's compat, ignored quietly; one left unexplained fails)
const compat = name => scope.compat.prefixes.some(x => name.replace(/^[@:]+/, '').startsWith(x))
const statusesOf = (statuses, known, what) => {
  const status = new Map()
  for (const [s, lists] of Object.entries(statuses))
    for (const [why, names] of Object.entries(lists))
      for (const name of names) {
        if (!known.has(name)) throw Error(`no such ${what}: ${name}`)
        if (status.has(name)) throw Error(`listed twice: ${name}`)
        status.set(name, {status: s, why})
      }
  return status
}
const propertyStatus = statusesOf({planned: scope.planned, out: scope.out}, properties, 'property')
for (const name of module.keys()) if (propertyStatus.has(name)) throw Error('supported and ' + propertyStatus.get(name).status + ': ' + name)
const statusOf = p => {
  if (module.has(p.name)) return {status: 'supported'}
  const s = propertyStatus.get(p.name)
  if (s) return s
  if (compat(p.name) || scope.compat.specs.includes(spec(p.href))) return {status: 'compat', why: scope.compat.why}
  if (scope.plannedSpecs[spec(p.href)]) return {status: 'planned', why: scope.plannedSpecs[spec(p.href)]}
  if (scope.outSpecs[spec(p.href)]) return {status: 'out', why: scope.outSpecs[spec(p.href)]}
  return null
}
const unexplained = [...properties.values()].filter(p => !statusOf(p)).map(p => `${p.name} (${spec(p.href)})`)
if (unexplained.length) throw Error('supported, planned or out? ' + unexplained.join(', '))
for (const names of Object.values(scope.testedElsewhere))
  for (const name of names) if (!module.has(name)) throw Error('tested elsewhere but not supported: ' + name)
const reason = new Map([...properties.values()].filter(p => statusOf(p).status !== 'supported').map(p => [p.name, statusOf(p).why]))
// (at-rules, selectors and functions: listed supported, planned or out; a prefixed or compat one quietly ignored)
const others = {}
for (const [key, list] of [['atRules', css.atrules], ['selectors', css.selectors], ['functions', css.functions]]) {
  const known = new Map(list.map(x => [x.name, x]))
  const r = scope[key]
  const status = statusesOf({planned: r.planned, out: r.out}, known, key)
  for (const name of r.supported) {
    if (!known.has(name)) throw Error(`no such ${key}: ${name}`)
    if (status.has(name)) throw Error('supported and ' + status.get(name).status + ': ' + name)
    status.set(name, {status: 'supported'})
  }
  for (const x of known.values()) if (!status.has(x.name) && (compat(x.name) || scope.compat.specs.includes(spec(x.href))))
    status.set(x.name, {status: 'compat', why: scope.compat.why})
  const left = [...known.keys()].filter(n => !status.has(n))
  if (left.length) throw Error(`${key}: supported, planned or out? ` + left.join(' '))
  others[key] = status
}

const syntax = p => scope.overrides[p.name]?.syntax ?? p.syntax ?? null
const chosen = [...module.keys()].sort().map(name => {
  const p = properties.get(name)
  for (const l of scope.overrides[name]?.longhands ?? p.longhands ?? []) if (!module.has(l)) throw Error(`${name}'s longhand ${l} is out of scope`)
  const alias = scope.overrides[name]?.alias ?? p.legacyAliasOf ?? null
  if (alias && !module.has(alias)) throw Error(`${name} aliases ${alias}, out of scope`)
  return {
    name, module: module.get(name), href: scope.overrides[name]?.href ?? p.href,
    syntax: syntax(p), initial: scope.overrides[name]?.initial ?? p.initial ?? null,
    inherited: /^yes\b/.test(scope.overrides[name]?.inherited ?? p.inherited ?? '') ? true : /^no\b/.test(scope.overrides[name]?.inherited ?? p.inherited ?? '') ? false : null,
    appliesTo: p.appliesTo ?? null, percentages: p.percentages ?? null,
    computed: p.computedValue ?? null, animation: scope.overrides[name]?.animation ?? p.animationType ?? null,
    longhands: scope.overrides[name]?.longhands ?? p.longhands ?? [], alias
  }
})
// (a legacy name has its property's definition; a shorthand inherits as all its longhands do)
const byChosen = new Map(chosen.map(p => [p.name, p]))
for (const p of chosen) if (p.module === 'compat') p.syntax = byChosen.get(p.alias).syntax
for (const p of chosen) if (p.alias)
  for (const k of ['initial', 'inherited', 'appliesTo', 'percentages', 'computed', 'animation'])
    if (p[k] == null) p[k] = byChosen.get(p.alias)[k]
for (const p of chosen) if (p.inherited == null && p.longhands.length) {
  const flags = new Set(p.longhands.map(l => byChosen.get(l).inherited))
  if (flags.size === 1) p.inherited = [...flags][0]
}
const descriptors = css.atrules.filter(a => at.includes(a.name))
  .flatMap(a => a.descriptors.map(d => ({rule: a.name, name: d.name, syntax: d.syntax ?? null, initial: d.initial ?? null})))

// The named types the grammars reference, all the way down. A name defined
// again for some properties or types (webref's `for`: clip's rect(), grid's
// repeat()) is taken in their context, as CssProperties.type does; `<'p'>`
// of a property out of scope is kept as the type "'p'".
const defs = new Map()
for (const x of [...css.types, ...css.functions]) defs.set(x.name, [...defs.get(x.name) ?? [], x])
for (const [name, o] of Object.entries(scope.types)) {
  const d = defs.get(name)?.find(d => !d.for)
  // (a type webref references but doesn't define: scope.json's)
  if (!d) defs.set(name, [{name, syntax: o.syntax, href: o.href ?? null}])
  else d.syntax = o.syntax
}
const scoped = new Set([...defs.values()].flat().flatMap(d => d.for ?? []))
const pick = (name, context) => {
  const all = defs.get(name)
  return all && (all.find(d => d.for?.some(f => context.includes(f))) ?? all.find(d => !d.for) ?? all[0])
}
const named = new Map(), missing = new Set(), seen = new Set()
const queue = [...chosen.map(p => [p.syntax, [p.name]]), ...descriptors.map(d => [d.syntax, [d.rule, d.name]])]
while (queue.length) {
  const [text, context] = queue.pop()
  if (!text) continue
  for (const [, prop, type] of text.matchAll(/<'([^'\s>]+)'>|<([A-Za-z][\w+-]*(?:\(\))?)/g)) {
    if (prop && module.has(prop)) continue
    const name = prop ? `'${prop}'` : type
    const def = prop ? properties.get(prop) : pick(type, context)
    if (!def) {
      missing.add(name)
      continue
    }
    const inner = [...context, prop ?? (type.endsWith('()') ? type : `<${type}>`)].filter(c => scoped.has(c))
    const key = name + ' ' + [...new Set(inner)].sort().join(' ')
    if (seen.has(key)) continue
    seen.add(key)
    named.set(def, {name, scope: prop ? [] : def.for ?? [], syntax: def.syntax ?? null, href: def.href})
    queue.push([def.syntax, [context[0], ...inner]])
  }
}
if (missing.size) throw Error('undefined types: ' + [...missing].join(' '))
const primitives = [...named.values()].filter(t => t.syntax == null).map(t => t.name)
const unlisted = primitives.filter(n => !scope.primitives[n])
if (unlisted.length) throw Error('types without a grammar (scope.json primitives?): ' + unlisted.join(' '))

const s = x => x == null ? 'null' : JSON.stringify(x)
const list = xs => '[' + xs.map(s).join(', ') + ']'

// CssPacked's encoding (CssPacked.hx): unsigned numbers as base-64
// digits, ints zigzagged, strings interned; as a Haxe string literal
function packed() {
  let out = ''
  const pool = new Map()
  const w = {
    uint(n) {
      n >>>= 0
      while (n >= 63) { out += String.fromCharCode(64 + (n & 63)); n >>>= 6 }
      out += String.fromCharCode(1 + n)
    },
    int: n => w.uint(((n << 1) ^ (n >> 31)) >>> 0),
    bool: b => w.uint(b ? 1 : 0),
    str(x) {
      if (pool.has(x)) return w.uint(pool.get(x) + 1)
      w.uint(0)
      const ascii = [...x].every((_, i) => x.charCodeAt(i) >= 1 && x.charCodeAt(i) <= 127)
      w.uint(ascii ? x.length * 2 : x.length * 2 + 1)
      if (ascii) out += x
      else for (let i = 0; i < x.length; i++) w.uint(x.charCodeAt(i))
      pool.set(x, pool.size)
    },
    nstr(x) { w.bool(x != null); if (x != null) w.str(x) },
    list(xs, f) { w.uint(xs.length); for (const x of xs) f(x) },
    literal: () => '"' + [...out].map(c => {
      const k = c.charCodeAt(0)
      return c === '"' ? '\\"' : c === '\\' ? '\\\\' : c === '$' ? '$' : k < 32 || k === 127 ? '\\x' + k.toString(16).padStart(2, '0') : c
    }).join('') + '"'
  }
  return w
}
let hx = `package helder.engine.css;

// Generated by generate.mjs (beside it) from @webref/css ${version} (MIT; the
// grammars and prose are the CSS specs', W3C's): scope.json's properties,
// the types and functions their grammars reference, and the descriptors of
// ${at.join(', ')}. Inputs and hash: manifest.json.
typedef CssPropertyData = {
\tname:String,
\tmodule:String,
\thref:String,
\tsyntax:String,
\tinitial:Null<String>,
\tinherited:Null<Bool>,
\tappliesTo:Null<String>,
\tpercentages:Null<String>,
\tcomputed:Null<String>,
\tanimation:Null<String>,
\tlonghands:Array<String>,
\talias:Null<String>
}

typedef CssType = {name:String, scope:Array<String>, syntax:Null<String>, href:Null<String>}
typedef CssDescriptor = {rule:String, name:String, syntax:Null<String>, initial:Null<String>}

@:hxmc.memo
class CssData {
\tpublic static final properties:Array<CssPropertyData> = [
`
hx += chosen.map(p => `\t\t{name: ${s(p.name)}, module: ${s(p.module)}, href: ${s(p.href)}, syntax: ${s(p.syntax)}, initial: ${s(p.initial)}, inherited: ${p.inherited}, appliesTo: ${s(p.appliesTo)}, percentages: ${s(p.percentages)}, computed: ${s(p.computed)}, animation: ${s(p.animation)}, longhands: ${list(p.longhands)}, alias: ${s(p.alias)}}`).join(',\n')
hx += '\n\t];\n\n\tpublic static final types:Array<CssType> = [\n'
const typeList = [...named.values()].sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : a.scope.length - b.scope.length)
hx += typeList.map(t => `\t\t{name: ${s(t.name)}, scope: ${list(t.scope)}, syntax: ${s(t.syntax)}, href: ${s(t.href)}}`).join(',\n')
hx += '\n\t];\n\n\tpublic static final descriptors:Array<CssDescriptor> = [\n'
hx += descriptors.map(d => `\t\t{rule: ${s(d.rule)}, name: ${s(d.name)}, syntax: ${s(d.syntax)}, initial: ${s(d.initial)}}`).join(',\n')
hx += '\n\t];\n}\n'
fs.writeFileSync(out + '/CssData.hx', hx)

// ---- the run time's table: what parsing and computing need, no prose
// (as data, CssPacked's: read when first asked)
const tw = packed()
// (a shorthand's initial value is its longhands': prose, left out; box-shadow is stored whole)
tw.list(chosen, p => {
  tw.str(p.name); tw.str(p.syntax); tw.nstr(p.longhands.length && p.name !== 'box-shadow' || p.name === 'all' ? null : p.initial)
  tw.uint(p.inherited == null ? 2 : p.inherited ? 1 : 0); tw.list(p.longhands, tw.str); tw.nstr(p.alias)
})
tw.list(typeList, t => { tw.str(t.name); tw.list(t.scope, tw.str); tw.nstr(t.syntax) })
let table = `package helder.engine.css;

// Generated by generate.mjs (beside it) from @webref/css ${version}: what
// the run time needs of CssData (the grammars, initial values, inheritance,
// longhands, legacy names), without its prose and links; as data
// (CssPacked), read when first asked.
@:structInit class CssDefinition {
	public var name:String;
	public var syntax:String;
	public var initial:Null<String>;
	public var inherited:Null<Bool>;
	public var longhands:Array<String>;
	public var alias:Null<String>;
}
@:structInit class CssTypeDefinition {
	public var name:String;
	public var scope:Array<String>;
	public var syntax:Null<String>;
}

@:hxmc.memo
class CssTable {
\t@:isVar public static var properties(get, null):Array<CssDefinition>;
\t@:isVar public static var types(get, null):Array<CssTypeDefinition>;

\tstatic function get_properties():Array<CssDefinition> {
\t\tif (properties == null) read();
\t\treturn properties;
\t}

\tstatic function get_types():Array<CssTypeDefinition> {
\t\tif (types == null) read();
\t\treturn types;
\t}

\tstatic function read() {
\t\tvar r = new CssPacked(DATA);
\t\tproperties = r.list(() -> {
\t\t\tvar name = r.str(), syntax = r.str(), initial = r.nstr(), inherited:Null<Bool> = switch r.uint() {
\t\t\t\tcase 0: false;
\t\t\t\tcase 1: true;
\t\t\t\tcase _: null;
\t\t\t}
\t\t\tvar longhands = r.strs();
\t\t\t({name: name, syntax: syntax, initial: initial, inherited: inherited, longhands: longhands, alias: r.nstr()} : CssDefinition);
\t\t});
\t\ttypes = r.list(() -> {
\t\t\tvar name = r.str(), scope = r.strs();
\t\t\t({name: name, scope: scope, syntax: r.nstr()} : CssTypeDefinition);
\t\t});
\t}

\tstatic inline final DATA = ${tw.literal()};
}
`
fs.writeFileSync(out + '/CssTable.hx', table)

// ---- computed styles' storage (styles.json): ids, groups, typed values
const styles = JSON.parse(fs.readFileSync(out + '/styles.json', 'utf8'))
const typeSyntax = new Map()
for (const t of typeList) if (t.syntax != null && (!typeSyntax.has(t.name) || !t.scope.length)) typeSyntax.set(t.name, t.syntax)
// (and Sizing 4's contain-intrinsic-block-size and -inline-size)
const isLogical = p => (p.module === 'css-logical-1' || /^contain-intrinsic-(block|inline)-size$/.test(p.name)) && !p.longhands.length
const stored = chosen.filter(p => !p.alias && (!p.longhands.length || p.name === 'box-shadow') && !isLogical(p) && !styles.unstored[p.name])
const logical = chosen.filter(isLogical)
const groupOf = new Map()
const groupNames = Object.keys(styles.groups)
for (const [g, def] of Object.entries(styles.groups))
  for (const name of def.properties) {
    const p = byChosen.get(name)
    if (!p) throw Error(`styles.json: ${name} isn't in scope`)
    if (groupOf.has(name)) throw Error(`styles.json: ${name} is in two groups`)
    if ((p.inherited === true) !== def.inherited) throw Error(`styles.json: ${name} ${p.inherited ? 'inherits' : "doesn't inherit"}, its group ${g} doesn't`)
    groupOf.set(name, g)
  }
const ungrouped = stored.filter(p => !groupOf.has(p.name)).map(p => p.name)
if (ungrouped.length) throw Error('styles.json: in no group: ' + ungrouped.join(' '))
for (const name of groupOf.keys()) if (!stored.some(p => p.name === name)) throw Error(`styles.json: ${name} isn't stored`)

// (a grammar's top-level alternatives, each a keyword, a length, a number,
// a colour or something else, types looked through)
function alternatives(text) {
  const out = []
  let depth = 0, cur = ''
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '[' || c === '(') depth++
    else if (c === ']' || c === ')') depth--
    if (depth === 0 && c === '|' && text[i + 1] !== '|' && text[i - 1] !== '|') {
      out.push(cur.trim())
      cur = ''
    } else cur += c
  }
  out.push(cur.trim())
  return out
}
function atoms(text, seen = new Set()) {
  const out = []
  for (let a of alternatives(text)) {
    const inner = /^\[(.*)\]$/.exec(a)
    if (inner && balanced(inner[1])) {
      out.push(...atoms(inner[1].trim(), seen))
      continue
    }
    let m
    if (/^[a-zA-Z][\w-]*$/.test(a)) out.push('kw:' + a.toLowerCase())
    // (a function: its values kept aside, CssGroup's others)
    else if (/^<[\w-]+\(\)>$/.test(a) || oneFunction(a)) out.push('X')
    else if ((m = /^<'([\w-]+)'>$/.exec(a)) && byChosen.has(m[1]) && !seen.has(m[1])) out.push(...atoms(byChosen.get(m[1]).syntax, new Set([...seen, m[1]])))
    else if ((m = /^<([\w-]+)(?:\s*\[[^\]]*\])?>$/.exec(a))) {
      const n = m[1]
      if (['length', 'length-percentage', 'percentage'].includes(n)) out.push('L')
      else if (['number', 'integer'].includes(n)) out.push(n === 'integer' ? 'I' : 'N')
      else if (n === 'color') out.push('C')
      else if (typeSyntax.has(n) && !seen.has(n)) out.push(...atoms(typeSyntax.get(n), new Set([...seen, n])))
      else out.push('F')
    } else out.push('F')
  }
  return out
}
function oneFunction(t) {
  const m = /^[\w-]+\(/.exec(t)
  if (!m || !t.endsWith(')')) return false
  let d = 0
  for (let i = m[0].length - 1; i < t.length; i++) {
    if (t[i] === '(') d++
    else if (t[i] === ')' && --d === 0) return i === t.length - 1
  }
  return false
}
function balanced(t) {
  let d = 0
  for (const c of t) {
    if (c === '[') d++
    else if (c === ']' && --d < 0) return false
  }
  return d === 0
}
function kindOf(p) {
  const all = atoms(p.syntax)
  const keywords = [...new Set(all.filter(a => a.startsWith('kw:')).map(a => a.slice(3)))]
  const has = new Set(all.filter(a => !a.startsWith('kw:') && a !== 'X'))
  let kind = styles.kinds[p.name]
  if (!kind)
    kind = has.size === 0 ? 'keyword'
      : (has.has('N') || has.has('I')) && !has.has('L') && !has.has('C') && !has.has('F') ? 'number'
      : has.has('L') && [...has].every(a => a === 'L' || a === 'N' || a === 'I') ? 'length'
      : has.size === 1 && has.has('C') ? 'color'
      : 'terms'
  return {kind, keywords, integer: has.has('I') && !has.has('N')}
}

const pascal = n => n.split('-').filter(w => w).map(w => w[0].toUpperCase() + w.slice(1)).join('')
const camel = n => { const x = pascal(n); const c = x[0].toLowerCase() + x.slice(1); return c === 'continue' ? 'continues' : c }
const ids = [...stored, ...logical].sort((a, b) => a.name < b.name ? -1 : 1)
const idOf = new Map(ids.map((p, i) => [p.name, i]))
const info = new Map(stored.map(p => [p.name, kindOf(p)]))
const impactOf = name => styles.impact[name] ?? styles.groups[groupOf.get(name)].impact
// (logical to physical, horizontal-tb: block-start top, block-end bottom, inline-start left (rtl: right))
const physical = (name, rtl) => name
  .replace(/^(min-|max-|contain-intrinsic-)?inline-size$/, (_, m) => (m ?? '') + 'width').replace(/^(min-|max-|contain-intrinsic-)?block-size$/, (_, m) => (m ?? '') + 'height')
  .replace(/^inset-/, '').replace(/^border-(start|end)-(start|end)-radius$/, (_, b, i) => `border-${b === 'start' ? 'top' : 'bottom'}-${(i === 'start') !== rtl ? 'left' : 'right'}-radius`)
  .replace('block-start', 'top').replace('block-end', 'bottom')
  .replace('inline-start', rtl ? 'right' : 'left').replace('inline-end', rtl ? 'left' : 'right')
for (const p of logical) for (const rtl of [false, true]) if (!info.has(physical(p.name, rtl))) throw Error(`${p.name}: no physical ${physical(p.name, rtl)}`)

let prop = `package helder.engine.css;

import helder.core.Color;

// Generated by generate.mjs (beside it) from scope.json and styles.json:
// every longhand the cascade stores, and the logical ones it maps to them,
// by id.
enum abstract CssProperty(Int) to Int {
${ids.map((p, i) => `\tvar ${pascal(p.name)} = ${i};`).join('\n')}
}
`
fs.writeFileSync(out + '/CssProperty.hx', prop)

const kindCode = {keyword: 0, number: 1, length: 2, color: 3, display: 4, terms: 5}
// (a property's animation type from webref's prose: discrete, by computed value, not animatable, a repeatable list)
const ANIMATION = {discrete: 0, value: 1, none: 2, list: 3}
function animationCode(p) {
  const given = styles.animations?.[p.name]
  if (given) return ANIMATION[given]
  const a = (p.animation ?? '').toLowerCase()
  if (a.startsWith('not animatable')) return ANIMATION.none
  if (a === 'discrete' || a.startsWith('see § 2.9')) return ANIMATION.discrete
  if (a === 'repeatable list' || a.startsWith('as for background-position')) return ANIMATION.list
  if (/computed value|^number$|^as |see prose|shadow list|transform list|slerp|list lengths match/.test(a)) return ANIMATION.value
  throw Error(`${p.name}: an animation type to read ("${p.animation}"): styles.json's animations`)
}
const impactCode = {layout: 0, text: 1, paint: 2, composite: 3, none: 4}
let meta = `package helder.engine.css;

import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;

// Generated by generate.mjs (beside it) from scope.json and styles.json:
// what a change to a property redoes.
enum abstract CssImpact(Int) {
\tvar Layout;
\t// inherited text that lays text out again
\tvar Text;
\tvar Paint;
\t// opacity and transforms
\tvar Composite;
\tvar None;
}

// Generated by generate.mjs (beside it): each property's name, group (-1: a
// logical one), kind (0 keyword, 1 number, 2 length, 3 colour, 4 display,
// 5 terms), keywords, impact, and a logical one's physical property
// (horizontal-tb, ltr and rtl).
@:hxmc.memo
class CssProperties {
\tpublic static inline var COUNT = ${ids.length};
\t// (as data, CssPacked's, a string each: hxmc runs a static's initializer
\t// only where live code reads that static, so none may lean on another's)
${(() => {
  const col = (decl, write, read) => { const w = packed(); write(w); return `\t${decl} = new CssPacked(${w.literal()}).${read};` }
  const ints = (decl, f) => col(decl, w => w.list(ids, p => w.int(f(p))), 'ints()')
  return [
    col('public static final groups:Array<String>', w => w.list(groupNames, w.str), 'strs()'),
    col('static final names:Array<String>', w => w.list(ids, p => w.str(p.name)), 'strs()'),
    ints('static final group:Array<Int>', p => groupOf.has(p.name) ? groupNames.indexOf(groupOf.get(p.name)) : -1),
    ints('static final kind:Array<Int>', p => info.has(p.name) ? kindCode[info.get(p.name).kind] : -1),
    ints('static final animations:Array<Int>', p => animationCode(info.has(p.name) ? p : byChosen.get(physical(p.name, false)))),
    ints('static final impacts:Array<Int>', p => impactCode[info.has(p.name) ? impactOf(p.name) : impactOf(physical(p.name, false))]),
    col('static final inherited:Array<Bool>', w => w.list(ids, p => w.bool(p.inherited === true)), 'list(r -> r.bool())').replace('.list(r -> r.bool())', '.bools()'),
    ints('static final ltr:Array<Int>', p => info.has(p.name) ? idOf.get(p.name) : idOf.get(physical(p.name, false))),
    ints('static final rtl:Array<Int>', p => info.has(p.name) ? idOf.get(p.name) : idOf.get(physical(p.name, true))),
    col('static final words:Array<Array<String>>', w => w.list(ids, p => w.list(info.has(p.name) && ['keyword', 'number', 'color', 'length'].includes(info.get(p.name).kind) ? info.get(p.name).keywords : [], w.str)), 'lists()'),
    '\t// (each group\'s properties)',
    col('public static final members:Array<Array<Int>>', w => w.list(groupNames, g => w.list(styles.groups[g].properties.map(n => idOf.get(n)), w.int)), 'intLists()')
  ].join('\n')
})()}
\tstatic var byName:Null<Map<String, CssProperty>>;

\t// (an animated custom property's id, past COUNT: CssStyles.animated's)
\tpublic static function custom(name:String, inherits:Bool):Int {
\t\tvar id:Null<Int> = cast of(name);
\t\tif (id == null) {
\t\t\tid = names.push(name) - 1;
\t\t\tbyName.set(name, cast id);
\t\t\tgroup.push(groups.length);
\t\t\tkind.push(5);
\t\t\tanimations.push(1);
\t\t\timpacts.push(cast CssImpact.Layout);
\t\t\tinherited.push(inherits);
\t\t\tltr.push(id);
\t\t\trtl.push(id);
\t\t\twords.push([]);
\t\t}
\t\tinherited[id] = inherits;
\t\treturn id;
\t}

\tpublic static function of(name:String):Null<CssProperty> {
\t\tif (byName == null) byName = [for (k in 0...COUNT) names[k] => cast k];
\t\treturn byName.get(name);
\t}

\tpublic static inline function name(p:CssProperty):String
\t\treturn names[p];

\t// (the group's index in CssStyle, -1 for a logical property)
\tpublic static inline function groupOf(p:CssProperty):Int
\t\treturn group[p];

\tpublic static inline function kindOf(p:CssProperty):Int
\t\treturn kind[p];

\t// (how it animates: 0 discrete, 1 by computed value, 2 not animatable, 3 a repeatable list)
\tpublic static inline function animation(p:CssProperty):Int
\t\treturn animations[p];

\tpublic static inline function impact(p:CssProperty):CssImpact
\t\treturn cast impacts[p];

\tpublic static inline function inherits(p:CssProperty):Bool
\t\treturn inherited[p];

\tpublic static inline function logical(p:CssProperty):Bool
\t\treturn group[p] < 0;

\t// A logical property's physical one for the direction (horizontal-tb); a physical one itself.
\tpublic static inline function physical(p:CssProperty, rtl:Bool):CssProperty
\t\treturn cast (rtl ? rtl_ : ltr_)[p];

\tpublic static inline function keywords(p:CssProperty):Array<String>
\t\treturn words[p];

\t// (a keyword's terms, one array a keyword, shared: never to be changed)
\tpublic static function keywordTerms(p:CssProperty, index:Int):Array<CssTerm> {
\t\tif (terms == null) terms = [for (k in 0...COUNT) [for (w in words[k]) [Keyword(w)]]];
\t\treturn terms[p][index];
\t}

\tstatic var terms:Null<Array<Array<Array<CssTerm>>>>;
}
`
meta = meta.replace('(rtl ? rtl_ : ltr_)[p]', '(rtl ? CssProperties.rtl : CssProperties.ltr)[p]')
fs.writeFileSync(out + '/CssProperties.hx', meta)

// (keyword properties' enums, the keywords' indices: shared where styles.json says)
const enumOf = new Map(), enums = new Map()
for (const [name, i] of info) if (i.kind === 'keyword') {
  const e = styles.enums?.[name] ?? 'Css' + pascal(name)
  const words = JSON.stringify(i.keywords)
  if (enums.has(e) && enums.get(e).words !== words) throw Error(`styles.json: ${e}'s properties have different keywords`)
  enums.set(e, {words, keywords: i.keywords, properties: [...(enums.get(e)?.properties ?? []), name]})
  enumOf.set(name, e)
}
const valueName = k => pascal(k.replace(/^-+/, '').toLowerCase())
let keywordsHx = `package helder.engine.css;

import helder.core.Color;

// Generated by generate.mjs (beside it) from styles.json: the keyword
// properties' computed values (CssGroups' fields), each keyword its index
// in CssProperties.keywords; Other: a value the keywords don't cover (the
// group's others has it).
`
for (const [e, d] of [...enums].sort()) keywordsHx += `
// ${d.properties.join(', ')}
enum abstract ${e}(Int) to Int {
${d.keywords.map((k, i) => `\tvar ${valueName(k)} = ${i};`).join('\n')}
\tvar Other = -2;
}
`
fs.writeFileSync(out + '/CssKeywords.hx', keywordsHx)

// (a group's class: a field per property, typed by its kind)
const fieldType = {keyword: 'Int', number: 'Float', length: 'CssLength', color: 'CssRgba', display: 'CssDisplay', terms: 'Array<CssTerm>'}
const typeOf = p => p.kind === 'keyword' ? enumOf.get(p.name) : fieldType[p.kind]
let groups = `package helder.engine.css;

import helder.engine.css.CssKeywords;
import helder.engine.css.CssProperty;
import helder.engine.css.CssTerm;

// Generated by generate.mjs (beside it) from styles.json: computed styles'
// groups, a field per property, typed by its kind: a keyword as its index
// in CssProperties.keywords (-2: in others), a number unboxed (NaN: a
// keyword, its index in the ...Keyword field), a length, a colour, a
// display decoded, anything else as its terms. Immutable once interned.
`
for (const [g, def] of Object.entries(styles.groups)) {
  const cls = `Css${pascal(g)}Group`
  const ps = def.properties.map(n => ({name: n, id: idOf.get(n), field: camel(n), ...info.get(n)}))
  groups += `
// ${def.inherited ? 'Inherited' : 'Not inherited'}: ${def.properties.join(', ')}.
class ${cls} extends CssGroup {
${ps.map(p => `\tpublic var ${p.field}(default, null):${typeOf(p)};` + (p.kind === 'number' && p.keywords.length ? `\n\tpublic var ${p.field}Keyword(default, null):Int = -1;` : '')).join('\n')}

\t@:allow(helder.engine.css) @:allow(helder.core.css)
\tfunction new() {}

\toverride function copy():CssGroup {
\t\tvar g = new ${cls}();
${ps.map(p => `\t\tg.${p.field} = ${p.field};` + (p.kind === 'number' && p.keywords.length ? ` g.${p.field}Keyword = ${p.field}Keyword;` : '')).join('\n')}
\t\tg.others = others;
\t\treturn g;
\t}

\toverride function set(p:CssProperty, t:Array<CssTerm>, intern:CssIntern) {
\t\tforget(p);
\t\tswitch (p : Int) {
${ps.map(p => `\t\t\tcase ${p.id}: ${setter(p)}`).join('\n')}
\t\t\tcase _:
\t\t}
\t}

\toverride public function terms(p:CssProperty):Array<CssTerm>
\t\treturn switch (p : Int) {
${ps.map(p => `\t\t\tcase ${p.id}: ${getter(p)}`).join('\n')}
\t\t\tcase _: throw 'not in ${g}: ' + CssProperties.name(p);
\t\t}

\toverride function lengthOf(p:CssProperty):Null<CssLength>
\t\treturn switch (p : Int) {
${ps.filter(p => p.kind === 'length').map(p => `\t\t\tcase ${p.id}: ${p.field};`).join('\n')}
\t\t\tcase _: null;
\t\t}

\toverride function rgbaOf(p:CssProperty):Null<CssRgba>
\t\treturn switch (p : Int) {
${ps.filter(p => p.kind === 'color').map(p => `\t\t\tcase ${p.id}: ${p.field};`).join('\n')}
\t\t\tcase _: null;
\t\t}

\toverride function keywordOf(p:CssProperty):Int
\t\treturn switch (p : Int) {
${ps.filter(p => p.kind === 'keyword').map(p => `\t\t\tcase ${p.id}: ${p.field};`).join('\n')}
${ps.filter(p => p.kind === 'number' && p.keywords.length).map(p => `\t\t\tcase ${p.id}: ${p.field}Keyword;`).join('\n')}
\t\t\tcase _: -1;
\t\t}

\toverride function numberOf(p:CssProperty):Float
\t\treturn switch (p : Int) {
${ps.filter(p => p.kind === 'number').map(p => `\t\t\tcase ${p.id}: ${p.field};`).join('\n')}
\t\t\tcase _: Math.NaN;
\t\t}

\toverride function same(o:CssGroup):Bool {
\t\tvar g:${cls} = cast o;
\t\treturn ${ps.map(p => compare(p)).join('\n\t\t\t&& ')} && sameOthers(g);
\t}

\toverride function hash():Int {
\t\tvar h = 17;
${ps.map(p => `\t\th = h * 31 + ${hashOf(p)};`).join('\n')}
\t\treturn h;
\t}
}
`
}
function setter(p) {
  switch (p.kind) {
    case 'keyword': return `${p.field} = cast keyword(p, t);`
    case 'number': return p.keywords.length ? `{${p.field} = number(p, t, ${p.integer}); ${p.field}Keyword = numberKeyword(p, t);}` : `${p.field} = number(p, t, ${p.integer});`
    case 'length': return `${p.field} = intern.length(t) ?? other(p, t, CssLength.OTHER);`
    case 'color': return `${p.field} = intern.rgba(t) ?? other(p, t, CssRgba.OTHER);`
    case 'display': return `${p.field} = intern.display(t);`
    case 'terms': return `${p.field} = intern.terms(t);`
  }
}
function getter(p) {
  switch (p.kind) {
    case 'keyword': return `(${p.field} : Int) >= 0 ? CssProperties.keywordTerms(p, ${p.field}) : others.get(p);`
    case 'number': return p.keywords.length
      ? `${p.field}Keyword >= 0 ? CssProperties.keywordTerms(p, ${p.field}Keyword) : ${p.field}Keyword == -2 ? others.get(p) : [Number(${p.field}, ${p.integer})];`
      : `others != null && others.exists(p) ? others.get(p) : [Number(${p.field}, ${p.integer})];`
    case 'length': case 'color': return `${p.field}.id < 0 ? others.get(p) : ${p.field}.terms;`
    case 'display': return `${p.field}.terms;`
    case 'terms': return `${p.field};`
  }
}
function compare(p) {
  if (p.kind === 'number') return `(${p.field} == g.${p.field} || ${p.field} != ${p.field} && g.${p.field} != g.${p.field})` + (p.keywords.length ? ` && ${p.field}Keyword == g.${p.field}Keyword` : '')
  return `${p.field} == g.${p.field}`
}
function hashOf(p) {
  switch (p.kind) {
    case 'keyword': return `(${p.field} : Int)`
    case 'number': return `CssGroup.floatHash(${p.field})` + (p.keywords.length ? ` + ${p.field}Keyword` : '')
    case 'length': case 'color': case 'display': return `${p.field}.id`
    case 'terms': return `intern.id(${p.field})`
  }
}
groups = groups.replaceAll('\toverride function hash():Int {', '\toverride function hash(intern:CssIntern):Int {')
// (every group: an instance by index, for CssStyle)
groups += `
class CssGroups {
\tpublic static inline var COUNT = ${groupNames.length};

\tpublic static function make(group:Int):CssGroup
\t\treturn switch group {
${groupNames.map((g, i) => `\t\t\tcase ${i}: new Css${pascal(g)}Group();`).join('\n')}
\t\t\tcase _: throw 'no group ' + group;
\t\t}

\tstatic final INHERITED = ${list(groupNames.map(g => styles.groups[g].inherited)).replaceAll('"', '')};

\tpublic static inline function inherited(group:Int):Bool
\t\treturn INHERITED[group];
}
`
groups += `
// A computed style's groups, typed (CssStyle's): a few pointers, the
// inherited ones its parent's unless something in them is set.
class CssStyleGroups {
${groupNames.map(g => `\tpublic var ${camel(g)}(default, null):Css${pascal(g)}Group;`).join('\n')}

\tfunction group(i:Int):CssGroup
\t\treturn switch i {
${groupNames.map((g, i) => `\t\t\tcase ${i}: ${camel(g)};`).join('\n')}
\t\t\tcase _: throw 'no group ' + i;
\t\t}

\tfunction setGroup(i:Int, g:CssGroup)
\t\tswitch i {
${groupNames.map((g, i) => `\t\t\tcase ${i}: ${camel(g)} = cast g;`).join('\n')}
\t\t\tcase _:
\t\t}
}
`
fs.writeFileSync(out + '/CssGroups.hx', groups)
const kinds = {}
for (const [n, i] of info) kinds[i.kind] = (kinds[i.kind] ?? 0) + 1
console.log('ids', ids.length, 'stored', stored.length, 'logical', logical.length, 'groups', groupNames.length, kinds)

const outBySpec = {}
for (const p of properties.values()) {
  const s = statusOf(p)
  if (s.status !== 'supported') outBySpec[`${s.status}: ${s.why}`] = (outBySpec[`${s.status}: ${s.why}`] ?? 0) + 1
}
// (media features: webref lists none, scope.json's own list)
const mediaFeatures = new Map()
{
  const m = scope.mediaFeatures
  for (const name of m.supported) mediaFeatures.set(name, {status: 'supported'})
  for (const [s, lists] of [['planned', m.planned], ['out', m.out]])
    for (const [why, names] of Object.entries(lists)) for (const name of names) {
      if (mediaFeatures.has(name)) throw Error('listed twice: ' + name)
      mediaFeatures.set(name, {status: s, why})
    }
}
// (support.json: the statuses flat, a code each ("s" supported, "c" compat, "p" or "o" and the index of its reason), and
// each property's spec: what CssSupport checks a build's CSS against, and SUPPORT.md's rows)
const reasons = [], reasonAt = new Map()
const code = s => {
  if (s.status === 'supported') return 's'
  if (s.status === 'compat') return 'c'
  if (!reasonAt.has(s.why)) reasonAt.set(s.why, reasons.push(s.why) - 1)
  return s.status[0] + reasonAt.get(s.why)
}
const flat = map => Object.fromEntries([...map].sort((a, b) => a[0] < b[0] ? -1 : 1).map(([n, s]) => [n, code(s)]))
const support = {
  about: 'Generated by generate.mjs from scope.json and @webref/css ' + version + ': each name\'s status, s supported, c compat (ignored quietly), p or o planned or out and the index of its reason',
  properties: Object.fromEntries([...properties.values()].sort((a, b) => a.name < b.name ? -1 : 1).map(p => [p.name, [code(statusOf(p)), module.get(p.name) ?? spec(p.href)]])),
  atRules: flat(others.atRules), selectors: flat(others.selectors), functions: flat(others.functions),
  mediaFeatures: flat(mediaFeatures), reasons
}
fs.writeFileSync(out + '/support.json', '{\n' + Object.entries(support).map(([k, v]) => '  ' + JSON.stringify(k) + ': ' + JSON.stringify(v)).join(',\n') + '\n}\n')
const counts = {
  properties: chosen.length, types: typeList.length,
  primitives: typeList.filter(t => t.syntax == null).length,
  descriptors: descriptors.length, out: [...properties.keys()].length - chosen.length
}
fs.writeFileSync(manifestFile, JSON.stringify({version, url, sha256, license: 'MIT', counts, out: outBySpec}, null, 2) + '\n')
console.log(counts)

function sh(cmd, args) {
  const r = spawnSync(cmd, args, {encoding: 'utf8'})
  if (r.status !== 0) throw Error(`${cmd}: ${r.stderr}`)
}
