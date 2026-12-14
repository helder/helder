// richards (apps/js/bench/richards.mjs) run 12 times, with the benchmark
// wrapper it was found under: before compiled code raised rt_sp_hw at entry
// (EXPERIMENTS E32-A9) it crashed in the collector at some nursery sizes
// (gcsweep.mjs). Here it is one more test; gcsweep.mjs runs it at many.
// What every benchmark here runs, under helder-js and node alike: its result
// goes to stdout (compared with node's), its times to stderr.
const SAMPLES = 5
// (a sample repeats fn this long: helder's clock is the web's, 0.1 ms)
const SAMPLE_MS = 20

// fn run twice to warm up, then SAMPLES samples of ms per run, each run
// giving the same result
function bench(name, fn) {
  const first = []
  let check
  for (let i = 0; i < 2; i++) {
    const t0 = performance.now()
    const r = fn()
    first.push(performance.now() - t0)
    if (i === 0) check = r
    else same(name, r, check)
  }
  const reps = Math.max(1, Math.ceil(SAMPLE_MS / Math.max(first[1], 0.05)))
  const times = []
  for (let s = 0; s < SAMPLES; s++) {
    const t0 = performance.now()
    for (let k = 0; k < reps; k++) same(name, fn(), check)
    times.push((performance.now() - t0) / reps)
  }
  report(name, check, first, times, 2)
}

// fn run once: what a cold start costs (compile cost, tier-up policy)
function once(name, fn) {
  const t0 = performance.now()
  const r = fn()
  report(name, r, [performance.now() - t0], null, 0)
}

function same(name, r, check) {
  if (r !== check) throw new Error(`${name}: ${r} !== ${check}`)
}

function report(name, result, first, times, warmup) {
  console.log(name + ' ' + result)
  console.error('__TIME__ ' + warmup + ' ' + first.join(',') + (times && times.length ? ',' + times.join(',') : ''))
}

// richards (classic)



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


function benchRichards() {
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

function runN(fn, n) { let r; for (let i = 0; i < n; i++) same('x', fn(), fn === null ? 0 : r === undefined ? (r = fn()) : r); return r }
console.log(runN(benchRichards, 12))
