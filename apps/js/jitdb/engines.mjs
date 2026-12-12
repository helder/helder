// How each engine is run under callgrind, and how its JIT code's addresses
// are read back: node's --perf-basic-prof map, JavaScriptCore's disassembly dump
// (bun, BUN_JSC_dumpDisassembly), helder-js's --print-code=* trace. Each gives code
// regions {start, size, tier, key}: key a function's line:col (1-based) or
// JavaScriptCore's name#hash, or null for code of no one function (builtins,
// stubs, inline caches, regular expressions).
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import {ROOT, V8_NODE} from './corpus.mjs'

// (natives by what they do: the interpreter, the collector, the compiler, the rest)
export function nativeKind(engine, obj, fn) {
  if (engine.startsWith('v8')) {
    if (/Handler$|^Builtins_(InterpreterEntryTrampoline|Lda|Sta|Call.*Handler)/.test(fn) || /^Builtins_.*Handler(_|$)/.test(fn)) return 'interp'
    if (/^Builtins_/.test(fn)) return 'builtin'
    if (/v8::internal::(compiler|maglev|baseline)::|Turboshaft|turboshaft/.test(fn)) return 'compile'
    if (/Scavenger|MarkCompact|Heap::|Sweeper|Marking|Evacuat|MinorMS|ConcurrentMarking|GCTracer/.test(fn)) return 'gc'
    return 'runtime'
  }
  if (engine.startsWith('ant')) {
    // (its interpreter is Silver's sv_execute_frame and the inline caches it reaches; its compilers are the MIR JIT's
    // emitters and MIR, and the optimizing tier's IR, passes and assembler)
    if (/^(gc_|Ant_Gc|ant_gc)/.test(fn)) return 'gc'
    if (/^(MIR_|_MIR|mir_|opt_|ir_|pass_|masm_|asm_|emit_|compile_|vstack_|jit_(emit|compile|setup|label|analy|load_externals|is_eligible))/.test(fn)) return 'compile'
    if (/^sv_/.test(fn) && !/^sv_jit/.test(fn)) return 'interp'
    if (/^builtin_/.test(fn)) return 'builtin'
    return 'runtime'
  }
  if (engine.startsWith('libjs')) {
    // (its interpreter is assembled from interpreter.flap by flapc, its runtime is Rust (libjs_rust), its collector
    // LibGC's C++ and Rust)
    if (/GC::|^gc_|libgc_rust|LibGC/.test(fn)) return 'gc'
    if (/libjs_jit|libjs_rust::jit::(tier_up|snapshot)|flapc/.test(fn)) return 'compile'
    if (/^(interpreter_|flap_|libjs_interpreter|op_)|libjs_rust::interpreter::/.test(fn)) return 'interp'
    return 'runtime'
  }
  if (engine == 'jsc') {
    if (/^(llint_|op_|wide16_|wide32_|_llint)/.test(fn) || /LLInt/.test(fn)) return 'interp'
    if (/JSC::(DFG|FTL|B3|Air|Wasm)::|JSC::JIT::|JSC::Baseline/.test(fn)) return 'compile'
    if (/JSC::(Heap|SlotVisitor|MarkedBlock|MarkedSpace|BlockDirectory|IsoCellSet|PreciseAllocation)|bmalloc|libpas|pas_/.test(fn)) return 'gc'
    return 'runtime'
  }
  // helder-js (built with symbols): the interpreter (Run), the code the JITs call (SlotsJit's helpers, MirJit's
  // runtime), the collector (hxmc's rt.Gc), the compilers (MirJit's lowering, hxmc's back end)
  if (/^F_helder_js_eval_Run_/.test(fn)) return 'interp'
  if (/^F_hxmc_rt_Gc_|^F_hxmc_rt_Young|^hxmc_gc/.test(fn)) return 'gc'
  if (/^F_hxmc_(Opt|Regalloc|IselBase|x64|a64|MFunc|LFunc|Cfg|SsaReader|Scratch|MIns|Buf|CallConv|Abi|SysV)_/.test(fn)
    || /^F_helder_js_eval_jit_(MirJit|SlotsJit)_(compile|prepare|lower|emit|install|submit)/.test(fn)) return 'compile'
  if (/^F_helder_js_eval_jit_/.test(fn)) return 'jit-helper'
  return 'runtime'
}

export function valgrind(outBase, cmd, args, env = {}) {
  const vg = ['--tool=callgrind', '--smc-check=all', '--dump-instr=yes', '--separate-threads=yes',
    `--callgrind-out-file=${outBase}.%p`, cmd, ...args]
  // (in the run's own directory: node's --perf-basic-prof also writes an isolate-*.log there)
  const r = spawnSync('valgrind', vg, {encoding: 'utf8', cwd: path.dirname(outBase), env: {...process.env, ...env}, maxBuffer: 1 << 30})
  if (r.status !== 0) throw new Error(`valgrind ${cmd} ${args.join(' ')}: ${r.status}\n${r.stderr.slice(-3000)}`)
  const pid = r.stderr.match(/==(\d+)==/)[1]
  return {pid, stdout: r.stdout, stderr: r.stderr}
}

// the callgrind files of one run: thread 1 the main one
export function threadFiles(outBase, pid) {
  const dir = path.dirname(outBase), base = path.basename(outBase) + '.' + pid
  return fs.readdirSync(dir).filter(f => f.startsWith(base)).sort().map(f => ({
    file: path.join(dir, f), thread: Number((f.match(/-(\d+)$/) ?? [, '1'])[1])
  }))
}

// "JS:*name file:line:col": * TurboFan, + Maglev, ^ Sparkplug, ~ Ignition
const V8_TIER = {'*': 'turbofan', '+': 'maglev', '^': 'sparkplug', '~': 'ignition'}
function readPerfMap(file) {
  const out = []
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const m = line.match(/^([0-9a-f]+) ([0-9a-f]+) (.*)$/)
    if (!m) continue
    const name = m[3]
    const js = name.match(/^JS:([*+^~])(\S*) (.*):(\d+):(\d+)$/)
    out.push({start: BigInt('0x' + m[1]), size: parseInt(m[2], 16), name,
      tier: js ? V8_TIER[js[1]] : name.split(':')[0].toLowerCase(),
      key: js && /jitdb\/corpus\//.test(js[3]) ? `p${js[4]}:${js[5]}` : null})
  }
  return out
}

// a jitdump file: its JIT_CODE_LOAD records (id 0), names as "JSC-DFG: name#hash"
function readJitDump(file) {
  const b = fs.readFileSync(file)
  const out = []
  let at = b.readUInt32LE(8) // header size
  while (at + 16 <= b.length) {
    const id = b.readUInt32LE(at), size = b.readUInt32LE(at + 4)
    if (size < 16) break
    if (id === 0) {
      const p = at + 16
      const addr = b.readBigUInt64LE(p + 16), codeSize = Number(b.readBigUInt64LE(p + 24))
      const nameEnd = b.indexOf(0, p + 40)
      const name = b.toString('utf8', p + 40, nameEnd)
      const m = name.match(/^JSC-([A-Za-z]+): (.*)$/)
      const tier = m ? m[1].toLowerCase() : name
      const h = m && m[2].match(/#([A-Za-z0-9]{6})/)
      out.push({start: addr, size: codeSize, name, tier, key: h ? h[1] : null})
    }
    at += size
  }
  return out
}

// JavaScriptCore's BUN_JSC_dumpDisassembly: "Generated DFG JIT code for name#hash:[...]" then "Code at [a, b)", or a
// stub's "Generated JIT code for what: [a, b)"
function readJscDisassembly(text) {
  const out = []
  let pending = null
  for (const line of text.split('\n')) {
    let m
    if ((m = line.match(/^Generated (?:(\w+) )?JIT code for (.*?)(?::\s*\[(0x[0-9a-f]+), (0x[0-9a-f]+)\)|:\[|, instructions|$)/))) {
      const tier = (m[1] ?? 'stub').toLowerCase(), name = m[2]
      const h = name.match(/#([A-Za-z0-9]{6})$/)
      if (m[3]) { out.push({start: BigInt(m[3]), size: Number(BigInt(m[4]) - BigInt(m[3])), name, tier, key: null}); pending = null }
      else pending = {name, tier, key: h ? h[1] : null}
    } else if (pending && (m = line.match(/^\s*Code at \[(0x[0-9a-f]+), (0x[0-9a-f]+)\)/))) {
      out.push({...pending, start: BigInt(m[1]), size: Number(BigInt(m[2]) - BigInt(m[1]))})
      pending = null
    }
  }
  return out
}

// helder-js's --print-code=* code events: "machine@addr" (MirJit), "slots@addr" (SlotsJit)
function readHelderCode(stderr, file) {
  const out = []
  const base = path.basename(file)
  for (const line of stderr.split('\n')) {
    if (!line.startsWith('{"ev":"code"')) continue
    const e = JSON.parse(line)
    const m = e.what.match(/^(machine|slots)@(\d+)$/)
    if (!m) continue
    const loc = e.loc.match(/^(.*):(\d+):(\d+)$/)
    out.push({start: BigInt(m[2]), size: e.text.length / 2, name: `${e.fn} ${e.loc}`,
      tier: m[1] == 'machine' ? 'mir' : 'slots', key: loc && loc[1] == base ? `${loc[2]}:${loc[3]}` : null})
  }
  return out
}

// a function's events, from a native run's traces: [{key, name, kind, detail}], key a line:col or null (then name)
function v8Events(file, flags) {
  const r = spawnSync(V8_NODE, [...flags, '--trace-opt', '--trace-deopt', '--trace-turbo-inlining', file], {encoding: 'utf8', maxBuffer: 1 << 28})
  const out = []
  const sfi = s => s.replace(/^.*\./, '')
  for (const line of (r.stdout + r.stderr).split('\n')) {
    let m
    if ((m = line.match(/^Inlining .*<SharedFunctionInfo ([^>]*)>} into .*<SharedFunctionInfo ([^>]*)>}/)))
      out.push({name: sfi(m[1]), kind: 'inlined', detail: sfi(m[2])})
    else if ((m = line.match(/^\[bailout \(kind: ([^,]+), reason: ([^)]*)\): begin\. deoptimizing \S+ <JSFunction (\S*) /)))
      out.push({name: sfi(m[3]), kind: 'deopt', detail: `${m[1]}: ${m[2]}`})
    else if ((m = line.match(/^\[completed (?:optimizing|compiling) \S+ <JSFunction (\S*) .*\(target (\w+)\)/)))
      out.push({name: sfi(m[1]), kind: 'optimized', detail: m[2].toLowerCase()})
  }
  return out
}

// helder-js's --trace-tier --trace-deopt lines: tier ups, rejects (why), bails, drops, give-ups
function helderEvents(stderr, file) {
  const out = []
  const base = path.basename(file)
  for (const line of stderr.split('\n')) {
    if (!line.startsWith('{"ev":')) continue
    let e
    try { e = JSON.parse(line) } catch { continue }
    if (!['tier', 'reject', 'deopt', 'drop', 'giveup', 'give-up'].includes(e.ev)) continue
    const loc = (e.loc ?? '').match(/^(.*):(\d+):(\d+)$/)
    if (!loc || loc[1] != base) continue
    const detail = e.ev == 'tier' ? e.to : e.ev == 'reject' ? String(e.reason ?? '').replace(/^[^:]*:/, '') : e.ev == 'deopt' ? `${e.op ?? 'pc ' + e.pc}: ${e.reason}` : String(e.reason ?? '')
    out.push({key: `${loc[2]}:${loc[3]}`, name: e.fn, kind: e.ev == 'giveup' ? 'give-up' : e.ev, detail})
  }
  return out
}

// V8 as node runs it (all four tiers, as Chrome), or held to fewer (--max-opt): what each tier we build is
// measured against
function v8(flags) {
  return {
    version: () => [spawnSync(V8_NODE, ['--version'], {encoding: 'utf8'}).stdout.trim(), ...flags].join(' '),
    run(file, outBase) {
      const r = valgrind(outBase, V8_NODE, [...flags, '--perf-basic-prof', file])
      r.events = v8Events(file, flags)
      const map = `/tmp/perf-${r.pid}.map`
      const regions = readPerfMap(map)
      fs.rmSync(map, {force: true})
      return {...r, regions, threads: threadFiles(outBase, r.pid)}
    }
  }
}

// ant's perf map (ANT_DEBUG=jit:perf-map): "addr size opt:name@line" (its optimizing tier) or "jit:name@line" (its MIR
// JIT); a function by its first line only, so it matches a corpus function by name and line
function readAntMap(file) {
  if (!fs.existsSync(file)) return []
  const out = []
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const m = line.match(/^([0-9a-f]+) ([0-9a-f]+) (opt|jit):(.*)@(\d+)$/)
    if (m) out.push({start: BigInt('0x' + m[1]), size: parseInt(m[2], 16), name: `${m[4]}@${m[5]}`, tier: m[3] == 'opt' ? 'opt' : 'mir', key: null, line: Number(m[5])})
  }
  return out
}

// the run's threads with its JavaScript thread as thread 1: the one that ran the most (ant runs a script on a thread
// of its own; its first thread only starts it)
export function jsThreadFirst(threads) {
  const ir = t => Number(fs.readFileSync(t.file, 'utf8').match(/^(?:summary|totals): (\d+)/m)?.[1] ?? 0)
  const withData = threads.map(t => ({...t, ir: ir(t)}))
  const js = withData.reduce((a, b) => (b.ir > a.ir ? b : a))
  return withData.map(t => ({file: t.file, thread: t === js ? 1 : t.thread == 1 ? js.thread : t.thread}))
}

// ant (github.com/theMackabu/ant, built by build-engines.mjs) as it ships (its optimizing tier first, its MIR JIT where
// that declines), with its MIR JIT alone (ANT_DEBUG=opt:off), or interpreting only (--jitless). Its collector marks on
// the script's thread (--gc-threads=0), so its whole cost is the one thread's.
export const ANT_BIN = path.join(ROOT, 'bin/jitdb/ant/ant')
export const ANT_MODES = {ant: {args: [], debug: []}, 'ant-mir': {args: [], debug: ['opt:off']}, 'ant-interp': {args: ['--jitless'], debug: []}}
function ant(mode) {
  const {args, debug} = ANT_MODES[mode]
  return {
    bin: ANT_BIN,
    args: ['--gc-threads=0', ...args],
    env: {ANT_DEBUG: ['jit:perf-map', ...debug].join(' ')},
    version() {
      const c = fs.existsSync(path.join(path.dirname(ANT_BIN), 'COMMIT')) ? fs.readFileSync(path.join(path.dirname(ANT_BIN), 'COMMIT'), 'utf8').trim().slice(0, 9) : '?'
      return [`ant ${c}`, ...args, ...debug].join(' ')
    },
    run(file, outBase) {
      const r = valgrind(outBase, ANT_BIN, [...this.args, file], this.env)
      const map = `/tmp/perf-${r.pid}.map`
      const regions = readAntMap(map)
      fs.rmSync(map, {force: true})
      return {...r, regions, threads: jsThreadFirst(threadFiles(outBase, r.pid))}
    }
  }
}

// LibJS's perf map (LIBJS_JIT=perf-map): "addr size JIT name", both in hex, for each code its optimizing JIT installs
function readLibjsMap(file) {
  if (!fs.existsSync(file)) return []
  const out = []
  for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
    const m = line.match(/^([0-9a-f]+) ([0-9a-f]+) JIT (.*)$/)
    if (m) out.push({start: BigInt('0x' + m[1]), size: parseInt(m[2], 16), name: m[3], tier: 'opt', key: null})
  }
  return out
}

// LibJS (Ladybird's, built by build-engines.mjs): its `js` tool, a script as a module (-m), with its optimizing JIT
// compiling on the script's thread (LIBJS_JIT=sync, as node runs here without concurrent recompilation), or off
// (LIBJS_JIT=off: its interpreter alone, which then collects no feedback). It does not start under valgrind: LibGC's
// 2 × 32 GiB address-space reservation fails there (ENGINES.md)
export const LIBJS_BIN = path.join(ROOT, 'bin/jitdb/libjs/js')
export const LIBJS_MODES = {libjs: 'sync,perf-map', 'libjs-interp': 'off'}
function libjs(mode) {
  return {
    bin: LIBJS_BIN,
    args: ['-m'],
    env: {LIBJS_JIT: LIBJS_MODES[mode]},
    version() {
      const c = fs.existsSync(path.join(path.dirname(LIBJS_BIN), 'COMMIT')) ? fs.readFileSync(path.join(path.dirname(LIBJS_BIN), 'COMMIT'), 'utf8').trim().slice(0, 9) : '?'
      return `libjs ${c} LIBJS_JIT=${LIBJS_MODES[mode]}`
    },
    run(file, outBase) {
      const r = valgrind(outBase, LIBJS_BIN, [...this.args, file], this.env)
      const map = `/tmp/perf-${r.pid}.map`
      const regions = readLibjsMap(map)
      fs.rmSync(map, {force: true})
      return {...r, regions, threads: jsThreadFirst(threadFiles(outBase, r.pid))}
    }
  }
}

export const ENGINES = {
  ant: ant('ant'),
  'ant-mir': ant('ant-mir'),
  'ant-interp': ant('ant-interp'),
  libjs: libjs('libjs'),
  'libjs-interp': libjs('libjs-interp'),
  v8: v8([]),
  'v8-sparkplug': v8(['--max-opt=1']),
  'v8-maglev': v8(['--max-opt=2']),
  jsc: {
    version: () => 'bun ' + spawnSync('bun', ['--version'], {encoding: 'utf8'}).stdout.trim(),
    run(file, outBase) {
      // (its code's ranges as it prints them: under valgrind its jitdump loses what the compile threads wrote)
      const r = valgrind(outBase, 'bun', [file], {BUN_JSC_dumpDisassembly: '1'})
      return {...r, stdout: r.stdout.split('\n').filter(l => l.startsWith('jitdb ')).join('\n'), regions: readJscDisassembly(r.stdout + '\n' + r.stderr),
        threads: threadFiles(outBase, r.pid)}
    }
  },
  helder: {
    bin: path.join(ROOT, 'bin/jitdb/helder-js'),
    version() {
      const g = spawnSync('git', ['-C', ROOT, 'rev-parse', '--short', 'HEAD'], {encoding: 'utf8'}).stdout.trim()
      return 'helder-js ' + g
    },
    run(file, outBase) {
      // (one collector thread: under valgrind, which runs one thread at a time, parallel marking spins)
      const r = valgrind(outBase, this.bin, ['--print-code=*', file], {RT_GC_THREADS: '1'})
      // (the interpreter's bytecodes per function, from a build that counts them: what its Ir is shared out by)
      const ops = spawnSync(this.bin + '-ops', ['--trace-tier', '--trace-deopt', file], {encoding: 'utf8', env: {...process.env, RT_GC_THREADS: '1'}, maxBuffer: 1 << 28})
      if (ops.status !== 0) throw new Error('helder-js-ops: ' + ops.stderr.slice(-2000))
      const base = path.basename(file)
      const counts = []
      for (const line of ops.stderr.split('\n')) {
        if (!line.startsWith('{"ev":"ops"')) continue
        const e = JSON.parse(line), loc = e.loc.match(/^(.*):(\d+):(\d+)$/)
        if (loc && loc[1] == base) counts.push({key: `${loc[2]}:${loc[3]}`, ops: e.ops})
      }
      return {...r, regions: readHelderCode(r.stderr, file), threads: threadFiles(outBase, r.pid), ops: counts,
        events: helderEvents(ops.stderr, file)}
    }
  }
}
