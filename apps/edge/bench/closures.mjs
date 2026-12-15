// closures (framework)
import {bench} from './bench.mjs'

function benchClosures() {
	function createSignal(initial) {
		let value = initial;
		const subs = [];
		const read = () => value;
		const write = (next) => {
			if (next !== value) {
				value = next;
				for (let i = 0; i < subs.length; i++) subs[i](value);
			}
		};
		const subscribe = (fn) => { subs.push(fn); };
		return [read, write, subscribe];
	}

	function createComputed(sourceRead, sourceSub, transform) {
		let cached = transform(sourceRead());
		const subs = [];
		sourceSub((v) => {
			const next = transform(v);
			if (next !== cached) {
				cached = next;
				for (let i = 0; i < subs.length; i++) subs[i](cached);
			}
		});
		return [() => cached, (fn) => subs.push(fn)];
	}

	const signals = [];
	let total = 0;
	for (let i = 0; i < 120; i++) {
		const factor = (i % 7) + 1;
		const bias = i * 3;
		const [get, set, sub] = createSignal(i);
		const [get2, sub2] = createComputed(get, sub, (v) => v * factor + bias);
		const [get3, sub3] = createComputed(get2, sub2, (v) => (v ^ (v >>> 2)) + factor);
		sub3((v) => { total += v & 1023; });
		signals.push([get3, set]);
	}
	for (let round = 0; round < 180; round++) {
		for (let i = 0; i < signals.length; i++) {
			signals[i][1](round * 3 + i);
			total += signals[i][0]() & 255;
		}
	}
	return total;
}

bench('closures', benchClosures)
