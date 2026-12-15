// `while (true)` with breaks, `if (false)` arms, and `===` against null, undefined, booleans and objects
var K = {};
function walk(list, stop) {
  var n = 0, s = 0, u = 0, b = 0, k = 0;
  while (true) {
    if (list === null) break;
    if (list.v === undefined) u++;
    if (list.v === true) b++;
    if (list.v !== false) s++;
    if (list.v === K) k++;
    if (false) s += 1000;
    if (n++ === stop) break;
    list = list.next;
  }
  return n + ':' + s + ':' + u + ':' + b + ':' + k;
}
var vals = [1, true, false, undefined, null, K, 'x', 2.5, {}, NaN];
var list = null;
for (var i = 0; i < 30; i++) list = {v: vals[i % vals.length], next: list};
var out = [];
for (var r = 0; r < 400; r++) out.push(walk(list, r % 35));
console.log(out.slice(0, 3).join(' '), out.slice(-3).join(' '), walk(null, 0), walk({v: 1.5, next: null}, 9));
