// The first push of a non-int into an empty array from compiled code (the array takes the element's kind),
// then more pushes, growth past inline storage, arrays emptied by pop and reused, and young objects kept
// only by such arrays across collections
function Coll() { this.elms = new Array(); }
Coll.prototype.add = function (e) { return this.elms.push(e); };
function P(x) { this.x = x; }
function run(n) {
  var keep = [], sum = 0;
  for (var i = 0; i < n; i++) {
    var c = new Coll(), k = i % 6;
    if (k === 0) sum += c.add(new P(i));
    else if (k === 1) sum += c.add(i + 0.5);
    else if (k === 2) sum += c.add("s" + (i % 10));
    else if (k === 3) sum += c.add(null);
    else if (k === 4) { c.add(i); c.elms.pop(); sum += c.add(new P(-i)); }
    else { for (var j = 0; j < 9; j++) sum += c.add(j & 1 ? new P(j) : j * 1.5); }
    if (i % 97 === 0) keep.push(c);
    var junk = []; for (var g = 0; g < 4; g++) junk.push({ g: g, s: "junk" + g });
  }
  var check = 0;
  for (var q = 0; q < keep.length; q++) {
    var e = keep[q].elms;
    for (var r = 0; r < e.length; r++) {
      var v = e[r];
      check = (check + (v instanceof P ? v.x : typeof v === "number" ? Math.floor(v * 2) : typeof v === "string" ? v.length : 7)) | 0;
    }
  }
  return [sum, check, keep.length];
}
console.log(run(1000).join(","));
for (var t = 0; t < 20; t++) run(5000);
console.log(run(60000).join(","));
