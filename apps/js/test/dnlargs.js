// Direct calls into strict functions that start by making `arguments` (createElement's shape): fewer, as many and more
// arguments than parameters, arguments.length and arguments[i], a parameter reassigned after entry, nested calls, an
// allocation-heavy body that collects, the object kept past the call, and the ones that stay off this path: sloppy
// (mapped), `arguments` made later, rest parameters
"use strict";
function make(type, config, children) {
  const a = arguments;
  const n = a.length;
  let kids = children;
  if (n > 3) {
    kids = [];
    for (let i = 2; i < n; i++) kids.push(a[i]);
  }
  config = config === undefined ? "none" : config;
  return type + ":" + config + ":" + (kids === undefined ? "-" : String(kids)) + ":" + n + ":" + a[0];
}
function keep() { const a = arguments; return a; }
function sum() {
  const a = arguments;
  let s = 0;
  for (let i = 0; i < a.length; i++) s += typeof a[i] === "number" ? a[i] : make("in", a[i]).length;
  return s;
}
function churn(n) {
  const a = arguments, out = [];
  for (let i = 0; i < n; i++) out.push({ i, s: "x" + i, arr: [i, i + 1] });
  return a.length + ":" + a[0] + ":" + out.length + ":" + out[n - 1].s;
}
function late(x) { const y = x + 1; const a = arguments; return a.length + y; }
function rest(x, ...more) { const a = arguments; return a.length + more.length + x; }
function round(i, kept, log) {
  let total = 0;
  total += make("div").length;
  total += make("div", "c" + (i & 3)).length;
  total += make("p", undefined, "kid").length;
  total += make("ul", null, "a", "b", i).length;
  total += make("ol", {}, 1, 2, 3, 4, 5, 6).length;
  if (i % 100 === 0) kept.push(keep(i, "k" + i, [i]));
  total += sum(1, 2, i, "z" + (i & 7));
  total += sum();
  total += late(i) + late(i, i) + rest(1, 2, 3) + rest(i);
  if (i % 300 === 0) log.push(churn(2000 + i, "extra"));
  if (i % 1500 === 0) {
    log.push(make("div"), make("div", "c"), make("ul", null, "a", "b", i));
    log.push(sum(1, 2, 3, "s"));
  }
  return total;
}
let total = 0, log = [];
const kept = [];
for (let i = 0; i < 6000; i++) total += round(i, kept, log);
let k = 0;
for (const a of kept) k += a.length + a[0] + a[1].length + a[2][0];
log.push(kept.length + ":" + k + ":" + Object.prototype.toString.call(kept[3]) + ":" + kept[3].length);
try { kept[0].callee; } catch (e) { log.push("callee " + e.constructor.name); }
console.log(total, log.join("|"));
