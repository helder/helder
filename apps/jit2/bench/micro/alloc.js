function V(x, y) { this.x = x; this.y = y; }
function run(n) { var s = 0; for (var i = 0; i < n; i++) { var v = new V(i, 1); s = (s + v.x + v.y) | 0; } return s; }
run(1000); var t0 = performance.now(); var s = run(__N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
