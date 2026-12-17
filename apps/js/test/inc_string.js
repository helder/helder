// ++ and -- on non-numbers (ToNumber first, never a string concat), hot in compiled code
function preInc(x) { ++x; return x; }
function preDec(x) { --x; return x; }
function postInc(x) { x++; return x; }
function postDec(x) { x--; return x; }
function postVal(x) { var y = x++; return [y, x]; }
var vals = ["0", "-0", "x", "", " 7 ", "1e3", "0x10", null, undefined, true, false, [], [5], {}, { valueOf: function () { return 41; } }, 2.5, -1, 2147483647, -2147483648];
var out = [];
for (var k = 0; k < 3000; k++) for (var i = 0; i < vals.length; i++) {
  var v = vals[i];
  var a = preInc(v), b = preDec(v), c = postInc(v), d = postDec(v), e = postVal(v);
  if (k == 2999) out.push(String(a) + "," + String(b) + "," + String(c) + "," + String(d) + "," + String(e[0]) + "/" + String(e[1]));
}
console.log(out.join(" "));
var thrower = { valueOf: function () { throw new Error("vo"); } };
var caught = 0;
for (var k = 0; k < 3000; k++) {
  try { preInc(thrower); } catch (e) { caught++; }
  try { preDec(thrower); } catch (e) { caught++; }
  try { postInc(thrower); } catch (e) { caught++; }
  try { postVal(thrower); } catch (e) { caught++; }
}
console.log(caught);
// a counter that is a string at first
var s = "5";
for (var k = 0; k < 3000; k++) s++;
console.log(s, typeof s);
