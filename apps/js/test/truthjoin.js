// A join of a number one way and a boolean or object another, whose value only a test, a ! or a drop sees.
function P() { this.yieldPos = 0; this.awaitPos = 0; this.o = null; }
P.prototype.check = function () {
  var n = 0;
  if (this.yieldPos && (!this.awaitPos || this.yieldPos < this.awaitPos)) n++;
  if (!(this.awaitPos & 2 || this.o === null)) n += 4;
  if (this.yieldPos & 1 || this.o || this.awaitPos === 3) n += 8;
  if (this.awaitPos) n += 2;
  return n;
};
var p = new P(), t = 0, hist = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
for (var i = 0; i < 20000; i++) {
  p.yieldPos = i & 3;
  p.awaitPos = i % 5 === 4 ? NaN : i & 5;
  p.o = i % 7 === 0 ? {} : i % 11 === 0 ? "" : null;
  var r = p.check();
  t += r;
  hist[r]++;
}
console.log(t, hist.join(","));
