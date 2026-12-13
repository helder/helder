function f(a, b) { "use strict"; return (this && this.k) + ":" + a + ":" + b; }
var o = {k: 7};
console.log(f.call(o, 1, 2), f.apply(o, [3, 4]), f.apply(o), f.apply(null, [1, , 3]), Math.max.apply(null, [3, 9, 2]), f.call(o));
try { f.apply(o, 5); } catch (e) { console.log(e instanceof TypeError); }
try { throwing.apply(null, []); } catch (e) { console.log(e.message); }
function throwing() { throw new Error("from apply"); }
