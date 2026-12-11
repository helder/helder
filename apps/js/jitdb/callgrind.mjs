// A callgrind file (--dump-instr=yes, positions "instr line", event Ir) read
// for each instruction's own cost: the instructions executed at each address
// in code with no object file (what a JIT wrote), and per named function
// elsewhere. A call's line (after calls=) is the callee's inclusive cost and
// is not counted as the caller's own, only used for the next line's relative
// address; a call from anonymous code into a native (a builtin, a runtime
// helper) is counted apart, as the calling code's helpers (inclusive: what a
// builtin calls back into, a callback's code, counts there too).
import fs from 'node:fs'

export function readCallgrind(file) {
  const text = fs.readFileSync(file, 'utf8')
  const objNames = new Map(), fnNames = new Map()
  const byAddr = new Map() // address in anonymous code -> Ir
  const byFn = new Map()   // "object\tfunction" -> Ir
  const helpers = new Map() // address in anonymous code -> [[native, inclusive Ir], ...] it called
  const edges = new Map()   // "object\tfunction" -> {self, calls: [[callee key or null for JIT code, inclusive Ir]]}
  let ob = '', fn = '', anon = false, addr = 0n, skip = false, total = 0, cob = null, cfn = null
  const named = (map, rest) => {
    const m = rest.match(/^\((\d+)\)(?: (.*))?$/)
    if (!m) return rest
    if (m[2] !== undefined) map.set(m[1], m[2])
    return map.get(m[1])
  }
  for (const line of text.split('\n')) {
    if (line === '') continue
    const c = line.charCodeAt(0)
    // (a position line: 0x.., +n, -n, * ; then line ; then Ir)
    if (c === 48 || c === 43 || c === 45 || c === 42) {
      const sp1 = line.indexOf(' '), sp2 = line.indexOf(' ', sp1 + 1)
      const a = line.slice(0, sp1)
      if (a[0] === '0') addr = BigInt(a)
      else if (a[0] === '+') addr += BigInt(a.slice(1))
      else if (a[0] === '-') addr -= BigInt(a.slice(1))
      if (skip) {
        skip = false
        const inc = sp2 < 0 ? 0 : Number(line.slice(sp2 + 1))
        const calleeOb = cob ?? ob
        const callee = calleeOb === '???' ? null : calleeOb + '\t' + (cfn ?? fn)
        if (anon) {
          // (a call out of JIT code into a native: the native and its inclusive cost, the caller's helpers)
          if (callee) { const l = helpers.get(addr) ?? []; l.push([callee, inc]); helpers.set(addr, l) }
        } else {
          const k = ob + '\t' + fn
          const e = edges.get(k) ?? {self: 0, calls: []}
          e.calls.push([callee, inc])
          edges.set(k, e)
        }
        cob = null
        cfn = null
        continue
      }
      const ir = sp2 < 0 ? 0 : Number(line.slice(sp2 + 1))
      total += ir
      if (anon) byAddr.set(addr, (byAddr.get(addr) ?? 0) + ir)
      else {
        const k = ob + '\t' + fn
        byFn.set(k, (byFn.get(k) ?? 0) + ir)
        const e = edges.get(k) ?? {self: 0, calls: []}
        e.self += ir
        edges.set(k, e)
      }
      continue
    }
    const eq = line.indexOf('=')
    if (eq < 0) continue
    const key = line.slice(0, eq), rest = line.slice(eq + 1)
    if (key === 'ob') { ob = named(objNames, rest); anon = ob === '???' }
    else if (key === 'fn') fn = named(fnNames, rest)
    else if (key === 'cob') cob = named(objNames, rest)
    else if (key === 'cfn') cfn = named(fnNames, rest)
    else if (key === 'calls') skip = true
  }
  return {byAddr, byFn, helpers, edges, total}
}

// each native's share of its inclusive cost that is its own or other natives' (not JIT code, nor what `excluded`
// natives do, which is counted elsewhere): self plus its calls' inclusive costs at their callees' shares, over its
// inclusive cost, to a fixed point (as gprof shares a callee's cost among its callers, every call costing the same)
export function nativeShares(edges, excluded) {
  const share = new Map()
  for (const k of edges.keys()) share.set(k, excluded(k) ? 0 : 1)
  for (let it = 0; it < 30; it++) {
    let moved = 0
    for (const [k, e] of edges) {
      if (excluded(k)) continue
      let inc = e.self, own = e.self
      for (const [callee, c] of e.calls) { inc += c; if (callee) own += c * (share.get(callee) ?? (excluded(callee) ? 0 : 1)) }
      const v = inc > 0 ? own / inc : 1
      moved = Math.max(moved, Math.abs(v - share.get(k)))
      share.set(k, v)
    }
    if (moved < 1e-4) break
  }
  return share
}

// the helpers' cost at each address of JIT code: each native it called, inclusive, at that native's share
export function helperCost(helpers, share, excluded) {
  const out = new Map()
  for (const [addr, calls] of helpers) {
    let v = 0
    for (const [callee, inc] of calls) if (!excluded(callee)) v += inc * (share.get(callee) ?? 1)
    if (v > 0) out.set(addr, v)
  }
  return out
}

// code regions [{start: BigInt, size, name}] (later ones win where they
// overlap, as code a JIT freed and wrote again) and each one's Ir
export function attribute(byAddr, regions) {
  const sorted = regions.map((r, i) => ({...r, i})).sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : a.i - b.i))
  const starts = sorted.map(r => r.start)
  const cost = new Map(), overlap = {n: 0}
  let unmapped = 0
  for (const [addr, ir] of byAddr) {
    // (the last region starting at or before addr that holds it; the latest written of those)
    let lo = 0, hi = starts.length - 1, at = -1
    while (lo <= hi) { const m = (lo + hi) >> 1; if (starts[m] <= addr) { at = m; lo = m + 1 } else hi = m - 1 }
    let best = null
    for (let j = at; j >= 0 && j > at - 64; j--) {
      const r = sorted[j]
      if (addr < r.start + BigInt(r.size) && (!best || r.i > best.i)) best = r
    }
    if (!best) { unmapped += ir; continue }
    cost.set(best.i, (cost.get(best.i) ?? 0) + ir)
  }
  return {cost, unmapped}
}
