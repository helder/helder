function fin(n, mode, late) {
  var s = 0, out = [];
  for (var r = 0; r < 3; r++) {
    try {
      if (mode == 1 && r == 1) { out.push("c"); continue; }
      if (mode == 2 && r == 2) { out.push("b"); break; }
      if (mode == 3 && r == 0) { out.push("t"); throw 7; }
      s += r;
    } catch (e) { out.push("e" + e); }
    finally {
      var q = 0;
      for (var i = 0; i < n; i++) { q = q + (late && i == n - 4 ? 0.5 : 1); }
      s += q; out.push("f" + r);
    }
    out.push("n" + r);
  }
  return out.join(",") + "|" + s;
}
for (var k = 0; k < 60; k++) fin(100, k % 4, false);
for (var m = 0; m < 4; m++) console.log(fin(100, m, true));
for (var m = 3; m >= 0; m--) console.log(fin(100, m, true));
