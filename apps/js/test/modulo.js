// a % b in compiled code: exact for fractions (fmod's), a zero of a's sign, b zero, infinities, large quotients
function f(a, b) { let t = []; for (let i = 0; i < 40; i++) { const x = a + i * 0.37, y = b - i; t.push(x % y, (x | 0) % (y | 0), -i % 3, i % -2, 1 / (-4 % 2), 1 / (-0 % 5), 7 % 0, Infinity % 3, 5 % Infinity, -2147483648 % -1, 2147483647 % 3, 1e20 % 7, 0.1 % 0.01); } return t; }
let r = [];
for (let k = 0; k < 100; k++) r.push(f(k * 1.5 - 50, k + 3).join(","));
let s = 0; for (let k = 0; k < 2000; k++) s += k % Math.sqrt(k + 2);
r.push(s);
console.log(r.join("\n"));
function g(a, b) { return a % b; }
const z = []; for (let i = 0; i < 300; i++) z.push(1 / g(-4, 2), 1 / g(-0, 5), g(-6.5, 3)); console.log(z.slice(-3).join(','));
