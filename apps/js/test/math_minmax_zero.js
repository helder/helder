// Math.min/max: -0 below +0; every argument converted before a NaN result
function s(x) { return Object.is(x, -0) ? "-0" : String(x); }
console.log(s(Math.min(-0, 0)), s(Math.min(0, -0)), s(Math.max(0, -0)), s(Math.max(-0, 0)), s(Math.min(0, -0, 1)), s(Math.max(-0, 0, -1)), s(Math.min(1, NaN, 0)));
var n = 0; Math.max(NaN, {valueOf() { n++; return 1; }}); console.log(n, s(Math.min()), s(Math.max()));
