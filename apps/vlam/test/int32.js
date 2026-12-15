// ToInt32 of any double in bit operations and Int32/Uint32 stores

const xs = [0, -0, 1.5, -1.5, 2 ** 31, -(2 ** 31), 2 ** 32 + 5, 2 ** 52 + 3, 2 ** 53 * 3, 1e20, -1e20, 2 ** 63, 2 ** 64 + 2 ** 12,
  1.8e308, Infinity, -Infinity, NaN, 4294967295.9, -4294967297.5, 1103515245 * 2147483647 + 12345]
function ops(x, y) { return [x & y, x | 0, x ^ y, x << 3, x >> 2, x >>> 1, ~x] }
const u = new Uint32Array(1), i = new Int32Array(1)
const out = []
for (let r = 0; r < 300; r++)
  for (const x of xs) {
    u[0] = x; i[0] = x
    if (r === 299) out.push(ops(x, 0x7fffffff).join(), u[0], i[0])
  }
console.log(out.join('\n'))
let s = 1234567
for (let k = 0; k < 2000; k++) s = (s * 1103515245 + 12345) & 0x7fffffff
console.log(s)

// in a loop MirJit compiles, of doubles a 64-bit conversion saturates
function big(a, n) { let t = 0; for (let i = 0; i < n; i++) t += (a[i % a.length] | 0) + (a[i % a.length] >>> 3); return t }
const huge = [1e20, -1e20, 2 ** 63, 2 ** 64 + 4096, 1.8e308, NaN, Infinity, 3.7]
for (let k = 0; k < 300; k++) big(huge, 16)
console.log(big(huge, 8))
