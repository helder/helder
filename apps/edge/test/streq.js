// === of strings in compiled code: the same string, other lengths, equal contents in other objects, ropes, two-byte
"use strict";
function kind(t) {
  switch (t) {
    case "a": return 1; case "td": return 2; case "tr": return 3; case "table": return 4;
    case "été": return 5; case "中文": return 6; default: return 0;
  }
}
const names = ["a", "td", "tr", "table", "th", "", "été", "中文", "tdx"];
let s = 0;
for (let i = 0; i < 20000; i++) {
  const n = names[i % names.length];
  s += kind(n) + kind(n.slice(0)) + kind("t" + (i & 1 ? "d" : "r")) + kind(String.fromCharCode(116, 100));
  if (i % 997 === 0) s += kind(["t", "a", "ble"].join("").slice(1) === "able" ? "table" : "x");
}
console.log(s);
// against a constant: null, undefined, booleans, numbers, objects, ropes, symbols
function isTd(v) { return v === "td" ? 1 : v !== "tr" ? 2 : 3; }
const odd = [null, undefined, true, false, 0, 2.5, {}, [], "t" + "d".repeat(1), "tr", Symbol("td"), "x".repeat(40) + "td"];
let z = 0;
for (let i = 0; i < 30000; i++) {
  z += isTd(odd[i % odd.length]);
  if (i % 5000 === 0) { let r = "t"; for (let j = 0; j < 3; j++) r = r + ""; z += isTd(r + "d") * 7; }
}
console.log(z);
