// calls, recursion, arguments and globals
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function ack(m, n) { return m === 0 ? n + 1 : n === 0 ? ack(m - 1, 1) : ack(m - 1, ack(m, n - 1)); }
function three(a, b, c) { return a + b + c; }
function noArgs(a, b) { return a === undefined && b === undefined; }
function extra(a) { return a; }
var counter = 0;
function bump() { counter = counter + 1; return counter; }
console.log(fib(25), ack(2, 3), noArgs(), extra(1, 2, 3));
for (var i = 0; i < 5; i++) bump();
console.log(counter);
function deep(n) { return n === 0 ? 0 : 1 + deep(n - 1); }
console.log(deep(5000));
function even(n) { return n === 0 ? true : odd(n - 1); }
function odd(n) { return n === 0 ? false : even(n - 1); }
console.log(even(100), odd(7));
