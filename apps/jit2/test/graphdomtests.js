// A value's tests repeated after a branch (is it an object, of which type):
// the later ones decided by the first, on each way; values that fail them
// after the code was compiled (a number, a string, null, an array) still exit.
class L { constructor(v, next) { this.v = v; this.next = next; this.k = v & 1 } }
function walk(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) {
    const a = o.next
    if (o.k === 1) s += a.v
    else s -= a.v
    if (a.next !== null && a.k === 0) s += a.next.v
    s += a.v & 3
  }
  return s
}
let list = null
for (let i = 0; i < 8; i++) list = new L(i, list)
console.log(walk(list, 3000), walk(list.next, 3000))
const odd = new L(5, {v: 2.5, next: null, k: 0})
console.log(walk(odd, 500))
const odd2 = new L(4, {v: 'x', next: list, k: 1})
console.log(walk(odd2, 3))
const odd3 = new L(3, [1, 2])
console.log(walk(odd3, 3))
try { console.log(walk(new L(1, null), 2)) } catch (e) { console.log(e instanceof TypeError) }
console.log(walk(list, 3000))
