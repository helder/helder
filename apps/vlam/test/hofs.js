// the array built-ins' callbacks, compiled, run in one loop: a throw out of
// one resumes where it is caught (in it, in what it calls) or leaves
const xs = []
for (let i = 0; i < 40; i++) xs.push({id: i, odd: i & 1})
function inner(x) {
  if (x.id % 7 == 3) throw new Error('inner ' + x.id)
  return x.id
}
function guarded(x) {
  try { return inner(x) } catch (e) { return -1 }
}
const out = []
for (let r = 0; r < 30; r++) {
  out.length = 0
  out.push(xs.map(guarded).join())
  out.push(xs.filter(x => { try { return inner(x) > 10 } catch (e) { return true } }).length)
  out.push(xs.reduce((a, x) => { try { return a + inner(x) } catch (e) { return a - 1 } }, 0))
  let seen = 0
  try { xs.forEach(x => { seen++; inner(x) }) } catch (e) { out.push(e.message, seen) }
  try { xs.map(x => x.missing.deep) } catch (e) { out.push(e.constructor.name) }
  out.push(xs.some(x => { try { return inner(x) == 30 } catch (e) { return false } }))
  out.push(xs.every(x => guarded(x) != 50), xs.find(x => guarded(x) == -1)?.id, xs.findIndex(x => guarded(x) == 12))
}
console.log(out.join(' | '))
const holes = [1, , 3, , 5]
Object.defineProperty(Array.prototype, 3, {get() { throw new Error('getter') }, configurable: true})
for (let r = 0; r < 5; r++) {
  try { holes.forEach(x => {}) } catch (e) { console.log(e.message) }
}
delete Array.prototype[3]
console.log(holes.map(x => x * 2).length, [1, 2, 3].map(x => { if (x == 2) throw 7; return x }).length)
// map's results as numbers whatever its array holds, and back to references
const objs = [{v: 1}, {v: 2.5}, {v: 3}]
function sumOf(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i]; return s }
let mapped = 0
for (let i = 0; i < 300; i++) mapped += sumOf(objs.map(x => x.v)) + objs.map((x, k) => k == 1 ? 'k' : x.v).length
console.log(mapped, objs.map(x => x.v), objs.map((x, k) => k == 2 ? {} : x.v), [1, , 3].map(x => x * 2))
// leaf callbacks (MirJit's, entered without a frame): a bail on an element runs that element's call in the slots loop
const leafy = []
for (let r = 0; r < 400; r++) {
  const n = r & 31, mixed = r % 97 == 0 ? [1, 'x', 3, , 5] : [1, 2, 3, 4, 5]
  leafy.push(mixed.some(x => x > n), mixed.every(x => x < n + 4), mixed.find(x => x == (n & 7)), mixed.findIndex(x => x == (n & 3)))
  let count = 0
  mixed.forEach(x => { count += x > 2 ? 1 : 0 })
  leafy.push(count)
}
console.log(leafy.join())
const folded = []
for (let r = 0; r < 400; r++) {
  const n = r & 15, xs = r % 89 == 0 ? [1, 'y', 3, , 5, {v: 1}] : r % 53 == 0 ? [{v: 2}, {v: 3}] : [1, 2, 3, 4, 5, 6]
  folded.push(xs.map(x => x > n ? 'big' : x * 2).join(), xs.filter(x => x > 2).length, xs.reduce((a, x) => a + x, 0), xs.reduce((a, x) => a + x))
  folded.push(xs.map((x, i) => i * n).join(), xs.filter((x, i) => i & 1).join(), xs.reduce((a, x, i) => a * 2 + i, n))
}
console.log(folded.join(' '))
