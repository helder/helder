// What every benchmark here runs, under helder-js and node alike: its result
// goes to stdout (compared with node's), its times to stderr.
const SAMPLES = 5
// (a sample repeats fn this long: helder's clock is the web's, 0.1 ms)
const SAMPLE_MS = 20

// fn run twice to warm up, then SAMPLES samples of ms per run, each run
// giving the same result
export function bench(name, fn) {
  const first = []
  let check
  for (let i = 0; i < 2; i++) {
    const t0 = performance.now()
    const r = fn()
    first.push(performance.now() - t0)
    if (i === 0) check = r
    else same(name, r, check)
  }
  const reps = Math.max(1, Math.ceil(SAMPLE_MS / Math.max(first[1], 0.05)))
  const times = []
  for (let s = 0; s < SAMPLES; s++) {
    const t0 = performance.now()
    for (let k = 0; k < reps; k++) same(name, fn(), check)
    times.push((performance.now() - t0) / reps)
  }
  report(name, check, [...first, ...times], 2)
}

// fn run once: what a cold start costs (compile cost, tier-up policy)
export function once(name, fn) {
  const t0 = performance.now()
  const r = fn()
  report(name, r, [performance.now() - t0], 0)
}

function same(name, r, check) {
  if (r !== check) throw new Error(`${name}: ${r} !== ${check}`)
}

function report(name, result, times, warmup) {
  console.log(`${name} ${result}`)
  console.error('__TIME__ ' + JSON.stringify({name, warmup, times}))
}
