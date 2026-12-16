function F(a) { this.a = a; }
F.prototype.get = function () { return this.a; };
var xs = [];
for (var i = 0; i < 5; i++) xs.push(new F(i));
var old = F.prototype;
F.prototype = { get: function () { return -this.a; } };
for (var i = 0; i < 5; i++) xs.push(new F(i));
var s = 0;
for (var k = 0; k < xs.length; k++) s += xs[k].get();
console.log(s, xs[0] instanceof F, xs[9] instanceof F);
// a class made per call: each its own function, the same code
function mk() { return class { constructor(v) { this.v = v; } get() { return this.v * 2; } }; }
var t = 0;
for (var i = 0; i < 6; i++) { var C = mk(); t += new C(i).get(); }
console.log(t);
// new.target differing, and a constructor returning an object
function G() { this.g = 1; }
function H() { return {h: 2}; }
class D extends G { constructor() { super(); this.d = 3; } }
for (var i = 0; i < 4; i++) { var r = i & 1 ? new D() : new G(); console.log(r.g, r.d, r instanceof D); }
for (var i = 0; i < 4; i++) console.log(new H().h);
// prototype gaining properties after cached
function P() { this.p = 1; }
var ps = [];
for (var i = 0; i < 3; i++) { ps.push(new P()); P.prototype["m" + i] = i; }
var q = 0; for (var i = 0; i < ps.length; i++) q = q * 10 + ps[i].m0 + ps[i].m1 + ps[i].m2; console.log(q);
