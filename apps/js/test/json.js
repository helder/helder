// JSON.parse and JSON.stringify (25.5).
var t = '{"a":1,"b":[true,false,null,"x\\u0041\\n"],"c":{"d":-1.5e2,"e":""},"a":2, "0":3}';
var v = JSON.parse(t);
console.log(v.a, v.b.length, v.b[3], v.c.d, Object.keys(v).join(","));
console.log(JSON.stringify(v));
console.log(JSON.stringify(v, null, 2));
console.log(JSON.stringify([1, "a", undefined, function () {}, NaN, Infinity, -0, {u: undefined}]));
console.log(JSON.stringify({b: 1, a: [1, {c: 2}]}, ["a", "c"]));
console.log(JSON.stringify({x: 1, y: "s"}, function (k, v) { return typeof v === "number" ? v * 10 : v; }, "--"));
console.log(JSON.stringify("q\"\\\b\f\n\r\t\u0001\ud800x😀"));
console.log(JSON.stringify({toJSON: function (k) { return "key:" + k; }}), JSON.stringify({d: {toJSON: function (k) { return k; }}}));
console.log(JSON.stringify(undefined), JSON.stringify(null), JSON.stringify(5), JSON.stringify(""));
console.log(JSON.stringify({}), JSON.stringify([]), JSON.stringify([[]], null, 4), JSON.stringify({a: {}}, null, 20));
var rev = JSON.parse('[1,[2,3],{"k":4}]', function (k, v) { return typeof v === "number" ? v + 100 : v; });
console.log(JSON.stringify(rev));
console.log(JSON.stringify(JSON.parse(' \t\n\r[ 1 , 2 ] ')));
var bad = ['{', '[1,]', '{"a" 1}', '01', '1.', '"\u0001"', 'tru', '"\\x"', '[1] 2', '-', '1e'];
for (var i = 0; i < bad.length; i++) { try { JSON.parse(bad[i]); console.log("no error", bad[i]); } catch (e) { console.log(e instanceof SyntaxError); } }
var cyc = {}; cyc.self = cyc;
try { JSON.stringify(cyc); } catch (e) { console.log(e instanceof TypeError); }
class P { constructor() { this.v = 1; } m() {} }
console.log(JSON.stringify(new P()), JSON.stringify([new P(), new P()]));
var big = {}; for (var j = 0; j < 40; j++) big["k" + j] = j;
console.log(JSON.stringify(big).length, JSON.parse(JSON.stringify(big)).k39);
var total = 0;
for (var r = 0; r < 300; r++) total += JSON.parse(JSON.stringify({n: r, l: [r, r + 1]})).l[1];
console.log(total);
