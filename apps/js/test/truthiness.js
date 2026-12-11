// A reference's truth in compiled code (if, !): "" and a boxed 0 or NaN false, a number's NaN false too
{
function llf(v) { return !v; }
function lg(o, k) { return !o[k]; }
const vs = ["", "a", 0, 1, NaN, 2.5, null, undefined, true, false, {}, -0];
let out = [], s = 0;
for (let k = 0; k < 4000; k++) { const v = vs[k % vs.length]; s += lf(v) ? k % 5 : 1; s += lg({a: v}, "a") ? 2 : 0; }
for (const v of vs) out.push(lf(v) ? 1 : 0);
let z = 0; for (let k = 0; k < 3000; k++) z += !(k % 3 ? k * 0.5 : NaN) ? 1 : 0;
console.log(s, out.join(""), z);
}
{
function t(v) { if (v) return 1; return 0; }
function u(v) { return v ? 2 : 3; }
const vs = ["", "a", "abc".slice(1), 0, 1, -0, NaN, 2.5, 1e10, null, undefined, true, false, {}, [], "x" + Math.random().toString().slice(0, 0), "é", 70000];
let s = 0, out = [];
for (let k = 0; k < 4000; k++) {
  const v = k < 1500 ? (k & 1 ? {} : null) : vs[k % vs.length];
  s += t(v) * (k % 7) + u(v);
}
for (const v of vs) out.push(t(v));
function n(x) { if (x) return 1; return 0; }
let z = 0; for (let k = 0; k < 3000; k++) z += n(k % 3 ? k * 0.5 : NaN) + n(k & 4 ? 0 : -0);
console.log(s, out.join(""), z);
}
