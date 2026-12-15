// loop counters with typed-array work, so MirJit compiles them with IntForm
function run(start, end, step, a) {
  let s = 0
  for (let i = start; i < end; i += step) s = (s + (a[i & 7] ^ i)) | 0
  return s
}
function upto(start, end, a) {
  let s = 0, last = 0
  for (let i = start; i <= end; i++) {
    s = (s + a[i & 7]) | 0
    last = i
  }
  return [s, last]
}
function wide(start, end) {
  let s = 0
  for (let i = start; i < end; i++) s += i
  return s
}
const a = new Uint32Array(8).map((_, i) => i * 0x9e3779b9)
const out = []
for (let k = 0; k < 300; k++) {
  out.push(run(0, 64, 1, a), run(-5, 10, 1, a), run(0, 10, 0.5, a))
  out.push(run(2 ** 31 - 3, 2 ** 31 + 3, 1, a), run(0, NaN, 1, a))
  out.push(upto(2 ** 52 - 3, 2 ** 52 + 1, a).join())
  out.push(upto(-3, 3, a).join(), wide(2 ** 53 - 4, 2 ** 53 - 1))
}
console.log(out.slice(-8).join('\n'))
console.log(new Set(out).size)
