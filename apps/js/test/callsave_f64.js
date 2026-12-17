// Doubles kept in caller-saved FPRs across calls outside a loop (SsaInst.callSaves): ARM64 stores them
// to their spill slots below the frame pointer and loads them back after each call
var sink = [];
function g(x) { sink.push(x); if (sink.length > 100) sink.length = 0; return x + 1; }
function f(a, b) {
  var d1 = a * 1.5, d2 = b * 2.5, d3 = a / 3.25, d4 = b - 0.75, d5 = a * 0.125, d6 = b / 7.5;
  var d7 = a + 0.3, d8 = b + 0.7, d9 = a * 9.5, d10 = b * 10.25, d11 = a - 11.5, d12 = b - 12.75;
  var s = g(a) + String(b).length;   // calls, outside the loop
  for (var i = 0; i < 8; i++) {
    s += d1 * d2 + d3 * d4 + d5 * d6 + d7 * d8 + d9 * d10 + d11 * d12 + i;
    d1 += 0.5; d12 -= 0.25;
  }
  return s;
}
var r = 0;
for (var k = 0; k < 20000; k++) r += f(k & 7, k & 3);
console.log(r);
