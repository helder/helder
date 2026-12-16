// inlined callees that throw; values returned on the non-throwing path are scalar-replaced
function V(x, y) { this.x = x; this.y = y; }
function sub(a, b) { if (!a || !b) throw new TypeError("need two: " + a + "," + b); return new V(a.x - b.x, a.y - b.y); }
function chk(v) { if (v.x > 1e9) throw "too big " + v.x; return v; }
function len2(a, b) { var d = chk(sub(a, b)); return d.x * d.x + d.y * d.y; }
var t = 0, errs = [];
var pts = []; for (var i = 0; i < 64; i++) pts.push(new V(i, i * 2));
for (var k = 0; k < 20000; k++) t += len2(pts[k & 63], pts[(k * 7) & 63]);
function tryIt(a, b) { try { return len2(a, b); } catch (e) { errs.push(e instanceof Error ? e.name + ":" + e.message : String(e)); return -1; } }
t += tryIt(pts[1], null); t += tryIt(new V(2e9, 0), pts[0]); t += tryIt(pts[3], pts[4]);
for (var k = 0; k < 20000; k++) t += len2(pts[k & 63], pts[(k * 3) & 63]);
console.log(t, errs.join("|"));
