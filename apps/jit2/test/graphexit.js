// Exits that must learn (E32-A0): a strict compare of a field with a number,
// the field first never a number; a value whose kind changes after many
// compiles; a push that starts missing late.
function mark(list, m) {
  let n = 0
  for (let i = 0; i < list.length; i++) {
    const o = list[i]
    if (o.mark !== m) { o.mark = m; n++ }
  }
  return n
}
const objs = []
for (let i = 0; i < 50; i++) objs.push({mark: undefined, v: i})
let total = 0
for (let r = 0; r < 300; r++) total += mark(objs, r % 3 === 0 ? 1 : r)
console.log(total)

function kinds(xs) {
  let s = 0
  for (let i = 0; i < xs.length; i++) s = s + xs[i]
  return s
}
const ints = [], mixed = []
for (let i = 0; i < 100; i++) { ints.push(i); mixed.push(i % 7 === 0 ? i + 0.5 : i) }
let acc = 0
for (let r = 0; r < 400; r++) acc += kinds(r < 200 ? ints : r < 300 ? mixed : ints)
console.log(acc)
// strings late: the same op sees another kind after the budget is spent
const strs = ['a', 'b', 'c']
console.log(kinds(strs), kinds(ints))

function grow(n) {
  const a = []
  for (let i = 0; i < n; i++) a.push(i * 2)
  let s = 0
  for (let i = 0; i < a.length; i++) s += a[i]
  return s
}
let g = 0
for (let r = 0; r < 300; r++) g += grow(r < 150 ? 3 : 40 + (r % 5))
console.log(g)

// -0, NaN and doubles meeting a strict compare against an int
function eq(xs, k) {
  let c = 0
  for (let i = 0; i < xs.length; i++) if (xs[i] === k) c++
  return c
}
const vals = [0, -0, 1, 1.0, NaN, '1', null, undefined, 2 ** 31, -(2 ** 31), 0.5]
let e = 0
for (let r = 0; r < 300; r++) e += eq(r < 100 ? [1, 2, 3] : vals, r % 2 ? 1 : 0)
console.log(e, eq(vals, 0), eq(vals, 1), eq(vals, NaN), eq(vals, 2 ** 31))
