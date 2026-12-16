// Bitwise ops with constant doubles (ToInt32 computed at compile time) and identity operands
function f(x) {
  return [x & 0xffffffff, x | 4294967296, x ^ 4294967297, x & -1, x ^ 0, x | 2.5, x & -2.5,
          x & NaN, x | Infinity, x ^ 1e20, x & -0, x | 2147483648, x & 0x1ffffffff, (x + 0x7ed55d16) & 0xffffffff];
}
var acc = 0, last;
for (var i = 0; i < 200000; i++) { last = f(i * 7919 - 500000); acc = (acc + last[0] + last[1] + last[2] + last[11] + last[13]) | 0; }
console.log(acc, last.join(","));
console.log(f(2147483647).join(","), f(-2147483648).join(","), f(0).join(","));
var g = function (x) { return (x * 1.5) & 0xffffffff; };
for (var i = 0; i < 100000; i++) acc = (acc + g(i * 100003)) | 0;
console.log(acc, g(3e9), g(-7.75), g(NaN));
