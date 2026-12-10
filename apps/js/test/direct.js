'use strict'
// a MirJit body calling a strict function its site has seen: entered past the call stub's checks while
// the callee is that function, the generic call when it changes (another function, a bound one, a
// method of a class, a closure of the same code with other captures)
function add(a, b) { return a + b }
function sub(a, b) { return a - b }
function maker(k) { return (a, b) => a * k + b }
class P { m(a, b) { return a - b * 2 } }
const fs = [add, add, add, sub, add.bind(null, 100), maker(2), maker(3), P.prototype.m]
function run(n) {
  let t = 0
  const o = {f: add, g(a, b) { return a + b + 1 }}
  for (let i = 0; i < n; i++) {
    t = add(t, i) | 0
    t = o.g(t, 1) | 0
    if (i > n / 2) o.f = fs[i % fs.length]
    t = o.f(t, i & 7) | 0
  }
  return t
}
let r = 0
for (let i = 0; i < 60; i++) r += run(400)
console.log(r)
