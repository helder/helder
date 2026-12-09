// integers MirJit keeps as such: typed arrays' elements, bit operations,
// constants past 2^31, sums past 32 bits, and -0 kept apart from 0

function mix(n) {
  const a = new Uint32Array(16), b = new Int32Array(16), c = new Uint8Array(16)
  return run(a, b, c, new Float64Array(16), n)
}

function run(a, b, c, d, n) {
  let h = 0x9b05688c, s = 0, z = -0
  for (let i = 0; i < n; i++) {
    const k = i & 15
    a[k] = (h ^ (h << 13)) >>> 0
    b[k] = (a[k] | 0) - 7
    c[k] = a[k] + b[k]
    d[k] = a[k] + b[k] + 0.5
    h = (a[k] + b[k] + c[k] + 0xd192e819) >>> 0
    s += a[k] + b[k]
    z = z * 1
  }
  return [h, s, a[3], b[5], c[7], d[9], 1 / z]
}

// (a global replaced after the code first ran: the hint from the source no
// longer holds, the check behind it does)
function swapped(n) {
  const w = new Uint32Array(8)
  let x = 0
  for (let i = 0; i < n; i++) {
    w[i & 7] = (x + 0xfffffff0) >>> 0
    x = (w[(i + 3) & 7] ^ i) >>> 0
  }
  return x * 8 + (w[1] & 7)
}

let r = ''
for (let i = 0; i < 300; i++) r = mix(200)
console.log(r.join())
for (let i = 0; i < 300; i++) r = swapped(100)
console.log(r)
const real = Uint32Array
globalThis.Uint32Array = Int32Array
for (let i = 0; i < 20; i++) r = swapped(100)
console.log(r)
globalThis.Uint32Array = Float64Array
console.log(swapped(100))
globalThis.Uint32Array = real
console.log(swapped(100))
