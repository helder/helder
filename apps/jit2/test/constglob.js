// Globals written once are folded to their value by the optimizing tier; any later write, from any tier,
// must still be seen: by code compiled before it, in the middle of a running loop, and after recompiling.
var K = 7;
function addK(x) { return x + K; }
function sumK(n) { var s = 0; for (var i = 0; i < n; i++) s += addK(i); return s; }
var out = [];
function warm(f, n) { var r; for (var k = 0; k < 6; k++) r = f(n); return r; }
out.push(warm(sumK, 20000));
K = 8; // interpreter write after the fold
out.push(warm(sumK, 20000));

// A write from a callee in the middle of the optimized loop.
var STEP = 1;
var walks = 0;
function bump(i) { if (i === 15000 && ++walks === 4) STEP = 3; }
function walkAll(n) { var r = []; for (var k = 0; k < 6; k++) r.push(walk(n)); return r.join(","); }
function walk(n) { var s = 0; for (var i = 0; i < n; i++) { s += STEP; bump(i); } walks += 0; return s; }
out.push(walkAll(30000));

// A write from baseline/optimized code that is itself hot.
var LIMIT = 100;
function setLimit(v) { LIMIT = v; }
function underLimit(n) { var c = 0; for (var i = 0; i < n; i++) if ((i % 1000) < LIMIT) c++; return c; }
out.push(warm(underLimit, 50000));
for (var j = 0; j < 20000; j++) setLimit(100 + (j & 1));
out.push(warm(underLimit, 50000));
setLimit(500);
out.push(warm(underLimit, 50000));

// A function declaration replaced by assignment, and a constructor used through `new`.
function shape() { return 1; }
function Pt(x) { this.x = x; }
function useShape(n) { var s = 0; for (var i = 0; i < n; i++) s += shape() + new Pt(i).x; return s; }
out.push(warm(useShape, 20000));
shape = function () { return 2; };
out.push(warm(useShape, 20000));
Pt = function (x) { this.x = -x; };
out.push(warm(useShape, 20000));

// Written through eval.
var E = 5;
function readE(n) { var s = 0; for (var i = 0; i < n; i++) s += E; return s; }
out.push(warm(readE, 20000));
eval("E = 6");
out.push(warm(readE, 20000));

// Many globals assumed by one function; only one of them changes.
var A1 = 1, A2 = 2, A3 = 3, A4 = 4;
function many(n) { var s = 0; for (var i = 0; i < n; i++) s += A1 * A2 + A3 - A4 + (i & 1); return s; }
out.push(warm(many, 20000));
A3 = 30;
out.push(warm(many, 20000));
console.log(out.join(" "));
