// Optimized-to-optimized calls with this and arguments in registers (fast entry): argument count
// mismatches, method and plain calls, recursion and stack overflow, a callee that deopts or is
// recompiled while the caller's loop runs, exceptions and allocation inside the callee

function add4(a, b, c, d) { return [a, b, c, d].join(","); }
function add5(a, b, c, d, e) { return a + b + c + d + e; }
function none() { return "none"; }
function cnt() { return arguments.length; }
function getThis() { return this === undefined || this === globalThis; }

function mismatch(n) {
  var s = "";
  for (var i = 0; i < n; i++) {
    s = add4(i) + "|" + add4(i, 1) + "|" + add4(i, 1, 2, 3, 4, 5) + "|" + none(i, i) + "|" + cnt(i, i, i) + "|" + add5(i, 1, 2, 3, 4) + "|" + getThis();
  }
  return s;
}
console.log(mismatch(3000));

// method vs plain call, same function
var obj = { k: 7, m: function (x) { return this === obj ? this.k + x : "plain:" + typeof x; } };
function callers(n) {
  var t = 0, last;
  var f = obj.m;
  for (var i = 0; i < n; i++) {
    t += obj.m(i);
    if (i % 100 === 0) last = f(i);
  }
  return t + " " + last;
}
console.log(callers(5000));

// closures of one function: the same code, different upvalues
function maker(k) { return function (x, y) { return x * k + (y === undefined ? 0 : y); }; }
var fs = [maker(1), maker(2), maker(3)];
function poly(n) {
  var t = 0;
  for (var i = 0; i < n; i++) t += fs[i % 3](i) + fs[(i + 1) % 3](i, 1);
  return t;
}
console.log(poly(9000));

// recursion: deep, and past the stack limit (RangeError), then calls work again
function depth(n, a, b, c) { return n === 0 ? a + b + c : depth(n - 1, b, c, a) + 1; }
var d = 0;
for (var r = 0; r < 200; r++) d = depth(2000, 1, 2, 3);
console.log(d);
function forever(n, x) { return forever(n + 1, x) + 1; }
function overflow() {
  try { forever(0, {}); return "no"; } catch (e) { return e instanceof RangeError; }
}
for (var r2 = 0; r2 < 3; r2++) console.log(overflow(), depth(100, 1, 1, 1));
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
console.log(fib(24));

// a callee that deopts (its argument turns into a double, then a string), called from a hot loop
function scale(x, y) { var z = x * 2; var w; if (y) w = z + y; return w === undefined ? z : w; }
function driver(n, kind) {
  var t = 0;
  for (var i = 0; i < n; i++) {
    var v = kind === 0 ? i : kind === 1 ? i + 0.5 : "" + i;
    var r = scale(v);
    t = typeof r === "string" ? t + r.length : t + r;
    if (i % 1000 === 999) t += scale(v, 1);
  }
  return t;
}
console.log(driver(5000, 0), driver(5000, 1), driver(300, 2), driver(5000, 0));

// the callee changes shape feedback mid-loop (deopt, recompile), with missing arguments read after
function pick(o, def) { var r = o.v; if (r === undefined) r = def; return r; }
function picker(n) {
  var t = 0;
  for (var i = 0; i < n; i++) {
    var o = i < n / 2 ? { v: i } : i % 2 ? { w: 1, v: i } : { u: 2 };
    t += pick(o) === undefined ? 1 : pick(o, 3);
  }
  return t;
}
console.log(picker(20000), picker(20000));

// exceptions from the callee
function thrower(x, y) { if (x > y) throw new Error("big " + x); return x; }
function catcher(n) {
  var t = 0, msg = "";
  for (var i = 0; i < n; i++) {
    try { t += thrower(i, 4000); } catch (e) { msg = e.message; t -= 1; }
  }
  return t + " " + msg;
}
console.log(catcher(5000));

// allocation in the callee while the arguments are only in registers
function link(a, b, c) { var o = { a: a, b: b, c: c, junk: [a, b, c, "x" + a.n] }; return o; }
function chain(n) {
  var head = { n: 0 };
  for (var i = 1; i < n; i++) head = link({ n: i }, head, [i, i + 1]).b === head ? link({ n: i }, head, null).a : head;
  var s = 0;
  for (var j = 0; j < 100; j++) s += link({ n: j }, { n: j + 1 }, { n: j + 2 }).junk[3].length;
  return head.n + " " + s;
}
console.log(chain(100000));

// the callee is replaced (same call site sees a new function with fewer parameters)
var g = function (a, b, c) { return a + b + c; };
function viaG(n) { var t = 0; for (var i = 0; i < n; i++) t += g(i, 1, 2); return t; }
console.log(viaG(5000));
g = function (a) { return a; };
console.log(viaG(5000));
g = function () { return arguments.length; };
console.log(viaG(5000));

// entered from the interpreter (standard entry) and deopting there; four arguments and `this`
var acc = { base: 1, f: function (a, b, c, d) { var l1, l2 = a; if (d > 2.5) l1 = d; return this.base + a + b + c + d + (l1 === undefined ? 0 : 1) + l2; } };
var top = 0;
for (var t = 0; t < 4000; t++) top += acc.f(t, 1, 2, t < 3000 ? 3 : 3.5);
console.log(top);
function four(o, n) { var s = 0; for (var i = 0; i < n; i++) s += o.f(i, i, i, i % 7 === 0 ? 0.5 : i); return s; }
console.log(four(acc, 3000), four({ base: 2, f: acc.f }, 3000));
