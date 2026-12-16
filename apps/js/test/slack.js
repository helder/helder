// Slack tracking: objects of constructors whose objects use fewer inline slots than guessed get smaller
// (Heap.settleSlack). Objects made before and after that, then given more properties, read back the same.
var Class = { create: function () { return function () { this.initialize.apply(this, arguments); }; } };
var Vec = Class.create();
Vec.prototype = {
  initialize: function (x, y, z) { this.x = x; this.y = y; this.z = z; },
  sum: function () { return this.x + this.y + this.z; }
};
function churn(n) { // garbage, for collections
  var t = 0;
  for (var i = 0; i < n; i++) { var g = { a: i, b: [i, i + 1], c: "g" + (i & 7) }; t += g.b[1] - g.a; }
  return t;
}
var early = [];
for (var i = 0; i < 2000; i++) early.push(new Vec(i, i + 1, i + 2));
var c = churn(300000);
var hot = [];
for (var r = 0; r < 50; r++) {
  for (var i = 0; i < 2000; i++) hot.push(new Vec(i, 2 * i, 3 * i));
  c += churn(20000);
}
var s = 0;
for (var i = 0; i < hot.length; i++) s += hot[i].sum();
console.log(c, s, early[1999].sum());
// more properties than the objects had: on old and new objects alike
function grow(o, k) {
  o.w = k; o.p5 = k + 5; o.p6 = "six"; o.p7 = [k]; o.p8 = { k: k }; o.p9 = null; o.p10 = k / 2;
}
for (var i = 0; i < early.length; i += 7) grow(early[i], i);
for (var i = 0; i < hot.length; i += 13) grow(hot[i], i);
var late = [];
for (var i = 0; i < 3000; i++) { var v = new Vec(i, i, i); if (i % 3 === 0) grow(v, i); late.push(v); }
c += churn(300000);
var t = 0, keys = "";
for (var i = 0; i < early.length; i += 7) t += early[i].p5 + early[i].p7[0] + early[i].p8.k + early[i].p10 + early[i].sum();
for (var i = 0; i < hot.length; i += 13) t += hot[i].w + hot[i].p6.length + hot[i].sum();
for (var i = 0; i < late.length; i++) t += late[i].sum() + (late[i].p5 || 0);
console.log(t, c);
console.log(Object.keys(early[7]).join(), JSON.stringify(hot[13]), JSON.stringify(late[3]));
for (var k in late[0]) keys += k + ";";
console.log(keys, late[1].hasOwnProperty("p5"), "p5" in late[0]);
delete late[0].y; delete late[0].p6;
console.log(JSON.stringify(late[0]), late[0].sum());

// a derived class (guessed 8 slots) whose objects have two, then one more later
class Base { constructor(a) { this.a = a; } }
class Pt extends Base { constructor(a, b) { super(a); this.b = b; } }
var pts = [];
for (var i = 0; i < 40000; i++) { pts.push(new Pt(i, -i)); if (i % 1000 === 0) churn(5000); }
c = churn(200000);
for (var i = 0; i < pts.length; i += 5) { pts[i].c = i; pts[i].d = i * 2; pts[i].e = "e"; }
var q = 0;
for (var i = 0; i < pts.length; i++) q += pts[i].a + pts[i].b + (pts[i].c || 0) + (pts[i].d || 0) + (pts[i].e ? 1 : 0);
console.log(q, JSON.stringify(pts[5]), JSON.stringify(pts[6]));

// objects with no properties at first (nothing to go by), given some much later
function Empty() { if (false) this.never = 1; }
var es = [];
for (var i = 0; i < 1000; i++) es.push(new Empty());
churn(400000);
for (var i = 0; i < es.length; i++) { es[i].a = i; es[i].b = i; es[i].c = i; es[i].d = i; es[i].e = i; }
var eq = 0;
for (var i = 0; i < es.length; i++) eq += es[i].a + es[i].e;
console.log(eq, Object.keys(es[999]).length);
