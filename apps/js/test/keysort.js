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
