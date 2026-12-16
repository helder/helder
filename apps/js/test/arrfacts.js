// arrays known by their shape across loop iterations: length changes,
// named properties added, the array replaced or made a non-array
function sum(a, n) { var s = 0; for (var r = 0; r < n; r++) for (var i = 0; i < a.length; i++) s += a[i]; return s; }
function grow(a, n) { for (var i = 0; i < n; i++) { a[a.length] = i; if (i == 20) a.extra = 1; a[0] = a[0] + a.length; } return a[0] + a.length; }
function swap(xs, n) { var s = 0; for (var i = 0; i < n; i++) { var a = xs[i & 1]; s += a.length + (a[0] | 0); } return s; }
for (var k = 0; k < 3; k++) {
  console.log(sum([1, 2.5, 3], 50), sum([], 5));
  console.log(grow([1, 2], 40));
  console.log(swap([[1, 2, 3], {length: 7, 0: 9}], 100), swap([[4], "abc"], 50));
  var a = [1, 2, 3];
  a.length = 1;
  console.log(sum(a, 10));
}
