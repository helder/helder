function mk(k) { return function (x) { return x + k; }; }
function run(f, n) { var s = 0; for (var i = 0; i < n; i++) s = f(s) | 0; return s; }
var f = mk(3);
run(f, 1000); var t0 = performance.now(); var s = run(f, __N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
