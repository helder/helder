function g(o, n) {
  var s = 0;
  for (var r = 0; r < 1; r++) {
    s = s + o.a;
    for (var i = 0; i < n; i++) { s = s + i * 0.5; if (s > 1000000) s = s - 1000000; }
  }
  return s;
}
console.log(g({a: 0.5}, __N__));
