// Field representations (--field-reps, E33): fields that began as ints and
// widen to doubles, then to anything, while compiled code reads and writes
// them; integral values held as doubles where code looks at them.
function P(x, y) { this.x = x; this.y = y; }

// (ints first, then doubles: x and y widen, the first object migrates)
var ps = [];
for (var i = 0; i < 20; i++) ps.push(new P(i, i * 2));
for (var i = 0; i < 20; i++) ps.push(new P(i + 0.5, i * 0.25));
function sum(a) { var s = 0; for (var i = 0; i < a.length; i++) s += a[i].x + a[i].y; return s; }
var t = 0;
for (var r = 0; r < 300; r++) t += sum(ps);
console.log(t);

// (an integral value read from a double field: printed, compared, used)
var q = new P(3, 4);
q.x = q.x + 0.5;
q.x = q.x - 0.5;
var a = [10, 20, 30, 40];
var m = {"3": "three", "4": "four"};
console.log(q.x, String(q.x), `${q.x}`, q.x + "", JSON.stringify(q), JSON.stringify({v: q.x}));
console.log(q.x === 3, q.x == 3, 3 === q.x, q.x !== 3, q.x === q.y - 1, a[q.x], m[q.x], a.indexOf(40) === q.x);
switch (q.x) { case 3: console.log("case 3"); break; default: console.log("default"); }
console.log(Object.keys(q).join(","), typeof q.x, q.x | 0, q.x << 1, ~~q.x, Math.max(q.x, 2));
for (var k in q) console.log(k, q[k]);
console.log([q.x, q.y].join("/"), [1, 2, 3, 4, 5].slice(q.x - 1, q.y).join(""));

// (-0 and NaN in a double field, written by the runtime and by compiled code)
function Z(v) { this.v = v; }
var zs = [new Z(1.5), new Z(-0), new Z(NaN), new Z(0), new Z(2)];
function setAll(zs, v) { for (var i = 0; i < zs.length; i++) zs[i].v = v; }
for (var r = 0; r < 200; r++) { setAll(zs, r % 2 ? -0 : 0 / 0); setAll(zs, r * 1.5); }
console.log(zs[0].v, 1 / new Z(-0).v, 1 / new Z(-0).v === -Infinity, new Z(NaN).v !== new Z(NaN).v);
setAll(zs, -0);
console.log(1 / zs[1].v, 1 / zs[2].v < 0, zs[2].v === 0, JSON.stringify(zs[3]));
setAll(zs, 0 / 0);
console.log(zs[3].v, zs[3].v === zs[3].v, zs[4].v != zs[4].v, String(zs[0].v));
var big = 2147483647;
setAll(zs, big);
console.log(zs[0].v + 1, zs[1].v, (zs[1].v + 1) | 0);

// (a double field widened to anything: a string, an object, undefined)
function W(v) { this.v = v; this.w = 1; }
var ws = [];
for (var i = 0; i < 30; i++) ws.push(new W(i * 1.5));
function wsum(ws) { var s = 0; for (var i = 0; i < ws.length; i++) s += ws[i].v; return s; }
var u = 0;
for (var r = 0; r < 200; r++) u += wsum(ws);
ws[7].v = "x";
console.log(u, wsum(ws).length, typeof ws[7].v, ws[8].v);
ws[8].v = {p: 1};
ws[9].v = undefined;
ws[10].v = null;
ws[11].v = true;
console.log(typeof ws[8].v, ws[8].v.p, ws[9].v, ws[10].v, ws[11].v, ws[12].v, ws[12].w);
for (var r = 0; r < 100; r++) u += typeof wsum(ws) === "string" ? 1 : 0;
console.log(u);

// (many objects migrating while compiled code runs over them)
function C(a, b, c) { this.a = a; this.b = b; this.c = c; }
var cs = [];
for (var i = 0; i < 200; i++) cs.push(new C(i, i + 1, i + 2));
function csum(cs) { var s = 0; for (var i = 0; i < cs.length; i++) { var o = cs[i]; s += o.a * 2 + o.b - o.c; } return s; }
var v = 0;
for (var r = 0; r < 100; r++) {
  v += csum(cs);
  if (r == 30) for (var i = 0; i < cs.length; i += 3) cs[i].b = cs[i].b + 0.5;
  if (r == 60) for (var i = 0; i < cs.length; i += 7) cs[i].a = "s";
  if (r == 70) for (var i = 0; i < cs.length; i += 7) cs[i].a = i;
}
console.log(v);
var n = new C(1, 2, 3);
console.log(n.a, n.b, n.c, Object.keys(n).join(","), JSON.stringify(cs[3]), JSON.stringify(cs[7]));

// (a field added later, past the inline words; one on a prototype; a
// prototype's own field an instance shadows)
function Q() { this.a = 1; this.b = 2; this.c = 3; this.d = 4; this.e = 5; this.f = 6; this.g = 7; }
var qs = [];
for (var i = 0; i < 10; i++) qs.push(new Q());
qs[3].g = 7.5;
qs[4].a = 1.25;
Q.prototype.h = 8;
Q.prototype.h = 8.5;
console.log(qs[3].g, qs[4].a, qs[5].a, qs[2].h, Object.keys(qs[4]).join(""));
qs[2].h = "own";
console.log(qs[2].h, qs[1].h);
var pr = {k: 1};
var ch = Object.create(pr);
ch.k = 2.5;
pr.k = 3.5;
console.log(ch.k, pr.k, Object.keys(ch).join(","));

// (the same keys built in another order: other shapes; an object literal)
function lit(i) { return {x: i, y: i * 0.5}; }
var ls = 0;
for (var i = 0; i < 500; i++) { var o = lit(i); ls += o.x + o.y; if (i == 250) o.x = "z"; }
console.log(ls, JSON.stringify(lit(4)), JSON.stringify({y: 1, x: 2}));
