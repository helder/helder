// --graph2 (E35): element accesses after a miss (the runtime's read where
// the inline one fails, the slots the call reloads met in phis), non-int
// indices, writes out of bounds and to objects, typeof, object literals.
function until(a) {
  let i = 0, s = 0
  while (a[i] !== undefined) { s += a[i]; i++ }
  return s
}
const arr = []
for (let i = 0; i < 50; i++) arr.push(i)
let u = 0
for (let r = 0; r < 300; r++) u += until(arr)
console.log(u, until([1, , 3]), until({0: 5, 1: 6}), until('abc'))

function keyed(o, ks) {
  let s = 0
  for (let i = 0; i < ks.length; i++) { const v = o[ks[i]]; s += typeof v === 'number' ? v : 1 }
  return s
}
const obj = {a: 1, b: 2, 0: 3, 1.5: 4}
let k = 0
for (let r = 0; r < 300; r++) k += keyed(obj, ['a', 'b', 0, 1.5, 'zz', 7])
console.log(k, keyed([10, 20], [0, 1, 2, '1', -1]))

function scatter(n) {
  const a = [], o = {}
  for (let i = 0; i < n; i++) { a[i * 2] = i; o[i] = i * 3; a[i + 0.5] = 1 }
  let s = 0
  for (let i = 0; i < a.length; i++) s += a[i] === undefined ? 100 : a[i]
  for (let i = 0; i < n; i++) s += o[i]
  return s
}
let sc = 0
for (let r = 0; r < 200; r++) sc += scatter(12)
console.log(sc)

function lit(n) {
  let s = 0
  for (let i = 0; i < n; i++) { const p = {x: i, y: i * 0.5, tag: 'p'}; s += p.x + p.y + p.tag.length }
  return s
}
let l = 0
for (let r = 0; r < 200; r++) l += lit(20)
console.log(l)

// valueOf run by the runtime's operator on an element read after a miss
let gc = 0
const vo = {valueOf() { gc++; return 7 }}
function sum4(o) {
  let s = 0
  for (let i = 0; i < 4; i++) s += o[i]
  return s
}
let g4 = 0
for (let r = 0; r < 300; r++) g4 += sum4(r % 2 ? [1, 2, 3, vo] : [1, 2, 3])
console.log(g4, gc)
