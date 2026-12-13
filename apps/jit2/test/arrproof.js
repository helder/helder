// loops whose locals are read as arrays: the entry test, and what makes it fail
function sum(a) { var s = 0; for (var i = 0; i < a.length; i++) s = (s + a[i]) | 0; return s; }
var arr = [1, 2, 3, 4, 5], like = {length: 3, 0: 10, 1: 20, 2: 30}, str = "abc";
var out = [];
for (var r = 0; r < 300; r++) out.push(sum(arr));
out.push(sum(like), sum(str), sum(arr), sum([]), sum(like));
// the local made something else inside the loop
function swap(a, n) { var s = 0; for (var i = 0; i < a.length && i < n; i++) { s = (s + a[i]) | 0; if (i == 3) a = {length: 9, 4: 100, 5: 200}; } return s; }
for (var r = 0; r < 200; r++) out.push(swap([1, 2, 3, 4, 5, 6, 7], 7));
// a named property added inside the loop, and holes
function tag(a) { var s = 0; for (var i = 0; i < a.length; i++) { s = (s + (a[i] | 0)) | 0; if (i == 2) a.extra = 1; } return s + ":" + a.extra; }
for (var r = 0; r < 200; r++) out.push(tag([1, 2, 3, 4, 5]));
var holes = [1, , 3]; holes[6] = 7;
out.push(tag(holes));
// nested loops over an array of arrays, one row not an array
function grid(g) { var s = 0; for (var i = 0; i < g.length; i++) { var row = g[i]; for (var j = 0; j < row.length; j++) s += row[j]; } return s; }
var g = [[1, 2], [3, 4, 5], [6]];
for (var r = 0; r < 300; r++) out.push(grid(g));
g.push("78"); out.push(grid(g));
g[1] = {length: 2, 0: 0.5, 1: 0.25}; out.push(grid(g));
// writes through the local
function fill(a, v) { for (var i = 0; i < a.length; i++) a[i] = v + i; return a.join(","); }
for (var r = 0; r < 200; r++) out.push(fill([0, 0, 0], r));
out.push(fill({length: 2, join: function () { return this[0] + "/" + this[1]; }}, 5));
var t = 0; for (var k = 0; k < out.length; k++) t = (t * 31 + String(out[k]).length + (typeof out[k] == "number" ? out[k] : 0)) | 0;
console.log(out.length, t, [out[300], out[301], out[302], out[303], out[304], out[305]].join(" "), out[out.length - 1], out[out.length - 202]);
