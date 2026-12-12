// for-in, keyed reads and hasOwnProperty.call in compiled code, from direct calls and own Frames
"use strict";
const has = Object.prototype.hasOwnProperty;
function walk(props) {
  let s = "";
  for (const k in props) if (has.call(props, k)) { const v = props[k]; s += k + "=" + v + ";"; }
  return s;
}
function outer(p) { return walk(p).length; }
function del(o) {
  let s = "";
  for (const k in o) { s += k; if (k === "a") delete o.b; }
  return s;
}
const getter = { x: 1, get y() { return "g"; } };
const proxy = new Proxy({ p: 1, q: 2 }, { get(t, k) { return k === "p" ? 7 : t[k]; } });
const inherited = Object.create({ up: 5 }); inherited.own = 1;
let out = 0, str = "";
for (let i = 0; i < 3000; i++) {
  out += outer({ className: i & 1 ? "odd" : "even", id: i, title: "t" });
  if (i % 500 === 0) {
    str += walk(getter) + walk(proxy) + walk(inherited) + del({ a: 1, b: 2, c: 3 });
    const fake = { hasOwnProperty() { return true; } };
    str += walk(fake);
  }
}
console.log(out, str);
