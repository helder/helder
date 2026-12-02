package helder.web.image;

import haxe.io.Bytes;

// Where a decode's large buffers live: on the collected heap (gc, the
// default), or natively off it (offHeap(): IoBuffers, each a Bytes view
// without a copy), so that a decode as a GC job (the viewer's prefetch)
// leaves the heap small and its collections short, and its pixels move to
// the caller instead of being copied. A decoder given one allocates its
// planes, coefficients and pixels through bytes(); the caller keeps the
// result's buffer (take) and frees the rest (dispose). An off-heap one is its
// thread's: its arrays take no lock, so bytes() from another thread throws
// (a decode allocates before it splits work over threads). Elsewhere (Eval, the
// web) offHeap is gc's.
class ImageMemory {
	public static final gc = new ImageMemory(false);

	public final offHeap:Bool;

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	final buffers:Array<hxmc.unsafe.IoBuffer> = [];
	final views:Array<Bytes> = [];
	final thread = hxmc.NativeThread.current();
	#end

	function new(offHeap:Bool)
		this.offHeap = offHeap;

	// a memory of its own, off the heap where it can be
	public static function offHeapMemory():ImageMemory
		return new ImageMemory(#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") true #else false #end);

	// n zeroed bytes
	@:hxmc.unsafe(gc) public function bytes(n:Int):Bytes {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (offHeap) {
			if (hxmc.NativeThread.current() != thread) throw "ImageMemory.bytes: another thread's memory";
			var b = hxmc.unsafe.IoBuffer.alloc(n), v = b.view();
			buffers.push(b);
			views.push(v);
			return v;
		}
		#end
		return Bytes.alloc(n);
	}

	#if (target.name == "hxmc")
	// bytes as a Buffer the caller closes: the memory under the view when
	// bytes() gave it (no longer this memory's, not copied), else a copy
	@:hxmc.unsafe(gc) public function take(v:Bytes):hxmc.Buffer {
		#if (hxmc.target != "wasm32-wasi")
		var i = views.indexOf(v);
		if (i >= 0) {
			var b = buffers[i];
			buffers.splice(i, 1);
			views.splice(i, 1);
			return hxmc.Buffer.adopt(b);
		}
		#end
		var r = new hxmc.Buffer(v.length);
		r.blitFromBytes(0, v, 0, v.length);
		return r;
	}
	#end

	// what it gave and was not kept, freed (its views invalid from here)
	@:hxmc.unsafe(gc) public function dispose() {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		for (b in buffers)
			b.free();
		buffers.resize(0);
		views.resize(0);
		#end
	}
}
