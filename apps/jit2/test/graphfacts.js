// Layout facts on the hot path (E32-A1): a miss that exits must not leave
// stale facts; transitions, callees that add properties, aliases, a method
// that changes its receiver's layout.
function P(x, y) { this.x = x; this.y = y }
function sum(ps) {
  let s = 0
  for (let i = 0; i < ps.length; i++) {
    const p = ps[i]
    s += p.x - p.y + p.x * p.y
  }
  return s
}
const ps = []
for (let i = 0; i < 64; i++) ps.push(new P(i, i * 0.5))
let t = 0
for (let r = 0; r < 300; r++) {
  if (r === 200) ps[5] = {y: 2, x: 1}           // another layout: the miss, late
  if (r === 250) { ps[7] = new P(3, 4); ps[7].extra = 1 }
  t += sum(ps)
}
console.log(t)

// a transition of the same object inside the loop
function grow(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    s += o.a
    if (i === n >> 1) o.b = i          // transition mid-loop
    s += o.a + (o.b === undefined ? 0 : o.b)
  }
  return s
}
let g = 0
for (let r = 0; r < 300; r++) g += grow({a: r}, 20)
console.log(g)

// a callee that adds a property to a loop object
function add(o, i) { if (i === 7) o['k' + i] = i }
function callee(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) { s += o.v; add(o, i); s += o.v }
  return s
}
let c = 0
for (let r = 0; r < 300; r++) c += callee({v: 2}, 12)
console.log(c)

// an alias: a = b, a transition through a, reads through b
function alias(b, n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const a = b
    s += b.p
    if (i === 3) a.q = 1
    if (i === 5) { a.r = 10; a.p = 7 }
    s += b.p + (b.q || 0)
  }
  return s
}
let al = 0
for (let r = 0; r < 300; r++) al += alias({p: 1}, 10)
console.log(al)

// a method that changes its receiver's layout, called in a loop
function viaMethod(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) s += o.w + o.f() + o.z
  return s
}
let vg = 0
for (let r = 0; r < 300; r++) {
  const o = {w: 1, z: 2, f() { return 0 }}
  if (r > 280) o.f = function () { this.extra = 1; this.more = 2; this.z = 5; return 1 }
  vg += viaMethod(o, 8)
}
console.log(vg)
