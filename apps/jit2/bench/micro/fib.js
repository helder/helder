function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
var t0 = performance.now(); var s = 0; for (var i = 0; i < __N__ / 1000000; i++) s += fib(22); console.log(s, Math.round((performance.now() - t0) * 10) / 10);
