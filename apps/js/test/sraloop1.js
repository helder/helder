// loop-carried mutable fields, deopt mid-loop via type change, nested loops
function Acc() { this.sum = 0; this.n = 0; }
function run(arr, m) {
  var a = new Acc();
  for (var i = 0; i < arr.length; i++) {
    for (var j = 0; j < m; j++) { a.sum += arr[i] * j; }
    a.n++;
  }
  return a.sum / (a.n || 1);
}
var t = 0, ints = [], dbls = [];
for (var i = 0; i < 50; i++) { ints.push(i); dbls.push(i + 0.25); }
for (var k = 0; k < 4000; k++) t += run(ints, k % 5);
t += run(dbls, 3);           // UNBOX / overflow deopt inside the inner loop
var mixed = ints.slice(); mixed[25] = "x"; // string concat path
var r = run(mixed, 2); console.log(typeof r, String(r).slice(0, 40));
for (var k = 0; k < 200; k++) t += run(dbls, k % 4);
var big = []; for (var i = 0; i < 50; i++) big.push(0x3fffffff);
t += run(big, 4);            // int overflow deopt
console.log(t);
