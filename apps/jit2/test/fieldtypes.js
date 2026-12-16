// Field types the optimizing tier relies on (a field that only ever held objects of one shape, or int32s):
// each must still be seen to change after warm-up, whoever writes the field and however, and code that read
// the field before must not read through a stale shape.
var out = [];

function Vec(x, y) { this.x = x; this.y = y; }
function Other(y, x) { this.y = y; this.x = x; this.z = 7; }
function Holder(v, n) { this.v = v; this.n = n; }
function readH(h) { return h.v.x * 10 + h.v.y + h.n; }
function sumH(arr, k) { var s = 0; for (var r = 0; r < k; r++) for (var i = 0; i < arr.length; i++) s += readH(arr[i]); return s; }
function mk(n) { var a = []; for (var i = 0; i < n; i++) a.push(new Holder(new Vec(i, i + 1), i)); return a; }
var hs = mk(50);
out.push(sumH(hs, 400));

// 1. a cold function (interpreter) stores another shape into one holder
function coldStore(h) { h.v = new Other(3, 4); }
coldStore(hs[7]);
out.push(sumH(hs, 400));
// 2. an int field gets a double, then a string
function setN(h, v) { h.n = v; }
setN(hs[3], 0.5);
out.push(sumH(hs, 400));
setN(hs[4], "s");
out.push(String(sumH(hs, 400)).slice(0, 40));

// 3. a hot (optimized) function stores another type after warm-up
function W(o) { this.o = o; this.c = 0; }
function bump(w, o) { w.o = o; w.c = w.c + 1; return w.o.x + w.c; }
function runBump(n, mkO) { var w = new W(new Vec(1, 2)), s = 0; for (var i = 0; i < n; i++) s += bump(w, mkO(i)); return s; }
out.push(runBump(30000, function (i) { return new Vec(i, 0); }));
out.push(runBump(30000, function (i) { return i === 20000 ? new Other(0, 9) : new Vec(i, 0); }));
out.push(runBump(3000, function (i) { return i === 2000 ? { x: 5 } : new Vec(i, 0); }));

// 4. keyed stores, defineProperty, Object.assign, delete
function Box(p) { this.p = p; this.k = 1; }
function readBox(b) { return b.p.x + b.p.y + b.k; }
function sumBox(bs, k) { var s = 0; for (var r = 0; r < k; r++) for (var i = 0; i < bs.length; i++) s += readBox(bs[i]); return s; }
var bs = []; for (var i = 0; i < 40; i++) bs.push(new Box(new Vec(i, 1)));
out.push(sumBox(bs, 500));
var key = "p"; bs[1][key] = new Other(2, 2);
out.push(sumBox(bs, 500));
Object.defineProperty(bs[2], "p", { value: new Other(5, 5), writable: true });
out.push(sumBox(bs, 500));
Object.assign(bs[3], { p: { y: 1, x: 2 } });
out.push(sumBox(bs, 500));
bs[4]["k"] = 2.25;
out.push(sumBox(bs, 500));
delete bs[5].k; bs[5].k = 3;
out.push(sumBox(bs, 500));

// 5. the object in the field leaves its shape (gains a property, becomes a dictionary)
function Node2(t) { this.t = t; this.w = 1; }
function Tip(a) { this.a = a; this.b = 2; }
function readN(n) { return n.t.a + n.t.b + n.w; }
function sumN(ns, k) { var s = 0; for (var r = 0; r < k; r++) for (var i = 0; i < ns.length; i++) s += readN(ns[i]); return s; }
var ns = []; for (var i = 0; i < 40; i++) ns.push(new Node2(new Tip(i)));
out.push(sumN(ns, 500));
ns[6].t.extra = 1; ns[6].t.b = 20;
out.push(sumN(ns, 500));
delete ns[8].t.a; ns[8].t.a = 100;
out.push(sumN(ns, 500));

// 6. a field born undefined, then set; a field set later from another function, mid-loop
function Lazy() { this.q = undefined; this.r = 0; }
function fill(l, i) { if (l.q === undefined) l.q = new Vec(i, i); l.r = i; }
function useLazy(n) { var s = 0, l = new Lazy(); for (var i = 0; i < n; i++) { fill(l, i); s += l.q.x + l.r; } return s; }
out.push(useLazy(20000));
var swap = function (h, i) { };
function loopSwap(arr, n) {
  var s = 0;
  for (var i = 0; i < n; i++) { var h = arr[i % arr.length]; s += h.v.x; swap(h, i); s += h.v.y + h.n; }
  return s;
}
var hs2 = mk(30);
out.push(loopSwap(hs2, 40000));
swap = function (h, i) { if (i === 30001) h.v = new Other(1, 2); };
out.push(loopSwap(hs2, 40000));
swap = function (h, i) { if (i === 30001) h.n = 1e10; };
out.push(loopSwap(mk(30), 40000));

// 7. subclasses: the same field added through several shapes, then one written with another type
class A { constructor(m) { this.m = m; this.i = 1; } get() { return this.m.x + this.i; } }
class B2 extends A { constructor(m) { super(m); this.extra = 2; } }
function sumA(xs, k) { var s = 0; for (var r = 0; r < k; r++) for (var j = 0; j < xs.length; j++) s += xs[j].get(); return s; }
var xs = []; for (var i = 0; i < 30; i++) xs.push(i & 1 ? new A(new Vec(i, 0)) : new B2(new Vec(i, 0)));
out.push(sumA(xs, 600));
xs[3].m = new Other(0, 50); xs[4].i = -0;
out.push(sumA(xs, 600));
xs[6].m = null;
try { out.push(sumA(xs, 600)); } catch (e) { out.push(e instanceof TypeError); }

// 8. deopt materialization of an object that never escaped, holding a field of another type at the deopt
function Pair(a, b) { this.a = a; this.b = b; }
function matz(n, f) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    var p = new Pair(new Vec(i, 1), i);
    if (i === n - 3) { p.b = f(i); keep = p; }
    s += p.a.x + p.b;
  }
  return s;
}
var keep = null;
out.push(matz(30000, function (i) { return i; }));
out.push(matz(30000, function (i) { return "z" + i; }).slice(0, 30));
out.push(keep.b + "," + keep.a.x);
function readPair(p) { return p.a.y + p.b; }
var ps = []; for (var i = 0; i < 20; i++) ps.push(new Pair(new Vec(i, i), i));
var t = 0; for (var r = 0; r < 2000; r++) for (var j = 0; j < ps.length; j++) t += readPair(ps[j]);
out.push(t);
ps[0] = keep;
t = ""; for (var r = 0; r < 3; r++) for (var j = 0; j < 2; j++) t += readPair(ps[j]);
out.push(t);

// 9. a typed field in an overflow slot (more than the inline slots)
function Big(v) { this.f0 = 0; this.f1 = 1; this.f2 = 2; this.f3 = 3; this.f4 = 4; this.f5 = 5; this.f6 = 6; this.f7 = 7; this.f8 = 8; this.v = v; }
function readBig(b) { return b.v.x + b.f8; }
var bigs = []; for (var i = 0; i < 20; i++) bigs.push(new Big(new Vec(i, 0)));
var u = 0; for (var r = 0; r < 2000; r++) for (var j = 0; j < bigs.length; j++) u += readBig(bigs[j]);
out.push(u);
bigs[2].v = new Other(9, 9); bigs[3].f8 = 0.25;
u = 0; for (var r = 0; r < 2000; r++) for (var j = 0; j < bigs.length; j++) u += readBig(bigs[j]);
out.push(u);

// 10. warm (baseline-compiled) stores, and hot stores to the same field at different slots (a store IC with
// several ways), then another type through each
function C1(d) { this.d = d; this.k = 1; }
function C2(d) { this.k = 2; this.z = 0; this.d = d; }
function setD(c, d) { c.d = d; }
function readD(c) { return c.d.x + c.k; }
var cs = []; for (var i = 0; i < 20; i++) cs.push(i & 1 ? new C1(new Vec(i, 0)) : new C2(new Vec(i, 0)));
for (var i = 0; i < 60; i++) setD(cs[i % 20], new Vec(i, 0));
var v = 0; for (var r = 0; r < 3000; r++) for (var j = 0; j < 20; j++) v += readD(cs[j]);
out.push(v);
function warmSet(c, d) { c.d = d; }
for (var i = 0; i < 40; i++) warmSet(cs[i % 20], new Vec(1, 0));
warmSet(cs[5], new Other(0, 3));
v = 0; for (var r = 0; r < 3000; r++) for (var j = 0; j < 20; j++) v += readD(cs[j]);
out.push(v);
function hotSet(n, mkd) { for (var i = 0; i < n; i++) setD(cs[i % 20], mkd(i)); }
hotSet(40000, function (i) { return new Vec(i & 7, 0); });
v = 0; for (var r = 0; r < 3000; r++) for (var j = 0; j < 20; j++) v += readD(cs[j]);
out.push(v);
hotSet(40000, function (i) { return i === 39990 ? new Other(1, 2) : new Vec(i & 7, 0); });
v = 0; for (var r = 0; r < 3000; r++) for (var j = 0; j < 20; j++) v += readD(cs[j]);
out.push(v);
function K(n) { this.n = n; }
function K2(n) { this.a = 0; this.n = n; }
function setK(o, n) { o.n = n; }
function sumK(ks) { var s = 0; for (var j = 0; j < ks.length; j++) s += ks[j].n | 0; return s; }
var ks = []; for (var i = 0; i < 20; i++) ks.push(i & 1 ? new K(i) : new K2(i));
for (var i = 0; i < 40000; i++) setK(ks[i % 20], i & 255);
out.push(sumK(ks));
for (var i = 0; i < 40000; i++) setK(ks[i % 20], i === 39995 ? 2.5 : (i & 255));
out.push(sumK(ks) + "," + ks[15].n);

// 11. an int field given integral doubles (100 / 5), -0 and a fraction, from each tier
function Opt(h) { this.h = h; this.w = 3; }
function scale(o, d) { o.h /= d; o.w = o.w * 1.0; return o.h + o.w; }
function readOpt(os) { var s = 0; for (var j = 0; j < os.length; j++) s += os[j].h + os[j].w; return s; }
var os = []; for (var i = 0; i < 10; i++) os.push(new Opt(100 + i));
var q = 0; for (var r = 0; r < 4000; r++) { var o = new Opt(100); q += scale(o, 5); if (r % 400 === 0) q += readOpt(os); }
out.push(q);
os[1].h = -0; os[2].w = 1 / 3;
q = 0; for (var r = 0; r < 4000; r++) q += readOpt(os);
out.push(q, 1 / os[1].h);

// 12. a field read after a branch on the holder's class (polymorphic holders of different sizes), and a
// static (function property) field; then other types stored in each
function S1(a) { this.a = a; this.k = 1; }
S1.prototype.get = function () { return this.k; };
function S2(a) { this.a = a; this.k = 2; this.p = new Vec(3, 4); this.q = new Vec(5, 6); }
S2.prototype.get = function () { return this.p.x + this.q.y + this.k; };
function S3(a) { this.a = a; this.k = 3; this.z = 0; this.y = 0; this.p = new Vec(7, 8); this.q = new Vec(9, 1); }
S3.prototype.get = function () { return this.p.y + this.q.x + this.k; };
var ss = []; for (var i = 0; i < 30; i++) ss.push(i % 3 === 0 ? new S1(i) : (i % 3 === 1 ? new S2(i) : new S3(i)));
function sumS(n) { var s = 0; for (var r = 0; r < n; r++) for (var j = 0; j < ss.length; j++) s += ss[j].get(); return s; }
out.push(sumS(1000));
ss[4].q = new Other(1, 1);
out.push(sumS(1000));
ss[5].p = { x: 1, y: 2 };
out.push(sumS(1000));
function Cfg() { }
Cfg.unit = new Vec(2, 3); Cfg.count = 4;
function useCfg2(n) { var s = 0; for (var i = 0; i < n; i++) s += Cfg.unit.x * Cfg.count + Cfg.unit.y; return s; }
out.push(useCfg2(30000));
Cfg.unit = new Other(5, 6); Cfg.count = 0.5;
out.push(useCfg2(30000));

// 13. a value chosen from two fields (a conditional, an if/else, a loop-carried value), then one field
// given another shape
function Bin(a, b) { this.a = a; this.b = b; this.dir = 1; }
Bin.prototype.out = function () { return this.dir === 1 ? this.b : this.a; };
Bin.prototype.pick = function (i) { var v; if (i & 1) v = this.a; else v = this.b; return v.x + v.y; };
function chain(bs2, n) { var cur = bs2[0].a, s = 0; for (var i = 0; i < n; i++) { var bb = bs2[i % bs2.length]; s += cur.x; cur = (i & 2) ? bb.a : bb.b; s += bb.out().y + bb.pick(i); } return s + cur.y; }
var bins = []; for (var i = 0; i < 16; i++) bins.push(new Bin(new Vec(i, 1), new Vec(2, i)));
out.push(chain(bins, 40000));
bins[3].b = new Other(4, 5);
out.push(chain(bins, 40000));
bins[6].a = new Vec(1.5, 2); bins[7].dir = 0; bins[8].a = { y: 3, x: 4 };
out.push(chain(bins, 40000));

console.log(out.join(" "));
