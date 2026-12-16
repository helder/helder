// Int compares kept as values under register pressure: with the operands and the result spilled, the
// result is built in an operand's scratch register
function f(n, k) {
	var a0 = n | 0, a1 = (n + 1000) | 0, a2 = (n + 2000) | 0, a3 = (n + 3000) | 0, a4 = (n + 4000) | 0;
	var a5 = (n * 3) | 0, a6 = (n * 5) | 0, a7 = (n * 7) | 0, a8 = (n ^ 4660) | 0, a9 = (n - 4096) | 0;
	var b0 = (k + 1) | 0, b1 = (k * 2) | 0, b2 = (k ^ 255) | 0, b3 = (k + 70000) | 0, b4 = (k - 513) | 0;
	var acc = 0;
	for (var i = 0; i < 40; i++) {
		var c0 = a0 < b0, c1 = a1 > b1, c2 = a2 <= b2, c3 = a3 >= b3, c4 = a4 == b4;
		var c5 = a5 != b0, c6 = a6 < b1, c7 = a7 > b2, c8 = a8 <= b3, c9 = a9 >= b4;
		acc = (acc + c0 + c1 * 2 + c2 * 4 + c3 * 8 + c4 * 16 + c5 * 32 + c6 * 64 + c7 * 128 + c8 * 256 + c9 * 512) | 0;
		a0 = (a0 + 257) | 0; a1 = (a1 - 259) | 0; a2 = (a2 + 263) | 0; a3 = (a3 ^ 269) | 0; a4 = (a4 + 271) | 0;
		a5 = (a5 - 277) | 0; a6 = (a6 + 281) | 0; a7 = (a7 ^ 283) | 0; a8 = (a8 + 293) | 0; a9 = (a9 - 307) | 0;
		b0 = (b0 + 311) | 0; b1 = (b1 ^ 313) | 0; b2 = (b2 + 317) | 0; b3 = (b3 - 331) | 0; b4 = (b4 + 337) | 0;
	}
	return acc + a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9 + b0 + b1 + b2 + b3 + b4;
}
var s = 0;
for (var j = 0; j < 4000; j++) s = (s + f(j * 1013, j * 7919 - 20000)) | 0;
console.log(s);
