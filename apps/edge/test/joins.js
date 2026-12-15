// a number where a join or a local takes a reference: an enum's member read as a number on one side of
// `?:` and an object's or a string on the other, a local given both, in bodies with calls and writes
var T
;(function (T) {
  for (let i = 0; i < 40; i++) T[T['K' + i] = i] = 'K' + i
})(T || (T = {}))
class Tok {
  constructor() { this.cur = null; this.n = 0; this.log = [] }
  note(x) { this.log.push(x); if (this.log.length > 8) this.log.shift() }
  emit(cp) {
    const type = cp === 32 ? T.K3 : cp === 0 ? T.K7 : T.K1
    const token = this.cur
    if (token === null || token.type !== type) this.cur = {type, n: 0}
    this.cur.n++
    let v = cp > 100 ? 'big' : null
    if (cp & 1) v = cp * 0.5
    this.note(v)
    this.n += cp & 1 ? v : 1
    return this.n
  }
}
const t = new Tok()
let s = 0
for (let i = 0; i < 30000; i++) s += t.emit(i % 7 == 0 ? 32 : i % 11 == 0 ? 0 : 97 + (i % 40))
console.log(s, t.n, t.cur.type, t.cur.n, t.log.join())
for (let i = 0; i < 20000; i++) s += t.emit(1e6 + i)
console.log(s, t.n, t.cur.type, t.log.join())
