// An argument passed as a number and as undefined, then passed on: the callee's === must see the number as one
'use strict';
let late = false;
function M() { this.y = 2; this.n = 0; }
M.prototype.g = function (v) { if (v === 7) return this.n; this.n++; this.n = this.n + 0.5; };
M.prototype.f = function (v) { this.y = v; if (late) return this.g(v); return this.y; };
const m = new M();
function run(a) { for (let i = 0; i < a.length * 4; i++) m.f(a[i & 7]); }
for (let k = 0; k < 200; k++) { late = k >= 197; run(k < 197 ? [1, 2, 3, 4, 5, 6, 7, 8] : [1, 2, 3, , 5, 6, 7, 8]); }
console.log(m.y, m.n);
