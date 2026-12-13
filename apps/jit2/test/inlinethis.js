// inlined methods' this: the caller's receiver until a call; after one
// (which may collect and move it), read again
function P(x) { this.x = x; }
P.prototype.get = function () { return this.x; };
P.prototype.alloc = function () { var t = [this.x, this.x + 1]; return t[1] + this.x; };
P.prototype.twice = function () { return this.get() + this.x; };
P.prototype.set = function (v) { this.x = v; return this.x; };
function run(ps, n) {
  var s = 0;
  for (var i = 0; i < n; i++) {
    var o = ps[i & 3];
    s = (s + o.get() + o.alloc() + o.twice()) | 0;
    if ((i & 63) == 0) s = (s + o.set(i & 7)) | 0;
  }
  return s;
}
var ps = [new P(1), new P(2), new P(3), new P(4)];
for (var r = 0; r < 3; r++) console.log(run(ps, 2000));
