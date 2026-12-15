// push and pop from compiled code: numbers then references, growth past the room made, lengths
function grow(n, ref) { const a = []; for (let i = 0; i < n; i++) a.push(ref && i == 5 ? {i} : i); return a }
function drain(a) { let s = 0; while (a.length) { const v = a.pop(); s += typeof v == 'number' ? v : v.i } return s }
let total = 0
for (let k = 0; k < 300; k++) for (const n of [0, 1, 2, 7, 8, 9, 16, 17, 40]) { const a = grow(n, k & 1); total += a.length + drain(a) + a.length }
const b = grow(9, true)
console.log(total, b.length, JSON.stringify(b), [].pop(), [1].concat(grow(3)).push('x'))
