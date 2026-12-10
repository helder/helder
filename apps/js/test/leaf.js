function bench() {
  const HELD = 4, SUSP = 2
  class T {
    constructor(s) { this.state = s; this.link = null }
    isHeld() { return (this.state & HELD) !== 0 || this.state === SUSP }
  }
  class U extends T { constructor(s) { super(s); this.extra = 1 } }
  const ts = [new T(0), new T(4), new T(2), new T(1)]
  let n = 0
  for (let i = 0; i < 20000; i++) {
    if (i == 10000) ts.push(new U(2), new U(5))
    if (ts[i % ts.length].isHeld()) n++
  }
  return n
}
console.log(bench(), bench())
