// Relational compares on non-numbers after the number paths deopt (strings, objects, NaN, exceptions)
function cmp(a, b) { return b.n - a.n || (a.word < b.word ? -1 : a.word > b.word ? 1 : 0); }
var arr = [];
var s = 1;
for (var i = 0; i < 6000; i++) { s = (s * 1103515245 + 12345) & 0x7fffffff; arr.push({ word: "w" + (s % 3000), n: s % 5 }); }
arr.sort(cmp);
var h = 0; for (var j = 0; j < arr.length; j++) h = (h * 31 + arr[j].n + arr[j].word.charCodeAt(1)) | 0;
console.log(h, arr[0].word, arr[arr.length - 1].word);
// value form and every jump form, warmed on ints, then strings, mixed, NaN, undefined
function rel(a, b) {
  var r = (a < b ? 1 : 0) + (a <= b ? 2 : 0) + (a > b ? 4 : 0) + (a >= b ? 8 : 0);
  var x = a < b, y = a >= b;
  if (!(a < b)) r += 16;
  if (!(a <= b)) r += 32;
  if (!(a > b)) r += 64;
  if (!(a >= b)) r += 128;
  return r + (x ? 256 : 0) + (y ? 512 : 0);
}
function relk(a) { var r = 0; if (a < "m") r += 1; if (!(a >= "m")) r += 2; if (a > 5) r += 4; if (!(a <= 5)) r += 8; return r; }
var acc = 0;
for (var k = 0; k < 20000; k++) { acc += rel(k & 7, (k >> 3) & 7); acc += relk(k & 15); }
console.log(acc);
var vals = ["a", "b", "ab", "", "10", "9", 10, 9, NaN, undefined, null, true, 2.5, -0, 0, "x", { valueOf: function () { return 3; } }, [4]];
var out = [];
for (var rep = 0; rep < 40; rep++) for (var p = 0; p < vals.length; p++) for (var q = 0; q < vals.length; q++) {
  var v = rel(vals[p], vals[q]);
  if (rep === 0) out.push(v);
}
console.log(out.join(","));
var ko = []; for (var p2 = 0; p2 < vals.length; p2++) ko.push(relk(vals[p2]));
console.log(ko.join(","));
// valueOf side effects run once per compare, and in order; a throw propagates from compiled code
var log = [];
function mk(name, v) { return { valueOf: function () { log.push(name); return v; } }; }
for (var t = 0; t < 2000; t++) rel(t & 3, 2);
console.log(rel(mk("a", 1), mk("b", 2)), log.join(""));
var bad = { valueOf: function () { throw new Error("boom"); } };
var caught = 0;
for (var t2 = 0; t2 < 100; t2++) { try { rel(bad, 1); } catch (e) { caught++; } }
console.log(caught);
