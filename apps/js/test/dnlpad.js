"use strict";
// Direct calls that leave out arguments: given undefined, defaults applied, as the interpreter has them.
function P() { this.pos = 0; }
P.prototype.next = function (skip, by) { if (!skip) this.pos += by === undefined ? 1 : by; return this.pos; };
P.prototype.opt = function (a, b = 10, c) { return a + b + (c === undefined ? 100 : c); };
P.prototype.drive = function (n) {
  var t = 0;
  for (var i = 0; i < n; i++) { t += this.next(); t += this.next(i & 1); t += this.next(false, 2); t += this.opt(i) + this.opt(i, 1) + this.opt(i, undefined, 5); }
  return t;
};
var p = new P(), t = 0;
for (var k = 0; k < 300; k++) t += p.drive(50);
console.log(t, p.pos);
