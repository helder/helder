// Tier-2 string ops on their slow and deopt paths: charCodeAt and charAt of ropes, UTF-16 strings, out of
// range indices and non-ASCII characters, fromCharCode above ASCII, and string helpers that throw
(function () {
var out = [], acc = 0;
// every iteration's results count (a wrong one before a deopt or recompile shows)
function mix(x) { x = String(x); for (var i = 0; i < x.length; i++) acc = (acc * 31 + x.charCodeAt(i)) | 0; }
var base = "The quick brown fox jumps over the lazy dog 0123456789";
var long = base; while (long.length < 300) long += base;
var wide = base.slice(0, 20) + "€éz" + base.slice(20);
var latin = base.slice(0, 20) + "éÿ\u0080z" + base.slice(20);

// STR_CHARCODEAT: one site, the odd string or index once the code is hot
function codeAt(s, i) { return s.charCodeAt(i); }
function codeSum(s) { var h = 0; for (var i = 0; i < 24; i++) h = (h * 33 + s.charCodeAt(i)) | 0; return h; }
// STR_CHARAT
function charAt(s, i) { return s.charAt(i); }
function charCat(s) { var r = ""; for (var i = 18; i < 26; i++) r += s.charAt(i); return r; }
// STR_FROM_CC
function fromCode(c) { return String.fromCharCode(c); }
for (var r = 0; r < 3000; r++) {
  var odd = r % 1000 == 999, k = r & 15;
  var rope = long + (odd ? "!" : "?") + r;
  var a = codeAt(odd ? wide : base, odd ? 21 : k) + "," + codeAt(base, odd ? base.length : k) + "," + codeAt(base, odd ? -1 : k)
    + "," + codeAt(odd ? rope : base, odd ? long.length : k) + "," + codeSum(odd ? wide : base) + "," + codeSum(odd ? latin : base);
  var b = charAt(odd ? latin : base, odd ? 20 : k) + "|" + charAt(odd ? latin : base, odd ? 21 : k) + "|" + charAt(base, odd ? base.length : k)
    + "|" + charAt(odd ? wide : base, odd ? 20 : k) + "|" + charCat(odd ? latin : base) + "|" + charCat(odd ? wide : base);
  var c = fromCode(odd ? 233 : 65 + k) + fromCode(odd ? 0x20ac : 97 + k) + fromCode(odd ? 128 : 48 + k) + fromCode(odd ? -1 : 32);
  mix(a + b + c);
  if (odd) out.push("str " + a + " " + b + " " + c);
}

// STR_ADD3, RX_EXEC_FAST, STR_REPLACE_FAST, STR_ADD_INT, STR_ADD_STR: helpers that may throw (a toString
// that throws), with values live across them
var bad = { toString: function () { throw new Error("no string"); } };
var good = { toString: function () { return "ok"; } };
// (steps counts what ran after each call: none of it may once the call threw)
var steps = 0;
function add3(x, o, n) { var s = "<" + x; var t = s + o + ">"; steps++; t = t + o + n; steps++; return t; }
function exec(rx, s) { var m = rx.exec(s); steps++; return m ? m[0] + m.index : "-"; }
function repl(s, f) { var t = s.replace(/o/, f); steps++; return t; }
function addInt(s, n) { var t = s + n; return n + t; }
function addStr(s, t) { var u = s + "/"; return u + t; }
for (var r = 0; r < 3000; r++) {
  var odd = r % 1000 == 999, e = [];
  var o = odd ? bad : r & 1 ? good : r;
  try { e.push(add3("x" + r, o, r)); } catch (x) { e.push("A:" + x.message + r); }
  try { e.push(exec(/o+k?/, odd ? bad : r & 1 ? good : "foo" + r)); } catch (x) { e.push("X:" + x.message + r); }
  try { e.push(repl("foo" + r, odd ? function () { throw new Error("no repl"); } : function (m) { return m + r; })); } catch (x) { e.push("R:" + x.message + r); }
  e.push(addInt("n" + (r & 7), r - 1500), addStr("s" + (r & 3), "t" + r));
  mix(e.join());
  if (odd) out.push("helpers " + e.join(" "));
}
out.push("acc " + acc + " steps " + steps);
console.log(out.join("\n"));
})();
