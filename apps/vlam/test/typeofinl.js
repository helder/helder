// typeof in compiled code: each kind of value, a rope, a boxed number, a
// proxy of a function, a class, a symbol and a bigint (those through Haxe),
// the values around it kept across the call that may collect.
const vals = [1, 2.5, -0, NaN, "s", "a".repeat(40) + "b".repeat(40), true, false, null, undefined,
  {}, [], function () {}, () => 1, class A {}, new Proxy(function () {}, {}), new Proxy({}, {}),
  Symbol("x"), 10n, new Map(), /re/, new Date(0)];
function kinds(n) {
  const out = {};
  let keep = {k: 1}, junk = [];
  for (let i = 0; i < n; i++) {
    const v = vals[i % vals.length];
    const t = typeof v;
    out[t] = (out[t] || 0) + 1;
    if (t === "symbol" || t === "bigint") junk.push({i});
    if (junk.length > 50) junk = [];
  }
  return JSON.stringify(out) + keep.k;
}
function rope(n) {
  let s = "", c = 0;
  for (let i = 0; i < n; i++) {
    s = i % 30 ? s + "x" + i : "";
    if (typeof s === "string") c++;
    if (typeof (i * 0.5) === "number") c++;
  }
  return c;
}
let r = "";
for (let k = 0; k < 30; k++) r = kinds(2000) + rope(3000);
console.log(r);
