// Array holes and element kinds (ELEM_HOLEY_INT, ELEM_HOLEY_DBL): holes read through the prototype chain and are
// kept by the builtins; a NaN's bits never alias a hole or a tagged value (Float64Array views over any bits)
(function () {
function show(tag, a) {
  var r = [];
  for (var i = 0; i < a.length; i++) r.push((i in a ? "" : "!") + String(a[i]));
  var fe = []; a.forEach(function (x, i) { fe.push(i); });
  console.log(tag, a.length, r.join(","), fe.join(""), JSON.stringify(a), [...a].map(String).join(), Array.from(a).map(String).join(),
    a.concat([9]).length, Object.keys(a).join(""), a.indexOf(undefined), a.includes(undefined), a.join("-"));
}
function mk(kind) {
  var a;
  if (kind == 0) { a = new Array(6); for (var i = 0; i < 6; i += 2) a[i] = i; }
  if (kind == 1) { a = []; a[0] = 1; a[3] = 4; a[5] = 6; }
  if (kind == 2) { a = new Array(6); for (var i = 0; i < 6; i += 2) a[i] = i + 0.5; }
  if (kind == 3) { a = [1.5, 2.5]; a[5] = 3.5; a[3] = 1; }
  if (kind == 4) { a = [1, 2, 3, 4, 5, 6]; delete a[1]; delete a[3]; }
  if (kind == 5) { a = [1.5, 2, 3, 4, 5, 6]; a.length = 8; delete a[2]; }
  if (kind == 6) { a = [1, 2]; a.length = 5; a[4] = 3; }
  if (kind == 7) { a = new Array(5); a[1] = "x"; a[3] = 7; }
  if (kind == 8) { a = new Array(4); a[0] = -0; a[2] = 2147483647; a[3] = -2147483648; }
  return a;
}
for (var r = 0; r < 200; r++) {
  for (var k = 0; k < 9; k++) {
    var a = mk(k);
    if (r == 0 || r == 199) show("k" + k, a);
    if (r == 199) {
      Array.prototype[1] = "P1"; Array.prototype[3] = "P3";
      show("p" + k, a);
      var s = mk(k).sort(); show("s" + k, s);
      delete Array.prototype[1]; delete Array.prototype[3];
      var b = mk(k); b.length = 2; b.length = 4; show("l" + k, b);
      var c = mk(k); c.reverse(); show("r" + k, c);
      var d = mk(k); d.splice(1, 1, 8, 9); show("sp" + k, d);
      var e = mk(k); e.unshift(0); show("u" + k, e);
      var f = mk(k); f.shift(); show("sh" + k, f);
      var g = mk(k); g.push(1.25); g.pop(); g.pop(); show("pp" + k, g);
      var h = mk(k); h.fill(3, 1, 3); show("f" + k, h);
      console.log("sl" + k, mk(k).slice(1).length, 0 in mk(k).slice(1), mk(k).slice(0)[1], 1 in mk(k).slice(0), Math.max.apply(null, mk(k).filter(function(){return true}).map(Number)));
    }
  }
}
})();
(function () {
// Holey int32 arrays through every tier: holes, the int that is the hole's bit pattern, transitions, appends
function mkDesc(n) { var a = []; for (var i = n - 1; i >= 0; i--) a[i] = i * 3 - 7; return a; }   // write past length first
function mkHoley(n) { var a = []; for (var i = 0; i < n; i += 2) a[i] = i; return a; }             // real holes
function sum(a) { var s = 0; for (var i = 0; i < a.length; i++) { var v = a[i]; s = (s + (v === undefined ? 1000 : v)) | 0; } return s; }
function sumMasked(a, b) { var s = 0; for (var i = 0; i < a.length; i++) { b[i] = (a[i] * 7) & 0xffff; s ^= b[i]; } return s; }
function app(a, n) { for (var i = 0; i < n; i++) a[a.length] = i - 3; return a.length; }
function put(a, i, v) { a[i] = v; return a; }
function get(a, i) { return a[i]; }
function show(a) { var r = []; for (var i = 0; i < a.length; i++) r.push((i in a ? "" : "!") + a[i]); return r.join(","); }
var out = [];
for (var r = 0; r < 400; r++) {
  var d = mkDesc(12), h = mkHoley(9), b = mkDesc(12);
  var s1 = sum(d), s2 = sum(h), s3 = sumMasked(d, b);
  var n1 = app(mkDesc(5), 4), n2 = app(mkHoley(5), 3);
  var m = [1, 2, 3]; var mm = r & 1 ? mkDesc(3) : m;                     // INT and HOLEY_INT at one site
  var s4 = sum(mm);
  var x = mkDesc(6); put(x, 2, -2147483648);                            // the hole's bits, as an int
  var y = mkDesc(6); put(y, 3, 1.5);
  var z = mkDesc(6); put(z, 4, "s");
  var w = mkHoley(6); put(w, 1, -2147483648);
  var q = mkDesc(4); q.length = 7; put(q, 8, 9); delete q[0];
  var g1 = get(h, 1), g2 = get(h, 2), g3 = get(x, 2), g4 = get(w, 1), g5 = get(w, 3);
  var p = [7, -2147483648, 9]; var p2 = p.concat([]); delete p2[0]; put(p2, 0, 5);
  if (r % 133 == 0 || r == 399)
    out.push([s1, s2, s3, s4, n1, n2, show(x), show(y), show(z), show(w), show(q), g1, g2, g3, g4, g5, show(p2), sum(p), JSON.stringify(h), [...h].length, Object.keys(h).join(""), h.indexOf(undefined), h.includes(undefined), q.indexOf(undefined)].join(" "));
}
console.log(out.join("\n"));
var big = []; big[100] = 1; for (var i = 99; i >= 0; i--) big[i] = i; console.log(sum(big), show(big.slice(95)));
var f = mkDesc(5); f.fill(4); console.log(show(f)); f.sort(function (a, b) { return b - a; }); console.log(show(f));
var e = mkHoley(7); e.sort(); console.log(show(e)); e.reverse(); console.log(show(e)); e.unshift(1); console.log(show(e)); e.splice(1, 2); console.log(show(e));
})();
(function () {
// Hole-pattern NaN bits must never alias a hole in a holey double array
var u = new Uint32Array(2), f = new Float64Array(u.buffer);
u[0] = 4; u[1] = 0xFFFE0000;          // bit pattern of the internal hole on little-endian
var g = new Float64Array(4), gu = new Uint32Array(g.buffer);
gu[0] = 0; gu[1] = 0xFFF80000; gu[2] = 1; gu[3] = 0x7FF00000; gu[4]=0; gu[5]=0xFFFF0000; gu[6]=5; gu[7]=0xFFFB0000;
function fill(h, src, n) { for (var i = 0; i < n; i++) h[i] = src[i & 3] * 1; return h; }
function fillRaw(h, src, n) { for (var i = 0; i < n; i++) h[i] = src[i & 3]; return h; }
function fillOne(h, n) { for (var i = 0; i < n; i++) h[i] = f[0]; return h; }
function fillArith(h, n) { for (var i = 0; i < n; i++) h[i] = (i % 3 == 0) ? 0 / 0 : (i % 3 == 1 ? Math.sqrt(-i) : Infinity - Infinity); return h; }
function count(h) { var c = 0, k = 0; for (var i = 0; i < h.length; i++) { if (i in h) c++; if (h[i] !== h[i]) k++; } return c + "/" + k; }
function sumIn(h) { var s = 0; h.forEach(function (x) { s++; }); return s; }
for (var r = 0; r < 300; r++) {
  var a = fillOne(new Array(8), 8), b = fillRaw(new Array(8), g, 8), c = fill(new Array(8), g, 8), d = fillArith(new Array(9), 9);
  var e = [1.5, 2.5]; e[5] = f[0]; e[3] = parseFloat('NaN'); e[4] = Number('NaN');
  var p = []; for (var i = 0; i < 6; i++) p.push(i ? f[0] : 0.5);
  if (r % 100 == 0) console.log(count(a), count(b), count(c), count(d), count(e), count(p), sumIn(a), sumIn(e), JSON.stringify(e), e.indexOf(NaN), e.includes(NaN), Object.keys(e).length);
}
var h = new Array(4); h[0] = f[0]; h[2] = 1.25; Array.prototype[1] = 7; Array.prototype[0] = 99;
console.log(h[0], h[1], h[3], 0 in h, 1 in h, [...h].length, Array.from(h)[1], h.concat([1])[1]);
delete Array.prototype[1]; delete Array.prototype[0];
var k = new Float64Array(1), ku = new Uint32Array(k.buffer); var hh = new Array(3);
for (var r = 0; r < 2000; r++) { hh[r % 3] = k[0]; ku[1] = 0xFFFE0000 + (r & 1); ku[0] = 4; }
console.log(0 in hh, 1 in hh, 2 in hh, hh.map(x => x !== x).join());
})();
(function () {
var g = new Float64Array(4), gu = new Uint32Array(g.buffer);
gu[0] = 4; gu[1] = 0xFFFE0000; gu[2] = 1; gu[3] = 0x7FF00000; gu[4]=0; gu[5]=0xFFFF0000; gu[6]=5; gu[7]=0xFFFB0000;
function st(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3]; return h; }
function stm(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3] * 2; return h; }
function ps(h, n) { for (var i = 0; i < n; i++) h.push(g[i & 3]); return h; }
function desc(h) { return h.map(function (x) { return typeof x + (x !== x ? "N" : ""); }).join(); }
function obj(n) { var o = {}; o.x = g[n]; return o; }
for (var r = 0; r < 400; r++) {
  var a = st([0.5, 1.5, 2.5, 3.5], 4), b = stm([0.5, 1.5, 2.5, 3.5], 4), c = ps([0.5], 4), d = ps([], 4), e = st([1, 2, 3, 4], 4);
  var o = obj(r & 3);
  var x = [g[0], g[1], g[2], g[3]];
  if (r % 133 == 0) console.log(desc(a), desc(b), desc(c), desc(d), desc(e), typeof o.x, desc(x), JSON.stringify(a));
}
})();
(function () {
var g = new Float64Array(4), gu = new Uint32Array(g.buffer);
gu[0] = 4; gu[1] = 0xFFFE0000; gu[2] = 1; gu[3] = 0x7FF00000; gu[4]=0; gu[5]=0xFFFF0000; gu[6]=5; gu[7]=0xFFFB0000;
var W = 2;
function st(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3]; return h; }
function stm(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3] * 2; return h; }
function ps(h, n) { for (var i = 0; i < n; i++) h.push(g[i & 3]); return h; }
function lit() { return [g[0], g[1], g[2], g[3]]; }
function obj(n) { var o = {}; o.x = g[n]; return o; }
function t(x){ return typeof x + (x!==x?"N":""); }
for (var r = 0; r < 400; r++) {
  var v;
  if (W == 0) v = st([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 1) v = stm([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 2) v = ps([0.5], 4).map(t);
  if (W == 3) v = lit().map(t);
  if (W == 4) v = [t(obj(r&3).x)];
  if (W == 5) v = st([1, 2, 3, 4], 4).map(t);
}
console.log(W, v.join());
})();
(function () {
var g = new Float64Array(4), gu = new Uint32Array(g.buffer);
gu[0] = 4; gu[1] = 0xFFFE0000; gu[2] = 1; gu[3] = 0x7FF00000; gu[4]=0; gu[5]=0xFFFF0000; gu[6]=5; gu[7]=0xFFFB0000;
var W = 4;
function st(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3]; return h; }
function stm(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3] * 2; return h; }
function ps(h, n) { for (var i = 0; i < n; i++) h.push(g[i & 3]); return h; }
function lit() { return [g[0], g[1], g[2], g[3]]; }
function obj(n) { var o = {}; o.x = g[n]; return o; }
function t(x){ return typeof x + (x!==x?"N":""); }
for (var r = 0; r < 400; r++) {
  var v;
  if (W == 0) v = st([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 1) v = stm([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 2) v = ps([0.5], 4).map(t);
  if (W == 3) v = lit().map(t);
  if (W == 4) v = [t(obj(r&3).x)];
  if (W == 5) v = st([1, 2, 3, 4], 4).map(t);
}
console.log(W, v.join());
})();
(function () {
var g = new Float64Array(4), gu = new Uint32Array(g.buffer);
gu[0] = 4; gu[1] = 0xFFFE0000; gu[2] = 1; gu[3] = 0x7FF00000; gu[4]=0; gu[5]=0xFFFF0000; gu[6]=5; gu[7]=0xFFFB0000;
var W = 5;
function st(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3]; return h; }
function stm(h, n) { for (var i = 0; i < n; i++) h[i] = g[i & 3] * 2; return h; }
function ps(h, n) { for (var i = 0; i < n; i++) h.push(g[i & 3]); return h; }
function lit() { return [g[0], g[1], g[2], g[3]]; }
function obj(n) { var o = {}; o.x = g[n]; return o; }
function t(x){ return typeof x + (x!==x?"N":""); }
for (var r = 0; r < 400; r++) {
  var v;
  if (W == 0) v = st([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 1) v = stm([0.5, 1.5, 2.5, 3.5], 4).map(t);
  if (W == 2) v = ps([0.5], 4).map(t);
  if (W == 3) v = lit().map(t);
  if (W == 4) v = [t(obj(r&3).x)];
  if (W == 5) v = st([1, 2, 3, 4], 4).map(t);
}
console.log(W, v.join());
})();
(function () {
var a=[1,,3]; var m=a.map(function(x){return x*2}); console.log(m.length, 1 in m, m[1], JSON.stringify(m), Object.keys(m).join());
var o=Object.getOwnPropertyDescriptor(a,1); console.log(o, a.hasOwnProperty(1), Object.hasOwn(a,1));
Array.prototype[1]=5; console.log(a[1], 1 in a, a.hasOwnProperty(1), Object.keys(a).join(), a.join()); for (var k in a) console.log("k", k); delete Array.prototype[1];
})();
