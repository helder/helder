const m = new Map(), s = new Set()
for (let i = -50; i < 3000; i++) { m.set(i, i * 2); m.set('k' + i, i); s.add(i % 97); s.add('s' + (i % 13)) }
m.set(-0, 'zero'); m.set(0.5, 'half'); m.set(NaN, 'nan'); m.set(null, 'null'); m.set(undefined, 'u'); m.set(2 ** 40, 'big')
const o = {}; m.set(o, 'obj')
console.log(m.size, s.size, m.get(0), m.get(-0), m.get(0.5), m.get(NaN), m.get(null), m.get(undefined), m.get(2 ** 40), m.get(o), m.get('k5'), m.get(2999), m.get('k2999'), m.get(3000), m.get('nope'))
for (let i = 0; i < 3000; i += 2) { m.delete(i); m.delete('k' + i) }
console.log(m.size, m.has(2), m.has(3), m.has('k2'), m.has('k3'), m.get(3), m.get('k3'))
for (let i = 0; i < 3000; i += 4) m.set(i, 'again' + i)
console.log(m.size, m.get(4), m.get(6), [...m.keys()].slice(0, 8).join(), [...m.keys()].slice(-6).join())
let churn = new Map()
for (let i = 0; i < 20000; i++) { churn.set('q' + i, i); if (i > 10) churn.delete('q' + (i - 10)) }
console.log(churn.size, [...churn.values()].join())
const keyStr = 'dup', other = ['d', 'up'].join('')
const m2 = new Map([[keyStr, 1]])
console.log(m2.get(other), m2.has(other), new Set(['a', 'a', 1, 1.0, '1']).size)
m.clear(); console.log(m.size, m.get(1), m.has('k1'))
m.set('x', 1); console.log(m.get('x'), m.size)
const d = new Map(), ds = new Set(), got = []
for (let r = 0; r < 200; r++) {
  d.set(r, r); d.set('d' + r, r); ds.add(r & 15); ds.add('e' + (r & 7))
  got.push(d.delete(r - 3), d.delete('d' + (r - 5)), ds.delete(r & 31), ds.delete('e' + (r & 3)), d.delete(1.5))
}
console.log(got.filter(Boolean).length, d.size, ds.size, [...d.keys()].join(), [...ds].join())
try { Map.prototype.delete.call(ds, 1) } catch (e) { console.log(e.constructor.name) }
try { const del = ds.delete; for (let i = 0; i < 50; i++) del.call(i < 40 ? ds : d, i) } catch (e) { console.log(e.constructor.name) }
