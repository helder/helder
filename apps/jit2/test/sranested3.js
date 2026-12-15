function g(k) {
  var o = {inner: {v: k}, n: 0};
  if (k < 0) o.n = 5;
  return o.inner.v + o.n;
}
function Inner(v) { this.v = v; }
function Outer(i) { this.inner = i; this.n = 1; }
function h(k) { var o = new Outer(new Inner(k)); return o.inner.v + o.n; }
var t = 0, u = 0;
for (var i = 0; i < 200000; i++) { t += g(i); u += h(i); }
console.log(t, u);
