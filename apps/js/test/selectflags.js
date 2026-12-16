// Two selects on one condition (an if-converted diamond assigning two variables), the second with a
// constant 0 arm: building the 0 (x64: xor) must not leave the first select's test stale.
function f(c, x, y) {
  x = x | 0; y = y | 0;
  let a, b;
  if (c) { a = x; b = 0; } else { a = y; b = x; }
  return (a * 3 + b) | 0;
}
function g(c, x, y) {
  x = x | 0; y = y | 0;
  let a, b;
  if (c > 5) { a = x; b = y; } else { a = y; b = 0; }
  return ((a << 1) - b) | 0;
}
let s = 0, t = 0;
for (let i = 0; i < 200000; i++) {
  s = (s + f((i & 1) == 1, i & 1023, (i >> 3) & 255)) | 0;
  t = (t + g(i % 11, i & 4095, (i * 7) & 511)) | 0;
}
console.log(s, t);
