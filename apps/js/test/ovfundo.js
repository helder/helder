// Int adds/subtracts that overflow after warmup, with the operand still needed by the deopt
function count(from, n, step) {
  var s = 0, i = from, j = -from;
  for (var k = 0; k < n; k++) { s = (s + (i & 255)) | 0; i = i + step; j = j - step; }
  return [i, j, s];
}
function addm(x, y, z) { var a = x + y; var b = a - z; return [a, b, x, y, z]; }
var r = [];
for (var w = 0; w < 300; w++) r.push(count(w, 50, 3)[2]);
for (var w = 0; w < 3000; w++) addm(w, 7, w & 15);
console.log(r[299], JSON.stringify(count(2147483600, 40, 3)), JSON.stringify(count(-2147483600, 40, -5)));
console.log(JSON.stringify(addm(2147483647, 1, 5)), JSON.stringify(addm(5, 2, -2147483647)), JSON.stringify(addm(-2147483648, -1, 0)));
