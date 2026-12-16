class A { a() { return 1; } }
class B { b() { return 2; } }
class C { c() { return 3; } }
function mk(P) { const K = class extends P { k() { return "kk"; } }; const s = "hello"; return [K, s, typeof K.prototype.k]; }
const out = [];
for (let i = 0; i < 6; i++) { const r = mk([A, B, C][i % 3]); out.push(r[1] + ":" + r[2] + ":" + (new r[0]()).k()); }
console.log(out.join(" "));
