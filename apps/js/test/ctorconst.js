// new C(...) in optimized code, with the prototype and its root shape checked at run time: prototype replaced,
// prototype gaining data properties (a new root shape), closures sharing code but not prototypes, many objects
function V(x, y, z) { this.x = x; this.y = y; this.z = z; }
V.prototype.sum = function () { return this.x + this.y + this.z; };
function run(n, k) { var s = 0, last = null; for (var i = 0; i < n; i++) { last = new V(i, k, 1); s += last.sum(); } return [s, last]; }
var r = run(20000, 1);
console.log(r[0], r[1] instanceof V, Object.getPrototypeOf(r[1]) === V.prototype);
// prototype replaced after warm-up
var oldProto = V.prototype;
V.prototype = { sum: function () { return -1; } };
r = run(1000, 2);
console.log(r[0], r[1] instanceof V, Object.getPrototypeOf(r[1]) === oldProto, Object.keys(r[1]).join());
// the new prototype gains a data property (its objects may get another root shape), then back to an old one
V.prototype.tag = "t";
r = run(1000, 3);
console.log(r[0], r[1].tag, r[1].hasOwnProperty("tag"), Object.keys(r[1]).join());
V.prototype = oldProto;
r = run(1000, 4);
console.log(r[0], r[1].tag, r[1].sum());
// one function's code, many functions: each closure has its own prototype
function mk(m) { function P(a) { this.a = a * m; } P.prototype.get = function () { return this.a; }; return P; }
var ctors = [];
for (var i = 0; i < 4; i++) ctors.push(mk(i + 1));
function build(C, n) { var t = 0, o = null; for (var i = 0; i < n; i++) { o = new C(i); t += o.get(); } return [t, o]; }
var tot = 0;
for (var rep = 0; rep < 3; rep++) for (var j = 0; j < ctors.length; j++) { var b = build(ctors[j], 3000); tot += b[0]; if (!(b[1] instanceof ctors[j]) || b[1] instanceof ctors[(j + 1) % 4]) tot = -1; }
console.log(tot);
// a prototype replaced by one made with Object.create (another root shape) after warm-up
function W(v) { this.v = v; }
function mkW(n) { var o; for (var i = 0; i < n; i++) o = new W(i); return o; }
mkW(5000);
var wp = Object.create({ inherited: 1 });
W.prototype = wp;
var w = mkW(10);
console.log(w.v, Object.getPrototypeOf(w) === wp, w.inherited, w instanceof W);
// many live objects across collections: their headers, shapes and prototypes must hold
function Node(v, next) { this.v = v; this.next = next; }
function chain(n) { var l = null; for (var i = 0; i < n; i++) l = new Node(i, l); return l; }
var keep = [];
for (var k = 0; k < 30; k++) keep.push(chain(20000));
var cs = 0;
for (var k = 0; k < keep.length; k += 7) { var c = 0; for (var p = keep[k]; p !== null; p = p.next) c += p.v; cs += c; }
console.log(cs, keep[29] instanceof Node, keep[29].next.next.v);
// subclass: new.target differs from the constructor run
class A { constructor(x) { this.x = x; } }
class B extends A { constructor(x) { super(x); this.y = x + 1; } }
function mkB(n) { var o, s = 0; for (var i = 0; i < n; i++) { o = new B(i); s += o.y - o.x; } return [s, o]; }
var bb = mkB(10000);
console.log(bb[0], bb[1] instanceof B, bb[1] instanceof A, Object.getPrototypeOf(bb[1]) === B.prototype);
// the first field store follows other work (a call that may throw); the root shape changes after warm-up
var throwAt = -1;
function side(i) { if (i === throwAt) throw new Error("at " + i); return i & 3; }
function T(i) { var k = side(i); this.k = k; this.i = i; }
function mkT(n) { var s = 0; for (var i = 0; i < n; i++) s += new T(i).k; return s; }
console.log(mkT(20000));
throwAt = 7;
try { mkT(100); } catch (e) { console.log(e.message); }
throwAt = -1;
T.prototype = { extra: 5 };
var t1 = new T(3);
console.log(mkT(20000), t1.extra, t1.k, Object.keys(t1).join());
T.prototype.more = 1;
console.log(mkT(20000), new T(9).more);
