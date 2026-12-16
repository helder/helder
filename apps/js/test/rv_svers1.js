// shape facts carried across versions: aliases, transitions in callees, deletes, prototype changes, cold arms
function alias(a, b, n) { var s = 0; for (var i = 0; i < n; i++) { s += a.x; if (i == n - 3) b.z = 5; if (i == n - 2) b.w = 1; s += (a.x === undefined ? 1000 : a.x) + (a.z | 0); } return s; }
var o1 = {x: 1, y: 2}; console.log(alias(o1, {x: 1, y: 2}, 50), alias(o1, o1, 50));
function grow(o) { o["k" + o.n] = 1; o.n++; }
function viaCall(o, n) { var s = 0; for (var i = 0; i < n; i++) { s += o.x; if ((i & 15) == 15) grow(o); s += o.y + o.n; } return s; }
console.log(viaCall({x: 1, y: 2.5, n: 0}, 200));
function dbl(o, n) { for (var i = 0; i < n; i++) { o.x = o.x + o.y; if (i == 40) o.y = "s"; if (i == 44) { o.y = 1; o.w = 1; } if (i == 60) o.x = 0.25; } return o.x + ":" + o.w; }
console.log(dbl({x: 0.5, y: 2}, 100));
function P(x) { this.x = x; } P.prototype.get = function () { return this.x; };
function meth(o, n) { var s = 0; for (var i = 0; i < n; i++) { s = (s + o.get()) | 0; if (i == n - 10) P.prototype.get = function () { return this.x * 2; }; if (i == n - 5) o.get = function () { return -1; }; } return s; }
console.log(meth(new P(3), 100), meth(new P(4), 100));
function swap(a, b, n) { var s = 0; for (var i = 0; i < n; i++) { var t = a; a = b; b = t; s += a.x + (a.y === undefined ? 0.5 : a.y); if (i == 70) a.y = 3; } return s; }
console.log(swap({x: 1}, {x: 2, y: 1}, 100));
function arr(a, n) { var s = 0; for (var i = 0; i < n; i++) { s += a[i & 1] * 1.5 + a.length; if (i == 50) a.push("q"); if (i == 60) a[2] = "7"; if (i == 61) a[2] = 1; if (i == 80) a.length = 2; } return s; }
console.log(arr([1.5, 2, 3, 4], 100));
