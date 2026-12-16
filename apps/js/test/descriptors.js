function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. Object literal getters & setters + computed symbol getter/setter
var sym = Symbol("val");
var log = [];
var obj = {
  _x: 10,
  get x() { log.push("get"); return this._x * 2; },
  set x(v) { log.push("set:" + v); this._x = v; },
  get [sym]() { return this._x + 1; },
  set [sym](v) { this._x = v - 1; }
};
assert(obj.x === 20, "literal getter");
obj.x = 25;
assert(obj.x === 50, "literal setter + getter");
assert(log.join(",") === "get,set:25,get", "getter/setter call order");
assert(obj[sym] === 26, "computed sym getter");
obj[sym] = 100;
assert(obj._x === 99 && obj[sym] === 100, "computed sym setter");
assert("x" in obj && Object.hasOwn(obj, "x"), "getter prop exists");
assert(Object.keys(obj).join(",") === "_x,x", "literal getter is enumerable");

// Object.assign & spread invoke enumerable getters
var assigned = Object.assign({}, obj);
assert(assigned.x === 198 && assigned[sym] === 100, "Object.assign invokes getters");
var spread = { ...obj };
assert(spread.x === 198 && spread[sym] === 100, "spread invokes getters");

// 2. Class getters/setters + prototype inheritance + receiver `this`
class Rect {
  constructor(w, h) { this.w = w; this.h = h; }
  get area() { return this.w * this.h; }
  set scale(k) { this.w *= k; this.h *= k; }
}
class Square extends Rect {
  constructor(s) { super(s, s); }
}
var r1 = new Rect(3, 4);
var r2 = new Rect(5, 6);
var sq = new Square(7);
assert(r1.area === 12 && r2.area === 30 && sq.area === 49, "class prototype getter with receiver this");
sq.scale = 2;
assert(sq.w === 14 && sq.h === 14 && sq.area === 196, "class prototype setter with receiver this");
assert(Object.keys(Rect.prototype).length === 0, "class getters/setters are non-enumerable");

// Hot loop over prototype getter & setter (tests JIT PropIC soundness!)
function sumAreas(arr) {
  var s = 0;
  for (var i = 0; i < arr.length; i++) s += arr[i].area;
  return s;
}
var rects = [new Rect(1, 2), new Rect(3, 4), new Square(5)];
var total = 0;
for (var i = 0; i < 500; i++) total += sumAreas(rects);
assert(total === 500 * (2 + 12 + 25), "hot loop prototype getter: " + total);

// 3. Object.defineProperty / getOwnPropertyDescriptor / getOwnPropertyNames
var target = { a: 1 };
Object.defineProperty(target, "ro", { value: 42, writable: false, enumerable: true, configurable: false });
Object.defineProperty(target, "hidden", { value: 99, writable: true, enumerable: false, configurable: true });
assert(target.ro === 42, "defineProperty value");
target.ro = 123;
assert(target.ro === 42, "non-writable ignores assignment");
assert(delete target.ro === false && target.ro === 42, "non-configurable refuses delete");
assert(Object.keys(target).join(",") === "a,ro", "enumerable filter");
assert(Object.getOwnPropertyNames(target).join(",") === "a,ro,hidden", "getOwnPropertyNames includes non-enum");

var dRo = Object.getOwnPropertyDescriptor(target, "ro");
assert(dRo.value === 42 && dRo.writable === false && dRo.enumerable === true && dRo.configurable === false, "getOwnPropertyDescriptor data");
var dX = Object.getOwnPropertyDescriptor(obj, "x");
assert(typeof dX.get === "function" && typeof dX.set === "function" && dX.enumerable === true && dX.configurable === true, "getOwnPropertyDescriptor accessor");

assertThrows(function() {
  Object.defineProperty(target, "ro", { value: 100 });
}, "redefine non-configurable non-writable value");
assertThrows(function() {
  Object.defineProperty(target, "bad", { value: 1, get: function() {} });
}, "mixed data + accessor descriptor");

// Object.defineProperties + getOwnPropertyDescriptors
var multi = {};
Object.defineProperties(multi, {
  p: { value: 7, enumerable: true, writable: true, configurable: true },
  q: { get: function() { return this.p * 3; }, enumerable: true, configurable: true }
});
assert(multi.p === 7 && multi.q === 21, "Object.defineProperties");
var descs = Object.getOwnPropertyDescriptors(multi);
assert(descs.p.value === 7 && typeof descs.q.get === "function", "Object.getOwnPropertyDescriptors");

// 4. Object.freeze / seal / preventExtensions
var fz = Object.freeze({ a: 1, b: 2 });
assert(Object.isFrozen(fz) && Object.isSealed(fz) && !Object.isExtensible(fz), "isFrozen/isSealed/!isExtensible");
fz.a = 99;
fz.c = 3;
assert(delete fz.a === false, "delete on frozen");
assert(fz.a === 1 && fz.c === undefined, "frozen object immutable");

var sl = Object.seal({ a: 1 });
assert(Object.isSealed(sl) && !Object.isFrozen(sl) && !Object.isExtensible(sl), "isSealed");
sl.a = 5;
sl.b = 6;
assert(delete sl.a === false, "delete on sealed");
assert(sl.a === 5 && sl.b === undefined, "sealed allows write, blocks add/delete");

var ne = Object.preventExtensions({ a: 1 });
assert(!Object.isExtensible(ne) && !Object.isSealed(ne), "preventExtensions");
ne.b = 2;
assert(ne.b === undefined, "non-extensible blocks add");
assert(delete ne.a === true && ne.a === undefined, "non-extensible allows delete");

console.log("PASS descriptors");
