// raytrace (numeric)
import {bench} from './bench.mjs'

function benchRaytrace() {
	function Vec(x, y, z) { this.x = x; this.y = y; this.z = z; }
	Vec.prototype.add = function(v) { return new Vec(this.x + v.x, this.y + v.y, this.z + v.z); };
	Vec.prototype.sub = function(v) { return new Vec(this.x - v.x, this.y - v.y, this.z - v.z); };
	Vec.prototype.scale = function(s) { return new Vec(this.x * s, this.y * s, this.z * s); };
	Vec.prototype.dot = function(v) { return this.x * v.x + this.y * v.y + this.z * v.z; };
	Vec.prototype.norm = function() {
		const inv = 1 / Math.sqrt(this.x * this.x + this.y * this.y + this.z * this.z);
		return new Vec(this.x * inv, this.y * inv, this.z * inv);
	};

	const spheres = [
		{ c: new Vec(0, -1, 4), r: 1.0, col: 0.9 },
		{ c: new Vec(2, 0, 5), r: 1.1, col: 0.7 },
		{ c: new Vec(-2, 0.5, 4.5), r: 1.2, col: 0.6 },
		{ c: new Vec(0, -102, 5), r: 100.0, col: 0.4 },
	];
	const light = new Vec(-4, 8, -2).norm();
	const origin = new Vec(0, 0, 0);

	function intersect(ro, rd) {
		let bestT = 1e9, hit = null;
		for (let i = 0; i < spheres.length; i++) {
			const s = spheres[i];
			const oc = ro.sub(s.c);
			const b = oc.dot(rd);
			const c = oc.dot(oc) - s.r * s.r;
			const disc = b * b - c;
			if (disc > 0) {
				const t = -b - Math.sqrt(disc);
				if (t > 1e-4 && t < bestT) { bestT = t; hit = s; }
			}
		}
		if (hit === null) return 0;
		const p = ro.add(rd.scale(bestT));
		const n = p.sub(hit.c).norm();
		const diff = n.dot(light);
		return diff > 0 ? diff * hit.col : 0.05 * hit.col;
	}

	let acc = 0;
	const W = 72, H = 54;
	for (let y = 0; y < H; y++) {
		const fy = (H * 0.5 - y) / H;
		for (let x = 0; x < W; x++) {
			const fx = (x - W * 0.5) / H;
			const dir = new Vec(fx, fy, 1).norm();
			acc += intersect(origin, dir);
		}
	}
	return Math.round(acc * 1000);
}

bench('raytrace', benchRaytrace)
