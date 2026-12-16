// Overflow-checked multiplies of unknown-range ints, with and without -0 observed.
function obs(a, b) { return 1 / (a * b); }                 // sign observed
function bits(a, b) { return (a * b) | 0; }                // sign not observed
function sumsq(arr, k) { var s = 0; for (var i = 0; i < arr.length; i++) s = (s + ((arr[i] >> 3) * k & 0xffff)) | 0; return s; }
var arr = [];
for (var i = 0; i < 64; i++) arr.push((i * 2654435761) | 0);
var out = [];
for (var r = 0; r < 4000; r++) { obs(r - 2000, 3); bits(r * 99991, r - 2000); sumsq(arr, r - 2000); }
out.push(obs(0, -5), obs(-5, 0), obs(0, 5), obs(3, -7));
out.push(bits(0, -5), bits(65536, 65536), bits(-65536, 65537), bits(2147483647, 2));
out.push(sumsq(arr, -3), sumsq(arr, 0), sumsq(arr, 123456));
console.log(out.join(' '));
