#!/usr/bin/env node
// Hand-written target code: what the design in helder/js/eval/jit/DESIGN.md
// would emit for a hot part of a corpus program, written by hand, next to
// what V8 (at each tier) and helder-js execute for the same work on the same
// input. Steady instructions per unit of work (a token, ...), from callgrind,
// main thread only: (Ir at LONG rounds - Ir at SHORT) / (LONG - SHORT) / units (a kernel's own rounds where
// its engines tier up later).
//
//   node apps/js/jitdb/target/target.mjs [--kernels=acorn-words] [--engines=c-baseline,c-opt,hxmc-opt,v8-sparkplug,...,helder]
//
// Also helder-interp (helder-js --jitless) and v8-ignition (node --jitless), and the engines build-engines.mjs builds:
// ant, ant-mir, ant-interp, libjs and libjs-interp (ENGINES.md)
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {build as buildCorpus, installNode, OUT, ROOT, V8_NODE} from '../corpus.mjs'
import {valgrind, threadFiles, jsThreadFirst, ENGINES} from '../engines.mjs'

const HERE = import.meta.dirname
const DIR = path.join(OUT, 'target')
const NPM = path.join(OUT, 'npm')
const SHORT = 5, LONG = 15

function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, {encoding: 'utf8', maxBuffer: 1 << 28, ...opts})
  if (r.status !== 0) throw new Error(`${cmd} ${args.join(' ')}:\n${r.stdout}\n${r.stderr}`)
  return r.stdout
}

// each kernel: its input (a file of text both sides read), its JS workload
// (one round: returns "units:checksum"), its hand-written C (one file, reads
// the input, takes the rounds as argv[2], prints the same line)
export const KERNELS = {
  // acorn's tokenizer on identifiers and keywords: skipSpace, readWord1,
  // readWord (its keyword regexp, getKeyword), finishToken with locations,
  // updateContext, new Token. The input: the words of parse5's bundle, in
  // order, one space or newline apart (no function/class: they push token
  // contexts that nothing here pops).
  'acorn-words': {
    async input() {
      const {tokenizer, tokTypes} = await import(path.join(NPM, 'node_modules/acorn/dist/acorn.mjs'))
      const src = fs.readFileSync(path.join(NPM, 'src/parse5.bundle.js'), 'utf8')
      let out = '', last = 0
      for (const t of tokenizer(src, {ecmaVersion: 'latest', sourceType: 'module'})) {
        const word = t.type === tokTypes.name || (t.type.keyword && t.type !== tokTypes._function && t.type !== tokTypes._class)
        if (word && /^[\x21-\x7e]+$/.test(t.value) && src.slice(t.start, t.end) == t.value) {
          if (out) out += src.slice(last, t.start).includes('\n') ? '\n' : ' '
          out += t.value
        }
        last = t.end
      }
      return out + '\n'
    },
    js: `import {tokenizer, tokTypes} from 'acorn'
export function work(input) {
  const t = tokenizer(input, {ecmaVersion: 'latest', locations: true})
  let n = 0, sum = 0
  for (;;) {
    const tok = t.getToken()
    if (tok.type === tokTypes.eof) break
    n++
    sum = (sum + tok.end + tok.loc.start.line + tok.loc.end.column + tok.value.length + (tok.type.keyword ? 7 : 0)) | 0
  }
  return n + ':' + sum
}`,
    c: 'acorn-words.c',
    hx: 'AcornWords.hx'
  },
  // React's server renderer on the corpus program's table cells: Cell with
  // React's own createElement, then pushStartInstance (its switch on the
  // tag), pushStartGenericElement (startChunkForTag, the props' for-in,
  // pushAttribute, pushStringAttribute, escapeTextForBrowser), endChunkForTag,
  // the chunks joined. The renderer's functions are taken verbatim from
  // react-dom's build when the kernel is prepared (reactDom). The input:
  // rows and columns.
  'react-cells': {
    async input() {
      return '200 8\n'
    },
    get js() {
      return `import React from 'react'
var hasOwnProperty = Object.prototype.hasOwnProperty,
  matchHtmlRegExp = /["'&<>]/,
  VALID_TAG_REGEX = /^[a-zA-Z][a-zA-Z:_\\.\\-\\d]*$/,
  validatedTagCache = new Map(),
  endTagCache = new Map()
${reactDom(['escapeTextForBrowser', 'pushStringAttribute', 'pushAttribute', 'pushViewTransitionAttributes', 'pushInnerHTML',
  'startChunkForTag', 'pushStartGenericElement', 'pushStartInstance', 'endChunkForTag'])}
const h = React.createElement
function Cell({v}) { return h('td', {className: v % 2 ? 'odd' : 'even'}, String(v)) }
const formatContext = {insertionMode: 0, selectedValue: null, tagScope: 0, viewTransition: null}
export function work(input) {
  const [rows, cols] = input.split(' ').map(Number)
  const target = []
  let n = 0
  for (let i = 0; i < rows; i++)
    for (let c = 0; c < cols; c++) {
      const el = Cell({v: i * cols + c})
      pushStartInstance(target, el.type, el.props, null, null, null, null, formatContext, false)
      target.push(endChunkForTag(el.type))
      n++
    }
  const s = target.join('')
  return n + ':' + s.length + ':' + s.charCodeAt(s.length >> 1)
}`
    },
    // (V8 tiers its larger functions up later than acorn's)
    rounds: [20, 40],
    c: 'react-cells.c',
    hx: 'ReactCells.hx'
  }
}

// functions of react-dom's server build, verbatim (function name(...) {...}, to
// its closing brace at the start of a line)
function reactDom(names) {
  const src = fs.readFileSync(path.join(NPM, 'node_modules/react-dom/cjs/react-dom-server-legacy.browser.production.js'), 'utf8')
  return names.map(n => {
    const at = src.indexOf(`\nfunction ${n}(`)
    if (at < 0) throw new Error(`react-dom: no function ${n}`)
    return src.slice(at + 1, src.indexOf('\n}\n', at) + 2)
  }).join('\n')
}

async function prepare(name, engines) {
  const k = KERNELS[name]
  fs.mkdirSync(DIR, {recursive: true})
  const input = path.join(DIR, `${name}.txt`)
  fs.writeFileSync(input, await k.input())
  // (the JS side: one bundle, the input inline as a string, rounds at its end)
  const src = path.join(NPM, 'src')
  fs.writeFileSync(path.join(src, `target-${name}-input.js`), `export default ${JSON.stringify(fs.readFileSync(input, 'utf8'))}\n`)
  fs.writeFileSync(path.join(src, `target-${name}.mjs`), k.js + `
import input from './target-${name}-input.js'
globalThis.__jitdb = n => {
  let r
  for (let i = 0; i < n; i++) r = work(input)
  console.log('target ${name} ' + n + ' ' + r)
}
`)
  const bundled = path.join(DIR, `${name}.base.js`)
  run('bun', ['build', path.join(src, `target-${name}.mjs`), '--format=esm', '--target=browser', `--outfile=${bundled}`,
    // (as a site ships it: React and the rest pick their production builds)
    "--define", "process.env.NODE_ENV=\"production\""], {cwd: NPM})
  const rounds = k.rounds ?? [SHORT, LONG]
  for (const n of rounds) fs.writeFileSync(path.join(DIR, `${name}.${n}.mjs`), fs.readFileSync(bundled, 'utf8') + `__jitdb(${n});\n`)
  // (the C side, as each tier would emit it: TIER 1 baseline, every access through its side-table inline
  // cache; TIER 2 optimizing, feedback's shapes and slots as constants. -O2 with no vectorizing a JIT wouldn't do.)
  const exe = {}
  for (const [tier, e] of fs.existsSync(path.join(HERE, k.c)) ? [[1, 'c-baseline'], [2, 'c-opt']] : []) {
    exe[e] = path.join(DIR, `${name}-${e}`)
    run('cc', ['-O2', '-fno-tree-vectorize', `-DTIER=${tier}`, '-o', exe[e], path.join(HERE, k.c)])
  }
  // (the optimizing tier again, in Haxe on raw memory, compiled by hxmc: what hxmc's back end makes of it)
  if (k.hx && engines.includes('hxmc-opt') && fs.existsSync(path.join(HERE, k.hx))) {
    exe['hxmc-opt'] = path.join(DIR, `${name}-hxmc-opt`)
    // HXMC_BIN: a compiler built from the hxmc submodule (hxmc/bin/hxmc/hxmc), else npm's
    let cmd = [process.execPath, path.join(ROOT, 'node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs')], env = process.env
    if (process.env.HXMC_BIN) {
      const bin = path.resolve(process.env.HXMC_BIN)
      let src = path.dirname(bin)
      while (!fs.existsSync(path.join(src, 'haxe/upstream/std'))) src = path.dirname(src)
      cmd = [bin]
      env = {...env, HAXE_STD_PATH: path.join(src, 'haxe/upstream/std'), HXMC_STD: path.join(src, 'bin/hxmc/std'), HXMC_RT_DIR: path.join(src, 'bin/hxmc/rt')}
    }
    run(cmd[0], [...cmd.slice(1), '-cp', HERE, '-main', path.basename(k.hx, '.hx'),
      '-dce', 'full', '-D', 'hxmc.libc=glibc', '--custom-target', `hxmc=${exe['hxmc-opt']}`], {cwd: ROOT, env})
  }
  return {input, exe, rounds}
}

// main thread's instructions (ant's and LibJS's: the thread that ran the script)
function mainIr(outBase, pid, jsFirst) {
  const t = jsFirst ? jsThreadFirst(threadFiles(outBase, pid)) : threadFiles(outBase, pid)
  let ir = 0
  for (const f of t) {
    // (callgrind also leaves a file with no thread's data in it)
    const m = f.thread == 1 && fs.readFileSync(f.file, 'utf8').match(/^(?:summary|totals): (\d+)/m)
    if (m) ir = Number(m[1])
    fs.rmSync(f.file, {force: true})
  }
  return ir
}

function measure(engine, name, files, work) {
  const res = {}, [short, long] = files.rounds
  for (const n of [short, long]) {
    const base = path.join(work, `${engine}-${name}-${n}`)
    const js = path.join(DIR, `${name}.${n}.mjs`)
    let r
    if (files.exe[engine]) r = valgrind(base, files.exe[engine], [files.input, String(n)])
    // (its compiles waited for, as V8's: on the worker, where one lands moved the count by a third between runs)
    else if (engine == 'helder') r = valgrind(base, ENGINES.helder.bin, [js], {RT_GC_THREADS: '1', HELDER_MIR_ASYNC: '0'})
    // (the interpreters alone, to compare with ant's and LibJS's)
    else if (engine == 'helder-interp') r = valgrind(base, ENGINES.helder.bin, ['--jitless', js], {RT_GC_THREADS: '1'})
    // (ant, LibJS: as engines.mjs runs them)
    else if (ENGINES[engine]?.args) r = valgrind(base, ENGINES[engine].bin, [...ENGINES[engine].args, js], ENGINES[engine].env)
    else r = valgrind(base, V8_NODE, [...V8_FLAGS[engine], js])
    if (ENGINES[engine]?.args) fs.rmSync(`/tmp/perf-${r.pid}.map`, {force: true})
    // (LibJS's js prints a string as its REPL would, quoted)
    const line = r.stdout.trim().split('\n').pop().replace(/^"(.*)"$/, '$1')
    res[n] = {ir: mainIr(base, r.pid, !!ENGINES[engine]?.args), line}
  }
  const [, , , out] = res[long].line.split(' ')
  const units = Number(out.split(':')[0])
  return {engine, line: res[long].line, units, perUnit: (res[long].ir - res[short].ir) / (long - short) / units}
}

// (compiles on the main thread: under valgrind the compile threads hardly run, and a tier's code would land
// inside the rounds measured, or not at all; done this way they come in the warm-up rounds)
const V8_SYNC = ['--no-concurrent-recompilation', '--no-concurrent-sparkplug']
const V8_FLAGS = {v8: V8_SYNC, 'v8-sparkplug': [...V8_SYNC, '--max-opt=1'], 'v8-maglev': [...V8_SYNC, '--max-opt=2'], 'v8-ignition': ['--jitless']}

if (import.meta.main ?? process.argv[1] == import.meta.filename) {
  const arg = (k, d) => process.argv.find(a => a.startsWith(`--${k}=`))?.split('=')[1] ?? d
  const kernels = arg('kernels', Object.keys(KERNELS).join(',')).split(',')
  const engines = arg('engines', 'c-baseline,c-opt,hxmc-opt,v8-sparkplug,v8-maglev,v8,helder').split(',')
  // (the corpus's npm packages and parse5's bundle: built once, not while a collection reads them)
  if (!fs.existsSync(path.join(NPM, 'src/parse5.bundle.js'))) buildCorpus()
  installNode()
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'jitdb-target-'))
  for (const name of kernels) {
    const files = await prepare(name, engines)
    console.log(`\n## ${name}: steady instructions per unit\n\n| engine | per unit | vs v8 | output |\n|---|---:|---:|---|`)
    const rows = engines.map(e => { const r = measure(e, name, files, work); console.error(`${e}: ${r.perUnit.toFixed(1)}`); return r })
    const v8 = rows.find(r => r.engine == 'v8')?.perUnit
    for (const r of rows) console.log(`| ${r.engine} | ${r.perUnit.toFixed(1)} | ${v8 ? (r.perUnit / v8).toFixed(2) + '×' : '-'} | ${r.line} |`)
    const outs = new Set(rows.map(r => r.line.split(' ').slice(2).join(' ')))
    if (outs.size > 1) console.log(`\n**outputs differ**`)
  }
  fs.rmSync(work, {recursive: true, force: true})
}
