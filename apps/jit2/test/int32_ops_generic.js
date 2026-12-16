// (a / b) | 0, (a + b) | 0 and (a - b) | 0 in optimized code once their operands stopped being
// int32s there: Infinity, NaN, -0, large doubles, fractions, strings, objects with valueOf.
function d(a, b) { return (a / b) | 0; }
function add(a, b) { return (a + b) | 0; }
function sub(a, b) { return (a - b) | 0; }
var vo = { valueOf: function () { return 2.75; } };
var odd = [0, -0, 0.5, -1.5, 3e9, -3e9, 2147483647.5, 4294967296 * 3 + 5, NaN, Infinity, "12", "x", vo, null, undefined, true];
var s = 0, out = [];
for (var i = 0; i < 6000; i++) {
  var a = i * 7 - 1000, b = (i % 13) - 6;
  if (i > 2000 && i % 50 === 3) { a = odd[i % odd.length]; b = odd[(i >> 3) % odd.length]; }
  var r1 = d(a, b), r2 = add(a, b), r3 = sub(a, b);
  s = (s + r1 + r2 * 3 + r3 * 7) | 0;
  if (i % 499 === 3 || (i > 2000 && i % 50 === 3)) out.push(r1 + ":" + r2 + ":" + r3 + ":" + typeof r1 + typeof r2 + typeof r3);
}
console.log(s);
console.log(out.join(" "));
var big = 0;
for (var j = 0; j < 4000; j++) big = add(big * 31, j + 0.5);
console.log(big);
