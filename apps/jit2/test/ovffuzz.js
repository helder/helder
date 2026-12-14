// Seeded random int32 adds, subs and products (edges of int32 likely) in
// compiled loops: each result, int or double, checked against node.
var seed = 4242;
function rnd(n) { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 8) % n; }
var EDGE = [0, 1, -1, 2, -2, 31, -31, 46340, 46341, -46341, 65535, 65536, -65536,
  0x3fffffff, 0x40000000, -0x40000000, 0x7ffffffe, 0x7fffffff, -0x7fffffff, -0x80000000];
function pick() {
  var k = rnd(3);
  if (k == 0) return EDGE[rnd(EDGE.length)];
  if (k == 1) return (rnd(0x10000) - 0x8000) | 0;
  return ((rnd(0x10000) << 16) ^ rnd(0x10000)) | 0;
}
function step(a, b, c) {
  var x = a + b, y = a - b, z = a * b, w = b * 3, v = c * -7;
  var u = x - c, q = y + z;
  return [x, y, z, w, v, u, q];
}
function loop(xs, ys) {
  var s = 0, t = 0, p = 1;
  for (var i = 0; i < xs.length; i++) {
    var a = xs[i] | 0, b = ys[i] | 0;
    s = (s + (a - b)) | 0;
    t = t + a * b;
    p = (p * 31 + a) | 0;
  }
  return s + ' ' + t + ' ' + p;
}
var out = [];
for (var r = 0; r < 60; r++) {
  var xs = [], ys = [], d = 0;
  for (var i = 0; i < 64; i++) { xs.push(pick()); ys.push(pick()); }
  for (var i = 0; i < 64; i++) {
    var e = step(xs[i] | 0, ys[i] | 0, xs[(i + 1) & 63] | 0);
    for (var j = 0; j < e.length; j++) d = (d * 33 + (e[j] % 1000003)) % 1000000007;
    if (r % 20 == 0 && i < 4) out.push(e.join(','));
  }
  out.push(r + ': ' + d + ' ' + loop(xs, ys));
}
for (var i = 0; i < EDGE.length; i++)
  for (var j = 0; j < EDGE.length; j++) {
    var a = EDGE[i] | 0, b = EDGE[j] | 0, e = step(a, b, b);
    out.push(e.map(function (v) { return 1 / v === -Infinity ? '-0' : '' + v; }).join(','));
  }
console.log(out.join('\n'));
