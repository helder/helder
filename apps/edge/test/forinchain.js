// for-in over objects whose prototypes give nothing (a constructor's instances, a class's, arrays): their
// own keys, until a prototype gains an enumerable key, an element, another prototype or an attribute
function Node(a) { this.type = 'n'; this.start = a }
class K { constructor(i) { this.i = i } m() {} }
function keys(o) { const out = []; for (const k in o) out.push(k); return out.join(',') }
function round(tag) {
  const out = []
  for (let i = 0; i < 200; i++) {
    const r = keys(new Node(i)) + '|' + keys(new K(i)) + '|' + keys([i, i + 1]) + '|' + keys({x: 1})
    if (i % 100 == 0) out.push(r)
  }
  return tag + ': ' + out.join(' ; ')
}
console.log(round('plain'))
Node.prototype.extra = 1
console.log(round('proto key'))
delete Node.prototype.extra
console.log(round('deleted'))
Array.prototype[3] = 'x'
console.log(round('array element'))
Array.prototype.length = 0
delete Array.prototype[3]
console.log(round('element gone'))
Object.setPrototypeOf(K.prototype, {inherited: 1})
console.log(round('new proto'))
Object.setPrototypeOf(K.prototype, Object.prototype)
Object.defineProperty(K.prototype, 'm', {enumerable: true})
console.log(round('enumerable'))
Object.prototype.everywhere = 2
console.log(round('object proto'))
delete Object.prototype.everywhere
console.log(round('done'))
