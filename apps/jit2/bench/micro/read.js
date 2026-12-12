function mk(k, v) { if (k == 0) return {x: v, y: 1}; }
var objs = [mk(0,1), mk(0,2), mk(0,3), mk(0,4)];
function run(objs, n) {
  var s = 0;
  for (var i = 0; i < n; i++) s += objs[i % 4].x;
  return s;
}
run(objs, 1000);
var t0 = performance.now();
var s = run(objs, __N__);
var t1 = performance.now();
console.log(s, Math.round((t1 - t0) * 10) / 10);
