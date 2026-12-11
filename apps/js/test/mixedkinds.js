// === and !== of a number and a reference; results of both kinds at one site (Map.get, a field, a call, +)
{
function f(a, b) { return (a !== undefined) + 2 * (a === b) + 4 * (b !== null) + 8 * (a === 1); }
let s = 0;
const vs = [1, 2, undefined, null, "1", 1.5, true, {}];
for (let k = 0; k < 3000; k++) {
  const a = k < 2000 ? (k & 7) : vs[k & 7], b = k < 2500 ? 1 : vs[(k >> 3) & 7];
  s += f(a, b) * (k % 13);
}
console.log(s);
}
{
const m = new Map([["a", 1], ["b", 2.5], ["c", 70000]]);
function get(k) { const id = m.get(k); return id !== undefined && id !== null ? id : -1; }
function g2(o, k) { const v = o[k]; return v === undefined ? 0 : v; }
function leaf(x) { return x > 3 ? "s" : x * 1.5; }
function useLeaf(x) { const r = leaf(x); return typeof r === "string" ? 1 : r; }
function addMix(a, b) { const r = a + b; return typeof r === "string" ? r.length : r; }
let s = 0;
const ks = ["a", "b", "c", "d"];
for (let i = 0; i < 20000; i++) {
  s += get(ks[i & 3]) + g2({x: i & 1 ? 1.25 : undefined}, "x") + useLeaf(i & 7) + addMix(i & 3 ? 1.5 : "q", i & 1 ? 2 : "z");
}
console.log(s);
}
