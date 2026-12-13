// --graph2 (E35): operators on values that are not both numbers, by the
// runtime: string concatenation and comparison in loops, mixed numbers and
// strings, valueOf that runs code or throws, strict and loose equality with
// null, undefined, booleans, objects and strings.
function cat(xs) {
  let s = ''
  for (let i = 0; i < xs.length; i++) s = s + xs[i] + (i < xs.length - 1 ? ',' : '')
  return s
}
let c = 0
for (let r = 0; r < 200; r++) c += cat(['a', 1, 2.5, null, true]).length
console.log(c, cat([]), cat([undefined, {}, [1, 2]]))

function cmpS(xs, k) {
  let n = 0
  for (let i = 0; i < xs.length; i++) { if (xs[i] < k) n++; if (xs[i] >= k) n += 10 }
  return n
}
const words = ['pear', 'apple', 'fig', 'kiwi', 'banana']
let m = 0
for (let r = 0; r < 200; r++) m += cmpS(words, 'grape')
console.log(m, cmpS([1, '2', 3, 'x'], 2))

let calls = 0
const v = {valueOf() { calls++; return 3 }}
function mix(xs) {
  let s = 0
  for (let i = 0; i < xs.length; i++) s = s + xs[i] * 2 - (xs[i] | 0)
  return s
}
let t = 0
for (let r = 0; r < 200; r++) t += mix([1, 2.5, '3', v, true, null])
console.log(t, calls)
const bad = {valueOf() { throw new Error('no') }}
try { mix([1, bad]) } catch (e) { console.log('caught', e.message) }

function eqs(xs) {
  let a = 0, b = 0, c = 0, d = 0, e = 0
  const o = xs[0]
  for (let i = 0; i < xs.length; i++) {
    const x = xs[i]
    if (x === null) a++
    if (x == null) b++
    if (x === undefined) c++
    if (x === o) d++
    if (x !== 'k' && x != 1) e++
  }
  return [a, b, c, d, e].join()
}
const vals = [{}, null, undefined, 'k', 1, '1', true, 0, NaN, -0]
let q = ''
for (let r = 0; r < 200; r++) q = eqs(vals)
console.log(q, eqs(['k', 'k' + '', 1.0]))
