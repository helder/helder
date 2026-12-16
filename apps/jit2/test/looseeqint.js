// == and != against values known to be ints, with every kind of other operand.
var K = 5;
function eqK(x) { return x == K; }
function neK(x) { return x != K; }
function eqBox(x, i) { var k = i | 0; return x == k; }
var vals = [5, 4, 5.0, 5.5, -0, 0, '5', ' 5 ', '5x', true, false, null, undefined, NaN,
	{ valueOf: function () { return 5; } }, [5], [4], new Number(5), Infinity];
var out = [];
for (var r = 0; r < 4000; r++) { eqK(r & 7); neK(r & 7); eqBox(r & 7, 5); }
for (var i = 0; i < vals.length; i++) out.push((eqK(vals[i]) ? 1 : 0) + '' + (neK(vals[i]) ? 1 : 0) + (eqBox(vals[i], 5) ? 1 : 0) + (eqBox(vals[i], 0) ? 1 : 0));
console.log(out.join(' '));
