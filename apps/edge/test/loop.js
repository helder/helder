// microtasks before timers, timers by their delay, intervals cleared
const order = []
setTimeout(() => order.push('t20'), 20)
setTimeout(() => order.push('t0'), 0)
Promise.resolve().then(() => order.push('p1')).then(() => order.push('p2'))
queueMicrotask(() => order.push('q'))
let n = 0
const id = setInterval(() => {
  order.push('i' + ++n)
  if (n == 3) clearInterval(id)
}, 1)
const c = setTimeout(() => order.push('never'), 5)
clearTimeout(c)
order.push('sync')
setTimeout(() => console.log(order.filter(x => x[0] != 'i').join(' '), n), 50)
