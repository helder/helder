// --graph2 --graph2-inline (E38): exits inside inlined callees. The callee's
// operands change kind after the caller is compiled (int, then double, then
// -0, then a string), so the inlined body exits and both frames are rebuilt.
function dot(a, b) { return a.x * b.x + a.y * b.y }
function addv(a, b) { return {x: a.x + b.x, y: a.y + b.y} }
function run(vs, n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const v = vs[i % vs.length]
    const w = addv(v, v)
    s += dot(v, w)
  }
  return s
}
const ints = [{x: 1, y: 2}, {x: 3, y: -4}, {x: 0, y: 5}]
let r = 0
for (let k = 0; k < 200; k++) r += run(ints, 30)
console.log(r)
console.log(run([{x: 0.5, y: 1.25}, {x: 2, y: 3}], 40))
console.log(1 / dot({x: 0, y: 0}, {x: -1, y: -1}) === -Infinity, run([{x: 0, y: -0}], 5))
console.log(run([{x: 1, y: 2}, {x: 'a', y: 2}], 6))
console.log(run([{x: 2147483647, y: 2}, {x: 1e300, y: 1e10}], 8))
