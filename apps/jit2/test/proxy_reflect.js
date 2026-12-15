function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. Proxy get / set / has / deleteProperty / ownKeys / getPrototypeOf / setPrototypeOf
var target = { a: 1, b: 2 };
var log = [];
var p = new Proxy(target, {
  get(t, k, r) {
    log.push("get:" + String(k));
    return k in t ? t[k] * 10 : -1;
  },
  set(t, k, v, r) {
    log.push("set:" + String(k) + "=" + v);
    t[k] = v + 1;
    return true;
  },
  has(t, k) {
    log.push("has:" + String(k));
    return k === "secret" || (k in t);
  },
  deleteProperty(t, k) {
    log.push("del:" + String(k));
    delete t[k];
    return true;
  },
  ownKeys(t) {
    return ["a", "extra"];
  }
});

assert(p.a === 10 && p.missing === -1, "proxy get trap");
p.c = 5;
assert(target.c === 6 && p.c === 60, "proxy set trap");
assert(("secret" in p) && ("a" in p) && !("nope" in p), "proxy has trap");
assert(delete p.b === true && !("b" in target), "proxy deleteProperty trap");
assert(Reflect.ownKeys(p).join(",") === "a,extra", "proxy ownKeys trap");

// 2. Callable & constructible Proxy (apply & construct traps)
function Adder(x, y) { this.sum = x + y; }
var fnProxy = new Proxy(Adder, {
  apply(t, thisArg, args) { return args[0] + args[1] + 100; },
  construct(t, args, nt) { return { constructed: args[0] * args[1] }; }
});
assert(typeof fnProxy === "function", "typeof callable proxy");
assert(fnProxy(3, 4) === 107, "proxy apply trap");
var inst = new fnProxy(6, 7);
assert(inst.constructed === 42, "proxy construct trap");

// 3. Proxy.revocable
var rev = Proxy.revocable({ x: 9 }, {});
assert(rev.proxy.x === 9, "revocable proxy before revoke");
rev.revoke();
assertThrows(function() { return rev.proxy.x; }, "revoked proxy get throws");
assertThrows(function() { rev.proxy.x = 1; }, "revoked proxy set throws");
assertThrows(function() { return "x" in rev.proxy; }, "revoked proxy has throws");

// 4. Reflect methods
var o = { x: 10, y: 20 };
var sym = Symbol("s");
o[sym] = 30;
assert(Reflect.get(o, "x") === 10 && Reflect.get(o, sym) === 30, "Reflect.get");
assert(Reflect.set(o, "z", 40) === true && o.z === 40, "Reflect.set");
assert(Reflect.has(o, "z") === true && Reflect.has(o, "nope") === false, "Reflect.has");
assert(Reflect.deleteProperty(o, "y") === true && !("y" in o), "Reflect.deleteProperty");
var keys = Reflect.ownKeys(o);
assert(keys.length === 3 && keys[0] === "x" && keys[1] === "z" && keys[2] === sym, "Reflect.ownKeys");
assert(Reflect.getPrototypeOf(o) === Object.prototype, "Reflect.getPrototypeOf");
var proto = { inherited: 77 };
assert(Reflect.setPrototypeOf(o, proto) === true && o.inherited === 77, "Reflect.setPrototypeOf");
assert(Reflect.defineProperty(o, "ro", { value: 5, writable: false, configurable: false }) === true, "Reflect.defineProperty");
assert(Reflect.getOwnPropertyDescriptor(o, "ro").value === 5, "Reflect.getOwnPropertyDescriptor");
assert(Reflect.isExtensible(o) === true, "Reflect.isExtensible");
assert(Reflect.preventExtensions(o) === true && Reflect.isExtensible(o) === false, "Reflect.preventExtensions");
assert(Reflect.apply(function(a, b) { return this.k + a + b; }, { k: 10 }, [3, 4]) === 17, "Reflect.apply");
var built = Reflect.construct(Adder, [8, 9]);
assert(built.sum === 17 && built instanceof Adder, "Reflect.construct");

console.log("PASS proxy_reflect");
