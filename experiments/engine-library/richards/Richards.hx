// V8's richards (v8-v7/richards.js), ported to typed Haxe line by line, for the
// engine-library compile-speed spike: the same algorithm compiled by hxmc's
// native tier (Mir -> LIR -> Regalloc -> x64) and by helder-js's Tier 2 (richards.js).
class Richards {
	public static inline var ID_IDLE = 0;
	public static inline var ID_WORKER = 1;
	public static inline var ID_HANDLER_A = 2;
	public static inline var ID_HANDLER_B = 3;
	public static inline var ID_DEVICE_A = 4;
	public static inline var ID_DEVICE_B = 5;
	public static inline var NUMBER_OF_IDS = 6;
	public static inline var KIND_DEVICE = 0;
	public static inline var KIND_WORK = 1;
	public static inline var DATA_SIZE = 4;
	public static inline var COUNT = 1000;

	static function runRichards() {
		var s = new Scheduler();
		s.addIdleTask(ID_IDLE, 0, null, COUNT);
		var q = new Packet(null, ID_WORKER, KIND_WORK);
		q = new Packet(q, ID_WORKER, KIND_WORK);
		s.addWorkerTask(ID_WORKER, 1000, q);
		q = new Packet(null, ID_DEVICE_A, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_A, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_A, KIND_DEVICE);
		s.addHandlerTask(ID_HANDLER_A, 2000, q);
		q = new Packet(null, ID_DEVICE_B, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_B, KIND_DEVICE);
		q = new Packet(q, ID_DEVICE_B, KIND_DEVICE);
		s.addHandlerTask(ID_HANDLER_B, 3000, q);
		s.addDeviceTask(ID_DEVICE_A, 4000, null);
		s.addDeviceTask(ID_DEVICE_B, 5000, null);
		s.schedule();
		if (s.queueCount != 2322 || s.holdCount != 928) throw 'queueCount = ${s.queueCount}, holdCount = ${s.holdCount}';
	}

	static function main() {
		var n = 2000;
		var args = Sys.args();
		if (args.length > 0) n = Std.parseInt(args[0]);
		var t0 = haxe.Timer.stamp();
		for (_ in 0...n) runRichards();
		Sys.println('richards x$n ok ${Math.round((haxe.Timer.stamp() - t0) * 1000)} ms');
	}
}

class Scheduler {
	public var queueCount = 0;
	public var holdCount = 0;
	public var blocks:Array<TaskControlBlock>;
	public var list:TaskControlBlock = null;
	public var currentTcb:TaskControlBlock = null;
	public var currentId = 0;

	public function new() {
		blocks = [for (_ in 0...Richards.NUMBER_OF_IDS) null];
	}

	public function addIdleTask(id:Int, priority:Int, queue:Packet, count:Int) {
		addRunningTask(id, priority, queue, new IdleTask(this, 1, count));
	}

	public function addWorkerTask(id:Int, priority:Int, queue:Packet) {
		addTask(id, priority, queue, new WorkerTask(this, Richards.ID_HANDLER_A, 0));
	}

	public function addHandlerTask(id:Int, priority:Int, queue:Packet) {
		addTask(id, priority, queue, new HandlerTask(this));
	}

	public function addDeviceTask(id:Int, priority:Int, queue:Packet) {
		addTask(id, priority, queue, new DeviceTask(this));
	}

	public function addRunningTask(id:Int, priority:Int, queue:Packet, task:Task) {
		addTask(id, priority, queue, task);
		currentTcb.setRunning();
	}

	public function addTask(id:Int, priority:Int, queue:Packet, task:Task) {
		currentTcb = new TaskControlBlock(list, id, priority, queue, task);
		list = currentTcb;
		blocks[id] = currentTcb;
	}

	public function schedule() {
		currentTcb = list;
		while (currentTcb != null) {
			if (currentTcb.isHeldOrSuspended()) {
				currentTcb = currentTcb.link;
			} else {
				currentId = currentTcb.id;
				currentTcb = currentTcb.run();
			}
		}
	}

	public function release(id:Int):TaskControlBlock {
		var tcb = blocks[id];
		if (tcb == null) return tcb;
		tcb.markAsNotHeld();
		return tcb.priority > currentTcb.priority ? tcb : currentTcb;
	}

	public function holdCurrent():TaskControlBlock {
		holdCount++;
		currentTcb.markAsHeld();
		return currentTcb.link;
	}

	public function suspendCurrent():TaskControlBlock {
		currentTcb.markAsSuspended();
		return currentTcb;
	}

	public function queue(packet:Packet):TaskControlBlock {
		var t = blocks[packet.id];
		if (t == null) return t;
		queueCount++;
		packet.link = null;
		packet.id = currentId;
		return t.checkPriorityAdd(currentTcb, packet);
	}
}

class TaskControlBlock {
	public static inline var STATE_RUNNING = 0;
	public static inline var STATE_RUNNABLE = 1;
	public static inline var STATE_SUSPENDED = 2;
	public static inline var STATE_HELD = 4;
	public static inline var STATE_SUSPENDED_RUNNABLE = 3;
	public static inline var STATE_NOT_HELD = ~4;

	public var link:TaskControlBlock;
	public var id:Int;
	public var priority:Int;
	public var queue:Packet;
	public var task:Task;
	public var state:Int;

	public function new(link, id, priority, queue, task) {
		this.link = link;
		this.id = id;
		this.priority = priority;
		this.queue = queue;
		this.task = task;
		state = queue == null ? STATE_SUSPENDED : STATE_SUSPENDED_RUNNABLE;
	}

	public function setRunning() state = STATE_RUNNING;

	public function markAsNotHeld() state = state & STATE_NOT_HELD;

	public function markAsHeld() state = state | STATE_HELD;

	public function isHeldOrSuspended() return (state & STATE_HELD) != 0 || state == STATE_SUSPENDED;

	public function markAsSuspended() state = state | STATE_SUSPENDED;

	public function markAsRunnable() state = state | STATE_RUNNABLE;

	public function run():TaskControlBlock {
		var packet;
		if (state == STATE_SUSPENDED_RUNNABLE) {
			packet = queue;
			queue = packet.link;
			state = queue == null ? STATE_RUNNING : STATE_RUNNABLE;
		} else {
			packet = null;
		}
		return task.run(packet);
	}

	public function checkPriorityAdd(task:TaskControlBlock, packet:Packet):TaskControlBlock {
		if (queue == null) {
			queue = packet;
			markAsRunnable();
			if (priority > task.priority) return this;
		} else {
			queue = packet.addTo(queue);
		}
		return task;
	}
}

class Task {
	public var scheduler:Scheduler;

	public function run(packet:Packet):TaskControlBlock return null;
}

class IdleTask extends Task {
	var v1:Int;
	var count:Int;

	public function new(scheduler, v1, count) {
		this.scheduler = scheduler;
		this.v1 = v1;
		this.count = count;
	}

	override public function run(packet:Packet) {
		count--;
		if (count == 0) return scheduler.holdCurrent();
		if ((v1 & 1) == 0) {
			v1 = v1 >> 1;
			return scheduler.release(Richards.ID_DEVICE_A);
		} else {
			v1 = (v1 >> 1) ^ 0xD008;
			return scheduler.release(Richards.ID_DEVICE_B);
		}
	}
}

class DeviceTask extends Task {
	var v1:Packet = null;

	public function new(scheduler) this.scheduler = scheduler;

	override public function run(packet:Packet) {
		if (packet == null) {
			if (v1 == null) return scheduler.suspendCurrent();
			var v = v1;
			v1 = null;
			return scheduler.queue(v);
		} else {
			v1 = packet;
			return scheduler.holdCurrent();
		}
	}
}

class WorkerTask extends Task {
	var v1:Int;
	var v2:Int;

	public function new(scheduler, v1, v2) {
		this.scheduler = scheduler;
		this.v1 = v1;
		this.v2 = v2;
	}

	override public function run(packet:Packet) {
		if (packet == null) return scheduler.suspendCurrent();
		v1 = v1 == Richards.ID_HANDLER_A ? Richards.ID_HANDLER_B : Richards.ID_HANDLER_A;
		packet.id = v1;
		packet.a1 = 0;
		for (i in 0...Richards.DATA_SIZE) {
			v2++;
			if (v2 > 26) v2 = 1;
			packet.a2[i] = v2;
		}
		return scheduler.queue(packet);
	}
}

class HandlerTask extends Task {
	var v1:Packet = null;
	var v2:Packet = null;

	public function new(scheduler) this.scheduler = scheduler;

	override public function run(packet:Packet) {
		if (packet != null) {
			if (packet.kind == Richards.KIND_WORK) v1 = packet.addTo(v1); else v2 = packet.addTo(v2);
		}
		if (v1 != null) {
			var count = v1.a1;
			if (count < Richards.DATA_SIZE) {
				if (v2 != null) {
					var v = v2;
					v2 = v2.link;
					v.a1 = v1.a2[count];
					v1.a1 = count + 1;
					return scheduler.queue(v);
				}
			} else {
				var v = v1;
				v1 = v1.link;
				return scheduler.queue(v);
			}
		}
		return scheduler.suspendCurrent();
	}
}

class Packet {
	public var link:Packet;
	public var id:Int;
	public var kind:Int;
	public var a1 = 0;
	public var a2:Array<Int>;

	public function new(link, id, kind) {
		this.link = link;
		this.id = id;
		this.kind = kind;
		a2 = [0, 0, 0, 0];
	}

	public function addTo(queue:Packet):Packet {
		link = null;
		if (queue == null) return this;
		var next = queue;
		var peek;
		while ((peek = next.link) != null) next = peek;
		next.link = this;
		return queue;
	}
}
