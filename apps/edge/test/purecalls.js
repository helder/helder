// hasOwnProperty, hasOwnProperty.call and a Map's get called straight from compiled code, and what they leave to the
// call: another get or hasOwnProperty, a bound or replaced one, a proxy, an array, a WeakMap, a number value, a symbol
"use strict";
const has = Object.prototype.hasOwnProperty;
function viaCall(o, k) { return has.call(o, k); }
function viaMethod(o, k) { return o.hasOwnProperty(k); }
function get(m, k) { return m.get(k); }
const map = new Map([["a", "A"], ["b", null], ["n", 7], ["u", undefined], ["o", { x: 1 }]]);
const weak = new WeakMap();
const key = {};
weak.set(key, "w");
const cache = { get(k) { return "own " + k; } };
class Sub extends Map { get(k) { return "sub " + super.get(k); } }
const sub = new Sub([["a", 1]]);
const proxy = new Proxy({ p: 1 }, { getOwnPropertyDescriptor(t, k) { return k === "q" ? { value: 1, configurable: true } : Reflect.getOwnPropertyDescriptor(t, k); } });
const shadow = { hasOwnProperty() { return "mine"; } };
const sym = Symbol("s");
const withSym = { [sym]: 1 };
const getter = { get g() { throw new Error("no"); } };
let n = 0;
const log = [];
for (let i = 0; i < 6000; i++) {
  const o = { a: 1, b: undefined };
  n += viaCall(o, "a") + viaCall(o, "b") + viaCall(o, "c") + viaMethod(o, "a") + viaMethod(o, "z");
  n += (get(map, "a") === "A") + (get(map, "b") === null) + (get(map, "x") === undefined) + get(map, "n");
  if (i % 1000 === 0) {
    log.push(viaCall(proxy, "q"), viaCall([1, 2], "0"), viaCall([1, 2], "length"), viaCall("str", "0"), viaCall(withSym, sym));
    log.push(viaCall(getter, "g"), viaMethod(shadow, "a"), viaMethod([5], 0), viaMethod(map, "size"));
    log.push(get(weak, key), get(cache, "k"), get(sub, "a"), get(map, "u"), get(map, "o").x, get(map, 1));
    try { viaCall(null, "a"); } catch (e) { log.push(e.constructor.name); }
    try { get({}, "a"); } catch (e) { log.push(e.constructor.name); }
  }
}
const saved = Map.prototype.get;
Map.prototype.get = function (k) { return "patched " + k; };
log.push(get(map, "a"));
Map.prototype.get = saved;
const savedHas = Object.prototype.hasOwnProperty;
Object.prototype.hasOwnProperty = function () { return "patched"; };
log.push(viaMethod({ a: 1 }, "a"), viaCall({ a: 1 }, "a"));
Object.prototype.hasOwnProperty = savedHas;
log.push(viaMethod({ a: 1 }, "a"), get(map, "a"));
console.log(n, log.join("|"));
