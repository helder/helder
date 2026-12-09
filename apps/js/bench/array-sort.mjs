// array-sort (framework)
import {bench} from './bench.mjs'

function benchArraySort() {
	let acc = 0;
	for (let iter = 0; iter < 20; iter++) {
		const arr = [];
		let s = 1234567 + iter * 9973;
		for (let i = 0; i < 1000; i++) {
			s = (s * 1103515245 + 12345) & 0x7fffffff;
			arr.push({ key: s % 10000, idx: i });
		}
		arr.sort((a, b) => a.key - b.key);
		const slice = arr.slice(100, 900);
		for (let i = 0; i < slice.length; i += 10) acc += slice[i].key;
		while (arr.length > 950) acc += arr.pop().idx;
	}
	return acc;
}

bench('array-sort', benchArraySort)
