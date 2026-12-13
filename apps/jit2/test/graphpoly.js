// Reads of an own property from objects of two or more layouts (--graph):
// each layout tested, read at its offset; fields of different
// representations; a third layout arriving later; a property turned into a
// prototype's for one of them.
class A { constructor(v) { this.v = v; this.a = 1 } }
class B { constructor(v) { this.b = 2; this.c = 3; this.v = v } }
class D { constructor(v) { this.d = 0; this.v = v } }
function total(xs, m) {
  let s = 0
  for (let r = 0; r < m; r++) for (let i = 0; i < xs.length; i++) s += xs[i].v
  return s
}
const ints = [new A(1), new B(2), new A(3), new B(4)]
console.log(total(ints, 300))
const mixed = [new A(1.5), new B(2), new A(3), new B(4.25)]
console.log(total(mixed, 300))
console.log(total([new A(1), new B(2), new D(5)], 300))
console.log(total([new A('x'), new B(2)], 3), total([new A(1), {v: 7}, new B(1)], 50))
function P() {}
P.prototype.v = 100
console.log(total([new A(1), new B(2), new P()], 40), total([new A(1), new B(2), null].slice(0, 2), 40))
let caught = false
try { total([new A(1), new B(2), undefined], 1) } catch (e) { caught = true }
console.log(caught)
