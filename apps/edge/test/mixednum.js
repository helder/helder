// a read whose site found the field holding a number in some shapes and not in others, terser's
// node._annotations & annotation where a node's field starts undefined and is set by |= later: a
// bitwise, a unary or a modulo op unboxes what it reads, or bails
function has(node, a) { return node._annotations & a }
function set(node, a) { node._annotations |= a }
function neg(node) { return -node._annotations }
function rem(node) { return node._annotations % 5 }
class A { constructor(i) { this._annotations = i & 7 } }
class B { constructor(p) { this.k = 1; this._annotations = p._annotations } }
class C { constructor(p) { this.a = 1; this.b = 2; this._annotations = p._annotations } }
class D { constructor() { this.e = 1 } }
const kinds = [i => new A(i), i => new B({}), i => new C({}), i => new D(), i => new B({_annotations: i})]
const ns = []
for (let i = 0; i < 100; i++) ns.push(kinds[i % kinds.length](i))
function run() {
const out = []
for (let r = 0; r < 300; r++) {
  let s = 0
  for (const n of ns) {
    s = (s * 31 + has(n, 6) * 7 + (neg(n) | 0) * 5 + (rem(n) | 0)) | 0
    if ((r + s) % 13 == 0 && !(n instanceof D)) set(n, 1 << (r % 5))
  }
  if (r % 50 == 0 || r == 299) out.push(s)
}
return out.join(' ')
}
console.log(run())
