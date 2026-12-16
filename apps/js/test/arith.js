// arithmetic, conversions and comparisons on ints, doubles and the edges between them
function add(a, b) { return a + b; }
function sub(a, b) { return a - b; }
function mul(a, b) { return a * b; }
function div(a, b) { return a / b; }
function mod(a, b) { return a % b; }




console.log(add(2147483647, 1), sub(-2147483648, 1), mul(65536, 65536), mul(-1, 0), 1 / mul(-1, 0), 1 / mul(0, -5));
console.log(div(7, 2), div(1, 0), div(-1, 0), div(0, 0), mod(7, 3), mod(-7, 3), mod(7, -3), mod(5.5, 2), 1 / mod(-4, 2));
console.log(1 | 0, 2147483648 | 0, 4294967295 | 0, -1 >>> 0, -1 >>> 28, 1 << 31, 1 << 32, -16 >> 2, 1e20 | 0, NaN | 0);
console.log(5 & 3, 5 | 3, 5 ^ 3, ~5, ~-1, ~2147483647);
console.log(1 < 2, 2 < 1, 1 <= 1, 0.5 < 1, NaN < 1, NaN >= 1, 1 === 1, 1 === 1.0, 0 === -0, NaN === NaN, 1 !== 2);
console.log(-0 === 0, -(0), -(-2147483648), -(5), +true, -true);
var big = 1;
for (var k = 0; k < 40; k++) big = big * 2;
console.log(big, big + 1, big - big);
var c = 0;
for (var j = 2147483640; j < 2147483650; j++) c = c + j;
console.log(c);
console.log(7 + "x", "x" + 7, 1 + 2 + "3", "3" * "4", "10" / 4, true + 1, null + 1, undefined + 1);
console.log(1 == "1", null == undefined, null == 0, "" == 0, "a" < "b", "b" < "a", 0.1 + 0.2);

// int modulo by constants (powers of two: low bits), negative dividends included
var mods = [];
for (var i = -9; i < 10; i++) mods.push(i % 4, i % 8, i % 3, i % 1);
console.log(mods.join(" "));
var ms = 0;
for (var i = -1000; i < 1000; i++) ms += i % 16 + (i % 7) * 3;
console.log(ms);
