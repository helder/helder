// TRUTHY of values whose type the optimizing tier knows: objects, ints (boxed), doubles (+-0, NaN), booleans
function f(o, i, d, b) {
  var s = 0;
  if (o) s += 1;
  if (i) s += 2;
  if (d) s += 4;
  if (b) s += 8;
  if (i | 0) s += 16;
  if (d * 1) s += 32;
  return s;
}
var objs = [{}, null, undefined, [], function () {}];
var ints = [0, 1, -1, 7];
var dbls = [0.5, -0, 0, NaN, -2.5, 1e300, -1e-300];
var r = 0;
for (var k = 0; k < 200000; k++) {
  r += f(objs[k % 5], ints[k % 4], dbls[k % 7], k % 3 === 0);
}
console.log(r);
