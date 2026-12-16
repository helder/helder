// A product that may be -0, read without truncation only on a branch never taken during warmup
function g(p, q, rare) {
  var a = (p & 7) - 4, b = q & 1;
  var k = a * b;
  var s = (k & 1) + 1;
  if (rare) return 1 / k;
  return s + (k >> 2);
}
var t = 0;
for (var i = 0; i < 30000; i++) t += g(i, 1, false);
console.log(t, g(0, 0, true), g(5, 0, true), g(2, 1, true), g(1, 0, false));
