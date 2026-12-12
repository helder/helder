// helder-env: HELDER_MIR_CALL_WORDS=32|0
"use strict";
// Code called directly from compiled code that calls out several times (a
// constructor, a built-in, a function the interpreter runs): the Frames made
// for the first call out kept for the next, and taken off as each returns;
// a stack taken there, and a throw through them.
function Point(x, y) { this.x = x; this.y = y; }
function where() {
  const s = new Error("w").stack;
  const a = s.indexOf("inner"), b = s.indexOf("middle"), c = s.indexOf("outer");
  return a >= 0 && b > a && c > b ? 1 : 0;
}
function inner(i, m) {
  const p = new Point(i, i + 1);
  const q = new Point(p.y, p.x);
  m.set(i & 15, q.x);
  if (i % 997 === 0) return where() + p.x - q.y;
  if (i === 4321) throw new RangeError("at " + i);
  return p.x + q.y + (m.get(i & 15) | 0);
}
function middle(i, m) {
  let s = inner(i, m);
  s += inner(i + 1, m);
  return s;
}
function outer(n) {
  const m = new Map();
  let s = 0, caught = 0;
  for (let i = 0; i < n; i++) {
    try { s += middle(i, m); } catch (e) { caught += e instanceof RangeError ? 1 : 0; }
  }
  return s + ":" + caught;
}
let r;
for (let k = 0; k < 4; k++) r = outer(6000);
console.log(r);
