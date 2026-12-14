// --graph2 --graph2-inline (E38): a call site that saw one callee, inlined,
// then sees others (methods of different classes, a function replaced on
// the object), and a site that was polymorphic from the start.
class A { f(x) { return x + 1 } }
class B { f(x) { return x * 2 } }
class C { f(x) { return 'c' + x } }
function callF(o, n) {
  let s = 0
  for (let i = 0; i < n; i++) s += o.f(i)
  return s
}
let r = 0
const a = new A()
for (let k = 0; k < 300; k++) r += callF(a, 20)
console.log(r, callF(new B(), 20), callF(new C(), 3))
a.f = function (x) { return x - 1 }
console.log(callF(a, 20), callF(new A(), 20))
const mix = [new A(), new B(), new A(), new B()]
function poly(n) {
  let s = 0
  for (let i = 0; i < n; i++) s += mix[i & 3].f(i)
  return s
}
for (let k = 0; k < 300; k++) r += poly(16)
console.log(r, poly(16))
A.prototype.f = function (x) { return x * 10 }
console.log(poly(16), callF(new A(), 5))
