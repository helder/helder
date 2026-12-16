// Tier-2 array element ops on their slow and deopt paths: holes in int and double arrays, the int -2^31 (an
// ELEM_HOLEY_INT array's hole bits), stores that change an array's kind, and the write barrier on old arrays
(function () {
var out = [], acc = 0;
// every iteration's results count (a wrong one before a deopt or recompile shows)
function mix(x) { x = String(x); for (var i = 0; i < x.length; i++) acc = (acc * 31 + x.charCodeAt(i)) | 0; }
function holeyInt() { var a = [0, 1]; a.length = 8; for (var i = 2; i < 8; i += 2) a[i] = i; return a; }
function minInt(r) { return [1, 1 << 31, 3, r]; }

// LOAD_ARR_I32_HOLEY: a hole reads undefined, -2^31 in an int array is that int
function readI32(a) {
  var s = 0, h = 0;
  for (var i = 0; i < a.length; i++) { var v = a[i]; if (v === undefined) h++; else s = (s + v) | 0; }
  return s + ":" + h;
}
function readBack(a) { var r = []; for (var i = 0; i < a.length; i++) r.push(i in a ? a[i] : "h"); return r.join(); }
// STORE_ARR_I32_HOLEY: storing -2^31 into a holey int array is no hole
function storeI32(a, i, v) { a[i] = v; }
for (var r = 0; r < 3000; r++) {
  var x = readI32(holeyInt()), y = readI32(minInt(r));
  var b = holeyInt(); storeI32(b, 1, r); storeI32(b, 3, r & 1 ? 1 << 31 : r);
  var c = minInt(r); storeI32(c, 2, 1 << 31);
  mix(x + y + readBack(b) + readBack(c));
  if (r % 1000 == 999) out.push("i32 " + x + " " + y + " " + readBack(b) + " " + readBack(c));
}

// LOAD_ARR_INT_HOLEY(_I32): int, value and holey arrays at one site; holes deopt, doubles convert or deopt
function intVal() { return [1, 2, 3, 4]; }
function valArr(r) { var a = [1, 2, r, 4]; a[1] = "x"; a[1] = r & 1 ? 2.5 : -7.5; return a; }
function strArr(r) { return [1, "2", r, 4]; }
function holeyVal(r) { var a = [1, , "3", r]; return a; }
function sumInt(a) { var s = 0; for (var i = 0; i < a.length; i++) s += a[i]; return s; }
function sumTrunc(a) { var s = 0; for (var i = 0; i < a.length; i++) s = (s + (a[i] | 0)) | 0; return s; }
function readAny(a) { var r = []; for (var i = 0; i < a.length; i++) { var v = a[i]; r.push(v === undefined ? "u" : v); } return r.join("/"); }
for (var r = 0; r < 3000; r++) {
  var p = sumInt(intVal()) + "," + sumInt(valArr(r)) + "," + sumTrunc(intVal()) + "," + sumTrunc(valArr(r)) + "," + sumTrunc([1.5, 2, 4294967297.5, -3.5]);
  var q = readAny(intVal()) + " " + readAny(strArr(r)) + " " + readAny(holeyVal(r));
  mix(p + q);
  if (r % 1000 == 999) out.push("ih " + p + " " + q + " " + sumInt(strArr(r)) + " " + sumTrunc(holeyVal(r)));
}

// LOAD_ARR_INT_HOLEY_I32 as UNBOX_I32: ints for long, then a double that is no int32 (deopt, not truncated)
function sumI(a) { var s = 0; for (var i = 0; i < a.length; i++) s += a[i]; return s; }
function valInts(r) { var a = [1, 2, r, 4]; a[1] = "x"; a[1] = 2; return a; }
for (var r = 0; r < 3000; r++) {
  var t = sumI(intVal()) + "," + sumI(valInts(r)) + (r >= 2990 ? "," + sumI(valArr(r)) : "");
  mix(t);
  if (r % 1000 == 999) out.push("si " + t);
}

// STORE_ARR_INT_HOLEY: a value that is no int turns an int array into a value array
function storeAny(a, i, v) { a[i] = v; }
for (var r = 0; r < 3000; r++) {
  var a = intVal(), b = holeyVal(r), c = strArr(r);
  storeAny(a, 1, r); storeAny(b, 1, "s" + r); storeAny(c, 0, r);
  if (r % 7 == 0) storeAny(a, 2, "t" + r);
  mix(readAny(a) + readAny(b) + readAny(c));
  if (r % 1000 == 999 || r % 1001 == 0) out.push("sh " + readAny(a) + " " + readAny(b) + " " + readAny(c));
}

// LOAD_ARR_HOLEY_DBL: a hole reads undefined, a NaN is a number
function holeyDbl() { var a = new Array(6); for (var i = 0; i < 6; i += 2) a[i] = i + 0.5; a[1] = NaN; return a; }
function sumDbl(a) {
  var s = 0, h = 0, n = 0;
  var k = "";
  for (var i = 0; i < a.length; i++) { var v = a[i]; if (v === undefined) h++; else if (v !== v) n++; else s += v; k += v === undefined ? "u" : "n"; }
  return s + ":" + h + ":" + n + ":" + k;
}
for (var r = 0; r < 3000; r++) {
  var d = sumDbl(holeyDbl()) + " " + sumDbl([0.5, 1.5, NaN, 2.5]);
  mix(d);
  if (r % 1000 == 999) out.push("dbl " + d);
}

// The write barrier: young objects stored into old arrays (made old by allocating) must stay alive
function make(i) { return {v: i, s: "o" + i}; }
function put(arr, i, o) { arr[i] = o; }
function putHoley(arr, i, o) { arr[i] = o; }
var olds = [], oldh = [];
for (var k = 0; k < 64; k++) { olds.push(new Array(64).fill(0).map(function (_, j) { return {v: -j, s: ""}; })); var h = [1, 2]; h[63] = 3; oldh.push(h); }
var junk = 0, keep = [];
// allocation that escapes: a minor GC or more each time
function churn(n) { for (var j = 0; j < n; j++) { keep[j & 1023] = {j: j, a: [j]}; junk += keep[j & 1023].a.length; } }
// values loaded from an array (not fresh allocations: the barrier tests them), referenced from nothing else
function fill(r) {
  var young = [], youngh = [];
  for (var j = 0; j < 64; j++) { young.push(make(r * 64 + j)); youngh.push(make(j - r)); }
  for (var k = 0; k < 64; k++) for (var j = 0; j < 64; j++) { put(olds[k], j, young[j]); putHoley(oldh[k], j, youngh[j]); }
}
for (var r = 0; r < 20; r++) {
  churn(20000);
  fill(r);
  churn(80000);
  var t = 0, u = "";
  for (var k = 0; k < 64; k++) for (var j = 0; j < 64; j++) { t += olds[k][j].v + oldh[k][j].v; u = olds[k][j].s + oldh[k][j].v; }
  if (r % 5 == 4) out.push("wb " + t + " " + u);
}
out.push("junk " + junk + " " + acc);
console.log(out.join("\n"));
})();
