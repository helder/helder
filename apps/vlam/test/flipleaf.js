// leaves whose first op reads a closure's number (a reference guessed): the bail's pc flips the guess, the leaf stays
function run() {
  const items = []
  for (let i = 0; i < 300; i++) items.push({id: i * 7 % 13, v: i})
  let b = 0, s = '', o = 0
  const m = new Map(items.map(x => ['k' + x.v, x.v]))
  const out = []
  for (let k = 0; k < 200; k++) {
    b = 0
    items.forEach((x, idx) => { b += (x.id ^ idx) & 15 })
    m.forEach(v => { o += v & 3 })
    if (k == 120) s = 'x'
    items.forEach(x => { s += x.id > 11 ? '' : '' })
    const sorted = items.slice(0, 20).sort((x, y) => (b & 1) + x.id - y.id)
    out.push(b, o & 1023, s.length, sorted[0].id)
  }
  return out.join()
}
console.log(run())
