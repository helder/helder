// new.target is undefined in every plain call, also one made while a constructor runs: from optimized
// code that calls the function directly (one callee, a few, fn.call, a method), through the fast
// entry (few parameters) and the standard one (more), from a constructor inlined into its caller, and
// through apply, Reflect.apply and a bound function; an arrow function sees its enclosing function's;
// a class constructor called without `new` throws

function Inner(x) { for (var j = 0; j < 50; j++) x += 0; this.x = x; }
function g() { for (var j = 0; j < 50; j++); return new.target === undefined; }
function g5(a, b, c, d, e) { for (var j = 0; j < 50; j++); return new.target === undefined && e === undefined; }
function h() { for (var j = 0; j < 50; j++); return new.target === undefined ? 1 : 0; }
function arrowIn() { var f = () => new.target; for (var j = 0; j < 50; j++); return f(); }
var o = { g: g, h: h };
var bound = g.bind(null);

function count(name, C, n) {
  var c = 0, last;
  for (var i = 0; i < n; i++) {
    last = new C(i);
    if (last.ok === true || last.ok === 1) c++;
  }
  console.log(name, c, n, last.ok);
}

// a plain call after the constructor made objects itself (new.target set and reset around those)
function Mono() { for (var i = 0; i < 4; i++) new Inner(i); this.ok = g(); }
count("mono", Mono, 3000);
function Mono5() { for (var i = 0; i < 4; i++) new Inner(i); this.ok = g5(1, 2); }
count("mono5", Mono5, 3000);
function First() { this.ok = g(); }
count("first", First, 3000);
// a few callees at one site
var fs = [g, h, function () { return new.target === undefined; }];
function Poly(i) { this.ok = fs[i % 3](); }
count("poly", Poly, 3000);
// fn.call, a method, apply, Reflect.apply, a bound function
function ViaCall() { this.ok = g.call(this); }
count("call", ViaCall, 3000);
function ViaMethod() { this.ok = o.g() && o.h() === 1; }
count("method", ViaMethod, 3000);
function ViaApply() { this.ok = g.apply(this, [1, 2]); }
count("apply", ViaApply, 3000);
function ViaReflect() { this.ok = Reflect.apply(g, this, []); }
count("reflect", ViaReflect, 3000);
function ViaBound() { this.ok = bound(); }
count("bound", ViaBound, 3000);
// an arrow function: its enclosing function's new.target
function ViaArrow() { this.ok = arrowIn() === undefined && (() => new.target)() === ViaArrow; }
count("arrow", ViaArrow, 3000);
// a small constructor (inlined into the loop below) that calls g
function Small(i) { this.v = i; this.ok = g(); }
function smalls(n) { var c = 0; for (var i = 0; i < n; i++) if (new Small(i).ok) c++; return c; }
console.log("inlined", smalls(3000));
// a constructor's plain call from a plain function's loop (on-stack replaced)
function plainLoop(n) { var c = 0; for (var i = 0; i < n; i++) { new Inner(i); if (g()) c++; } return c; }
console.log("loop", plainLoop(20000));
// new.target itself in constructors, through new, Reflect.construct and super
function Seen() { this.nt = new.target; this.ok = g(); }
function Other() {}
function seen(n) {
  var c = 0;
  for (var i = 0; i < n; i++) {
    var a = new Seen(), b = Reflect.construct(Seen, [], Other);
    if (a.nt === Seen && b.nt === Other && a.ok && b.ok) c++;
  }
  return c;
}
console.log("seen", seen(3000));
class Base { constructor() { this.nt = new.target; this.ok = g(); } }
class Derived extends Base { constructor() { super(); this.ok2 = h(); } }
function derived(n) {
  var c = 0;
  for (var i = 0; i < n; i++) { var d = new Derived(); if (d.nt === Derived && d.ok && d.ok2 === 1) c++; }
  return c;
}
console.log("super", derived(3000));
// a class constructor called without new, from a site that called a plain function before
function callIt(f) { return f(); }
function plain() { return 7; }
for (var i = 0; i < 3000; i++) callIt(plain);
function Klass() { this.ok = callIt(Base); }
var thrown = 0;
for (var i = 0; i < 3000; i++) {
  try { new Klass(); } catch (e) { if (e instanceof TypeError) thrown++; }
}
console.log("class", thrown);
