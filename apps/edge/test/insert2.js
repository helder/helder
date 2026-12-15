// An assignment to a field whose value is used: obj a -> a obj a (insert2), the value a number or a ref.
function P(s) { this.pos = 0; this.input = s; this.last = null; this.n = 0; }
P.prototype.step = function () {
  var c = this.input.charCodeAt(this.pos = this.pos + 1);
  var o = (this.last = { c: c });
  return c + (this.n += 2) + o.c;
};
P.prototype.mixed = function (i) {
  return (this.last = i & 1 ? "s" + i : i) === i ? 1 : 2;
};
var p = new P("abcdefghijklmnopqrstuvwxyz".repeat(400)), t = 0;
for (var i = 0; i < 10000; i++) { t += p.step() + p.mixed(i); if (p.pos > 9000) p.pos = 0; }
var src = { a: 1, b: 2 }, k = "a", got = [];
for (var j = 0; j < 3000; j++) { var { [k]: v, ...rest } = src; got.push(v + Object.keys(rest).length); }
console.log(t, p.pos, p.n, got.length, got[2999], [1, , ].length);
