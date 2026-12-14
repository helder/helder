// Object.prototype's properties (ECMA-262 20.1.3): toString, valueOf,
// constructor and the others, not enumerable; and what stringifies through them
const ts = Object.prototype.toString;
function show(label, f) {
  try { console.log(label, f()); } catch (e) { console.log(label, "threw", e instanceof TypeError ? "TypeError" : String(e)); }
}
show("in", () => ["toString", "valueOf", "constructor", "hasOwnProperty", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString"].map((k) => k in {}).join());
show("typeof", () => typeof ({}).toString + " " + typeof ({}).valueOf);
show("ctor", () => ({}).constructor === Object && Object.prototype.constructor === Object && [].constructor === Array);
show("String({})", () => String({}));
show("concat", () => "" + {} + "|" + ({} + 1));
show("template", () => `${{}}|${[1, [2, 3]]}|${[null, undefined, 4]}`);
show("arr", () => String([1, 2, [3, [4, {}]]]));
show("join objs", () => [{}, [5], "x"].join("-"));
show("fn", () => String(function f(a) { return a + 1; }));
show("arrow", () => String((x) => x * 2));
show("class src", () => { class A { m() { return 1; } } return String(A); });
show("native fn", () => String(Math.max).indexOf("[native code]") > 0);
show("err", () => String(new TypeError("bad")) + "|" + String(new Error("m")) + "|" + String(new Error()));
show("err props", () => { const e = new RangeError("r"); e.name = "Custom"; return String(e); });
show("err empty name", () => { const e = new Error("only"); e.name = ""; return String(e); });
show("ts prims", () => [undefined, null, 1, 1.5, "s", true, false].map((v) => ts.call(v)).join());
show("ts objs", () => [{}, [], function () {}, () => 1, new Error("x"), new RangeError("y"), Math, JSON].map((v) => ts.call(v)).join());
show("ts err props", () => { const e = new Error("x"); e.a = 1; e.b = 2; e.c = 3; return ts.call(e); });
show("ts not err", () => ts.call(Object.create(Error.prototype)) + ts.call(Error.prototype));
show("ts inherit tag", () => ts.call(Object.create(Math)));
show("ts class", () => { class A {} class B extends A {} return ts.call(new B()) + String(new B()); });
show("valueOf", () => { const o = {}; return o.valueOf() === o && [].valueOf() !== null; });
show("valueOf undef", () => Object.prototype.valueOf.call(undefined));
show("num valueOf", () => (5).valueOf() + (2.5).valueOf());
show("str", () => "abc".toString() + "def".valueOf() + "x".toLocaleString());
show("str bad this", () => String.prototype.toString.call(5));
show("override", () => { const o = { toString() { return "T"; } }; return "" + o + String(o) + `${o}`; });
show("valueOf first", () => { const o = { valueOf() { return 7; }, toString() { return "s"; } }; return (o * 2) + "|" + (o + "") + "|" + String(o); });
show("plus", () => 1 + {});
show("unary", () => +{});
show("null proto", () => String(Object.create(null)));
show("null proto in", () => "toString" in Object.create(null));
show("no prim", () => { const o = { toString() { return {}; }, valueOf() { return {}; } }; return "" + o; });
show("keys", () => Object.keys({ a: 1, b: 2 }).join());
show("forin", () => { const r = []; for (const k in { a: 1, b: 2 }) r.push(k); return r.join(); });
show("forin arr", () => { const r = []; for (const k in [7, 8]) r.push(k); return r.join(); });
show("forin class", () => { class A { constructor() { this.x = 1; } m() {} } const r = []; for (const k in new A()) r.push(k); return r.join(); });
show("hasOwn", () => [({ a: 1 }).hasOwnProperty("a"), ({}).hasOwnProperty("toString"), Object.prototype.hasOwnProperty("toString")].join());
show("hasOwn key throws", () => ({}).hasOwnProperty({ toString() { throw new RangeError("k"); } }));
show("isProto", () => [Object.prototype.isPrototypeOf({}), Array.prototype.isPrototypeOf([]), Array.prototype.isPrototypeOf({}), Object.prototype.isPrototypeOf(1), Object.prototype.isPrototypeOf(Object.create(null))].join());
show("isProto null this", () => Object.prototype.isPrototypeOf.call(null, 1));
show("isProto null this obj", () => Object.prototype.isPrototypeOf.call(null, {}));
show("propEnum", () => [({ a: 1 }).propertyIsEnumerable("a"), ({}).propertyIsEnumerable("toString"), Object.prototype.propertyIsEnumerable("toString"), [1].propertyIsEnumerable(0), [1].propertyIsEnumerable("length"), [1].propertyIsEnumerable(1)].join());
show("propEnum str", () => [Object.prototype.propertyIsEnumerable.call("ab", "1"), Object.prototype.propertyIsEnumerable.call("ab", "length"), Object.prototype.propertyIsEnumerable.call(5, "x")].join());
show("toLocale", () => ({}).toLocaleString() + ({ toString() { return "L"; } }).toLocaleString());
show("toLocale undef", () => Object.prototype.toLocaleString.call(undefined));
show("json", () => JSON.stringify({ a: [1, { b: 2 }] }));
// compiled: the same in hot loops
let s = 0, t = "";
const objs = [{}, { toString() { return "o"; } }, [1, 2], new Error("e")];
for (let i = 0; i < 3000; i++) {
  const o = objs[i & 3];
  if ("toString" in o) s++;
  if (o.constructor === Object) s += 2;
  t = "" + o;
  if (i % 1000 === 3) console.log("loop", i, t, ts.call(o), o.toString === Object.prototype.toString);
}
console.log("sum", s, t);
