function A() { this.x = 1; }
A.prototype.get = function () { return 10; };
function B() { this.y = 1; this.x = 2; }
B.prototype.get = function () { return 20; };
function C() { this.z = 1; this.y = 1; this.x = 2; }
C.prototype.get = function () { return 30; };
function rd(o) { return o.get; }
function run(o, n) { var s = 0; for (var i = 0; i < n; i++) s += rd(o)(); return s; }
var a = new A(), b = new B(), c = new C();
var s = run(a, 500); s += run(a, 500);
s += run(b, 5); s += run(c, 5);
s += run(a, 500);
console.log(s);
