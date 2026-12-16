function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. Creation, uniqueness, typeof, description, toString, valueOf
var s1 = Symbol();
var s2 = Symbol();
var s3 = Symbol("foo");
var s4 = Symbol("foo");
var s5 = Symbol("");

assert(s1 !== s2, "unique empty symbols");
assert(s3 !== s4, "unique named symbols");
assert(s1 == s1 && s1 === s1, "self equality");
assert(s1 != s2 && s3 != s4, "loose inequality");
assert(typeof s1 === "symbol", "typeof symbol");
assert(Boolean(s1) === true, "Boolean(sym) true");
assert(s1 ? true : false, "truthy");
assert(s1.description === undefined, "empty description is undefined");
assert(s3.description === "foo", "named description");
assert(s5.description === "", "empty string description");
assert(s1.toString() === "Symbol()", "toString empty");
assert(s3.toString() === "Symbol(foo)", "toString named");
assert(String(s3) === "Symbol(foo)", "String(sym)");
assert(s3.valueOf() === s3, "valueOf");
assert(Object.prototype.toString.call(s3) === "[object Symbol]", "Object.prototype.toString");

// 2. Spec errors
assertThrows(function() { new Symbol(); }, "new Symbol()");
assertThrows(function() { return "" + s3; }, "implicit string concat");
assertThrows(function() { return +s3; }, "unary plus");
assertThrows(function() { return s3 + 1; }, "add number");

// 3. Global registry: Symbol.for / Symbol.keyFor
var g1 = Symbol.for("shared");
var g2 = Symbol.for("shared");
assert(g1 === g2, "Symbol.for returns same symbol");
assert(g1.description === "shared", "Symbol.for description");
assert(Symbol.keyFor(g1) === "shared", "Symbol.keyFor global");
assert(Symbol.keyFor(s3) === undefined, "Symbol.keyFor local is undefined");
assertThrows(function() { Symbol.keyFor("not a sym"); }, "Symbol.keyFor non-symbol");

// 4. Well-known symbols
assert(typeof Symbol.iterator === "symbol", "Symbol.iterator");
assert(typeof Symbol.toStringTag === "symbol", "Symbol.toStringTag");
assert(typeof Symbol.toPrimitive === "symbol", "Symbol.toPrimitive");
assert(Symbol.iterator.description === "Symbol.iterator", "Symbol.iterator.description");

// 5. Property keys on shaped & dict objects, arrays, classes
var obj = { a: 1, [s3]: 42, b: 2 };
obj[s4] = 99;
assert(obj[s3] === 42, "computed sym literal");
assert(obj[s4] === 99, "sym prop set/get");
assert(obj.a === 1 && obj.b === 2, "normal props intact");
assert(s3 in obj && s4 in obj, "in operator with sym");
assert(!(s1 in obj), "missing sym in operator");
assert(Object.hasOwn(obj, s3), "Object.hasOwn sym");
assert(obj.hasOwnProperty(s4), "hasOwnProperty sym");

// Object.keys / for..in / JSON.stringify exclude symbols
var ks = Object.keys(obj);
assert(ks.length === 2 && ks[0] === "a" && ks[1] === "b", "Object.keys excludes symbols");
var forInKeys = [];
for (var k in obj) forInKeys.push(k);
assert(forInKeys.length === 2 && forInKeys[0] === "a" && forInKeys[1] === "b", "for..in excludes symbols");
assert(JSON.stringify(obj) === '{"a":1,"b":2}', "JSON.stringify excludes sym props");
assert(JSON.stringify(s3) === undefined, "JSON.stringify(sym) === undefined");
assert(JSON.stringify([1, s3, 2]) === "[1,null,2]", "JSON.stringify([sym])");

// Object.getOwnPropertySymbols
var syms = Object.getOwnPropertySymbols(obj);
assert(syms.length === 2 && syms[0] === s3 && syms[1] === s4, "getOwnPropertySymbols");

// Object.assign & spread copy symbols
var dst = Object.assign({}, obj);
assert(dst[s3] === 42 && dst[s4] === 99 && dst.a === 1, "Object.assign copies symbols");
var spread = { ...obj };
assert(spread[s3] === 42 && spread[s4] === 99 && spread.b === 2, "object spread copies symbols");

// Delete symbol property
assert(delete obj[s3] === true, "delete sym prop");
assert(obj[s3] === undefined && !(s3 in obj), "deleted sym prop gone");
assert(obj[s4] === 99, "other sym prop preserved after delete");
var symsAfter = Object.getOwnPropertySymbols(obj);
assert(symsAfter.length === 1 && symsAfter[0] === s4, "getOwnPropertySymbols after delete");

// Dict-mode object (Object.create(null))
var dict = Object.create(null);
dict[s1] = "one";
dict[s2] = "two";
dict["x"] = 3;
assert(dict[s1] === "one" && dict[s2] === "two" && dict.x === 3, "dict sym props");
assert(Object.getOwnPropertySymbols(dict).length === 2, "dict getOwnPropertySymbols");

// Class computed symbol method + inheritance
class Box {
  constructor(v) { this.v = v; }
  [s1]() { return this.v * 2; }
  [Symbol.toPrimitive](hint) {
    return hint === "string" ? "Box(" + this.v + ")" : this.v;
  }
}
Box.prototype[Symbol.toStringTag] = "Box";
var b = new Box(21);
assert(b[s1]() === 42, "class computed sym method");
assert(Object.prototype.toString.call(b) === "[object Box]", "Symbol.toStringTag");
assert(+b === 21, "Symbol.toPrimitive number");
assert(String(b) === "Box(21)", "Symbol.toPrimitive string");

// Map & Set with symbol keys
var m = new Map();
m.set(s3, 100);
m.set(s4, 200);
assert(m.get(s3) === 100 && m.get(s4) === 200 && m.has(s3) && !m.has(s1), "Map with sym keys");
m.delete(s3);
assert(!m.has(s3) && m.has(s4), "Map delete sym key");

// GC stress with symbols & descriptions
var keep = {};
var keepSyms = [];
for (var i = 0; i < 200; i++) {
  var sym = Symbol("k" + i);
  keep[sym] = i;
  keepSyms.push(sym);
}
for (var j = 0; j < 20000; j++) {
  var tmp = { x: j, y: j + 1 };
  tmp[s1] = j;
}
for (var i = 0; i < 200; i++) {
  assert(keep[keepSyms[i]] === i, "GC preserved sym prop " + i);
  assert(keepSyms[i].description === "k" + i, "GC preserved sym desc " + i);
}

console.log("PASS symbol");
