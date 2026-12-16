// [[Construct]]: the prototype read where it changes, constructors returning objects
function V(x) { this.x = x; }
function mk(n) { var s = 0; for (var i = 0; i < n; i++) s += new V(i).x; return s; }
console.log(mk(10));
V.prototype.get = function () { return this.x * 2; };
console.log(new V(4).get());
V.prototype = {get: function () { return -this.x; }};
console.log(new V(4).get(), mk(3));
function R() { this.a = 1; return {b: 2}; }
function S() { this.a = 1; return 5; }
var r = new R(), s = new S();
console.log(r.a, r.b, s.a);
function W() {}
W.prototype = 3;
Object.prototype.zz = 9;
console.log(typeof new W(), new W().zz);
