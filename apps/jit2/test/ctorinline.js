// constructors inlined at new sites: results, throws, arguments, prototypes
function P(x, y) { this.x = x; this.y = y; }
function R(v) { this.v = v; return {r: v}; }
function Q(v) { this.v = v; return 5; }
function T(v) { if (v > 900) throw new Error("big " + v); this.v = v; }
function M(a, b, c) { this.s = (a | 0) + (b | 0) + (c | 0); }
function run() {
var s = 0, caught = 0;
for (var i = 0; i < 1000; i++) {
  var p = new P(i, i * 0.5);
  s += p.x + p.y;
  s += new R(i).r;
  var q = new Q(i);
  s += q.v + (q instanceof Q ? 1 : 0);
  try { s += new T(i).v; } catch (e) { caught++; }
  s += new M(i).s + new M(i, 1, 2, 3).s;
  if (i == 500) P.prototype.sum = function () { return this.x + this.y; };
  if (i > 500) s += p.sum();
}
console.log(s, caught);
}
run(); run(); run();
// a site seeing two constructors
function two() {
var Ks = [P, M], t = 0;
for (var i = 0; i < 200; i++) { var o = new Ks[i & 1](i, 2, 3); t += (o.x | 0) + (o.s | 0); }
console.log(t);
}
two(); two();
