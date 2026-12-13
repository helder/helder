import sys
MM = '''function makeMatrix(n, seed) {
	const m = [];
	for (let i = 0; i < n; i++) {
		const row = [];
		for (let j = 0; j < n; j++) row.push(((i * 7 + j * 3 + seed) % 11) * 0.5);
		m.push(row);
	}
	return m;
}
function multiply(a, b, c, n) {
	for (let i = 0; i < n; i++) {
		const ai = a[i], ci = c[i];
		for (let j = 0; j < n; j++) {
			let s = 0;
			for (let k = 0; k < n; k++) s += ai[k] * b[k][j];
			ci[j] = s;
		}
	}
}
const MA = makeMatrix(64, 1), MB = makeMatrix(64, 2), MC = makeMatrix(64, 0);
for (let w = 0; w < WARM; w++) multiply(MA, MB, MC, 0);
let t = 0;
for (let r = 0; r < REPS; r++) {
	multiply(MA, MB, MC, 64);
	for (let i = 0; i < 64; i++) t += MC[i][(i * 5 + r) % 64];
}
console.log(t);
'''
NB = '''function Body(x, y, z, vx, vy, vz, mass) {
	this.x = x; this.y = y; this.z = z;
	this.vx = vx; this.vy = vy; this.vz = vz;
	this.mass = mass;
}
function advance(bodies, n, dt) {
	for (let i = 0; i < n; i++) {
		const bi = bodies[i];
		for (let j = i + 1; j < n; j++) {
			const bj = bodies[j];
			const dx = bi.x - bj.x, dy = bi.y - bj.y, dz = bi.z - bj.z;
			const d2 = dx * dx + dy * dy + dz * dz;
			const mag = dt / (d2 * Math.sqrt(d2));
			bi.vx -= dx * bj.mass * mag;
			bi.vy -= dy * bj.mass * mag;
			bi.vz -= dz * bj.mass * mag;
			bj.vx += dx * bi.mass * mag;
			bj.vy += dy * bi.mass * mag;
			bj.vz += dz * bi.mass * mag;
		}
	}
	for (let i = 0; i < n; i++) {
		const b = bodies[i];
		b.x += dt * b.vx;
		b.y += dt * b.vy;
		b.z += dt * b.vz;
	}
}
function energy(bodies) {
	let e = 0;
	for (let i = 0; i < bodies.length; i++) {
		const bi = bodies[i];
		e += 0.5 * bi.mass * (bi.vx * bi.vx + bi.vy * bi.vy + bi.vz * bi.vz);
		for (let j = i + 1; j < bodies.length; j++) {
			const bj = bodies[j];
			const dx = bi.x - bj.x, dy = bi.y - bj.y, dz = bi.z - bj.z;
			e -= (bi.mass * bj.mass) / Math.sqrt(dx * dx + dy * dy + dz * dz);
		}
	}
	return e;
}
const PI = 3.141592653589793, SOLAR_MASS = 4 * PI * PI, DPY = 365.24;
const bodies = [
	new Body(0, 0, 0, 0, 0, 0, SOLAR_MASS),
	new Body(4.84143144246472090e+00, -1.16032004402742839e+00, -1.03622044471123109e-01, 1.66007664274403694e-03 * DPY, 7.69901118419740425e-03 * DPY, -6.90460016972063023e-05 * DPY, 9.54791938424326609e-04 * SOLAR_MASS),
	new Body(8.34336671824457987e+00, 4.12479856412430479e+00, -4.03523417114321381e-01, -2.76742510726862411e-03 * DPY, 4.99852801234917238e-03 * DPY, 2.30417297573763929e-05 * DPY, 2.85885980666130812e-04 * SOLAR_MASS),
	new Body(1.28943695621391310e+01, -1.51111514016986312e+01, -2.23307578892655734e-01, 2.96460137564761618e-03 * DPY, 2.37847173959480950e-03 * DPY, -2.96589568540237556e-05 * DPY, 4.36624404335156298e-05 * SOLAR_MASS),
	new Body(1.53796971148509165e+01, -2.59193146099879641e+01, 1.79258772950371181e-01, 2.68067772490389322e-03 * DPY, 1.62824170038242295e-03 * DPY, -9.51592254519715870e-05 * DPY, 5.15138902046611451e-05 * SOLAR_MASS),
];
let px = 0, py = 0, pz = 0;
for (let i = 0; i < bodies.length; i++) {
	px += bodies[i].vx * bodies[i].mass; py += bodies[i].vy * bodies[i].mass; pz += bodies[i].vz * bodies[i].mass;
}
bodies[0].vx = -px / SOLAR_MASS; bodies[0].vy = -py / SOLAR_MASS; bodies[0].vz = -pz / SOLAR_MASS;
for (let w = 0; w < WARM; w++) advance(bodies, 0, 0.01);
for (let s = 0; s < REPS; s++) advance(bodies, bodies.length, 0.01);
console.log(energy(bodies).toFixed(12));
'''
for name, src in [('mm', MM), ('nb', NB)]:
    for r in sys.argv[1:]:
        open(f'{name}_{r}.js', 'w').write(src.replace('REPS', r).replace('WARM', '0'))
        open(f'{name}w_{r}.js', 'w').write(src.replace('REPS', r).replace('WARM', '1000'))
