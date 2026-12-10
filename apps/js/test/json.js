// JSON.stringify's numbers written as digits (integers, a few decimals) and
// its keys quoted once per shape
const xs = [0, -0, 9, 10, -2147483648, 2147483647, 2147483648, 0.1, 0.1 + 0.2, -0.5, 0.001, 1.005, 4.35,
  0.07, 1999999.999, 2000000.5, 1 / 3, 1e-7, 1e21, NaN, -Infinity]
console.log(JSON.stringify(xs))
let differ = 0
for (let i = 0; i < 20000; i++) {
  const v = (i * 7919 % 100003) / [10, 100, 1000, 7, 3, 1024][i % 6] - 50
  if (JSON.stringify(v) !== String(v)) differ++
}
console.log(differ)
const rows = []
for (let i = 0; i < 50; i++) rows.push({id: i, 'q"k': i / 4, '\ud800': -i, é: [i, {x: i * 1.5}]})
const text = JSON.stringify(rows)
console.log(text.length, text.slice(0, 120))
console.log(JSON.stringify(rows[3], null, 1))
