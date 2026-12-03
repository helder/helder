package helder.core.jobs;

#if (hxmc.target != "wasm32-wasi")
import sys.thread.Deque;
import sys.thread.Thread;

// The native pool: Jobs.size() threads, started at the first job, waiting
// for runs on one queue (in a safe region while they wait). A run's end is
// posted to its loop, which a post wakes (helder.core.async.Loop: its wake pipe).
@:noCompletion
class Pool {
	static var queue:Null<Deque<Dynamic>>;
	static var threads = 0;
	static final lock = new sys.thread.Mutex();

	static function ensure():Null<Deque<Dynamic>> {
		if (Jobs.workers == 0) return null;
		var q = queue;
		if (q == null) {
			lock.acquire();
			q = queue;
			if (q == null) {
				threads = Jobs.size();
				if (threads > 0) {
					var made = new Deque<Dynamic>();
					queue = q = made;
					for (_ in 0...threads)
						Thread.create(() -> work(made));
				}
			}
			lock.release();
		}
		return threads <= 0 ? null : q;
	}

	// r queued: false without threads (Jobs.workers = 0)
	public static function submit(r:Run):Bool {
		var q = ensure();
		if (q == null) return false;
		q.add(r);
		return true;
	}

	// f queued on a pool thread: false without threads (Jobs.workers = 0)
	public static function dispatch(f:Void->Void):Bool {
		var q = ensure();
		if (q == null) return false;
		q.add(new PoolWork(f));
		return true;
	}

	static function work(q:Deque<Dynamic>) {
		while (true) {
			var item:Dynamic = q.pop(true);
			if (item == null) continue;
			if (Std.isOfType(item, Run)) {
				var r:Run = cast item;
				r.execute();
				// (the promise Run.start made: a headless run's frame waits for it, Loop.settle)
				r.loop.postPromised(r.finish);
			} else {
				(cast item : PoolWork).fn();
			}
		}
	}
}

private class PoolWork {
	public final fn:Void->Void;

	public function new(fn:Void->Void)
		this.fn = fn;
}

// the cores this process may run on (at least one)
@:noCompletion
class Cores {
	// (asked once: GetActiveProcessorCount took 0.8 µs a call, which
	// helder.scene.parallel's Auto and Jobs form and the CPU back end's passes ask
	// at each run)
	static var known = 0;

	public static function count():Int {
		if (known > 0) return known;
		var n = hxmc.Platform.os() == 2 ? CoresWin.GetActiveProcessorCount(0xFFFF) : CoresPosix.sysconf(hxmc.Platform.os() == 1 ? 58 : 84).toInt();
		known = n > 0 ? n : 1;
		return known;
	}
}

// (_SC_NPROCESSORS_ONLN: Linux's 84, macOS's 58)
@:hxmc.c @:hxmc.fast extern class CoresPosix {
	static function sysconf(name:Int):hxmc.I64;
}

// (ALL_PROCESSOR_GROUPS)
@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") extern class CoresWin {
	static function GetActiveProcessorCount(group:Int):Int;
}
#end
