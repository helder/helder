// LOAD_ARR_INT_HOLEY fused with UNBOX_I32 / TO_I32_TRUNC: cold paths must match the interpreter
function sumAdd(a, n) { var s = 0; for (var i = 0; i < n; i++) { s = (s + a[i]) | 0; } return s; }
function sumAnd(a, n) { var s = 0; for (var i = 0; i < n; i++) { s = s + (a[i] & 0x3fff) + (a[i] >> 14); } return s; }
function sumMul(a, n) { var s = 0; for (var i = 0; i < n; i++) { var v = a[i]; s = (s + v * 3) | 0; } return s; }
function mkInt(n) { var a = new Array(); for (var i = 0; i < n; i++) a[i] = i * 7 + 1; return a; }
function mkVal(n) { var a = mkInt(n); a[n] = "x"; a.length = n; return a; }
function mkHoley(n) { var a = mkVal(n); delete a[3]; return a; }
var out = [];
function run(a) { out.push(sumAdd(a, 64) + "," + sumAnd(a, 64) + "," + sumMul(a, 64)); }
for (var r = 0; r < 2000; r++) run(r & 1 ? mkInt(64) : mkVal(64));
var specials = [2.0, 1.5, -0, Math.pow(2, 40) + 3, Math.pow(2, 60), -7.9, NaN, Infinity, "12", true, null, undefined,
  {valueOf: function () { return 5; }}, -2147483648, 2147483647, 4294967296 + 9];
for (var k = 0; k < specials.length; k++) {
  for (var rep = 0; rep < 3; rep++) {
    var a = mkVal(64); a[10] = specials[k]; run(a);
    run(mkHoley(64));
    for (var r = 0; r < 200; r++) run(r & 1 ? mkInt(64) : mkVal(64));
  }
}
console.log(out.length, out.slice(1995, 2010).join(" "));
var h = 0; var js = out.join(";"); for (var i = 0; i < js.length; i++) h = (h * 31 + js.charCodeAt(i)) | 0;
console.log(h);
for (var i = 2000; i < out.length; i += 203) console.log(out[i], out[i + 1]);
