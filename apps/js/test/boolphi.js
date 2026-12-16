// Boolean phis (a || b, a && b, ternaries of true/false) feeding branches, values and deopts
function held(st) { return (st & 2) != 0 || st == 4; }
function both(a, b) { return a > 1 && b < 5; }
function tern(x) { var t = x > 3 ? true : false; if (x == 7) t = x; return t; }
function flag(x, k) { var f = x == k || x == k + 1; var n = 0; if (f) n++; return n + (f ? 10 : 20) + ("" + f).length; }
var s = 0, out = [];
for (var r = 0; r < 4000; r++) {
  for (var st = 0; st < 8; st++) { if (held(st)) s += st; s += both(st, r % 9) ? 1 : 3; }
  var t = tern(r % 9); s += t ? 1 : 0; if (r % 997 === 0) out.push(t);
  s += flag(r % 5, r < 3500 ? 2 : 2.5);
}
console.log(s, out.join(","));
