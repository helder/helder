// Shape checks the optimizing tier keeps across calls (shapes no object has left yet) and checks it drops for
// constant objects: an object leaving such a shape after warm-up, from a callee, in the middle of a loop or
// between two compiled runs, must still be seen.
var out = [];

// A callee turns the object into a dictionary (delete) between two reads of it.
function P(x, y) { this.x = x; this.y = y; }
var hook = function (o) { return 0; };
function readAround(o) { var a = o.x; var h = hook(o); return a + o.y + h; }
function runRead(n) { var s = 0; for (var i = 0; i < n; i++) s += readAround(new P(i, 2)); return s; }
out.push(runRead(20000));
hook = function (o) { delete o.x; return 1; };
out.push(runRead(20000));
hook = function (o) { Object.defineProperty(o, "y", { get: function () { return 100; } }); return 0; };
out.push(runRead(2000));

// The same in the middle of a hot loop over one object, and a store after the call.
function Q() { this.a = 1; this.b = 2; this.c = 3; }
var poke = function (q, i) { };
function loopOn(q, n) {
  var s = 0;
  for (var i = 0; i < n; i++) { s += q.a + q.c; poke(q, i); q.b = i; s += q.c; }
  return s + q.b;
}
var q1 = new Q();
out.push(loopOn(q1, 30000));
poke = function (q, i) { if (i === 12345) { delete q.a; q.c = 7; } };
out.push(loopOn(new Q(), 30000));
poke = function (q, i) { if (i === 777) q.extra = i; };
out.push(loopOn(new Q(), 30000));
out.push(JSON.stringify(q1));

// Polymorphic receivers: two stable shapes, one of them later left.
function R1() { this.v = 1; this.w = 10; }
function R2() { this.u = 0; this.v = 2; this.w = 20; }
var side = function (r) { };
function poly(r) { var t = r.v; side(r); return t + r.w + r.v; }
function runPoly(n) { var s = 0; for (var i = 0; i < n; i++) s += poly((i & 1) ? new R1() : new R2()); return s; }
out.push(runPoly(20000));
side = function (r) { if (r.u === 0) { delete r.u; r.w = 5; } };
out.push(runPoly(20000));

// A global constant object read in a hot function, then changed in shape (dictionary, accessor) after warm-up.
var CFG = { k: 3, m: 4 };
function useCfg(n) { var s = 0; for (var i = 0; i < n; i++) s += CFG.k * CFG.m + (i & 1); return s; }
out.push(useCfg(30000));
delete CFG.m; CFG.m = 5;
out.push(useCfg(30000));
Object.defineProperty(CFG, "k", { get: function () { return 9; } });
out.push(useCfg(30000));

// A constant object that gains a property (a new shape from the assumed one), read before and after.
var LIM = { lo: 1, hi: 50 };
function clampAll(n) { var s = 0; for (var i = 0; i < n; i++) { var v = i % 70; s += v < LIM.lo ? LIM.lo : (v > LIM.hi ? LIM.hi : v); } return s; }
out.push(clampAll(40000));
LIM.mid = 25;
LIM.hi = 60;
out.push(clampAll(40000));

// A callee freezes the object, makes a property read-only or changes its prototype between a read and a store.
function F(x, y) { this.x = x; this.y = y; }
var fhook = function (o) { return 0; };
function fstore(o) { var a = o.x; fhook(o); o.y = a + 1; return o.y + o.x; }
function runF(n) { var s = 0; for (var i = 0; i < n; i++) s += fstore(new F(i, 2)); return s; }
out.push(runF(20000));
fhook = function (o) { Object.freeze(o); };
out.push(runF(20000));
fhook = function (o) { Object.defineProperty(o, "y", { writable: false }); };
out.push(runF(20000));
fhook = function (o) { Object.setPrototypeOf(o, { z: 1 }); o.x = 5; };
out.push(runF(20000));

console.log(out.join(" "));
