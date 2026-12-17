// Deopts where an object SsaSra removed is held in a field of another removed object: it must be made
// again first and stored in the holder's field (it was lost: undefined fields after the deopt).
function oneLevel(a, b, c) {
  var inner = {v: a, s: "in"};
  var o1 = {i: inner, w: b};
  var r = c + 1;          // deopts once c is not an int
  return o1.i.v + "," + o1.i.s + "," + o1.w + "," + r;
}
function twoLevels(a, b) {
  var leaf = {v: a};
  var mid = {leaf: leaf, m: a + 1};
  var top = {mid: mid, t: "top"};
  var r = b + 1;          // deopts once b is not an int
  return [top.t, top.mid.m, top.mid.leaf.v, r].join(",");
}
function shared(a, b) {
  var inner = {v: a, s: "sh"};
  var o1 = {i: inner, w: 1};
  var o2 = {i: inner, w: 2};
  var r = b + 1;          // deopts once b is not an int
  o1.i.v = a + 10;        // both see it: still one object after the deopt
  return [o1.i.v, o2.i.v, o1.i.s, o1.w + o2.w, o1.i === o2.i, r].join(",");
}
function Box(item, n) {
  this.item = item;
  this.n = n + 1;         // deopts inside the inlined constructor once n is not an int
}
function inCtor(a, n) {
  var item = {v: a, tag: "it"};
  var b = new Box(item, n);
  return [b.item.v, b.item.tag, b.n, b instanceof Box].join(",");
}
var t = "";
for (var k = 0; k < 30000; k++) {
  t = oneLevel(k & 7, k & 3, k & 1) + "|" + twoLevels(k & 7, k & 3) + "|" + shared(k & 7, k & 3) + "|" + inCtor(k & 7, k & 3);
}
console.log(t);
console.log(oneLevel(3, 2, 0.25));
console.log(twoLevels(4, 0.5));
console.log(shared(5, 0.5));
console.log(inCtor(6, 0.5));
console.log(oneLevel(1, 2, 2147483647), twoLevels(2, 2147483647), shared(3, 2147483647), inCtor(4, 2147483647));
