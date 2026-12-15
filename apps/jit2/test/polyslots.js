// Inlined method dispatch over subclasses whose shared fields sit in different slots
function Base(a, b) { this.a = a; this.b = b; this.dir = 1; }
Base.prototype.out = function () { return this.dir == 1 ? this.b : this.a; };
Base.prototype.k = function () { return 1; };
function Eq(a, b) { Base.call(this, a, b); }
Eq.prototype = Object.create(Base.prototype);
Eq.prototype.k = function () { return this.a + this.dir; };
function Sc(a, b, s) { this.dir = 2; this.s = s; Base.call(this, a, b); }
Sc.prototype = Object.create(Base.prototype);
Sc.prototype.k = function () { return this.s * this.dir + this.b; };
function Odd(a, b) { this.z = 0; this.y = 0; Base.call(this, a, b); this.dir = 3; }
Odd.prototype = Object.create(Base.prototype);
Odd.prototype.k = function () { return this.dir + this.z; };
function run(list) { var t = 0; for (var i = 0; i < list.length; i++) { var c = list[i]; t += c.k() + c.out() + c.dir; } return t; }
var list = [], s = 0;
for (var i = 0; i < 30; i++) list.push(i % 3 == 0 ? new Base(i, i + 1) : i % 3 == 1 ? new Eq(i, 2 * i) : new Sc(i, i - 1, 3));
for (var r = 0; r < 3000; r++) {
  if (r == 2000) list.push(new Odd(5, 6));
  if (r == 2500) list[4].dir = 1;
  s += run(list);
}
console.log(s);
