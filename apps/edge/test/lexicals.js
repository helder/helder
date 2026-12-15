// a script's let, const and class written from compiled functions: numbers, references, before their declaration, const
let n = 0, s = 'a'
const k = 1
function put(i) { n += i; s = i & 1 ? 'odd' : {i}; return n }
function early() { try { late = 1; return 'no' } catch (e) { return e.constructor.name } }
function fixed() { try { k = 2; return 'no' } catch (e) { return e.constructor.name } }
const out = []
for (let i = 0; i < 400; i++) out.push(put(i), early(), fixed())
let late = 0
for (let i = 0; i < 400; i++) late = put(i)
console.log(n, JSON.stringify(s), out.slice(0, 6).join(), out.length, late, k, early(), fixed())
