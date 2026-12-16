// Holes and NaNs reaching loads whose hole test was merged into the following unbox, and
// increments whose overflow check a dominating bounds check removed.
function sumInt(w, n) {
	var s = 0;
	for (var j = 0; j < n; j++) s = (s + w[j] * 3) | 0;
	return s;
}
function addInto(w, j, c, n) {
	// w[j] + c: hole test merged into the int unbox; j++ after the bounds check cannot overflow
	while (--n >= 0) {
		var l = w[j] + c;
		c = l >> 28;
		w[j++] = l & 0xfffffff;
	}
	return c;
}
function sumDbl(x, n) {
	var s = 0;
	for (var i = 0; i < n; i++) s += x[i] * 0.5;
	return s;
}
var out = [];
var w = [];
for (var i = 0; i < 64; i++) w.push(i * 1000003 & 0xfffffff);
w.push(1.5); w.pop(); // a holey/val kind
var c = 0;
for (var r = 0; r < 3000; r++) c = addInto(w, r & 31, c + r, 30);
out.push(c, sumInt(w, 64));
// a hole appears after warm-up
var w2 = w.slice();
delete w2[10];
var c2 = 7;
try { c2 = addInto(w2, 5, 7, 20); } catch (e) { c2 = 'E'; }
out.push(c2, String(w2[10]), w2[11]);
// a double appears
w2[12] = 0.25;
out.push(addInto(w2, 12, 3, 4));
// doubles with holes and NaN
var x = [];
for (var i = 0; i < 100; i++) x.push(i + 0.5);
for (var r = 0; r < 3000; r++) sumDbl(x, 100);
out.push(sumDbl(x, 100));
x[50] = NaN;
out.push(sumDbl(x, 100));
x[50] = 1.25;
var x2 = x.slice(); delete x2[20];
out.push(sumDbl(x2, 100));
x2[21] = 'str';
out.push(sumDbl(x2, 100));
// index increments near the int32 limit stay exact
function last(a, i) { var v = a[i]; i++; return [v, i]; }
var arr = [1, 2, 3];
for (var r = 0; r < 5000; r++) last(arr, r % 3);
out.push(last(arr, 2).join(','), last(arr, 2147483647).join(','), last(arr, -1).join(','));
console.log(out.join(' '));
