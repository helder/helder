'use strict';
// for_of_next's value as its tag says: numbers, then strings, then numbers again from the same loop
function sum(a) {
  var s = 0, n = 0;
  for (const x of a) { s += x; n++; }
  return s + ':' + n;
}
var out = [];
for (var i = 0; i < 400; i++) {
  var r1 = sum([1, 2, 3, i]), r2 = sum(['a', 'b']), r3 = sum(new Set([i, 2.5]));
  if (i % 100 === 0) out.push(r1, r2, r3);
}
console.log(out.join(' '));
