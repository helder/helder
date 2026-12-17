// Tier 1's inline builtin methods, fused with their GET_PROP and not (a callee in a variable), on what
// they inline and what they must leave to the call
function kinds() { return [[], [1, 2], [1.5, 2.5], [{}, "s"], [1, , 3], new Array(3), Object.freeze([1, 2])]; }
function pushF(a, v) { return a.push(v); }
function pushD(a, v) { a.push(v); return a.length; }
function popF(a) { return a.pop(); }
var push = Array.prototype.push, pop = Array.prototype.pop;
function pushN(a, v) { return push.call(a, v); }
function cca(s, i) { return s.charCodeAt(i); }
function cat(s, i) { return s.charAt(i); }
function sub(s, i) { return s.substring(i); }
function isA(x) { return Array.isArray(x); }
var isArr = Array.isArray;
function isAN(x) { return isArr(x); }
function hex(n, r) { return n.toString(r); }
function ex(rx, s) { var m = rx.exec(s); return m && m[0]; }
function rep(s, a, b) { return s.replace(a, b); }
function t(f) { try { return JSON.stringify(f()); } catch (e) { return e.constructor.name; } }
var strs = ["abc", "h\u00e9llo", "\u4e2d\u6587", "", ("ro" + Math.random()).slice(0, 2) + "pe-ish"];
var vals = [1, 2.5, "x", {}, undefined, -0, 2147483647];
var out = [];
for (var k = 0; k < 300; k++) {
	var line = [];
	for (var v of vals) {
		var ks = kinds();
		for (var a of ks) line.push(t(() => pushF(a, v)), t(() => pushD(a, v)), t(() => pushN(a, v)), t(() => popF(a)), t(() => popF(a)), JSON.stringify(a));
	}
	for (var s of strs) for (var i of [0, 1, 2, 5, -1, 1.5, "1"]) line.push(t(() => cca(s, i)), t(() => cat(s, i)), t(() => sub(s, i)));
	for (var x of [[], [1], new Uint8Array(2), new Proxy([], {}), new Proxy({}, {}), {}, "a", null])
		line.push(isA(x), isAN(x));
	for (var n of [0, 9, 10, 15, 16, -1, 1.5, 255]) for (var r of [16, 10, 2, undefined]) line.push(t(() => hex(n, r)));
	line.push(ex(/b+/, "abbbc"), ex(/z/, "abc"), rep("aXbX", "X", "-"), rep("aXbX", /X/g, "+"), t(() => rep(null, "a", "b")));
	if (k == 299) out.push(line.join(" "));
}
// a receiver with its own push, and push replaced once hot
var own = {n: 0, push(v) { this.n += v; return -1; }};
var r2 = [];
for (var k = 0; k < 300; k++) r2.push(pushF(own, 1), pushF(k < 200 ? [] : own, 2));
Array.prototype.push = function (v) { return "patched " + v; };
var p3 = pushF([], 3), p4 = pushN([], 4);
Array.prototype.push = push;
r2.push(p3, p4);
String.prototype.charAt = function () { return "C"; };
r2.push(cat("abc", 1));
console.log(out.join("\n"), r2.slice(-6).join(), own.n);
