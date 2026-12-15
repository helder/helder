// Calls compiled code makes to whatever function it finds, through that function's code as it is at the call: a
// callee compiled after its caller, dropped and compiled again, one that recurses deeper than direct calls go, one
// that may not be called directly (a class constructor, a sloppy function's this, other argument counts)
'use strict';
const out = [];
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function deep(n) { return n === 0 ? 0 : 1 + deep(n - 1); }
class K { constructor() { this.v = 1; } }
const sloppy = Function("x", "return typeof this + x");
const handlers = [];
for (let i = 0; i < 6; i++) handlers.push(new Function("cp", "'use strict'; let t = cp; for (let j = 0; j < 3; j++) t = (t * 31 + " + i + ") % 1000003; return t;"));
function late(cp) { return cp + 1; }
function lateObj(cp) { return cp > 1e9 ? {n: cp} : cp * 2; }
function dispatch(i, cp) {
  switch (i % 8) {
    case 0: return handlers[0](cp);
    case 1: return handlers[1](cp);
    case 2: return late(cp);
    case 3: return lateObj(cp);
    case 4: return handlers[(cp & 3) + 2](cp);
    case 5: return fib(cp & 7);
    case 6: return deep(cp & 31);
    default: { let r; try { r = K(cp); } catch (e) { r = e.constructor.name; } return r; }
  }
}
let acc = 0, strs = new Set();
for (let i = 0; i < 4000; i++) {
  const r = dispatch(i, i);
  if (typeof r === "number") acc = (acc + r) % 1000000007; else strs.add(typeof r === "object" ? JSON.stringify(r) : r);
  if (i === 2500) late = function (cp) { return cp - 1; };
}
out.push(acc, [...strs].join("|"));
function viaArgs(f) { let t = 0; for (let i = 0; i < 300; i++) t += f(i, i + 1) | 0; return t; }
out.push(viaArgs(function (a) { return a; }), viaArgs(function (a, b, c) { return a + b + (c === undefined ? 7 : 0); }), viaArgs((a, b) => a * b));
let s = 0;
for (let i = 0; i < 300; i++) s += sloppy.call(undefined, i).length;
out.push(s, deep(500), fib(20));
// (a callee that learns other guesses while its callers run)
function kind(x) { return x.v + 1; }
function callKinds(xs) { let t = 0; for (const x of xs) t += kind(x); return t; }
const mixed = [];
for (let i = 0; i < 400; i++) mixed.push(i < 300 ? {v: i} : i < 350 ? {w: 0, v: i * 0.5} : {v: "s" + i});
out.push(callKinds(mixed.slice(0, 300)), callKinds(mixed));
console.log(out.join("\n"));
