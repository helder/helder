// A loop whose int product overflows on most iterations: optimized code's
// overflow exit is taken again and again. Once taken it must be compiled in,
// and exits that resume the baseline, which OSRs back into optimized code,
// must not grow the native stack each time (they did: a segfault).
function work(n) {
  var marks = [], x = 0;
  for (var i = 0; i < n; i++) {
    x = (x * 1103515245 + 12345) & 0x7fffffff;
    if (i % 100000 === 0) marks.push(i);
  }
  return marks.length + x;
}
console.log(work(3000000));
console.log(work(10));
