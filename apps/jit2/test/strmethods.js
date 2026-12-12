function f(s) { var r = 0; for (var i = 0; i < s.length; i++) r += s.charCodeAt(i); return r; }
function g(x) { return x.foo; }
console.log(f("abc"), f("xyz"), g("a"), g({foo: 3}), g("b"));
var o = {charCodeAt: function (i) { return 7; }, length: 2};
console.log(f(o), f("ab"));
console.log(typeof String, typeof String.prototype);
function h(s) { return s.twice; }
console.log(h("q"));
String.prototype.twice = 5;
console.log(h("q"));
function codes(s) { var r = []; for (var i = -1; i <= s.length; i++) r.push(s.charCodeAt(i)); return r.join(","); }
console.log(codes("aé"), codes("€x\u{1F600}"), codes(""));
var saved = String.prototype.charCodeAt;
String.prototype.charCodeAt = function (i) { return i * 100; };
console.log(codes("ab"));
String.prototype.charCodeAt = saved;
console.log(codes("ab"));
