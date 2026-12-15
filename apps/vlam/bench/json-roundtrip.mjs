// json-roundtrip (framework)
import {bench} from './bench.mjs'

function benchJsonRoundtrip() {
	const payload = {
		version: "3.1.0",
		ok: true,
		generatedAt: "2026-12-08T00:00:00Z",
		meta: { page: 1, perPage: 80, total: 8000, filters: ["active", "verified", "recent"] },
		series: [],
	};
	for (let i = 0; i < 80; i++) {
		payload.series.push({
			id: "srv-" + i,
			region: i % 3 === 0 ? "us-east" : (i % 3 === 1 ? "eu-west" : "ap-south"),
			healthy: (i & 7) !== 0,
			latencyMs: 12.5 + (i % 19) * 0.75,
			tags: ["prod", "tier-" + (i & 3), "v2"],
			metrics: { cpu: (i * 13) % 100, mem: 256 + i * 4, rps: 1200 + i * 17, err: null },
		});
	}
	const seedJson = JSON.stringify(payload);
	let acc = 0;
	for (let iter = 0; iter < 25; iter++) {
		const obj = JSON.parse(seedJson);
		obj.meta.page = iter;
		const s = JSON.stringify(obj);
		acc += s.length + obj.series.length;
	}
	return acc;
}

bench('json-roundtrip', benchJsonRoundtrip)
