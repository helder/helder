// typeof x === "name" in compiled code, told by the answer's address: every kind of value, a name typeof never gives,
// the answer kept in a variable, compared with a string made at run time, in a switch, and !==
"use strict";
function kind(x) {
  if (typeof x === "number") return 1;
  if (typeof x === "string") return 2;
  if (typeof x === "boolean") return 3;
  if (typeof x === "undefined") return 4;
  if (typeof x === "object") return 5;
  if (typeof x === "function") return 6;
  if (typeof x === "symbol") return 7;
  if (typeof x === "bigint") return 8;
  return 0;
}
function never(x) { return typeof x === "num" || typeof x === "Number" || typeof x === ""; }
function kept(x) { const t = typeof x; return (t === "object") * 10 + (t !== "string"); }
const made = ["num", "ber"].join("");
function runtime(x) { return typeof x === made; }
function sw(x) {
  switch (typeof x) {
    case "number": return "n";
    case "string": return "s";
    case "object": return "o";
    case "function": return "f";
    default: return "?";
  }
}
const values = [1, -0, NaN, 2.5, "s", "", true, false, undefined, null, {}, [], () => 1, class {}, Symbol("q"), 10n,
  new Proxy(function () {}, {}), new Proxy({}, {}), "a" + "b".repeat(30), Object(1), Object("s")];
let n = 0;
const log = [];
for (let i = 0; i < 3000; i++) {
  for (const v of values) n += kind(v) + never(v) + kept(v) + runtime(v) + sw(v).length;
  if (i % 1000 === 0) log.push(values.map(v => kind(v) + sw(v) + kept(v) + runtime(v)).join(","));
}
console.log(n, log.join("|"));
