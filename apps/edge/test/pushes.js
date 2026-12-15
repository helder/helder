// arr.push(...) in compiled code: one or several values, references or numbers, into room in the storage, and every
// case it is left to the call: no room, holes, a length made read-only, a frozen array, a rope, an own or changed push,
// an index setter on Array.prototype
"use strict";
function emit(target, name, value) {
  target.push(" ", name, '="', value + "", '"');
}
function one(target, v) { return target.push(v); }
function many(target, a, b, c) { return target.push(a, b, c); }
function nested(target, s) { target.push(s.toUpperCase()); return target.length; }
let total = 0, log = [];
for (let i = 0; i < 4000; i++) {
  const t = [];
  for (let k = 0; k < 20; k++) emit(t, "k" + k, i + k);
  total += t.join("").length;
  const n = [];
  for (let k = 0; k < 30; k++) total += one(n, k * 0.5);
  total += many(n, 1, 2, 3) + n[n.length - 1];
  const m = [1.5];
  total += one(m, "s") + m.length;
  const r = [];
  let rope = "a";
  for (let k = 0; k < 12; k++) { rope += k; total += one(r, rope); }
  total += r[11].length;
  const objs = [];
  for (let k = 0; k < 10; k++) total += nested(objs, "x" + k);
  if (i % 500 === 0) {
    const holes = [1, , 3];
    holes.length = 6;
    one(holes, "h");
    const locked = ["a"];
    Object.defineProperty(locked, "length", { writable: false });
    try { one(locked, "b"); } catch (e) { log.push("locked " + e.constructor.name); }
    const frozen = Object.freeze(["a"]);
    try { one(frozen, "b"); } catch (e) { log.push("frozen " + e.constructor.name); }
    const own = ["a"];
    own.push = function (v) { log.push("own " + v); return 99; };
    log.push(one(own, "z"));
    class Sub extends Array {}
    const sub = new Sub();
    one(sub, "q");
    log.push(holes.length + ":" + holes[6] + " " + sub.length + (sub instanceof Sub));
    log.push(many([], "p", 2, null) + " " + one([undefined], undefined));
  }
}
const saved = Array.prototype.push;
let calls = 0;
Array.prototype.push = function (...xs) { calls++; return saved.apply(this, xs); };
total += one([], 1) + many([], "a", "b", "c");
Array.prototype.push = saved;
log.push("proto push " + calls);
Object.defineProperty(Array.prototype, "3", { set(v) { log.push("setter " + v); }, configurable: true });
const w = ["a", "b", "c"];
one(w, "d");
log.push(w.length + ":" + Object.keys(w).join(","));
delete Array.prototype[3];
console.log(total, log.join("|"));
