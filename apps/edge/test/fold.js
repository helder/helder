// Math.max and min over many arguments and spread arrays; Array.from of array-likes
const nums = Array.from({length: 16}, (_, i) => i), mixed = [3, '9', 1], zeros = [0, -0], holes = [1, , 3]
function f(a) { return [Math.max(...a), Math.min(...a)] }
function g(x) { return [Math.max(1, x, 3, 2), Math.min(4, x, 3, 2), Math.max(), Math.min()] }
const out = []
for (let i = 0; i < 300; i++) {
  out.push(f(nums), f(mixed), f(zeros).map(z => Object.is(z, -0)), f(holes), f([1, NaN, 2]), g(i & 7), g(-0).map(z => Object.is(z, -0)))
}
console.log(JSON.stringify(out.slice(0, 7)), out.length)
const o = {length: 4}
console.log(Array.from(o, (v, k) => { if (k == 1) o[2] = 'x'; return v }))
Object.prototype[3] = 'p'
console.log(Array.from({length: 5}))
delete Object.prototype[3]
console.log(Array.from({length: 3, 1: 7}, x => x), Array.from({length: 3}, (_, k) => k * 2).concat([1]))
