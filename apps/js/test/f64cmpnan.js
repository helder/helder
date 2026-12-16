// Double compares kept as values (not fused into a branch), NaN included: != and the negated
// forms are true when unordered
function cmps(a, b) {
	var x = a * 1.5, y = b * 0.5;
	var ne = x != y, eq = x == y, lt = x < y, le = x <= y, gt = x > y, ge = x >= y;
	var nlt = !(x < y), nge = !(x >= y);
	return [ne, eq, lt, le, gt, ge, nlt, nge].map(Number).join("");
}
var vals = [1, 2, NaN, -0, 0, 3.25, -7, Infinity];
var out = [];
for (var it = 0; it < 3000; it++) {
	var s = "";
	for (var i = 0; i < vals.length; i++) for (var j = 0; j < vals.length; j++) s += cmps(vals[i], vals[j]) + " ";
	if (it == 0 || it == 2999) out.push(s);
}
console.log(out.join("\n"));
console.log(out[0] === out[1]);
