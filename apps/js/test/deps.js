// Code dependencies (Deps): optimized code that folded a global, relied on a stable shape or a field's type,
// or on the prototypes, is invalidated when that changes: before it runs again, during a loop it is running
// (through a call in the loop), and during a call it made (the code after the call). Each part warms its
// functions up, then changes what they rely on from as many places as it can.
var out = [];

// 1. A global function redefined from a call inside a running loop
function scale(x) { return x * 2; }
function redefine() { scale = function (x) { return x * 3; }; }
function sumScaled(n, at) {
	var s = 0;
	for (var i = 0; i < n; i++) {
		if (i == at) redefine();
		s += scale(i);
	}
	return s;
}
for (var r = 0; r < 3000; r++) sumScaled(100, -1);
out.push(sumScaled(100, 50), sumScaled(100, -1));

// 2. A constant global written by a callee in the middle of an expression that uses it after the call
var K = 10;
function bumpK() { K = 20; return 1; }
function useK(flag) { var a = K; var b = flag ? bumpK() : 0; return a + b + K; }
for (var r = 0; r < 5000; r++) useK(false);
out.push(useK(false), useK(true), useK(false));

// 3. A prototype method replaced while a loop calls it, through a call in the loop
function P(v) { this.v = v; }
P.prototype.get = function () { return this.v; };
function patchP() { P.prototype.get = function () { return -this.v; }; }
var ps = [];
for (var i = 0; i < 40; i++) ps.push(new P(i));
function sumP(at) {
	var s = 0;
	for (var i = 0; i < ps.length; i++) {
		if (i == at) patchP();
		s += ps[i].get();
	}
	return s;
}
for (var r = 0; r < 2000; r++) sumP(-1);
out.push(sumP(-1), sumP(20), sumP(-1));

// 4. A property added to Object.prototype late: shadows nothing here, but every prototype lookup is redone
function Q(v) { this.v = v; }
Q.prototype.twice = function () { return this.v * 2; };
var qs = [new Q(1), new Q(2), new Q(3)];
function sumQ() { var s = 0; for (var i = 0; i < qs.length; i++) s += qs[i].twice(); return s; }
for (var r = 0; r < 4000; r++) sumQ();
Object.prototype.unrelated = 1;
out.push(sumQ());
Object.prototype.twice = function () { return 0; }; // (own prototype's method still wins)
out.push(sumQ());
delete Object.prototype.unrelated;
delete Object.prototype.twice;

// 5. An object leaves a stable shape (a property added) inside a callee, while the caller keeps a shape
// check across that call
function Pt(x, y) { this.x = x; this.y = y; }
var pts = [];
for (var i = 0; i < 20; i++) pts.push(new Pt(i, i + 1));
var grow = null;
function maybeGrow(p) { if (grow === p) { p.z = 100; p.x = "s"; } return 0; }
function sumPts() {
	var s = 0;
	for (var i = 0; i < pts.length; i++) {
		var p = pts[i];
		s += p.x;
		maybeGrow(p);
		s += p.x + p.y;
	}
	return s;
}
for (var r = 0; r < 3000; r++) sumPts();
grow = pts[7];
out.push(sumPts());
grow = null;
out.push(sumPts());

// 6. An int field widened to doubles, then strings, by a callee during the loop that reads it
function Cnt() { this.n = 0; this.m = 1; }
var cs = [];
for (var i = 0; i < 10; i++) cs.push(new Cnt());
var widenAt = -1, widenTo = 0;
function touch(i) { if (i == widenAt) cs[i].n = widenTo; }
function sumN() {
	var s = 0;
	for (var i = 0; i < cs.length; i++) {
		touch(i);
		s += cs[i].n | 0;
		s += cs[i].n * 2;
	}
	return s;
}
for (var r = 0; r < 3000; r++) sumN();
widenAt = 3; widenTo = 1.5;
out.push(sumN());
widenAt = 4; widenTo = "7";
out.push(sumN());
widenAt = -1;
out.push(sumN());

// 7. Invalidation from conversions and accessors: valueOf, a getter, a setter, toString in a concat
var C1 = 1;
function useC1(o) { var a = C1; var b = o + 0; return a + b + C1; }
var plain = 5, tricky = { valueOf: function () { C1 = 100; return 3; } };
for (var r = 0; r < 4000; r++) useC1(plain);
out.push(useC1(plain), useC1(tricky), useC1(plain));

var C2 = 2;
var getterObj = { get g() { C2 = 50; return 1; } }, dataObj = { g: 1 };
function useC2(o) { var a = C2; var b = o.g; return a + b + C2; }
for (var r = 0; r < 4000; r++) useC2(dataObj);
out.push(useC2(dataObj), useC2(getterObj), useC2(dataObj));

var C3 = 3;
var setterObj = { set s(v) { C3 = v; } }, dataObj3 = { s: 0 };
function useC3(o, v) { var a = C3; o.s = v; return a + C3; }
for (var r = 0; r < 4000; r++) useC3(dataObj3, r);
out.push(useC3(dataObj3, 1), useC3(setterObj, 30), useC3(dataObj3, 2));

var C4 = "x";
var strObj = { toString: function () { C4 = "y"; return "o"; } };
function useC4(o) { var a = C4; var b = "" + o; return a + b + C4; }
for (var r = 0; r < 4000; r++) useC4("p");
out.push(useC4("p"), useC4(strObj), useC4("p"));

// 8. Invalidation in a loop entered once (an on-stack-replaced body), through a call in it
var LIM = 3;
function step(i) { if (i == 150000) LIM = 7; return i % LIM; }
function longLoop() { var s = 0; for (var i = 0; i < 300000; i++) s += step(i) + LIM; return s; }
out.push(longLoop());

// 9. Inside try/catch, and invalidation on the way to a throw
var C5 = 5;
function thrower(t) { if (t) { C5 = 9; throw new Error("e" + C5); } return 1; }
function useC5(t) {
	var s = C5;
	try { s += thrower(t); s += C5; } catch (e) { s += C5 * 100; }
	return s + C5;
}
for (var r = 0; r < 4000; r++) useC5(false);
out.push(useC5(false), useC5(true), useC5(false));

// 10. Only the code that depends on a change is invalidated; the rest keeps its results right too
var A1 = 1, A2 = 2;
function onA1() { var s = 0; for (var i = 0; i < 50; i++) s += A1; return s; }
function onA2() { var s = 0; for (var i = 0; i < 50; i++) s += A2; return s; }
for (var r = 0; r < 3000; r++) { onA1(); onA2(); }
A1 = 10;
out.push(onA1(), onA2());
A2 = 20;
out.push(onA1(), onA2());

// 11. A check taken out of a loop: the loop reads a constant global object (in a stable shape) before a call
// in it that changes it on one iteration; the reads after that iteration see the change
var H = {k: 1, m: 2};
var hAt = -1, hHow = 0;
function hMaybe(i) {
	if (i !== hAt) return 0;
	if (hHow === 0) H = {k: 100, m: 200};
	else if (hHow === 1) H.z = 3;
	else if (hHow === 2) Object.defineProperty(H, 'k', {get: function () { return 1000; }});
	else H.k = 0.5;
	return 1;
}
function hLoop(n) { var s = 0; for (var i = 0; i < n; i++) { s += H.k + H.m; s += hMaybe(i); } return s; }
for (var how = 0; how < 4; how++) {
	H = {k: 1, m: 2};
	hAt = -1;
	for (var r = 0; r < 3000; r++) hLoop(20);
	hAt = 7; hHow = how;
	out.push(hLoop(20));
	hAt = -1;
	out.push(hLoop(20));
}

console.log(out.join(' '));
