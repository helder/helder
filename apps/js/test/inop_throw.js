// `in` whose [[HasProperty]] throws (a proxy's has trap), in hot code
var calls = 0;
var thrower = new Proxy({}, { has: function (t, k) { calls++; if (k === 'bad') throw new Error('has:' + k); return k === 'x'; } });
var after = 0;
function probe(o, k) { var r = k in o; after++; return r; }
function run(o, k) {
	try { return String(probe(o, k)); } catch (e) { return 'caught ' + e.message; }
}
var out = [];
for (var i = 0; i < 3000; i++) {
	var k = i % 3 == 0 ? 'bad' : (i % 3 == 1 ? 'x' : 'y');
	var r = run(thrower, k);
	if (i < 9 || i > 2990) out.push(r);
}
console.log(out.join('\n'));
console.log("calls", calls, "after", after);
var plain = { a: 1 };
var n = 0;
for (var j = 0; j < 5000; j++) if (('a' in plain) && !('b' in plain)) n++;
console.log('plain', n);
