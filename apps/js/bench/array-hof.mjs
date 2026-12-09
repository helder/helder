// array-hof (framework)
import {bench} from './bench.mjs'

function benchArrayHof() {
	const items = new Array(1500);
	for (let i = 0; i < items.length; i++) {
		items[i] = { id: i, value: (i * 37) % 1000, active: (i & 3) !== 0, group: i & 7, weight: 1 + (i % 5) };
	}
	let checksum = 0;
	for (let iter = 0; iter < 15; iter++) {
		const active = items.filter((x) => x.active && x.value > 150);
		const mapped = active.map((x) => ({ id: x.id, score: x.value * x.weight + iter, group: x.group }));
		let sum = mapped.reduce((acc, x) => acc + x.score, 0);
		let bonus = 0;
		mapped.forEach((x, idx) => { bonus += (x.id ^ idx) & 15; });
		checksum += sum + bonus;
	}
	return checksum;
}

bench('array-hof', benchArrayHof)
