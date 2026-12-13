// shapes carried across loop iterations: a call, an alias or a property added
// in the loop changes them
function grow(o, i) { if (i == 50) o.z = 1; }
function a(o, n) { var s = 0; for (var i = 0; i < n; i++) { s += o.x + o.y; grow(o, i); s += o.z | 0; } return s; }
function b(o, p, n) { var s = 0; for (var i = 0; i < n; i++) { s += o.x; if (i == 30) p["k" + i] = i; s += o.x + (o.k30 | 0); } return s; }
function c(os, n) { var s = 0; for (var i = 0; i < n; i++) { var o = os[i & 3]; s += o.x * 2 + (o.w | 0); } return s; }
function d(o, n) { var s = 0; for (var i = 0; i < n; i++) { o.x = o.x + 1; if (i == 70) o.y = 1.5; s += o.x + o.y; } return s; }
for (var r = 0; r < 3; r++) {
  var o = {x: 1, y: 2};
  console.log(a(o, 100), o.z);
  var q = {x: 3};
  console.log(b(q, q, 100));
  console.log(c([{x: 1}, {x: 2, w: 3}, {w: 1, x: 4}, {x: 5}], 100));
  console.log(d({x: 0, y: 5}, 100));
}
