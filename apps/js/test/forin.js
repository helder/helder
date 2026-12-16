// for-in: own keys (array indices ascending, then strings in insertion
// order), then the prototype chain's enumerable keys not seen nearer.
function keys(o) { var r = []; for (var k in o) r.push(k); return r.join(","); }
var o = {b: 1, a: 2, 10: 3, 2: 4, c: 5};
console.log(keys(o));
function P() { this.x = 1; this.y = 2; }
P.prototype.m = function () {};
P.prototype.x = 0;
console.log(keys(new P()));
class C { constructor() { this.f = 1; } meth() {} }
console.log(keys(new C()), keys(C.prototype));
var lit = {g() {}, h: 1};
console.log(keys(lit));
console.log(keys([5, 6, , 8]), keys("abc"), keys(null), keys(undefined), keys(42));
var arr = [1, 2, 3]; arr.extra = 1;
console.log(keys(arr));
var e = new Error("x"); e.code = 7;
console.log(keys(e));
var big = {};
for (var i = 0; i < 50; i++) big["p" + (i * 7 % 50)] = i;
console.log(keys(big).length, keys(big).slice(0, 20));
var sum = 0;
for (var r = 0; r < 2000; r++) for (var k in o) sum += o[k];
console.log(sum);
var shrink = [1, 2, 3, 4], seen = [];
for (var k in shrink) { seen.push(k); if (k === "1") shrink.length = 2; }
console.log(seen.join(","));
function F() {}
F.s = 1;
console.log(keys(F));
var nested = 0;
for (var a in {p: 1, q: 2}) for (var b in {r: 1, s: 2, t: 3}) nested++;
console.log(nested);
outer: for (var k in o) { for (var j in o) { if (j === "a") continue outer; if (k === "c") break outer; } }
console.log("done");
