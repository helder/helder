var nums = [0, -0, 1.005, 1.45, 2.5, -2.5, 0.000001, 123.456, 1e20, 1e21, -1.5e-7, 0.1 + 0.2, 5e-324, 1.7976931348623157e308];
var out = [];
for (var i = 0; i < nums.length; i++) out.push(nums[i].toFixed(2) + "/" + nums[i].toFixed(0) + "/" + nums[i].toFixed(20));
console.log(out.join(" "));
console.log((255).toString(16), (-255).toString(2), (35).toString(36), (0).toString(7), (12.5).toString(), (NaN).toString(2), (1/0).toString(16), (9007199254740991).toString(36));
try { (1).toString(1); } catch (e) { console.log(e instanceof RangeError); }
try { (1).toFixed(101); } catch (e) { console.log(e instanceof RangeError); }
console.log(Number("12"), Number(), Number("x"), Math.tan(0));
var o = Object.create({inherited: 1}); o.b = 2; o[5] = 3; o.a = 4; o["1"] = 5; o["01"] = 6;
console.log(Object.keys(o).join(), Object.keys([7, , 9]).join(), Object.keys("ab").join(), o.inherited);
var n = Object.create(null); n.x = 1; console.log(Object.keys(n).join());
console.log("a-b-c".replace("-", "+"), "a-b-c".replaceAll("-", "+"), "abc".replace("b", "[$&|$`|$'|$$|$1]"), "abc".replace("", "^"), "ab".replaceAll("", "."), "aXbX".replace("X", function (m, p, s) { return "<" + m + p + s.length + ">"; }));
console.log("Hello, World".toUpperCase(), "Hello, World".toLowerCase());
