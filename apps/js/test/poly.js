// polymorphic and megamorphic property reads: entries, the megamorphic table,
// prototype hits invalidated by prototype changes, absent properties
function mk(k, v) {
  if (k == 0) return {x: v, y: 1};
  if (k == 1) return {y: 1, x: v};
  if (k == 2) return {x: v, z: 2};
  if (k == 3) return {a: 0, b: 1, x: v};
  if (k == 4) return {x: v, w: 3};
  if (k == 5) return {q: 0, x: v};
  if (k == 6) return {x: v, r: 1, s: 2};
  if (k == 7) return {m: 0, n: 1, o: 2, x: v};
  if (k == 8) return {p0: 1, p1: 2, p2: 3, p3: 4, x: v};
  return {y: v};
}
function sumX(objs, n) {
  var s = 0;
  for (var i = 0; i < n; i++) { var v = objs[i % objs.length].x; s += v === undefined ? 1000 : v; }
  return s;
}
for (var shapes = 1; shapes <= 10; shapes++) {
  var objs = [];
  for (var k = 0; k < shapes; k++) objs.push(mk(k, k + 1));
  var rev = [];
  for (var k = objs.length - 1; k >= 0; k--) rev.push(objs[k]);
  console.log(shapes, sumX(objs, 1000), sumX(rev, 999));
}

// prototype hits through many receiver shapes, then the prototype changes
function P() {}
P.prototype.f = function () { return 1; };
P.prototype.g = 5;
var recv = [];
for (var k = 0; k < 9; k++) { var o = new P(); o["k" + k] = k; if (k & 1) o.extra = 1; recv.push(o); }
function callAll(n) { var s = 0; for (var i = 0; i < n; i++) { var o = recv[i % recv.length]; s += o.f() + o.g; } return s; }
console.log(callAll(900));
P.prototype.f = function () { return 10; };
console.log(callAll(900));
P.prototype.h = 1;
recv[3].g = 100;
console.log(callAll(900));

// the same key on many sites and many keys on one shape (table collisions)
var big = {};
for (var k = 0; k < 40; k++) big["key" + k] = k;
var t = 0;
for (var r = 0; r < 50; r++) t += big.key0 + big.key7 + big.key13 + big.key21 + big.key39;
console.log(t);

// two read sites next to each other (a site's entries must not reach the next's)
function pick(o, c) { if (c) return o.x; return o.y; }
var po = {x: 1, y: 2};
console.log(pick(po, false), pick(po, true), pick({y: 3, x: 4}, true));
// absent properties: cached as undefined until a prototype gains them
function Q() {}
var qs = [new Q(), new Q()];
qs[1].other = 1;
function readZ(n) { var c = 0; for (var i = 0; i < n; i++) if (qs[i & 1].z === undefined) c++; return c; }
console.log(readZ(100));
Q.prototype.z = 1;
console.log(readZ(100));
Object.prototype.w = 1;
var plain = {a: 1};
function readW(o) { return o.w; }
console.log(readW(plain), readW(qs[0]));
