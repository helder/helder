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
// every inline Math builtin on the edge cases, hot so that Tier 1 compiles it
var xs = [0, -0, 1, -1, 0.3, -0.3, 0.5, -0.5, 1.5, -1.5, 2.5, -2.5, 0.49999999999999994, -0.49999999999999994,
	2147483647, -2147483648, 2147483647.5, -2147483648.5, 4294967296.7, 1e300, -1e300, NaN, Infinity, -Infinity,
	"3.7", null, undefined, true, 2 ** 52 + 1, -(2 ** 53)];
function show(v) { return Object.is(v, -0) ? "-0" : String(v); }
function un(x) {
	return [Math.floor(x), Math.ceil(x), Math.trunc(x), Math.round(x), Math.sqrt(x), Math.abs(x),
		Math.sin(x), Math.cos(x)].map(show).join(" ");
}
function bin(x, y) {
	return [Math.imul(x, y), Math.min(x, y), Math.max(x, y), Math.pow(x, y)].map(show).join(" ");
}
function f64(x) { var d = x * 1.5; return [Math.floor(d), Math.round(d), Math.sqrt(d), Math.abs(d), Math.min(d, x), Math.pow(d, 0.5)].map(show).join(" "); }
var out = [];
for (var k = 0; k < 40; k++) {
	for (var i = 0; i < xs.length; i++) {
		var r = un(xs[i]) + " | " + f64(i - 15.25);
		for (var j = 0; j < xs.length; j += 3) r += " | " + bin(xs[i], xs[j]);
		if (k == 39) out.push(r);
	}
}
console.log(out.join("\n"));
