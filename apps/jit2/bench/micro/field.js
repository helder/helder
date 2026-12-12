function run(o, n) { for (var i = 0; i < n; i++) { o.x = o.x + o.y; o.y = o.y ^ i; } return o.x; }
var o = {x: 1, y: 2};
run(o, 1000); var t0 = performance.now(); var s = run(o, __N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
