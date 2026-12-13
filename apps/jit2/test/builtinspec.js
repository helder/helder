// Math built-ins specialized at call sites (--builtins): their edge cases,
// and a site whose callee changes after it was compiled.
var xs = [0, -0, 0.5, -0.5, 1.5, -1.5, 2, -2, 1e10, -1e10, 2147483647.5, -2147483648.5, -2147483648, NaN, Infinity, -Infinity, 3, -7, 0.9999999, -0.0000001];
function show(v) { return v === 0 && 1 / v < 0 ? "-0" : String(v); }
function run(f) {
  var out = [];
  for (var r = 0; r < 300; r++)
    for (var i = 0; i < xs.length; i++) {
      var x = xs[i];
      var v = [Math.floor(x), Math.ceil(x), Math.trunc(x), Math.sqrt(x), Math.abs(x), f(x)];
      if (r == 299) { var t = []; for (var q = 0; q < v.length; q++) t.push(show(v[q])); out.push(t.join(" ")); }
    }
  return out.join("\n");
}
console.log(run(function (x) { return Math.floor(x) + 1; }));
function ints(n) {
  var s = 0;
  for (var i = -n; i < n; i++) s += Math.min(i, 3) + Math.max(i, -3) + Math.floor(i) + Math.abs(i | 0) + Math.floor(i / 3);
  return s;
}
for (var k = 0; k < 50; k++) ints(100);
console.log(ints(100), ints(1000));
// the callee replaced: the site's code must call the new one
var sum = 0;
function f2(x) { return Math.floor(x); }
for (var k = 0; k < 2000; k++) sum += f2(k + 0.5);
Math.floor = function (x) { return 42; };
sum += f2(1.5);
console.log(sum);
var o = {sqrt: Math.sqrt};
function g(v) { return o.sqrt(v) + Math.sqrt(v); }
for (var k = 0; k < 1000; k++) g(k);
o.sqrt = Math.abs;
console.log(g(16), g(-16));
