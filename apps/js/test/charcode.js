// s.charCodeAt(i) and a string's methods in a body: one-byte and two-byte strings, ropes, an index
// past the end or not whole, String.prototype changed under them
class R {
  constructor(s) { this.s = s; this.pos = -1; this.n = 0 }
  code() { this.pos++; return this.s.charCodeAt(this.pos) }
  at(i) { this.n++; return this.s.charCodeAt(i) + 1 }
  part(i) { this.n++; return this.s.slice(i, i + 2) }
}
function sum(r, k) {
  let t = 0
  for (let i = 0; i < k; i++) t += r.at(i % (r.s.length + 2))
  return t
}
const one = new R('hello, world'), two = new R('héllo ✓ wörld'), rope = new R('ab'.repeat(3) + 'cd'.repeat(5))
console.log(sum(one, 3000), sum(two, 3000), sum(rope, 3000))
let c = 0
for (let i = 0; i < 2000; i++) c += new R('xyz').code()
console.log(c, one.at(1.5), one.at(-1), one.at(NaN))
let parts = ''
for (let i = 0; i < 500; i++) parts = one.part(i % 12)
console.log(parts, two.part(5))
String.prototype.charCodeAt = function (i) { return 7 }
console.log(sum(one, 100), one.at(0))
String.prototype.slice = function () { return 'sl' }
console.log(one.part(0))
