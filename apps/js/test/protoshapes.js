// A method found on the prototype for receivers of two shapes (fields added after a method call in the
// constructor), and a receiver that later gets its own property of that name.
function P(flag) {
  this.a = 1;
  this.v = this.val();
  if (flag) this.b = 2;
  this.c = 3;
}
P.prototype.val = function () { return this.a + 1; };
P.prototype.run = function (n) { var t = 0; for (var i = 0; i < n; i++) t += this.val(); return t; };
function use(o) { return o.val() + o.a; }
var t = 0;
for (var i = 0; i < 20000; i++) {
  var o = new P(i & 1);
  t += use(o) + o.v;
  if (i % 1000 == 999) { o.val = function () { return 100; }; t += use(o); }
  if (i % 5000 == 4999) t += new P(0).run(10);
}
P.prototype.val = function () { return 7; };
t += use(new P(1)) + use(new P(0));
console.log(t);
