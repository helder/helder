// Prototype changes and writes to constant globals after warm-up, in code that guards both
// with one shared epoch check.
var SCALE = 3;
function P(x) { this.x = x; }
P.prototype.get = function () { return this.x * SCALE; };
function sum(arr, n) {
	var s = 0;
	for (var i = 0; i < n; i++) s += arr[i].get() + SCALE;
	return s;
}
function mutate(k) {
	if (k == 1) P.prototype.get = function () { return this.x * 2; };
	if (k == 2) SCALE = 5;
	if (k == 3) Object.prototype.extra = 1;
	if (k == 4) P.prototype.get = function () { return -this.x; };
}
var arr = [];
for (var i = 0; i < 50; i++) arr.push(new P(i));
var out = [];
for (var r = 0; r < 6000; r++) {
	var v = sum(arr, 50);
	if (r % 1000 == 999) { out.push(v); mutate((r + 1) / 1000); }
}
// a mutation from inside the loop, through a call
function sum2(arr, n, at) {
	var s = 0;
	for (var i = 0; i < n; i++) { if (i == at) mutate(1 + (i & 3)); s += arr[i].get() + SCALE; }
	return s;
}
for (var r = 0; r < 3000; r++) sum2(arr, 50, -1);
out.push(sum2(arr, 50, 20), sum2(arr, 50, 30), sum2(arr, 50, -1));
console.log(out.join(' '));
