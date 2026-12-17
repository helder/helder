// `new` from Tier 1: the direct and polymorphic paths, what the constructor returns, new.target
// restored, arguments, derived classes
function P(x, y) { this.x = x; this.y = y; }
function R(k) { this.k = k; if (k === 1) return { r: 1 }; if (k === 2) return [2]; if (k === 3) return function () { return 3; }; if (k === 4) return 4; if (k === 5) return null; if (k === 6) return "s"; }
function A() { this.n = arguments.length; this.last = arguments[arguments.length - 1]; }
function NT() { this.t = new.target === NT; this.inner = new Inner(); this.after = new.target === NT; }
function Inner() { this.t = new.target === Inner; }
function Th(k) { if (k) throw new Error("boom " + k); this.ok = new.target === Th; }
function Many(a, b, c, d, e, f, g, h) { this.s = a + b + c + d + e + f + g + h; }
function Few(a) { this.a = a; this.b = arguments.length; }
function Big() { var a0 = 0, a1 = 1, a2 = 2, a3 = 3, a4 = 4, a5 = 5, a6 = 6, a7 = 7, a8 = 8, a9 = 9; this.v = a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9; }
class B { constructor(v) { this.v = v; } }
class D extends B { constructor(v) { super(v * 2); this.d = new.target === D; } }
class E extends B {}
function Pr() {}
Pr.prototype.hi = function () { return "hi" + this.q; };
function Q(q) { this.q = q; }
Q.prototype = Object.create(Pr.prototype);
var ctors = [P, Few, Q, A];
var out = [];
for (var i = 0; i < 300; i++) {
	var p = new P(i, i + 1);
	var s = p.x + p.y;
	var r = new R(i % 8);
	var rs = typeof r === "function" ? "fn" + r() : JSON.stringify(r);
	var a = i % 3 === 0 ? new A() : i % 3 === 1 ? new A(1, 2, 3) : new A(1, 2, 3, 4, 5, 6, 7, 8, 9);
	var nt = new NT();
	var th;
	try { th = new Th(i % 50 === 7 ? i : 0); } catch (e) { th = e.message; }
	var th2 = new Th(0);
	var m = new Many(1, 2, 3, 4, 5, 6, 7, 8);
	var f = new Few();
	var b = new Big();
	var d = new D(i);
	var e = new E(i);
	var q = new Q(i);
	var C = ctors[i % 4];
	var c = new C(i, 7, 8);
	var x;
	try { x = new (i % 100 === 50 ? Math.max : P)(1, 2); } catch (err) { x = err.constructor.name; }
	if (i % 37 === 0 || i > 295)
		out.push([s, rs, a.n, a.last, nt.t, nt.inner.t, nt.after, JSON.stringify(th), th2.ok, m.s, f.a, f.b, b.v,
			d.v, d.d, d instanceof B, e.v, e instanceof E, q.hi(), q instanceof Pr, JSON.stringify(c), Object.getPrototypeOf(c) === C.prototype, JSON.stringify(x)].join(" "));
}
// a constructor's prototype replaced midway
function M(v) { this.v = v; }
var protos = [];
for (var i = 0; i < 200; i++) {
	if (i === 120) M.prototype = { tag: "new" };
	var o = new M(i);
	if (i % 40 === 0 || i === 121) protos.push(o.tag + ":" + o.v);
}
out.push(protos.join(","));
// new of a function whose prototype is not an object
function NP() { this.z = 1; }
NP.prototype = 5;
for (var i = 0; i < 150; i++) var np = new NP();
out.push(Object.getPrototypeOf(np) === Object.prototype, np.z);
console.log(out.join("\n"));
