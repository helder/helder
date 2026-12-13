var o = {a: {n: 1}, arr: [[1], [2]]}, i = 0;
o.a.n += 2; o.a["n"] *= 3;
o.arr[i++][0] += 10; o.arr[i][0]++;
var b = {c: {d: [5]}}; b.c.d[0] -= 1; b.c["d"][0] <<= 2;
var r = o.a.n++ + ++o.a.n;
console.log(o.a.n, o.arr.join(), i, b.c.d[0], r, (o.a.n = 4) + o.a.n);
