// map-set (framework)
import {bench} from './bench.mjs'

function benchMapSet() {
	const strKeys = new Array(500);
	for (let i = 0; i < 500; i++) strKeys[i] = "node_key_" + i;

	let acc = 0;
	for (let iter = 0; iter < 25; iter++) {
		const m = new Map();
		const s = new Set();
		for (let i = 0; i < 500; i++) {
			m.set(strKeys[i], i * 3 + iter);
			m.set(i, i * 5 + iter);
			s.add(strKeys[i]);
			s.add(i);
		}
		for (let i = 0; i < 500; i++) {
			const v1 = m.get(strKeys[i]);
			const v2 = m.get(i);
			if (s.has(strKeys[i]) && s.has(i)) acc += v1 + v2;
		}
		for (let i = 0; i < 250; i++) {
			m.delete(strKeys[i]);
			s.delete(i);
		}
		m.forEach((v) => { acc += v & 63; });
		acc += m.size + s.size;
	}
	return acc;
}

bench('map-set', benchMapSet)
