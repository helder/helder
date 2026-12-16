// === and !== on strings: different lengths, interned and fresh strings, UTF-16 and Latin-1, equal content
var pre = "ẜ";
function sym(s) { return pre + s; }
function eq(a, b) { return a === b; }
function ne(a, b) { return a !== b; }
var names = ["a", "ab", "abc", "abcdefghij", "abcdefghik", "x".repeat(17), "x".repeat(16) + "y", "café", "café", "é"];
var vals = [];
for (var i = 0; i < names.length; i++) { vals.push(names[i]); vals.push(sym(names[i])); vals.push(names[i] + ""); vals.push(names[i].split("").join("")); }
vals.push("ẜ", "ẜa".charAt(0), String.fromCharCode(0x1E9C), "", "".concat(""), 1, 1.5, null, undefined, NaN);
var count = 0, ncount = 0;
for (var k = 0; k < 300; k++) {
  for (var i = 0; i < vals.length; i++) for (var j = 0; j < vals.length; j++) {
    if (eq(vals[i], vals[j])) count++;
    if (ne(vals[i], vals[j])) ncount++;
  }
}
console.log(count, ncount);
var hits = 0, s1 = sym("foo");
for (var k = 0; k < 20000; k++) { if (s1.charAt(0) === pre) hits++; if (sym("fo" + "o") === s1) hits++; if (sym("bar") === s1) hits--; }
console.log(hits);
