// shape change inside the loop (property added on one iteration), object escaping after loop,
// getters on the prototype, object compared by identity, and object kept across a call.
function P(x) { this.x = x; }
Object.defineProperty(P.prototype, "twice", { get: function () { return this.x * 2; } });
var keep = null;
function f(n, esc) {
  var p = new P(1);
  var s = 0;
  for (var i = 0; i < n; i++) {
    p.x = p.x + i;
    if (i == 7 && esc) p.y = i;          // shape transition inside the loop (rarely)
    s += p.twice;                         // prototype getter: must see the current x
  }
  if (esc > 1) keep = p;                  // escape after the loop on some calls
  return s + (p.y || 0) + (p === keep ? 1000 : 0);
}
function g(n) {
  var q = { a: 1, b: 2 };
  var t = 0;
  for (var i = 0; i < n; i++) { var tmp = q.a; q.a = q.b; q.b = tmp + q.b; t += q.a % 7; }
  return t + q.b % 1000;
}
var t = 0;
for (var k = 0; k < 5000; k++) { t += f(k % 10, 0); t += g(k % 30); }
for (var k = 0; k < 50; k++) { t += f(k % 12, k & 1); t += f(9, 2); }
console.log(t, keep.x, keep.y, Object.keys(keep).join());
