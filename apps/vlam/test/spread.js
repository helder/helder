// spread into array literals: plain arrays copied, holes, other iterables, a changed iterator
const a = [1, 2, 3], b = ['x', {y: 1}], h = [1, , 3], s = new Set([4, 5])
console.log(JSON.stringify([[...a], [...b], [...a, ...b], [0, ...a, 9], [...h], [...s], [...'ab'], [...a, ...s], [, ...a], [...[]], [...a, ...[]]]))
const c = [...a]; c.push(4); console.log(a.length, c.length, [...h].hasOwnProperty(1))
Array.prototype[Symbol.iterator] = function* () { yield 42 }
console.log([...a].join())
