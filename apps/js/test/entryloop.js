// Functions whose body starts with a loop (the loop header is the first instruction)
function find(a, k) { while (true) { if (a[k] === undefined) return -1; if (a[k] > 50) return k; k++; } }
function spin(n) { for (;;) { n = n * 3 + 1; if (n % 17 == 0 || n > 1e6) break; } return n; }
function dw(x) { do { x = x / 2; } while (x > 1.5); return x; }
function lbl(o, n) { outer: while (true) { for (var i = 0; i < n; i++) { if (o.v + i > 40) break outer; } o.v += 3; } return o.v; }
var a = []; for (var i = 0; i < 64; i++) a.push((i * 37) % 101);
var s = 0;
for (var r = 0; r < 5000; r++) {
  s += find(a, r % 64) + spin(r) + dw(r + 0.5) + lbl({v: r % 13}, (r % 5) + 1);
  if (r == 4000) a.push("x");
  s += find(a, 60);
}
console.log(s);
