package helder.web.net;

import haxe.Exception;
import haxe.io.Bytes;
import helder.core.async.Errors;
import helder.core.url.Url;

// A GET whose body is read as it comes (Client.request gives a whole one):
// chunked, by Content-Length, or until the server closes.
class HttpStream {
	public final status:Int;
	public final headers:Map<String, String>;

	final connection:Null<Connection>;
	final chunked:Bool;
	// (what is left of the chunk or the body; -1: until the end)
	var left:Int;
	var first = true;
	final buf = Bytes.alloc(16384);

	function new(connection:Null<Connection>, status:Int, headers:Map<String, String>) {
		this.connection = connection;
		this.status = status;
		this.headers = headers;
		var noBody = status == 204 || status == 205 || status == 304;
		chunked = !noBody && (headers.get("transfer-encoding") ?? "").toLowerCase().indexOf("chunked") >= 0;
		left = noBody ? 0 : chunked ? 0 : headers.exists("content-length") ? Std.parseInt(headers.get("content-length")) ?? 0 : -1;
	}

	@:coroutine public static function get(url:Url, headers:Array<Array<String>>, ?ca:String):HttpStream {
		var host = NetHost.NetHosts.current;
		if (host != null) return host.events(url, headers).await();
		var c = Connection.open(url, ca);
		try {
			c.get(url, headers);
			var head = c.head();
			return new HttpStream(c, head.status, head.headers);
		} catch (e:Exception) {
			c.close();
			throw Errors.kept(e);
		}
	}

	// the next bytes; null at the end
	@:coroutine public function read():Null<Bytes> {
		if (chunked && left == 0 && !next()) return null;
		if (left == 0) return null;
		var n = connection.reader.read(buf, 0, left < 0 || left > buf.length ? buf.length : left);
		if (n == 0) return null;
		if (left > 0) left -= n;
		return buf.sub(0, n);
	}

	@:coroutine function next():Bool {
		// (a chunk's data ends with a line break of its own)
		if (!first) connection.reader.readLine();
		first = false;
		var line = connection.reader.readLine();
		if (line == null) return false;
		var size = Std.parseInt("0x" + StringTools.trim(line.split(";")[0]));
		if (size == null || size < 0) throw new Exception("bad chunk size");
		left = size;
		return size > 0;
	}

	public function close():Void
		connection.close();
}
