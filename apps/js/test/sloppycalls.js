// Classic-script calls and polymorphism (the V8 suite's style): sloppy methods
// that read this, called directly; one method site over objects of one shape
// made by different constructors; a superclass constructor adding to each; an
// element read over arrays of both storages; writes into new Array(n).

// sloppy functions: one that reads this (as a method, on objects and primitives),
// one that never does (as a plain call)
function Counter(n) { this.n = n; }
Counter.prototype.bump = function (k) { this.n += k; return this.n; };
function twice(x) { return x * 2; }
function who() { return typeof this; }
String.prototype.who = who;
Number.prototype.who = who;
var c = new Counter(0), t = 0;
for (var i = 0; i < 3000; i++) t += c.bump(i & 7) + twice(i);
console.log("sloppy", t, c.n, "x".who(), (5).who(), c.bump.call(c, 1));
// (a sloppy function that reads this, called plainly: the global object)
var g = (function () { return this; });
var seen = 0;
for (var i = 0; i < 2000; i++) if (g() === globalThis) seen++;
console.log("plain this", seen);

// one method site, objects of one shape made by four constructors
function A(s) { this.s = s; this.v = 1; }
function B(s) { this.s = s; this.v = 2; }
function C(s) { this.s = s; this.v = 3; }
function D(s) { this.s = s; this.v = 4; }
A.prototype.run = function (p) { return p + this.v; };
B.prototype.run = function (p) { return p * this.v; };
C.prototype.run = function (p) { return p - this.v; };
D.prototype.run = function (p) { return (p ^ this.v) | 0; };
var tasks = [new A(0), new B(0), new C(0), new D(0)];
function step(t, p) { return t.run(p); }
var acc = 0;
for (var r = 0; r < 4000; r++) acc = (acc + step(tasks[r & 3], r)) % 1000003;
console.log("poly proto", acc);
// (a prototype's method replaced while it runs)
B.prototype.run = function (p) { return p + 100; };
for (var r = 0; r < 400; r++) acc = (acc + step(tasks[r & 3], r)) % 1000003;
console.log("replaced", acc);

// a superclass constructor called on objects of its subclasses: its adds
function Base(x) { this.x = x; }
Base.prototype.sum = function () { return this.x + this.y; };
function Left(x) { Base.call(this, x); this.y = 1; }
Left.prototype = Object.create(Base.prototype);
function Right(x) { Base.call(this, x); this.y = 2; }
Right.prototype = Object.create(Base.prototype);
Right.prototype.sum = function () { return this.x * this.y; };
var s = 0;
for (var i = 0; i < 3000; i++) s += (i & 1 ? new Left(i) : new Right(i)).sum();
console.log("super adds", s);

// one element read over arrays of numbers only and arrays that hold a reference too
function total(a, n) { var t = 0; for (var i = 0; i < n; i++) t += a[i]; return t; }
var nums = [1, 2, 3, 4, 5, 6, 7, 8], mixed = [1, 2, 3, 4, 5, 6, 7, 8];
mixed.tag = "m";
mixed.push("x"); mixed.pop();
var objs = [1, 2, {}, 4];
var tt = 0;
for (var r = 0; r < 2000; r++) tt += total(r & 1 ? nums : mixed, 8);
console.log("both storages", tt, total(objs, 2), String(total(objs, 4)));

// writes into new Array(n): holes first
function Packet() { this.a2 = new Array(4); }
function fill(p, v) { for (var i = 0; i < 4; i++) p.a2[i] = v + i; return p.a2[3]; }
var ft = 0;
for (var r = 0; r < 3000; r++) ft += fill(new Packet(), r);
var holey = new Array(6);
holey[1] = 5;
console.log("new Array", ft, holey.length, holey[0], holey[1], 2 in holey);

// references and boxed numbers written into an array's elements: replaced, a hole filled, one past the end, a frozen
// array, a sealed one, an element setter on Array.prototype, a string built from pieces
function put(a, i, v) { a[i] = v; return a.length; }
function putAll(a, n, f) { for (var i = 0; i < n; i++) a[i] = f(i); return a; }
var o1 = {k: 1};
var w = [];
for (var r = 0; r < 3000; r++) put(w, r % 50, r & 1 ? o1 : r * 0.5);
console.log("refs", w.length, w[1] === o1, w[48]);
var big = putAll(new Array(40), 40, function (i) { return i & 1 ? "s" + i : i + 0.25; });
console.log("holes filled", big.length, big[3], big[38], 39 in big);
var grow = [];
for (var r = 0; r < 2000; r++) put(grow, grow.length, {r: r});
console.log("grown", grow.length, grow[1999].r);
var far = [1, 2];
put(far, 10, o1);
console.log("far", far.length, 5 in far, far[10] === o1);
var frozen = Object.freeze([o1, 2, 3]);
for (var r = 0; r < 200; r++) put(frozen, 0, {});
console.log("frozen", frozen[0] === o1, frozen.length);
var sealed = Object.seal([1, 2, 3]);
for (var r = 0; r < 200; r++) { put(sealed, 1, o1); put(sealed, 3, o1); }
console.log("sealed", sealed[1] === o1, sealed.length);
var rope = ["a"];
for (var r = 0; r < 200; r++) put(rope, 0, "ab".repeat(r % 5) + "c" + r);
console.log("rope", rope[0], rope[0].length);
var seen = 0;
Object.defineProperty(Array.prototype, 7, {set: function (v) { seen++; }, get: function () { return "proto"; }, configurable: true});
var sp = new Array(10);
for (var r = 0; r < 300; r++) put(sp, 7, o1);
console.log("proto setter", seen, sp[7], 7 in sp);
delete Array.prototype[7];

// an element read first of numbers then of objects, its local taken for a number before: settles on references
function OC() { this.elms = new Array(); }
OC.prototype.remove = function (elm) {
  var index = 0, skipped = 0;
  for (var i = 0; i < this.elms.length; i++) {
    var value = this.elms[i];
    if (value != elm) { this.elms[index] = value; index++; } else { skipped++; }
  }
  for (var i = 0; i < skipped; i++) this.elms.pop();
};
var oct = 0;
for (var r = 0; r < 3000; r++) {
  var c = new OC(), objs = [];
  for (var k = 0; k < 6; k++) { var o = r < 50 ? k * 1.5 : {k: k}; objs.push(o); c.elms.push(o); }
  c.remove(objs[r % 6]);
  oct += c.elms.length + (r < 50 ? c.elms[0] : c.elms[0].k);
}
console.log("settled", oct);

// reads of holes and past the end (undefined), an array filled from its last element down, ToInt32 of NaN, the
// infinities and numbers past 2^62
function digits(n) { var a = new Array(); for (var i = n - 1; i >= 0; --i) a[i] = (i * 7919) & 0x3ff; return a; }
function sumTo(a, n) { var s = 0; for (var i = 0; i < n; i++) { var v = a[i]; s = (s + (v | 0) + (v === undefined ? 1000 : 0)) | 0; } return s; }
var dd = 0;
for (var r = 0; r < 400; r++) { var da = digits(80 + (r & 7)); if (r & 1) da[5] = undefined; dd = (dd + sumTo(da, 90)) | 0; }
var hole3 = [1, , 3];
console.log("holes", dd, sumTo(hole3, 5), Object.keys(digits(100)).length);
var wide = [0, 2.7, -2.7, 2147483648, 4294967301, 1e10, 2 ** 53 + 2, 2 ** 62 + 2 ** 40, -(2 ** 62) - 4096, 2 ** 63, 2 ** 80 + 2 ** 30, 2 ** 84, 1e300, Infinity, -Infinity, NaN];
function ints(a) { var s = 0; for (var i = 0; i < a.length; i++) { var x = a[i]; s = (s + (x | 0) + (x >> 3) + (x >>> 1) + (x << 2) + (~x)) | 0; } return s; }
var it = 0;
for (var r = 0; r < 2000; r++) it = (it + ints(wide)) | 0;
var i32 = new Int32Array(wide.length);
for (var r = 0; r < 300; r++) for (var i = 0; i < wide.length; i++) i32[i] = wide[i];
console.log("toint32", it, Array.from(i32).join());
