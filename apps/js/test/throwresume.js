// a setter's compiled code that bails mid-way into what then throws: the
// interpreter that finishes it lets the throw go to the caller's catch, once
class G { constructor() { this.log = 0 } }
class H extends G { set w(x) { if (x === 13) throw new Error('w ' + x); this._v = -x } get w() { return this._v } }
function run(g, h, k) {
  try { h.w = k } catch (e) { g.log += 100 }
  return h.w
}
const g = new G(), h = new H()
let t = 0
for (let k = 0; k < 400; k++) t += run(g, h, k % 20)
for (let k = 0; k < 50; k++) t += run(g, h, k)
console.log(t, g.log)
