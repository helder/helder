package helder.core.async;

import haxe.Int64;
import haxe.coro.IContinuation;
import haxe.coro.context.Context;
import haxe.coro.dispatchers.Dispatcher;
import haxe.coro.dispatchers.IDispatchObject;
import haxe.coro.schedulers.IScheduler;
import haxe.coro.schedulers.ISchedulerHandle;
#if (hxmc.target == "wasm32-wasi")
import hxmc.unsafe.Callback;
#end

// A thread's event loop: haxe.coro's Dispatcher and IScheduler for the
// coroutines of that thread. It runs what is dispatched to it (each
// continuation resumed here, never on another thread), timers, and what
// waits on I/O (Io: operations on sockets, pipes and processes) until nothing is left
// or stop(). `run` blocks; `turn(seconds)` runs what is ready and waits at
// most that long (0: not at all), for a loop driven by another one
// (App.run's frames: Driven). In the browser (wasm32-wasi) the page's event
// loop turns it from its making on: run returns at once, and a turn comes
// when something is dispatched, a timer is due or a fetch is done
// (helder/core/async/imports.mjs), with or without frames.
//
//   var loop = Loop.current();
//   loop.schedule(500, cont);    // haxe.coro's scheduler: cont resumed in 500 ms
//   while (loop.turn(0.01)) {}   // or loop.run()
@:allow(helder.core.async, helder.platform)
class Loop extends Dispatcher implements IScheduler implements Driven {
	#if target.threaded
	static final tls = new sys.thread.Tls<Loop>();
	#else
	static var only:Null<Loop>;
	#end

	// what is ready, in order: a ring
	var ready:Array<Null<IDispatchObject>> = [for (_ in 0...64) null];
	var head = 0;
	var count = 0;
	// timers: a binary heap by time, then by order of scheduling
	final timers:Array<Timer> = [];
	var live = 0;
	var order = 0;
	// I/O: operations submitted, completed (Io.Backend); when one was last submitted (the machine's clock)
	public final io:Io.Backend;
	public var submitted = 0.0;
	// conditions checked each turn (a fetch in the browser): true when done
	final checks:Array<Void->Bool> = [];
	// other threads' posts (Loop.post) and how many sources may still post
	#if target.threaded
	final inbox:Array<Void->Void> = [];
	final lock = new sys.thread.Mutex();
	#end
	var held = 0;
	// posts promised and not yet come (promise, postPromised: under lock)
	var promised = 0;
	var stopped = false;
	// (the browser: in a turn the page runs, which asks for the next itself;
	// in another (App.run's frames) a dispatch or a timer asks the page)
	var paged = false;
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	// (POSIX: a pipe a post writes a byte to, the backend polling its read end,
	// made when a source of posts is first held; elsewhere waits are at most
	// 10 ms while one is)
	var wakeRead = -1;
	var wakeWrite = -1;
	var woken = false;
	#end

	function new() {
		io = Io.Backends.create(this);
		if (Driven.MainLoop.main == null) Driven.MainLoop.main = this;
		#if (hxmc.target == "wasm32-wasi")
		Web.start(webTurn);
		#end
	}

	// this thread's loop (made the first time)
	public static function current():Loop {
		#if target.threaded
		var l = tls.value;
		if (l == null) tls.value = l = #if (target.name == "hxmc") shared() ?? #end new Loop();
		return l;
		#else
		return only ??= new Loop();
		#end
	}

	#if (target.threaded && target.name == "hxmc")
	// (the main thread's loop on the program's thread too, and the other way round: helder.core.async.OsThread)
	static function shared():Null<Loop> {
		var m = Driven.MainLoop.main, id = hxmc.NativeThread.current();
		return m != null && Driven.MainLoop.program != 0 && (id == 1 || id == Driven.MainLoop.program) ? cast m : null;
	}
	#end

	// the context of a coroutine started on this loop
	public function context():Context
		return Context.create(this);

	function get_scheduler():IScheduler
		return this;

	public function dispatch(obj:IDispatchObject) {
		if (count == ready.length) {
			var n = [for (_ in 0...count * 2) null];
			for (i in 0...count)
				n[i] = ready[(head + i) % ready.length];
			ready = n;
			head = 0;
		}
		ready[(head + count) % ready.length] = obj;
		count++;
		#if (hxmc.target == "wasm32-wasi")
		if (!paged) Web.wake(0);
		#end
	}

	// in ms; the continuation resumed through its own dispatcher
	public function schedule<T>(ms:Int64, cont:IContinuation<T>):ISchedulerHandle
		return at(#if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end + Int64.toInt(ms) / 1000, cast cont);

	public function now():Int64
		return Int64.fromFloat(#if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end * 1000);

	// a timer due at `time` (seconds of haxe.Timer.stamp), resuming cont
	public function at(time:Float, cont:IContinuation<Any>):Timer {
		var t = new Timer(this, time, order++, cont);
		timers.push(t);
		up(timers.length - 1);
		live++;
		#if (hxmc.target == "wasm32-wasi")
		if (!paged) Web.wake(Math.max(0, time - #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end));
		#end
		return t;
	}

	// from any thread: f runs on this loop's thread (between hold and release,
	// the loop waits for posts, polling them at least every 10 ms)
	public function post(f:Void->Void) {
		#if target.threaded
		lock.acquire();
		inbox.push(f);
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		var w = woken ? -1 : wakeWrite;
		if (w >= 0) woken = true;
		#end
		lock.release();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (w >= 0) Wake.write(w);
		if (Io.Handle.WINDOWS && OsThread.wakeMain != null) OsThread.wakeMain();
		#end
		#else
		dispatch(new Call(f));
		#end
	}

	// (this thread) a post to come from another thread once, soon: work
	// handed to it (a job's run on the pool), its end posted by postPromised
	public function promise() {
		#if target.threaded
		lock.acquire();
		promised++;
		lock.release();
		#end
	}

	// (this thread) a promise withdrawn: the work was not handed over after all
	public function unpromise() {
		#if target.threaded
		lock.acquire();
		promised--;
		lock.release();
		#end
	}

	// (from any thread) f posted, the promise kept
	public function postPromised(f:Void->Void) {
		post(f);
		#if target.threaded
		lock.acquire();
		promised--;
		lock.release();
		#end
	}

	// (this thread) until every promised post has come: the next turn runs
	// them all (at most a minute: a job that never ends does not stop the loop)
	public function settle() {
		// (and I/O in flight: a request's reply lands in the frame after it
		// was sent, as on a machine whose network is instant, not seconds of
		// the run's time later; what has been waited on a moment, a server's
		// accept, an idle read, holds no frame up)
		var start = haxe.Timer.stamp();
		while (count == 0 && (io.pending() > 0 || checks.length > 0) && start - submitted < 0.5 && haxe.Timer.stamp() - start < 0.5) {
			posts();
			var i = 0;
			while (i < checks.length) {
				if (checks[i]()) checks.splice(i, 1) else i++;
			}
			if (count > 0) break;
			if (io.pending() > 0) io.poll(0.002, -1) else Sys.sleep(0.002);
		}
		#if target.threaded
		var spins = 0, until = haxe.Timer.stamp() + 60;
		while (true) {
			lock.acquire();
			var p = promised;
			lock.release();
			if (p <= 0 || (spins > 200 && haxe.Timer.stamp() > until)) return;
			// (a short spin, then naps: a job is a decode, a parse, milliseconds)
			if (++spins > 200) Sys.sleep(0.0005);
		}
		#end
	}

	// (a source of posts started, ended: this thread only)
	public function hold() {
		held++;
		ensureWake();
	}

	function ensureWake() {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (wakeRead < 0) {
			if (Io.Handle.WINDOWS) {
				var s = Wake.winPipe();
				if (s >= 0) wakeRead = wakeWrite = s;
			} else {
				var fds = Wake.pipe();
				if (fds >= 0) {
					wakeRead = fds & 0xFFFF;
					wakeWrite = fds >>> 16;
				}
			}
		}
		#end
	}

	// (raw wake descriptor for no-GC OS callbacks like WinHTTP; -1 if unavailable)
	public function wakeFd():Int {
		ensureWake();
		return #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") wakeWrite #else -1 #end;
	}

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	// (Windows: the event a window's thread waits for with its messages, not for the socket: set too; without it a
	// request's each 8 KB waited for the next poll, 280 KB a second in a window)
	@:noCompletion @:hxmc.unsafe public static var windowEvent:hxmc.unsafe.Ptr = hxmc.unsafe.Ptr.nil();

	@:hxmc.noGc public static function signalWakeFd(fd:Int):Void {
		if (fd >= 0) Wake.signalNoGc(fd);
	}
	#end

	public function release()
		held--;

	// f called each turn until it returns true (keeps the loop alive meanwhile)
	public function check(f:Void->Bool)
		checks.push(f);

	public function stop()
		stopped = true;

	// whether anything is left: ready, a timer, a wait on I/O, a check or a source of posts
	public function alive():Bool
		return count > 0 || live > 0 || io.pending() > 0 || checks.length > 0 || held > 0;

	// until nothing is left or stop() (the browser: returns at once, the page turns the loop)
	public function run() {
		stopped = false;
		#if (hxmc.target == "wasm32-wasi")
		Web.start(webTurn);
		#else
		while (!stopped && turn(-1)) {}
		#end
	}

	// until done() or nothing is left; false: nothing was left
	public function runUntil(done:Void->Bool):Bool {
		stopped = false;
		while (!done()) {
			if (stopped || !turn(-1)) return done();
		}
		return true;
	}

	// what is ready runs, then due timers; then a wait for I/O (or the next
	// timer) of at most `seconds` (-1: as long as needed, 0: none) unless
	// something is ready; whether anything is left
	public function turn(seconds:Float):Bool {
		turning = true;
		var r = turnOnce(seconds);
		turning = false;
		return r;
	}

	// (inside a turn: what runs there may not turn it again, helder.app.asset's Assets.poll)
	public var turning(default, null):Bool = false;

	function turnOnce(seconds:Float):Bool {
		drain();
		var now = #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end;
		fire(now);
		var wait = count > 0 ? 0.0 : seconds;
		if (live > 0 && wait != 0) {
			var next = Math.max(0, timers[0].time - now);
			if (wait < 0 || next < wait) wait = next;
		}
		#if target.threaded
		if (held > 0 && !wakes() && (wait < 0 || wait > 0.01)) wait = 0.01;
		// (posted already: at once)
		if (inbox.length > 0) wait = 0;
		#end
		#if (hxmc.target != "wasm32-wasi")
		if (checks.length > 0 && (wait < 0 || wait > 0.01)) wait = 0.01;
		#end
		if (wait < 0 && !alive()) {
			return false;
		}
		if (io.pending() > 0 || (held > 0 && wakes())) io.poll(wait, -1);
		else if (wait > 0) Sys.sleep(wait);
		posts();
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (Io.Handle.WINDOWS && wakeRead >= 0 && checks.length > 0) Wake.drain(wakeRead);
		#end
		var i = 0;
		while (i < checks.length) {
			if (checks[i]()) checks.splice(i, 1) else i++;
		}
		fire(#if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end);
		drain();
		return alive();
	}

	// (Driven) a wait for I/O, posts or fd, at most seconds and the next
	// timer; nothing runs
	public function wait(seconds:Float, fd:Int) {
		var now = #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end;
		if (count > 0 || (live > 0 && timers[0].time <= now)) return;
		#if target.threaded
		if (inbox.length > 0) return;
		#end
		if (live > 0) {
			var next = timers[0].time - now;
			if (seconds < 0 || next < seconds) seconds = next;
		}
		#if target.threaded
		if (held > 0 && !wakes() && (seconds < 0 || seconds > 0.01)) seconds = 0.01;
		#end
		if (checks.length > 0 && (seconds < 0 || seconds > 0.01)) seconds = 0.01;
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (io.pending() > 0 || (held > 0 && wakes()) || fd >= 0) {
			io.poll(seconds, fd);
			return;
		}
		#end
		if (seconds > 0) Sys.sleep(seconds);
	}

	// (Driven) seconds bounded by what the loop waits for
	public function bound(seconds:Float):Float {
		if (count > 0) return 0;
		if (live > 0) {
			var next = Math.max(0, timers[0].time - #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end);
			if (seconds < 0 || next < seconds) seconds = next;
		}
		if ((io.pending() > 0 || held > 0 || checks.length > 0) && (seconds < 0 || seconds > 0.01)) seconds = 0.01;
		return seconds;
	}

	// (posts wake the backend's poll)
	inline function wakes():Bool
		return #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") wakeRead >= 0 #else false #end;

	#if (hxmc.target == "wasm32-wasi")
	// a turn the page runs: the seconds until the next one is wanted (-1: none)
	@:hxmc.callback static function webTurn():Float {
		var l = current();
		l.paged = true;
		var go = l.turn(0) && !l.stopped;
		l.paged = false;
		Sys.stdout().flush();
		if (!go) return -1;
		if (l.count > 0) return 0;
		return l.live > 0 ? Math.max(0, l.timers[0].time - #if helder.headless helder.core.async.Time.now #else haxe.Timer.stamp() #end) : -1;
	}
	#end

	function drain() {
		while (count > 0) {
			var o = ready[head];
			ready[head] = null;
			head = (head + 1) % ready.length;
			count--;
			// (with a handler, an error out of it reported: Errors)
			if (Errors.handler == null) o.onDispatch() else Errors.guard(o.onDispatch, "loop");
		}
	}

	function posts() {
		#if target.threaded
		if (held == 0 && inbox.length == 0) return;
		lock.acquire();
		var fs = inbox.splice(0, inbox.length);
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (woken) {
			woken = false;
			Wake.drain(wakeRead);
		}
		#end
		lock.release();
		for (f in fs)
			f();
		#end
	}

	// the due timers' continuations dispatched (each through its own
	// dispatcher), one at a time: what each sets going (a promise's
	// reactions, helder.view's flush of the writes it made) runs before the
	// next timer, as JavaScript's microtasks run after each timer's callback.
	// So the order does not depend on how many timers came due in one turn
	// (a turn late, two timers 5 ms apart would run back to back, the first's
	// writes committed after the second ran)
	function fire(now:Float) {
		var due:Null<Array<Timer>> = null;
		while (timers.length > 0 && timers[0].time <= now) {
			if (due == null) due = [];
			due.push(pop());
		}
		if (due == null) return;
		for (t in due) {
			if (t.cont == null) continue;
			t.fired = true;
			live--;
			var d = t.cont.context.get(Dispatcher);
			(d ?? this).dispatch(t);
			drain();
		}
	}

	@:allow(helder.core.async.Timer) function cancelled()
		live--;

	function pop():Timer {
		var top = timers[0];
		var last = timers.pop();
		if (timers.length > 0) {
			timers[0] = last;
			down(0);
		}
		return top;
	}

	inline function less(a:Timer, b:Timer):Bool
		return a.time < b.time || (a.time == b.time && a.seq < b.seq);

	function up(i:Int) {
		var t = timers[i];
		while (i > 0) {
			var p = (i - 1) >> 1;
			if (!less(t, timers[p])) break;
			timers[i] = timers[p];
			i = p;
		}
		timers[i] = t;
	}

	function down(i:Int) {
		var n = timers.length, t = timers[i];
		while (true) {
			var c = 2 * i + 1;
			if (c >= n) break;
			if (c + 1 < n && less(timers[c + 1], timers[c])) c++;
			if (!less(timers[c], t)) break;
			timers[i] = timers[c];
			i = c;
		}
		timers[i] = t;
	}
}

// a scheduled resumption: close() cancels it
@:allow(helder.core.async.Loop)
class Timer implements ISchedulerHandle implements IDispatchObject {
	final loop:Loop;
	public final time:Float;
	final seq:Int;
	var cont:Null<IContinuation<Any>>;
	var fired = false;

	function new(loop, time, seq, cont) {
		this.loop = loop;
		this.time = time;
		this.seq = seq;
		this.cont = cont;
	}

	public function close() {
		if (cont == null || fired) return;
		cont = null;
		loop.cancelled();
	}

	public function onDispatch() {
		var c = cont;
		if (c == null) return;
		cont = null;
		c.resume(null, null);
	}
}

private class Call implements IDispatchObject {
	final f:Void->Void;

	public function new(f)
		this.f = f;

	public function onDispatch()
		f();
}

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
// (the wake pipe on POSIX, or a self-connected non-blocking loopback UDP socket
// on Windows so WSAPoll wakes immediately from Loop.post() and WinHTTP callbacks)
@:hxmc.unsafe(gc)
private class Wake {
	// both ends, read | write << 16; -1 on a failure (POSIX)
	public static function pipe():Int
		return if (hxmc.Platform.os() == 2) -1 else posixPipe();

	public static function winPipe():Int
		return if (hxmc.Platform.os() == 2) winUdpSelf() else -1;

	static var winByte:hxmc.unsafe.Ptr = hxmc.unsafe.Ptr.nil();
	static var winDrainBuf:hxmc.unsafe.Ptr = hxmc.unsafe.Ptr.nil();
	static var winSockInit = false;

	static function winUdpSelf():Int {
		if (!winSockInit) {
			winSockInit = true;
			var wsa = hxmc.unsafe.LibC.malloc(512);
			WinSock.WSAStartup(0x0202, wsa);
			hxmc.unsafe.LibC.free(wsa);
		}
		if (winByte.isNull()) {
			winByte = hxmc.unsafe.LibC.malloc(1);
			hxmc.unsafe.Mem.setI8(winByte, 0, 1);
		}
		if (winDrainBuf.isNull()) winDrainBuf = hxmc.unsafe.LibC.malloc(64);
		// (AF_INET=2, SOCK_DGRAM=2, IPPROTO_UDP=17)
		var s = WinSock.socket(2, 2, 17);
		if (s < 0) return -1;
		var fd = haxe.Int64.toInt(s);
		if (fd < 0) {
			WinSock.closesocket(s);
			return -1;
		}
		var ok = hxmc.unsafe.Arena.scopedValue(a -> {
			// (FIONBIO = 0x8004667E)
			var nb:hxmc.unsafe.Ptr<hxmc.unsafe.Int32> = a.alloc(4);
			nb.value = 1;
			if (WinSock.ioctlsocket(s, -2147195266, nb) != 0) return false;
			// (sockaddr_in: AF_INET, port 0, 127.0.0.1)
			var addr = a.alloc(16);
			hxmc.unsafe.LibC.memset(addr, 0, 16);
			hxmc.unsafe.Mem.setI8(addr, 0, 2);
			hxmc.unsafe.Mem.setI8(addr, 4, 127);
			hxmc.unsafe.Mem.setI8(addr, 7, 1);
			if (WinSock.bind(s, addr, 16) != 0) return false;
			var len:hxmc.unsafe.Ptr<hxmc.unsafe.Int32> = a.alloc(4);
			len.value = 16;
			if (WinSock.getsockname(s, addr, len) != 0) return false;
			WinSock.connect(s, addr, 16) == 0;
		});
		if (!ok) {
			WinSock.closesocket(s);
			return -1;
		}
		return fd;
	}

	@:hxmc.noGc public static function signalNoGc(fd:Int):Void {
		if (hxmc.Platform.os() == 2) {
			if (!winByte.isNull()) WinSock.send(fd, winByte, 1, 0);
			if (!Loop.windowEvent.isNull()) WinEvent.SetEvent(Loop.windowEvent);
		}
	}

	static function posixPipe():Int {
		var ends = pipeEnds();
		if (ends < 0) return -1;
		flags(ends & 0xFFFF);
		flags(ends >>> 16);
		return ends;
	}

	@:hxmc.kernel static function pipeEnds():Int {
		var fds:hxmc.Span<Int> = hxmc.Span.stack(2);
		return Fds.pipe(fds) != 0 ? -1 : fds[0] | (fds[1] << 16);
	}

	// (F_SETFL O_NONBLOCK: Linux's 0x800, the BSDs' 4; F_SETFD FD_CLOEXEC)
	static function flags(fd:Int) {
		hxmc.unsafe.Posix.fcntl(fd, 4, hxmc.Platform.os() == 1 ? 4 : 0x800);
		hxmc.unsafe.Posix.fcntl(fd, 2, 1);
	}

	public static function write(fd:Int)
		if (hxmc.Platform.os() == 2) {
			if (!winByte.isNull()) WinSock.send(fd, winByte, 1, 0);
		} else posixWrite(fd);

	public static function drain(fd:Int)
		if (hxmc.Platform.os() == 2) {
			if (!winDrainBuf.isNull()) while (WinSock.recv(fd, winDrainBuf, 64, 0) > 0) {}
		} else posixDrain(fd);

	@:hxmc.kernel static function posixWrite(fd:Int) {
		var b:hxmc.Span<hxmc.unsafe.UInt8> = hxmc.Span.stack(1);
		b[0] = 1;
		Fds.write(fd, b);
	}

	@:hxmc.kernel static function posixDrain(fd:Int) {
		var b:hxmc.Span<hxmc.unsafe.UInt8> = hxmc.Span.stack(64);
		while (Fds.read(fd, b).toInt() > 0) {}
	}
}

@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") private extern class WinEvent {
	static function SetEvent(event:hxmc.unsafe.Ptr):Int;
}

@:hxmc.c @:hxmc.fast @:hxmc.lib("ws2_32") private extern class WinSock {
	static function WSAStartup(version:Int, data:hxmc.unsafe.Ptr):Int;
	static function socket(af:Int, type:Int, proto:Int):hxmc.I64;
	static function ioctlsocket(s:hxmc.I64, cmd:Int, argp:hxmc.unsafe.Ptr<hxmc.unsafe.Int32>):Int;
	static function bind(s:hxmc.I64, addr:hxmc.unsafe.Ptr, namelen:Int):Int;
	static function getsockname(s:hxmc.I64, addr:hxmc.unsafe.Ptr, namelen:hxmc.unsafe.Ptr<hxmc.unsafe.Int32>):Int;
	static function connect(s:hxmc.I64, addr:hxmc.unsafe.Ptr, namelen:Int):Int;
	static function send(s:hxmc.I64, buf:hxmc.unsafe.Ptr, len:Int, flags:Int):Int;
	static function recv(s:hxmc.I64, buf:hxmc.unsafe.Ptr, len:Int, flags:Int):Int;
	static function closesocket(s:hxmc.I64):Int;
}
#end

// (helder.view's graph on this loop: a write flushes when the task running
// ends, Solid 2's microtask; a coroutine computation runs as a task started
// now, cancelled when its run is superseded). Nothing names it: kept, its
// __init__ with it, as `-dce std` kept it, but in a release build, whose
// UI flushes on its frames (the web viewer, given these hooks, stayed blank)
#if !helder.release @:keep #end
private class GraphHooks implements IDispatchObject {
	final f:Void->Void;

	function new(f)
		this.f = f;

	public function onDispatch() {
		queued = false;
		f();
	}

	// (one, reused: asking for a flush allocates nothing, and queues it once)
	static var flushes:Null<GraphHooks> = null;

	var queued = false;

	static function __init__() {
		helder.core.graph.Scheduler.later = f -> {
			if (flushes == null) flushes = new GraphHooks(f);
			if (flushes.queued) return;
			flushes.queued = true;
			Loop.current().dispatch(flushes);
		};
		helder.core.graph.Coroutines.start = (body, ok, fail) -> {
			var t = new Task<Dynamic>(null, Loop.current().context(), @:coroutine function(_) return body(), false);
			t.onCompletion((r, e) -> if (e != null) fail(e) else ok(r));
			t.onDispatch();
			() -> t.cancel();
		};
	}
}

