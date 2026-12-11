// Number(x) of a number or a boolean in compiled code, the global Number replaced meanwhile, other arguments
function f(a, b) { let t = 0; for (let i = 0; i < 2000; i++) t += Number(i > a) + Number(b) + Number(i & 1 ? true : false); return t; }
let r = [];
for (let k = 0; k < 50; k++) r.push(f(k * 10, k));
const saved = Number;
Number = function (x) { return 100; };
r.push(f(5, 5));
Number = saved;
r.push(f(5, 5));
function g(x) { return Number(x); }
for (let k = 0; k < 100; k++) r.push(g(k & 1 ? true : k));
r.push(g("12"), g(null), g(undefined) + "", g({valueOf() { return 7; }}));
console.log(r.join(","));
