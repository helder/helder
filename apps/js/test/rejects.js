// an unhandled rejection ends the program before its timers: exit code 1
setTimeout(() => console.log('never'), 10)
Promise.reject(new Error('nope'))
console.log('sync')
