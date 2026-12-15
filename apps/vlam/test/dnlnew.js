// Constructors called directly from compiled code: this, returned objects, prototypes, bails, collections.
"use strict";
function P(x, y) { this.x = x; this.y = y; }
P.prototype.sum = function () { return this.x + this.y; };
function R(v) { this.v = v; if (v === 7) return { other: v }; if (v === 8) return 5; }
function S(a) { this.a = a; this.k = a > 900 ? "big" + a : a; }
function Loose(a) { this.a = a; }
function Big(a, b, c) { this.s = [a, b, c].join(","); }
function make(n) {
  var t = 0, o = 0, s = "", arr = [];
  for (var i = 0; i < n; i++) {
    var p = new P(i, 1);
    t += p.sum();
    var r = new R(i % 10);
    if (r.other !== undefined) o += r.other; else o += r.v;
    if (Object.getPrototypeOf(r) !== R.prototype && r.other === undefined) throw new Error("bad R");
    var q = new S(i);
    if (typeof q.k === "string") s = q.k;
    arr.push(new Loose(i));
    if (i % 100 === 0) arr = [];
    var b = new Big(i);
    if (b.s !== i + ",,") throw new Error("bad Big " + b.s);
  }
  return [t, o, s, arr.length, Object.getPrototypeOf(arr[0]) === Loose.prototype];
}
var res;
for (var k = 0; k < 30; k++) res = make(1000);
console.log(res.join(" "));
// (a prototype replaced, made no object, the function given more properties: this from what it has at each new)
function Q(v) { this.v = v; }
function protos(n) {
  var c = 0;
  for (var i = 0; i < n; i++) {
    if (i === 300) Q.prototype = { tag: "two" };
    if (i === 600) Q.prototype = 5;
    if (i === 700) Q.extra = i;
    if (i === 800) Q.prototype = Array.prototype;
    var q = new Q(i);
    var pr = Object.getPrototypeOf(q);
    c += pr === Object.prototype ? 1 : pr === Array.prototype ? 2 : pr.tag === "two" ? 3 : 4;
  }
  return c;
}
var pc;
for (var k = 0; k < 20; k++) { Q.prototype = { tag: "one" }; pc = protos(1000); }
console.log(pc);
