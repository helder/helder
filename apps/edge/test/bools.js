// booleans in bitwise operators and arithmetic, from compiled code
function f(a, b) { return [a | 0, a & b, a ^ 1, b << 2, a >> b, a >>> 0, a - b, a * 2, (a == b) | 0, ~~a] }
const out = []
for (let i = 0; i < 400; i++) out.push(f(i & 1 ? true : false, i & 2 ? true : 3), f(true, false), f(null, undefined), f('2', true))
console.log(JSON.stringify(out.slice(0, 8)), out.length)
