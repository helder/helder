// Every kind of value a deopt snapshot carries, live across a deopt at the end of a hot function:
// int32s, doubles (a NaN, a -0), bools, constants, objects and strings, more of them than there are
// registers (so some are spilled); then the deopt (w turns into a double) and their use.
function kinds(x, w, o, s) {
  var i1 = x + 1, i2 = x * 3, i3 = x - 7, i4 = x & 0xff, i5 = x | 0x100, i6 = -x;
  var d1 = x / 3, d2 = x * 0.5, d3 = Math.sqrt(x + 2), d4 = Math.sqrt(-1 - x), d5 = -0 * x, d6 = 1 / (x + 1);
  var d7 = (d3 - d3) / (d1 - d1), d8 = Infinity - x * Infinity;
  var b1 = x > 5, b2 = x < 5, b3 = i1 === i2;
  var c1 = undefined, c2 = null, c3 = true, c4 = 42, c5 = "str", c6 = 2.5;
  var p = o.a, q = o.b, t = s + "!";
  var y = w + 1;          // int add: deopts once w is not an int
  var z = y * 2;
  return [i1, i2, i3, i4, i5, i6, d1, d2, d3, d4, d5, d6, d7, d8, b1, b2, b3, c1, c2, c3, c4, c5, c6, p, q, t, y, z,
    Object.is(d5, -0), d4 !== d4, d7 !== d7, typeof b1, typeof d4, String(d8)];
}
var o = {a: 1, b: "two"};
var r;
for (var k = 0; k < 30000; k++) r = kinds(k & 15, k & 7, o, "s");
console.log(JSON.stringify(r));
r = kinds(3, 2.5, o, "t");
console.log(JSON.stringify(r));
r = kinds(7, 0.5, {a: [1], b: {c: 3}}, "u");
console.log(JSON.stringify(r));
