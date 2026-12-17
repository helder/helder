// < <= > >=, their negations, === !== == !=, == null, typeof, ! and truthiness, and the
// compare-and-jump forms (against constants too) on every kind of value, hot in compiled code
function lt(a, b) { return a < b; }
function le(a, b) { return a <= b; }
function gt(a, b) { return a > b; }
function ge(a, b) { return a >= b; }
function jlt(a, b) { if (a < b) return 1; return 0; }
function jle(a, b) { if (a <= b) return 1; return 0; }
function jgt(a, b) { if (a > b) return 1; return 0; }
function jge(a, b) { if (a >= b) return 1; return 0; }
function nlt(a, b) { if (!(a < b)) return 1; return 0; }
function nle(a, b) { if (!(a <= b)) return 1; return 0; }
function ngt(a, b) { if (!(a > b)) return 1; return 0; }
function nge(a, b) { if (!(a >= b)) return 1; return 0; }
function seq(a, b) { return a === b; }
function sne(a, b) { return a !== b; }
function jseq(a, b) { if (a === b) return 1; return 0; }
function jsne(a, b) { if (a !== b) return 1; return 0; }
function leq(a, b) { return a == b; }
function lne(a, b) { return a != b; }
function k(a) {
  var r = 0;
  if (a < 3) r |= 1; if (a <= 0) r |= 2; if (a > -1.5) r |= 4; if (a >= 1e3) r |= 8;
  if (!(a < 0)) r |= 16; if (!(a > 2.5)) r |= 32; if (a === 7) r |= 64; if (a !== 0) r |= 128;
  if (a === "ab") r |= 256; if (a !== null) r |= 512; if (a < "b") r |= 1024; if (a === 0.5) r |= 2048;
  if (a === 100000) r |= 4096; if (a < 70000) r |= 8192; if (a > -70000) r |= 16384;
  return r;
}
function nullish(a) { return [a == null, a === undefined, a === null, a ?? "d", typeof a]; }
function truthy(a) { var r = !a; if (a) return [1, r]; return [0, r]; }
function falsy(a) { if (!a) return 1; return 0; }
var s1 = "abc", s2 = "ab" + (Math.random() < 2 ? "c" : "x"), s3 = "abd";
var o = {}, arr = [1], fn = function () {};
var vals = [0, -0, 1, -1, 7, 2.5, -2.5, 0.5, 100000, 2147483647, -2147483648, NaN, Infinity, -Infinity,
  "", "a", "ab", "abc", s1, s2, s3, "b", "\u00e9", "\u0101", "10", "9", "x", null, undefined, true, false,
  o, arr, fn, Symbol.iterator, 1e21, [], 70000.5];
function s(v) { return typeof v === "symbol" ? "sym" : typeof v === "function" ? "fn" : Object.is(v, -0) ? "-0" : String(v); }
var out = [];
for (var it = 0; it < 600; it++) {
  if (it < 599) for (var q = 0; q < vals.length; q++) if (typeof vals[q] !== "symbol") k(vals[q]);
  for (var i = 0; i < vals.length; i++) {
    var a = vals[i];
    var line = it == 599 ? [s(a), typeof a === "symbol" ? -1 : k(a), nullish(a).map(s).join("/"), truthy(a).join("/"), falsy(a)] : null;
    for (var j = 0; j < vals.length; j++) {
      var b = vals[j];
      var isSym = typeof a === "symbol" || typeof b === "symbol";
      var r = isSym ? [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0] :
        [lt(a, b), le(a, b), gt(a, b), ge(a, b), jlt(a, b), jle(a, b), jgt(a, b), jge(a, b), nlt(a, b), nle(a, b), ngt(a, b), nge(a, b)];
      r.push(seq(a, b), sne(a, b), jseq(a, b), jsne(a, b), leq(a, b), lne(a, b));
      if (line) line.push(r.map(function (x) { return x === true ? 1 : x === false ? 0 : x; }).join(""));
    }
    if (line) out.push(line.join(" "));
  }
}
console.log(out.join("\n"));
// a sort of strings (the inline string compare)
var words = [];
for (var i = 0; i < 400; i++) words.push(String.fromCharCode(97 + (i * 7) % 26, 97 + (i * 13) % 26) + (i % 5 ? "" : "z") + (i % 11 ? "" : "\u00ff"));
words.sort(function (x, y) { return x < y ? -1 : x > y ? 1 : 0; });
console.log(words.join(","));
