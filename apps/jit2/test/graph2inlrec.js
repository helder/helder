// --graph2 --graph2-inline (E38): recursion through inlinable callees, direct
// and mutual, and a callee that calls back into its caller.
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2) }
function even(n) { return n === 0 ? true : odd(n - 1) }
function odd(n) { return n === 0 ? false : even(n - 1) }
function twice(f, x) { return f(f(x)) }
function inc(x) { return x + 1 }
function deep(n) { return n <= 0 ? 0 : twice(inc, deep(n - 1)) }
let s = 0
for (let k = 0; k < 40; k++) s += fib(15)
console.log(s)
let e = 0
for (let k = 0; k < 300; k++) if (even(k % 50)) e++
console.log(e, even(101), odd(77))
let d = 0
for (let k = 0; k < 200; k++) d += deep(20)
console.log(d, deep(500))
