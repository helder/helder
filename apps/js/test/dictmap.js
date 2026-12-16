// Objects used as maps: past a few dozen keys they become dictionaries.
// Reads of early (inline) slots, absent keys that appear later, and writes
// stay right while keys keep being added.
function get(o, k) { return o[k]; }
function first(o) { return o.a; }
function late(o) { return o.k40; }
function run(n) {
  var o = {a: 1, b: 2};
  var seen = 0, firsts = 0, lates = 0;
  for (var i = 0; i < n; i++) {
    if (late(o) === undefined) lates++;
    o["k" + i] = i;
    firsts += first(o);
    o.b = o.b + 1;
    seen += get(o, "k" + (i >> 1));
  }
  return [seen, firsts, lates, o.b, o.k40, o.k1000, Object.keys(o).length].join(" ");
}
console.log(run(100));
console.log(run(3000));
var m = Object.create(null), total = 0;
for (var r = 0; r < 3; r++)
  for (var i = 0; i < 500; i++) {
    var c = m["w" + (i % 97)];
    if (c === undefined) m["w" + (i % 97)] = 1; else m["w" + (i % 97)] = c + 1;
    total++;
  }
console.log(total, m.w0, m.w96, m.w97);
function P() { this.x = 1; }
for (var i = 0; i < 40; i++) P.prototype["m" + i] = i;
var p = new P();
console.log(p.m0 + p.m39, p.x);
