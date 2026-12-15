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
