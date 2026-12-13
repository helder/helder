function P() { this.a = 1; }
P.prototype.m = function (f) { if (f) this.b = 5; return 0; };
function run(o, f) {
  var x = o.a;
  var y = o.m(f);
  o.c = 7;
  return x + y + o.a;
}
var s = 0;
for (var i = 0; i < 2000; i++) s += run(new P(), false);
var o = new P();
s += run(o, true);
console.log(s, o.a, o.b, o.c);
