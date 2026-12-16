// Tier 1 -> Tier 2 on-stack replacement at loop headers: a loop that runs long in one call moves to
// optimized code with every live value carried over, whatever its representation.
"use strict";
var out = [];

// 1. Live values of every kind across the loop header, one call only
function kinds(n) {
  var i32 = 7, dbl = 0.5, nz = -0, nan = NaN, s = "s", o = { x: 1 }, arr = [1, 2.5, "a"], t = true,
    u = undefined, nl = null, big = 2147483647, f = function (v) { return v + 1; };
  var captured = 0;
  var bump = function () { captured++; };
  var acc = 0, cat = "";
  for (var i = 0; i < n; i++) {
    acc = (acc + i32 + f(i & 3)) | 0;
    dbl = dbl * 1.0000001 + 0.25;
    if ((i & 1023) === 0) { cat += s; bump(); o.x += arr.length; }
    if (t && u === undefined && nl === null) big = (big + 1) | 0;
  }
  return [acc, dbl.toFixed(3), 1 / nz, nan !== nan, cat.length, o.x, arr[1], big, captured].join(",");
}
out.push(kinds(30000));

// 2. A deopt right after entering optimized code: the loop's values change kind past the threshold
function changes(n, at) {
  var x = 1, y = 2, z = "z", acc = 0;
  for (var i = 0; i < n; i++) {
    if (i === at) { x = 1.5; y = "y"; z = 3; }
    acc += x;
    acc = acc + (typeof y === "string" ? 1 : y) + (typeof z === "number" ? z : 0);
  }
  return acc + ":" + x + ":" + y + ":" + z;
}
out.push(changes(5000, 2001));
out.push(changes(5000, 2003));
out.push(changes(9000, 4500));
out.push(changes(20000, 19999));

// 3. Nested loops: the hot inner loop's header is the entry; the outer loop goes on around it
function nested(n, m) {
  var total = 0, rows = [];
  for (var r = 0; r < n; r++) {
    var row = 0;
    for (var c = 0; c < m; c++) row += (r ^ c) & 7;
    rows.push(row);
    total += row;
  }
  return total + "/" + rows.length + "/" + rows[n - 1];
}
out.push(nested(3, 4000));
out.push(nested(40, 300));

// 4. Exceptions thrown from the optimized loop reach the caller's handler
function thrower(n, at) {
  var a = [];
  for (var i = 0; i < n; i++) {
    a.push(i);
    if (i === at) throw new Error("at " + i + " len " + a.length);
  }
  return a.length;
}
try { thrower(10000, 7000); } catch (e) { out.push(e.message); }
try { out.push(thrower(10000, -1)); } catch (e) { out.push("no"); }
try { thrower(10000, 2500); } catch (e) { out.push(e.message); }

// 5. Recursion: every level has its own long loop
function rec(d) {
  var s = 0;
  for (var i = 0; i < 3000; i++) s = (s + i * d) | 0;
  return d > 0 ? s + rec(d - 1) : s;
}
out.push(rec(5));

// 6. `this`, arguments and a method call from the loop; result through a return in the loop
function Acc(k) { this.k = k; this.v = 0; }
Acc.prototype.run = function (n, stop) {
  for (var i = 0; ; i++) {
    this.v += this.k;
    if (i === stop) return this.v + n;
  }
};
out.push(new Acc(3).run(1, 6000), new Acc(0.5).run(2, 2999));

// 7. A loop Tier 2 cannot compile (for-of) still finishes
function forOf(n) {
  var a = [];
  for (var i = 0; i < n; i++) a.push(i);
  var s = 0;
  for (var v of a) s += v;
  return s;
}
out.push(forOf(5000));

// 8. Doubles and -0 kept live across entry, then read after the loop
function negz(n) {
  var z = -0, d = 0.1, k = 0;
  while (k < n) { d += 0.1; k++; }
  return (1 / z) + ":" + d.toFixed(4) + ":" + (z === 0 && 1 / z < 0);
}
out.push(negz(10000));

// 9. Values changing representation after entry many times, until the function stops deopting
function flip(n) {
  var v = 0, s = 0;
  for (var i = 0; i < n; i++) {
    if (i % 2500 === 2499) v = (i & 1) ? v + 0.5 : "" + i;
    s = typeof v === "number" ? s + v : s + v.length;
  }
  return s;
}
out.push(flip(30000));

console.log(out.join("\n"));
