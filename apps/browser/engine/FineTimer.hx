package engine;

import helder.core.async.Loop;
import hxmc.Platform;
import hxmc.unsafe.*;
import sys.thread.Lock;
import sys.thread.Thread;

// A wake of the loop at a time to a fraction of a millisecond, on Windows:
// the loop's own waits (WSAPoll) end on the system's 15.6 ms ticks, which
// timeBeginPeriod does not shorten for a process without a window in front
// (Windows 11), so every twentieth frame came a tick late. A thread waits
// on a high resolution timer and posts the wake.
@:hxmc.unsafe(gc)
class FineTimer {
	final asked = new Lock();
	var next = 0.0;
	final loop = Loop.current();
	final fire:Float->Void;
	final timer:Ptr;

	// (fire: on the loop, with the time it was asked for)
	public static function open(fire:Float->Void):Null<FineTimer> {
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (Platform.os() != 2) return null;
		// (CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS; before Windows 10 1803: none)
		var t = FineKernel.CreateWaitableTimerExW(Ptr.nil(), Ptr.nil(), 2, 0x1F0003);
		return t.isNull() ? null : new FineTimer(fire, t);
		#else
		return null;
		#end
	}

	function new(fire, timer) {
		this.fire = fire;
		this.timer = timer;
		Thread.create(run);
	}

	// at time (haxe.Timer.stamp's)
	public function at(time:Float) {
		next = time;
		asked.release();
	}

	function run() {
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		while (true) {
			asked.wait();
			// (the last asked for: those before it are over)
			while (asked.wait(0)) {}
			var t = next;
			var left = t - haxe.Timer.stamp();
			if (left > 0.0002) {
				Arena.scoped(a -> {
					// (100 ns units, negative: from now)
					var due:Ptr<Int64> = a.alloc(8);
					due.value = (cast haxe.Int64.fromFloat(-Math.ffloor(left * 1e7)) : Int64);
					FineKernel.SetWaitableTimer(timer, due, 0, Ptr.nil(), Ptr.nil(), 0);
				});
				FineWait.WaitForSingleObject(timer, 1000);
			}
			loop.post(() -> fire(t));
		}
		#end
	}
}

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
@:hxmc.c @:hxmc.lib("kernel32") extern class FineKernel {
	static function CreateWaitableTimerExW(attributes:Ptr, name:Ptr, flags:Int, access:Int):Ptr;
	static function SetWaitableTimer(timer:Ptr, due:Ptr<Int64>, period:Int, routine:Ptr, arg:Ptr, resume:Int):Int;
}

@:hxmc.c @:hxmc.lib("kernel32") extern class FineWait {
	@:hxmc.blocking static function WaitForSingleObject(handle:Ptr, ms:Int):Int;
}
#end
