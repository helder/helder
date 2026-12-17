// Frozen, sealed and read-only-element arrays reaching hot JIT code: element stores, appends, push,
// pop and length writes must leave them as they are (and throw where strict code would)
// (sloppy: a failed write is silently dropped)
function set0(a, v) { a[0] = v; }
function app(a, v) { a[a.length] = v; }
function push(a, v) { return a.push(v); }
function pop(a) { return a.pop(); }
function setLen(a, n) { a.length = n; }
function tryIt(f) { try { return String(f()); } catch (e) { return e.constructor.name; } }
function show(a) { return JSON.stringify(a) + "/" + a.length; }
function holey() { var a = [1, , 3, {}]; a.length = 6; return a; }
var out = [];
for (var i = 0; i < 4000; i++) {
	var h = holey(); set0(h, i); app(h, i); push(h, i); pop(h); setLen(h, 3);
	var v = [{}, 2, 3]; set0(v, i); push(v, {}); pop(v); setLen(v, 1);
	var n = [1, 2, 3]; set0(n, i); push(n, i); pop(n); setLen(n, 2);
}
out.push(show(h), show(v), show(n));
for (var mk of [function () { return Object.freeze([1, 2]); }, function () { return Object.seal([1, 2]); },
	function () { return Object.preventExtensions([1, 2]); }, function () { return Object.freeze(holey()); },
	function () { var a = holey(); Object.defineProperty(a, 0, {writable: false}); return a; },
	function () { var a = [1, 2, 3]; Object.defineProperty(a, "length", {writable: false}); return a; }]) {
	var r = [];
	for (var k = 0; k < 3; k++) {
		var f = mk();
		r.push(tryIt(() => set0(f, 9)), tryIt(() => app(f, 8)), tryIt(() => push(f, 1)), tryIt(() => pop(f)),
			tryIt(() => setLen(f, 0)), show(f));
	}
	out.push(r.join(" "));
}
// frozen in the middle of a hot loop
var m = holey(), log = [];
for (var i = 0; i < 3000; i++) {
	if (i == 2000) Object.freeze(m);
	log.push(tryIt(() => set0(m, i)) + tryIt(() => push(m, i)) + tryIt(() => pop(m)));
}
out.push(show(m), log[1999], log[2000], log[2999]);
var s = [1, 2, 3, 4];
for (var i = 0; i < 3000; i++) { if (i == 1500) Object.seal(s); tryIt(() => setLen(s, 4)); s[1] = i; }
out.push(show(s), tryIt(() => setLen(s, 2)), show(s));
console.log(out.join("\n"));
