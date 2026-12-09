// string-regex (framework)
import {bench} from './bench.mjs'

function benchStringRegex() {
	const lines = [];
	for (let i = 0; i < 120; i++) {
		lines.push(`const item_${i} = { name: "widget-${i}", width: ${100 + i}px, color: "#${(0x100000 + i * 7919).toString(16).slice(0, 6)}" };`);
	}
	const doc = lines.join("\n");
	const identRe = /[a-zA-Z_][a-zA-Z0-9_-]*/g;
	const numRe = /\b\d+(?:px|em|%)?\b/g;
	const hexRe = /#[0-9a-fA-F]{6}/g;

	let acc = 0;
	for (let iter = 0; iter < 15; iter++) {
		const parts = doc.split("\n");
		let rebuilt = "";
		for (let i = 0; i < parts.length; i++) {
			const line = parts[i];
			const idx = line.indexOf("widget-");
			if (idx >= 0) acc += idx;
			rebuilt += `[${i}]: ${line.slice(0, 28)}\n`;
		}
		acc += rebuilt.length;
		let m;
		identRe.lastIndex = 0;
		while ((m = identRe.exec(doc)) !== null) acc += m[0].length;
		const nums = doc.match(numRe);
		if (nums) acc += nums.length;
		const replaced = doc.replace(hexRe, "#ffffff");
		acc += replaced.length;
	}
	return acc;
}

bench('string-regex', benchStringRegex)
