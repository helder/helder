// --graph2 --graph2-inline (E38): inlined callees that add properties to
// objects the caller holds (layout transitions inside the inlined body), so
// the caller's knowledge of those objects is stale after the call.
function tag(o, v) { o.t = v; return o }
function grow(o, i) { o['p' + (i & 7)] = i; return i }
function run(n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const o = {x: i}
    tag(o, i * 2)
    s += o.x + o.t
    if (i % 5 === 0) { grow(o, i); s += o.x + (o.p0 || 0) }
  }
  return s
}
let r = 0
for (let k = 0; k < 300; k++) r += run(20)
console.log(r, run(40))
function setY(o) { o.y = 1.5; return 0 }
function readXY(os) {
  let s = 0
  for (let i = 0; i < os.length; i++) { const o = os[i]; s += o.x; setY(o); s += o.y + o.x }
  return s
}
const os = []
for (let i = 0; i < 20; i++) os.push({x: i})
for (let k = 0; k < 200; k++) r += readXY(os.map(o => ({x: o.x})))
console.log(r, readXY([{x: 1, y: 'a'}, {x: 2}]))
