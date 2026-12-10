// Number(x) in a body: inline for a number or a boolean, the call otherwise; a call's result of
// the other kind than the compile took it for; a destructuring that is no loop
var CP = {LF: 10}
class P { constructor(h) { this.html = h; this.pos = 0 } }
class T {
  constructor(h) { this.preprocessor = new P(h); this.runEnd = 0; this.runStart = 0; this.n = 0 }
  flush(t) { this.n += t.length + 1 }
  extend(cp) {
    const { preprocessor } = this
    if (cp === CP.LF && preprocessor.html.charCodeAt(preprocessor.pos) !== CP.LF) {
      this.flush('\n')
      this.runStart = preprocessor.pos + 1
    } else {
      const start = preprocessor.pos - Number(cp > 65535)
      if (start !== this.runEnd) { this.flush(''); this.runStart = start }
    }
    this.runEnd = preprocessor.pos + 1
  }
}
function conv(x) { const {v} = {v: x}; return Number(v) + 1 }
let s = ''
for (let i = 0; i < 300; i++) s += i % 7 == 0 ? '\n' : 'abc'
const t = new T(s)
for (let k = 0; k < 30; k++) for (let i = 0; i < s.length; i++) { t.preprocessor.pos = i; t.extend(i % 50 == 0 ? 70000 : s.charCodeAt(i)) }
console.log(t.n, t.runEnd, t.runStart)
let sum = 0
for (let i = 0; i < 5000; i++) sum += conv(i & 1 ? true : i)
console.log(sum)
const odd = ['12', '', ' 7 ', null, undefined, false, 'x', 'ab'.repeat(3), 1e21]
console.log(odd.map(conv).join(' '))
console.log(conv({valueOf() { return 41 }}), conv([5]), Number(), Number(1, 2), typeof new Number(3))
globalThis.Number = x => 100
console.log(conv(1), conv(true))
