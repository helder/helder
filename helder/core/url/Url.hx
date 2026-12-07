package helder.core.url;

using StringTools;

// A URL as the WHATWG URL Standard parses and serializes it: the basic URL
// parser's states (special schemes, credentials, hosts, ports, paths with
// their single and double dots, opaque paths, query and fragment, each
// percent-encoded by its set), host parsing (domains, IPv4 in its four
// forms, IPv6 compressed, opaque hosts), serialization and origin; a
// setter's state override (URL's attributes). Domains are lowercased and
// non-ASCII labels Punycode-encoded: UTS #46's mapping table is not here.
class Url {
	public var scheme:String = "";
	public var username:String = "";
	public var password:String = "";
	// (the serialized host; null: none)
	public var host:Null<String> = null;
	public var port:Null<Int> = null;
	public var path:Array<String> = [];
	// (an opaque path's text: a URL like mailto:x has no list of segments)
	public var opaque:Null<String> = null;
	public var query:Null<String> = null;
	public var fragment:Null<String> = null;

	// Optional legacy query encoder hook (installed by WebGlobals to keep helder.core.url independent of helder.web.encoding).
	public static var encodeQuery:Null<(query:String, encoding:String, isSpecial:Bool) -> Null<String>> = null;

	public function new() {}

	// the URL input names, resolved against base (null: not a URL)
	public static function parse(input:String, ?base:Url, ?encoding:String):Null<Url>
		return new Parser(input, base, null, null, encoding).run();

	public function copy():Url {
		var u = new Url();
		u.scheme = scheme;
		u.username = username;
		u.password = password;
		u.host = host;
		u.port = port;
		u.path = path.copy();
		u.opaque = opaque;
		u.query = query;
		u.fragment = fragment;
		return u;
	}

	public inline function special():Bool
		return SPECIAL.exists(scheme);

	public function hasCredentials():Bool
		return username != "" || password != "";

	public function cannotHaveCredentials():Bool
		return host == null || host == "" || scheme == "file";

	// (the URL serializer; excludeFragment: without its fragment)
	public function href(excludeFragment = false):String {
		var b = new StringBuf();
		b.add(scheme);
		b.add(":");
		if (host != null) {
			b.add("//");
			if (hasCredentials()) {
				b.add(username);
				if (password != "") b.add(":" + password);
				b.add("@");
			}
			b.add(host);
			if (port != null) b.add(":" + port);
		} else if (opaque == null && path.length > 1 && path[0] == "") b.add("/.");
		b.add(pathname());
		if (query != null) b.add("?" + query);
		if (!excludeFragment && fragment != null) b.add("#" + fragment);
		return b.toString();
	}

	public function pathname():String
		return opaque != null ? opaque : [for (s in path) "/" + s].join("");

	// its origin, serialized ("null": an opaque origin)
	public function origin():String {
		switch scheme {
			case "blob":
				var inner = parse(pathname());
				return inner != null && (inner.scheme == "http" || inner.scheme == "https") ? inner.origin() : "null";
			case "ftp" | "http" | "https" | "ws" | "wss":
				return scheme + "://" + host + (port != null ? ":" + port : "");
			case _:
				return "null";
		}
	}

	// a setter's: input parsed into this from a state (a URL attribute's), failure leaving it as it was
	public function set(input:String, state:State, ?encoding:String):Bool {
		var u = new Parser(input, null, this, state, encoding).run();
		return u != null;
	}

	public function setUsername(v:String)
		username = Encode.utf8(v, Encode.USERINFO);

	public function setPassword(v:String)
		password = Encode.utf8(v, Encode.USERINFO);

	// (a scheme's default port)
	public static final SPECIAL:Map<String, Null<Int>> = ["ftp" => 21, "file" => null, "http" => 80, "https" => 443, "ws" => 80, "wss" => 443];
}

// the basic URL parser's states
enum abstract State(Int) {
	var SchemeStart;
	var Scheme;
	var NoScheme;
	var SpecialRelativeOrAuthority;
	var PathOrAuthority;
	var Relative;
	var RelativeSlash;
	var SpecialAuthoritySlashes;
	var SpecialAuthorityIgnoreSlashes;
	var Authority;
	var Host;
	var Hostname;
	var Port;
	var File;
	var FileSlash;
	var FileHost;
	var PathStart;
	var Path;
	var OpaquePath;
	var Query;
	var Fragment;
}

private class Parser {
	final base:Null<Url>;
	final over:Null<State>;
	final encoding:Null<String>;
	var url:Url;
	var input:Array<Int>;
	var state:State;
	var buffer = new StringBuf();
	var bufLen = 0;
	var atSign = false;
	var inBrackets = false;
	var passwordToken = false;
	var p = 0;

	public function new(text:String, base:Null<Url>, url:Null<Url>, over:Null<State>, ?encoding:String) {
		this.base = base;
		this.over = over;
		this.encoding = encoding;
		this.url = url ?? new Url();
		var cps = Encode.codePoints(text);
		if (url == null) {
			// (leading and trailing C0 controls and spaces gone)
			var a = 0, b = cps.length;
			while (a < b && cps[a] <= 0x20) a++;
			while (b > a && cps[b - 1] <= 0x20) b--;
			cps = cps.slice(a, b);
		}
		// (ASCII tabs and newlines gone)
		input = [for (c in cps) if (c != 0x09 && c != 0x0A && c != 0x0D) c];
		state = over ?? SchemeStart;
	}

	inline function c():Int
		return p < input.length ? input[p] : -1;

	inline function at(i:Int):Int
		return i < input.length ? input[i] : -1;

	function add(s:String) {
		buffer.add(s);
		bufLen += s.length;
	}

	function addCode(code:Int) {
		buffer.addChar(code);
		bufLen++;
	}

	function take():String {
		var s = buffer.toString();
		buffer = new StringBuf();
		bufLen = 0;
		return s;
	}

	function rest():String
		return Encode.fromCodePoints(input.slice(p + 1));

	static inline function alpha(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code;

	static inline function digit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static inline function hex(c:Int):Bool
		return digit(c) || c >= "a".code && c <= "f".code || c >= "A".code && c <= "F".code;

	// (failure: null; a state override's early return: the URL)
	public function run():Null<Url> {
		while (true) {
			var r = step();
			if (r == FAIL) return null;
			if (r == DONE) return url;
			if (p >= input.length) break;
			p++;
		}
		return url;
	}

	static inline var GO = 0;
	static inline var FAIL = 1;
	static inline var DONE = 2;

	// (one code point in the state; EOF is -1, its step run once)
	function step():Int {
		var ch = c();
		switch state {
			case SchemeStart:
				if (alpha(ch)) {
					addCode(lower(ch));
					state = Scheme;
				} else if (over == null) {
					state = NoScheme;
					p--;
				} else return FAIL;
			case Scheme:
				if (alpha(ch) || digit(ch) || ch == "+".code || ch == "-".code || ch == ".".code) addCode(lower(ch));
				else if (ch == ":".code) {
					var s = buffer.toString();
					if (over != null) {
						if (url.special() != Url.SPECIAL.exists(s)) return DONE;
						if ((url.hasCredentials() || url.port != null) && s == "file") return DONE;
						if (url.scheme == "file" && url.host == "") return DONE;
					}
					url.scheme = take();
					if (over != null) {
						if (url.port == Url.SPECIAL.get(url.scheme)) url.port = null;
						return DONE;
					}
					if (url.scheme == "file") state = File;
					else if (url.special() && base != null && base.scheme == url.scheme) state = SpecialRelativeOrAuthority;
					else if (url.special()) state = SpecialAuthoritySlashes;
					else if (at(p + 1) == "/".code) {
						state = PathOrAuthority;
						p++;
					} else {
						url.opaque = "";
						state = OpaquePath;
					}
				} else if (over == null) {
					take();
					state = NoScheme;
					p = -1;
				} else return FAIL;
			case NoScheme:
				if (base == null || base.opaque != null && ch != "#".code) return FAIL;
				if (base.opaque != null && ch == "#".code) {
					url.scheme = base.scheme;
					url.path = base.path.copy();
					url.opaque = base.opaque;
					url.query = base.query;
					url.fragment = "";
					state = Fragment;
				} else if (base.scheme != "file") {
					state = Relative;
					p--;
				} else {
					state = File;
					p--;
				}
			case SpecialRelativeOrAuthority:
				if (ch == "/".code && at(p + 1) == "/".code) {
					state = SpecialAuthorityIgnoreSlashes;
					p++;
				} else {
					state = Relative;
					p--;
				}
			case PathOrAuthority:
				if (ch == "/".code) state = Authority else {
					state = Path;
					p--;
				}
			case Relative:
				url.scheme = base.scheme;
				if (ch == "/".code) state = RelativeSlash;
				else if (url.special() && ch == "\\".code) state = RelativeSlash;
				else {
					url.username = base.username;
					url.password = base.password;
					url.host = base.host;
					url.port = base.port;
					url.path = base.path.copy();
					url.query = base.query;
					if (ch == "?".code) {
						url.query = "";
						state = Query;
					} else if (ch == "#".code) {
						url.fragment = "";
						state = Fragment;
					} else if (ch != -1) {
						url.query = null;
						if (url.path.length > 0) url.path.pop();
						state = Path;
						p--;
					}
				}
			case RelativeSlash:
				if (url.special() && (ch == "/".code || ch == "\\".code)) state = SpecialAuthorityIgnoreSlashes;
				else if (ch == "/".code) state = Authority;
				else {
					url.username = base.username;
					url.password = base.password;
					url.host = base.host;
					url.port = base.port;
					state = Path;
					p--;
				}
			case SpecialAuthoritySlashes:
				if (ch == "/".code && at(p + 1) == "/".code) {
					state = SpecialAuthorityIgnoreSlashes;
					p++;
				} else {
					state = SpecialAuthorityIgnoreSlashes;
					p--;
				}
			case SpecialAuthorityIgnoreSlashes:
				if (ch != "/".code && ch != "\\".code) {
					state = Authority;
					p--;
				}
			case Authority:
				if (ch == "@".code) {
					var b = Encode.codePoints(take());
					if (atSign) {
						var pre = Encode.codePoints("%40");
						b = pre.concat(b);
					}
					atSign = true;
					for (code in b) {
						if (code == ":".code && !passwordToken) {
							passwordToken = true;
							continue;
						}
						var e = Encode.point(code, Encode.USERINFO);
						if (passwordToken) url.password += e else url.username += e;
					}
				} else if (ch == -1 || ch == "/".code || ch == "?".code || ch == "#".code || url.special() && ch == "\\".code) {
					if (atSign && bufLen == 0) return FAIL;
					p -= Encode.codePoints(buffer.toString()).length + 1;
					take();
					state = Host;
				} else addCode(ch);
			case Host | Hostname:
				if (over != null && url.scheme == "file") {
					p--;
					state = FileHost;
				} else if (ch == ":".code && !inBrackets) {
					if (bufLen == 0) return FAIL;
					if (over == Hostname) return FAIL;
					var h = Hosts.parse(take(), !url.special());
					if (h == null) return FAIL;
					url.host = h;
					state = Port;
				} else if (ch == -1 || ch == "/".code || ch == "?".code || ch == "#".code || url.special() && ch == "\\".code) {
					p--;
					if (url.special() && bufLen == 0) return FAIL;
					if (over != null && bufLen == 0 && (url.hasCredentials() || url.port != null)) return FAIL;
					var h = Hosts.parse(take(), !url.special());
					if (h == null) return FAIL;
					url.host = h;
					state = PathStart;
					if (over != null) return DONE;
				} else {
					if (ch == "[".code) inBrackets = true;
					if (ch == "]".code) inBrackets = false;
					addCode(ch);
				}
			case Port:
				if (digit(ch)) addCode(ch);
				else if (ch == -1 || ch == "/".code || ch == "?".code || ch == "#".code || url.special() && ch == "\\".code || over != null) {
					if (bufLen != 0) {
						var s = take(), n = 0.0;
						for (i in 0...s.length) n = n * 10 + (s.charCodeAt(i) - "0".code);
						if (n > 65535) return FAIL;
						var port = Std.int(n);
						url.port = Url.SPECIAL.exists(url.scheme) && Url.SPECIAL.get(url.scheme) == port ? null : port;
						if (over != null) return DONE;
					} else if (over != null) return FAIL;
					state = PathStart;
					p--;
				} else return FAIL;
			case File:
				url.scheme = "file";
				url.host = "";
				if (ch == "/".code || ch == "\\".code) state = FileSlash;
				else if (base != null && base.scheme == "file") {
					url.host = base.host;
					url.path = base.path.copy();
					url.query = base.query;
					if (ch == "?".code) {
						url.query = "";
						state = Query;
					} else if (ch == "#".code) {
						url.fragment = "";
						state = Fragment;
					} else if (ch != -1) {
						url.query = null;
						if (!startsWithDriveLetter(p)) shorten();
						else url.path = [];
						state = Path;
						p--;
					}
				} else {
					state = Path;
					p--;
				}
			case FileSlash:
				if (ch == "/".code || ch == "\\".code) state = FileHost;
				else {
					if (base != null && base.scheme == "file") {
						url.host = base.host;
						if (!startsWithDriveLetter(p) && base.path.length > 0 && normalizedDrive(base.path[0])) url.path.push(base.path[0]);
					}
					state = Path;
					p--;
				}
			case FileHost:
				if (ch == -1 || ch == "/".code || ch == "\\".code || ch == "?".code || ch == "#".code) {
					p--;
					var s = buffer.toString();
					if (over == null && s.length == 2 && drive(s, false)) state = Path;
					else if (s == "") {
						url.host = "";
						if (over != null) return DONE;
						state = PathStart;
					} else {
						var h = Hosts.parse(take(), !url.special());
						if (h == null) return FAIL;
						if (h == "localhost") h = "";
						url.host = h;
						if (over != null) return DONE;
						state = PathStart;
					}
				} else addCode(ch);
			case PathStart:
				if (url.special()) {
					state = Path;
					if (ch != "/".code && ch != "\\".code) p--;
				} else if (over == null && ch == "?".code) {
					url.query = "";
					state = Query;
				} else if (over == null && ch == "#".code) {
					url.fragment = "";
					state = Fragment;
				} else if (ch != -1) {
					state = Path;
					if (ch != "/".code) p--;
				} else if (over != null && url.host == null) url.path.push("");
			case Path:
				if (ch == -1 || ch == "/".code || url.special() && ch == "\\".code || over == null && (ch == "?".code || ch == "#".code)) {
					var seg = take();
					var low = seg.toLowerCase();
					if (low == ".." || low == ".%2e" || low == "%2e." || low == "%2e%2e") {
						shorten();
						if (ch != "/".code && !(url.special() && ch == "\\".code)) url.path.push("");
					} else if ((low == "." || low == "%2e") && ch != "/".code && !(url.special() && ch == "\\".code)) url.path.push("");
					else if (!(low == "." || low == "%2e")) {
						if (url.scheme == "file" && url.path.length == 0 && seg.length == 2 && drive(seg, false)) seg = seg.charAt(0) + ":";
						url.path.push(seg);
					}
					if (ch == "?".code) {
						url.query = "";
						state = Query;
					}
					if (ch == "#".code) {
						url.fragment = "";
						state = Fragment;
					}
				} else add(Encode.point(ch, Encode.PATH));
			case OpaquePath:
				if (ch == "?".code) {
					url.query = "";
					state = Query;
				} else if (ch == "#".code) {
					url.fragment = "";
					state = Fragment;
				} else if (ch == " ".code) {
					var next = at(p + 1);
					url.opaque += next == "?".code || next == "#".code ? "%20" : " ";
				} else if (ch != -1) {
					// (a data: URL's megabytes: up to what ends it at once)
					var b = new StringBuf(), c = ch;
					while (c != -1 && c != "?".code && c != "#".code && c != " ".code) {
						Encode.into(b, c, Encode.C0);
						c = at(++p);
					}
					p--;
					url.opaque += b.toString();
				}
			case Query:
				if (over == null && ch == "#".code || ch == -1) {
					var raw = take();
					var encoded:Null<String> = null;
					if (encoding != null && url.special() && url.scheme != "ws" && url.scheme != "wss" && Url.encodeQuery != null) {
						encoded = Url.encodeQuery(raw, encoding, true);
					}
					if (encoded != null) {
						url.query += encoded;
					} else {
						var set = url.special() ? Encode.SPECIAL_QUERY : Encode.QUERY;
						url.query += Encode.utf8(raw, set);
					}
					if (ch == "#".code) {
						url.fragment = "";
						state = Fragment;
					}
				} else if (ch != -1) addCode(ch);
			case Fragment:
				if (ch != -1) {
					var b = new StringBuf(), c = ch;
					while (c != -1) {
						Encode.into(b, c, Encode.FRAGMENT);
						c = at(++p);
					}
					p--;
					url.fragment += b.toString();
				}
		}
		return GO;
	}

	static inline function lower(c:Int):Int
		return c >= "A".code && c <= "Z".code ? c + 32 : c;

	// (a path shortened: its last segment gone, unless a file URL's lone drive letter)
	function shorten() {
		if (url.scheme == "file" && url.path.length == 1 && normalizedDrive(url.path[0])) return;
		if (url.path.length > 0) url.path.pop();
	}

	static function drive(s:String, normalized:Bool):Bool
		return s.length == 2 && alpha(s.charCodeAt(0)) && (s.charAt(1) == ":" || !normalized && s.charAt(1) == "|");

	static inline function normalizedDrive(s:String):Bool
		return drive(s, true);

	// (the code points from i start with a Windows drive letter: two code points, then the end, /, \, ? or #)
	function startsWithDriveLetter(i:Int):Bool {
		if (input.length - i < 2) return false;
		if (!alpha(input[i]) || input[i + 1] != ":".code && input[i + 1] != "|".code) return false;
		if (input.length - i == 2) return true;
		var c = input[i + 2];
		return c == "/".code || c == "\\".code || c == "?".code || c == "#".code;
	}
}
