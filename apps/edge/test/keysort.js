// comparators a.k - b.k sorted by their keys: stable, descending too, and a getter, an inherited key, NaN or a string the comparator called as before
let s = 7, out = []
const r = () => (s = (s * 1103515245 + 12345) & 0x7fffffff)
for (const n of [0, 1, 2, 5, 17, 33, 100, 1000]) {
  const a = []
  for (let i = 0; i < n; i++) a.push({key: r() % 20, idx: i})
  const b = a.slice(), c = a.slice()
  a.sort((x, y) => x.key - y.key)
  b.sort((p, q) => q.key - p.key)
  out.push(a.map(o => o.key + ':' + o.idx).join(), b.map(o => o.key + ':' + o.idx).join())
  const d = c.toSorted((x, y) => x.key - y.key)
  out.push(d.map(o => o.idx).join())
}
// fallbacks: getter, proto key, NaN, string key, mixed
const g = [{get key() { out.push('g'); return 1 }}, {key: 0}]
g.sort((x, y) => x.key - y.key)
const P = {key: 5}, h = [Object.create(P), {key: 1}, {key: NaN}, {key: '3'}, {key: Infinity}, {key: -Infinity}]
h.sort((x, y) => x.key - y.key)
out.push(h.map(o => String(o.key)).join())
const e = [{key: -0}, {key: 0}, {key: 1e308}, {key: -1e308}]
e.sort((x, y) => x.key - y.key)
out.push(e.map(o => Object.is(o.key, -0) ? '-0' : o.key).join())
console.log(out.join('\n'))
// numbers by a - b and b - a: -0 and 0 kept in order, NaN the comparator's
const ns = [3, -0, 0, 1.5, -2, 0, -0, 7, 3]
for (let i = 0; i < 40; i++) ns.push((i * 7919) % 31 - 15)
const up = ns.slice().sort((x, y) => x - y), down = ns.slice().sort((x, y) => y - x)
const show = xs => xs.map(x => Object.is(x, -0) ? '-0' : x).join()
console.log(show(up))
console.log(show(down))
console.log(show([2, NaN, 1, 0].sort((x, y) => x - y)))
