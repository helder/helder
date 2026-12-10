// add of a number and a cell's value without a loop: as numbers, a bail where the cell holds a string or an object
let total = 0
const bump = v => { total += v & 7 }
const tag = n => { label = label + n }
let label = 'x'
const out = []
for (let r = 0; r < 300; r++) {
  bump(r)
  if (r == 150) total = 'str'
  if (r == 220) total = {valueOf: () => 5}
  tag(r & 3)
  if (r % 50 == 0) out.push(String(total), label.length)
}
let acc = 0
const add = x => acc + x
for (let i = 0; i < 300; i++) acc = i == 200 ? '' + add(i) : add(i)
console.log(out.join(), total, acc)
