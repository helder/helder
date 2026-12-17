// + - * / % ** unary - and + on every kind of value, hot in compiled code (ints, doubles, -0, NaN,
// strings, objects), then on doubles first and everything after, and with valueOf throwing
function add(a, b) { return a + b; }
function sub(a, b) { return a - b; }
function mul(a, b) { return a * b; }
function div(a, b) { return a / b; }
function mod(a, b) { return a % b; }
function pw(a, b) { return a ** b; }
function neg(a) { return -a; }
function pos(a) { return +a; }
function addK(a) { return a + 1; }
function subK(a) { return a - 1.5; }
function mulK(a) { return a * -2; }
function mulK0(a) { return a * 0; }
function dsq(a) { return a * a + a; }
function chain(a, b) { var x = a * 1.5; var y = b - 0.25; return (x + y) * (x - y) / (y + 0.5); }
var vals = [0, -0, 1, -1, 2.5, -2.5, 7, 2147483647, -2147483648, 4294967295, 1e20, NaN, Infinity, -Infinity, "3", "x", "", null, undefined, true, [2], { valueOf: function () { return 4; } }, 4294967296.5, 9007199254740992];
function s(v) { return Object.is(v, -0) ? "-0" : String(v); }
var out = [];
for (var k = 0; k < 2000; k++) for (var i = 0; i < vals.length; i++) for (var j = 0; j < vals.length; j += 3) {
  var a = vals[i], b = vals[j];
  var r = [add(a, b), sub(a, b), mul(a, b), div(a, b), mod(a, b), pw(a, b), neg(a), pos(a), addK(a), subK(a), mulK(a), mulK0(a), dsq(a), chain(a, b)];
  if (k == 1999) out.push(r.map(s).join(","));
}
console.log(out.join("\n"));
// doubles only, then all kinds (sawDbl paths seeing ints and strings later)
function hadd(a, b) { return a + b; }
function hneg(a) { return -a; }
function hmod(a, b) { return a % b; }
var acc = 0;
for (var k = 0; k < 20000; k++) { acc += hadd(k * 0.5, 0.25); acc += hneg(k + 0.5); acc += hmod(k * 3.0, 7); }
var r2 = [];
for (var i = 0; i < vals.length; i++) r2.push(s(hadd(vals[i], "s")) + "/" + s(hneg(vals[i])) + "/" + s(hmod(vals[i], 5)) + "/" + s(hmod(-vals[i], 5)));
console.log(acc, r2.join(" "));
var thrower = { valueOf: function () { throw new Error("vo"); } };
var caught = 0;
for (var k = 0; k < 3000; k++) {
  try { hadd(thrower, 1.5); } catch (e) { caught++; }
  try { hneg(thrower); } catch (e) { caught++; }
  try { hmod(thrower, 3); } catch (e) { caught++; }
  try { subK(thrower); } catch (e) { caught++; }
  try { chain(1.5, thrower); } catch (e) { caught++; }
  try { pos(thrower); } catch (e) { caught++; }
}
console.log(caught);
// ** and Math.pow where JS and C's pow differ: a NaN exponent, |base| 1 with an infinite exponent
function pw2(a, b) { return a ** b; }
function pwd(a, b) { return (a * 1.5) ** (b * 1.5); }
function mpw(a, b) { return Math.pow(a, b); }
function mpwd(a, b) { return Math.pow(a * 1.5, b * 1.5); }
var bases = [1, -1, 1.0, 2, 0.5, NaN, 0, -0, Infinity, "1"], exps = [NaN, Infinity, -Infinity, 0, -0, 2, 0.5, "x", undefined];
var r3 = [];
for (var k = 0; k < 2000; k++) for (var i = 0; i < bases.length; i++) for (var j = 0; j < exps.length; j++) {
  var a = pw2(bases[i], exps[j]), b = mpw(bases[i], exps[j]), c = pwd(bases[i] / 1.5, exps[j] / 1.5);
  var d = typeof bases[i] == "number" && typeof exps[j] == "number" ? mpwd(bases[i] / 1.5, exps[j] / 1.5) : 0;
  if (k == 1999) r3.push(s(a) + "," + s(b) + "," + s(c) + "," + s(d));
}
console.log(r3.join(" "));
var order = [];
try { ({ valueOf: function () { order.push("a"); throw 1; } }) ** ({ valueOf: function () { order.push("b"); return 2; } }); } catch (e) { order.push("caught"); }
console.log(order.join(","));
