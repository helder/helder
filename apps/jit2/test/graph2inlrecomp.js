// --graph2 --graph2-inline (E38): a callee compiled again (its outcomes
// change after a caller inlined it) while copies of it stay inlined in
// callers, and a callee's code replaced by another function at the site.
function mul(a, b) { return a * b }
function sq(a) { return mul(a, a) }
function sum(n, f) {
  let s = 0
  for (let i = 0; i < n; i++) s += f(i)
  return s
}
function cube(n) {
  let s = 0
  for (let i = 0; i < n; i++) s += mul(i, sq(i))
  return s
}
let t = 0
for (let k = 0; k < 300; k++) t += cube(20)
console.log(t)
// mul standalone learns doubles; the inlined copies in cube must too
for (let k = 0; k < 300; k++) t += mul(k + 0.5, 2)
console.log(t, cube(20), sq(1.5), sq(-0), 1 / sq(-0) === Infinity)
for (let k = 0; k < 300; k++) t += cube(10)
console.log(t)
// the site sees another callee
console.log(sum(10, sq), sum(10, x => x + 1), sum(10, sq))
// an overflow inside an inlined int multiply
console.log(cube(2000), mul(65536, 65536), sq(46341))
