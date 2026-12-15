"use strict";
// A call's result returned at once, of either kind as it comes: numbers (-0 and floats among them), objects, null,
// undefined, strings; through compiled callers and the interpreter alike.
const vals = [1, {k: 2}, null, -0, undefined, 0.25, "s", 1e300, [3], true];
function pick(i) { return vals[i % vals.length]; }
function pass(i) { return pick(i); }
function pass2(i) { return pass(i + 1); }
class A { constructor(n) { this.n = n; } get(i) { return pick(i + this.n); } via(i) { return this.get(i); } }
function show(v) { return Object.is(v, -0) ? "-0" : v === null ? "null" : typeof v === "object" ? JSON.stringify(v) : String(v); }
const a = new A(3);
let out = [];
for (let r = 0; r < 3000; r++) {
  const x = pass(r), y = pass2(r), z = a.via(r);
  if (r % 113 === 0) out.push(show(x) + " " + show(y) + " " + show(z));
}
let s = 0;
for (let r = 0; r < 3000; r++) { const v = pass(r * 10); if (typeof v === "number") s += v; }
out.push(String(s));
console.log(out.join("\n"));
