var a = [1, 2, 3], o = {x: 1, "2": 5}, s = 0;
for (var i = 0; i < 3; i++) { a[i] += i * 10; a[i] *= 2; }
o["x"] += 4; o[2] -= 1; o.y = 1; o["y"] |= 6;
var k = {toString: function () { s++; return "x"; }};
o[k] += 1;
var m = [[1, 2], [3, 4]];
for (var r = 0; r < 2; r++) for (var c = 0; c < 2; c++) m[r][c] += r + c * 0.5;
console.log(a.join(), o.x, o[2], o.y, s, m.join("|"));
