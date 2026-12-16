// allocation-heavy: exercises the collector (the test runs it with a small young space too)
function Node(v, next) { this.v = v; this.next = next; }
var list = null;
for (var i = 0; i < 20000; i++) list = new Node(i, list);
var s = 0;
for (var n = list; n !== null; n = n.next) s += n.v;
console.log(s);
function tree(d) { return d === 0 ? { l: null, r: null } : { l: tree(d - 1), r: tree(d - 1) }; }
function count(t) { return t.l === null ? 1 : count(t.l) + count(t.r); }
var total = 0;
for (var k = 0; k < 20; k++) total += count(tree(10));
console.log(total);
var keep = [];
for (var i = 0; i < 5000; i++) { keep.push([i, "s" + i, { i: i }]); }
var ck = 0;
for (var i = 0; i < keep.length; i++) ck += keep[i][0] + keep[i][2].i + keep[i][1].length;
console.log(ck);
var strs = [];
for (var i = 0; i < 3000; i++) strs.push("x" + i + "y");
console.log(strs[2999], strs.length);
function mk(i) { var x = i; return function () { return x * 2; }; }
var cs = [];
for (var i = 0; i < 3000; i++) cs.push(mk(i));
var cv = 0;
for (var i = 0; i < cs.length; i++) cv += cs[i]();
console.log(cv);
