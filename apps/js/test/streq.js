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
