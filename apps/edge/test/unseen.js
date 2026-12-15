// a field read or write that never ran when MirJit compiled its function: a bail where it runs at last
class Pair {
  constructor(a, b) { this.a = a; this.b = b; this.fwd = true }
  out() { return this.fwd ? this.b : this.a }
  deep() { return this.fwd ? this.b.v : this.a.v }
  set(x) { if (!this.fwd) this.a.v = x; return x }
}
const p = new Pair({v: 1}, {v: 2}), log = []
let sum = 0
for (let i = 0; i < 3000; i++) {
  if (i == 2000) p.fwd = false
  sum += p.out().v + p.deep() + p.set(i)
  if (i % 500 == 0 || i == 2001) log.push(sum, p.a.v)
}
console.log(log.join(), sum)
