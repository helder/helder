// object-ops (framework)
import {bench} from './bench.mjs'

function benchObjectOps() {
	const base = { className: "card", role: "region", tabIndex: 0, hidden: false, width: 320, height: 180, padding: 12, margin: 8 };
	const overrides = [];
	for (let i = 0; i < 200; i++) {
		overrides.push({
			id: "item-" + i,
			width: 300 + (i & 63),
			active: (i & 1) === 0,
			count: i,
			label: "Row " + i,
		});
	}
	let acc = 0;
	for (let iter = 0; iter < 15; iter++) {
		for (let i = 0; i < overrides.length; i++) {
			const merged = Object.assign({}, base, overrides[i]);
			const cloned = { ...merged, iter: iter };
			const ks = Object.keys(cloned);
			const vs = Object.values(cloned);
			const es = Object.entries(overrides[i]);
			acc += ks.length + vs.length + es.length + cloned.width + cloned.count;
		}
	}
	return acc;
}

bench('object-ops', benchObjectOps)
