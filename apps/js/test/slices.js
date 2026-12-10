// slice and substring by numbers, hot so compiled code calls them
const s = 'hello, world'
const args = [[0], [3], [-3], [0, 5], [5, 0], [-5, -1], [2, -2], [NaN], [NaN, 4], [1.7, 4.9],
  [-1.5], [Infinity], [-Infinity], [0, Infinity], [-0, 3], [20], [3, 3], [1, undefined], [1, '4']]
function run(t) {
  const out = []
  for (const [a, b] of args) {
    out.push(t.slice(a, b), t.substring(a, b), t.slice(a), t.substring(a))
  }
  return out.join('|')
}
let last = ''
for (let k = 0; k < 400; k++) last = run(s) + run('a' + s.repeat(k % 3)) + run(s.split('').join(''))
console.log(last)
function loop(t) {
  let acc = ''
  for (let i = 0; i < t.length; i++) acc += t.slice(i, i + 2) + t.substring(t.length - i, i)
  return acc
}
for (let k = 0; k < 300; k++) last = loop(s + k)
console.log(last)
console.log(String.prototype.slice.call(12345, 1, 3), [1, 2, 3].slice(1).join())
