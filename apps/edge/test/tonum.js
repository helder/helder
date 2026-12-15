const xs = ['42', '-3.5', '.5', '5.', '-0', '007', '.', '-.', '-', '', ' 12 ', '1e3', '0x1f', '123456789012345678', '1.2.3', '12a', 'Infinity', '-.5']
for (const x of xs) console.log(JSON.stringify(x), Object.is(+x, -0) ? '-0' : +x)
class A {}
class B extends A {}
function F() {}
const bound = F.bind(null)
const odd = function () {}
Object.defineProperty(odd, Symbol.hasInstance, {value: v => v === 1})
console.log(new B instanceof A, new B instanceof B, new A instanceof B, new F instanceof F, new F instanceof bound, 1 instanceof odd, {} instanceof odd, [] instanceof Array, 3 instanceof F)
try { ({}) instanceof (() => {}) } catch (e) { console.log(e.constructor.name) }
const ds = ['0.1', '0.3', '123456789.012345', '9007199254740.993', '1.7976931348623157', '0.000000000000001', '3.14159', '-2.5e-3', '99999.99999']
for (const x of ds) console.log(x, +x, +x === parseFloat(x))
let r = 1
for (let i = 0; i < 2000; i++) {
  r = (r * 16807) % 2147483647
  const x = (r / 2147483647 * 10 ** (r % 9)).toFixed(r % 12)
  if (+x !== parseFloat(x)) console.log('off', x)
}
const ps = ['1234', '  -12px', '+7', '0x1F', '0X1f', '0x', '-0x10', 'z', '', '12345678901234567890', '0b11', '9007199254740993']
for (const x of ps) console.log(x, parseInt(x), parseInt(x, 16), parseInt(x, 2), parseInt(x, 37), parseFloat(x))
console.log(Number.parseInt === parseInt, parseInt.length, parseInt.name, parseFloat.length)
