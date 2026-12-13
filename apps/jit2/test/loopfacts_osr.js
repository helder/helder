// An object not an array read by element in an inner loop that an exit's state
// resumes in, the outer loop's array locals then never proved (--loop-facts)
function mkrow(n) { var r = {}; r[0] = 'abc'; r[1] = 1000; for (var j = 2; j < n; j++) r[j] = j; return r; }
function f(a, n) {
  var out = 0;
  for (var i = 0; i < a.length; i++) {
    var ai = a[i];
    for (var j = 0; j < 3; j++) {
      var s = '';
      for (var k = 0; k < n; k++) s += typeof ai[k] + ',';
      if (i == a.length - 1 && j == 0) console.log(s);
    }
  }
}
var a = [];
for (var i = 0; i < 6; i++) a.push(mkrow(8));
f(a, 8);
