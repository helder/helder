// A number put in a local that also holds strings (r in addMix): boxed. With
// it, useLeaf compiles too, its direct call to leaf getting a string where it
// took a number: the bail after the call has to find it in the frame's slot,
// not in the slot another function left there.
function leaf(x) { return x > 3 ? "s" : x * 1.5; }
function useLeaf(x) { const r = leaf(x); return typeof r === "string" ? 1 : r; }
function addMix(a, b) { const r = a + b; return typeof r === "string" ? r.length : r; }
let s = 0, t = 0;
for (let i = 0; i < 20000; i++) { s += useLeaf(i & 7); t += addMix(i & 3 ? 1.5 : "q", i & 1 ? 2 : "z"); }
console.log(s, t);
function setMix(n) { let v = "x"; for (let i = 0; i < n; i++) v = i * 0.5; return v; }
let u = 0;
for (let i = 0; i < 3000; i++) u += setMix(i & 15) === "x" ? 1 : setMix(i & 15);
console.log(u);
