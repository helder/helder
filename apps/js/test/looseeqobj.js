// == / != after the int speculation deopted: objects, arrays, functions, null, primitives, ToPrimitive
function eq(a, b) { return a == b; }
function ne(a, b) { return a != b; }
var o1 = {}, o2 = {}, arr = [1], f = function () {};
var prim = { valueOf: function () { return 7; } }, strObj = { toString: function () { return "x"; } };
var vals = [o1, o2, arr, f, null, undefined, 0, 7, -0, 1.5, NaN, "7", "x", "1", true, prim, strObj, arr];
var c = 0, s = "";
for (var k = 0; k < 4000; k++) {
  for (var i = 0; i < vals.length; i++) for (var j = 0; j < vals.length; j++) {
    if (eq(vals[i], vals[j])) c++;
    if (ne(vals[i], vals[j])) c += 1000;
  }
  if (k == 3999) for (var i = 0; i < vals.length; i++) s += eq(vals[i], vals[(i + 1) % vals.length]) ? "1" : "0";
}
console.log(c, s);
