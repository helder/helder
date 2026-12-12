function run(s, n) { var h = 0; for (var k = 0; k < n; k++) for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; return h; }
var s = "the quick brown fox jumps over the lazy dog, again and again and again";
run(s, 10); var t0 = performance.now(); var r = run(s, __N__ / 70); console.log(r, Math.round((performance.now() - t0) * 10) / 10);
