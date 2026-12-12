#!/usr/bin/env node
// Where helder-js's steady state goes, per unit of work: callgrind's count of each machine instruction MirJit wrote,
// joined with the bytecode op, pc and memory class it came from (MirJob.map, from --print-code) and with what the
// instruction is (objdump); and the natives around it, by bucket. Run at a short and a long round count; the
// difference over the rounds between, per unit, is the steady state.
//
//   node apps/js/jitdb/mix.mjs --kernel=react-cells --units=1600 [--short=20 --long=40] [--bin=bin/jitdb/helder-js]
//   node apps/js/jitdb/mix.mjs --kernel=acorn-words --units=21048 --short=5 --long=15 [--top=30] [--json]
//   ... --keep=DIR    keep the runs (callgrind files, traces) in DIR; --from=DIR reads them again without running
//   ... --fn=TEXT     the functions whose name and line hold TEXT (e.g. 341:21): their own count by op, their calls
//
// The map's op names carry a tag for stretches that are one thing: op#box (a number boxed: the small ints' table
// or a young bump allocation), op#unbox, op#bail (a bail's flush and status), op#step (an op given to Haxe through
// mir_call: the slots flushed, the call, the references read back), op#wb (a reference field's store and its write
// barrier). Loads and stores carry the memory class MirJit gave them (frame: the slots; frame-tag: their kind byte).
// Natives are callgrind's functions, sorted into buckets by name (BUCKETS below); helper entry points are ranked by
// inclusive cost (the cost of the calls into them). Callgrind counts instructions (Ir), not time; rep stos counts
// once a byte.
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const ROOT = path.resolve(import.meta.dirname, '../../..')
const arg = (k, d) => (process.argv.find(a => a.startsWith(`--${k}=`)) ?? `=${d}`).split('=').slice(1).join('=')
const KERNEL = arg('kernel', 'react-cells'), UNITS = +arg('units', 1600)
const SHORT = +arg('short', 20), LONG = +arg('long', 40), TOP = +arg('top', 25)
const BIN = path.resolve(ROOT, arg('bin', 'bin/jitdb/helder-js'))
const JSON_OUT = process.argv.includes('--json')
const FROM = arg('from', ''), KEEP = arg('keep', ''), FN = arg('fn', '')
const DIR = FROM || KEEP || fs.mkdtempSync(path.join(os.tmpdir(), 'mix-'))
fs.mkdirSync(DIR, {recursive: true})

// (the main thread's callgrind file and the trace of one run)
function run(rounds) {
  const out = path.join(DIR, `cg.${rounds}`), trace = path.join(DIR, `trace.${rounds}`)
  if (!FROM) {
    for (const f of fs.readdirSync(DIR)) if (f.startsWith(`cg.${rounds}`)) fs.rmSync(path.join(DIR, f))
    const script = path.join(ROOT, `bin/jitdb/target/${KERNEL}.${rounds}.mjs`)
    const r = spawnSync('valgrind', ['--tool=callgrind', '--smc-check=all', '--dump-instr=yes', '--separate-threads=yes',
      `--callgrind-out-file=${out}`, BIN, '--print-code=*', '--trace-tier', '--trace-deopt', '--jit-stats', `--trace-out=${trace}`, script],
    {encoding: 'utf8', maxBuffer: 1 << 30, env: {...process.env, RT_GC_THREADS: '1', HELDER_MIR_ASYNC: '0'}})
    if (r.status !== 0) throw new Error(`valgrind: ${r.stderr.slice(-2000)}`)
    fs.writeFileSync(path.join(DIR, `out.${rounds}`), r.stdout)
  }
  const files = fs.readdirSync(DIR).filter(f => f.startsWith(`cg.${rounds}`)).sort()
  const main = files.find(f => /-0*1$/.test(f)) ?? files[0]
  return {cg: path.join(DIR, main), trace}
}

// (each compile's code: its address, bytes and map rows; and the trace's other events)
function readTrace(file) {
  const code = new Map(), events = []
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    if (!line.startsWith('{')) continue
    const e = JSON.parse(line)
    if (e.ev !== 'code') { events.push(e); continue }
    const m = e.what.match(/^(machine|map)@(\d+)$/)
    if (!m) continue
    const at = Number(m[2]), c = code.get(at) ?? {at, fn: e.fn, loc: e.loc.replace(/^.*?:(\d+:\d+)$/, '$1')}
    if (m[1] === 'machine') c.hex = e.text
    else c.rows = e.text.split(',').map(r => {
      const [off, what, pc] = r.split(':'), [opTag, mem] = what.split('@'), [op, tag] = opTag.split('#')
      return {off: +off, op, tag: tag ?? '', mem: mem ?? '', pc: +pc}
    })
    code.set(at, c)
  }
  const blobs = [...code.values()].filter(c => c.hex).sort((a, b) => a.at - b.at)
  for (const b of blobs) b.len = b.hex.length / 2
  for (let i = 1; i < blobs.length; i++)
    if (blobs[i].at < blobs[i - 1].at + blobs[i - 1].len) console.error(`mix: code at ${blobs[i].at} reused: its counts are both compiles'`)
  return {blobs, events}
}

// (an instruction's kind, from objdump's text: a spill or reload is the stack frame's, rsp's)
function kindOf(mn, ops) {
  const mem = /\[/.test(ops)
  const stack = /\[rsp|\[rbp/.test(ops)
  if (/^(push|pop|ret|leave)/.test(mn) || /^(sub|add)$/.test(mn) && /^rsp,/.test(ops)) return 'prologue'
  if (/^call/.test(mn)) return 'call'
  if (/^j/.test(mn)) return mn === 'jmp' ? 'jump' : 'branch'
  if (/^(cmp|test|ucomis|comis)/.test(mn)) return 'compare'
  if (/^(mov|movzx|movsx|movsxd|movsd|movss|movq|movd|movabs|movaps|movups|movapd)$/.test(mn)) {
    if (!mem) return /,\s*-?(0x[0-9a-f]+|\d+)$/.test(ops) ? 'constant' : 'move'
    const dstMem = /\[/.test(ops.split(',')[0])
    if (stack) return dstMem ? 'spill' : 'reload'
    return dstMem ? 'store' : 'load'
  }
  if (/^lea$/.test(mn)) return 'lea'
  if (/^(add|sub|imul|and|or|xor|shl|shr|sar|inc|dec|neg|not|cdqe|cdq|cqo|set|cmov|bt)/.test(mn)) return mem ? 'alu-mem' : 'alu'
  if (/sd$|ss$|^cvt|^pxor|^xorp|^andp|^orp|^sqrt|^round/.test(mn)) return 'float'
  if (/^nop|^int3|^ud2/.test(mn)) return 'pad'
  return 'other'
}

// (each blob's instructions: address, size, kind, text, map row)
function disassemble(blobs) {
  const out = new Map()
  for (const c of blobs) {
    const bin = path.join(DIR, `code.bin`)
    fs.writeFileSync(bin, Buffer.from(c.hex, 'hex'))
    const r = spawnSync('objdump', ['-D', '-b', 'binary', '-mi386:x86-64', '-Mintel', `--adjust-vma=${c.at}`, bin], {encoding: 'utf8', maxBuffer: 1 << 28})
    const list = []
    for (const l of r.stdout.split('\n')) {
      const m = l.match(/^\s*([0-9a-f]+):\t[0-9a-f ]+\t(\S+)\s*(.*)$/)
      if (m) list.push({addr: parseInt(m[1], 16), mn: m[2], ops: m[3]})
    }
    let k = 0, row = null, lastOp = ''
    for (let i = 0; i < list.length; i++) {
      const x = list[i], off = x.addr - c.at
      while (c.rows && k < c.rows.length && c.rows[k].off <= off) row = c.rows[k++]
      // (an op's first instruction where its code starts: how often it ran, about)
      const opAt = row ? `${row.op}:${row.pc}` : '', first = opAt !== lastOp && !row?.tag
      lastOp = opAt
      const size = (i + 1 < list.length ? list[i + 1].addr : c.at + c.len) - x.addr
      let kind = kindOf(x.mn, x.ops)
      const mem = row?.mem ?? ''
      // (a load or store the MIR named a class of: its class, a frame slot's kind byte apart)
      if ((kind === 'load' || kind === 'store' || kind === 'alu-mem') && mem)
        kind = `${kind}:${mem === 'frame' && /BYTE PTR/.test(x.ops) ? 'frame-tag' : mem}`
      out.set(x.addr, {kind, size, text: `${x.mn} ${x.ops}`.trim(), blob: c, op: row ? row.op : 'prologue', tag: row?.tag ?? '', pc: row?.pc ?? -1, first})
    }
  }
  return out
}

// (callgrind's file: each instruction's self count, each named function's self count, and the calls into each
// function: how many, and their inclusive cost)
function readCallgrind(file) {
  const byAddr = new Map(), self = new Map(), into = new Map(), names = new Map(), sites = new Map()
  let cur = 0, fn = '', callee = '', calls = -1, total = 0
  const named = s => {
    const m = /^\((\d+)\)(?:\s+(.*))?$/.exec(s)
    if (!m) return s
    if (m[2] !== undefined) names.set(m[1], m[2])
    return names.get(m[1]) ?? s
  }
  for (const l of fs.readFileSync(file, 'utf8').split('\n')) {
    if (l.startsWith('fn=')) { fn = named(l.slice(3)); continue }
    if (l.startsWith('cfn=')) { callee = named(l.slice(4)); continue }
    if (l.startsWith('calls=')) { calls = parseInt(l.slice(6)); continue }
    const m = /^(0x[0-9a-f]+|[+-]\d+|\*)\s+\S+\s+(\d+)/.exec(l)
    if (!m) continue
    const a = m[1], n = Number(m[2])
    if (a.startsWith('0x')) cur = parseInt(a, 16)
    else if (a[0] === '+') cur += parseInt(a.slice(1))
    else if (a[0] === '-') cur -= parseInt(a.slice(1))
    if (calls >= 0) {
      const c = into.get(callee) ?? {n: 0, ir: 0}
      c.n += calls
      c.ir += n
      into.set(callee, c)
      // (a call from JIT code: by its address, which the map says the op of)
      if (/^0x[0-9a-f]+$/.test(fn)) {
        const k = cur + '\t' + callee, x = sites.get(k) ?? {at: cur, callee, n: 0, ir: 0}
        x.n += calls
        x.ir += n
        sites.set(k, x)
      }
      calls = -1
      continue
    }
    total += n
    byAddr.set(cur, (byAddr.get(cur) ?? 0) + n)
    // (JIT code: callgrind names it by its address)
    if (/^0x[0-9a-f]+$/.test(fn)) continue
    self.set(fn, (self.get(fn) ?? 0) + n)
  }
  return {byAddr, self, into, sites, total}
}

// (a native function's bucket, by its name; the first that matches)
const BUCKETS = [
  ['diagnostics', /JitTrace|_toString|haxe_Json|Printer|_dump|Mir_print|Disasm/],
  ['compiler', /^F_hxmc_(Regalloc|Opt|x64_|IselBase|Cfg|MIns|MFunc|MBlock|LIns|LFunc|SsaReader|Scratch|Emit|Asm|Obj|Lower|Target|Mir|Peephole|Dom|Loop|Sched|Abi|RegSet|Section)|^F_helder_js_eval_jit_(MirJit_(prepare|lower|compile|build|emit|install|submit|land|poll|learn|flip|noteBail|numGone|wantRef)|Liveness|MirBuild|MirTier_(compile|land|drop|retire))|^F_hxmc_ds_|IntMap|ObjectMap_(set|get|exists)|BitSet/],
  ['js-frontend', /^F_helder_js_eval_(Parser|Lexer|Compiler|Coalesce|Emitter|Scope|Eval_compile|Bytecode|Peephole|Hoist)/],
  ['interpreter', /^F_helder_js_eval_Run_(execLoop|exec|call|room|ranMir|finishOsrReturn|truthAt|slowCmp|seenBranch)$|^F_helder_js_eval_Slots_with|^F_helder_js_eval_Run_call__lambda/],
  ['bridges', /^mir_|^F_helder_js_eval_jit_(MirJit_|MirTier_|JitCall_|JitRt_|JitStats_)|^F_helder_js_eval_Run_(jit|runLeaf|arguments)|^F_helder_js_eval_jit_Jit_tryOsr/],
  ['inline caches', /^F_helder_js_(Shape_|Shapes_|Sites_|Found_|MapIndex_|Objects_bareChain|JsObject_(add|getOwn|slot|findSlot))/],
  ['allocation', /^hxmc_new\$|^hxmc_alloc|^hxmc_zero|^F_hxmc_rt_Gc_(tlab|alloc|nursery|grow|reserve)|^F_hxmc_rt_Boxes_|^hx_arr_new|^hx_narray_new|^hx_box_|^F_hxmc_rt_Arr_grow|^hx_apush_slow|memset/],
  ['gc', /^F_hxmc_rt_Gc|^hxmc_barrier|^F_hxmc_rt_GcCore|^F_hxmc_rt_Mark/],
  ['strings', /Str|str_|String|Rope|Regex|helder_js_Compiled_|CharSet|join|escape|charCode|substr|Seed_text|toFixed|FloatText|Text_|memcpy|memmove|compareAt|Utf|utf|CaseMap|_hash/],
  ['built-ins', /^F_helder_js_|^F_hxmc_rt_|^hx_|^F_haxe_/],
]
const bucketOf = name => (BUCKETS.find(([, re]) => re.test(name)) ?? ['other'])[0]
// (the string machinery, apart: what each is)
const STRINGS = [
  ['concat', /concat|Rope|Buf|add(Char|Str)/i], ['regex (React: HTML escaping; acorn: keywords)', /Regex|helder_js_Compiled_|CharSet/], ['char code / char at', /charCode|charAt|codeAt|Strings_at\b/i],
  ['substring / slice', /substr|slice|range|Str_sub/i], ['number to string', /ofInt|ofFloat|FloatText|toFixed|Seed_text|numTo|Str_(i|f)to/i],
  ['join', /join/i], ['compare / hash', /eq|compare|hash|find|MapIndex/i], ['copy', /memcpy|memmove|copy/i],
]
const stringKind = name => (STRINGS.find(([, re]) => re.test(name)) ?? ['other'])[0]
// (an allocation entry point's kind and bytes, from its name: hxmc_new$0$<type>$<bytes>; hxmc's #ids as Types has them)
const ALLOC_IDS = {2: 'box int (Haxe)', 3: 'box float (Haxe)', 4: 'box bool', 5: 'array (Haxe)', 6: 'enum', 9: 'closure (Haxe)', 10: 'string buffer', 11: 'anon object', 12: 'class instance', 13: 'iterator', 15: 'date', 16: 'string', 17: 'string'}
// (Haxe allocates in line, a young bump pointer, and takes a new TLAB (zeroed) through Gc_tlabRefill: what is
// counted is the calls into constructors that are not in line, and the runtime's boxing, strings and arrays)
function allocKind(name) {
  if (/^hx_box_float/.test(name)) return {kind: 'number box (Haxe hx_box_float)'}
  if (/^hx_box_(int|i64)/.test(name)) return {kind: 'number box (Haxe hx_box_int)'}
  if (/^hx_arr_new_n|^hx_narray_new_n/.test(name)) return {kind: 'Haxe array (hx_arr_new_n)'}
  if (/^F_hxmc_rt_Str_(concat\d*|make1|make2|alloc|range|ofInt|ofFloat)$/.test(name)) return {kind: `string (${name.replace('F_hxmc_rt_', '')})`}
  if (/^F_hxmc_rt_Gc_tlabRefill$/.test(name)) return {kind: 'TLAB refill (32 KB zeroed)'}
  if (/^F_helder_js_(eval_)?(JsArguments|ForIn|JsArray|JsObject|JsFunction|Closure|StrRope|JsIterator|ArrayIterator|Accessor)_new$/.test(name)) return {kind: name.replace(/^F_helder_js_(eval_)?/, '').replace(/_new$/, '') + ' (constructor call)'}
  return null
}
const base = n => n.replace(/'\d+$/, '')

// (one run's counts by key)
function measure(rounds) {
  const {cg, trace} = run(rounds)
  const {blobs, events} = readTrace(trace)
  const ins = disassemble(blobs)
  const {byAddr, self, into, sites, total} = readCallgrind(cg)
  const keys = new Map()
  const add = (k, n) => keys.set(k, (keys.get(k) ?? 0) + n)
  add('total', total)
  for (const [addr, n] of byAddr) {
    const i = ins.get(addr)
    if (!i) continue
    const b = i.blob, what = i.kind, tag = i.tag || '-'
    add('mir', n)
    add(`fn\t${b.fn} ${b.loc}`, n)
    add(`kind\t${what}`, n)
    add(`op\t${i.op}`, n)
    add(`opkind\t${i.op}\t${what}`, n)
    add(`tag\t${tag}`, n)
    add(`tagkind\t${tag}\t${what}`, n)
    if (i.first) add(`opn\t${i.op}`, n)
    add(`fnop\t${b.fn} ${b.loc}\t${i.op}`, n)
    // (a box made in the young space: the store of its header)
    if (tag === 'box' && /^mov QWORD PTR \[[a-z0-9]+\],0x10003$/.test(i.text)) add('alloc\tbox float (MirJit, inline)', n)
  }
  // (MirJit code's calls: by op, tag and callee, how many and their inclusive count)
  for (const [, x] of sites) {
    const i = ins.get(x.at)
    if (!i) continue
    const callee = base(x.callee).replace(/^0x[0-9a-f]+$/, 'compiled code')
    add(`callop\t${i.op}${i.tag ? '#' + i.tag : ''}\t${callee}`, x.ir)
    add(`callopN\t${i.op}${i.tag ? '#' + i.tag : ''}\t${callee}`, x.n)
    // (a function's natives: the calls its code makes into what is not compiled code)
    if (callee !== 'compiled code') add(`fnhelp\t${i.blob.fn} ${i.blob.loc}`, x.ir)
    const fop = `${i.blob.fn} ${i.blob.loc}\t${i.op}${i.tag ? '#' + i.tag : ''}\t${callee}`
    add(`fncall\t${fop}`, x.ir)
    add(`fncallN\t${fop}`, x.n)
    // (its calls from callers: the entry's calls, the first instruction's)
  }
  // (natives' self counts by bucket; JIT code outside what MirJit printed, its own)
  let nativeSelf = 0
  for (const [name, n] of self) {
    const b = bucketOf(base(name))
    add(`bucket\t${b}`, n)
    add(`self\t${base(name)}`, n)
    nativeSelf += n
    if (b === 'strings') add(`string\t${stringKind(name)}`, n)
  }
  add('bucket\tMirJit code', keys.get('mir') ?? 0)
  add('bucket\tother JIT code', total - nativeSelf - (keys.get('mir') ?? 0))
  for (const [name, c] of into) {
    if (/'\d+$/.test(name)) continue
    add(`incl\t${name}`, c.ir)
    add(`calls\t${name}`, c.n)
    const a = allocKind(name)
    if (a) { add(`alloc\t${a.kind}`, c.n); add(`allocIr\t${a.kind}`, c.ir) }
  }
  // (the trace: bails by function, op and reason; compiles and their time; what MirJit turned down)
  for (const e of events) {
    if (e.ev === 'deopt') { add(`bail\t${e.fn}\t${e.op}\t${e.reason}`, 1); add('bails', 1); add(`bailOp\t${e.op}\t${e.reason}`, 1) }
    if (e.ev === 'tier' && e.to === 'mir') { add('compiles', 1); add('compileMs', e.ms ?? 0); add('compileBc', e.bc ?? 0); add(`compile\t${e.fn}`, 1) }
    if (e.ev === 'drop') add(`drop\t${e.reason}`, 1)
    if (e.ev === 'stats') for (const [k, v] of Object.entries(e.rejects ?? {})) add(`rejects\t${k.replace(/^mir: [^:]*:/, '').replace(/\d+/g, 'N')}`, v)
  }
  return {keys, blobs, ins}
}

// (code size of a compile: bytes by what they are)
function sizeOf(blob, ins) {
  const parts = new Map()
  for (const [, i] of ins) {
    if (i.blob !== blob) continue
    const k = i.tag === 'bail' ? 'bail stubs' : i.tag === 'step' ? 'steps (flush, mir_call, reload)' : i.tag === 'box' || i.tag === 'unbox' ? 'box / unbox'
      : i.tag === 'wb' ? 'reference stores + write barrier' : i.kind === 'compare' || i.kind === 'branch' ? 'guards and branches'
      : i.kind === 'call' ? 'calls' : /frame/.test(i.kind) ? 'frame slots' : i.kind === 'spill' || i.kind === 'reload' ? 'spills / reloads'
      : i.kind === 'prologue' ? 'prologue' : i.kind === 'pad' ? 'padding' : 'other'
    parts.set(k, (parts.get(k) ?? 0) + i.size)
  }
  return [...parts].sort((a, b) => b[1] - a[1])
}

const short = measure(SHORT), long = measure(LONG)
const steady = new Map()
for (const [k, v] of long.keys) steady.set(k, (v - (short.keys.get(k) ?? 0)) / (LONG - SHORT) / UNITS)
for (const [k, v] of short.keys) if (!long.keys.has(k)) steady.set(k, -v / (LONG - SHORT) / UNITS)
const get = k => steady.get(k) ?? 0
const total = get('total'), mir = get('mir')
const table = prefix => [...steady].filter(([k]) => k.startsWith(prefix + '\t')).map(([k, v]) => [k.slice(prefix.length + 1), v]).sort((a, b) => b[1] - a[1])
const raw = (keys, prefix) => [...keys].filter(([k]) => k.startsWith(prefix + '\t')).map(([k, v]) => [k.slice(prefix.length + 1), v]).sort((a, b) => b[1] - a[1])
// (the hottest functions' last compiles, by size)
const hot = table('fn').slice(0, 8).map(([k]) => {
  const all = long.blobs.filter(b => `${b.fn} ${b.loc}` === k)
  const blob = all.sort((a, b) => a.at - b.at)[all.length - 1]
  return blob ? {fn: k, bytes: blob.len, compiles: all.length, parts: sizeOf(blob, long.ins)} : null
}).filter(Boolean)
const perCall = name => { const n = get(`calls\t${name}`); return n > 0 ? get(`incl\t${name}`) / n : 0 }
const result = {
  kernel: KERNEL, units: UNITS, short: SHORT, long: LONG, total, mir,
  buckets: table('bucket'), fn: table('fn').map(([k, v]) => [k, v, get(`fnhelp\t${k}`)]), kind: table('kind'), op: table('op').map(([k, v]) => [k, v, get(`opn\t${k}`)]), opkind: table('opkind'), tag: table('tag'), tagkind: table('tagkind'),
  self: table('self').slice(0, 80),
  incl: table('incl').filter(([k]) => !/^(main|\(below main\)|hxmc_call_on_stack|hx_main_body|F_Js_|rt_run_main|__libc_start|F_helder_js_eval_(Modules_|Run_(call|room|exec|execLoop)$|Run_call__|Slots_with))/.test(k)).slice(0, 80).map(([k, v]) => [k, v, get(`calls\t${k}`), perCall(k)]),
  strings: table('string'), strFns: table('self').filter(([k]) => bucketOf(k) === 'strings').slice(0, 25),
  alloc: table('alloc').map(([k, v]) => [k, v, v ? get(`allocIr\t${k}`) / v : 0]),
  // (young bytes a unit: hxmc_zero zeroes each TLAB with rep stosb, which callgrind counts a byte at a time)
  youngBytes: get('self\thxmc_zero'),
  callop: table('callop').map(([k, v]) => [k, v, get(`callopN\t${k}`)]),
  window: {bails: raw(long.keys, 'bail').map(([k, v]) => [k, v - (short.keys.get('bail\t' + k) ?? 0)]).filter(([, v]) => v),
    compiles: raw(long.keys, 'compile').map(([k, v]) => [k, v - (short.keys.get('compile\t' + k) ?? 0)]).filter(([, v]) => v),
    compileMs: (long.keys.get('compileMs') ?? 0) - (short.keys.get('compileMs') ?? 0)},
  startup: {total: short.keys.get('total'), buckets: raw(short.keys, 'bucket'), bails: short.keys.get('bails') ?? 0, compiles: short.keys.get('compiles') ?? 0,
    compileMs: short.keys.get('compileMs') ?? 0, compileBc: short.keys.get('compileBc') ?? 0, rejects: raw(short.keys, 'rejects'), drops: raw(short.keys, 'drop'),
    bailOps: raw(short.keys, 'bailOp')},
  codeBytes: long.blobs.reduce((s, b) => s + b.len, 0), blobs: long.blobs.length, hot,
}
if (JSON_OUT) console.log(JSON.stringify(result))
else {
  const pct = (v, t = total) => (100 * v / t).toFixed(1).padStart(5) + '%'
  const show = (title, rows, n, t = total) => {
    console.log(`\n${title}`)
    for (const [k, v] of rows.slice(0, n)) console.log(`${v.toFixed(1).padStart(9)} ${pct(v, t)}  ${k}`)
  }
  console.log(`${KERNEL}: ${total.toFixed(0)} instructions a unit, ${mir.toFixed(0)} in MirJit's code (steady, ${SHORT}→${LONG} rounds, ${UNITS} units a round)`)
  show('by bucket (self)', result.buckets, 20)
  console.log('\nMirJit code by function (its own; the natives it calls, inclusive)')
  for (const [k, v, h] of result.fn.slice(0, TOP)) console.log(`${v.toFixed(1).padStart(9)} ${pct(v, mir)} ${h.toFixed(1).padStart(9)}  ${k}`)
  show('MirJit code by what the instruction is (loads and stores by the memory class MirJit gave them)', result.kind, 40, mir)
  show('MirJit code by tag', result.tag, 10, mir)
  show('MirJit code by tag and kind', result.tagkind, 30, mir)
  console.log('\nMirJit code by bytecode op (and about how often it ran a unit: its first instruction\'s count)')
  for (const [k, v, n] of result.op.slice(0, TOP)) console.log(`${v.toFixed(1).padStart(9)} ${pct(v, mir)} ${n.toFixed(2).padStart(8)}  ${k}`)
  show('MirJit code by op and kind', result.opkind, TOP * 2, mir)
  show('natives by self count', result.self, 40)
  console.log('\ncalls into natives by inclusive count (a unit; calls a unit; a call)')
  for (const [k, v, n, c] of result.incl.slice(0, 40)) console.log(`${v.toFixed(1).padStart(9)} ${pct(v)}  ${n.toFixed(2).padStart(8)} ${c.toFixed(0).padStart(7)}  ${k}`)
  show('string machinery (self)', result.strings, 12)
  console.log('\nallocations a unit (and the inclusive count of one)')
  for (const [k, n, c] of result.alloc) console.log(`${n.toFixed(3).padStart(9)} ${c.toFixed(0).padStart(7)}  ${k}`)
  console.log('\nMirJit code\'s calls by op and callee (inclusive a unit; calls a unit; a call)')
  for (const [k, v, n] of result.callop.slice(0, 30)) console.log(`${v.toFixed(1).padStart(9)} ${pct(v)}  ${n.toFixed(2).padStart(8)} ${(n ? v / n : 0).toFixed(0).padStart(7)}  ${k}`)
  if (FN) {
    // (--fn=TEXT: the functions whose name and line hold TEXT: their own count by op, their calls by op and callee)
    show(`own count by op of ${FN}`, table('fnop').filter(([k]) => k.includes(FN)), TOP * 2)
    console.log(`\ncalls by op and callee of ${FN} (inclusive a unit; calls a unit; a call)`)
    for (const [k, v] of table('fncall').filter(([k]) => k.includes(FN)).slice(0, TOP * 2)) {
      const n = get(`fncallN\t${k}`)
      console.log(`${v.toFixed(1).padStart(9)} ${pct(v)}  ${n.toFixed(2).padStart(8)} ${(n ? v / n : 0).toFixed(0).padStart(7)}  ${k}`)
    }
  }
  console.log(`\nyoung bytes a unit (hxmc_zero's count): ${result.youngBytes.toFixed(0)}`)
  console.log(`\nbetween the runs: ${result.window.compiles.reduce((s, [, v]) => s + v, 0)} compiles (${result.window.compileMs.toFixed(0)} ms under valgrind), bails:`)
  for (const [k, v] of result.window.compiles) console.log(`${String(v).padStart(5)}  compile ${k}`)
  for (const [k, v] of result.window.bails) console.log(`${String(v).padStart(5)}  ${k}`)
  console.log(`\nstartup (${SHORT} rounds): ${result.startup.total} instructions, ${result.startup.compiles} compiles (${result.startup.compileMs.toFixed(1)} ms, ${result.startup.compileBc} bytecode words), ${result.startup.bails} bails`)
  for (const [k, v] of result.startup.buckets) console.log(`${(v / 1e6).toFixed(1).padStart(9)}M ${pct(v, result.startup.total)}  ${k}`)
  console.log(`\ncode: ${result.blobs} compiles, ${result.codeBytes} bytes; the hottest functions' last compiles:`)
  for (const h of result.hot) console.log(`${String(h.bytes).padStart(7)} ${h.fn} (${h.compiles} compiles): ${h.parts.map(([k, v]) => `${k} ${(100 * v / h.bytes).toFixed(0)}%`).join(', ')}`)
}
if (!FROM && !KEEP) fs.rmSync(DIR, {recursive: true, force: true})
