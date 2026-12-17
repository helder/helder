// pow: Tier 1 must agree with the interpreter (libm pow), not repeated squaring
function p(b, e) { return Math.pow(b, e); }
var diff = 0;
for (var i = 0; i < 3000; i++) { var b = 1 + (i % 200) / 997; var e = i % 7; if (p(b, e) !== b ** e) diff++; }
console.log("pow diff", diff, p(1.0010030090270812, 3), p(2, 10), p(-8, 1 / 3), p(0, 0));
// imul replaced after warm-up: the result is whatever the new function returns
function m(a, b) { var r = Math.imul(a, b); return r + 1; }
var s = 0; for (var i = 0; i < 3000; i++) s += m(i, 3);
var oi = Math.imul; Math.imul = function () { return "x"; };
console.log(s, m(2, 3));
Math.imul = oi;
