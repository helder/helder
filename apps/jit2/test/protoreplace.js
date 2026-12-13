// a prototype's method replaced while code compiled to call it runs
function P(x) { this.x = x; }
P.prototype.get = function () { return this.x; };
function run(o, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + o.get()) | 0; return s; }
var o = new P(3);
console.log(run(o, 1000));
P.prototype.get = function () { return this.x * 10; };
console.log(run(o, 1000));
P.prototype["get"] = function () { return -this.x; };
console.log(run(o, 1000));
var k = "get";
P.prototype[k] = function () { return 7; };
console.log(run(o, 1000));
// in the loop itself
function swap(o, n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    s = (s + o.get()) | 0;
    if (i == 500) P.prototype.get = function () { return 1000; };
  }
  return s;
}
console.log(swap(o, 1000));
// shadowed by an own property, then a data value on the prototype
o.get = function () { return 5; };
console.log(run(o, 1000));
var q = new P(4);
console.log(run(q, 1000));
P.prototype.get = 3;
try { run(q, 10); } catch (e) { console.log("TypeError", e instanceof TypeError); }
P.prototype.get = function () { return this.x + 1; };
console.log(run(q, 1000));
// a class's method
class C { constructor(v) { this.v = v; } m() { return this.v; } }
function runc(c, n) { var s = 0; for (var i = 0; i < n; i++) s += c.m(); return s; }
var c = new C(2);
console.log(runc(c, 1000));
C.prototype.m = function () { return 100; };
console.log(runc(c, 1000));
