// unary minus / plus / ++ on non-numbers, hot in compiled code
function neg(x) { return -x; }
function pos(x) { return +x; }
function inc(x) { x++; return x; }
function negd(x) { var y = x * 0.5; return -x; }
var vals = [0, -0, 1, "0", "", false, null, "-0", [], [0], 2.5, -2147483648, "x"];
var out = [];
for (var k = 0; k < 3000; k++) for (var i = 0; i < vals.length; i++) {
  var v = vals[i];
  var a = neg(v), b = pos(v), c = inc(v), d = negd(v);
  if (k == 2999) out.push(String(1 / a) + "," + String(1 / b) + "," + String(c) + "," + String(1 / d));
}
console.log(out.join(" "));
var thrower = { valueOf: function () { throw new Error("vo"); } };
var caught = 0;
for (var k = 0; k < 3000; k++) {
  try { neg(thrower); } catch (e) { caught++; }
  try { pos(thrower); } catch (e) { caught++; }
  try { inc(thrower); } catch (e) { caught++; }
}
console.log(caught);
var z = -0, s = 0;
for (var k = 0; k < 5000; k++) s += k;
console.log(1 / -0, 1 / z, 1 / -(0), 1 / -s * 0);
// ++/-- and unary minus with mixed feedback (generic tier-2 paths after deopts)
function incm(x) { x++; return x; }
function decm(x) { --x; return x; }
function negm(x) { return -x; }
var mixed = [0, "0", 1.5, null, "-0", true, undefined, { valueOf: function () { return 0; } }];
var res = [];
for (var k = 0; k < 4000; k++) for (var i = 0; i < mixed.length; i++) {
  var p = incm(mixed[i]), q = decm(mixed[i]), n = negm(mixed[i]);
  if (k == 3999) res.push(p + "/" + q + "/" + (1 / n));
}
console.log(res.join(" "));
// a constant -0 in code compiled after a hot loop
function cz() { var t = 0; for (var k = 0; k < 5000; k++) t = -0; return 1 / t; }
console.log(cz());
