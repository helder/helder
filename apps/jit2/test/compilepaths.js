// Compiler paths whose bookkeeping is easy to get wrong: polymorphic inlining that drops the
// method load, many value numbers scoped to a branchy dominator tree, truthy phis, scalar
// replacement through loop phis, functions with and without loops; then mutation after warm-up.

// polymorphic inlining: a method read from three classes' prototypes, called at once
function A(v) { this.v = v; }
A.prototype.get = function () { return this.v + 1; };
function B(v) { this.v = v; this.w = 2; }
B.prototype.get = function () { return this.v * 2; };
function C(v) { this.w = 3; this.v = v; }
C.prototype.get = function () { return this.v - this.w; };
function sumGet(objs, n) {
  var s = 0;
  for (var i = 0; i < n; i++) { var o = objs[i % objs.length]; s += o.get(); }
  return s;
}
var objs = [new A(1), new B(2), new C(3), new A(4), new B(5)];
for (var r = 0; r < 30; r++) sumGet(objs, 200);
console.log(sumGet(objs, 200));
C.prototype.get = function () { return 100; };
console.log(sumGet(objs, 200));
objs.push({ v: 7, get: function () { return -this.v; } });
console.log(sumGet(objs, 200));

// many expressions repeated down a tree of branches (value numbers kept and dropped per scope)
function tree(a, b, c, n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    var x = (a + i) | 0, y = (b ^ i) | 0, z = (c * 3 + i) | 0;
    if (x & 1) {
      s += (x + y) | 0; s += (y + z) | 0;
      if (y & 2) { s += (x + y) | 0; s += (x * z) & 1023; s += (y - z) | 0; }
      else { s += (x + z) | 0; s += (y + z) | 0; s += (x - y) | 0; }
      s += (x + y) | 0;
    } else {
      s += (y + z) | 0; s += (x ^ z) | 0;
      if (z & 4) { s += (x ^ z) | 0; s += (y * x) & 511; s += (z - x) | 0; }
      else if (z & 8) { s += (y + z) | 0; s += (x & y) | 0; }
      else { s += (x | y) | 0; s += (z >> 1) | 0; }
      s += (x ^ z) | 0;
    }
    s &= 0xffffff;
  }
  return s;
}
for (var r = 0; r < 40; r++) tree(r, r * 7, r * 13, 300);
console.log(tree(5, 9, 11, 1000), tree(-3, 1 << 20, 7, 1000));
console.log(tree(0.5, 9, 11, 50), tree("1", 2, 3, 20)); // deopts: a double, then a string

// truthy phis: a || b, !(a && b), returned booleans inlined into conditions
function isSmall(x) { return x < 10; }
function pick(a, b, n) {
  var k = 0;
  for (var i = 0; i < n; i++) {
    if ((a[i % a.length] || b) && !(isSmall(i) && a[0])) k++;
    if (!(a[i % a.length] && isSmall(i % 20))) k += 2;
  }
  return k;
}
var flags = [0, 1, "", "x", null, 2, undefined, true];
for (var r = 0; r < 30; r++) pick(flags, r & 1, 100);
console.log(pick(flags, 0, 500), pick(flags, 1, 500), pick([{}, 0, NaN], "", 300));

// scalar replacement through loop phis; the object escapes once warm
function Vec(x, y) { this.x = x; this.y = y; }
Vec.prototype.add = function (o) { return new Vec(this.x + o.x, this.y + o.y); };
var kept = null;
function walk(n, keep) {
  var p = new Vec(0, 0), d = new Vec(1, 2);
  for (var i = 0; i < n; i++) {
    p = p.add(d);
    if (i % 7 == 3) p = new Vec(p.y, p.x);
    if (keep && i == n - 1) kept = p;
  }
  return p.x * 3 + p.y;
}
for (var r = 0; r < 40; r++) walk(100, false);
console.log(walk(1000, false), walk(10, true), kept.x, kept.y);

// a function without loops, compiled hot, then given new types
function noLoop(a, b) { var t = a + b; if (t > 10) return t - 1; return t * 2; }
var acc = 0;
for (var r = 0; r < 3000; r++) acc = (acc + noLoop(r & 15, 3)) | 0;
console.log(acc, noLoop(2.5, 1), noLoop("a", 1), noLoop(20, 1));
