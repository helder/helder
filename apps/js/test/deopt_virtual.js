// Deopts where objects SsaSra removed are made again: two holding one object (which stays itself), the
// `this` of a constructor inlined into its caller, removed or not (then its frame's this slot).
function P(x, y) {
  this.x = x;
  this.y = y + 1;         // deopts inside the inlined constructor once y is not an int
  this.z = this.y * 2;
}
var keep = [];
function viaCtor(a, b) {
  var p = new P(a, b);    // p does not escape: removed, its `this` virtual
  return p.x + p.y + p.z;
}
function viaCtorKept(a, b) {
  var p = new P(a, b);    // p escapes: its `this` a real object
  keep[0] = p;
  return p.x + p.y + p.z;
}
function nested(a, b) {
  var inner = {v: a, s: "in"};
  var o1 = {i: inner, w: b};
  var o2 = {i: inner, w: a};
  var r = b + 1;          // deopts once b is not an int
  return [o1.i.v, o1.i.s, o1.w, o2.w, o1.i === o2.i, r].join(",");
}
var s = 0, t = "";
for (var k = 0; k < 30000; k++) {
  s += viaCtor(k & 7, k & 3) + viaCtorKept(k & 7, k & 3);
  t = nested(k & 7, k & 3);
}
console.log(s, t);
console.log(viaCtor(2, 0.5), viaCtorKept(2, 0.5), JSON.stringify(keep[0]), keep[0] instanceof P);
console.log(nested(3, 0.25));
console.log(viaCtor(2, 2147483647), viaCtorKept(1, 2147483647), nested(1, 2147483647));
