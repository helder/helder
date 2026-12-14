// Int adds and subs at the edges of int32, in loops compiled with their
// overflow tests (x64: a branch on the overflow flag), against node.
var E = [0, 1, -1, 2, -2, 0x3fffffff, 0x40000000, -0x40000000, 0x7ffffffe, 0x7fffffff, -0x7fffffff, -0x80000000, 12345, -54321];
function add(a, b) { return a + b; }
function sub(a, b) { return a - b; }
function both(xs) {
  var s = 0, d = 0, n = 0;
  for (var i = 0; i < xs.length; i++)
    for (var j = 0; j < xs.length; j++) {
      var a = xs[i] | 0, b = xs[j] | 0;
      var t = a + b, u = a - b;
      if (t > 0x7fffffff || t < -0x80000000) n++;
      if (u > 0x7fffffff || u < -0x80000000) n += 2;
      s += t; d += u;
    }
  return [s, d, n];
}
var out = [];
for (var r = 0; r < 40; r++) {
  var x = both(E);
  if (r % 13 == 0) out.push(x.join(' '));
}
for (var i = 0; i < E.length; i++)
  for (var j = 0; j < E.length; j++) {
    var a = E[i], b = E[j];
    var p = [add(a, b), sub(a, b), add(b, a), sub(b, a)];
    for (var r = 0; r < 3; r++) { add(a | 0, b | 0); sub(a | 0, b | 0); }
    out.push(p.join(','));
  }
// (a sum that leaves int32 in a loop: the double path after the first overflow)
function run(n, k) { var s = 0x7fff0000; for (var i = 0; i < n; i++) s = s + k; return s; }
function down(n, k) { var s = -0x7fff0000; for (var i = 0; i < n; i++) s = s - k; return s; }
for (var r = 0; r < 20; r++) { run(10, r); down(10, r); }
out.push(run(70000, 3), run(10, 1), down(70000, 3), down(10, 1));
// (an accumulator of a variable: no constant to compare with)
function acc(xs) { var s = 0; for (var i = 0; i < xs.length; i++) s += xs[i]; return s; }
var big = []; for (var i = 0; i < 300; i++) big.push(i * 9999999 | 0);
for (var r = 0; r < 10; r++) acc(big);
out.push(acc(big), acc([0x7fffffff, 1]), acc([-0x80000000, -1]), acc([5, -5]));
console.log(out.join('\n'));
// (products: by a variable, by constants, of an operand by itself; -0)
function mul(a, b) { return a * b; }
function m31(a) { return a * 31; }
function mneg(a) { return a * -3; }
function sq(a) { return a * a; }
var M = E.concat([46340, 46341, -46341, 65536, -65536, 0x10000 + 1]);
var mo = [];
for (var r = 0; r < 4; r++)
  for (var i = 0; i < M.length; i++) {
    var a = M[i] | 0;
    var row = [m31(a), mneg(a), sq(a)];
    for (var j = 0; j < M.length; j++) row.push(mul(a, M[j] | 0));
    if (r == 3) mo.push(row.join(','));
  }
console.log(mo.join('\n'));
console.log(1 / mul(-1, 0), 1 / mul(0, -1), 1 / mneg(0), 1 / m31(-0), 1 / sq(0));
function hash(s) { var h = 7; for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; return h; }
function hash2(n) { var h = 1; for (var i = 1; i < n; i++) h = h * 3; return h; }
for (var r = 0; r < 20; r++) { hash('abcdefghij' + r); hash2(10); }
console.log(hash('the quick brown fox jumps over the lazy dog'), hash2(19), hash2(20), hash2(21), hash2(40));
