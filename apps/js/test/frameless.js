// built-ins compiled code calls without a Frame, and where they would run code or throw, with one
function maps(n) {
  const m = new Map(), s = new Set(), keys = []
  for (let i = 0; i < n; i++) keys.push({i})
  let t = 0
  for (const k of keys) { m.set(k, k.i); s.add(k) }
  for (const k of keys) t += m.get(k) + (m.has(k) ? 1 : 0) + (s.has(k) ? 1 : 0)
  for (let i = 0; i < n; i += 2) { m.delete(keys[i]); s.delete(keys[i]) }
  for (const k of keys) t += (m.has(k) ? 1 : 0) + (s.has(k) ? 10 : 0) + (m.get(k) ?? -1)
  return t + m.size + s.size
}
function search(a, x) { return a.indexOf(x) + a.lastIndexOf(x) * 3 + (a.includes(x) ? 7 : 0) + a.lastIndexOf(x, 2) }
function codes(n) {
  let s = ''
  for (let i = 0; i < n; i++) s += String.fromCodePoint(65 + i % 26, 0x1f600 + i % 3) + String.fromCharCode(97 + i % 26)
  return s.length
}
function each(a) { let t = 0; for (const x of a) t += x; return t }
let t = 0
for (let r = 0; r < 300; r++) t += maps(20)
console.log(t)
const o = {}, arr = [1, o, 'a', NaN, , 1]
t = 0
for (let r = 0; r < 3000; r++) t += search(arr, o) + search(arr, NaN) + search(arr, 1) + search(arr, undefined)
console.log(t, codes(3000))
for (let r = 0; r < 3000; r++) t += each([1, 2, 3])
console.log(t)
Object.defineProperty(Array.prototype, 4, {get() { t++; return 'hole' }, configurable: true})
console.log(search(arr, 'hole'), search(arr, undefined), t)
delete Array.prototype[4]
console.log(search(arr, o), [1, 2, 1].lastIndexOf(1, {valueOf() { t += 100; return 1 }}), t)
try { codes(1); String.fromCodePoint(-1) } catch (e) { console.log(e.name) }
try { String.fromCodePoint(1.5) } catch (e) { console.log(e.name) }
try { String.fromCodePoint(0x110000) } catch (e) { console.log(e.name) }
const it = Array.prototype[Symbol.iterator]
Array.prototype[Symbol.iterator] = function* () { yield 40; yield 2 }
console.log(each([1, 2, 3]))
Array.prototype[Symbol.iterator] = it
console.log(each([1, 2, 3]))
