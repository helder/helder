// MirJit's deopt feedback: reads guessed number or ref, guessed again after a bail

function twice(v) { return v * 2 }

function make(k) {
  return n => {
    let s = 0
    for (let i = 0; i < n; i++) s += twice(k) + i
    return s
  }
}

function sum(a, n) {
  let s = 0
  for (let i = 0; i < n; i++) s += twice(a[i % a.length])
  return s
}

function first(a, n) {
  let o
  for (let i = 0; i < n; i++) o = a[i % a.length]
  return o
}

const f = make(3), g = make('4')
let t = 0
for (let i = 0; i < 300; i++) t += f(100)
for (let i = 0; i < 300; i++) t += g(100)
for (let i = 0; i < 300; i++) t += f(100)
console.log(t)

let p = 0
for (let i = 0; i < 300; i++) p += sum([1, 2, 3], 50)
for (let i = 0; i < 300; i++) p += sum(['1', '2'], 50)
for (let i = 0; i < 300; i++) p += sum([4, '5'], 50)
console.log(p)

let q = 0
for (let i = 0; i < 300; i++) q += first([1, 2, 3], 50)
for (let i = 0; i < 300; i++) q += first([{}, 2], 50)
for (let i = 0; i < 300; i++) q += first([1, 2, 3], 50)
console.log(q)
