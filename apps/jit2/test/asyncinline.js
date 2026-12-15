// An async function or generator called in an optimized loop still returns its promise or iterator
var k = 1;
async function f(x) { return x + k; }
function g() { var y = 2; var h = async function (x) { return x + y; }; var t = 0; for (var i = 0; i < 100; i++) { var p = h(i); t += (typeof p === "object") ? 1 : 0; } return t; }
function run() { var c = 0; for (var i = 0; i < 100; i++) { var p = f(i); if (typeof p === "object") c++; } return c; }
var s = 0, s2 = 0;
for (var r = 0; r < 3000; r++) { s += run(); s2 += g(); }
console.log(s, s2);
function* gen(n) { yield n; }
function useGen() { var y = 1; var gg = function* () { yield y; }; var t = 0; for (var i = 0; i < 50; i++) t += gg().next().value + gen(i).next().value; return t; }
var u = 0; for (var r2 = 0; r2 < 3000; r2++) u += useGen();
console.log(u);
