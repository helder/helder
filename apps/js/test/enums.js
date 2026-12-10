// reads off one object in a body where only some have run: a TypeScript enum (a dictionary) and a
// small object, their values numbers and strings, changed, added and deleted after they compile
var E
;(function (E) {
  for (let i = 0; i < 60; i++) E[E['K' + i] = i] = 'K' + i
})(E || (E = {}))
const NS = {HTML: 'html', SVG: 'svg', MATH: 'math'}
class M {
  constructor() { this.state = 0; this.n = 0; this.s = '' }
  step() {
    switch (this.state) {
      case E.K0: this.n += 1; this.state = E.K1; break
      case E.K1: this.n += 2; this.state = E.K2; break
      case E.K2: this.n += 3; this.state = E.K40; break
      case E.K40: this.n += 4; this.state = E.K59; break
      case E.K59: this.n += 5; this.state = E.K0; break
      default: this.n += 100
    }
    this.s = this.state === E.K0 ? NS.HTML : this.state === E.K40 ? NS.SVG : NS.MATH
    return this.n
  }
}
const m = new M()
let t = 0
for (let i = 0; i < 4000; i++) t += m.step()
console.log(t, m.n, m.s)
E.K40 = 41
for (let i = 0; i < 50; i++) t += m.step()
console.log(t, m.n, m.state)
E.extra = 7
delete E.K59
for (let i = 0; i < 50; i++) t += m.step()
console.log(t, m.n, m.state, m.s)
NS.SVG = 2
Object.defineProperty(E, 'K1', {get() { return 1 }})
for (let i = 0; i < 50; i++) t += m.step()
console.log(t, m.n, m.state, m.s)
