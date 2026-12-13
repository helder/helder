function P() { this.a = 1; }
function grow(o, f) { if (f) o.b = 5; return 0; }
function run(o, f) {
  var x = o.a;
  var y = grow(o, f);
  o.c = 7;
  return x + y + o.a;
}
var s = 0;
for (var i = 0; i < 2000; i++) s += run(new P(), false);
var o = new P();
s += run(o, true);
console.log(s, o.a, o.b, o.c);
