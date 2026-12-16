// calls compiled inline: guards, kinds, throws, closures, collections
function add(a, b) { return a + b; }
function mix(a) { if (a > 5) return a * 0.5; return a; }
function thrower(x) { if (x === 3) throw new Error("three " + x); return x; }
function opt(a, b) { return b === undefined ? a : a + b; }
function mk(k) { return function (x) { return x + k; }; }
function alloc(x) { var o = {v: x, w: [x, x]}; return o; }
function P(x) { this.x = x; }
P.prototype.get = function () { return this.x; };
function Q(x) { this.y = x; }
Q.prototype.get = function () { return this.y * 2; };

function loop(f, n) { var s = 0; for (var i = 0; i < n; i++) s = (s + f(i, 1)) | 0; return s; }
console.log(loop(add, 100), loop(add, 100), loop(function (a, b) { return a - b; }, 100));

function mixes(n) { var s = 0; for (var i = 0; i < n; i++) s += mix(i); return s; }
console.log(mixes(10), mixes(20));

function throws(n) {
  var r = [];
  for (var i = 0; i < n; i++) { try { r.push(thrower(i)); } catch (e) { r.push(e.message); } }
  return r.join(",");
}
console.log(throws(5), throws(5));

function opts(n) { var s = 0; for (var i = 0; i < n; i++) s += opt(i) + opt(i, 2) + opt(i, 2, 3); return s; }
console.log(opts(10), opts(10));

function closures(n) { var s = 0; for (var i = 0; i < n; i++) { var f = mk(i); s += f(1); } return s; }
console.log(closures(10), closures(10));

function allocs(n) { var keep = [], s = 0; for (var i = 0; i < n; i++) { var o = alloc(i); keep.push(o); s += o.w[1]; } return s + keep[n - 1].v; }
console.log(allocs(20000), allocs(20000));

function methods(os, n) { var s = 0; for (var i = 0; i < n; i++) s += os[i % os.length].get(); return s; }
console.log(methods([new P(1)], 10), methods([new P(1), new Q(2)], 10), methods([new Q(3)], 10));

function strs(n) { var s = ""; for (var i = 0; i < n; i++) s = add(s, i); return s; }
console.log(strs(5), loop(add, 3));

function deep(n) { return n <= 0 ? 0 : 1 + deep(n - 1); }
function callsDeep(n) { var s = 0; for (var i = 0; i < n; i++) s += deep(i); return s; }
console.log(callsDeep(30));
var g = add;
add = function (a, b) { return a * b; };
console.log(loop(g, 5), loop(add, 5));
