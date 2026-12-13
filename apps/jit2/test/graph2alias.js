// --graph2 (E35): a field read again in the same block reuses the first
// read only until a store to that offset through any object (the same
// object under two names here), a call or a transition.
function P(x, y) { this.x = x; this.y = y }
function pair(a, b) {
  let s = 0
  for (let i = 0; i < 10; i++) {
    const u = a.x + b.x
    b.x = b.x + 1
    const v = a.x * 2 + a.y
    s += u + v
  }
  return s
}
let t = 0
for (let r = 0; r < 200; r++) {
  const p = new P(r % 7, 0.5), q = new P(1.5, 2)
  t += pair(p, q) + pair(p, p)
}
console.log(t)

// another layout with a different field at the same offset
function mix(a, b) {
  let s = 0
  for (let i = 0; i < 10; i++) { s += a.x; b.z = i; s += a.x }
  return s
}
let m = 0
for (let r = 0; r < 200; r++) { const o = {x: r}; m += mix(o, {z: 0}) + mix(o, o) }
console.log(m)

// a call between two reads, and a transition
let side = null
function poke() { if (side) side.x = side.x + 100 }
function calls(a) {
  let s = 0
  for (let i = 0; i < 5; i++) { s += a.x; poke(); s += a.x; a['k' + (i % 2)] = i; s += a.x }
  return s
}
let c = 0
for (let r = 0; r < 200; r++) { const o = {x: 1}; side = r % 2 ? o : null; c += calls(o) }
console.log(c)
