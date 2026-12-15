// Closures inlined into their callers: upvals read and written through the function value called

function makeCounter(step) {
  var n = 0;
  return function () { n += step; return n; };
}
// one call site, one function, several closures (each with its own cells)
function drive(cs, k) {
  var t = 0;
  for (var i = 0; i < k; i++) t += cs[i % cs.length]();
  return t;
}

// a closure writing its own cell and one of its parent's upvals
function outer() {
  var total = 0;
  function mid(seed) {
    var local = seed;
    return function (v) { local += v; total += local; return local; };
  }
  var f = mid(1), g = mid(100);
  var s = 0;
  for (var i = 0; i < 50; i++) s += f(i) + g(1);
  return s + ":" + total;
}

// a recursive closure
function fibMaker() {
  var calls = 0;
  var fib = function (n) { calls++; return n < 2 ? n : fib(n - 1) + fib(n - 2); };
  return function (n) { var r = fib(n); return r + "/" + calls; };
}

// a closure called with `new`
function makeCtor(base) {
  var made = 0;
  function P(x) { made++; this.v = base + x; this.k = made; }
  return function (x) { var p = new P(x); return p.v * 10 + p.k; };
}

// a closure passed in and called in a loop (the callee changes after optimization)
function apply(f, n) { var a = 0; for (var i = 0; i < n; i++) a = f(a, i); return a; }
function useApply(m) {
  var seen = 0;
  var r1 = apply(function (a, i) { seen++; return a + i * m; }, 20);
  var r2 = apply(function (a, i) { seen += 2; return a ^ i; }, 20);
  return r1 + r2 + seen;
}

var out = [];
var cs = [makeCounter(1), makeCounter(2), makeCounter(3)];
var acc = 0;
for (var r = 0; r < 3000; r++) acc += drive(cs, 6);
out.push(acc, drive([makeCounter(5)], 10), drive(cs, 9));
var o = "";
for (var r2 = 0; r2 < 1500; r2++) o = outer();
out.push(o);
var fm = fibMaker(), fr = "";
for (var r3 = 0; r3 < 1500; r3++) fr = fm(6);
out.push(fr, fibMaker()(10));
var mc = makeCtor(7), cr = 0;
for (var r4 = 0; r4 < 3000; r4++) cr += mc(r4 & 15);
out.push(cr, makeCtor(1)(2));
var ua = 0;
for (var r5 = 0; r5 < 3000; r5++) ua += useApply(r5 & 3);
out.push(ua, useApply(2.5));
console.log(out.join(" "));
