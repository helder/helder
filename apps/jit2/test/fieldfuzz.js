// Random reads and writes of objects' fields that start as ints, doubles or
// anything (a fixed seed): fields widen and objects migrate while compiled
// loops read and write them, through collections; every result checked
// against node (--field-reps, --raw-fields and their lanes).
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
    case 7: return {k: rnd(9)};
    default: return rnd(7) + 0.5;
  }
}
// (mostly numbers, now and then anything)
function num() { return val(rnd(40) < 38 ? [0, 1, 8, 0, 1, 8, 3, 2, 6][rnd(9)] : rnd(9)); }
function fmt(x) {
  if (typeof x == 'number') return x !== x ? 'N' : x === 0 && 1 / x < 0 ? '-0' : String(x);
  if (x !== null && typeof x == 'object') return 'o' + x.k;
  return typeof x == 'string' ? x : String(x);
}
function A(a, b, c) { this.a = a; this.b = b; this.c = c; }
function B(a, b) { this.a = a; this.b = b; this.d = 0.5; this.e = 1; }
var objs = [];
for (var i = 0; i < 60; i++) objs.push(i % 3 == 2 ? new B(num(), num()) : new A(num(), num(), num()));
var names = ['a', 'b', 'c', 'd', 'e', 'f'];
// (compiled loops over the objects: reads, arithmetic, writes)
function sumA(os) {
  var h = 0, s = '';
  for (var i = 0; i < os.length; i++) {
    var x = os[i].a;
    if (typeof x == 'number') { if (x === x) h = (h * 31 + (x * 4 | 0)) | 0; else s += 'N'; }
    else s += fmt(x).charAt(0);
  }
  return h + s;
}
function bump(os, d) {
  for (var i = 0; i < os.length; i++) {
    var o = os[i];
    if (typeof o.b == 'number') o.b = o.b * 0.5 + d;
    if (typeof o.a == 'number' && typeof o.b == 'number') o.a = o.a - o.b;
  }
}
function digest(o) {
  var r = '';
  for (var k in o) r += k + '=' + fmt(o[k]) + ';';
  return r;
}
var out = [];
for (var step = 0; step < 400; step++) {
  var op = rnd(10), o = objs[rnd(objs.length)];
  switch (op) {
    case 0: case 1: o[names[rnd(3)]] = num(); break;
    case 2: out.push(sumA(objs)); break;
    case 3: bump(objs, num() === 0 ? 0.25 : 1.5); break;
    case 4: out.push(digest(o)); break;
    case 5: out.push(JSON.stringify(o)); break;
    case 6: o[names[3 + rnd(3)]] = num(); break;
    case 7: { var p = Object.create(o); p.a = num(); out.push(fmt(p.a) + fmt(p.b) + Object.keys(p).join('')); break; }
    case 8: objs.push(rnd(2) ? new A(num(), num(), num()) : new B(num(), num())); break;
    default: { var junk = []; for (var j = 0; j < 30; j++) junk.push({x: j + 0.5, y: 'j' + j}); out.push(junk.length + fmt(o.a)); }
  }
}
for (var i = 0; i < objs.length; i++) out.push(digest(objs[i]) + Object.keys(objs[i]).join(''));
var h = 0;
for (var i = 0; i < out.length; i++) for (var j = 0; j < out[i].length; j++) h = (h * 31 + out[i].charCodeAt(j)) | 0;
console.log(out.length, h);
console.log(out.slice(-8).join('\n'));
