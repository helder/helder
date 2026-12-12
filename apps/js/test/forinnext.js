// for_in_next in compiled code: keys of an object that keeps its shape, and the loop left to Haxe where it changes:
// a key deleted, one added, a value changed, a dictionary, a proxy, an array, nested loops, an early break
"use strict";
function keys(o) { let s = ""; for (const k in o) s += k; return s; }
function deleting(o) { let s = ""; for (const k in o) { s += k; if (k === "a") delete o.c; } return s; }
function adding(o) { let s = ""; for (const k in o) { s += k; if (k === "a") o.z = 1; } return s; }
function setting(o) { let n = 0; for (const k in o) { o[k] = n++; } return JSON.stringify(o); }
function nested(o) { let s = ""; for (const a in o) for (const b in o) s += a + b; return s; }
function early(o) { for (const k in o) if (k === "b") return k; return "-"; }
function count(o) { let n = 0; for (const k in o) n += k.length; return n; }
let out = 0, log = [];
const dict = {};
for (let i = 0; i < 40; i++) dict["k" + i] = i;
delete dict.k3;
const proxy = new Proxy({ p: 1, q: 2 }, { ownKeys(t) { return ["q", "p"]; } });
for (let i = 0; i < 5000; i++) {
  out += keys({ a: 1, b: 2, c: i }).length + count({ x: 1, yy: 2, zzz: 3 }) + early({ a: 1, b: 2 }).length;
  out += deleting({ a: 1, b: 2, c: 3, d: 4 }).length + adding({ a: 1, b: 2 }).length;
  out += setting({ a: "x", b: "y" }).length + nested({ a: 1, b: 2 }).length;
  if (i % 1000 === 0) {
    log.push(keys(dict).length, keys(proxy), keys([5, 6, 7]), keys("str"), keys(Object.create({ up: 1, b: 2 })), keys(null));
    log.push(deleting({ a: 1, b: 2, c: 3 }), adding({ a: 1 }), early({}), keys({ 2: 1, 1: 1, x: 1 }));
  }
}
console.log(out, log.join("|"));
