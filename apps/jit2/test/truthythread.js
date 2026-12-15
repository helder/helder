// `&&`, `||`, ?: and inlined returns used as conditions, with boolean, non-boolean and changing inputs
function C(v, s) { this.v = v; this.s = s; }
C.prototype.ok = function () { return this.s; };
function D(v) { this.v = v; }
D.prototype.ok = function () { return this.v > 2; };
function count(xs, skip) {
  var n = 0, m = 0, k = 0, z = 0;
  for (var i = 0; i < xs.length; i++) {
    var x = xs[i];
    if (x != skip && x.ok()) n++;
    if (x.v > 5 || x.ok()) m++;
    if (!(x.v & 1) ? x.ok() : x.v) k += x.v;
    if (!x.ok()) z++;
    if (!(x != skip && x.v)) z += 2;
  }
  return n + ':' + m + ':' + k + ':' + z;
}
var xs = [];
for (var i = 0; i < 40; i++) xs.push(i % 3 ? new C(i % 9, i % 2 ? 1 : '') : new D(i % 7));
var out = [];
for (var r = 0; r < 300; r++) out.push(count(xs, xs[r % 40]));
xs.push(new C(4, {}), new C(0, 0), new C(1, NaN), new C(3, 'x'), new D(-1));
for (var r = 0; r < 5; r++) out.push(count(xs, null));
console.log(out.slice(0, 3).join(' '), out.slice(-6).join(' '), out.length);
