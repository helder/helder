function run(a, n) { var s = 0; for (var k = 0; k < n; k++) { for (var i = 0; i < a.length; i++) { s += a[i] * 1.5; } } return s; }
var a = []; for (var i = 0; i < 1000; i++) a.push(i + 0.5);
run(a, 2); var t0 = performance.now(); var s = run(a, __N__ / 1000); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
