// Element reads whose object is no array (a key on a plain object), and an element returned as it is read, of
// either kind.
var keywords = { "if": { label: "if" }, "for": { label: "for" }, "n": 7 };
function T() { this.context = [{ token: "{" }]; this.nums = [1.5, 2.5]; }
T.prototype.cur = function () { return this.context[this.context.length - 1]; };
T.prototype.at = function (a, i) { return a[i]; };
T.prototype.word = function (w) {
  var type = "name";
  if (w === "if" || w === "for") type = keywords[w];
  return type;
};
T.prototype.kw = function (w) { var v = keywords[w]; return v; };
var t = new T(), out = 0, s = "";
for (var i = 0; i < 30000; i++) {
  if (i % 3 == 0) t.context.push({ token: "x" + (i % 5) }); else if (t.context.length > 1) t.context.pop();
  s = t.cur().token;
  out += s.length;
  out += t.at(i % 2 ? t.nums : [i, i + 1], i & 1);
  var a = t.at(i % 4 == 3 ? keywords : t.context, i % 4 == 3 ? "n" : 0);
  out += typeof a === "number" ? a : 1;
  var w = t.word(["if", "for", "x"][i % 3]);
  out += typeof w === "string" ? 1 : w.label.length;
  var k = t.kw(i % 5 == 0 ? "n" : "if");
  out += typeof k === "number" ? k : k.label.length;
  if (i == 29999) out += t.at(new Float64Array([0.25, 0.5]), 1) + (t.at([1, 2], 5) === undefined ? 100 : 0);
}
console.log(out, s);
