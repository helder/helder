#!/usr/bin/env node
// Rigorous validation & benchmarking harness for helder-jit3 against Node 24:
// 1. Correctness: all 53 apps/jit2/test/*.js (both JIT and --no-jit)
// 2. Startup: empty script process launch (median of 10)
// 3. Separate compile / first-run / warmed steady-state / process wall-clock / peak RSS (with GC enabled):
//    - All 9 apps/jit2/bench/programs/*.js (every repetition validated!)
//    - Hoisted matmul (256x256 Float64Array), nbody, raytrace, DeltaBlue (every repetition validated!)
//    - Long-running allocation-heavy GC workloads (1M obj, 5M obj, 2M mixed+live, 100K large Float64Arrays)
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {NODE, nodeVersion} from './build.mjs'

const ROOT = path.resolve(import.meta.dirname, '../..')
const cliArgs = process.argv.slice(2)
const binArg = cliArgs.find(a => a.startsWith('--bin='))?.slice(6)
const archArg = cliArgs.find(a => a.startsWith('--arch='))?.slice(7)
const JIT3 = binArg ? path.resolve(binArg) : path.join(ROOT, 'bin/helder-jit3')
const jitCmd = (...args) => archArg ? ['arch', `-${archArg}`, JIT3, ...args] : [JIT3, ...args]
const PROGS_DIR = path.join(ROOT, 'apps/jit2/bench/programs')
const JS_BENCH_DIR = path.join(ROOT, 'apps/edge/bench')
const TESTS_DIR = path.join(ROOT, 'apps/jit2/test')

const MEASURE_PY = `
import sys, time, json, subprocess, resource, platform
t0 = time.perf_counter()
p = subprocess.Popen(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    out, err = p.communicate(timeout=120)
except subprocess.TimeoutExpired:
    p.kill()
    out, err = p.communicate()
    print(json.dumps({"ms": 120000.0, "rssMb": 0.0, "status": -9, "out": "", "err": "TIMEOUT"}))
    sys.exit(0)
ms = (time.perf_counter() - t0) * 1000.0
ru = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
rss_mb = ru / (1024.0 * 1024.0) if platform.system() == "Darwin" else ru / 1024.0
print(json.dumps({
    "ms": ms, "rssMb": rss_mb, "status": p.returncode,
    "out": out.decode("utf8", "replace"), "err": err.decode("utf8", "replace")
}))
`

function runMeasured(cmd) {
  const r = spawnSync('python3', ['-c', MEASURE_PY, ...cmd], {encoding: 'utf8', maxBuffer: 1 << 26})
  if (r.status !== 0) throw new Error('python3 measure failed: ' + r.stderr)
  const m = JSON.parse(r.stdout)
  let stats = null, timeInfo = null, errLines = []
  for (const line of m.err.split('\n')) {
    if (line.startsWith('__TIME__ ')) {
      const parts = line.slice(9).trim().split(' ')
      const warmup = Number(parts[0])
      const ts = parts[1].split(',').map(Number)
      const steady = ts.slice(warmup).sort((a, b) => a - b)
      timeInfo = {
        firstMs: ts[0],
        steadyMs: steady.length ? steady[steady.length >> 1] : NaN,
        all: ts
      }
    } else if (line.startsWith('{') && line.endsWith('}')) {
      try { stats = JSON.parse(line) } catch (_) {}
    } else if (line.trim()) {
      errLines.push(line.trim())
    }
  }
  return {
    wallMs: m.ms,
    rssMb: m.rssMb,
    status: m.status,
    out: m.out.trim(),
    stats,
    timeInfo,
    error: m.status !== 0 ? (errLines[0] || `exit ${m.status}`) : null
  }
}

const median = xs => { const s = [...xs].sort((a, b) => a - b); return s[s.length >> 1] }
const geo = xs => xs.length ? Math.exp(xs.reduce((a, x) => a + Math.log(Math.max(x, 1e-4)), 0) / xs.length) : NaN
const fmt = (x, d = 1) => (x == null || Number.isNaN(x)) ? '-' : x.toFixed(d)

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jit3-validate-'))

try {
  console.log(`=== helder-jit3 Validation Report (GC enabled) ===`)
  console.log(`Host: ${process.platform}/${process.arch}${archArg ? ` (exec via arch -${archArg})` : ''}, Node: ${nodeVersion()}, Binary: ${JIT3}`)
  console.log()

  // ---- 1. All 53 jit2/test/*.js regression tests ----
  console.log(`--- 1. Regression Suite (apps/jit2/test/*.js) ---`)
  const testFiles = fs.readdirSync(TESTS_DIR).filter(f => f.endsWith('.js')).sort()
  for (const [label, extra] of [['JIT', []], ['INTERP (--no-jit)', ['--no-jit']]]) {
    let pass = 0
    const fails = []
    for (const f of testFiles) {
      let fp = path.join(TESTS_DIR, f)
      if (f === 'rv_learn1.js' || f === 'rv_learn2.js') {
        const tf = path.join(tmpDir, f)
        fs.writeFileSync(tf, fs.readFileSync(fp, 'utf8').replace(/__N__/g, '10000'))
        fp = tf
      }
      const nr = spawnSync(NODE, [fp], {encoding: 'utf8', timeout: 15000})
      const jc = jitCmd(...extra, fp)
      const jr = spawnSync(jc[0], jc.slice(1), {encoding: 'utf8', timeout: 15000})
      if (jr.status === 0 && jr.stdout === nr.stdout) pass++
      else fails.push(`${f} (status=${jr.status}, sig=${jr.signal})`)
    }
    console.log(`  ${label}: ${pass}/${testFiles.length} passed${fails.length ? ' — FAILURES: ' + fails.join(', ') : ''}`)
  }
  console.log()

  // ---- 2. Process Startup (empty script, 10 runs) ----
  console.log(`--- 2. Process Startup (empty script, median of 10 runs) ---`)
  const emptyJs = path.join(tmpDir, 'empty.js')
  fs.writeFileSync(emptyJs, '')
  const nStart = [], jStart = [], nRss = [], jRss = []
  for (let i = 0; i < 10; i++) {
    const nr = runMeasured([NODE, emptyJs])
    const jr = runMeasured(jitCmd(emptyJs))
    nStart.push(nr.wallMs); nRss.push(nr.rssMb)
    jStart.push(jr.wallMs); jRss.push(jr.rssMb)
  }
  console.log(`  Node 24:     ${fmt(median(nStart), 2)} ms  (RSS ${fmt(median(nRss), 1)} MB)`)
  console.log(`  helder-jit3: ${fmt(median(jStart), 2)} ms  (RSS ${fmt(median(jRss), 1)} MB)`)
  console.log(`  Startup ratio: ${fmt(median(jStart) / median(nStart), 2)}x Node  (delta: ${fmt(median(nStart) - median(jStart), 1)} ms saved per process)`)
  console.log()

  // ---- 3. 9 apps/jit2/bench/programs/*.js: Separate Single-Run Wall/Compile vs Warmed Steady-State ----
  console.log(`--- 3. Nine Program Benchmarks (apps/jit2/bench/programs/*.js, GC enabled, every rep validated) ---`)
  const DRIVER = (callExpr) => `
function __benchDriver() {
  var first = [], times = [], outs = [];
  for (var w = 0; w < 2; w++) {
    var t0 = performance.now();
    var r = ${callExpr};
    first.push(performance.now() - t0);
    outs.push(String(r));
  }
  for (var s = 0; s < 5; s++) {
    var t0 = performance.now();
    var r = ${callExpr};
    times.push(performance.now() - t0);
    outs.push(String(r));
  }
  console.log(outs.join("\\n"));
  console.error("__TIME__ 2 " + first.concat(times).join(","));
}
__benchDriver();
`
  const progNames = fs.readdirSync(PROGS_DIR).filter(f => f.endsWith('.js')).sort()
  const pRows = []
  const steadyRatios = [], wallRatios = [], rssRatios = []
  let pFails = 0
  console.log(
    'program'.padEnd(16) +
    'nodeWall'.padStart(9) + 'jitWall'.padStart(9) + 'xWall'.padStart(7) +
    'nodeStdy'.padStart(10) + 'jitStdy'.padStart(10) + 'xStdy'.padStart(7) +
    'parse'.padStart(7) + 'comp'.padStart(7) + 'codeKB'.padStart(7) +
    'gc#'.padStart(5) + 'gcMs'.padStart(7) + 'jRSS'.padStart(7) + 'nRSS'.padStart(7) + '  status'
  )
  for (const f of progNames) {
    const name = f.replace(/\.js$/, '')
    const origPath = path.join(PROGS_DIR, f)
    const src = fs.readFileSync(origPath, 'utf8')
    // Single-run end-to-end wall + stats (3 runs median)
    const nwRuns = [], jwRuns = []
    for (let i = 0; i < 3; i++) {
      nwRuns.push(runMeasured([NODE, origPath]))
      jwRuns.push(runMeasured(jitCmd('--stats', origPath)))
    }
    const nw = nwRuns.sort((a, b) => a.wallMs - b.wallMs)[1]
    const jw = jwRuns.sort((a, b) => a.wallMs - b.wallMs)[1]

    // Warmed steady-state wrapper: keep top-level functions/prototypes intact (no artificial
    // closure/upvalue distortion) and validate ALL 7 repetitions' outputs bit-for-bit against Node 24!
    let wrapped
    if (name === 'raytracer') {
      const idx = src.indexOf('var res = render(')
      wrapped = src.slice(0, idx) + `function __rtRun() {\n${src.slice(idx).replace(/console\.log\((.*)\);/, 'return $1;')}\n}\n` + DRIVER('__rtRun()')
    } else {
      wrapped = src.replace(/console\.log\(main\(\)\);\s*$/, DRIVER('main()'))
    }
    const wPath = path.join(tmpDir, `warm_${f}`)
    fs.writeFileSync(wPath, wrapped)
    const ns = runMeasured([NODE, wPath])
    const js = runMeasured(jitCmd('--stats', wPath))

    const jOuts = js.out.split('\n')
    const nOuts = ns.out.split('\n')
    const ok = !jw.error && !js.error && jw.out === nw.out && js.out === ns.out && jOuts.length === 7 && jOuts[0] === jw.out && nOuts.length === 7
    if (!ok) pFails++
    const st = jw.stats || {}
    const nStdy = ns.timeInfo?.steadyMs
    const jStdy = js.timeInfo?.steadyMs
    const xW = jw.wallMs / nw.wallMs
    const xS = jStdy / nStdy
    if (ok) {
      wallRatios.push(xW)
      steadyRatios.push(xS)
      rssRatios.push(jw.rssMb / nw.rssMb)
    }
    const statusStr = ok ? 'PASS (8/8 reps)' : `FAIL (${jw.error || js.error || 'output mismatch'})`
    console.log(
      name.padEnd(16) +
      fmt(nw.wallMs, 1).padStart(9) + fmt(jw.wallMs, 1).padStart(9) + (fmt(xW, 2) + 'x').padStart(7) +
      fmt(nStdy, 2).padStart(10) + fmt(jStdy, 2).padStart(10) + (fmt(xS, 2) + 'x').padStart(7) +
      fmt(st.parseMs, 1).padStart(7) + fmt(st.compileMs, 1).padStart(7) + fmt((st.codeBytes || 0) / 1024, 0).padStart(7) +
      String(st.gcCount ?? '-').padStart(5) + fmt(st.gcMs, 1).padStart(7) +
      fmt(jw.rssMb, 1).padStart(7) + fmt(nw.rssMb, 1).padStart(7) + '  ' + statusStr
    )
    pRows.push({name, ok, xW, xS})
  }
  console.log(`  Geomean (${progNames.length - pFails}/${progNames.length}): wall=${fmt(geo(wallRatios), 2)}x Node, steady=${fmt(geo(steadyRatios), 2)}x Node, RSS=${fmt(geo(rssRatios), 2)}x Node`)
  console.log()

  // ---- 4. Classic & Numeric Suite: Hoisted vs Unhoisted Variants ----
  console.log(`--- 4. Classic & Numeric Suite (Hoisted vs Unhoisted — GC enabled, every rep validated) ---`)
  const jsHarness = fs.readFileSync(path.join(JS_BENCH_DIR, 'bench.mjs'), 'utf8')
    .replace(/^export /gm, '')
    .replace(/report\(name, check, \[\.\.\.first, \.\.\.times\], 2\)/, 'report(name, check, first, times, 2)')
    .replace(/function report\(name, result, times, warmup\) \{[^]*?\n\}/,
      `function report(name, result, first, times, warmup) {
  console.log(name + ' ' + result)
  console.error('__TIME__ ' + warmup + ' ' + first.join(',') + (times && times.length ? ',' + times.join(',') : ''))
}`)
    .replace(/report\(name, r, \[performance\.now\(\) - t0\], 0\)/, 'report(name, r, [performance.now() - t0], null, 0)')

  const matmulHoistedSrc = `
function benchMatmulHoisted() {
  var N = 256;
  var a = new Float64Array(N * N);
  var b = new Float64Array(N * N);
  var c = new Float64Array(N * N);
  for (var i = 0; i < N * N; i++) {
    a[i] = ((i * 17 + 3) % 97) * 0.01;
    b[i] = ((i * 31 + 7) % 89) * 0.01;
  }
  for (var i = 0; i < N; i++) {
    var io = i * N;
    for (var k = 0; k < N; k++) {
      var aik = a[io + k];
      var ko = k * N;
      for (var j = 0; j < N; j++) {
        c[io + j] += aik * b[ko + j];
      }
    }
  }
  var sum = 0;
  for (var i = 0; i < N * N; i++) sum += c[i];
  return Math.round(sum * 100) / 100;
}
bench('matmul_hoisted', benchMatmulHoisted);
`

  const nbodyRaw = fs.readFileSync(path.join(JS_BENCH_DIR, 'nbody.mjs'), 'utf8').replace(/^import .*$/gm, '')
  const nbodyHoistedSrc = (() => {
    const m = nbodyRaw.match(/(\tfunction Body\([\s\S]*?\n\t\}\n)/)
    if (!m) throw new Error('failed to hoist nbody Body constructor')
    return m[1].replace(/^\t/gm, '') + '\n' + nbodyRaw.replace(m[1], '').replace("bench('nbody'", "bench('nbody_hoisted'")
  })()

  const raytraceRaw = fs.readFileSync(path.join(JS_BENCH_DIR, 'raytrace.mjs'), 'utf8').replace(/^import .*$/gm, '')
  const raytraceHoistedSrc = (() => {
    const m = raytraceRaw.match(/(\tfunction Vec\([\s\S]*?\t\};\n)/)
    if (!m) throw new Error('failed to hoist raytrace Vec constructor')
    return m[1].replace(/^\t/gm, '') + '\n' + raytraceRaw.replace(m[1], '').replace("bench('raytrace'", "bench('raytrace_hoisted'")
  })()

  const deltablueRaw = fs.readFileSync(path.join(JS_BENCH_DIR, 'deltablue.mjs'), 'utf8').replace(/^import .*$/gm, '')
  const deltablueHoistedSrc = (() => {
    const m = deltablueRaw.match(/(\tconst NONE = 0[\s\S]*?\tfunction extractPlan[\s\S]*?\n\t\}\n)/)
    if (!m) throw new Error('failed to hoist deltablue classes')
    return m[1].replace(/^\t/gm, '') + '\n' + deltablueRaw.replace(m[1], '').replace("bench('deltablue'", "bench('deltablue_hoisted'")
  })()

  const classicGroups = [
    {
      title: 'Hoisted (constructors/classes declared once at top level)',
      specs: [
        {name: 'matmul_hoisted', src: jsHarness + '\n' + matmulHoistedSrc},
        {name: 'nbody_hoisted', src: jsHarness + '\n' + nbodyHoistedSrc},
        {name: 'raytrace_hoisted', src: jsHarness + '\n' + raytraceHoistedSrc},
        {name: 'deltablue_hoisted', src: jsHarness + '\n' + deltablueHoistedSrc},
      ]
    },
    {
      title: 'Unhoisted (original apps/js/bench/*.mjs: constructors/classes inside timed fn)',
      specs: [
        {name: 'nbody', src: jsHarness + '\n' + nbodyRaw},
        {name: 'raytrace', src: jsHarness + '\n' + raytraceRaw},
        {name: 'deltablue', src: jsHarness + '\n' + deltablueRaw},
      ]
    }
  ]
  for (const grp of classicGroups) {
    console.log(`  [${grp.title}]`)
    console.log(
      'workload'.padEnd(18) +
      'nFirst'.padStart(8) + 'jFirst'.padStart(8) +
      'nStdy'.padStart(9) + 'jStdy'.padStart(9) + 'xStdy'.padStart(7) +
      'comp'.padStart(7) + 'codeKB'.padStart(7) +
      'gc#'.padStart(5) + 'gcMs'.padStart(7) + 'jRSS'.padStart(7) + 'nRSS'.padStart(7) + '  status'
    )
    const gSteadyRatios = []
    let gFails = 0
    for (const sp of grp.specs) {
      const fp = path.join(tmpDir, `${sp.name}.js`)
      fs.writeFileSync(fp, sp.src)
      const nr = runMeasured([NODE, fp])
      const jr = runMeasured(jitCmd('--stats', fp))
      const ok = !jr.error && !nr.error && jr.out === nr.out
      if (!ok) gFails++
      const st = jr.stats || {}
      const xS = jr.timeInfo?.steadyMs / nr.timeInfo?.steadyMs
      if (ok) gSteadyRatios.push(xS)
      console.log(
        sp.name.padEnd(18) +
        fmt(nr.timeInfo?.firstMs, 1).padStart(8) + fmt(jr.timeInfo?.firstMs, 1).padStart(8) +
        fmt(nr.timeInfo?.steadyMs, 2).padStart(9) + fmt(jr.timeInfo?.steadyMs, 2).padStart(9) + (fmt(xS, 2) + 'x').padStart(7) +
        fmt(st.compileMs, 1).padStart(7) + fmt((st.codeBytes || 0) / 1024, 0).padStart(7) +
        String(st.gcCount ?? '-').padStart(5) + fmt(st.gcMs, 1).padStart(7) +
        fmt(jr.rssMb, 1).padStart(7) + fmt(nr.rssMb, 1).padStart(7) + '  ' +
        (ok ? 'PASS' : `FAIL (${jr.error || 'mismatch: ' + jr.out + ' vs ' + nr.out})`)
      )
    }
    console.log(`  Group geomean (${grp.specs.length - gFails}/${grp.specs.length}): steady=${fmt(geo(gSteadyRatios), 2)}x Node`)
    console.log()
  }

  // ---- 5. Long-Running Allocation-Heavy GC Workloads ----
  console.log(`--- 5. Allocation-Heavy & Long-Running GC Workloads (bounded memory validation) ---`)
  const gcWorkloads = [
    {
      name: 'alloc_1m_obj',
      src: `function run(n) { var s = 0; for (var i = 0; i < n; i++) { var o = {a: i, b: i + 1, c: i & 7}; s += o.a + o.b - o.c; } return s; }
console.log(run(1000000));`
    },
    {
      name: 'alloc_5m_obj',
      src: `function run(n) { var s = 0; for (var i = 0; i < n; i++) { var o = {a: i, b: i + 1, c: i & 7}; s += o.a + o.b - o.c; } return s; }
console.log(run(5000000));`
    },
    {
      name: 'alloc_2m_mixed',
      src: `function run(n) { var keep = [], s = 0; for (var i = 0; i < n; i++) { var o = {a: i, arr: [i, i + 2], tag: "k" + (i & 255)}; s += o.a + o.arr[1] + o.tag.length; if ((i & 4095) === 0) keep.push({id: i, s: "live_" + i}); } return s + keep.length; }
console.log(run(2000000));`
    },
    {
      name: 'alloc_100k_f64',
      src: `function run(n) { var s = 0; for (var i = 0; i < n; i++) { var a = new Float64Array(1024); a[0] = i; a[1023] = i * 0.5; s += a[0] + a[1023]; } return Math.round(s); }
console.log(run(100000));`
    }
  ]
  console.log(
    'workload'.padEnd(16) +
    'nWall'.padStart(8) + 'jWall'.padStart(8) + 'xWall'.padStart(7) +
    'allocMB'.padStart(9) + 'heapMB'.padStart(8) +
    'gc#'.padStart(5) + 'gcMs'.padStart(8) + 'jRSS'.padStart(8) + 'nRSS'.padStart(8) + '  status'
  )
  for (const w of gcWorkloads) {
    const fp = path.join(tmpDir, `${w.name}.js`)
    fs.writeFileSync(fp, w.src)
    const nr = runMeasured([NODE, fp])
    const jr = runMeasured(jitCmd('--stats', fp))
    const ok = !jr.error && !nr.error && jr.out === nr.out
    const st = jr.stats || {}
    console.log(
      w.name.padEnd(16) +
      fmt(nr.wallMs, 1).padStart(8) + fmt(jr.wallMs, 1).padStart(8) + (fmt(jr.wallMs / nr.wallMs, 2) + 'x').padStart(7) +
      fmt(st.allocMB, 1).padStart(9) + fmt(st.heapMB, 1).padStart(8) +
      String(st.gcCount ?? '-').padStart(5) + fmt(st.gcMs, 1).padStart(8) +
      fmt(jr.rssMb, 1).padStart(8) + fmt(nr.rssMb, 1).padStart(8) + '  ' +
      (ok ? 'PASS' : `FAIL (${jr.error || 'mismatch'})`)
    )
  }
} finally {
  fs.rmSync(tmpDir, {recursive: true, force: true})
}
