// alike functions keep their own numbers through every tier (a MirJit
// template once shared one function's constants with the rest)
const arr = []
for (let i = 0; i < 64; i++) arr.push(i * 0.5)
function f0(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 2; return s }
function f1(a) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * 3; return s }
let r0 = 0, r1 = 0
for (let r = 0; r < 200; r++) r0 = f0(arr)
for (let r = 0; r < 200; r++) r1 = f1(arr)
console.log(r0, r1)
