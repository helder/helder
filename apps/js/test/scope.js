// a script's top-level names read and written in hot loops: let, const, var,
// a value of another kind, a name made later
let s = 0
const items = []
for (let i = 0; i < 300; i++) items.push({id: i})
var k = 2
var label = 'a'
function sum() {
  for (let i = 0; i < items.length; i++) s += items[i].id * k
  return s
}
function count() {
  let n = 0
  for (let i = 0; i < 300; i++) n += label.length
  return n
}
for (let r = 0; r < 60; r++) sum()
console.log(s, count())
k = 0.5
console.log(sum())
k = 'x'
console.log(sum())
s = 'str'
console.log(String(sum()).slice(0, 12))
s = 0
k = 1
label = 'abc'
console.log(sum(), count())
;(0, eval)('let later = 3')
console.log(sum(), count())
label = 7
console.log(count())
function bump() {
  let t = 0
  for (let i = 0; i < 400; i++) { s = i; t += s }
  return t
}
for (let r = 0; r < 50; r++) bump()
console.log(bump(), s)
