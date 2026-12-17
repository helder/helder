// Maps kept alive across collections. A new Map's state array holds its keys and values arrays;
// a collection while those are allocated promotes the state, and the arrays stored in it after that
// must survive the next collection.
var keep = [];
for (var i = 0; i < 150000; i++) { var m = new Map(); m.set(i, i * 2); keep.push(m); }
var bad = 0, first = -1;
for (var k = 0; k < keep.length; k++) { var m = keep[k]; if (m.size !== 1 || m.get(k) !== k * 2) { bad++; if (first < 0) first = k; } }
console.log(keep.length, bad, first);
