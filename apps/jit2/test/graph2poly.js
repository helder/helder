// --graph2 (E35): reads whose cache has two ways (two layouts), fields of
// different kinds in each, a third layout after compiling, overflow
// properties, and a read that misses everywhere.
function sumX(os) {
  let s = 0
  for (let i = 0; i < os.length; i++) s += os[i].x
  return s
}
const two = []
for (let i = 0; i < 30; i++) two.push(i % 2 ? {x: i, y: 1} : {y: 2.5, x: i + 0.5})
let a = 0
for (let r = 0; r < 300; r++) a += sumX(two)
console.log(a)
// a third layout, then a string field, then a missing one
const three = two.slice(); three.push({z: 1, x: 3})
console.log(sumX(three), sumX([{x: 1}, {y: 1, x: 'q'}]), sumX([{y: 1}, {x: 1, y: 2}]))

function big(n) {
  const o = {}
  for (let i = 0; i < n; i++) o['p' + i] = i
  o.x = n
  return o
}
const wide = [big(20), {x: 1.5}, big(20), {x: 2.5}]
let b = 0
for (let r = 0; r < 300; r++) b += sumX(wide)
console.log(b)

function kinds(os) {
  let c = 0
  for (let i = 0; i < os.length; i++) { const v = os[i].v; if (v === true) c++; else if (v === null) c += 2; else c += 3 }
  return c
}
const ks = []
for (let i = 0; i < 20; i++) ks.push(i % 3 ? {v: i % 2 === 0, w: 0} : {w: 1, v: null})
let c = 0
for (let r = 0; r < 300; r++) c += kinds(ks)
console.log(c, kinds([{v: 'x'}]))
