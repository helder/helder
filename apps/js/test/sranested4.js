function Inner(v) { this.v = v; }
function Outer(i) { this.inner = i; this.n = 1; }
function h(k) { var o = new Outer(new Inner(k)); return o.inner.v + o.n; }
var u = 0;
for (var i = 0; i < 200000; i++) u += h(i);
console.log(u);
