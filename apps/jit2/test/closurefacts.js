// a function local known by its code across iterations: swapped for another
// function, for a non-function, and called with different targets
function mk(k) { return function (x) { return x + k; }; }
function other(x) { return x * 2; }
function run(f, n) { var s = 0; for (var i = 0; i < n; i++) s = f(s) | 0; return s; }
function swap(f, g, n) { var s = 0; for (var i = 0; i < n; i++) { s = f(s) % 100000; if (i == 50) f = g; } return s; }
function twoTargets(fs, n) { var s = 0; for (var i = 0; i < n; i++) { var f = fs[i & 1]; s = f(s) % 100000; } return s; }
for (var r = 0; r < 3; r++) {
  console.log(run(mk(3), 1000), run(mk(5), 1000));
  console.log(swap(mk(1), other, 100), swap(mk(1), mk(7), 100));
  console.log(twoTargets([mk(1), other], 100));
  try { swap(mk(1), 5, 100); } catch (e) { console.log("TypeError", e instanceof TypeError); }
}
