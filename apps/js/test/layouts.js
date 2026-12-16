// objects whose shapes differ only by prototype (a class declared again):
// own properties shared by layout, prototypes' kept apart
function make(k) {
  function P(x, y) { this.x = x; this.y = y; }
  P.prototype.sum = function () { return this.x + this.y + k; };
  if (k % 3 == 0) P.prototype.x = -1000; // (shadowed by the own x)
  return P;
}
function readX(o) { return o.x; }
function setY(o, v) { o.y = v; }
function total(objs) {
  var s = 0;
  for (var i = 0; i < objs.length; i++) { setY(objs[i], i); s += readX(objs[i]) + objs[i].sum(); }
  return s;
}
var out = [];
for (var round = 0; round < 40; round++) {
  var P = make(round), objs = [];
  for (var i = 0; i < 50; i++) objs.push(new P(i, round));
  out.push(total(objs));
}
console.log(out.join(" "));
// the same keys in another order, or one more: other layouts
function Q(x, y) { this.y = y; this.x = x; }
function R(x, y) { this.x = x; this.y = y; this.z = 1; }
var mix = [], P2 = make(1);
for (var i = 0; i < 300; i++) mix.push(i % 3 == 0 ? new P2(i, 1) : i % 3 == 1 ? new Q(i, 2) : new R(i, 3));
var s = 0;
for (var r = 0; r < 20; r++) for (var i = 0; i < mix.length; i++) s += readX(mix[i]) * 2 + mix[i].y;
console.log(s);
// a property added to one object; an object made a prototype
var a = new P2(1, 2), b = new P2(3, 4);
b.w = 9;
var t = 0;
for (var i = 0; i < 2000; i++) t += readX(i % 2 ? a : b);
console.log(t);
var c = new P2(5, 6), d = Object.create(c);
for (var i = 0; i < 2000; i++) t += readX(i % 2 ? c : d);
console.log(t, readX(d));
// plain objects of one layout from literals, and from Object.create(null)-like protos
function lit(i) { return {x: i, y: -i}; }
var u = 0;
for (var i = 0; i < 3000; i++) { var o = lit(i); setY(o, i); u += readX(o) + o.y; }
console.log(u);
