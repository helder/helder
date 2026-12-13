// hasOwnProperty, Object.keys and enumerability, isFinite and isNaN.
function P() { this.a = 1; }
P.prototype.b = 2;
var p = new P();
console.log(p.hasOwnProperty("a"), p.hasOwnProperty("b"), "b" in p, Object.prototype.hasOwnProperty.call(p, "a"));
console.log([1, , 3].hasOwnProperty(1), [1, , 3].hasOwnProperty("2"), [1].hasOwnProperty("length"), "abc".hasOwnProperty(1), "abc".hasOwnProperty("3"));
console.log(Object.keys(P.prototype).join(","), Object.keys(P).join(","), P.hasOwnProperty("prototype"));
class C { m() {} static s() {} }
C.t = 1;
console.log(Object.keys(C.prototype).length, Object.keys(C).join(","), C.prototype.hasOwnProperty("m"));
var e = new Error("x"); e.k = 1;
console.log(Object.keys(e).join(","), e.hasOwnProperty("message"));
console.log(isFinite(1), isFinite("2"), isFinite(Infinity), isFinite(NaN), isFinite("x"), isNaN("x"), isNaN(3), isNaN(undefined));
var d = {};
for (var i = 0; i < 40; i++) d["k" + i] = i;
console.log(Object.keys(d).length, d.hasOwnProperty("k39"), d.hasOwnProperty("k40"));
var n = 0;
for (var r = 0; r < 3000; r++) if (p.hasOwnProperty(r % 2 ? "a" : "b")) n++;
console.log(n);
