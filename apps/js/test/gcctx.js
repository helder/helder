// helder-env: RT_MINOR_KB=512|1024|2048|3072|4096|6144|8192
// A run context's references written before its first lookup of Math, which
// can collect: the global read below then took a moved function's old address.
function leaf(x) { return x > 3 ? "s" : x * 1.5; }
function useLeaf(x) { const r = leaf(x); return typeof r === "string" ? 1 : r; }
let s = 0, e = 0, bad = [];
for (let i = 0; i < 20000; i++) {
  const x = i & 3;
  s += useLeaf(x);
  e += x * 1.5;
  if (s !== e) { bad.push(i); s = e }
}
console.log(s, e, bad.length, bad.slice(0, 12).join(" "));
