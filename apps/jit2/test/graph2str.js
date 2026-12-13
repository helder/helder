// --graph2 (E35): String.prototype's methods read in Graph's code, the
// receiver tested a string; another receiver at the same site exits.
function codes(s, n) {
  let h = 0
  for (let i = 0; i < n; i++) h = (h * 31 + s.charCodeAt(i % s.length)) | 0
  return h
}
let t = 0
for (let r = 0; r < 200; r++) t = (t + codes("hello world " + r, 40)) | 0
console.log(t)
function up(xs) {
  let out = ""
  for (let i = 0; i < xs.length; i++) out += xs[i].toUpperCase()
  return out
}
let u = ""
for (let r = 0; r < 100; r++) u = up(["ab", "cd", r % 2 ? "ef" : "gh"])
console.log(u)
const fake = {toUpperCase() { return "!" }, length: 1}
console.log(up(["x", fake, "y"]))
