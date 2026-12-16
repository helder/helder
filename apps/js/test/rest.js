// rest parameters: the arguments past the named ones, as an array
function f(a, ...r) { return a + r.length + (r.length ? r[r.length-1] : 0); }
console.log(f(1), f(1, 2), f(1, 2, 3, 4));
function g(...xs) { var s = 0; for (var i = 0; i < xs.length; i++) s += xs[i]; return s; }
console.log(g(), g(1,2,3));
