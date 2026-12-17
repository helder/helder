// Element ICs (GET_ELEM, SET_ELEM) over every kind of array, strings and ropes, dictionary and keyed
// objects, hot (Tier 1, then Tier 2), and at sites compiled before they ran
const out = [];
function log(...x) { out.push(x.map(v => typeof v === 'bigint' ? v + 'n' : Object.is(v, -0) ? '-0' : String(v)).join(' ')); }
function run(name, f) {
	const get = new Function('a', 'i', 'return a[i];'), set = new Function('a', 'i', 'v', 'a[i] = v;');
	let r;
	for (let k = 0; k < 3000; k++) r = f(k, get, set);
	log(name, r);
}

run('int', (k, get, set) => { const a = [1, 2, 3, k]; return get(a, 3) + get(a, 1.0) + (get(a, 7) === undefined); });
run('dbl', (k, get, set) => { const a = [1.5, 2.5, k + 0.5]; return get(a, 2) + get(a, -0); });
run('val', (k, get, set) => { const a = ['x', {}, k]; return String(get(a, 0)) + get(a, 2); });
run('holey', (k, get, set) => { const a = [1, , 3]; a[5] = 'z'; return String(get(a, 1)) + get(a, 5) + get(a, 4); });
run('holeyproto', (k, get, set) => { Array.prototype[1] = 'P'; const a = [1, , 3]; const r = get(a, 1); delete Array.prototype[1]; return r; });
run('holeydbl', (k, get, set) => { const a = [1.5, , 3.5]; return String(get(a, 1)) + get(a, 2); });
run('u8', (k, get, set) => { const a = new Uint8Array(4); set(a, 1, 300 + k); set(a, 2, -1); set(a, 3, 2.7); return get(a, 1) + ',' + get(a, 2) + ',' + get(a, 3); });
run('i32', (k, get, set) => { const a = new Int32Array(3); set(a, 0, -5); set(a, 1, 2 ** 31 + k); set(a, 2, -0); return get(a, 0) + ',' + get(a, 1) + ',' + Object.is(get(a, 2), 0); });
run('f64', (k, get, set) => { const a = new Float64Array(3); set(a, 0, k); set(a, 1, NaN); set(a, 2, 1.25); const u = new Uint8Array(a.buffer); u[15] = 0xff; u[14] = 0xff; return get(a, 0) + ',' + get(a, 1) + ',' + get(a, 2); });
run('str', (k, get, set) => { const s = 'hello' + k; return get(s, 0) + get(s, 4) + get(s, 99) + get(s, 1.0); });
run('rope', (k, get, set) => { let s = 'ab'; for (let i = 0; i < 20; i++) s = s + 'cd' + i; return get(s, 30) + get(s, 0); });
run('utf16', (k, get, set) => { const s = 'h\u00e9\u4e2d' + k; return get(s, 2) + get(s, 1); });
run('strneg', (k, get, set) => get('abc', -1) + get('abc', 3) + get('abc', 'length'));
run('objint', (k, get, set) => { const o = {}; for (let i = 0; i < 20; i++) o[i] = i * 2; delete o.x; return get(o, 7) + get(o, 19) + String(get(o, 25)); });
run('keyed', (k, get, set) => { const o = { a: 1, b: 2, ['c' + (k & 1)]: 3 }; const ks = ['a', 'b', 'c0', 'c1', 'zz']; return ks.map(x => get(o, x)).join(); });
run('mixed', (k, get, set) => { const xs = [[1, 2], [1.5, 2.5], ['a', 'b'], new Int32Array([7, 8]), 'qr', { 1: 'o' }]; return xs.map(x => get(x, 1)).join(); });
run('setint', (k, get, set) => { const a = [1, 2, 3]; set(a, 0, 9); set(a, 1, 1.5); set(a, 2, 'x'); set(a, 3, 4); return a.join(); });
run('setdbl', (k, get, set) => { const a = [1.5, 2.5]; set(a, 0, 3); set(a, 1, 4.25); set(a, 1.0, NaN); return a.join(); });
run('setval', (k, get, set) => { const a = ['a', 'b']; set(a, 0, {}); set(a, 1, k); return String(a[0]) + a[1]; });
run('setholey', (k, get, set) => { const a = [1, , 'x']; set(a, 1, 'y'); set(a, 2, 3); return a.join(); });
run('setholeyint', (k, get, set) => { const a = [1, 2, 3]; delete a[1]; set(a, 0, 5); set(a, 2, -(2 ** 31)); return a.join() + (1 in a); });
run('setobjint', (k, get, set) => { const o = {}; for (let i = 0; i < 20; i++) o[i] = i; delete o.x; set(o, 3, 'v'); set(o, 30, 'w'); return o[3] + o[30]; });
run('setkeyed', (k, get, set) => { const o = { a: 1 }; set(o, 'a', 2); set(o, 'b', 3); return o.a + o.b; });
run('dblkey', (k, get, set) => { const a = [10, 20, 30]; return get(a, 1.5) + ',' + get(a, 2 ** 32) + ',' + get(a, NaN); });
run('negidx', (k, get, set) => { const a = [1, 2]; set(a, -1, 3 + (k & 1)); set(a, -0.5, 'h'); return get(a, -1) + ',' + get(a, -0.5) + ',' + a.length + ',' + get(a, 1); });
run('gc', (k, get, set) => { const a = []; for (let i = 0; i < 50; i++) set(a, i, {v: i}); let t = 0; for (let i = 0; i < 50; i++) t += get(a, i).v; return t; });
run('sym', (k, get, set) => { const s = Symbol('q'); const o = {[s]: 4}; return get(o, s); });
run('big', (k, get, set) => { const a = [1n, 2n]; set(a, 0, BigInt(k)); return get(a, 0) + get(a, 1); });
// sites compiled before they ran (the kinds recorded by the compiled code), then hot
function cold(name, xs, keys, vals) {
	const g = new Function('a', 'i', 'c', 'if (c) return a[i]; return 0;');
	const s = new Function('a', 'i', 'v', 'c', 'if (c) a[i] = v;');
	for (let k = 0; k < 3000; k++) { g(xs[0], keys[0], false); s(xs[0], keys[0], vals[0], false); }
	let r = [];
	for (let k = 0; k < 2000; k++) {
		const j = k % xs.length;
		s(xs[j], keys[j], vals[j], true);
		const v = g(xs[j], keys[j], true);
		if (k >= 2000 - xs.length) r.push(String(v));
	}
	log(name, r.join());
}
cold('c-int', [[1, 2, 3]], [1], [7]);
cold('c-dbl', [[1.5, 2.5]], [1], [7.5]);
cold('c-val', [['a', 'b']], [0], ['q']);
cold('c-holey', [[1, , 'x']], [1], ['h']);
cold('c-mix', [[1, 2], [1.5, 2], ['a', 'b'], new Float64Array(2), new Uint8Array(2), { k: 1 }, 'str'], [1, 0, 1, 1, 0, 'k', 1], [5, 6, 'v', 2.5, 9, 'kv', 0]);
cold('c-keyed', [{ a: 1 }, { b: 2, a: 3 }], ['a', 'a'], [10, 20]);
cold('c-dblkey', [[1, 2, 3]], [2.0], [8]);
console.log(out.join('\n'));
