// Ints unboxed from properties feeding 32-bit ops, indexing, selects, phis, calls and deopts
function f(o, a, s) {
  var x = o.x, y = o.y, r = 0;
  r += (x / 3) | 0; r += x % 7; r += x >>> 1; r += (x << 3) >> 2; r += -x; r += ~y;
  r += a[x & 7] + a[y & 7]; r += s.charCodeAt(x & 3); r += s.charAt(y & 3).length;
  r += x > y ? x - y : y - x; r += (x == y) ? 1 : 0; r += Math.max(x, y) + Math.min(x, y);
  a[y & 7] = x; r += x * 1.5; r += String(y).length;
  var k = x; while (k > 0) k -= y + 1;
  return r + k + g(x, y);
}
function g(p, q) { return p * 2 + q; }
var a = [1, 2, 3, 4, 5, 6, 7, 8], s = "abcd", t = 0;
for (var i = 0; i < 20000; i++) {
  var o = {x: i % 97, y: (i * 7) % 13};
  if (i == 15000) o.x = 2.5;
  if (i == 17000) o.y = 1e10;
  t += f(o, a, s);
}
console.log(t, a.join());
