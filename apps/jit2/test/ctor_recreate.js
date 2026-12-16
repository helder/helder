// Constructors and classes created afresh on every call: each gets new shapes
// and a new prototype, with the same layout and code. Property loads, stores and
// method calls compiled for earlier classes must keep giving the right answers.
function run(round) {
	function Body(x, y, m) { this.x = x; this.y = y; this.m = m; this.vx = 0; this.vy = 0; }
	Body.prototype.energy = function () { return this.m * (this.vx * this.vx + this.vy * this.vy) / 2; };
	Body.prototype.kick = function (d) { this.vx += d; this.vy -= d; return this; };
	function Pt(a) { this.a = a; }
	if (round % 3 == 1) Pt.prototype.get = function () { return this.a + 1000; };
	else Pt.prototype.get = function () { return this.a; };
	var bs = [];
	for (var i = 0; i < 8; i++) bs.push(new Body(i, -i, 1 + i));
	var e = 0;
	for (var k = 0; k < 400; k++) {
		for (var j = 0; j < bs.length; j++) {
			var b = bs[j];
			b.kick(0.5);
			b.x = b.x + b.vx;
			b.y += b.vy | 0;
			e += b.energy();
		}
	}
	var s = 0;
	for (var k = 0; k < 2000; k++) s += new Pt(k).get();
	// Lazy prototypes: a constructor whose .prototype nobody read yet
	function Lazy(v) { this.v = v; }
	var lz = 0;
	for (var k = 0; k < 300; k++) { var o = new Lazy(k); lz += o.v; }
	if (Object.getPrototypeOf(new Lazy(1)) !== Lazy.prototype) throw new Error('lazy proto');
	// A frozen instance of the same class, then a store that must not land
	var f = new Body(1, 2, 3);
	Object.freeze(f);
	f.x = 99;
	if (f.x !== 1) throw new Error('frozen store landed');
	// Changing a method between calls of the same class
	if (round == 9) Body.prototype.energy = function () { return -1; };
	var after = bs[0].energy();
	return [Math.round(e), s, lz, after < 0 ? 'changed' : 'same'].join(' ');
}
var out = [];
for (var r = 0; r < 12; r++) out.push(run(r));
console.log(out.join('\n'));
// A class shape whose field turns from int to double, then to a string
function mk() {
	class P { constructor(n) { this.n = n; this.tag = 'p'; } twice() { return this.n * 2; } }
	return P;
}
var acc = [];
for (var r = 0; r < 10; r++) {
	var P = mk();
	var t = 0;
	for (var i = 0; i < 500; i++) { var p = new P(i); if (r > 6) p.n = i + 0.5; if (r == 9 && i == 499) p.n = 'x'; t += p.twice(); }
	acc.push(String(t));
}
console.log(acc.join(' '));
