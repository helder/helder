// object literals made in a loop that calls (a MirJit body): their fields defined by SlotsJit's stub, the
// literal's shape changing as its values do, a duplicate key among them, a getter's made by a call
function key(s) { return s % 97 }
function extra(o, i) { return {...o, extra: {deep: i, get twice() { return this.deep * 2 }}} }
function make(n) {
  const out = []
  let s = 12345
  for (let i = 0; i < n; i++) {
    s = (s * 1103515245 + 12345) & 0x7fffffff
    const o = i % 5 == 0 ? {key: key(s), idx: i, tag: 'five'} : {key: key(s), idx: i}
    if (i % 7 == 0) out.push(extra(o, i))
    else out.push({key: o.key, idx: o.idx, key2: o.key, idx: -o.idx})
  }
  return out
}
let t = 0
for (let r = 0; r < 40; r++) {
  const a = make(300)
  for (const o of a) t += o.key + o.idx + (o.extra ? o.extra.twice : 0) + (o.tag ? 1 : 0)
}
console.log(t, JSON.stringify(make(8)))
