function run(n) { var x = 0.5, y = 0.25, s = 0; for (var i = 0; i < n; i++) { var t = x * x - y * y + 0.3; y = 2 * x * y + 0.1; x = t; if (x * x + y * y > 4) { x = 0.5; y = 0.25; s++; } } return s + x; }
run(1000); var t0 = performance.now(); var s = run(__N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
