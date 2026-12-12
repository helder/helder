// f.call(t, ...) called directly from compiled code: t as this, the arguments after it, fewer given, an own call
// method that is not Function.prototype.call, a bail in the callee, collections while it runs.
"use strict";
function upd(a, b) { this.n += a; if (b !== undefined) this.m = (this.m || 0) + b; return this.n; }
function strs(a) { this.s = this.s.length > 50 ? "" : this.s + String(a).repeat(2); return this.s.length; }
function odd(x) { return x & 1; }
function mk(x) { this.unused = 1; return { big: x & 15 }; }
var fake = { call: function (t, a) { return 1000 + a; } };
function run(n) {
  var o = { n: 0, m: 0 }, p = { s: "" }, t = 0, extra = 0;
  for (var i = 0; i < n; i++) {
    t += upd.call(o, 1, i & 3);
    t += upd.call(o, 2) & 7;
    t += strs.call(p, i % 10);
    t += odd.call(null, i);
    extra += mk.call({}, i).big;
    t += (i % 100 === 0 ? fake : upd).call(o, 3) & 1;
  }
  return [t, o.n, o.m, p.s.length, extra].join(" ");
}
var out;
for (var k = 0; k < 30; k++) out = run(10000);
var threw = false;
try { (function g() { var x = 1; return x.call(null); })(); } catch (e) { threw = e instanceof TypeError; }
console.log(out, threw);
