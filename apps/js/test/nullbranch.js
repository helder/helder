var vals = [undefined, null, 0, -0, 1, false, true, "", "x", NaN, {}, [], function () {}, 1.5, -1];
function br(v) { var n = 0; if (v == null) n += 1; if (v === undefined) n += 2; if (v === null) n += 4; if (v != null) n += 8; if (v !== undefined) n += 16; return n; }
function mat(v) { var a = v == null, b = v === undefined, c = v === null; return (a ? 1 : 0) + (b ? 2 : 0) + (c ? 4 : 0) + "" + a + b + c; }
function loop(o) { var n = 0; while (o != null) { n++; o = o.next; } return n; }
var out = [], s = 0;
for (var r = 0; r < 3000; r++) {
  for (var i = 0; i < vals.length; i++) s += br(vals[i]);
  var l = null; for (var k = 0; k < (r % 7); k++) l = {next: l}; s += loop(l);
  if (r % 500 === 0) for (var i = 0; i < vals.length; i++) out.push(mat(vals[i]));
}
console.log(s, out.join(","));
