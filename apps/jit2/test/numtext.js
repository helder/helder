var xs = [0, -0, 1, -1, 0.5, -0.5, 0.49999999999999994, -0.49999999999999994, 1.5, 2.5, -2.5, 4503599627370497, -4503599627370497, 1e21, 123.456, -0.0000001, 1.005, 0.000001234, 1e-7, 255, 3.14159, NaN, Infinity, -Infinity, 9007199254740993, 2**60, 0.1, 1/3];
for (var xi = 0; xi < xs.length; xi++) {
  var x = xs[xi];
  var r = [Math.round(x), 0, 1 / Math.round(x)];
  var out = [String(r[0]), String(r[2])];
  var fs = [0, 2, 5, 20]; for (var k = 0; k < 4; k++) out.push(x.toFixed(fs[k]));
  out.push(x.toExponential(), x.toPrecision());
  var es = [0, 3, 10]; for (var k = 0; k < 3; k++) out.push(x.toExponential(es[k]));
  var ps = [1, 4, 21]; for (var k = 0; k < 3; k++) out.push(x.toPrecision(ps[k]));
  var rs = [2, 16, 36]; for (var k = 0; k < 3; k++) out.push(x.toString(rs[k]));
  console.log(out.join(" "));
}
var bads = [[1, 'toFixed', 101], [1, 'toExponential', -1], [1, 'toPrecision', 0], [1, 'toString', 1]];
for (var bi = 0; bi < bads.length; bi++) {
  var bad = bads[bi];
  try { bad[0][bad[1]](bad[2]); console.log("no error"); } catch (e) { console.log(e instanceof RangeError); }
}
console.log((NaN).toExponential(200), (Infinity).toPrecision(0), (25).toPrecision(undefined), (1.45).toFixed(1), (0.000001).toFixed(7));
