// A callee whose loops run long per call is called rather than inlined (Tier-1 epilogue counts its
// loop passes): results, exceptions thrown out of such loops, and calls whose loop moved to Tier 2
// (OSR) mid-call must all stay right.
function sumTo(n) { var s = 0; for (var i = 0; i < n; i++) s += i & 7; return s; }
function maybeThrow(n, k) {
  var s = 0;
  for (var i = 0; i < n; i++) { s += i; if (i === k) throw new Error("at " + i); }
  return s;
}
function driver(n, k) {
  var t = 0;
  for (var j = 0; j < 40; j++) {
    t += sumTo(n + j);
    try { t += maybeThrow(n, k); } catch (e) { t += e.message.length; }
  }
  return t;
}
function shortLoop(a) { var s = 0; for (var i = 0; i < a.length; i++) s += a[i]; return s; }
var total = 0, arr = [1, 2, 3];
for (var r = 0; r < 300; r++) {
  total += driver(r < 150 ? 200 : 5000, r % 3 === 0 ? 50 : -1);
  total += shortLoop(arr);
  total %= 1000000007;
}
console.log(total);
