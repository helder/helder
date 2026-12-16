// % of doubles: the integral fast path and the rest
var xs = [4499998499997, -4499998499997, 7.5, -7.5, 0, -0, 1e300, -1e18, 9007199254740993, 2 ** 62, -(2 ** 63), NaN, Infinity, 5];
var ys = [65521, -65521, 2, -1, 1, 0, 0.5, 3e-5, 1e18, -(2 ** 63), Infinity, NaN, 7];
var out = [];
for (var i = 0; i < xs.length; i++) for (var j = 0; j < ys.length; j++) {
  var r = xs[i] % ys[j];
  out.push(r === 0 ? (1 / r > 0 ? "0" : "-0") : String(r));
}
console.log(out.join(" "));
var h = 0.5;
for (var k = 0; k < 100000; k++) h = (h * 31 + k) % 1000000007;
console.log(h);
