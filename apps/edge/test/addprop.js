"use strict";
// Properties added by a compiled function (a constructor's this.x = ...): each kind of value, objects of one shape
// with other prototypes, a setter on the prototype added later, an object that may not grow.
function P(x, y, z) { this.x = x; this.y = y; this.z = z; }
function Q(x, y, z) { this.x = x; this.y = y; this.z = z; }
function fill(o, x, y, z) { o.x = x; o.y = y; o.z = z; return o; }
const vals = [1, -0, 0.5, 1e300, 1023, 1024, -128, -129, "s", "a" + String(Math.random() > 2 ? 1 : 2) + "b".repeat(40), null, undefined, true, {k: 1}];
let out = [];
function show(o) { return [o.x, o.y, o.z].map(v => Object.is(v, -0) ? "-0" : typeof v === "object" && v !== null ? "{" + v.k + "}" : String(v)).join(","); }
for (let r = 0; r < 2000; r++) {
  const v = vals[r % vals.length], w = vals[(r * 7) % vals.length];
  const p = new P(v, w, r);
  const q = new Q(r, v, w);
  const f = fill({}, w, r, v);
  if (r % 97 === 0) out.push(show(p) + " " + show(q) + " " + show(f) + " " + Object.keys(f).join(""));
}
// (one shape, another prototype: the add must see the prototype's setter)
let seen = 0;
const proto = { set y(v) { seen += 1; } };
for (let r = 0; r < 500; r++) {
  const o = r % 50 === 49 ? Object.create(proto) : {};
  fill(o, 1, 2, 3);
  if (r % 50 === 49) out.push("proto " + Object.keys(o).join("") + " " + o.y + " " + seen);
}
// (a setter put on Object.prototype late: every add after it takes it)
for (let r = 0; r < 300; r++) {
  if (r === 200) Object.defineProperty(Object.prototype, "z", { set(v) { seen += 100; }, configurable: true });
  const o = fill({}, r, r, r);
  if (r % 50 === 0 || r === 201) out.push("late " + Object.keys(o).join("") + " " + seen);
}
delete Object.prototype.z;
// (an object that may not grow, a sealed one, a frozen one)
for (let r = 0; r < 300; r++) {
  const o = {};
  if (r % 100 === 99) Object.preventExtensions(o);
  try { fill(o, r, r, r); } catch (e) { out.push("ne " + r + " " + e.constructor.name); }
}
console.log(out.join("\n"));
