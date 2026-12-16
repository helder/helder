// loops whose locals are read as strings: the entry test, and what makes it fail
function hash(s) { var h = 0; for (var i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; return h; }
function len(s, n) { var t = 0; for (var i = 0; i < n; i++) t += s.length; return t; }
var out = [];
for (var r = 0; r < 300; r++) out.push(hash("hello world " + r));
var fake = {length: 3, charCodeAt: function (i) { return 100 + i; }};
out.push(hash(fake), hash("après"), hash("日本語テキスト"), hash(""), hash("x"));
out.push(len("abc", 100), len([1, 2], 100), len({length: 7}, 100), len("", 10));
// the method replaced, inside and outside the loop
var orig = String.prototype.charCodeAt;
String.prototype.charCodeAt = function (i) { return 1; };
out.push(hash("abcd"));
String.prototype.charCodeAt = orig;
out.push(hash("abcd"));
function swapMid(s) { var h = 0; for (var i = 0; i < s.length; i++) { if (i == 2) String.prototype.charCodeAt = function () { return 7; }; h = (h * 31 + s.charCodeAt(i)) | 0; } String.prototype.charCodeAt = orig; return h; }
for (var r = 0; r < 50; r++) out.push(swapMid("abcdef"));
// the local made something else inside the loop
function change(s) { var h = 0; for (var i = 0; i < s.length; i++) { h = (h + s.charCodeAt(i)) | 0; if (i == 1) s = fake; } return h; }
for (var r = 0; r < 100; r++) out.push(change("zzzzzz"));
// charAt
function rev(s) { var t = ""; for (var i = s.length - 1; i >= 0; i--) t += s.charAt(i); return t; }
for (var r = 0; r < 100; r++) out.push(rev("abc" + r));
var t = 0; for (var k = 0; k < out.length; k++) t = (t * 31 + String(out[k]).length + (typeof out[k] == "number" ? out[k] : 0)) | 0;
console.log(out.length, t, [out[300], out[301], out[302], out[303], out[305], out[306], out[307], out[308], out[309], out[310], out[311]].join(" "), out[out.length - 1], out[out.length - 101]);
