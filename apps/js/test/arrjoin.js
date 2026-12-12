// Array.prototype.join of strings, undefined and null in one pass, and every case it leaves to the general way: holes,
// numbers, objects with toString, nested and cyclic arrays, a length past the list, two-byte strings and separators
"use strict";
const wide = "λ中", emoji = "😀";
const out = [];
out.push(["a", "b", "c"].join(""), ["a", "b", "c"].join(), ["a", undefined, null, "d"].join("-"));
out.push(["x", wide, "y"].join(""), ["x", "y"].join(wide), [wide, emoji].join("|"), ["\xe9", "\xff"].join("Ā"));
out.push([].join("x"), [""].join("x"), ["", ""].join("x"), ["one"].join(wide));
out.push([1, "a", 2.5].join("+"), [1, , 3].join(), [{ toString() { return "T"; } }, "s"].join(":"));
out.push([["a", "b"], "c"].join(";"));
const cyc = ["p"];
cyc.push(cyc);
out.push(cyc.join("/"));
const long = ["a", "b"];
long.length = 4;
out.push(long.join("."));
Array.prototype[1] = "P";
out.push(["a", , "c"].join(""));
delete Array.prototype[1];
const own = ["a", "b"];
Object.defineProperty(own, "0", { get() { return "G"; } });
out.push(own.join(""));
let acc = 0;
for (let i = 0; i < 20000; i++) {
  const parts = [];
  for (let k = 0; k < 12; k++) parts.push(k & 1 ? "<td>" : wide.slice(0, k % 3));
  if (i % 7 === 0) parts.push(undefined);
  acc += parts.join(i % 3 ? "" : ", ").length;
}
out.push(acc);
console.log(out.join("\n"));
