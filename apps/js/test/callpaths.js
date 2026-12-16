// Calls the optimized code makes on its own: missing arguments are undefined (fast and megamorphic
// entries), fn.call's this, new.target after an inner `new`, a forwarding constructor (Class.create)
// that follows its prototype's initialize, locals of a standard-entry callee

// (its loop runs long enough per call that it is called, not inlined)
function two(a, b) {
  for (var j = 0; j < 400; j++) a += j;
  return b === undefined ? "u" : b === null ? "n" : typeof b;
}
function second(a, b) {
  for (var j = 0; j < 400; j++) a += j;
  return b;
}
function missing(n) {
  var s = "";
  for (var i = 0; i < n; i++) s = two(i) + two(i, null) + two(i, i);
  return s;
}
console.log(missing(5000));
function missing2(n) {
  var s = "";
  for (var i = 0; i < n; i++) s = "" + second(i);
  return s;
}
console.log(missing2(5000), missing2(5000));

// a megamorphic site: many callees, none given its arguments, after a site that gives them
var fns = [];
for (var k = 0; k < 8; k++) fns.push(new Function("a", "b", "return '' + a + b + " + k + ";"));
function mega(n) {
  var s = "", t = "";
  for (var i = 0; i < n; i++) {
    var f = fns[i & 7], g = fns[(i + 3) & 7];
    t = g(i, i + 1);
    s = f();
  }
  return s + t;
}
console.log(mega(20000));

// fn.call(this, ...): this is the first argument
function getV(a) { return this.v + a; }
function getW(a, b) { return this.v * a + (b === undefined ? 100 : b); }
function viaCall(n) {
  var t = 0, o = { v: 3 };
  var fs = [getV, getW];
  for (var i = 0; i < n; i++) t += fs[i & 1].call(o, i & 3);
  return t;
}
console.log(viaCall(20000));

// new.target seen after an inner `new`
function Inner(x) {
  for (var j = 0; j < 400; j++) x += 0;
  this.x = x;
}
function Outer(y) {
  for (var j = 0; j < 400; j++) y += 0;
  var inner = new Inner(y);
  this.ok = new.target === Outer;
  this.v = inner.x;
}
function outers(n) {
  var c = 0;
  for (var i = 0; i < n; i++) { var o = new Outer(i); if (o.ok && o.v === i) c++; }
  return c;
}
console.log(outers(20000));

// Class.create: the constructor forwards to this.initialize
var Class = { create: function () { return function () { this.initialize.apply(this, arguments); }; } };
var P = Class.create();
P.prototype = {
  initialize: function (x) {
    for (var j = 0; j < 400; j++) x += 0;
    this.x = x;
  },
  get: function () { return this.x; }
};
function oneP(i) { return new P(i); }
function makeP(n) {
  var t = 0;
  for (var i = 0; i < n; i++) t += oneP(i).x;
  return t;
}
var r1 = makeP(20000);
P.prototype.initialize = function (x) { this.x = -x; };
console.log(r1, makeP(20000));

// a plain call after an inner `new` sees no new.target
function plain() {
  for (var j = 0; j < 400; j++);
  return new.target === undefined;
}
function newThenPlain(n) {
  var c = 0;
  for (var i = 0; i < n; i++) { var o = new Inner(i); if (plain() && o.x === i) c++; }
  return c;
}
console.log(newThenPlain(20000));

// a callee of more than four arguments (standard entry): its locals start undefined
function five(a, b, c, d, e) {
  var t, u;
  if (a < 0) { t = 1; u = 2; }
  return (t === undefined ? "u" : "d") + (u === undefined ? "u" : "d") + (a + b + c + d + e);
}
function fives(n) {
  var s = "";
  for (var i = 0; i < n; i++) s = five(i, 1, 2, 3, 4) + five(i, 1);
  return s;
}
console.log(fives(20000));
