// --graph2 (E35): cells and closures in Graph's code: captured locals read
// and written in a hot loop, a closure made per iteration (a let per
// iteration), a captured variable changed by a call, a TDZ read that throws.
function counter(n) {
  let c = 0
  const inc = d => { c += d }
  for (let i = 0; i < n; i++) { inc(i & 3); c = c + 1 }
  return c
}
let t = 0
for (let r = 0; r < 100; r++) t += counter(r)
console.log(t)

function makers(n) {
  const fs = []
  for (let i = 0; i < n; i++) fs.push(() => i * 2)
  let s = 0
  for (let k = 0; k < fs.length; k++) s += fs[k]()
  return s
}
let m = 0
for (let r = 0; r < 100; r++) m += makers(r % 20)
console.log(m)

let shared = 1
function bump() { shared = shared * 2 % 1000003 }
function readShared(n) {
  let s = 0
  for (let i = 0; i < n; i++) { s += shared; if (i % 7 === 0) bump() }
  return s
}
let q = 0
for (let r = 0; r < 100; r++) q += readShared(30)
console.log(q, shared)

function tdz(n, early) {
  let s = 0
  const f = () => late + 1
  if (early) s += f()
  let late = n
  for (let i = 0; i < n; i++) s += f()
  return s
}
let e = 0, thrown = 0
for (let r = 0; r < 100; r++) { try { e += tdz(r % 9, r > 90) } catch (x) { thrown++; if (r === 99) console.log(x instanceof ReferenceError) } }
console.log(e, thrown)
