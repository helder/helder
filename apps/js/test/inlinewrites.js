'use strict';
// inlined callees with two field writes: made once each, in order, and a read of a written key not inlined
function A() { this.a = 0; this.b = 0; this.c = 0; }
A.prototype.two = function () { this.a = this.a + 1; this.b = this.b + 0.5; };
A.prototype.same = function () { this.a = this.a + 1; this.a = this.a * 2; };
A.prototype.mix = function (d) { this.c = this.c + d; this.b = this.b - d; };
function run(o, n) { for (var i = 0; i < n; i++) { o.two(); o.mix(i & 3); } return o; }
function run2(o, n) { for (var i = 0; i < n; i++) { o.same(); if (o.a > 1e6) o.a = 0; } return o; }
var keep = [];
for (var k = 0; k < 30; k++) keep.push(new A());
var big = [];
for (var j = 0; j < 200000; j++) big.push({j: j});
var t = 0;
for (var k = 0; k < 30; k++) { var o = run(keep[k], 60); t += o.a * 1000 + o.b + o.c; var p = run2(new A(), 40); t += p.a; }
console.log(t);
