// GC sweep: survivors interleaved with garbage of mixed kinds and sizes (inline objects, objects
// with overflow properties, arrays with out-of-line storage, dictionaries, strings), old data
// that dies later, and structures that must survive many minor and major collections intact.
function Node(k, l, r) { this.k = k; this.l = l; this.r = r; this.s = 'n' + k; }

function build(d, k) {
  if (d === 0) return null;
  return new Node(k, build(d - 1, k * 2), build(d - 1, k * 2 + 1));
}
function sum(n) { return n === null ? 0 : n.k + n.s.length + sum(n.l) + sum(n.r); }

var keep = [];
var tree = build(14, 1);
var want = sum(tree);
var seed = 7;
function rnd(n) { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >>> 12) % n; }

for (var round = 0; round < 40; round++) {
  var junk = [];
  for (var i = 0; i < 20000; i++) {
    var t = rnd(6), v;
    if (t === 0) v = { a: i, b: round };
    else if (t === 1) { v = {}; for (var j = 0; j < 12; j++) v['p' + j] = j; }
    else if (t === 2) { v = []; for (var j = 0; j < 40; j++) v.push(j * 0.5); }
    else if (t === 3) { v = new Map(); v.set(i, round); }
    else if (t === 4) v = 'str' + i + ':' + round;
    else { v = new Array(100); v[99] = { x: i }; }
    if (rnd(50) === 0) keep.push(v); else junk.push(v);
  }
  if (round % 5 === 4) {
    // Old data dies: drop half the survivors and replace a subtree.
    keep = keep.filter(function (_, i) { return i % 2 === 0; });
    tree.l = build(13, 2);
  }
  junk = null;
}

var kinds = [0, 0, 0, 0, 0, 0];
for (var i = 0; i < keep.length; i++) {
  var v = keep[i];
  if (typeof v === 'string') kinds[4]++;
  else if (v instanceof Map) kinds[3] += v.size;
  else if (Array.isArray(v)) kinds[v.length === 100 ? 5 : 2] += v.length === 100 ? v[99].x >= 0 : v[39] === 19.5;
  else if ('a' in v) kinds[0] += v.b >= 0;
  else kinds[1] += v.p11 === 11;
}
console.log(keep.length, kinds.join(','));
console.log(sum(tree) === want, sum(tree));
