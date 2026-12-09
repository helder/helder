// poly-ic (jit-ic)
import {bench} from './bench.mjs'

function benchPolyIc() {
	// 6 distinct shapes all sharing x, y, w, h, tag in different slot orders
	const nodes = new Array(600);
	for (let i = 0; i < 600; i++) {
		const k = i % 6;
		if (k === 0) nodes[i] = { x: i, y: i + 1, w: 10, h: 20, tag: 1 };
		else if (k === 1) nodes[i] = { a: 1, x: i, y: i + 1, w: 12, h: 22, tag: 2 };
		else if (k === 2) nodes[i] = { tag: 3, h: 24, w: 14, y: i + 1, x: i };
		else if (k === 3) nodes[i] = { b: 2, c: 3, x: i, w: 16, y: i + 1, h: 26, tag: 4 };
		else if (k === 4) nodes[i] = { y: i + 1, x: i, tag: 5, d: 4, w: 18, h: 28 };
		else nodes[i] = { e: 5, f: 6, g: 7, x: i, y: i + 1, w: 20, h: 30, tag: 6 };
	}

	function measure(n) {
		return n.x + n.y * 2 + n.w * n.h + n.tag;
	}
	function translate(n, dx, dy) {
		n.x = n.x + dx;
		n.y = n.y + dy;
	}

	let sum = 0;
	for (let iter = 0; iter < 80; iter++) {
		for (let i = 0; i < nodes.length; i++) {
			const n = nodes[i];
			sum += measure(n);
			translate(n, 1, -1);
		}
	}
	return sum;
}

bench('poly-ic', benchPolyIc)
