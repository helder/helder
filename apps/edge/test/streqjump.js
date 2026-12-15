// === and !== in a jump where a side is a string: a string's units, a number's boxed value, an object's identity.
function C(tok) { this.token = tok; }
var ctxs = [new C("function"), new C("{"), new C("f" + "unction"), new C(null), new C(3), new C(undefined)];
function test(c, s) {
  var n = 0;
  if (c.token === "function") n += 1;
  if (c.token !== s) n += 2;
  if (c.token === 3) n += 4;
  if (s === c) n += 8;
  return n;
}
var t = 0, hist = [];
for (var i = 0; i < 30000; i++) {
  var c = ctxs[i % ctxs.length];
  var r = test(c, i & 1 ? "{" : i % 3 ? 3 : c);
  t += r;
  hist[r] = (hist[r] || 0) + 1;
}
var big = "x".repeat(10) + "é", big2 = "x".repeat(10) + "é";
for (var j = 0; j < 5000; j++) t += test(new C(big), big2) + (test(new C("€"), "€") === 1 ? 1 : 0);
console.log(t, hist.join(","));
