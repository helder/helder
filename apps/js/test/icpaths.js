// Inline caches in optimized code (GET_ELEM_IC, SET_ELEM_IC, GET_PROP_IC, SET_PROP_IC): the paths only
// some data takes, each seen to give what the runtime gives
var out = [];

function mkPlainDict(b) { var o = {}; for (var i = 0; i < 12; i++) if (i % 4) o[i] = b + i; return o; }
// 0. young values stored into dense integer-keyed objects grown old, read back after collections
function fill(o, n, k) { for (var i = 0; i < n; i++) o[i] = { v: i * k }; }
var olds = []; for (var i = 0; i < 64; i++) olds.push(mkPlainDict(i));
var junk = []; for (var i = 0; i < 300000; i++) junk.push({ i: i }); junk = null;
var r = 0, bad = 0;
for (var n = 0; n < 150; n++) {
  for (var j = 0; j < olds.length; j++) fill(olds[j], 12, n);
  var g = []; for (var i = 0; i < 20000; i++) g.push({ a: i, b: i });
  for (var j = 0; j < olds.length; j++) for (var i = 0; i < 12; i++) { var x = olds[j][i]; if (!x || x.v !== i * n) bad++; else r += x.v; }
}
out.push(r, bad);

// 1. elements of arrays of two kinds (no single guard), at int and double indices: an integral double
// is that index (-0 is 0), any other double or out-of-range index is not an element
function sumAt(a, idx) {
  var s = 0;
  for (var k = 0; k < idx.length; k++) { var v = a[idx[k]]; s += v === undefined ? 1000 : v; }
  return s;
}
var ia = [1, 2, 3, 4, 5, 6, 7, 8];
var da = [0.5, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5];
var idxs = [0, 1, 2.0, 3, 1.5, -0, 7, 8, 2.5, -1, 4294967296, 6.0000001, 3.9999];
r = 0;
for (var n = 0; n < 3000; n++) r += sumAt(ia, idxs) + sumAt(da, idxs);
out.push(r);

// 2. a holey int array appended to and written with the int that is its hole's bits (the array then
// holds doubles), at a store that also sees a double array
function put(a, i, v) { a[i] = v; }
function runPut(n) {
  var t = 0, m = 1 << 31;
  for (var k = 0; k < n; k++) {
    var h = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]; h.length = 3; h[5] = 6; // ELEM_HOLEY_INT, with room
    var d = [0.5, 1.5];
    put(d, 0, 2.5); put(d, 2, 7);
    put(h, 6, 7); put(h, 7, m); put(h, 1, m); put(h, 8, 9);
    t += h.length + d.length + (h[7] === m ? 1 : 100) + (h[1] === m ? 1 : 100) + (3 in h ? 100 : 1) + d[2] + h[8];
  }
  return t;
}
out.push(runPut(3000));

// 3. dense integer-keyed plain objects: holes read through the prototype or as undefined; an object
// that is also a prototype keeps its elements elsewhere
var eproto = {}; eproto[4] = 40;
function mkDict(base) { var o = Object.create(eproto); for (var i = 0; i < 12; i++) if (i % 4) o[i] = base + i; return o; }
var d1 = mkDict(100), d2 = mkDict(200);
var asProto = mkDict(300); var child = Object.create(asProto);
function sumKeys(o, n) { var s = 0; for (var i = 0; i < n; i++) { var v = o[i]; s += v === undefined ? 1 : v; } return s; }
r = 0;
for (var n = 0; n < 2000; n++) r += sumKeys(d1, 14) + sumKeys(d2, 14);
out.push(r, sumKeys(asProto, 14), sumKeys(child, 14));
fill(asProto, 6, 3);
out.push(child[5].v, asProto[2].v);

// 4. a property read at one site on objects, arrays, strings, functions and prototype objects
Array.prototype.tag = 2; String.prototype.tag = 3; Function.prototype.tag = 4;
function Base() {} Base.prototype.tag = 5;
function Base2() {} Base2.prototype.tag = 6;
function Mid() {} Mid.prototype = Object.create(Base.prototype); // a prototype object, its tag inherited
function Mid2() {} Mid2.prototype = Object.create(Base2.prototype);
new Mid(); new Mid2();
class K1 {} class K2 {}
var fplain = function () {};
var fown = function () {}; fown.tag = 9;
var fprops = function () {}; fprops.other = 1;
Math.min.x = 1; Math.min.tag = 12; // a builtin function with its own
K2.tag = 11;
function sumTags(xs, n) { var s = 0; for (var k = 0; k < n; k++) for (var j = 0; j < xs.length; j++) s += xs[j].tag; return s; }
// (compiled by calls, so that the next call enters the code compiled for the receivers seen)
for (var k = 0; k < 50; k++) sumTags([{ tag: 1 }, [1], "s", fplain, Mid.prototype, Math.max], 100);
out.push(sumTags([{ tag: 1 }, [1], "s", fplain, Mid.prototype, Math.max], 3000));
// receivers the ways must tell apart
out.push(sumTags([Mid2.prototype, fown, fprops, K2, Object.create(Mid.prototype), Math.min, K1], 3000));
// a builtin function (no user function in the way: those cover it), told apart from another
function sumTags2(xs, n) { var s = 0; for (var k = 0; k < n; k++) for (var j = 0; j < xs.length; j++) s += xs[j].tag; return s; }
for (var k = 0; k < 50; k++) sumTags2([{ tag: 1 }, [1], "s", Math.max], 100);
out.push(sumTags2([Math.max, Math.min, parseInt, fown], 3000));

// 5. a field that only held one shape of object, stored through a site that sees two holders
function HA(v) { this.v = v; this.n = 1; }
function HB(v) { this.n = 2; this.v = v; }
function Pt(x, y) { this.x = x; this.y = y; }
function Pq(y, x) { this.y = y; this.x = x; }
function store(h, v) { h.v = v; }
function readx(h) { return h.v.x; }
function runStore(n) {
  var ha = new HA(new Pt(0, 0)), hb = new HB(new Pt(0, 1)), r = 0;
  for (var i = 0; i < n; i++) {
    store(ha, new Pt(i, 0)); store(hb, new Pt(i, 1));
    if (i === n - 5000) store(ha, new Pq(5, 77));
    r += readx(ha);
  }
  return r;
}
out.push(runStore(30000), runStore(30000));

console.log(out.join(" "));
