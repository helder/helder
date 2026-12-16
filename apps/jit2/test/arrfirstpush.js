// the first push onto an empty array decides its kind: objects, doubles, strings, -0, NaN, holes after
function mk(v) { var a = new Array(); a.push(v); return a; }
function mk2(v) { var a = []; a.push(v); a.push(1); a.push(v); return a; }
var vals = [{ x: 1 }, 1.5, -0, NaN, "s", null, undefined, true, 7, [1], 2147483648];
var out = [];
for (var k = 0; k < 3000; k++) for (var i = 0; i < vals.length; i++) {
  var a = mk(vals[i]), b = mk2(vals[i]);
  if (k == 2999) {
    a.push(2.25); a[5] = "h";
    out.push(JSON.stringify(a) + "|" + JSON.stringify(b) + "|" + (1 / a[0]) + "|" + a.length + "|" + (3 in a) + "|" + b.indexOf(vals[i]));
  }
}
console.log(out.join("\n"));
// many arrays that each get a few objects (collected while live ones keep their elements)
var keep = [];
for (var k = 0; k < 20000; k++) { var c = []; c.push({ k: k }); c.push({ k: k + 1 }); if (k % 1000 == 0) keep.push(c); }
var sum = 0; for (var i = 0; i < keep.length; i++) sum += keep[i][0].k + keep[i][1].k;
console.log(sum);
