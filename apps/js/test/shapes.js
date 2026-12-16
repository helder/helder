// reads and writes specialized to the shape a site saw: misses, aliases, transitions
function sum(os, n) { var s = 0; for (var i = 0; i < n; i++) { var o = os[i % os.length]; s += o.x + o.y; } return s; }
var a = {x: 1, y: 2}, b = {y: 3, x: 4}, c = {x: 5, y: 6, z: 7};
console.log(sum([a], 50), sum([a], 50), sum([a, b], 50), sum([b, c, a], 50));

function bump(o, p, n) {
  // o and p may be one object: a transition through p changes what o's reads see
  var s = 0;
  for (var i = 0; i < n; i++) { s += o.x; p.w = i; s += o.x + (o.w === undefined ? 0 : o.w); o.x = o.x + 1; }
  return s;
}
var q = {x: 1};
console.log(bump({x: 1}, {}, 20), bump(q, q, 20), q.x, q.w);

function P(v) { this.v = v; }
P.prototype.get = function () { return this.v; };
function useGet(o, n) { var s = 0; for (var i = 0; i < n; i++) s += o.get(); return s; }
var po = new P(2);
console.log(useGet(po, 30), useGet(po, 30));
P.prototype.get = function () { return this.v * 10; };
console.log(useGet(po, 30));
po.get = function () { return -1; };
console.log(useGet(po, 30));

function grow(n) { var o = {a: 0}; for (var i = 0; i < n; i++) { o.a = o.a + 1; if (i === 10) o.b = 5; } return o.a + (o.b || 0); }
console.log(grow(20), grow(20));

function viaCall(o, n) { var s = 0; for (var i = 0; i < n; i++) { s += o.k; addProp(o, i); s += o.k; } return s; }
function addProp(o, i) { if (i === 3) o["p" + i] = i; }
console.log(viaCall({k: 1}, 10), viaCall({k: 2}, 10));
