// classes: constructors, methods, static methods, inheritance, super calls,
// implicit derived constructors, new.target through super, instanceof
class P {
  constructor(x) { this.x = x; }
  get2() { return this.x * 2; }
  static make(v) { return new P(v); }
}
console.log(P.make(4).get2(), typeof P, new P(1) instanceof P);

class A { f() { return 1; } g(n) { return n + this.f(); } }
class B extends A { f() { return super.f() + 1; } }
class C extends B { constructor(k) { super(); this.k = k; } f() { return super.f() * 10 + this.k; } }
var b = new B(), c = new C(3);
console.log(b.f(), b.g(5), c.f(), c.g(1), c instanceof A, c instanceof B, b instanceof C);

class Point {
  constructor(x, y) { this.x = x; this.y = y; }
  add(o) { return new Point(this.x + o.x, this.y + o.y); }
  len2() { return this.x * this.x + this.y * this.y; }
}
var p = new Point(0, 0);
for (var i = 0; i < 1000; i++) p = p.add(new Point(1, 2));
console.log(p.x, p.y, p.len2());

class Base { constructor(a, b) { this.s = a + b; } }
class D1 extends Base { }
class D2 extends D1 { sum() { return this.s; } }
console.log(new D2(2, 3).sum(), new D1(1, 1).s);

class R { constructor() { return {r: 1}; } }
console.log(new R().r);

try { class X extends 3 { } } catch (e) { console.log(e instanceof TypeError); }
try { P(); } catch (e) { console.log(e instanceof TypeError); }

var counter = 0;
class Counted { constructor() { counter++; } }
for (var j = 0; j < 100; j++) new Counted();
console.log(counter);

// new.target, and class constructors called without new
function NT() { return new.target === NT; }
console.log(new NT() instanceof NT, NT());
class K { constructor() { this.nt = new.target === K; } }
class K2 extends K { }
console.log(new K().nt, new K2().nt);
try { Counted(); } catch (e) { console.log(e instanceof TypeError, counter); }
try { D1(1, 2); } catch (e) { console.log(e instanceof TypeError); }
class Nul extends null { }
console.log(typeof Nul);
function defaults(a = 1, ...r) { return a + r.length; }
console.log(defaults(), defaults(5, 6, 7));
