// Map and Set forEach with compiled callbacks: values, keys, this, changes while it runs, throws, nesting

function thrower(v) {
  if (v % 5 == 2) throw new Error('t')
  return v
}
function guarded(v) {
  try { return thrower(v) } catch (e) { return 100 }
}

function run(n) {
  const m = new Map(), s = new Set()
  for (let i = 0; i < n; i++) { m.set('k' + i, i); m.set(i, i * 2); s.add(i % 7) }
  let acc = 0
  m.forEach((v, k, map) => { acc += (typeof k === 'number' ? k : 1) + (v & 63) + (map === m ? 1 : 0) })
  s.forEach(function (v, k) { acc += v * k + this.w }, {w: 3})
  m.forEach((v, k) => { if (typeof k === 'string' && v % 3 === 0) m.delete(k); if (v === 4) m.set('late', 99) })
  m.forEach(v => { if (v === 99) acc += 1000 })
  s.forEach(v => s.forEach(w => { acc += v * w }))
  try {
    m.forEach(v => { if (v === 10) throw new Error('at ' + v) })
  } catch (e) { acc += e.message.length }
  m.forEach(v => { try { if (v === 6) throw 1 } catch (e) { acc += 7 } })
  m.forEach(v => { acc += guarded(v) })
  try { s.forEach(v => { acc += thrower(v) }) } catch (e) { acc += 3 }
  return acc + m.size + s.size
}
let t = 0
for (let i = 0; i < 300; i++) t += run(30)
console.log(t, run(40))
