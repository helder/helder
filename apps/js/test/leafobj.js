// leaves that make object literals: numbers small and not, -0, strings and ropes, nested, enough of them to fill
// the young space many times over (its bails not counted against the leaf)
function run() {
  const items = []
  for (let i = 0; i < 2000; i++) items.push({id: i, v: i * 0.75, s: 'k' + (i % 13)})
  const out = []
  let sum = 0
  for (let round = 0; round < 300; round++) {
    const made = items.map(x => ({id: x.id, half: x.v / 2, big: x.id * 1000, z: x.id == 0 ? -0 : 0}))
    const wide = items.map(x => ({id: x.id, neg: -x.id, s: x.s, a: 1, b: 2.5, c: x.s}))
    const inner = items.map(x => ({a: {b: x.id}, t: x.s + x.s + x.s + x.s + x.s + x.s + x.s}))
    for (let i = 0; i < made.length; i += 97) {
      const m = made[i], w = wide[i], n = inner[i]
      sum += m.id + m.half + m.big + (Object.is(m.z, -0) ? 1 : 0) + w.neg + w.s.length + w.b + n.a.b + n.t.length
    }
    if (round % 50 == 0) out.push(JSON.stringify(made[7]), JSON.stringify(wide[5]), JSON.stringify(inner[1999]), Object.keys(made[3]).join())
  }
  const pt = (x, y) => ({x, y})
  let px = 0
  for (let i = 0; i < 100000; i++) px += pt(i, i * 0.5).y
  out.push(sum, px, JSON.stringify(made0()))
  return out.join('\n')
}
function made0() {
  return [0, -0, 1].map(v => ({v}))
}
console.log(run())
