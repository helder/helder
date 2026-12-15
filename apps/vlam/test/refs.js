// === and !== with objects, null, undefined, strings and boxed numbers in
// compiled loops; fresh objects stored into an old one across collections
const old = {head: null, n: 0, f: 0.5}
const keep = []
for (let i = 0; i < 2000; i++) keep.push({i})
function link(list, k) {
  let p = list.head, count = 0
  while (p !== null) {
    if (p.v === k) count++
    if (p.s === 'x' + (k % 3)) count += 2
    if (p.d === 1.5) count += 4
    p = p.next
  }
  for (let i = 0; i < 50; i++) list.head = {next: list.head, v: i % 7, s: 'x' + (i % 3), d: i % 2 ? 1.5 : 2.5}
  list.f = list.f + 0.25
  return count
}
let total = 0
for (let k = 0; k < 300; k++) {
  if (k % 40 == 0) old.head = null
  total += link(old, k)
  for (let j = 0; j < 200; j++) keep[j & 1023] = {j, pad: [j, j]}
}
let same = 0
const a = {}, b = {}
for (let i = 0; i < 5000; i++) {
  const x = i % 3 ? a : b, y = i % 5 ? undefined : a
  if (x === a) same++
  if (y !== undefined) same += 10
  if (x !== y) same += 100
}
console.log(total, old.f, same)
