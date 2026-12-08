package helder.core.url;

using StringTools;

// A URLPattern (WHATWG URLPattern Standard): parses constructor strings and
// URLPatternInit dictionaries into 8 component matchers (protocol, username,
// password, hostname, port, pathname, search, hash) supporting wildcards (*),
// named groups (:name), custom regexp groups ((...)), modifiers (? * +),
// explicit group delimiters ({...}), escapes, baseURL inheritance, and
// ignoreCase. Neutral Haxe API with a self-contained backtracking matcher.

class UrlPatternError extends haxe.Exception {
	public function new(message:String)
		super(message);
}

@:structInit
class UrlPatternInit {
	public var protocol:Null<String> = null;
	public var username:Null<String> = null;
	public var password:Null<String> = null;
	public var hostname:Null<String> = null;
	public var port:Null<String> = null;
	public var pathname:Null<String> = null;
	public var search:Null<String> = null;
	public var hash:Null<String> = null;
	public var baseURL:Null<String> = null;
}

typedef UrlPatternOptions = {
	?ignoreCase:Bool
}

@:structInit
class UrlPatternComponentResult {
	public final input:String;
	public final groups:Map<String, Null<String>>;
	public final groupOrder:Array<String>;
}

@:structInit
class UrlPatternResult {
	public final protocol:UrlPatternComponentResult;
	public final username:UrlPatternComponentResult;
	public final password:UrlPatternComponentResult;
	public final hostname:UrlPatternComponentResult;
	public final port:UrlPatternComponentResult;
	public final pathname:UrlPatternComponentResult;
	public final search:UrlPatternComponentResult;
	public final hash:UrlPatternComponentResult;
}

class UrlPattern {
	public final protocol:String;
	public final username:String;
	public final password:String;
	public final hostname:String;
	public final port:String;
	public final pathname:String;
	public final search:String;
	public final hash:String;
	public final hasRegExpGroups:Bool;

	final protocolComp:Component;
	final usernameComp:Component;
	final passwordComp:Component;
	final hostnameComp:Component;
	final portComp:Component;
	final pathnameComp:Component;
	final searchComp:Component;
	final hashComp:Component;

	function new(protocolComp:Component, usernameComp:Component, passwordComp:Component, hostnameComp:Component, portComp:Component, pathnameComp:Component,
			searchComp:Component, hashComp:Component) {
		this.protocolComp = protocolComp;
		this.usernameComp = usernameComp;
		this.passwordComp = passwordComp;
		this.hostnameComp = hostnameComp;
		this.portComp = portComp;
		this.pathnameComp = pathnameComp;
		this.searchComp = searchComp;
		this.hashComp = hashComp;
		this.protocol = protocolComp.patternString;
		this.username = usernameComp.patternString;
		this.password = passwordComp.patternString;
		this.hostname = hostnameComp.patternString;
		this.port = portComp.patternString;
		this.pathname = pathnameComp.patternString;
		this.search = searchComp.patternString;
		this.hash = hashComp.patternString;
		this.hasRegExpGroups = protocolComp.hasRegExpGroups || usernameComp.hasRegExpGroups || passwordComp.hasRegExpGroups
			|| hostnameComp.hasRegExpGroups || portComp.hasRegExpGroups || pathnameComp.hasRegExpGroups || searchComp.hasRegExpGroups
			|| hashComp.hasRegExpGroups;
	}

	public static function fromString(input:String, ?baseURL:String, ?options:UrlPatternOptions):UrlPattern {
		var init = ConstructorParser.parse(input, baseURL);
		if (baseURL != null) init.baseURL = baseURL;
		return fromInit(init, options);
	}

	public static function fromInit(init:UrlPatternInit, ?options:UrlPatternOptions):UrlPattern {
		var processed = processInit(init, true);
		var ignoreCase = options != null && options.ignoreCase == true;

		// Strip default port if protocol matches a single known special scheme's default port
		if (processed.protocol != null && processed.port != null) {
			var defPort = defaultPortForProtocol(processed.protocol);
			if (defPort != null && processed.port == Std.string(defPort)) processed.port = "";
		}

		var protocolComp = Component.compile(processed.protocol ?? "*", canonicalizeProtocol, "", "", false);
		var special = protocolMatchesSpecial(protocolComp);

		var usernameComp = Component.compile(processed.username ?? "*", canonicalizeUsername, "", "", false);
		var passwordComp = Component.compile(processed.password ?? "*", canonicalizePassword, "", "", false);

		var hostIsIpv6 = hostnamePatternIsIpv6(processed.hostname ?? "*");
		var hostnameComp = Component.compile(processed.hostname ?? "*", hostIsIpv6 ? canonicalizeIpv6Hostname : canonicalizeHostname, ".", ".", false);

		var portComp = Component.compile(processed.port ?? "*", (s) -> canonicalizePort(s, null), "", "", false);

		var pathnameComp = special
			? Component.compile(processed.pathname ?? "*", canonicalizePathname, "/", "/", ignoreCase)
			: Component.compile(processed.pathname ?? "*", canonicalizeOpaquePathname, "", "", ignoreCase);

		var searchComp = Component.compile(processed.search ?? "*", canonicalizeSearch, "", "", ignoreCase);
		var hashComp = Component.compile(processed.hash ?? "*", canonicalizeHash, "", "", ignoreCase);

		return new UrlPattern(protocolComp, usernameComp, passwordComp, hostnameComp, portComp, pathnameComp, searchComp, hashComp);
	}

	public function testString(input:String, ?baseURL:String):Bool
		return execString(input, baseURL) != null;

	public function testInit(init:UrlPatternInit):Bool
		return execInit(init) != null;

	function getComponent(name:String):Component {
		return switch name {
			case "protocol": protocolComp;
			case "username": usernameComp;
			case "password": passwordComp;
			case "hostname": hostnameComp;
			case "port": portComp;
			case "pathname": pathnameComp;
			case "search": searchComp;
			case "hash": hashComp;
			case _: throw new UrlPatternError("Invalid component name: '" + name + "'");
		};
	}

	public static function compareComponent(component:String, left:UrlPattern, right:UrlPattern):Int
		return Component.compare(left.getComponent(component), right.getComponent(component));

	public function generate(component:String, groups:Map<String, String>):String
		return getComponent(component).generate(groups);

	public function execString(input:String, ?baseURL:String):Null<UrlPatternResult> {
		var base:Null<Url> = null;
		if (baseURL != null) {
			base = Url.parse(baseURL);
			if (base == null) return null;
		}
		var u = Url.parse(input, base);
		if (u == null) return null;
		return matchComponents(u.scheme, u.username, u.password, u.host ?? "", u.port == null ? "" : Std.string(u.port), u.pathname(), u.query ?? "",
			u.fragment ?? "");
	}

	public function execInit(init:UrlPatternInit):Null<UrlPatternResult> {
		var processed:UrlPatternInit;
		try {
			processed = processInit(init, false);
		} catch (_:UrlPatternError) {
			return null;
		}
		var proto = processed.protocol ?? "";
		var port = processed.port ?? "";
		var defPort = defaultPortForProtocol(proto);
		if (defPort != null && port == Std.string(defPort)) port = "";
		return matchComponents(proto, processed.username ?? "", processed.password ?? "", processed.hostname ?? "", port, processed.pathname ?? "",
			processed.search ?? "", processed.hash ?? "");
	}

	function matchComponents(proto:String, user:String, pass:String, host:String, port:String, path:String, search:String,
			hash:String):Null<UrlPatternResult> {
		var rProto = protocolComp.exec(proto);
		if (rProto == null) return null;
		var rUser = usernameComp.exec(user);
		if (rUser == null) return null;
		var rPass = passwordComp.exec(pass);
		if (rPass == null) return null;
		var rHost = hostnameComp.exec(host);
		if (rHost == null) return null;
		var rPort = portComp.exec(port);
		if (rPort == null) return null;
		var rPath = pathnameComp.exec(path);
		if (rPath == null) return null;
		var rSearch = searchComp.exec(search);
		if (rSearch == null) return null;
		var rHash = hashComp.exec(hash);
		if (rHash == null) return null;
		return {
			protocol: rProto,
			username: rUser,
			password: rPass,
			hostname: rHost,
			port: rPort,
			pathname: rPath,
			search: rSearch,
			hash: rHash
		};
	}

	static function defaultPortForProtocol(proto:String):Null<Int>
		return Url.SPECIAL.get(proto.toLowerCase());

	static function protocolMatchesSpecial(comp:Component):Bool {
		for (s in ["http", "https", "ws", "wss", "ftp", "file"]) {
			if (comp.exec(s) != null) return true;
		}
		return false;
	}

	static function hostnamePatternIsIpv6(input:String):Bool {
		if (input.length < 2) return false;
		if (input.charCodeAt(0) == "[".code) return true;
		if (input.charCodeAt(0) == "{".code && input.charCodeAt(1) == "[".code) return true;
		if (input.charCodeAt(0) == "\\".code && input.charCodeAt(1) == "[".code) return true;
		return false;
	}

	static function escapePatternString(s:String):String {
		var b = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			switch c {
				case "+".code | "*".code | "?".code | ":".code | "{".code | "}".code | "(".code | ")".code | "\\".code:
					b.addChar("\\".code);
					b.addChar(c);
				case _:
					b.addChar(c);
			}
		}
		return b.toString();
	}

	static function processBaseValue(s:String, isPattern:Bool):String
		return isPattern ? escapePatternString(s) : s;

	static function stripTrailingColon(s:String):String
		return s.endsWith(":") ? s.substr(0, s.length - 1) : s;

	static function stripLeadingQuestion(s:String):String
		return s.startsWith("?") ? s.substr(1) : s;

	static function stripLeadingHash(s:String):String
		return s.startsWith("#") ? s.substr(1) : s;

	// WHATWG URLPattern §2.1: process a URLPatternInit
	static function processInit(init:UrlPatternInit, isPattern:Bool):UrlPatternInit {
		var res:UrlPatternInit = {};
		if (!isPattern) {
			res.protocol = "";
			res.username = "";
			res.password = "";
			res.hostname = "";
			res.port = "";
			res.pathname = "";
			res.search = "";
			res.hash = "";
		}

		var base:Null<Url> = null;
		if (init.baseURL != null) {
			base = Url.parse(init.baseURL);
			if (base == null) throw new UrlPatternError("Invalid baseURL: '" + init.baseURL + "'");
			var hasProto = init.protocol != null;
			var hasHost = init.hostname != null;
			var hasPort = init.port != null;
			var hasPath = init.pathname != null;
			var hasSearch = init.search != null;
			var hasHash = init.hash != null;
			var hasUser = init.username != null;
			var hasPass = init.password != null;

			if (!hasProto) res.protocol = processBaseValue(base.scheme, isPattern);
			if (!isPattern && !hasProto && !hasHost && !hasPort && !hasUser) res.username = processBaseValue(base.username, isPattern);
			if (!isPattern && !hasProto && !hasHost && !hasPort && !hasUser && !hasPass) res.password = processBaseValue(base.password, isPattern);
			if (!hasProto && !hasHost) res.hostname = processBaseValue(base.host ?? "", isPattern);
			if (!hasProto && !hasHost && !hasPort) res.port = base.port == null ? "" : Std.string(base.port);
			if (!hasProto && !hasHost && !hasPort && !hasPath) res.pathname = processBaseValue(base.pathname(), isPattern);
			if (!hasProto && !hasHost && !hasPort && !hasPath && !hasSearch) res.search = processBaseValue(base.query ?? "", isPattern);
			if (!hasProto && !hasHost && !hasPort && !hasPath && !hasSearch && !hasHash) res.hash = processBaseValue(base.fragment ?? "", isPattern);
		}

		if (init.protocol != null) res.protocol = isPattern ? stripTrailingColon(init.protocol) : canonicalizeProtocol(stripTrailingColon(init.protocol));
		if (init.username != null) res.username = isPattern ? init.username : canonicalizeUsername(init.username);
		if (init.password != null) res.password = isPattern ? init.password : canonicalizePassword(init.password);
		if (init.hostname != null) res.hostname = isPattern ? init.hostname : canonicalizeHostname(init.hostname);
		if (init.port != null) res.port = isPattern ? init.port : canonicalizePort(init.port, res.protocol);

		if (init.pathname != null) {
			var p = init.pathname;
			if (base != null && base.opaque == null && init.protocol == null && init.hostname == null && init.port == null) {
				var slashPrefix = p.startsWith("/") || (isPattern && (p.startsWith("\\/") || p.startsWith("{/")));
				if (!slashPrefix) {
					var basePath = processBaseValue(base.pathname(), isPattern);
					var lastSlash = basePath.lastIndexOf("/");
					var dir = lastSlash >= 0 ? basePath.substr(0, lastSlash + 1) : "/";
					p = dir + p;
				}
			}
			if (isPattern) res.pathname = p;
			else {
				var special = res.protocol == null || res.protocol == "" || Url.SPECIAL.exists(res.protocol.toLowerCase());
				res.pathname = special ? canonicalizePathname(p) : canonicalizeOpaquePathname(p);
			}
		}

		if (init.search != null) {
			var s = stripLeadingQuestion(init.search);
			res.search = isPattern ? s : canonicalizeSearch(s);
		}
		if (init.hash != null) {
			var h = stripLeadingHash(init.hash);
			res.hash = isPattern ? h : canonicalizeHash(h);
		}
		return res;
	}

	// ---- Component canonicalization callbacks ----

	static function canonicalizeProtocol(value:String):String {
		if (value == "") return "";
		var low = value.toLowerCase();
		if (!isAsciiAlpha(low.charCodeAt(0))) throw new UrlPatternError("Invalid protocol: '" + value + "'");
		for (i in 1...low.length) {
			var c = low.charCodeAt(i);
			if (!isAsciiAlpha(c) && !isAsciiDigit(c) && c != "+".code && c != "-".code && c != ".".code) throw new UrlPatternError("Invalid protocol: '" + value + "'");
		}
		return low;
	}

	static function canonicalizeUsername(value:String):String {
		if (value == "") return "";
		return Encode.utf8(value, Encode.USERINFO);
	}

	static function canonicalizePassword(value:String):String {
		if (value == "") return "";
		return Encode.utf8(value, Encode.USERINFO);
	}

	static function canonicalizeHostname(value:String):String {
		if (value == "") return "";
		var dummy = Url.parse("http://dummy.invalid/");
		if (dummy == null) return value;
		dummy.host = null;
		if (!dummy.set(value, Hostname) || dummy.host == null) throw new UrlPatternError("Invalid hostname: '" + value + "'");
		return dummy.host;
	}

	static function canonicalizeIpv6Hostname(value:String):String {
		var b = new StringBuf();
		for (i in 0...value.length) {
			var c = value.charCodeAt(i);
			if (c >= "0".code && c <= "9".code || c >= "a".code && c <= "f".code || c == "[".code || c == "]".code || c == ":".code) b.addChar(c);
			else if (c >= "A".code && c <= "F".code) b.addChar(c + 32);
			else throw new UrlPatternError("Invalid IPv6 hostname: '" + value + "'");
		}
		return b.toString();
	}

	static function canonicalizePort(value:String, protocol:Null<String>):String {
		if (value == "") return "";
		var dummy = Url.parse("http://dummy.invalid/");
		if (dummy == null) return value;
		dummy.scheme = (protocol != null && protocol != "") ? protocol.toLowerCase() : "dummy";
		dummy.port = null;
		if (!dummy.set(value, Port)) throw new UrlPatternError("Invalid port: '" + value + "'");
		return dummy.port == null ? "" : Std.string(dummy.port);
	}

	static function canonicalizePathname(value:String):String {
		if (value == "") return "";
		var leadingSlash = value.startsWith("/");
		var modified = leadingSlash ? value : "/-" + value;
		var dummy = Url.parse("http://dummy.invalid/");
		if (dummy == null) return value;
		dummy.path = [];
		dummy.set(modified, PathStart);
		var result = dummy.pathname();
		return leadingSlash ? result : result.substr(2);
	}

	static function canonicalizeOpaquePathname(value:String):String {
		if (value == "") return "";
		var dummy = Url.parse("dummy:x");
		if (dummy == null) return value;
		dummy.opaque = "";
		dummy.set(value, OpaquePath);
		return dummy.pathname();
	}

	static function canonicalizeSearch(value:String):String {
		if (value == "") return "";
		return Encode.utf8(value, Encode.QUERY);
	}

	static function canonicalizeHash(value:String):String {
		if (value == "") return "";
		return Encode.utf8(value, Encode.FRAGMENT);
	}

	static inline function isAsciiAlpha(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code;

	static inline function isAsciiDigit(c:Int):Bool
		return c >= "0".code && c <= "9".code;
}

// ---- Tokenizer (§3.2) ----

private enum abstract TokenKind(Int) {
	var Open = 0;
	var Close = 1;
	var Regexp = 2;
	var Name = 3;
	var Char = 4;
	var EscapedChar = 5;
	var OtherModifier = 6;
	var Asterisk = 7;
	var End = 8;
	var InvalidChar = 9;
}

@:structInit
private class Token {
	public final kind:TokenKind;
	public final index:Int;
	public final value:String;
}

private class Tokenizer {
	static function isIdentStart(cp:Int):Bool {
		if (cp >= "a".code && cp <= "z".code || cp >= "A".code && cp <= "Z".code || cp == "_".code || cp == "$".code) return true;
		if (cp < 0x80) return false;
		// Reject surrogates, C1 controls, whitespace/punctuation, emojis/symbols
		if (cp >= 0xD800 && cp <= 0xDFFF) return false;
		if (cp <= 0xA9 || cp == 0xAB || cp == 0xAC || cp == 0xAD || cp == 0xAE || cp == 0xAF) return false;
		if (cp >= 0xB0 && cp <= 0xB4 || cp >= 0xB6 && cp <= 0xB9 || cp >= 0xBB && cp <= 0xBF || cp == 0xD7 || cp == 0xF7) return false;
		if (cp >= 0x2000 && cp <= 0x2BFF) return cp == 0x2102 || cp == 0x2107 || (cp >= 0x210A && cp <= 0x2113) || cp == 0x2115 || (cp >= 0x2118 && cp <= 0x211D) || cp == 0x2124 || cp == 0x2126 || cp == 0x2128 || (cp >= 0x212A && cp <= 0x2139) || (cp >= 0x213C && cp <= 0x213F) || (cp >= 0x2145 && cp <= 0x2149) || cp == 0x214E || (cp >= 0x2160 && cp <= 0x2188);
		if (cp >= 0x1F000 && cp <= 0x1FFFF) return false;
		if (cp >= 0x2E00 && cp <= 0x2E7F) return false;
		if (cp >= 0x3000 && cp <= 0x3004) return false;
		if (cp >= 0xFE00 && cp <= 0xFEFF) return false;
		if (cp >= 0xFFF0 && cp <= 0xFFFF) return false;
		return true;
	}

	public static function isIdentPart(cp:Int):Bool {
		if (isIdentStart(cp)) return true;
		if (cp >= "0".code && cp <= "9".code) return true;
		if (cp == 0x200C || cp == 0x200D) return true;
		if (cp >= 0x0300 && cp <= 0x036F) return true;
		return false;
	}

	static function readCp(s:String, i:Int, n:Int):{cp:Int, len:Int} {
		var c = StringTools.fastCodeAt(s, i);
		if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n) {
			var lo = StringTools.fastCodeAt(s, i + 1);
			if (lo >= 0xDC00 && lo <= 0xDFFF) return {cp: 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00), len: 2};
		}
		return {cp: c, len: 1};
	}

	public static function tokenize(input:String, strict:Bool):Array<Token> {
		var tokens:Array<Token> = [];
		var i = 0, n = input.length;
		inline function failOrInvalid(idx:Int, ch:String, msg:String) {
			if (strict) throw new UrlPatternError(msg);
			tokens.push({kind: InvalidChar, index: idx, value: ch});
		}
		while (i < n) {
			var c = StringTools.fastCodeAt(input, i);
			if (c == "*".code) {
				tokens.push({kind: Asterisk, index: i, value: "*"});
				i++;
			} else if (c == "+".code || c == "?".code) {
				tokens.push({kind: OtherModifier, index: i, value: String.fromCharCode(c)});
				i++;
			} else if (c == "\\".code) {
				if (i == n - 1) {
					failOrInvalid(i, "\\", "Trailing escape character in pattern");
					i++;
				} else {
					var nextCp = readCp(input, i + 1, n);
					var escaped = input.substr(i + 1, nextCp.len);
					tokens.push({kind: EscapedChar, index: i, value: escaped});
					i += 1 + nextCp.len;
				}
			} else if (c == "{".code) {
				tokens.push({kind: Open, index: i, value: "{"});
				i++;
			} else if (c == "}".code) {
				tokens.push({kind: Close, index: i, value: "}"});
				i++;
			} else if (c == ":".code) {
				var start = i;
				var j = i + 1;
				if (j < n) {
					var first = readCp(input, j, n);
					if (isIdentStart(first.cp)) {
						j += first.len;
						while (j < n) {
							var next = readCp(input, j, n);
							if (!isIdentPart(next.cp)) break;
							j += next.len;
						}
						tokens.push({kind: Name, index: start, value: input.substring(start + 1, j)});
						i = j;
					} else {
						failOrInvalid(start, ":", "Invalid named group in pattern");
						i++;
					}
				} else {
					failOrInvalid(start, ":", "Invalid named group in pattern");
					i++;
				}
			} else if (c == "(".code) {
				var start = i;
				var depth = 1;
				var j = i + 1;
				var err = false;
				var latin1 = true;
				while (j < n) {
					var ch = StringTools.fastCodeAt(input, j);
					if (ch > 0x7F) {
						latin1 = false;
						err = true;
						break;
					}
					if (j == i + 1 && ch == "?".code) {
						err = true;
						break;
					}
					if (ch == "\\".code) {
						if (j == n - 1) {
							err = true;
							break;
						}
						if (StringTools.fastCodeAt(input, j + 1) > 0x7F) {
							latin1 = false;
							err = true;
							break;
						}
						j += 2;
						continue;
					}
					if (ch == ")".code) {
						depth--;
						if (depth == 0) {
							j++;
							break;
						}
					} else if (ch == "(".code) {
						depth++;
						if (j + 1 >= n || StringTools.fastCodeAt(input, j + 1) != "?".code) {
							err = true;
							break;
						}
					}
					j++;
				}
				if (err || depth != 0 || j - start <= 2) {
					failOrInvalid(start, "(", !latin1 ? "Non-ASCII character in regexp group" : "Invalid regexp group in pattern");
					i++;
				} else {
					tokens.push({kind: Regexp, index: start, value: input.substring(start + 1, j - 1)});
					i = j;
				}
			} else {
				tokens.push({kind: Char, index: i, value: input.charAt(i)});
				i++;
			}
		}
		tokens.push({kind: End, index: n, value: ""});
		return tokens;
	}
}

// ---- Constructor String Parser (§2.2) ----

private enum abstract CState(Int) {
	var Init = 0;
	var Protocol = 1;
	var Authority = 2;
	var Username = 3;
	var Password = 4;
	var Hostname = 5;
	var Port = 6;
	var Pathname = 7;
	var Search = 8;
	var Hash = 9;
	var Done = 10;
}

private class ConstructorParser {
	public static function parse(input:String, baseURL:Null<String>):UrlPatternInit {
		var tokens = Tokenizer.tokenize(input, false);
		var result:UrlPatternInit = {};
		var state = CState.Init;
		var tokenIndex = 0;
		var componentStart = 0;
		var tokenIncrement = 1;
		var groupDepth = 0;
		var ipv6Depth = 0;
		var protocolMatchesSpecial = false;

		inline function tok(idx:Int):Token
			return idx < tokens.length ? tokens[idx] : tokens[tokens.length - 1];

		function isNonSpecialChar(idx:Int, ch:String):Bool {
			var t = tok(idx);
			if (t.value != ch) return false;
			return t.kind == Char || t.kind == EscapedChar || t.kind == InvalidChar;
		}

		inline function isProtocolSuffix():Bool
			return isNonSpecialChar(tokenIndex, ":");

		inline function nextIsAuthoritySlashes():Bool
			return isNonSpecialChar(tokenIndex + 1, "/") && isNonSpecialChar(tokenIndex + 2, "/");

		inline function isIdentityTerminator():Bool
			return isNonSpecialChar(tokenIndex, "@");

		inline function isPathnameStart():Bool
			return isNonSpecialChar(tokenIndex, "/");

		function isSearchPrefix():Bool {
			if (isNonSpecialChar(tokenIndex, "?")) return true;
			if (tok(tokenIndex).value != "?") return false;
			var prevIdx = tokenIndex - 1;
			if (prevIdx < 0) return true;
			var prev = tok(prevIdx);
			if (prev.kind == Name || prev.kind == Regexp || prev.kind == Close || prev.kind == Asterisk) return false;
			return true;
		}

		inline function isHashPrefix():Bool
			return isNonSpecialChar(tokenIndex, "#");

		inline function isPasswordPrefix():Bool
			return isNonSpecialChar(tokenIndex, ":");

		inline function isPortPrefix():Bool
			return isNonSpecialChar(tokenIndex, ":");

		inline function isGroupOpen():Bool
			return tok(tokenIndex).kind == Open;

		inline function isGroupClose():Bool
			return tok(tokenIndex).kind == Close;

		inline function isIpv6Open():Bool
			return isNonSpecialChar(tokenIndex, "[");

		inline function isIpv6Close():Bool
			return isNonSpecialChar(tokenIndex, "]");

		function makeComponentString():String {
			var start = tok(componentStart).index;
			var end = tok(tokenIndex).index;
			return input.substring(start, end);
		}

		function rewind() {
			tokenIndex = componentStart;
			tokenIncrement = 0;
		}

		function rewindAndSetState(s:CState) {
			rewind();
			state = s;
		}

		function computeProtocolMatchesSpecial():Bool {
			var protoStr = makeComponentString();
			var comp = Component.compile(protoStr, s -> s.toLowerCase(), "", "", false);
			for (s in ["http", "https", "ws", "wss", "ftp", "file"]) if (comp.exec(s) != null) return true;
			return false;
		}

		function changeState(newState:CState, skip:Int) {
			switch state {
				case Protocol:
					result.protocol = makeComponentString();
				case Username:
					result.username = makeComponentString();
				case Password:
					result.password = makeComponentString();
				case Hostname:
					result.hostname = makeComponentString();
				case Port:
					result.port = makeComponentString();
				case Pathname:
					result.pathname = makeComponentString();
				case Search:
					result.search = makeComponentString();
				case Hash:
					result.hash = makeComponentString();
				case _:
			}
			if (state != Init && newState != Done) {
				if ((state == Protocol || state == Authority || state == Username || state == Password)
					&& (newState == Port || newState == Pathname || newState == Search || newState == Hash)) {
					if (result.hostname == null) result.hostname = "";
				}
				if ((state == Protocol || state == Authority || state == Username || state == Password || state == Hostname)
					&& (newState == Pathname || newState == Search || newState == Hash)) {
					if (result.port == null) result.port = "";
				}
				if ((state == Protocol || state == Authority || state == Username || state == Password || state == Hostname || state == Port)
					&& (newState == Search || newState == Hash)) {
					if (result.pathname == null) result.pathname = protocolMatchesSpecial ? "/" : "";
				}
				if ((state == Protocol || state == Authority || state == Username || state == Password || state == Hostname || state == Port
					|| state == Pathname) && newState == Hash) {
					if (result.search == null) result.search = "";
				}
			} else if (newState == Done) {
				if (state == Protocol || state == Authority || state == Username || state == Password) {
					if (result.hostname == null) result.hostname = "";
					if (result.port == null) result.port = "";
				} else if (state == Hostname) {
					if (result.port == null) result.port = "";
				}
			}
			state = newState;
			tokenIndex += skip;
			componentStart = tokenIndex;
			tokenIncrement = 0;
		}

		while (tokenIndex < tokens.length) {
			tokenIncrement = 1;
			if (tok(tokenIndex).kind == End) {
				if (state == Init) {
					rewind();
					if (isHashPrefix()) changeState(Hash, 1);
					else if (isSearchPrefix()) changeState(Search, 1);
					else changeState(Pathname, 0);
					continue;
				}
				if (state == Authority) {
					rewindAndSetState(Hostname);
					continue;
				}
				changeState(Done, 0);
				break;
			}
			if (isGroupOpen()) {
				groupDepth++;
				tokenIndex += tokenIncrement;
				continue;
			}
			if (groupDepth > 0) {
				if (isGroupClose()) groupDepth--;
				else {
					tokenIndex += tokenIncrement;
					continue;
				}
			}
			switch state {
				case Init:
					if (isProtocolSuffix()) rewindAndSetState(Protocol);
				case Protocol:
					if (isProtocolSuffix()) {
						protocolMatchesSpecial = computeProtocolMatchesSpecial();
						var next = Pathname;
						var skip = 1;
						if (nextIsAuthoritySlashes()) {
							next = Authority;
							skip = 3;
						} else if (protocolMatchesSpecial) {
							next = Authority;
						}
						changeState(next, skip);
					}
				case Authority:
					if (isIdentityTerminator()) rewindAndSetState(Username);
					else if (isPathnameStart() || isSearchPrefix() || isHashPrefix()) rewindAndSetState(Hostname);
				case Username:
					if (isPasswordPrefix()) changeState(Password, 1);
					else if (isIdentityTerminator()) changeState(Hostname, 1);
				case Password:
					if (isIdentityTerminator()) changeState(Hostname, 1);
				case Hostname:
					if (isIpv6Open()) ipv6Depth++;
					else if (isIpv6Close()) ipv6Depth--;
					else if (isPortPrefix() && ipv6Depth == 0) changeState(Port, 1);
					else if (isPathnameStart()) changeState(Pathname, 0);
					else if (isSearchPrefix()) changeState(Search, 1);
					else if (isHashPrefix()) changeState(Hash, 1);
				case Port:
					if (isPathnameStart()) changeState(Pathname, 0);
					else if (isSearchPrefix()) changeState(Search, 1);
					else if (isHashPrefix()) changeState(Hash, 1);
				case Pathname:
					if (isSearchPrefix()) changeState(Search, 1);
					else if (isHashPrefix()) changeState(Hash, 1);
				case Search:
					if (isHashPrefix()) changeState(Hash, 1);
				case Hash:
				case Done:
					break;
			}
			tokenIndex += tokenIncrement;
		}

		// Relative constructor string without protocol requires baseURL
		if (result.protocol == null && baseURL == null) {
			throw new UrlPatternError("Relative URLPattern constructor string requires a baseURL");
		}
		return result;
	}
}

// ---- Pattern Parts & Component Compiler (§3.3 - §3.5) ----

private enum abstract PartKind(Int) {
	var FixedText = 0;
	var Regexp = 1;
	var SegmentWildcard = 2;
	var FullWildcard = 3;
}

private enum abstract Modifier(Int) {
	var None = 0;
	var Optional = 1;
	var ZeroOrMore = 2;
	var OneOrMore = 3;
}

@:structInit
private class Part {
	public final kind:PartKind;
	public final value:String;
	public final modifier:Modifier;
	public final name:String;
	public final prefix:String;
	public final suffix:String;
}

private class Component {
	public final patternString:String;
	public final hasRegExpGroups:Bool;
	public final parts:Array<Part>;
	final encode:String->String;
	final delimiter:String;
	final groupNames:Array<String>;
	final matcher:MiniRegex;

	function new(patternString:String, hasRegExpGroups:Bool, parts:Array<Part>, encode:String->String, delimiter:String, groupNames:Array<String>, matcher:MiniRegex) {
		this.patternString = patternString;
		this.hasRegExpGroups = hasRegExpGroups;
		this.parts = parts;
		this.encode = encode;
		this.delimiter = delimiter;
		this.groupNames = groupNames;
		this.matcher = matcher;
	}

	public function generate(groups:Map<String, String>):String {
		var out = new StringBuf();
		for (p in parts) {
			if (p.modifier != None) throw new UrlPatternError("Cannot generate pattern with modifiers");
			switch p.kind {
				case FixedText:
					out.add(p.value);
				case SegmentWildcard:
					var customName = p.name.length > 0 && !(p.name.charCodeAt(0) >= "0".code && p.name.charCodeAt(0) <= "9".code);
					if (!customName) throw new UrlPatternError("Cannot generate unnamed group");
					if (!groups.exists(p.name)) throw new UrlPatternError("Missing group '" + p.name + "'");
					var raw = groups.get(p.name);
					var encoded = encode(raw);
					if (encoded.length == 0) throw new UrlPatternError("Empty value for group '" + p.name + "'");
					if (delimiter != "" && encoded.indexOf(delimiter) >= 0) throw new UrlPatternError("Group value contains delimiter");
					out.add(p.prefix);
					out.add(encoded);
					out.add(p.suffix);
				case Regexp | FullWildcard:
					throw new UrlPatternError("Cannot generate regexp or wildcard group");
			}
		}
		var result = out.toString();
		if (exec(result) == null) throw new UrlPatternError("Generated string does not match component pattern");
		return result;
	}

	static inline function kindRank(k:PartKind):Int
		return switch k {
			case FixedText: 3;
			case Regexp: 2;
			case SegmentWildcard: 1;
			case FullWildcard: 0;
		};

	static inline function modRank(m:Modifier):Int
		return switch m {
			case None: 3;
			case OneOrMore: 2;
			case Optional: 1;
			case ZeroOrMore: 0;
		};

	static function cmpStr(a:String, b:String):Int
		return a < b ? -1 : a > b ? 1 : 0;

	public static function compare(a:Component, b:Component):Int {
		var n = a.parts.length < b.parts.length ? a.parts.length : b.parts.length;
		for (i in 0...n) {
			var pa = a.parts[i], pb = b.parts[i];
			var kr = kindRank(pa.kind) - kindRank(pb.kind);
			if (kr != 0) return kr > 0 ? 1 : -1;
			var mr = modRank(pa.modifier) - modRank(pb.modifier);
			if (mr != 0) return mr > 0 ? 1 : -1;
			var pr = cmpStr(pa.prefix, pb.prefix);
			if (pr != 0) return pr;
			var vr = cmpStr(pa.value, pb.value);
			if (vr != 0) return vr;
			var sr = cmpStr(pa.suffix, pb.suffix);
			if (sr != 0) return sr;
		}
		if (a.parts.length != b.parts.length) return a.parts.length > b.parts.length ? 1 : -1;
		return 0;
	}

	public function exec(input:String):Null<UrlPatternComponentResult> {
		var caps = matcher.match(input);
		if (caps == null) return null;
		var groups = new Map<String, Null<String>>();
		for (i in 0...groupNames.length) {
			groups.set(groupNames[i], i < caps.length ? caps[i] : null);
		}
		return {input: input, groups: groups, groupOrder: groupNames};
	}

	static function escapeRegex(s:String):String {
		var b = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			switch c {
				case ".".code | "+".code | "*".code | "?".code | "^".code | "$".code | "{".code | "}".code | "(".code | ")".code | "[".code | "]".code
					| "|".code | "/".code | "\\".code:
					b.addChar("\\".code);
					b.addChar(c);
				case _:
					b.addChar(c);
			}
		}
		return b.toString();
	}

	static function escapePattern(s:String):String {
		var b = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			switch c {
				case "+".code | "*".code | "?".code | ":".code | "{".code | "}".code | "(".code | ")".code | "\\".code:
					b.addChar("\\".code);
					b.addChar(c);
				case _:
					b.addChar(c);
			}
		}
		return b.toString();
	}

	static function modStr(m:Modifier):String
		return switch m {
			case None: "";
			case Optional: "?";
			case ZeroOrMore: "*";
			case OneOrMore: "+";
		};

	public static function compile(input:String, encode:String->String, delimiter:String, prefix:String, ignoreCase:Bool):Component {
		var parts = parseParts(input, encode, delimiter, prefix);
		var segWildcard = delimiter != "" ? "[^" + escapeRegex(delimiter) + "]+?" : ".+?";
		var rx = new StringBuf();
		rx.add("^");
		var names:Array<String> = [];
		var hasRx = false;

		for (p in parts) {
			if (p.kind == FixedText) {
				if (p.modifier == None) rx.add(escapeRegex(p.value));
				else {
					rx.add("(?:");
					rx.add(escapeRegex(p.value));
					rx.add(")");
					rx.add(modStr(p.modifier));
				}
				continue;
			}
			if (p.kind == Regexp) hasRx = true;
			names.push(p.name);
			var rv = switch p.kind {
				case SegmentWildcard: segWildcard;
				case FullWildcard: ".*";
				case _: p.value;
			};
			if (p.prefix == "" && p.suffix == "") {
				if (p.modifier == None || p.modifier == Optional) {
					rx.add("(");
					rx.add(rv);
					rx.add(")");
					rx.add(modStr(p.modifier));
				} else {
					rx.add("((?:");
					rx.add(rv);
					rx.add(")");
					rx.add(modStr(p.modifier));
					rx.add(")");
				}
			} else {
				if (p.modifier == None || p.modifier == Optional) {
					rx.add("(?:");
					rx.add(escapeRegex(p.prefix));
					rx.add("(");
					rx.add(rv);
					rx.add(")");
					rx.add(escapeRegex(p.suffix));
					rx.add(")");
					rx.add(modStr(p.modifier));
				} else {
					rx.add("(?:");
					rx.add(escapeRegex(p.prefix));
					rx.add("((?:");
					rx.add(rv);
					rx.add(")(?:");
					rx.add(escapeRegex(p.suffix));
					rx.add(escapeRegex(p.prefix));
					rx.add("(?:");
					rx.add(rv);
					rx.add("))*)");
					rx.add(escapeRegex(p.suffix));
					rx.add(")");
					if (p.modifier == ZeroOrMore) rx.add("?");
				}
			}
		}
		rx.add("$");

		var matcher = MiniRegex.compile(rx.toString(), ignoreCase);
		var patStr = generatePatternString(parts, prefix);
		return new Component(patStr, hasRx, parts, encode, delimiter, names, matcher);
	}

	// WHATWG URLPattern §3.3: parse a pattern string
	static function parseParts(input:String, encode:String->String, delimiter:String, prefix:String):Array<Part> {
		var tokens = Tokenizer.tokenize(input, true);
		var parts:Array<Part> = [];
		var pending = new StringBuf();
		var idx = 0;
		var nextNumeric = 0;
		var seenNames = new Map<String, Bool>();
		var segWildcard = delimiter != "" ? "[^" + escapeRegex(delimiter) + "]+?" : ".+?";

		function consume(kind:TokenKind):Null<Token> {
			if (idx < tokens.length && tokens[idx].kind == kind) return tokens[idx++];
			return null;
		}

		function consumeModifier():Modifier {
			var t = consume(OtherModifier);
			if (t != null) return t.value == "?" ? Optional : OneOrMore;
			if (consume(Asterisk) != null) return ZeroOrMore;
			return None;
		}

		function consumeText():String {
			var b = new StringBuf();
			while (idx < tokens.length) {
				var t = tokens[idx];
				if (t.kind == Char || t.kind == EscapedChar) {
					b.add(t.value);
					idx++;
				} else break;
			}
			return b.toString();
		}

		function flushPending() {
			var s = pending.toString();
			if (s.length == 0) return;
			pending = new StringBuf();
			parts.push({
				kind: FixedText,
				value: encode(s),
				modifier: None,
				name: "",
				prefix: "",
				suffix: ""
			});
		}

		function addPart(pfx:String, nameTok:Null<Token>, rxOrWild:Null<Token>, sfx:String, mod:Modifier) {
			if (nameTok == null && rxOrWild == null) {
				if (pfx.length > 0) {
					if (mod == None) pending.add(pfx);
					else {
						flushPending();
						parts.push({
							kind: FixedText,
							value: encode(pfx),
							modifier: mod,
							name: "",
							prefix: "",
							suffix: ""
						});
					}
				}
				return;
			}
			flushPending();
			var name = "";
			if (nameTok != null) name = nameTok.value;
			else if (rxOrWild != null) name = Std.string(nextNumeric++);
			if (seenNames.exists(name)) throw new UrlPatternError("Duplicate group name '" + name + "' in pattern");
			seenNames.set(name, true);

			var kind = SegmentWildcard;
			var value = "";
			if (rxOrWild == null) {
				kind = SegmentWildcard;
			} else if (rxOrWild.kind == Asterisk) {
				kind = FullWildcard;
			} else {
				var rv = rxOrWild.value;
				if (rv == segWildcard) kind = SegmentWildcard;
				else if (rv == ".*") kind = FullWildcard;
				else {
					kind = Regexp;
					value = rv;
				}
			}
			parts.push({
				kind: kind,
				value: value,
				modifier: mod,
				name: name,
				prefix: encode(pfx),
				suffix: encode(sfx)
			});
		}

		while (idx < tokens.length) {
			var charTok = consume(Char);
			var nameTok = consume(Name);
			var rxOrWild = consume(Regexp);
			if (rxOrWild == null && nameTok == null) rxOrWild = consume(Asterisk);

			if (nameTok != null || rxOrWild != null) {
				var pfx = "";
				if (charTok != null) {
					if (prefix != "" && charTok.value == prefix) pfx = charTok.value;
					else pending.add(charTok.value);
				}
				flushPending();
				var mod = consumeModifier();
				addPart(pfx, nameTok, rxOrWild, "", mod);
				continue;
			}

			var fixedTok = charTok != null ? charTok : consume(EscapedChar);
			if (fixedTok != null) {
				pending.add(fixedTok.value);
				continue;
			}

			var openTok = consume(Open);
			if (openTok != null) {
				var pfx = consumeText();
				var gName = consume(Name);
				var gRx = consume(Regexp);
				if (gRx == null && gName == null) gRx = consume(Asterisk);
				var sfx = consumeText();
				if (consume(Close) == null) throw new UrlPatternError("Unclosed '{' group in pattern");
				var mod = consumeModifier();
				addPart(pfx, gName, gRx, sfx, mod);
				continue;
			}

			if (consume(End) != null) break;
			throw new UrlPatternError("Unexpected token '" + tokens[idx].value + "' in pattern");
		}
		flushPending();
		return parts;
	}

	// WHATWG URLPattern §3.4: generate a pattern string
	static function generatePatternString(parts:Array<Part>, defaultPrefix:String):String {
		var b = new StringBuf();
		for (i in 0...parts.length) {
			var p = parts[i];
			var prev = i > 0 ? parts[i - 1] : null;
			var next = i + 1 < parts.length ? parts[i + 1] : null;
			if (p.kind == FixedText) {
				if (p.modifier == None) b.add(escapePattern(p.value));
				else {
					b.add("{");
					b.add(escapePattern(p.value));
					b.add("}");
					b.add(modStr(p.modifier));
				}
				continue;
			}
			var customName = p.name.length > 0 && !(p.name.charCodeAt(0) >= "0".code && p.name.charCodeAt(0) <= "9".code);
			var needsGrouping = p.suffix != "" || (p.prefix != "" && p.prefix != defaultPrefix);
			if (!needsGrouping && customName && p.kind == SegmentWildcard && p.modifier == None && next != null) {
				if (next.kind == FixedText && next.value.length > 0) {
					var c = next.value.charCodeAt(0);
					if (Tokenizer.isIdentPart(c)) needsGrouping = true;
				} else if (next.kind != FixedText && next.prefix == "" && next.suffix == "") {
					var nextCustom = next.name.length > 0 && !(next.name.charCodeAt(0) >= "0".code && next.name.charCodeAt(0) <= "9".code);
					if (!nextCustom) needsGrouping = true;
				}
			}
			if (!needsGrouping && p.prefix == "" && prev != null && prev.kind == FixedText && defaultPrefix != "" && prev.value.endsWith(defaultPrefix)) {
				needsGrouping = true;
			}
			if (needsGrouping) b.add("{");
			b.add(escapePattern(p.prefix));
			if (customName) {
				b.add(":");
				b.add(p.name);
			}
			switch p.kind {
				case Regexp:
					b.add("(");
					b.add(p.value);
					b.add(")");
				case SegmentWildcard:
					if (!customName) b.add(defaultPrefix != "" ? "([^" + escapeRegex(defaultPrefix) + "]+?)" : "(.+?)");
				case FullWildcard:
					if (!customName && (prev == null || prev.kind == FixedText || prev.modifier != None || needsGrouping || p.prefix != "")) b.add("*");
					else b.add("(.*)");
				case FixedText:
			}
			if (p.kind == SegmentWildcard && customName && p.suffix != "") {
				var first = p.suffix.charCodeAt(0);
				if (Tokenizer.isIdentPart(first)) {
					b.add("\\");
					b.add(p.suffix.charAt(0));
					b.add(escapePattern(p.suffix.substr(1)));
				} else {
					b.add(escapePattern(p.suffix));
				}
			} else {
				b.add(escapePattern(p.suffix));
			}
			if (needsGrouping) b.add("}");
			b.add(modStr(p.modifier));
		}
		return b.toString();
	}
}

// ---- Compact Pure-Haxe ECMAScript Backtracking Regex Engine ----

private enum RxOp {
	RChar(c:Int);
	RAny;
	RClass(ranges:Array<Int>, negated:Bool);
	RStart;
	REnd;
	RBoundary(negated:Bool);
	RGroup(index:Int, node:RxOp);
	RLook(negated:Bool, node:RxOp);
	RRepeat(node:RxOp, min:Int, max:Int, greedy:Bool, firstCap:Int, lastCap:Int);
	RSeq(items:Array<RxOp>);
	RAlt(options:Array<RxOp>);
}

private class MiniRegex {
	final root:RxOp;
	final numGroups:Int;
	final ignoreCase:Bool;

	function new(root:RxOp, numGroups:Int, ignoreCase:Bool) {
		this.root = root;
		this.numGroups = numGroups;
		this.ignoreCase = ignoreCase;
	}

	public static function compile(source:String, ignoreCase:Bool):MiniRegex {
		var p = new RxParser(source);
		var root = p.parse();
		return new MiniRegex(root, p.groups, ignoreCase);
	}

	public function match(input:String):Null<Array<Null<String>>> {
		var cps = Encode.codePoints(input);
		var starts:Array<Int> = [for (_ in 0...numGroups) -1];
		var ends:Array<Int> = [for (_ in 0...numGroups) -1];
		var endPos = execNode(root, cps, 0, starts, ends, (pos) -> pos);
		if (endPos < 0) return null;
		var out:Array<Null<String>> = [];
		for (g in 0...numGroups) {
			if (starts[g] < 0 || ends[g] < 0) out.push(null);
			else out.push(Encode.fromCodePoints(cps.slice(starts[g], ends[g])));
		}
		return out;
	}

	static inline function fold(c:Int, ic:Bool):Int
		return ic && c >= "A".code && c <= "Z".code ? c + 32 : c;

	static inline function isWord(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c >= "0".code && c <= "9".code || c == "_".code;

	static inline function isLineTerm(c:Int):Bool
		return c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029;

	function inClass(c:Int, ranges:Array<Int>, negated:Bool):Bool {
		var fc = fold(c, ignoreCase);
		var hit = false;
		var i = 0;
		while (i < ranges.length) {
			var lo = ranges[i], hi = ranges[i + 1];
			if (ignoreCase) {
				if (fc >= lo && fc <= hi) {
					hit = true;
					break;
				}
				// Check uppercase range fold
				if (fc >= "a".code && fc <= "z".code) {
					var up = fc - 32;
					if (up >= lo && up <= hi) {
						hit = true;
						break;
					}
				}
			} else if (c >= lo && c <= hi) {
				hit = true;
				break;
			}
			i += 2;
		}
		return negated ? !hit : hit;
	}

	function execNode(node:RxOp, cps:Array<Int>, pos:Int, starts:Array<Int>, ends:Array<Int>, cont:Int->Int):Int {
		switch node {
			case RChar(ch):
				if (pos < cps.length && fold(cps[pos], ignoreCase) == fold(ch, ignoreCase)) return cont(pos + 1);
				return -1;
			case RAny:
				if (pos < cps.length && !isLineTerm(cps[pos])) return cont(pos + 1);
				return -1;
			case RClass(ranges, neg):
				if (pos < cps.length && inClass(cps[pos], ranges, neg)) return cont(pos + 1);
				return -1;
			case RStart:
				return pos == 0 ? cont(pos) : -1;
			case REnd:
				return pos == cps.length ? cont(pos) : -1;
			case RBoundary(neg):
				var a = pos > 0 && isWord(cps[pos - 1]);
				var b = pos < cps.length && isWord(cps[pos]);
				return (a != b) != neg ? cont(pos) : -1;
			case RGroup(index, inner):
				var oldS = starts[index], oldE = ends[index];
				starts[index] = pos;
				var r = execNode(inner, cps, pos, starts, ends, (p2) -> {
					ends[index] = p2;
					return cont(p2);
				});
				if (r >= 0) return r;
				starts[index] = oldS;
				ends[index] = oldE;
				return -1;
			case RLook(neg, inner):
				var savedS = starts.copy(), savedE = ends.copy();
				var matched = execNode(inner, cps, pos, starts, ends, (p2) -> p2) >= 0;
				if (neg) {
					for (i in 0...starts.length) {
						starts[i] = savedS[i];
						ends[i] = savedE[i];
					}
					return !matched ? cont(pos) : -1;
				} else {
					if (!matched) {
						for (i in 0...starts.length) {
							starts[i] = savedS[i];
							ends[i] = savedE[i];
						}
						return -1;
					}
					var r = cont(pos);
					if (r >= 0) return r;
					for (i in 0...starts.length) {
						starts[i] = savedS[i];
						ends[i] = savedE[i];
					}
					return -1;
				}
			case RSeq(items):
				return execSeq(items, 0, cps, pos, starts, ends, cont);
			case RAlt(options):
				for (opt in options) {
					var savedS = starts.copy(), savedE = ends.copy();
					var r = execNode(opt, cps, pos, starts, ends, cont);
					if (r >= 0) return r;
					for (i in 0...starts.length) {
						starts[i] = savedS[i];
						ends[i] = savedE[i];
					}
				}
				return -1;
			case RRepeat(inner, min, max, greedy, firstCap, lastCap):
				return execRepeat(inner, min, max, greedy, firstCap, lastCap, 0, cps, pos, starts, ends, cont);
		}
	}

	function execSeq(items:Array<RxOp>, idx:Int, cps:Array<Int>, pos:Int, starts:Array<Int>, ends:Array<Int>, cont:Int->Int):Int {
		if (idx >= items.length) return cont(pos);
		return execNode(items[idx], cps, pos, starts, ends, (p2) -> execSeq(items, idx + 1, cps, p2, starts, ends, cont));
	}

	function execRepeat(inner:RxOp, min:Int, max:Int, greedy:Bool, firstCap:Int, lastCap:Int, count:Int, cps:Array<Int>, pos:Int, starts:Array<Int>,
			ends:Array<Int>, cont:Int->Int):Int {
		if (count < min) {
			var savedS = starts.copy(), savedE = ends.copy();
			for (g in firstCap...lastCap) {
				starts[g] = -1;
				ends[g] = -1;
			}
			var r = execNode(inner, cps, pos, starts, ends, (p2) -> execRepeat(inner, min, max, greedy, firstCap, lastCap, count + 1, cps, p2, starts, ends, cont));
			if (r >= 0) return r;
			for (i in 0...starts.length) {
				starts[i] = savedS[i];
				ends[i] = savedE[i];
			}
			return -1;
		}
		if (max >= 0 && count >= max) return cont(pos);

		if (greedy) {
			var savedS = starts.copy(), savedE = ends.copy();
			for (g in firstCap...lastCap) {
				starts[g] = -1;
				ends[g] = -1;
			}
			var r = execNode(inner, cps, pos, starts, ends, (p2) -> {
				// Prevent infinite zero-width loop once count >= min
				if (p2 == pos) return -1;
				return execRepeat(inner, min, max, greedy, firstCap, lastCap, count + 1, cps, p2, starts, ends, cont);
			});
			if (r >= 0) return r;
			for (i in 0...starts.length) {
				starts[i] = savedS[i];
				ends[i] = savedE[i];
			}
			return cont(pos);
		} else {
			var savedS = starts.copy(), savedE = ends.copy();
			var r = cont(pos);
			if (r >= 0) return r;
			for (i in 0...starts.length) {
				starts[i] = savedS[i];
				ends[i] = savedE[i];
			}
			for (g in firstCap...lastCap) {
				starts[g] = -1;
				ends[g] = -1;
			}
			r = execNode(inner, cps, pos, starts, ends, (p2) -> {
				if (p2 == pos) return -1;
				return execRepeat(inner, min, max, greedy, firstCap, lastCap, count + 1, cps, p2, starts, ends, cont);
			});
			if (r >= 0) return r;
			for (i in 0...starts.length) {
				starts[i] = savedS[i];
				ends[i] = savedE[i];
			}
			return -1;
		}
	}
}

private class RxParser {
	final src:Array<Int>;
	var pos = 0;
	public var groups = 0;

	public function new(s:String)
		src = Encode.codePoints(s);

	inline function peek():Int
		return pos < src.length ? src[pos] : -1;

	inline function next():Int
		return pos < src.length ? src[pos++] : -1;

	public function parse():RxOp {
		var node = parseAlt();
		if (pos < src.length) throw new UrlPatternError("Unexpected ')' in pattern regexp");
		return node;
	}

	function parseAlt():RxOp {
		var opts = [parseSeq()];
		while (peek() == "|".code) {
			pos++;
			opts.push(parseSeq());
		}
		return opts.length == 1 ? opts[0] : RAlt(opts);
	}

	function parseSeq():RxOp {
		var items:Array<RxOp> = [];
		while (pos < src.length) {
			var c = peek();
			if (c == "|".code || c == ")".code) break;
			var gBefore = groups;
			var atom = parseAtom();
			var gAfter = groups;
			var q = parseQuantifier();
			if (q != null) atom = RRepeat(atom, q.min, q.max, q.greedy, gBefore, gAfter);
			items.push(atom);
		}
		return items.length == 1 ? items[0] : RSeq(items);
	}

	function parseQuantifier():Null<{min:Int, max:Int, greedy:Bool}> {
		var c = peek();
		var min = 0, max = -1;
		if (c == "*".code) {
			pos++;
			min = 0;
			max = -1;
		} else if (c == "+".code) {
			pos++;
			min = 1;
			max = -1;
		} else if (c == "?".code) {
			pos++;
			min = 0;
			max = 1;
		} else if (c == "{".code) {
			var save = pos;
			pos++;
			var a = readDigits();
			if (a < 0) {
				pos = save;
				return null;
			}
			min = a;
			max = a;
			if (peek() == ",".code) {
				pos++;
				if (peek() == "}".code) max = -1;
				else {
					var b = readDigits();
					if (b < 0 || b < min) {
						pos = save;
						return null;
					}
					max = b;
				}
			}
			if (peek() != "}".code) {
				pos = save;
				return null;
			}
			pos++;
		} else return null;

		var greedy = true;
		if (peek() == "?".code) {
			pos++;
			greedy = false;
		}
		return {min: min, max: max, greedy: greedy};
	}

	function readDigits():Int {
		var start = pos, v = 0;
		while (peek() >= "0".code && peek() <= "9".code) v = v * 10 + (next() - "0".code);
		return pos == start ? -1 : v;
	}

	function parseAtom():RxOp {
		var c = next();
		if (c == "^".code) return RStart;
		if (c == "$".code) return REnd;
		if (c == ".".code) return RAny;
		if (c == "(".code) {
			if (peek() == "?".code) {
				pos++;
				var kind = next();
				if (kind == ":".code) {
					var inner = parseAlt();
					if (next() != ")".code) throw new UrlPatternError("Unclosed group in pattern regexp");
					return inner;
				} else if (kind == "=".code || kind == "!".code) {
					var inner = parseAlt();
					if (next() != ")".code) throw new UrlPatternError("Unclosed lookahead in pattern regexp");
					return RLook(kind == "!".code, inner);
				} else if (kind == "<".code) {
					if (peek() == "=".code || peek() == "!".code) {
						throw new UrlPatternError("Lookbehind unsupported in pattern regexp");
					}
					var nameLen = 0;
					while (pos < src.length && peek() != ">".code) {
						next();
						nameLen++;
					}
					if (nameLen == 0 || next() != ">".code) throw new UrlPatternError("Invalid named group in pattern regexp");
					var inner = parseAlt();
					if (next() != ")".code) throw new UrlPatternError("Unclosed named group in pattern regexp");
					return inner;
				} else throw new UrlPatternError("Unsupported group syntax in pattern regexp");
			}
			var idx = groups++;
			var inner = parseAlt();
			if (next() != ")".code) throw new UrlPatternError("Unclosed group in pattern regexp");
			return RGroup(idx, inner);
		}
		if (c == "[".code) return parseClass();
		if (c == "\\".code) return parseEscape();
		if (c == "*".code || c == "+".code || c == "?".code) throw new UrlPatternError("Nothing to repeat in pattern regexp");
		return RChar(c);
	}

	static final DIGIT_RANGES = ["0".code, "9".code];
	static final WORD_RANGES = ["0".code, "9".code, "A".code, "Z".code, "_".code, "_".code, "a".code, "z".code];
	static final SPACE_RANGES = [0x09, 0x0D, 0x20, 0x20, 0xA0, 0xA0, 0xFEFF, 0xFEFF];

	function parseEscape():RxOp {
		var c = next();
		if (c < 0) throw new UrlPatternError("Trailing backslash in pattern regexp");
		return switch c {
			case "d".code: RClass(DIGIT_RANGES, false);
			case "D".code: RClass(DIGIT_RANGES, true);
			case "w".code: RClass(WORD_RANGES, false);
			case "W".code: RClass(WORD_RANGES, true);
			case "s".code: RClass(SPACE_RANGES, false);
			case "S".code: RClass(SPACE_RANGES, true);
			case "b".code: RBoundary(false);
			case "B".code: RBoundary(true);
			case _: RChar(escapeCode(c, false));
		};
	}

	function escapeCode(c:Int, inClass:Bool):Int {
		return switch c {
			case "n".code: 0x0A;
			case "r".code: 0x0D;
			case "t".code: 0x09;
			case "f".code: 0x0C;
			case "v".code: 0x0B;
			case "0".code:
				if (peek() >= "0".code && peek() <= "9".code) throw new UrlPatternError("Invalid octal escape in pattern regexp");
				0;
			case "c".code:
				var ch = next();
				if (ch >= "a".code && ch <= "z".code || ch >= "A".code && ch <= "Z".code) ch & 31
				else throw new UrlPatternError("Invalid control escape in pattern regexp");
			case "x".code: readHex(2);
			case "u".code:
				if (peek() == "{".code) {
					pos++;
					var v = 0, cnt = 0;
					while (peek() != "}".code && peek() >= 0) {
						var d = hexVal(next());
						if (d < 0) throw new UrlPatternError("Invalid unicode escape");
						v = (v << 4) | d;
						cnt++;
						if (v > 0x10FFFF) throw new UrlPatternError("Unicode escape out of range");
					}
					if (cnt == 0 || next() != "}".code) throw new UrlPatternError("Invalid unicode escape");
					v;
				} else readHex(4);
			case "^".code | "$".code | "\\".code | ".".code | "*".code | "+".code | "?".code | "(".code | ")".code | "[".code | "]".code | "{".code | "}".code
				| "|".code | "/".code:
				c;
			case "-".code | "&".code | "!".code | "#".code | "%".code | ",".code | ":".code | ";".code | "<".code | "=".code | ">".code | "@".code | "`".code
				| "~".code if (inClass):
				c;
			case _:
				throw new UrlPatternError("Invalid escape '\\" + String.fromCharCode(c) + "' in pattern regexp");
		};
	}

	function readHex(n:Int):Int {
		var v = 0;
		for (_ in 0...n) {
			var d = hexVal(next());
			if (d < 0) throw new UrlPatternError("Invalid hex escape");
			v = (v << 4) | d;
		}
		return v;
	}

	static inline function hexVal(c:Int):Int
		return c >= "0".code && c <= "9".code ? c - "0".code : c >= "a".code && c <= "f".code ? c - "a".code + 10 : c >= "A".code && c <= "F".code ? c - "A".code + 10 : -1;

	static function normalizeRanges(ranges:Array<Int>):Array<Int> {
		if (ranges.length <= 2) return ranges.copy();
		var pairs:Array<Array<Int>> = [];
		var i = 0;
		while (i < ranges.length) {
			pairs.push([ranges[i], ranges[i + 1]]);
			i += 2;
		}
		pairs.sort((a, b) -> a[0] != b[0] ? (a[0] - b[0]) : (a[1] - b[1]));
		var out:Array<Int> = [];
		for (p in pairs) {
			if (out.length > 0 && p[0] <= out[out.length - 1] + 1) {
				if (p[1] > out[out.length - 1]) out[out.length - 1] = p[1];
			} else {
				out.push(p[0]);
				out.push(p[1]);
			}
		}
		return out;
	}

	static function invertRanges(ranges:Array<Int>):Array<Int> {
		var norm = normalizeRanges(ranges);
		var out:Array<Int> = [];
		var cur = 0;
		var i = 0;
		while (i < norm.length) {
			if (cur < norm[i]) {
				out.push(cur);
				out.push(norm[i] - 1);
			}
			cur = norm[i + 1] + 1;
			i += 2;
		}
		if (cur <= 0x10FFFF) {
			out.push(cur);
			out.push(0x10FFFF);
		}
		return out;
	}

	static function intersectRanges(a:Array<Int>, b:Array<Int>):Array<Int> {
		var na = normalizeRanges(a);
		var nb = normalizeRanges(b);
		var out:Array<Int> = [];
		var i = 0, j = 0;
		while (i < na.length && j < nb.length) {
			var lo = na[i] > nb[j] ? na[i] : nb[j];
			var hi = na[i + 1] < nb[j + 1] ? na[i + 1] : nb[j + 1];
			if (lo <= hi) {
				out.push(lo);
				out.push(hi);
			}
			if (na[i + 1] < nb[j + 1]) i += 2 else j += 2;
		}
		return out;
	}

	static function subtractRanges(a:Array<Int>, b:Array<Int>):Array<Int>
		return intersectRanges(a, invertRanges(b));

	function parseClassRanges():Array<Int> {
		var neg = false;
		if (peek() == "^".code) {
			neg = true;
			pos++;
		}
		var ranges:Array<Int> = [];
		var setOp = 0; // 0: union, 1: subtract (--), 2: intersect (&&)
		var firstOperand = true;
		while (pos < src.length && peek() != "]".code) {
			var operand:Array<Int> = [];
			if (peek() == "[".code) {
				pos++;
				operand = parseClassRanges();
			} else {
				var first = readClassAtom(operand);
				if (first >= 0 && peek() == "-".code && pos + 1 < src.length && src[pos + 1] != "]".code && src[pos + 1] != "-".code) {
					pos++;
					var second = readClassAtom(operand);
					if (second < 0 || second < first) throw new UrlPatternError("Invalid character range in pattern regexp");
					operand.push(first);
					operand.push(second);
				} else if (first >= 0) {
					operand.push(first);
					operand.push(first);
				}
			}
			if (firstOperand) {
				ranges = operand;
				firstOperand = false;
			} else if (setOp == 1) {
				ranges = subtractRanges(ranges, operand);
			} else if (setOp == 2) {
				ranges = intersectRanges(ranges, operand);
			} else {
				for (x in operand) ranges.push(x);
			}
			// Check for v-flag binary set operators -- or &&
			if (pos + 1 < src.length && src[pos] == "-".code && src[pos + 1] == "-".code) {
				if (setOp == 2) throw new UrlPatternError("Cannot mix && and -- in character class");
				setOp = 1;
				pos += 2;
			} else if (pos + 1 < src.length && src[pos] == "&".code && src[pos + 1] == "&".code) {
				if (setOp == 1) throw new UrlPatternError("Cannot mix && and -- in character class");
				setOp = 2;
				pos += 2;
			}
		}
		if (next() != "]".code) throw new UrlPatternError("Unclosed character class in pattern regexp");
		return neg ? invertRanges(ranges) : normalizeRanges(ranges);
	}

	function parseClass():RxOp {
		var neg = false;
		if (peek() == "^".code) {
			neg = true;
			pos++;
		}
		// Rewind so parseClassRanges handles negation uniformly (preserving negated flag only when outer is simple)
		if (neg) pos--;
		var ranges = parseClassRanges();
		return RClass(ranges, false);
	}

	// Returns single code point, or -1 if a multi-range class (\d, \w, \s) was appended directly
	function readClassAtom(ranges:Array<Int>):Int {
		var c = next();
		if (c == "\\".code) {
			var e = next();
			if (e < 0) throw new UrlPatternError("Trailing backslash in character class");
			switch e {
				case "d".code:
					for (x in DIGIT_RANGES) ranges.push(x);
					return -1;
				case "D".code:
					ranges.push(0);
					ranges.push("0".code - 1);
					ranges.push("9".code + 1);
					ranges.push(0x10FFFF);
					return -1;
				case "w".code:
					for (x in WORD_RANGES) ranges.push(x);
					return -1;
				case "W".code:
					ranges.push(0);
					ranges.push("0".code - 1);
					ranges.push("9".code + 1);
					ranges.push("A".code - 1);
					ranges.push("Z".code + 1);
					ranges.push("_".code - 1);
					ranges.push("_".code + 1);
					ranges.push("a".code - 1);
					ranges.push("z".code + 1);
					ranges.push(0x10FFFF);
					return -1;
				case "s".code:
					for (x in SPACE_RANGES) ranges.push(x);
					return -1;
				case "b".code:
					return 0x08;
				case _:
					return escapeCode(e, true);
			}
		}
		return c;
	}
}
