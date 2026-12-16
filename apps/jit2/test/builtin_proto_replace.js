// Replacing Array.prototype.pop at top level and mid-loop: compiled fused push/pop must see it
function f(n) { var a = [], s = 0; for (var i = 0; i < n; i++) { a.push(i); s += a.pop(); } return s + ":" + a.length; }
console.log(f(6000));
var orig = Array.prototype.pop;
Array.prototype.pop = function () { return 99; };
console.log(f(10));
Array.prototype.pop = orig;
function g(n) { var a = [], s = 0; for (var i = 0; i < n; i++) { if (i == n - 5) Array.prototype.pop = function () { return 99; }; a.push(i); s += a.pop(); } return s + ":" + a.length; }
console.log(g(6000));
function h(n) { var s = ""; for (var i = 0; i < n; i++) s += "ab".concat(i % 3); return s.length; }
console.log(h(5000));
var oc = String.prototype.concat;
String.prototype.concat = function () { return "z"; };
console.log(h(10));
String.prototype.concat = oc;
function k(n) { var t = 0; for (var i = 0; i < n; i++) t += [i, 1].indexOf(1); return t; }
console.log(k(5000));
Array.prototype.indexOf = function () { return 7; };
console.log(k(10));
