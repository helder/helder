// Raw double fields (--raw-fields, E37): a plain object's double fields held
// in boxes of raw doubles; every reader and writer through the layout. Under
// other flags the same program checks field representations as ever.
function V(x, y, z) { this.x = x; this.y = y; this.z = z; }

// (doubles from the first: raw at once; read and written by compiled code)
var vs = [];
for (var i = 0; i < 50; i++) vs.push(new V(i + 0.5, i * 0.25, -i - 0.125));
function step(a, dt) {
  for (var i = 0; i < a.length; i++) {
    var v = a[i];
    v.x += v.y * dt;
    v.y -= v.z * dt;
    v.z = v.z * 0.999 + 1;
  }
}
for (var r = 0; r < 200; r++) step(vs, 0.01);
var t = 0;
for (var i = 0; i < vs.length; i++) t += vs[i].x + vs[i].y + vs[i].z;
console.log(t.toFixed(6), vs[7].x, vs[7].y, vs[7].z);

// (ints first, then doubles: SMI widened to raw, every object migrating)
var ws = [];
for (var i = 0; i < 30; i++) ws.push(new V(i, i * 2, 0));
for (var i = 0; i < 30; i++) ws.push(new V(i + 0.5, 1, 2));
function sum(a) { var s = 0; for (var i = 0; i < a.length; i++) s += a[i].x * 2 + a[i].y - a[i].z; return s; }
var s = 0;
for (var r = 0; r < 100; r++) s += sum(ws);
console.log(s);

// (integral values in a raw field: printed, compared, used as indices)
var q = new V(3.5, 4.25, 0.5);
q.x = q.x - 0.5;
var arr = [10, 20, 30, 40];
var m = {"3": "three"};
console.log(q.x, String(q.x), `${q.x}`, q.x + "", JSON.stringify(q), arr[q.x], m[q.x], q.x === 3, q.x == "3");
switch (q.x) { case 3: console.log("case 3"); break; default: console.log("default"); }

// (enumeration and reflection: for-in, Object.keys, JSON, hasOwnProperty, in)
for (var k in q) console.log(k, q[k], typeof q[k]);
console.log(Object.keys(q).join(","), JSON.stringify([q, {a: q}]), "x" in q, q.hasOwnProperty("y"));
var keys = Object.keys(q), got = [];
for (var i = 0; i < keys.length; i++) got.push(q[keys[i]]);
console.log(got.join(" "));

// (-0 and NaN: stored by the runtime and by compiled code, NaN canonical)
function Z(v) { this.v = v; this.w = 0.5; }
var zs = [new Z(1.5), new Z(-0), new Z(NaN), new Z(0.25), new Z(Infinity)];
function zread(a) { var r = []; for (var i = 0; i < a.length; i++) r.push(1 / a[i].v, a[i].v !== a[i].v, (a[i].v === 0 && 1 / a[i].v < 0)); return r.join(","); }
for (var r = 0; r < 50; r++) zread(zs);
console.log(zread(zs));
function zwrite(a, x) { for (var i = 0; i < a.length; i++) a[i].v = x; }
for (var r = 0; r < 50; r++) zwrite(zs, r + 0.5);
zwrite(zs, -0);
console.log(zread(zs));
zwrite(zs, 0 / 0);
console.log(zread(zs), JSON.stringify(zs[0]), String(zs[1].v), zs[2].v === zs[2].v);
zwrite(zs, Math.sqrt(-1));
console.log(isNaN(zs[3].v), zs[3].v + 1, [zs[3].v].indexOf(NaN), [zs[3].v].includes(NaN));
zwrite(zs, 7);
console.log(zread(zs), zs[4].v + 1, zs[4].v | 0, typeof zs[4].v);

// (a raw field widened to anything mid-loop: the others migrate while the
// loop's compiled code runs)
function P(x) { this.x = x; this.n = 1.25; }
var ps = [];
for (var i = 0; i < 200; i++) ps.push(new P(i * 0.5 + 0.25));
function walk(a) {
  var acc = 0;
  for (var i = 0; i < a.length; i++) {
    var p = a[i];
    if (i === 120 && typeof p.x === "number" && walked > 3) p.x = "s" + i;
    acc += typeof p.x === "number" ? p.x + p.n : p.x.length;
    p.n = p.n + 0.5;
  }
  return acc;
}
var walked = 0, total = 0;
for (var r = 0; r < 10; r++) { total += walk(ps); walked++; }
console.log(total, ps[120].x, ps[121].x, ps[0].n, JSON.stringify(ps[120]));
for (var i = 0; i < ps.length; i++) ps[i].x = i % 3 === 0 ? {k: i} : i % 3 === 1 ? undefined : i + 0.5;
var c = 0;
for (var i = 0; i < ps.length; i++) c += ps[i].x === undefined ? 1 : typeof ps[i].x === "object" ? ps[i].x.k : ps[i].x;
console.log(c);

// (many objects, many collections: boxes moved while their objects are held)
function B(i) { this.a = i + 0.5; this.b = i * 1.5; this.tag = "b" + i; this.c = -i - 0.75; }
var bs = [];
for (var i = 0; i < 3000; i++) {
  bs.push(new B(i));
  var junk = {u: i + 0.5, v: [i, i + 1], w: "j" + i};
  if (i % 7 === 0) bs[i >> 1].a += junk.u;
}
var sa = 0;
for (var i = 0; i < bs.length; i++) sa += bs[i].a - bs[i].b + bs[i].c + bs[i].tag.length;
console.log(sa);

// (an object with raw fields becomes a prototype: its fields words; reads
// through the chain, shadowing)
var base = new V(1.5, 2.5, 3.5);
var d = Object.create(base);
console.log(d.x, d.y, d.z, Object.keys(d).length);
d.x = 9.5;
base.y = 7.25;
console.log(d.x, d.y, base.x, base.y, JSON.stringify(base));
for (var k in d) console.log("in", k, d[k]);

// (more than DICT_AT keys: a dictionary, its fields words)
var big = {};
for (var i = 0; i < 40; i++) big["k" + i] = i + 0.5;
var bt = 0;
for (var i = 0; i < 40; i++) bt += big["k" + i];
console.log(bt, big.k0, big.k39, Object.keys(big).length);

// (fields past the inline words: in the overflow array, as before)
function W8() { this.a = 0.5; this.b = 1.5; this.c = 2.5; this.d = 3.5; this.e = 4.5; this.f = 5.5; this.g = 6.5; this.h = 7.5; }
var w8 = [];
for (var i = 0; i < 20; i++) w8.push(new W8());
function w8sum(a) { var s = 0; for (var i = 0; i < a.length; i++) { a[i].h += 1; a[i].a += 0.25; s += a[i].a + a[i].f + a[i].g + a[i].h; } return s; }
var w8t = 0;
for (var r = 0; r < 50; r++) w8t += w8sum(w8);
console.log(w8t, JSON.stringify(w8[3]));

// (mixed: an int field that stays int, a double, a string, a boolean)
function M(i) { this.i = i; this.d = i / 4; this.s = "m"; this.b = i > 2; }
var ms = [];
for (var i = 0; i < 10; i++) ms.push(new M(i));
var mt = "";
for (var r = 0; r < 30; r++) for (var i = 0; i < ms.length; i++) { ms[i].d *= 1.5; ms[i].i++; }
for (var i = 0; i < ms.length; i++) mt += ms[i].i + ":" + ms[i].d.toFixed(3) + ":" + ms[i].s + ms[i].b + " ";
console.log(mt);
