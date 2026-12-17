// `n++` on a captured variable in an optimized function: the stored value is the incremented one
function adder(a) {
  return function (b) {
    a++;
    return a + b;
  };
}
function counter() {
  var n = 0;
  return function () { n++; n++; return n; };
}
var f = adder(10), t = 0;
for (var i = 0; i < 4000; i++) t += f(i);
var c = counter(), u = 0;
for (var j = 0; j < 5000; j++) u = c();
console.log(t, u);
// on a captured non-number: ToNumber first (never a string concat), and a throwing valueOf throws there
function mk(v) { var x = v; return { inc: function () { x++; }, pre: function () { ++x; }, get: function () { return x; } }; }
var got = [], caught = 0;
for (var k = 0; k < 3000; k++) {
  var cs = [mk("1"), mk(" 7 "), mk("x"), mk(2147483647), mk(1.5), mk(undefined), mk(null), mk(true), mk([5]),
    mk({ valueOf: function () { return 5; } })];
  for (var i = 0; i < cs.length; i++) { cs[i].inc(); cs[i].pre(); }
  var h = mk({ valueOf: function () { throw new Error("vo"); } });
  try { h.inc(); } catch (e) { caught++; }
  try { h.pre(); } catch (e) { caught++; }
  if (k == 2999) for (var i = 0; i < cs.length; i++) got.push(String(cs[i].get()) + ":" + typeof cs[i].get());
}
console.log(got.join(" "), caught);
