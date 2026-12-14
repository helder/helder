// --graph2 --graph2-inline (E38): an inlined callee that throws, caught in the
// caller and further out, after the caller was compiled without seeing it.
function check(x) {
  if (x > 1000) throw new RangeError('big ' + x)
  return x + 1
}
function get(o) { return o.v.w }
function run(n, base) {
  let s = 0
  for (let i = 0; i < n; i++) {
    try { s += check(base + i) } catch (e) { s -= 1 }
  }
  return s
}
function outer(n, base) { let s = 0; for (let i = 0; i < n; i++) s += check(base + i); return s }
let r = 0
for (let k = 0; k < 300; k++) r += run(20, k)
console.log(r, run(20, 990))
try { for (let k = 0; k < 300; k++) r += outer(20, k * 4) } catch (e) { console.log(e.name, e.message, r) }
function reads(os) { let s = 0; for (let i = 0; i < os.length; i++) s += get(os[i]); return s }
const os = [{v: {w: 1}}, {v: {w: 2}}]
for (let k = 0; k < 300; k++) r += reads(os)
try { reads([{v: {w: 1}}, {v: null}]) } catch (e) { console.log(e instanceof TypeError, r) }
