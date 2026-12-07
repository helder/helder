package helder.web.media.video;

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import haxe.io.Bytes;
import helder.web.media.MediaError;
import helder.web.media.Packet;
import sys.thread.Deque;
import sys.thread.Mutex;
import sys.thread.Thread;

// A synchronous VideoDecoder run on a thread of its own: Media Foundation's
// software decoders (AV1, HEVC) take tens of milliseconds a frame and wait
// for their own workers inside the call, which would be the program's
// frames. decode, flush and reset are queued, the frames taken as they
// come; what it failed with is thrown by the next decode. The frames are
// the inner decoder's: their planes and release are called from here.
class ThreadedDecoder implements VideoDecoder {
	public var pending(get, never):Int;

	final inner:VideoDecoder;
	final work = new Deque<Void->Bool>();
	final lock = new Mutex();
	final ready:Array<VideoFrame> = [];
	var left = 0;
	// (what was queued before a reset: its frames let go, its packets not decoded)
	var epoch = 0;
	var failed:Null<String> = null;

	public function new(inner:VideoDecoder) {
		this.inner = inner;
		Thread.create(() -> while (work.pop(true)()) {});
	}

	// (none after a failure: the next decode asked for, which throws it)
	function get_pending():Int {
		lock.acquire();
		var n = failed != null ? 0 : left;
		lock.release();
		return n;
	}

	// (f on the thread, then what it gave taken over: held, the packets the inner decoder still has)
	function queue(f:Void->Void) {
		var at = epoch;
		work.add(() -> {
			if (at != epoch) return true;
			var out:Array<VideoFrame> = [], error:Null<String> = null;
			try {
				f();
				inner.take(out);
			} catch (e:Dynamic) error = Std.string(e is haxe.Exception ? (e : haxe.Exception).message : e);
			lock.acquire();
			var kept = at == epoch;
			if (kept) {
				for (v in out) ready.push(v);
				queued--;
				left = queued + inner.pending;
				if (error != null) failed = error;
			}
			lock.release();
			if (!kept) for (v in out) v.dispose();
			return true;
		});
	}

	var queued = 0;

	public function decode(p:Packet, bytes:Bytes, show:Bool) {
		lock.acquire();
		var e = failed;
		if (e == null) {
			queued++;
			left++;
		}
		lock.release();
		if (e != null) throw new MediaError(e);
		queue(() -> inner.decode(p, bytes, show));
	}

	public function take(into:Array<VideoFrame>) {
		lock.acquire();
		for (f in ready) into.push(f);
		ready.resize(0);
		lock.release();
	}

	public function flush() {
		lock.acquire();
		queued++;
		left++;
		lock.release();
		queue(inner.flush);
	}

	public function reset() {
		lock.acquire();
		epoch++;
		queued = left = 0;
		var old = ready.copy();
		ready.resize(0);
		lock.release();
		for (f in old) f.dispose();
		work.add(() -> {
			try inner.reset() catch (_:Dynamic) {}
			return true;
		});
	}

	public function release(f:VideoFrame)
		inner.release(f);

	public function plane(f:VideoFrame, plane:Int):Null<String>
		return inner.plane(f, plane);

	public function pixels(f:VideoFrame):Bytes
		return inner.pixels(f);

	public function close() {
		reset();
		work.add(() -> {
			try inner.close() catch (_:Dynamic) {}
			return false;
		});
	}
}
#end
