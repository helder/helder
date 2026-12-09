#!/usr/bin/env node
// Repeatable JS engine benchmark suite (Helder JS vs Node/V8, zero external downloads).
// Covers classic JetStream2 / SunSpider / Octane + Speedometer3 framework-hot patterns:
//   - richards:       polymorphic task scheduler & packet dispatch
//   - deltablue:      object-oriented constraint solver & polymorphic method dispatch
//   - raytrace:       3D vector/sphere raytracer (numeric fields, allocation, Math.sqrt)
//   - nbody:          planetary N-body simulation (tight numeric property loops)
//   - crypto-sha256:  bitwise SHA-256 hashing over Uint32Array
//   - splay:          splay tree insert/find/remove (pointer chasing, allocation, GC)
//   - array-hof:      Array.prototype.map / filter / forEach / reduce over object arrays
//   - closures:       closure-heavy reactive signal/memo graph (upvalues & callbacks)
//   - object-ops:     Object.keys / values / entries / assign / spread on plain objects
//   - map-set:        Map & Set hot set/get/has/delete/iteration lookups
//   - string-regex:   template literals, concat, split/join/replace, RegExp exec/match
//   - json-roundtrip: JSON.parse + JSON.stringify on realistic nested API/dashboard payload
//   - poly-ic:        polymorphic & megamorphic property reads/writes across 4-8 shapes
//   - array-sort:     Array push/pop/slice/indexOf/includes + custom comparator sort
//
// Usage:
//   node tests/bench/js.mjs [--vs-node] [--node-only] [--skip-build] [--rebuild] [--json] [--stats] [--runs=N] [filter ...]

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const ROOT = path.resolve(import.meta.dirname, "../..");
const HERE = import.meta.dirname;
const ARGS = process.argv.slice(2);

if (ARGS.includes("--help") || ARGS.includes("-h")) {
	console.log("Usage: node tests/bench/js.mjs [--vs-node] [--node-only] [--skip-build] [--rebuild] [--json] [--stats] [--runs=N] [filter ...]");
	console.log("  --vs-node     Run both Helder JS and Node/V8 head-to-head");
	console.log("  --node-only   Run only Node/V8");
	console.log("  --skip-build  Reuse existing bin/bench/JsBench without mtime check");
	console.log("  --rebuild     Force rebuild of bin/bench/JsBench");
	console.log("  --json        Emit machine-readable JSON");
	console.log("  --stats       Print Helder JIT compilation/tier-up counters");
	console.log("  --runs=N      Timed runs per benchmark (default: 5)");
	process.exit(0);
}

let vsNode = false;
let nodeOnly = false;
let skipBuild = false;
let forceRebuild = false;
let jsonOut = false;
let showStats = false;
let runs = 5;
const filters = [];

for (const a of ARGS) {
	if (a === "--vs-node") vsNode = true;
	else if (a === "--node-only") nodeOnly = true;
	else if (a === "--skip-build") skipBuild = true;
	else if (a === "--rebuild") forceRebuild = true;
	else if (a === "--json") jsonOut = true;
	else if (a === "--stats") showStats = true;
	else if (a.startsWith("--runs=")) runs = Math.max(1, parseInt(a.slice(7), 10) || 5);
	else if (!a.startsWith("-")) filters.push(a);
}

function newestMtime(dir) {
	let max = 0;
	const stack = [dir];
	while (stack.length > 0) {
		const cur = stack.pop();
		for (const ent of fs.readdirSync(cur, { withFileTypes: true })) {
			const p = path.join(cur, ent.name);
			if (ent.isDirectory()) stack.push(p);
			else if (ent.name.endsWith(".hx")) {
				const m = fs.statSync(p).mtimeMs;
				if (m > max) max = m;
			}
		}
	}
	return max;
}

function buildRunner() {
	const osName = { darwin: "macos", win32: "windows" }[process.platform] ?? "linux";
	const base = path.join(ROOT, "bin/bench/JsBench");
	const exe = osName === "windows" ? `${base}.exe` : base;
	if (!forceRebuild && fs.existsSync(exe)) {
		if (skipBuild) return exe;
		const exeMtime = fs.statSync(exe).mtimeMs;
		const srcMtime = Math.max(
			fs.statSync(path.join(HERE, "JsBench.hx")).mtimeMs,
			newestMtime(path.join(ROOT, "helder/js")),
		);
		if (exeMtime >= srcMtime) return exe;
	}
	fs.mkdirSync(path.dirname(base), { recursive: true });
	const hxmcSrc = process.env.HXMC_SRC || path.join(ROOT, "node_modules/@hxmc/source");
	const hasMirJit = fs.existsSync(path.join(hxmcSrc, "hxmc/src/hxmc/Mir.hx"));
	const hxArgs = [
		"-D", "hxmc.markup-braces",
		"-cp", ROOT,
		"-cp", HERE,
		...(hasMirJit ? ["-cp", path.join(hxmcSrc, "hxmc/src"), "-cp", path.join(hxmcSrc, "haxe/src"), "-D", "helder.mir_jit"] : []),
		"-main", "JsBench",
		"-dce", "full",
		"-D", "helder.release",
		"-D", "helder.eval",
		"-D", `helder.os=${osName}`,
		...(osName === "linux" ? ["-D", "hxmc.libc=glibc"] : []),
		"--custom-target", `hxmc=${base}`,
	];
	const t0 = Date.now();
	if (!jsonOut) console.log(`js-bench: building ${path.relative(ROOT, exe)}...`);
	const res = spawnSync(process.execPath, [path.join(ROOT, "node_modules/@hxmc/cli/hxmc/bootstrap/haxe.mjs"), ...hxArgs], {
		cwd: ROOT,
		encoding: "utf8",
		stdio: ["ignore", "pipe", "pipe"],
	});
	if (res.status !== 0) {
		process.stderr.write((res.stdout || "") + (res.stderr || ""));
		process.exit(1);
	}
	if (!jsonOut) console.log(`js-bench: built ${path.relative(ROOT, exe)} in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
	return exe;
}

// Self-contained JS benchmark suite executed identically in Helder JS and Node/V8.
function generateBenchScript(selectedNames, numRuns) {
	return `"use strict";
const __emit = typeof __print === "function" ? __print : (s) => console.log(s);

function __median(arr) {
	const a = arr.slice().sort((x, y) => x - y);
	const m = (a.length / 2) | 0;
	return a.length % 2 === 0 ? (a[m - 1] + a[m]) / 2 : a[m];
}

// =========================================================================
// 1. Richards (Octane/JetStream-style task scheduler & polymorphic dispatch)
// =========================================================================
function benchRichards() {
	const ID_IDLE = 0, ID_WORKER = 1, ID_HANDLER_A = 2, ID_HANDLER_B = 3, ID_DEVICE_A = 4, ID_DEVICE_B = 5;
	const KIND_DEVICE = 0, KIND_WORK = 1;
	const STATE_RUNNING = 0, STATE_RUNNABLE = 1, STATE_SUSPENDED = 2, STATE_HELD = 4;
	const STATE_SUSPENDED_RUNNABLE = STATE_SUSPENDED | STATE_RUNNABLE;
	const STATE_NOT_HELD = ~STATE_HELD;

	class Packet {
		constructor(link, id, kind) {
			this.link = link;
			this.id = id;
			this.kind = kind;
			this.a1 = 0;
			this.a2 = [0, 0, 0, 0];
		}
		addTo(queue) {
			this.link = null;
			if (queue === null) return this;
			let peek, next = queue;
			while ((peek = next.link) !== null) next = peek;
			next.link = this;
			return queue;
		}
	}

	class TaskControlBlock {
		constructor(link, id, priority, queue, task) {
			this.link = link;
			this.id = id;
			this.priority = priority;
			this.queue = queue;
			this.task = task;
			this.state = queue === null ? STATE_SUSPENDED : STATE_SUSPENDED_RUNNABLE;
		}
		setRunning() { this.state = STATE_RUNNING; }
		markAsNotHeld() { this.state &= STATE_NOT_HELD; }
		markAsHeld() { this.state |= STATE_HELD; }
		isHeldOrSuspended() { return (this.state & STATE_HELD) !== 0 || this.state === STATE_SUSPENDED; }
		markAsSuspended() { this.state |= STATE_SUSPENDED; }
		markAsRunnable() { this.state |= STATE_RUNNABLE; }
		run() {
			let packet;
			if (this.state === STATE_SUSPENDED_RUNNABLE) {
				packet = this.queue;
				this.queue = packet.link;
				this.state = this.queue === null ? STATE_RUNNING : STATE_RUNNABLE;
			} else {
				packet = null;
			}
			return this.task.run(packet);
		}
		checkPriorityAdd(task, packet) {
			if (this.queue === null) {
				this.queue = packet;
				this.markAsRunnable();
				if (this.priority > task.priority) return this;
			} else {
				this.queue = packet.addTo(this.queue);
			}
			return task;
		}
	}

	class IdleTask {
		constructor(scheduler, v1, count) { this.scheduler = scheduler; this.v1 = v1; this.count = count; }
		run() {
			this.count--;
			if (this.count === 0) return this.scheduler.holdCurrent();
			if ((this.v1 & 1) === 0) {
				this.v1 = this.v1 >> 1;
				return this.scheduler.release(ID_DEVICE_A);
			} else {
				this.v1 = (this.v1 >> 1) ^ 0xD008;
				return this.scheduler.release(ID_DEVICE_B);
			}
		}
	}

	class DeviceTask {
		constructor(scheduler) { this.scheduler = scheduler; this.v1 = null; }
		run(packet) {
			if (packet === null) {
				if (this.v1 === null) return this.scheduler.suspendCurrent();
				const v = this.v1;
				this.v1 = null;
				return this.scheduler.queue(v);
			} else {
				this.v1 = packet;
				return this.scheduler.holdCurrent();
			}
		}
	}

	class WorkerTask {
		constructor(scheduler, v1, v2) { this.scheduler = scheduler; this.v1 = v1; this.v2 = v2; }
		run(packet) {
			if (packet === null) return this.scheduler.suspendCurrent();
			this.v1 = this.v1 === ID_HANDLER_A ? ID_HANDLER_B : ID_HANDLER_A;
			packet.id = this.v1;
			packet.a1 = 0;
			for (let i = 0; i < 4; i++) {
				this.v2++;
				if (this.v2 > 26) this.v2 = 1;
				packet.a2[i] = this.v2;
			}
			return this.scheduler.queue(packet);
		}
	}

	class HandlerTask {
		constructor(scheduler) { this.scheduler = scheduler; this.v1 = null; this.v2 = null; }
		run(packet) {
			if (packet !== null) {
				if (packet.kind === KIND_WORK) this.v1 = packet.addTo(this.v1);
				else this.v2 = packet.addTo(this.v2);
			}
			if (this.v1 !== null) {
				const count = this.v1.a1;
				if (count < 4) {
					if (this.v2 !== null) {
						const v = this.v2;
						this.v2 = this.v2.link;
						v.a1 = this.v1.a2[count];
						this.v1.a1 = count + 1;
						return this.scheduler.queue(v);
					}
				} else {
					const v = this.v1;
					this.v1 = this.v1.link;
					return this.scheduler.queue(v);
				}
			}
			return this.scheduler.suspendCurrent();
		}
	}

	class Scheduler {
		constructor() {
			this.queueCount = 0;
			this.holdCount = 0;
			this.blocks = new Array(6);
			this.list = null;
			this.currentTcb = null;
			this.currentId = null;
		}
		addTask(id, priority, queue, task) {
			this.currentTcb = new TaskControlBlock(this.list, id, priority, queue, task);
			this.list = this.currentTcb;
			this.blocks[id] = this.currentTcb;
		}
		addIdleTask(id, priority, queue, count) {
			this.addTask(id, priority, queue, new IdleTask(this, 1, count));
			this.currentTcb.setRunning();
		}
		schedule() {
			this.currentTcb = this.list;
			while (this.currentTcb !== null) {
				if (this.currentTcb.isHeldOrSuspended()) {
					this.currentTcb = this.currentTcb.link;
				} else {
					this.currentId = this.currentTcb.id;
					this.currentTcb = this.currentTcb.run();
				}
			}
		}
		release(id) {
			const tcb = this.blocks[id];
			if (tcb === null) return tcb;
			tcb.markAsNotHeld();
			return tcb.priority > this.currentTcb.priority ? tcb : this.currentTcb;
		}
		holdCurrent() {
			this.holdCount++;
			this.currentTcb.markAsHeld();
			return this.currentTcb.link;
		}
		suspendCurrent() {
			this.currentTcb.markAsSuspended();
			return this.currentTcb;
		}
		queue(packet) {
			const t = this.blocks[packet.id];
			if (t === null) return t;
			this.queueCount++;
			packet.link = null;
			packet.id = this.currentId;
			return t.checkPriorityAdd(this.currentTcb, packet);
		}
	}

	let total = 0;
	for (let iter = 0; iter < 15; iter++) {
		const s = new Scheduler();
		s.addIdleTask(ID_IDLE, 0, null, 1000);
		let q = new Packet(null, ID_WORKER, KIND_WORK);
		q = new Packet(q, ID_WORKER, KIND_WORK);
		s.addTask(ID_WORKER, 1000, q, new WorkerTask(s, ID_HANDLER_A, 0));
		q = new Packet(null, ID_DEVICE_A, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_A, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_A, KIND_DEVICE);
		s.addTask(ID_HANDLER_A, 2000, q, new HandlerTask(s));
		q = new Packet(null, ID_DEVICE_B, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_B, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_B, KIND_DEVICE);
		s.addTask(ID_HANDLER_B, 3000, q, new HandlerTask(s));
		s.addTask(ID_DEVICE_A, 4000, null, new DeviceTask(s));
		s.addTask(ID_DEVICE_B, 5000, null, new DeviceTask(s));
		s.schedule();
		total += s.queueCount * 1000 + s.holdCount;
	}
	return total;
}

// =========================================================================
// 2. DeltaBlue (Octane-style constraint graph & polymorphic propagation)
// =========================================================================
function benchDeltaBlue() {
	const NONE = 0, BACKWARD = 1, FORWARD = 2;
	class Variable {
		constructor(name, val) {
			this.name = name;
			this.value = val;
			this.constraints = [];
			this.determinedBy = null;
			this.mark = 0;
			this.walkStrength = 6;
		}
		addConstraint(c) { this.constraints.push(c); }
	}
	class Constraint {
		constructor(strength) { this.strength = strength; }
		isSatisfied() { return false; }
		execute() {}
		output() { return null; }
		markInputs(mark) {}
		inputsKnown(mark) { return true; }
		recalculate() {}
	}
	class UnaryConstraint extends Constraint {
		constructor(v, strength) {
			super(strength);
			this.myOutput = v;
			this.satisfied = true;
			v.addConstraint(this);
			v.determinedBy = this;
			v.walkStrength = strength;
		}
		isSatisfied() { return this.satisfied; }
		output() { return this.myOutput; }
		recalculate() { this.myOutput.walkStrength = this.strength; }
	}
	class EditConstraint extends UnaryConstraint {
		constructor(v, s) { super(v, s); }
		execute() {}
	}
	class BinaryConstraint extends Constraint {
		constructor(v1, v2, strength) {
			super(strength);
			this.v1 = v1;
			this.v2 = v2;
			this.direction = FORWARD;
			v1.addConstraint(this);
			v2.addConstraint(this);
			v2.determinedBy = this;
		}
		isSatisfied() { return this.direction !== NONE; }
		output() { return this.direction === FORWARD ? this.v2 : this.v1; }
		input() { return this.direction === FORWARD ? this.v1 : this.v2; }
		markInputs(mark) { this.input().mark = mark; }
		recalculate() {
			const ihn = this.input(), out = this.output();
			out.walkStrength = ihn.walkStrength < this.strength ? this.strength : ihn.walkStrength;
			this.execute();
		}
	}
	class EqualityConstraint extends BinaryConstraint {
		constructor(v1, v2, s) { super(v1, v2, s); this.execute(); }
		execute() { this.output().value = this.input().value; }
	}
	class ScaleConstraint extends BinaryConstraint {
		constructor(src, scale, offset, dst, s) {
			super(src, dst, s);
			this.scale = scale;
			this.offset = offset;
			this.execute();
		}
		execute() {
			if (this.direction === FORWARD) this.v2.value = this.v1.value * this.scale.value + this.offset.value;
			else this.v1.value = (this.v2.value - this.offset.value) / this.scale.value;
		}
	}

	function extractPlan(sources) {
		const todo = sources.slice();
		const plan = [];
		const mark = 1;
		while (todo.length > 0) {
			const c = todo.pop();
			const out = c.output();
			if (out.mark !== mark) {
				plan.push(c);
				out.mark = mark;
				const cs = out.constraints;
				for (let i = 0; i < cs.length; i++) {
					const d = cs[i];
					if (d !== c && d.isSatisfied() && d.output() !== out) todo.push(d);
				}
			}
		}
		return plan;
	}

	let sum = 0;
	for (let iter = 0; iter < 60; iter++) {
		const n = 80;
		let prev = null, first = null, last = null;
		for (let i = 0; i <= n; i++) {
			const v = new Variable("v" + i, i);
			if (prev !== null) new EqualityConstraint(prev, v, 0);
			if (i === 0) first = v;
			if (i === n) last = v;
			prev = v;
		}
		const edit = new EditConstraint(first, 1);
		const plan = extractPlan([edit]);
		for (let k = 0; k < 40; k++) {
			first.value = k + iter;
			for (let j = 0; j < plan.length; j++) plan[j].execute();
			sum += last.value;
		}
		const scale = new Variable("scale", 10);
		const offset = new Variable("offset", 1000);
		const srcs = [], dsts = [];
		for (let i = 0; i < 40; i++) {
			const src = new Variable("s" + i, i);
			const dst = new Variable("d" + i, i);
			srcs.push(src);
			dsts.push(dst);
			new ScaleConstraint(src, scale, offset, dst, 0);
		}
		const edits = srcs.map((s) => new EditConstraint(s, 1));
		const plan2 = extractPlan(edits);
		for (let k = 0; k < 20; k++) {
			for (let i = 0; i < srcs.length; i++) srcs[i].value = i + k;
			for (let j = 0; j < plan2.length; j++) plan2[j].execute();
			sum += dsts[dsts.length - 1].value;
		}
	}
	return sum;
}

// =========================================================================
// 3. Raytrace (SunSpider/JetStream-style 3D sphere raytracer)
// =========================================================================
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

// =========================================================================
// 4. N-Body (SunSpider/JetStream-style planetary simulation)
// =========================================================================
function benchNbody() {
	const PI = 3.141592653589793;
	const SOLAR_MASS = 4 * PI * PI;
	const DAYS_PER_YEAR = 365.24;
	function Body(x, y, z, vx, vy, vz, mass) {
		this.x = x; this.y = y; this.z = z;
		this.vx = vx; this.vy = vy; this.vz = vz;
		this.mass = mass;
	}
	const bodies = [
		new Body(0, 0, 0, 0, 0, 0, SOLAR_MASS),
		new Body(4.84143144246472090e+00, -1.16032004402742839e+00, -1.03622044471123109e-01,
			1.66007664274403694e-03 * DAYS_PER_YEAR, 7.69901118419740425e-03 * DAYS_PER_YEAR, -6.90460016972063023e-05 * DAYS_PER_YEAR,
			9.54791938424326609e-04 * SOLAR_MASS),
		new Body(8.34336671824457987e+00, 4.12479856412430479e+00, -4.03523417114321381e-01,
			-2.76742510726862411e-03 * DAYS_PER_YEAR, 4.99852801234917238e-03 * DAYS_PER_YEAR, 2.30417297573763929e-05 * DAYS_PER_YEAR,
			2.85885980666130812e-04 * SOLAR_MASS),
		new Body(1.28943695621391310e+01, -1.51111514016986312e+01, -2.23307578892655734e-01,
			2.96460137564761618e-03 * DAYS_PER_YEAR, 2.37847173959480950e-03 * DAYS_PER_YEAR, -2.96589568540237556e-05 * DAYS_PER_YEAR,
			4.36624404335156298e-05 * SOLAR_MASS),
		new Body(1.53796971148509165e+01, -2.59193146099879641e+01, 1.79258772950371181e-01,
			2.68067772490389322e-03 * DAYS_PER_YEAR, 1.62824170038242295e-03 * DAYS_PER_YEAR, -9.51592254519715870e-05 * DAYS_PER_YEAR,
			5.15138902046611451e-05 * SOLAR_MASS),
	];
	let px = 0, py = 0, pz = 0;
	for (let i = 0; i < bodies.length; i++) {
		px += bodies[i].vx * bodies[i].mass;
		py += bodies[i].vy * bodies[i].mass;
		pz += bodies[i].vz * bodies[i].mass;
	}
	bodies[0].vx = -px / SOLAR_MASS;
	bodies[0].vy = -py / SOLAR_MASS;
	bodies[0].vz = -pz / SOLAR_MASS;

	const dt = 0.01;
	const n = bodies.length;
	for (let step = 0; step < 6000; step++) {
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
	let e = 0;
	for (let i = 0; i < n; i++) {
		const bi = bodies[i];
		e += 0.5 * bi.mass * (bi.vx * bi.vx + bi.vy * bi.vy + bi.vz * bi.vz);
		for (let j = i + 1; j < n; j++) {
			const bj = bodies[j];
			const dx = bi.x - bj.x, dy = bi.y - bj.y, dz = bi.z - bj.z;
			e -= (bi.mass * bj.mass) / Math.sqrt(dx * dx + dy * dy + dz * dz);
		}
	}
	return Math.round(e * 1e6);
}

// =========================================================================
// 5. Crypto-SHA256 (SunSpider-style 32-bit bitwise loops & typed arrays)
// =========================================================================
function benchCryptoSha256() {
	const K = new Uint32Array([
		0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
	]);
	const W = new Uint32Array(64);
	let h0 = 0x6a09e667, h1 = 0xbb67ae85, h2 = 0x3c6ef372, h3 = 0xa54ff53a;
	let h4 = 0x510e527f, h5 = 0x9b05688c, h6 = 0x1f83d9ab, h7 = 0x5be0cd19;

	for (let block = 0; block < 450; block++) {
		for (let i = 0; i < 16; i++) W[i] = ((block * 16 + i) * 2654435761) >>> 0;
		for (let i = 16; i < 64; i++) {
			const x0 = W[i - 15], x1 = W[i - 2];
			const s0 = ((x0 >>> 7) | (x0 << 25)) ^ ((x0 >>> 18) | (x0 << 14)) ^ (x0 >>> 3);
			const s1 = ((x1 >>> 17) | (x1 << 15)) ^ ((x1 >>> 19) | (x1 << 13)) ^ (x1 >>> 10);
			W[i] = (W[i - 16] + s0 + W[i - 7] + s1) >>> 0;
		}
		let a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
		for (let i = 0; i < 64; i++) {
			const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
			const ch = (e & f) ^ ((~e) & g);
			const temp1 = (h + S1 + ch + K[i] + W[i]) >>> 0;
			const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
			const maj = (a & b) ^ (a & c) ^ (b & c);
			const temp2 = (S0 + maj) >>> 0;
			h = g; g = f; f = e; e = (d + temp1) >>> 0;
			d = c; c = b; b = a; a = (temp1 + temp2) >>> 0;
		}
		h0 = (h0 + a) >>> 0; h1 = (h1 + b) >>> 0; h2 = (h2 + c) >>> 0; h3 = (h3 + d) >>> 0;
		h4 = (h4 + e) >>> 0; h5 = (h5 + f) >>> 0; h6 = (h6 + g) >>> 0; h7 = (h7 + h) >>> 0;
	}
	return (h0 ^ h1 ^ h2 ^ h3 ^ h4 ^ h5 ^ h6 ^ h7) >>> 0;
}

// =========================================================================
// 6. Splay Tree (Octane/JetStream-style allocation, pointer chasing & GC)
// =========================================================================
function benchSplay() {
	function Node(key, value) {
		this.key = key;
		this.value = value;
		this.left = null;
		this.right = null;
	}
	class SplayTree {
		constructor() { this.root = null; }
		splay(key) {
			if (this.root === null) return;
			const dummy = new Node(0, null);
			let left = dummy, right = dummy, current = this.root;
			while (true) {
				if (key < current.key) {
					if (current.left === null) break;
					if (key < current.left.key) {
						const tmp = current.left;
						current.left = tmp.right;
						tmp.right = current;
						current = tmp;
						if (current.left === null) break;
					}
					right.left = current;
					right = current;
					current = current.left;
				} else if (key > current.key) {
					if (current.right === null) break;
					if (key > current.right.key) {
						const tmp = current.right;
						current.right = tmp.left;
						tmp.left = current;
						current = tmp;
						if (current.right === null) break;
					}
					left.right = current;
					left = current;
					current = current.right;
				} else break;
			}
			left.right = current.left;
			right.left = current.right;
			current.left = dummy.right;
			current.right = dummy.left;
			this.root = current;
		}
		insert(key, value) {
			if (this.root === null) { this.root = new Node(key, value); return; }
			this.splay(key);
			if (this.root.key === key) return;
			const node = new Node(key, value);
			if (key > this.root.key) {
				node.left = this.root;
				node.right = this.root.right;
				this.root.right = null;
			} else {
				node.right = this.root;
				node.left = this.root.left;
				this.root.left = null;
			}
			this.root = node;
		}
		remove(key) {
			if (this.root === null) return null;
			this.splay(key);
			if (this.root.key !== key) return null;
			const removed = this.root;
			if (this.root.left === null) {
				this.root = this.root.right;
			} else {
				const right = this.root.right;
				this.root = this.root.left;
				this.splay(key);
				this.root.right = right;
			}
			return removed;
		}
	}

	let seed = 49734321;
	function nextRand() {
		seed = ((seed + 0x7ed55d16) + (seed << 12)) & 0xffffffff;
		seed = ((seed ^ 0xc761c23c) ^ (seed >>> 19)) & 0xffffffff;
		seed = ((seed + 0x165667b1) + (seed << 5)) & 0xffffffff;
		seed = ((seed + 0xd3a2646c) ^ (seed << 9)) & 0xffffffff;
		seed = ((seed + 0xfd7046c5) + (seed << 3)) & 0xffffffff;
		seed = ((seed ^ 0xb55a4f09) ^ (seed >>> 16)) & 0xffffffff;
		return (seed >>> 0) / 4294967296;
	}
	function payload(depth, tag) {
		if (depth === 0) return { arr: [0, 1, 2, 3], str: "leaf-" + tag };
		return { left: payload(depth - 1, tag), right: payload(depth - 1, tag) };
	}

	const tree = new SplayTree();
	const keys = [];
	for (let i = 0; i < 600; i++) {
		const k = nextRand();
		keys.push(k);
		tree.insert(k, payload(2, i & 15));
	}
	let hits = 0;
	for (let step = 0; step < 1200; step++) {
		const idx = step % keys.length;
		const removed = tree.remove(keys[idx]);
		if (removed !== null) hits++;
		const k = nextRand();
		keys[idx] = k;
		tree.insert(k, payload(2, step & 15));
	}
	return hits;
}

// =========================================================================
// 7. Array HOF (Framework-hot: map / filter / forEach / reduce over objects)
// =========================================================================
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

// =========================================================================
// 8. Closures (Framework-hot: reactive signals/memos, upvalue reads/writes)
// =========================================================================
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

// =========================================================================
// 9. Object Ops (Framework-hot: keys / values / entries / assign / spread)
// =========================================================================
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

// =========================================================================
// 10. Map & Set (Framework-hot: caches, deduplication, lookup tables)
// =========================================================================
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

// =========================================================================
// 11. String & RegExp (CodeMirror / template / CSS / tokenizing patterns)
// =========================================================================
function benchStringRegex() {
	const lines = [];
	for (let i = 0; i < 120; i++) {
		lines.push(\`const item_\${i} = { name: "widget-\${i}", width: \${100 + i}px, color: "#\${(0x100000 + i * 7919).toString(16).slice(0, 6)}" };\`);
	}
	const doc = lines.join("\\n");
	const identRe = /[a-zA-Z_][a-zA-Z0-9_-]*/g;
	const numRe = /\\b\\d+(?:px|em|%)?\\b/g;
	const hexRe = /#[0-9a-fA-F]{6}/g;

	let acc = 0;
	for (let iter = 0; iter < 15; iter++) {
		const parts = doc.split("\\n");
		let rebuilt = "";
		for (let i = 0; i < parts.length; i++) {
			const line = parts[i];
			const idx = line.indexOf("widget-");
			if (idx >= 0) acc += idx;
			rebuilt += \`[\${i}]: \${line.slice(0, 28)}\\n\`;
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

// =========================================================================
// 12. JSON Parse & Stringify (Realistic nested API/dashboard payload)
// =========================================================================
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

// =========================================================================
// 13. Polymorphic / Megamorphic IC (VDOM / Chart / AST node dispatch)
// =========================================================================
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

// =========================================================================
// 14. Array Push / Index / Sort (Framework list reconciliation & sorting)
// =========================================================================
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

const SUITE = [
	{ name: "richards",       cat: "classic",   fn: benchRichards },
	{ name: "deltablue",      cat: "classic",   fn: benchDeltaBlue },
	{ name: "raytrace",       cat: "numeric",   fn: benchRaytrace },
	{ name: "nbody",          cat: "numeric",   fn: benchNbody },
	{ name: "crypto-sha256",  cat: "numeric",   fn: benchCryptoSha256 },
	{ name: "splay",          cat: "alloc",     fn: benchSplay },
	{ name: "array-hof",      cat: "framework", fn: benchArrayHof },
	{ name: "closures",       cat: "framework", fn: benchClosures },
	{ name: "object-ops",     cat: "framework", fn: benchObjectOps },
	{ name: "map-set",        cat: "framework", fn: benchMapSet },
	{ name: "string-regex",   cat: "framework", fn: benchStringRegex },
	{ name: "json-roundtrip", cat: "framework", fn: benchJsonRoundtrip },
	{ name: "poly-ic",        cat: "jit-ic",    fn: benchPolyIc },
	{ name: "array-sort",     cat: "framework", fn: benchArraySort },
];

const SELECTED = ${JSON.stringify(selectedNames)};
const RUNS = ${numRuns};

for (let i = 0; i < SUITE.length; i++) {
	const b = SUITE[i];
	if (SELECTED.length > 0 && SELECTED.indexOf(b.name) < 0) continue;
	// Warmup (2 runs so JIT/OSR/ICs settle)
	const check = b.fn();
	b.fn();
	const times = [];
	for (let r = 0; r < RUNS; r++) {
		const t0 = performance.now();
		const res = b.fn();
		const dt = performance.now() - t0;
		if (res !== check) throw new Error("Checksum mismatch in " + b.name + ": " + res + " !== " + check);
		times.push(dt);
	}
	const med = __median(times);
	const min = Math.min.apply(null, times);
	const opsPerSec = med > 0 ? 1000 / med : 0;
	__emit("__RESULT__ " + JSON.stringify({
		name: b.name,
		cat: b.cat,
		medianMs: Math.round(med * 1000) / 1000,
		minMs: Math.round(min * 1000) / 1000,
		opsPerSec: Math.round(opsPerSec * 100) / 100,
		checksum: check
	}));
}
`;
}

const ALL_NAMES = [
	"richards", "deltablue", "raytrace", "nbody", "crypto-sha256", "splay",
	"array-hof", "closures", "object-ops", "map-set", "string-regex", "json-roundtrip",
	"poly-ic", "array-sort",
];
const selected = filters.length > 0
	? ALL_NAMES.filter((n) => filters.some((f) => n.includes(f)))
	: [];
if (filters.length > 0 && selected.length === 0) {
	console.error(`No benchmarks matched filters: ${filters.join(", ")}`);
	process.exit(1);
}

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "helder-js-bench-"));
const scriptFile = path.join(tmpDir, "suite.js");
fs.writeFileSync(scriptFile, generateBenchScript(selected, runs));

function parseOutput(stdout) {
	const results = [];
	let stats = null;
	for (const line of stdout.split("\n")) {
		if (line.startsWith("__RESULT__ ")) results.push(JSON.parse(line.slice(11)));
		else if (line.startsWith("__JIT_STATS__ ")) stats = JSON.parse(line.slice(14));
	}
	return { results, stats };
}

try {
	let helderOut = null;
	let nodeOut = null;

	if (!nodeOnly) {
		const exe = buildRunner();
		const runArgs = [scriptFile, ...(showStats ? ["--stats"] : [])];
		const res = spawnSync(exe, runArgs, { encoding: "utf8", maxBuffer: 1 << 24 });
		if (res.status !== 0) {
			process.stderr.write((res.stdout || "") + (res.stderr || ""));
			process.exit(res.status || 1);
		}
		helderOut = parseOutput(res.stdout);
	}

	if (vsNode || nodeOnly) {
		const res = spawnSync(process.execPath, [scriptFile], { encoding: "utf8", maxBuffer: 1 << 24 });
		if (res.status !== 0) {
			process.stderr.write((res.stdout || "") + (res.stderr || ""));
			process.exit(res.status || 1);
		}
		nodeOut = parseOutput(res.stdout);
	}

	// Verify bit-for-bit checksum parity when running head-to-head
	if (helderOut && nodeOut) {
		const byName = new Map(nodeOut.results.map((r) => [r.name, r]));
		for (const h of helderOut.results) {
			const n = byName.get(h.name);
			if (n && h.checksum !== n.checksum) {
				console.error(`PARITY MISMATCH on ${h.name}: Helder=${h.checksum} vs Node=${n.checksum}`);
				process.exit(1);
			}
		}
	}

	if (jsonOut) {
		console.log(JSON.stringify({
			platform: `${process.platform}-${process.arch}`,
			nodeVersion: process.version,
			runs,
			helder: helderOut?.results ?? null,
			node: nodeOut?.results ?? null,
			jitStats: helderOut?.stats ?? null,
		}, null, 2));
	} else {
		const pad = (s, n) => String(s).padEnd(n);
		const rpad = (s, n) => String(s).padStart(n);
		console.log(`\nJS Engine Benchmark Suite (${process.platform}-${process.arch}, median of ${runs} runs after 2 warmups)`);
		if (helderOut && nodeOut) {
			const byName = new Map(nodeOut.results.map((r) => [r.name, r]));
			console.log(`${pad("Benchmark", 16)} ${pad("Cat", 10)} ${rpad("Helder ms", 11)} ${rpad("Helder ops/s", 13)} ${rpad("Node ms", 10)} ${rpad("Node ops/s", 12)} ${rpad("Ratio", 9)}`);
			console.log("-".repeat(87));
			let logSum = 0, count = 0, helderTotal = 0, nodeTotal = 0;
			for (const h of helderOut.results) {
				const n = byName.get(h.name);
				const ratio = n && n.medianMs > 0 ? h.medianMs / n.medianMs : 0;
				if (ratio > 0) { logSum += Math.log(ratio); count++; }
				helderTotal += h.medianMs;
				if (n) nodeTotal += n.medianMs;
				console.log(
					`${pad(h.name, 16)} ${pad(h.cat, 10)} ${rpad(h.medianMs.toFixed(2), 11)} ${rpad(h.opsPerSec.toFixed(1), 13)} ${rpad(n ? n.medianMs.toFixed(2) : "-", 10)} ${rpad(n ? n.opsPerSec.toFixed(1) : "-", 12)} ${rpad(ratio > 0 ? ratio.toFixed(2) + "x" : "-", 9)}`
				);
			}
			console.log("-".repeat(87));
			const geomean = count > 0 ? Math.exp(logSum / count) : 0;
			console.log(`${pad("TOTAL / GEOMEAN", 27)} ${rpad(helderTotal.toFixed(2) + " ms", 11)} ${rpad("", 13)} ${rpad(nodeTotal.toFixed(2) + " ms", 10)} ${rpad("", 12)} ${rpad(geomean.toFixed(2) + "x", 9)} (geomean)`);
		} else {
			const list = (helderOut ?? nodeOut).results;
			const label = helderOut ? "Helder" : "Node";
			console.log(`${pad("Benchmark", 16)} ${pad("Cat", 10)} ${rpad(label + " ms", 11)} ${rpad("Min ms", 10)} ${rpad("ops/s", 12)} ${rpad("Checksum", 14)}`);
			console.log("-".repeat(78));
			let total = 0;
			for (const r of list) {
				total += r.medianMs;
				console.log(`${pad(r.name, 16)} ${pad(r.cat, 10)} ${rpad(r.medianMs.toFixed(2), 11)} ${rpad(r.minMs.toFixed(2), 10)} ${rpad(r.opsPerSec.toFixed(1), 12)} ${rpad(r.checksum, 14)}`);
			}
			console.log("-".repeat(78));
			console.log(`${pad("TOTAL", 27)} ${rpad(total.toFixed(2) + " ms", 11)}`);
		}
		if (helderOut?.stats) {
			console.log(`\nHelder JIT stats:`, helderOut.stats);
		}
	}
} finally {
	try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch {}
}
