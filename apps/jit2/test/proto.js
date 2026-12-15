function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. Object.setPrototypeOf / getPrototypeOf
var base = { greet() { return "hi " + this.name; }, tag: 1 };
var o = { name: "world" };
assert(Object.getPrototypeOf(o) === Object.prototype, "default proto");
assert(Object.setPrototypeOf(o, base) === o, "setPrototypeOf returns obj");
assert(Object.getPrototypeOf(o) === base, "updated proto");
assert(o.greet() === "hi world" && o.tag === 1, "inherited props");
assert(o.__proto__ === base, "__proto__ getter");

// 2. __proto__ setter + literal { __proto__: p }
var base2 = { tag: 2, extra: 42 };
o.__proto__ = base2;
assert(Object.getPrototypeOf(o) === base2 && o.tag === 2 && o.extra === 42, "__proto__ setter");
var lit = { __proto__: base2, own: 7 };
assert(Object.getPrototypeOf(lit) === base2 && lit.extra === 42 && lit.own === 7, "literal __proto__");

// 3. Object.setPrototypeOf to null & Object.create(null).__proto__
var np = Object.create(null);
assert(Object.getPrototypeOf(np) === null, "null proto");
np.__proto__ = 123;
assert(np.__proto__ === 123 && Object.getPrototypeOf(np) === null, "null-proto __proto__ is own data prop");

// 4. Cycle detection & non-extensible error
var a = {}, b = {};
Object.setPrototypeOf(a, b);
assertThrows(function() { Object.setPrototypeOf(b, a); }, "cyclic setPrototypeOf");
assertThrows(function() { b.__proto__ = a; }, "cyclic __proto__");
var ne = Object.preventExtensions({});
assertThrows(function() { Object.setPrototypeOf(ne, base); }, "non-extensible setPrototypeOf");
assertThrows(function() { Object.setPrototypeOf({}, 42); }, "non-object proto");

// 5. Array & Function prototypes
var arr = [1, 2, 3];
var arrSub = Object.create(Array.prototype);
arrSub.sum = function() { return this[0] + this[1] + this[2]; };
Object.setPrototypeOf(arr, arrSub);
assert(Object.getPrototypeOf(arr) === arrSub && arr.sum() === 6, "array setPrototypeOf");

function fn1() {}
assert(Object.getPrototypeOf(fn1) === Function.prototype, "fn default proto");
var fnBase = { secret: 99 };
Object.setPrototypeOf(fn1, fnBase);
assert(Object.getPrototypeOf(fn1) === fnBase && fn1.secret === 99, "fn setPrototypeOf");

// 6. Hot JIT loop soundness when prototype changes mid-flight!
function readTag(x) { return x.tag; }
var pA = { tag: 10 }, pB = { tag: 20 };
var inst = Object.create(pA);
inst.k = 1;
var s = 0;
for (var i = 0; i < 1000; i++) s += readTag(inst);
assert(s === 10000, "hot loop before setPrototypeOf");
Object.setPrototypeOf(inst, pB);
s = 0;
for (var i = 0; i < 1000; i++) s += readTag(inst);
assert(s === 20000, "hot loop after setPrototypeOf");

console.log("PASS proto");
