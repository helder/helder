// Arrays of doubles (--dbl-arrays: packed raw double storage) through every
// way in and out of the double kind; the same results with words.
function show(a) {
  var s = '';
  for (var i = 0; i < a.length; i++) {
    var x = a[i];
    s += (i ? ',' : '') + (x !== x ? 'NaN' : x === 0 && 1 / x < 0 ? '-0' : String(x));
  }
  return '[' + s + '] ' + a.length;
}

function dbls(n, s) {
  var a = [];
  for (var i = 0; i < n; i++) a.push(i * 0.5 + s);
  return a;
}

// reads, writes in the length and at the end, ints stored as doubles
var a = dbls(6, 0.25);
console.log(show(a));
a[2] = 7;
a[6] = -1.5;
a.push(3);
console.log(show(a), a[2] + 1, a[7] * 2);
var sum = 0;
for (var r = 0; r < 50; r++) for (var i = 0; i < a.length; i++) sum += a[i];
console.log(sum);

// NaN, -0, infinities stored and read back
var b = [0.5];
b.push(0 / 0, -0, 1 / 0, -1 / 0, Math.sqrt(-1), 2);
console.log(show(b), b[1] === b[1], 1 / b[2]);
for (var i = 0; i < 40; i++) b[i % 7] = b[i % 7] * 1;
console.log(show(b));

// a non-number stored: words from then on
var c = dbls(5, 0.1);
c[1] = 'x';
c.push(null, undefined, true, {k: 1}.k);
console.log(show(c), typeof c[1], c[5], c[6], c[7]);
var c2 = dbls(4, 0.1);
c2[0] = {};
console.log(typeof c2[0], show(c2.slice(1)));

// holes: past the end, length grown
var d = dbls(3, 0.5);
d[5] = 1.5;
console.log(show(d), 3 in d, 5 in d);
var d2 = dbls(3, 0.5);
d2.length = 5;
console.log(show(d2), d2[4]);
var d4 = dbls(6, 0.5);
d4.length = 2;
console.log(show(d4), d4[3]);
d4.push(9.5);
console.log(show(d4));

// pop to empty, then pushed again
var e = dbls(3, 0.5);
console.log(e.pop(), e.pop(), e.pop(), e.pop(), e.length);
e.push(2.5);
e.push('s');
console.log(show(e));

// a named property, a prototype
var f = dbls(3, 0.5);
f.tag = 'named';
f[1] = 4.25;
console.log(show(f), f.tag);
var g = dbls(3, 1.5);
function G() {}
G.prototype = g;
var gi = new G();
console.log(gi.length, show(g));

// builtins on double arrays
var h = dbls(8, 0.75);
console.log(h.indexOf(1.75), h.lastIndexOf(2.25), h.includes(3.25), h.includes(9));
console.log(h.join('|'), String(h));
console.log(show(h.slice(2, 5)), show(h.concat([1, 'z'], dbls(2, 0.5))));
var h2 = dbls(6, 0.5);
h2.reverse();
console.log(show(h2));
var h3 = dbls(6, 0.5);
console.log(h3.shift(), h3.unshift(9.5, 8.5), show(h3));
var h4 = dbls(6, 0.5);
console.log(show(h4.splice(1, 2, 7.5)), show(h4));
var h5 = dbls(5, 0.5);
h5.fill(2.5, 1, 3);
console.log(show(h5));
var h6 = [3.5, 1.5, 2.5, -0.5, 10.5];
h6.sort(function (x, y) { return x - y; });
console.log(show(h6));
var h7 = dbls(5, 0.5);
console.log(show(h7.map(function (x) { return x * 2; })), show(h7.filter(function (x) { return x > 1; })));
var acc = 0;
h7.forEach(function (x, i) { acc += x * i; });
console.log(acc, h7.reduce(function (p, x) { return p + x; }, 0));
console.log(JSON.stringify(dbls(4, 0.5)), JSON.stringify([0.5, 0 / 0, 1 / 0]));
var keys = [];
for (var k in dbls(3, 0.5)) keys.push(k);
console.log(keys.join(','), Object.keys(dbls(4, 0.5)).join(','));
console.log(Math.max.apply(null, dbls(5, 0.5)));
function restOf(x, ...r) { return show(r); }
console.log(restOf.apply(null, dbls(4, 0.5)));
console.log(Array.isArray(dbls(2, 0.5)));

// ints first: words, as before
var w = [];
for (var i = 0; i < 5; i++) w.push(i);
w.push(0.5);
console.log(show(w));

// GC stress: double arrays alive across many collections, growing while
// other objects are made
var keep = [];
for (var r = 0; r < 40; r++) {
  var x = [];
  for (var i = 0; i < 200; i++) {
    x.push(i * 0.25 + r);
    if (i % 16 == 0) keep.push({r: r, i: i, s: 'o' + i});
  }
  keep.push(x);
}
var tot = 0;
for (var j = 0; j < keep.length; j++) {
  var o = keep[j];
  if (o.length) for (var i = 0; i < o.length; i++) tot += o[i];
  else tot += o.i;
}
console.log(tot, keep.length);

// a compiled kernel over double arrays: matrix product, flat
function mk(n, s) { var m = []; for (var i = 0; i < n * n; i++) m.push(((i * 7 + s) % 11) * 0.5); return m; }
function mm(a, b, c, n) {
  for (var i = 0; i < n; i++) for (var j = 0; j < n; j++) {
    var s = 0;
    for (var k = 0; k < n; k++) s += a[i * n + k] * b[k * n + j];
    c[i * n + j] = s;
  }
}
var n = 20, ma = mk(n, 1), mb = mk(n, 2), mc = mk(n, 0), t = 0;
for (var r = 0; r < 6; r++) { mm(ma, mb, mc, n); t += mc[(r * 37) % (n * n)]; }
console.log(t);
// and its rows: arrays of double arrays
function mk2(n, s) { var m = []; for (var i = 0; i < n; i++) { var r = []; for (var j = 0; j < n; j++) r.push(((i * 7 + j * 3 + s) % 11) * 0.5); m.push(r); } return m; }
function mm2(a, b, c, n) { for (var i = 0; i < n; i++) { var ai = a[i], ci = c[i]; for (var j = 0; j < n; j++) { var s = 0; for (var k = 0; k < n; k++) s += ai[k] * b[k][j]; ci[j] = s; } } }
var m2a = mk2(n, 1), m2b = mk2(n, 2), m2c = mk2(n, 0);
t = 0;
for (var r = 0; r < 6; r++) { mm2(m2a, m2b, m2c, n); t += m2c[r % n][(r * 3) % n]; }
console.log(t);
// a kernel that sees a double array turn to words mid-loop
var mix = dbls(30, 0.5), ms = 0;
for (var r = 0; r < 30; r++) {
  for (var i = 0; i < mix.length; i++) ms += typeof mix[i] == 'number' ? mix[i] : 1;
  if (r == 15) mix[3] = 'w';
  if (r == 20) mix[4] = 0 / 0;
}
console.log(ms, show(mix.slice(0, 6)));
// an array proved one at a loop's entry, empty, made double by its first
// push in the loop, then read in it
function build(n) {
  var r = [], s = 0;
  for (var i = 0; i < n; i++) {
    if (i > 0) s += r[i - 1] + r[i >> 1];
    r.push(i * 0.5 + 0.25);
  }
  return s;
}
var bs = 0;
for (var r = 0; r < 30; r++) bs += build(100 + r);
console.log(bs);
// literals: of doubles where the first element is a double's and all are
// numbers; words otherwise
function lits(k) {
  var a = [0.5, 1, 2.5, 0 / 0, -0, k * 0.25];
  var b = [1, 0.5, 2];
  var c = [0.5, 'x', 1.5];
  var d = [k + 0.5];
  d.push(1, 2.25);
  a[6] = 7.5;
  return show(a) + ' ' + show(b) + ' ' + show(c) + ' ' + show(d) + ' ' + (a[1] + a[2] + d[2]);
}
for (var r = 0; r < 12; r++) { var ls = lits(r); if (r % 4 == 0) console.log(ls); }
function litsum(n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    var v = [i * 0.5, 1.5, 2.5];
    s += v[0] + v[1] * v[2];
    v[1] = 'w';
    s += v.length;
  }
  return s;
}
console.log(litsum(50), litsum(300));
// a words array proved at a loop's entry, doubles pushed in the loop: it
// stays words; a new array built and read in a loop with other arrays
function grow(n, src) {
  var w = [1], r = [], s = 0;
  for (var i = 0; i < n; i++) {
    w.push(i * 0.5 + 0.25);
    r.push(src[i % src.length] * 2);
    s += w[i] + w[w.length - 1] + r[i] + src[i % src.length];
  }
  return s + w.length + r.length;
}
var gs = 0, gsrc = dbls(7, 0.5);
for (var r = 0; r < 30; r++) gs += grow(60 + r, gsrc);
console.log(gs);
