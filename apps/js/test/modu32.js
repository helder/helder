// (x >>> k) % n: the uint32 remainder path, its deopts, and % of integral doubles
function z(r) { return r === 0 ? (1 / r > 0 ? "0" : "-0") : String(r); }
var state = 987654321;
function rnd(n) {
  state ^= state << 13; state ^= state >>> 17; state ^= state << 5;
  return (state >>> 0) % n;
}
var words = ["a", "b", "c", "d", "e", "f", "g"];
var acc = 0, s = "";
for (var i = 0; i < 200000; i++) { acc = (acc + rnd(1000)) | 0; if (i % 1000 === 0) s += words[rnd(words.length)]; }
console.log(acc, s.length, s.slice(0, 40));
// divisors: negative, INT_MIN, 1, -1, then zero (NaN) and a double after warm-up
function m(x, k, n) { return (x >>> k) % n; }
var ns = [7, -7, 1, -1, 2147483647, -2147483648, 65536, 3];
var out = [];
for (var r = 0; r < 3000; r++) for (var j = 0; j < ns.length; j++) out.push(m(-1 - r * 7919, r & 3, ns[j]));
var h = 0; for (var q = 0; q < out.length; q++) h = (h * 31 + out[q]) | 0;
console.log(h, out.slice(0, 16).join(","));
console.log(z(m(-1, 0, 0)), z(m(0, 0, 5)), z(m(-2147483648, 0, -2147483648)), z(m(-1, 0, -2147483648)));
console.log(z(m(-1, 0, 2.5)), z(m(-1, 3, 1e10)), z(m(12345, 0, "7")), z(m(-5, 0, -0)));
for (var r2 = 0; r2 < 3000; r2++) out[r2] = m(r2 * 2654435761, 1, 97);
console.log(out.slice(0, 20).join(","));
// a hash table indexed by (h >>> 0) % length (the bounds check follows from the remainder)
var table = []; for (var t = 0; t < 61; t++) table.push(0);
function hash(str) { var hh = 2166136261; for (var c = 0; c < str.length; c++) { hh ^= str.charCodeAt(c); hh = Math.imul(hh, 16777619); } return hh; }
function bump(str) { var idx = (hash(str) >>> 0) % table.length; table[idx]++; return idx; }
var last = 0;
for (var u = 0; u < 50000; u++) last = bump("k" + (u % 977));
console.log(last, table.slice(0, 12).join(","));
// integral doubles (the runtime's remainder) and the sign of zero
var xs = [4294967295, -4294967296, 9007199254740991, -9007199254740991, 2 ** 53, -(2 ** 53) - 2, 1e21, -6, 6.5];
var ys = [3, -3, 4294967296, 2 ** 52 + 1, 1, -1, 0, 0.5, 9007199254740991];
var o2 = [];
for (var a = 0; a < xs.length; a++) for (var b = 0; b < ys.length; b++) o2.push(z(xs[a] % ys[b]));
console.log(o2.join(" "));
var hd = 0.25;
for (var k = 0; k < 50000; k++) hd = (hd * 4294967296 + k * 3) % 4294967291;
console.log(hd);
