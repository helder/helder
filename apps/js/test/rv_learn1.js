function f(n) {
  var s = 0, t = 0;
  for (var r = 0; r < 2; r++) {
    t = t + 0.5;
    for (var i = 0; i < n; i++) s = (s + (i ^ r)) | 0;
  }
  return s + t;
}
console.log(f(__N__));
