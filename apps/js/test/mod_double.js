// % with a double dividend that holds an integer, hot in compiled code: -0 stays -0, 2^63 and up exact
function mod(a, b) { return a % b; }
function s(v) { return Object.is(v, -0) ? "-0" : String(v); }
var vals = [0, -0, 3, -3, 6.0, -6.0, 4294967295, 4294967296, 1e15 + 3, 2 ** 53, 2 ** 62, 2 ** 63, 2 ** 64, 1e20, -(2 ** 63), 2.5, NaN, Infinity, -Infinity];
var divs = [1, 5, 7, 10, 2147483647];
var out = [];
for (var k = 0; k < 3000; k++) {
  for (var i = 0; i < vals.length; i++) for (var j = 0; j < divs.length; j++) {
    var r = mod(vals[i] * 1.0, divs[j]);
    if (k == 2999) out.push(s(r));
  }
}
console.log(out.join(" "));
