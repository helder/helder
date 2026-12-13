// properties past an object's inline words, read through inline caches
function P() { this.a = 1; this.b = 2; this.c = 3; this.d = 4; this.e = 5; this.f = 6; this.g = 7; this.h = 8; }
P.prototype.m1 = function () { return 1; };
P.prototype.m2 = function () { return 2; };
P.prototype.m3 = function () { return 3; };
P.prototype.m4 = function () { return 4; };
P.prototype.m5 = function () { return 5; };
P.prototype.m6 = function () { return 6; };
P.prototype.m7 = function () { return this.g; };
P.prototype.m8 = function () { return this.h * 10; };
function own(o) { return o.g + o.h; }
function meth(o) { return o.m7() + o.m8(); }
var out = [], s = 0, o = new P();
for (var i = 0; i < 3000; i++) s += own(o) + meth(o);
out.push(s);
// the object's overflow array grown after the reads were cached
for (var k = 0; k < 20; k++) o["x" + k] = k;
o.g = 100;
s = 0;
for (var i = 0; i < 3000; i++) s += own(o) + meth(o);
out.push(s);
// a prototype's method replaced, then one added (the epoch)
P.prototype.m8 = function () { return -1; };
s = 0;
for (var i = 0; i < 3000; i++) s += meth(o);
out.push(s);
for (var k = 0; k < 10; k++) P.prototype["y" + k] = k;
P.prototype.m7 = function () { return 2; };
s = 0;
for (var i = 0; i < 3000; i++) s += meth(o) + o.y9;
out.push(s);
// two shapes at one site, one with the property inline
var q = { g: 1, h: 2 };
s = 0;
for (var i = 0; i < 3000; i++) s += own(i & 1 ? q : o);
out.push(s);
// String.prototype's methods
var str = "hello world";
s = 0;
for (var i = 0; i < 3000; i++) s += str.indexOf("o") + str.slice(1, 3).length + str.toUpperCase().length;
out.push(s);
console.log(out.join(" "));
// writes past the inline words (own, existing), with objects and numbers
function W() { this.a = 1; this.b = 2; this.c = 3; this.d = 4; this.e = 5; this.f = 6; this.g = 7; this.h = {n: 1}; }
function wr(o, i) { o.g = i; o.h = {n: i}; }
var ws = [new W(), new W()], t = 0;
for (var i = 0; i < 5000; i++) { wr(ws[i & 1], i); t += ws[i & 1].g + ws[i & 1].h.n; }
for (var k = 0; k < 12; k++) ws[0]["z" + k] = k;
for (var i = 0; i < 5000; i++) { wr(ws[0], i); t += ws[0].g + ws[0].h.n + ws[0].z11; }
console.log(t);
