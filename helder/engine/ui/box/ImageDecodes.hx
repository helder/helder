package helder.engine.ui.box;

import haxe.io.Bytes;
import helder.core.Bitmap;

// Images decoded off the loop's thread, a screen's (DocumentView's
// imageLater, which a screen host gives): a file read, its size from its
// header at once (Image.size: its box laid out at it, nothing jumps), its
// pixels by a worker thread of their own, handed back to the loop that
// asked (a promise kept: a waiting loop wakes for it) and shown the frame
// after. A frame never waits on one. Where there are no threads
// (WebAssembly), decoded in place.
class ImageDecodes {

	// A placeholder of the image's size, its pixels decoded later (done
	// then, on this thread's loop, with them, or null: not an image); null:
	// no size in its header, not an image.
	public static function start(bytes:Bytes, done:Null<Bitmap>->Void):Null<Bitmap> {
		var size = try helder.web.image.Image.size(bytes) catch (_:Dynamic) null;
		if (size == null || size.width <= 0 || size.height <= 0) return null;
		#if (target.threaded && hxmc.target != "wasm32-wasi")
		var loop = helder.core.async.Loop.current();
		loop.promise();
		if (queue == null) {
			queue = new sys.thread.Deque();
			sys.thread.Thread.create(work);
		}
		queue.add({bytes: bytes, done: done, loop: loop});
		return new Bitmap(size.width, size.height, Bytes.alloc(0));
		#else
		return decode(bytes);
		#end
	}

	// Whether b is a placeholder, its pixels not decoded yet: a size and no pixels (no static to compare with: a
	// program without images links none of this).
	public static inline function pending(b:Bitmap):Bool
		return b.pixels.length == 0 && b.width > 0 && b.height > 0;

	static function decode(bytes:Bytes):Null<Bitmap>
		return try helder.web.image.Image.decode(bytes).toBitmap() catch (_:Dynamic) null;

	#if (target.threaded && hxmc.target != "wasm32-wasi")
	static var queue:Null<sys.thread.Deque<{bytes:Bytes, done:Null<Bitmap>->Void, loop:helder.core.async.Loop}>> = null;

	static function work()
		while (true) {
			var j = queue.pop(true);
			var b = decode(j.bytes);
			j.loop.postPromised(() -> j.done(b));
		}
	#end
}
