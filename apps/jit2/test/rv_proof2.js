// loop-entry array proof: what test/arrproof.js leaves out
var out = [];
// 1. array and non-array alternate call by call, many times (exits, memo, recompiles)
function sum(a) { var s = 0; for (var i = 0; i < a.length; i++) s = (s + (a[i] | 0)) | 0; return s; }
var arr = [1, 2, 3, 4, 5], str = "12345", like = {length: 2, 0: 7, 1: 8};
var t = 0; for (var r = 0; r < 30000; r++) t = (t + sum(r % 3 == 0 ? arr : r % 3 == 1 ? str : like)) | 0; out.push(t);
// 2. the header is the function's first op
function head0(a, i, s) { while (i < a.length) { s = (s + a[i]) | 0; i++; } return s; }
for (var r = 0; r < 300; r++) t = (t + head0(arr, 0, 0)) | 0; out.push(t, head0(like, 0, 0), head0(str, 0, 0), head0(arr, 0, 0));
// 3. a callee changes the array under the loop: a named property, then a prototype's shape
function tagIt(a, i) { if (i == 3) a.tag = i; return 1; }
function protoIt(a, i) { if (i == 2) { var T = function () {}; T.prototype = a; return new T().length; } return 1; }
function under(a, f) { var s = 0; for (var i = 0; i < a.length; i++) { s = (s + a[i] * f(a, i)) | 0; } return s + ":" + a.length + ":" + a.tag; }
for (var r = 0; r < 300; r++) out.push(under([1, 2, 3, 4, 5, 6], tagIt), under([1, 2, 3, 4, 5, 6], protoIt));
// 4. two array locals in one loop, either one something else; one reassigned to an array, to a string
function two(a, b) { var s = 0; for (var i = 0; i < a.length; i++) { s = (s + a[i] + (b[i] | 0)) | 0; if (i == 1) b = a; if (i == 3) b = "9999999"; } return s; }
for (var r = 0; r < 300; r++) out.push(two(arr, [5, 5, 5, 5, 5]));
out.push(two(arr, like), two(like, arr), two(str, arr) + "", two(arr, str));
// 5. first non-array arrives deep in a recursion, and mid-loop in a long-running loop (a region's entry)
function deep(g, d) { var s = 0; for (var i = 0; i < g.length; i++) { var x = g[i]; s = (s + (d > 0 && typeof x != "number" ? deep(x, d - 1) : x | 0)) | 0; } return s; }
var tree = [1, [2, [3, [4, "56", {length: 1, 0: 9}]]], 7];
for (var r = 0; r < 300; r++) out.push(deep(tree, 5));
function mid(rows, n) { var s = 0; for (var k = 0; k < n; k++) { var a = rows[k & 7]; for (var i = 0; i < a.length; i++) s = (s + (a[i] | 0)) | 0; } return s; }
var rows = [[1], [2, 3], [4], [5], [6], [7], [8], [9]];
out.push(mid(rows, 5000)); rows[5] = {length: 2, 0: 100, 1: 200}; out.push(mid(rows, 5000)); rows[6] = "ab"; out.push(mid(rows, 50) + "");
// 6. a string's loop that also writes elements of another local; the array grows and shrinks in the loop
function codes(s, o) { for (var i = 0; i < s.length; i++) o[i] = s.charCodeAt(i); return o.length; }
for (var r = 0; r < 3000; r++) t = (t + codes("hello", [])) | 0; out.push(t);
function grow(a) { var s = 0; for (var i = 0; i < a.length; i++) { if (a.length < 40) a.push(i); if (i == 30) a.length = 33; s = (s + a[i]) | 0; } return s + ":" + a.length; }
for (var r = 0; r < 300; r++) out.push(grow([1, 2, 3]));
// 7. an exception leaves the loop; the loop entered again
function thrower(a) { var s = 0; for (var i = 0; i < a.length; i++) { if (a[i] === null) throw new Error("n" + i); s += a[i]; } return s; }
for (var r = 0; r < 300; r++) { try { out.push(thrower(r % 5 == 0 ? [1, null] : [1, 2])); } catch (e) { out.push(e.message); } }
var h = 0; for (var k = 0; k < out.length; k++) h = (h * 31 + String(out[k]).length + (typeof out[k] == "number" ? out[k] : String(out[k]).charCodeAt(0))) | 0;
console.log(out.length, h, out[0], out[1], out[2], out[3], out[4], out[5], out[out.length - 1]);
