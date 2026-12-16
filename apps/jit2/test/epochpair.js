// A loop whose header checks both the globals epoch and the shapes epoch (one fused compare):
// a constant global rewritten mid-loop, and an object leaving a stable shape mid-loop, each alone
var K = 3, calls = 0;
function P(x) { this.x = x; this.y = 1; }
P.prototype.get = function () { return this.x + this.y; };
var objs = [];
for (var i = 0; i < 8; i++) objs.push(new P(i));
function opaque(n) {
  calls++;
  if (calls === 300000) K = 5;
  if (calls === 600000) { objs[3].z = 2; objs[3].y = 10; }
  if (calls === 700000) { var q = new St(); q.extra = 1; st.step = 2; st.w = 3; }
  return n & 7;
}
function St() { this.acc = 0; this.step = 1; }
var st = new St();
St.prototype.run = function (n) {
  var s = 0, st = this;
  this.acc = this.acc | 0;
  for (var i = 0; i < n; i++) {
    var o = objs[opaque(i)];
    st.acc = (st.acc + st.step) | 0;
    s += o.get() * K + st.acc;
  }
  return s;
};
var t = 0;
for (var r = 0; r < 400; r++) { t += st.run(2000); if (r % 50 === 0) console.log(r, t); }
console.log(t);
