function add(a, b) { return a + b; }
function run(n) { var s = 0; for (var i = 0; i < n; i++) s = add(s, i) | 0; return s; }
run(1000); var t0 = performance.now(); var s = run(__N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
