// a sort's comparator a MirJit leaf: entered without a frame, a bail on a pair that comparison's slots call
const out = []
for (let r = 0; r < 60; r++) {
  const xs = []
  for (let i = 0; i < 40; i++) xs.push({key: (i * 7919 + r) % 23, i})
  if (r == 40) xs[5].key = 'z'
  if (r == 50) xs[6].key = {valueOf: () => 3}
  xs.sort((a, b) => a.key - b.key)
  out.push(xs.map(x => x.i).join('.'))
  const ns = [5, 3, 9, 1, 7, 3, 2]
  ns.sort((a, b) => b - a)
  ns.sort((a, b) => { if (r == 30) [3, 1, 2].sort((p, q) => p - q); return a - b })
  out.push(ns.join(), [3, 1, 2].sort(() => undefined).join())
}
console.log(out.join(' '))
