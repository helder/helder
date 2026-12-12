function P(x) { this.x = x; }
P.prototype.get = function () { return this.x; };
function run(o, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + o.get()) | 0; return s; }
var o = new P(3);
run(o, 1000); var t0 = performance.now(); var s = run(o, __N__); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
