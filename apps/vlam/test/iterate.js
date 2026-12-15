const a = [1, 2, 3, , 5]
let out = []
for (const x of a) out.push(x)
const [p, q, ...r] = a
console.log(out.join(), p, q, r.join())
const it = [][Symbol.iterator]()
const proto = Object.getPrototypeOf(it), next = proto.next
proto.next = function () { const r = next.call(this); if (!r.done) r.value = r.value * 10; return r }
out = []
for (const x of [1, 2]) out.push(x)
const [s] = [7]
console.log(out.join(), s)
proto.next = next
Array.prototype[Symbol.iterator] = function* () { yield 'own' }
out = []
for (const x of [1, 2]) out.push(x)
const [t] = [9]
console.log(out.join(), t)
