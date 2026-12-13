// Random operations on arrays that start as doubles, words or new (a fixed
// seed): every result and the arrays' contents checked against node, in
// compiled loops and through collections (--dbl-arrays and its lanes).
var seed = 12345;
function rnd(n) {
  seed = (seed * 1103515245 + 12345) & 0x7fffffff;
  return (seed >> 8) % n;
}
function val(k) {
  switch (k) {
    case 0: return rnd(1000) * 0.25 - 100;
    case 1: return rnd(100) - 50;
    case 2: return 0 / 0;
    case 3: return -0;
    case 4: return 'w' + rnd(10);
    case 5: return null;
    case 6: return 1 / 0;
    default: return rnd(7) + 0.5;
  }
}
function fmt(x) {
  if (typeof x == 'number') return x !== x ? 'N' : x === 0 && 1 / x < 0 ? '-0' : String(x);
  return typeof x == 'string' ? x : String(x);
}
function digest(a) {
  var h = a.length, s = '';
  for (var i = 0; i < a.length; i++) {
    var x = a[i];
    if (typeof x == 'number' && x === x) h = (h * 31 + (x * 4 | 0)) | 0;
    else s += fmt(x).charAt(0);
  }
  return h + ':' + s;
}
function fresh(k) {
  if (k == 0) return [0.5, 1.5, 2.25];
  if (k == 1) return [1, 2, 3];
  if (k == 2) return [];
  var a = [];
  for (var i = 0; i < 5; i++) a.push(i * 0.75);
  return a;
}
function step(arrs, out) {
  var j = rnd(arrs.length), a = arrs[j], op = rnd(16), r = '';
  switch (op) {
    case 0: case 1: case 2: a.push(val(rnd(3) == 0 ? rnd(8) : 0)); break;
    case 3: if (a.length) a[rnd(a.length)] = val(rnd(8)); break;
    case 4: if (a.length) a[rnd(a.length)] = rnd(100) * 0.5; break;
    case 5: r = fmt(a.pop()); break;
    case 6: a[a.length + rnd(3)] = 1.25; break;
    case 7: if (a.length > 2) a.length = a.length - 1 - rnd(2); break;
    case 8: r = digest(a.slice(rnd(3))); break;
    case 9: r = String(a.indexOf(rnd(10) * 0.75)); break;
    case 10: arrs[j] = fresh(rnd(4)); break;
    case 11: { var s = 0; for (var i = 0; i < a.length; i++) { var x = a[i]; if (typeof x == 'number') s += x; } r = fmt(s); break; }
    case 12: { for (var i = 0; i < a.length; i++) if (typeof a[i] == 'number') a[i] = a[i] * 2 + 0.5; break; }
    case 13: r = digest(a.concat(arrs[rnd(arrs.length)])); break;
    case 14: { var m = a.map(function (x) { return typeof x == 'number' ? x * 0.5 : x; }); r = digest(m); break; }
    case 15: { var keep = []; for (var i = 0; i < 40; i++) keep.push({i: i, v: [i * 0.5]}); r = String(keep[rnd(40)].v[0]); break; }
  }
  if (r) out.push(op + '=' + r);
}
var arrs = [fresh(0), fresh(1), fresh(2), fresh(3)];
for (var round = 0; round < 60; round++) {
  var out = [];
  for (var n = 0; n < 200; n++) step(arrs, out);
  if (round % 6 == 5) console.log(round, out.length, out.slice(-3).join(' '), arrs.map(digest).join(' '));
}
