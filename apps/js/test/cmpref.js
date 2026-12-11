// < <= > >= of a field's value (a reference) and a number, then of one that is no number
function P(v) { this.options = { ecmaVersion: v }; this.lim = v + 1; }
P.prototype.count = function (n) {
	var c = 0;
	for (var i = 0; i < n; i++) {
		if (this.options.ecmaVersion >= 11) c += 1;
		if (this.options.ecmaVersion < 6) c += 2;
		var e = this.options.ecmaVersion, l = this.lim;
		if (e > l) c += 4;
		if (i <= e) c += 8;
	}
	return c;
};
var out = [];
var ps = [new P(5), new P(11), new P(2020)];
for (var r = 0; r < 300; r++) for (var j = 0; j < ps.length; j++) out.push(ps[j].count(40));
var s = 0;
for (var k = 0; k < out.length; k++) s += out[k];
console.log(s);
// then strings, undefined and objects
var odd = [new P(0), new P(0), new P(0)];
odd[0].options.ecmaVersion = "12"; odd[1].options.ecmaVersion = undefined; odd[2].options.ecmaVersion = { valueOf() { return 7; } };
odd[0].lim = "3";
for (var j = 0; j < odd.length; j++) console.log(odd[j].count(10));
for (var r = 0; r < 300; r++) s += ps[r % 3].count(20);
console.log(s);
