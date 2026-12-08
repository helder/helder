import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import hxmc.NativeSys;
import hxmc.Platform;

// The protocol's pipes: stdin by lines, stdout on a descriptor of its own,
// so that what a page logs (console.log prints to descriptor 1) goes to
// stderr instead of between a header and its bytes.
class Stdio {
	static inline var CHUNK = 65536;

	final out:Int;
	final chunk = Bytes.alloc(CHUNK);
	var at = 0;
	var end = 0;

	public function new()
		out = if (Platform.os() == 2) 1 else detach();

	static function detach():Int {
		// (F_DUPFD, from 3 on)
		var fd = hxmc.unsafe.Posix.fcntl(1, 0, 3);
		if (fd < 0) return 1;
		hxmc.unsafe.Posix.dup2(2, 1);
		return fd;
	}

	// the next line, null at the end
	public function line():Null<String> {
		var buf = new BytesBuffer();
		while (true) {
			if (at == end) {
				at = 0;
				end = NativeSys.fileRead(0, chunk, 0, CHUNK);
				if (end <= 0) {
					end = 0;
					return buf.length == 0 ? null : buf.getBytes().toString();
				}
			}
			var i = at;
			while (i < end && chunk.get(i) != "\n".code) i++;
			buf.addBytes(chunk, at, i - at);
			at = i < end ? i + 1 : end;
			if (i < end) return buf.getBytes().toString();
		}
	}

	public function write(header:String, ?body:Bytes) {
		send(Bytes.ofString(header + "\n"));
		if (body != null) send(body);
	}

	function send(b:Bytes) {
		var pos = 0;
		while (pos < b.length) {
			var n = NativeSys.fileWrite(out, b, pos, b.length - pos);
			// (the reader is gone: nobody to render for)
			if (n <= 0) Sys.exit(0);
			pos += n;
		}
	}
}
