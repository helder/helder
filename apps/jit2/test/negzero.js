// -0 through +, -, * after int warmup; deopts in the middle of the expression
function f(p, q, arr) { var a = (p & 7) - 4; var b = q & 1; var m = a * b + a * b; var n = a * b - 0; var t = arr[q & 3] | 0; var k = a * b; return [1 / m, 1 / n, 1 / k, t, (m & 3) + (k >> 1)]; }
var r = 0, A = [1, 2, 3, 4];
for (var i = 0; i < 20000; i++) r += f(i, 1, A)[4];
var B = [1.5, 2, 'x', 4];
console.log(r, JSON.stringify([f(0, 0, A), f(1, 0, A), f(5, 0, A), f(0, 0, B), f(3, 2, B)].map(x => x.map(String))));
