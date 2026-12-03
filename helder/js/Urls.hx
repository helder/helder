package helder.js;

import helder.core.url.Encode;
import helder.core.url.Url;
import helder.js.Lib.*;
import helder.js.Values;

private class JsUrl extends JsObject {
	public var url:Url;
	public var params:Null<JsParams> = null;

	public function new(proto:JsObject, url:Url) {
		super(proto);
		this.url = url;
	}
}

private class JsParams extends JsObject {
	public var list:Array<Array<String>> = [];
	// (the URL whose query this is: its query written back at each change)
	public var owner:Null<JsUrl> = null;

	public function new(proto:JsObject)
		super(proto);
}

private class JsParamsIterator extends JsObject {
	public final target:JsParams;
	// (0: entries, 1: keys, 2: values)
	public final kind:Int;
	public var index:Int = 0;

	public function new(proto:JsObject, target:JsParams, kind:Int) {
		super(proto);
		this.target = target;
		this.kind = kind;
	}
}

// URL and URLSearchParams as a script sees them (the WHATWG URL Standard's
// API, 6): helder.core.url's parser behind each attribute (a setter its
// state override), a URL's searchParams the same object, its query kept
// with it; URL.parse and URL.canParse.
@:access(helder.js.Builtins)
class Urls {
	static var urlProto:JsObject;
	static var paramsProto:JsObject;

	public static function setup():Void {
		var u = urlProto = new JsObject(Builtins.ObjectProto);
		var ctor = Builtins.constructor("URL", 1, u, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'URL': Please use the 'new' operator.");
			if (a.length < 1) return error("TypeError", "Failed to construct 'URL': 1 argument required, but only 0 present.");
			var raw = usv(a[0]);
			var b:Null<Url> = null;
			var baseArg = arg(a, 1);
			if (!same(baseArg, undef())) {
				b = Url.parse(usv(baseArg));
				if (b == null) return error("TypeError", "Failed to construct 'URL': Invalid base URL");
			}
			var parsed = Url.parse(raw, b);
			if (parsed == null) return error("TypeError", "Failed to construct 'URL': Invalid URL");
			return make(protoFrom(nt, u), parsed);
		});
		u.setOwn(Symbols.toStringTag, "URL", Attr.HIDDEN | Attr.READONLY);
		Builtins.method(ctor, "canParse", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'canParse' on 'URL': 1 argument required, but only 0 present.");
			return parse(a[0], arg(a, 1)) != null;
		});
		Builtins.method(ctor, "parse", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'parse' on 'URL': 1 argument required, but only 0 present.");
			var parsed = parse(a[0], arg(a, 1));
			return parsed == null ? null : make(u, parsed);
		});
		inline function url(t:Dynamic):JsUrl {
			if (!Std.isOfType(t, JsUrl)) error("TypeError", "Illegal invocation");
			return t;
		}
		property(u, "href", t -> url(t).url.href(), (t, v) -> {
			var parsed = Url.parse(v);
			if (parsed == null) error("TypeError", "Failed to set the 'href' property on 'URL': Invalid URL '" + v + "'.");
			var o = url(t);
			o.url = parsed;
			reparams(o);
		});
		Builtins.getter(u, "origin", t -> url(t).url.origin());
		property(u, "protocol", t -> url(t).url.scheme + ":", (t, v) -> url(t).url.set(v + ":", SchemeStart));
		property(u, "username", t -> url(t).url.username, (t, v) -> {
			var x = url(t).url;
			if (!x.cannotHaveCredentials()) x.setUsername(v);
		});
		property(u, "password", t -> url(t).url.password, (t, v) -> {
			var x = url(t).url;
			if (!x.cannotHaveCredentials()) x.setPassword(v);
		});
		property(u, "host", t -> {
			var x = url(t).url;
			return x.host == null ? "" : x.host + (x.port != null ? ":" + x.port : "");
		}, (t, v) -> {
			var x = url(t).url;
			if (x.opaque == null) x.set(v, Host);
		});
		property(u, "hostname", t -> url(t).url.host ?? "", (t, v) -> {
			var x = url(t).url;
			if (x.opaque == null) x.set(v, Hostname);
		});
		property(u, "port", t -> {
			var p = url(t).url.port;
			return p == null ? "" : Std.string(p);
		}, (t, v) -> {
			var x = url(t).url;
			if (x.cannotHaveCredentials()) return;
			if (v == "") x.port = null else x.set(v, Port);
		});
		property(u, "pathname", t -> url(t).url.pathname(), (t, v) -> {
			var x = url(t).url;
			if (x.opaque != null) return;
			x.path = [];
			x.set(v, PathStart);
		});
		property(u, "search", t -> {
			var q = url(t).url.query;
			return q == null || q == "" ? "" : "?" + q;
		}, (t, v) -> {
			var o = url(t), x = o.url;
			if (v == "") {
				x.query = null;
				if (o.params != null) o.params.list = [];
				stripOpaqueSpaces(x);
				return;
			}
			x.query = "";
			x.set(StringTools.startsWith(v, "?") ? v.substr(1) : v, Query);
			reparams(o);
		});
		Builtins.getter(u, "searchParams", t -> {
			var o = url(t);
			if (o.params == null) {
				var p = new JsParams(paramsProto);
				p.owner = o;
				p.list = form(o.url.query ?? "");
				o.params = p;
			}
			return o.params;
		});
		property(u, "hash", t -> {
			var f = url(t).url.fragment;
			return f == null || f == "" ? "" : "#" + f;
		}, (t, v) -> {
			var x = url(t).url;
			if (v == "") {
				x.fragment = null;
				stripOpaqueSpaces(x);
				return;
			}
			x.fragment = "";
			x.set(StringTools.startsWith(v, "#") ? v.substr(1) : v, Fragment);
		});
		Builtins.method(u, "toString", 0, (t, _, _) -> url(t).url.href());
		Builtins.method(u, "toJSON", 0, (t, _, _) -> url(t).url.href());

		var p = paramsProto = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("URLSearchParams", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'URLSearchParams': Please use the 'new' operator.");
			var o = new JsParams(protoFrom(nt, p)), init = arg(a, 0);
			if (same(init, undef()) || init == null) return o;
			if (isObject(init)) {
				var it = getNamed(init, Symbols.iterator);
				if (!same(it, undef()) && it != null) {
					for (pair in sequence(init)) {
						var items = sequence(pair);
						if (items.length != 2) return error("TypeError", "Failed to construct 'URLSearchParams': The provided value cannot be converted to a sequence of pairs.");
						o.list.push([usv(items[0]), usv(items[1])]);
					}
				} else {
					var seen = new Map<String, Int>();
					for (k in keys(init)) {
						var nk = usv(k), nv = usv(get(init, k));
						var existing = seen.get(nk);
						if (existing != null) o.list[existing][1] = nv;
						else {
							seen.set(nk, o.list.length);
							o.list.push([nk, nv]);
						}
					}
				}
				return o;
			}
			var s = usv(init);
			o.list = form(StringTools.startsWith(s, "?") ? s.substr(1) : s);
			return o;
		});
		p.setOwn(Symbols.toStringTag, "URLSearchParams", Attr.HIDDEN | Attr.READONLY);
		inline function params(t:Dynamic):JsParams {
			if (!Std.isOfType(t, JsParams)) error("TypeError", "Illegal invocation");
			return t;
		}
		Builtins.getter(p, "size", t -> (params(t).list.length : Float));
		Builtins.method(p, "append", 2, (t, a, _) -> {
			needs(a, 2, "append");
			var o = params(t);
			o.list.push([usv(a[0]), usv(a[1])]);
			update(o);
			return undef();
		});
		Builtins.method(p, "delete", 1, (t, a, _) -> {
			needs(a, 1, "delete");
			var o = params(t), name = usv(a[0]), value = same(arg(a, 1), undef()) ? null : usv(a[1]);
			o.list = o.list.filter(e -> !(e[0] == name && (value == null || e[1] == value)));
			update(o);
			return undef();
		});
		Builtins.method(p, "get", 1, (t, a, _) -> {
			needs(a, 1, "get");
			var name = usv(a[0]);
			for (e in params(t).list) if (e[0] == name) return e[1];
			return null;
		});
		Builtins.method(p, "getAll", 1, (t, a, _) -> {
			needs(a, 1, "getAll");
			var name = usv(a[0]);
			return array([for (e in params(t).list) if (e[0] == name) (e[1] : Dynamic)]);
		});
		Builtins.method(p, "has", 1, (t, a, _) -> {
			needs(a, 1, "has");
			var name = usv(a[0]), value = same(arg(a, 1), undef()) ? null : usv(a[1]);
			for (e in params(t).list) if (e[0] == name && (value == null || e[1] == value)) return true;
			return false;
		});
		Builtins.method(p, "set", 2, (t, a, _) -> {
			needs(a, 2, "set");
			var o = params(t), name = usv(a[0]), value = usv(a[1]), out = [], done = false;
			for (e in o.list) if (e[0] != name) out.push(e) else if (!done) {
				out.push([name, value]);
				done = true;
			}
			if (!done) out.push([name, value]);
			o.list = out;
			update(o);
			return undef();
		});
		// (sort: by name's code units, stable)
		Builtins.method(p, "sort", 0, (t, _, _) -> {
			var o = params(t);
			haxe.ds.ArraySort.sort(o.list, (x, y) -> x[0] < y[0] ? -1 : x[0] > y[0] ? 1 : 0);
			update(o);
			return undef();
		});
		Builtins.method(p, "toString", 0, (t, _, _) -> serialize(params(t).list));
		Builtins.method(p, "forEach", 1, (t, a, _) -> {
			needs(a, 1, "forEach");
			var o = params(t), f = a[0];
			if (!isCallable(f)) return error("TypeError", "Failed to execute 'forEach' on 'URLSearchParams': parameter 1 is not of type 'Function'.");
			var i = 0;
			while (i < o.list.length) {
				var e = o.list[i++];
				call(f, arg(a, 1), [e[1], e[0], t]);
			}
			return undef();
		});
		// (live WebIDL pair iterators: advance an index against the live list)
		var iterProto = new JsObject(Builtins.IteratorProto);
		iterProto.setOwn(Symbols.toStringTag, "URLSearchParams Iterator", Attr.HIDDEN | Attr.READONLY);
		Builtins.method(iterProto, "next", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsParamsIterator)) return error("TypeError", "Illegal invocation");
			var it:JsParamsIterator = t;
			if (it.index >= it.target.list.length) return iterResult(undef(), true);
			var e = it.target.list[it.index++];
			var val:Dynamic = it.kind == 1 ? e[0] : it.kind == 2 ? e[1] : array([e[0], e[1]]);
			return iterResult(val, false);
		});
		Builtins.method(p, "entries", 0, (t, _, _) -> new JsParamsIterator(iterProto, params(t), 0));
		Builtins.method(p, "keys", 0, (t, _, _) -> new JsParamsIterator(iterProto, params(t), 1));
		Builtins.method(p, "values", 0, (t, _, _) -> new JsParamsIterator(iterProto, params(t), 2));
		p.setOwn(Symbols.iterator, p.getOwn("entries"), Attr.HIDDEN);

		UrlPatterns.setup();
	}

	public static function isUrlObject(v:Dynamic):Bool
		return Std.isOfType(v, JsUrl) || Std.isOfType(v, JsParams);

	static function make(proto:JsObject, url:Url):JsUrl
		return new JsUrl(proto, url);

	// (a URL from a script's arguments: input coerced first, base parsed if given; null either fails)
	static function parse(input:Dynamic, base:Dynamic):Null<Url> {
		var raw = usv(input);
		var b:Null<Url> = null;
		if (!same(base, undef())) {
			b = Url.parse(usv(base));
			if (b == null) return null;
		}
		return Url.parse(raw, b);
	}

	static function property(p:JsObject, name:String, get:Dynamic->Dynamic, set:(Dynamic, String) -> Void)
		p.setOwn(name, new Accessor(Builtins.native("get " + name, 0, (t, _, _) -> get(t)), Builtins.native("set " + name, 1, (t, a, _) -> {
			set(t, usv(arg(a, 0)));
			return undef();
		})), Attr.HIDDEN);

	// (a USVString: a string, its lone surrogates U+FFFD)
	public static function usv(v:Dynamic):String {
		var s = Seed.text(v), b = null;
		for (i in 0...s.length) {
			var c = StringTools.fastCodeAt(s, i);
			if (c < 0xD800 || c > 0xDFFF) continue;
			b = Encode.fromCodePoints(Encode.codePoints(s).map(x -> x >= 0xD800 && x <= 0xDFFF ? 0xFFFD : x));
			break;
		}
		return b ?? s;
	}

	// (a script's iterable as a list)
	static function sequence(v:Dynamic):Array<Dynamic> {
		if (!isObject(v)) return error("TypeError", "The provided value cannot be converted to a sequence.");
		var out = [], it = iterator(v);
		while (true) {
			var x = iterate(it);
			if (same(x, finished)) break;
			out.push(x);
		}
		return out;
	}

	static function needs(a:Array<Dynamic>, n:Int, what:String)
		if (a.length < n) error("TypeError", "Failed to execute '" + what + "' on 'URLSearchParams': " + n + " argument" + (n > 1 ? "s" : "") + " required, but only " + a.length + " present.");

	// (application/x-www-form-urlencoded parsing: & separated, = once, + a space, percent-decoded)
	static function form(s:String):Array<Array<String>> {
		var out = [];
		for (part in s.split("&")) {
			if (part == "") continue;
			var eq = part.indexOf("=");
			var name = eq < 0 ? part : part.substr(0, eq), value = eq < 0 ? "" : part.substr(eq + 1);
			out.push([Encode.decode(StringTools.replace(name, "+", " ")), Encode.decode(StringTools.replace(value, "+", " "))]);
		}
		return out;
	}

	static function serialize(list:Array<Array<String>>):String
		return [for (e in list) Encode.utf8(e[0], Encode.FORM) + "=" + Encode.utf8(e[1], Encode.FORM)].join("&");

	// (a params' change: its URL's query, none when empty)
	static function update(o:JsParams) {
		if (o.owner == null) return;
		var s = serialize(o.list), x = o.owner.url;
		x.query = s == "" ? null : s;
		if (s == "") stripOpaqueSpaces(x);
	}

	// (the URL's query changed: its params read again)
	static function reparams(o:JsUrl)
		if (o.params != null) o.params.list = form(o.url.query ?? "");

	// (an opaque path's trailing spaces gone once no query or fragment follows)
	static function stripOpaqueSpaces(x:Url) {
		if (x.opaque == null || x.fragment != null || x.query != null) return;
		var s = x.opaque;
		while (StringTools.endsWith(s, " ")) s = s.substr(0, s.length - 1);
		x.opaque = s;
	}
}
