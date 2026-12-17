// A bool SsaSra folded to a constant (a test of an object it removed) in a deopt's snapshot: the
// interpreter gets the bool, not an int
function f(x, deopt) {
  var o = {a: x, b: 2};
  var isNull = o == null;
  var t = !!o;
  var s = o.a + o.b;
  if (deopt) s = s + 0.5; // a double: deopts the int add
  s = s + x;
  return [isNull, t, typeof isNull, typeof t, s];
}
var r;
for (var i = 0; i < 20000; i++) r = f(i, false);
console.log(JSON.stringify(r));
console.log(JSON.stringify(f(3, true)));
