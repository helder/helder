package helder.web.net;

import haxe.Exception;
import haxe.io.Bytes;
import helder.core.async.*;
import helder.core.async.Stream.Sink;
import helder.core.async.Stream.Source;
import helder.core.url.Url;

// A connection that stays open (a WebSocket's, an event stream's): TCP to a
// URL's host, TLS on it for https and wss (mbedtls's, the certificate checked
// against the system's roots, or ca's). Closed by the task reading from it:
// another one cancels that task.
class Connection {
	public final reader:Reader;

	final sink:Sink;
	final shut:() -> Void;

	function new(source:Source, sink:Sink, shut:() -> Void) {
		reader = new Reader(source);
		this.sink = sink;
		this.shut = shut;
	}

	@:coroutine public static function open(url:Url, ?ca:String):Connection {
		#if (hxmc.target == "wasm32-wasi")
		throw new Exception("no sockets here");
		#else
		var secure = url.scheme == "https" || url.scheme == "wss";
		var host = url.host;
		if (StringTools.startsWith(host, "[")) host = host.substr(1, host.length - 2);
		var s = Socket.connect(host, url.port ?? (secure ? 443 : 80));
		if (!secure) return new Connection(s, s, () -> s.close());
		#if (target.name == "hxmc")
		var tls = try TlsSocket.client(s, host, ca == null ? null : sys.ssl.Certificate.fromString(ca)) catch (e:Exception) {
			s.close();
			throw Errors.kept(e);
		}
		return new Connection(tls, tls, () -> tls.abort());
		#else
		s.close();
		throw new Exception("TLS needs a native target");
		#end
		#end
	}

	// a GET's head: the request line, host, then the headers given
	@:coroutine public function get(url:Url, headers:Array<Array<String>>):Void {
		var out = new StringBuf();
		out.add('GET ${url.pathname()}${url.query == null ? "" : "?" + url.query} HTTP/1.1\r\n');
		out.add('Host: ${url.host}${url.port == null ? "" : ":" + url.port}\r\n');
		if (helder.web.UserAgent.own != null) out.add('User-Agent: ${helder.web.UserAgent.own}\r\n');
		for (h in headers) out.add('${h[0]}: ${h[1]}\r\n');
		out.add("\r\n");
		write(Bytes.ofString(out.toString()));
	}

	// a response's status and headers (names in lower case, repeated ones joined; skips 1xx except 101)
	@:coroutine public function head():{status:Int, headers:Map<String, String>} {
		var statusRe = ~/^HTTP\/1\.[01] ([0-9]{3})( |$)/;
		while (true) {
			var line = reader.readLine();
			if (line == null || !statusRe.match(line)) throw new Exception("bad status line");
			var code = Std.parseInt(statusRe.matched(1));
			var headers = new Map<String, String>();
			while (true) {
				var h = reader.readLine();
				if (h == null) throw new Exception("end of headers missing");
				if (h == "") break;
				var i = h.indexOf(":");
				if (i <= 0) continue;
				var name = h.substr(0, i).toLowerCase(), value = StringTools.trim(h.substr(i + 1));
				headers.set(name, headers.exists(name) ? headers.get(name) + ", " + value : value);
			}
			if (code >= 100 && code < 200 && code != 101) continue;
			return {status: code, headers: headers};
		}
	}

	@:coroutine public function write(b:Bytes):Void
		sink.write(b, 0, b.length);

	public function close():Void
		shut();
}
