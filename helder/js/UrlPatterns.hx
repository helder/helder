package helder.js;

import helder.core.url.UrlPattern;
import helder.core.url.UrlPattern.UrlPatternComponentResult;
import helder.core.url.UrlPattern.UrlPatternError;
import helder.core.url.UrlPattern.UrlPatternInit;
import helder.core.url.UrlPattern.UrlPatternOptions;
import helder.js.Lib.*;
import helder.js.Values;

private class JsUrlPattern extends JsObject {
	public final pattern:UrlPattern;

	public function new(proto:JsObject, pattern:UrlPattern) {
		super(proto);
		this.pattern = pattern;
	}
}

// URLPattern as a script sees it (WHATWG URLPattern Standard):
// new URLPattern(input, baseURL?, options?), component getters,
// hasRegExpGroups, test(input?, baseURL?), and exec(input?, baseURL?).
@:access(helder.js.Builtins)
class UrlPatterns {
	static var patternProto:JsObject;

	public static function setup():Void {
		var p = patternProto = new JsObject(Builtins.ObjectProto);
		var ctor = Builtins.constructor("URLPattern", 0, p, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'URLPattern': Please use the 'new' operator.");
			var inputArg = arg(a, 0);
			var hasBase = false;
			var baseArg:Dynamic = undef();
			var optsArg:Dynamic = undef();
			if (a.length >= 3) {
				hasBase = true;
				baseArg = a[1];
				optsArg = a[2];
			} else if (a.length == 2) {
				if (same(a[1], undef()) || a[1] == null || isObject(a[1])) optsArg = a[1];
				else {
					hasBase = true;
					baseArg = a[1];
				}
			}

			var opts = readOptions(optsArg);
			var compiled:UrlPattern;
			try {
				if (same(inputArg, undef()) || inputArg == null || isObject(inputArg)) {
					if (hasBase) return error("TypeError", "Failed to construct 'URLPattern': Cannot specify baseURL with URLPatternInit dictionary.");
					var init = readInit(inputArg);
					compiled = UrlPattern.fromInit(init, opts);
				} else {
					var str = Urls.usv(inputArg);
					var baseStr:Null<String> = hasBase ? Urls.usv(baseArg) : null;
					compiled = UrlPattern.fromString(str, baseStr, opts);
				}
			} catch (e:UrlPatternError) {
				return error("TypeError", "Failed to construct 'URLPattern': " + e.message);
			}
			return new JsUrlPattern(protoFrom(nt, p), compiled);
		});
		p.setOwn(Symbols.toStringTag, "URLPattern", Attr.HIDDEN | Attr.READONLY);

		inline function pat(t:Dynamic):UrlPattern {
			if (!Std.isOfType(t, JsUrlPattern)) error("TypeError", "Illegal invocation");
			return (cast t : JsUrlPattern).pattern;
		}

		Builtins.method(ctor, "compareComponent", 3, (_, a, _) -> {
			if (a.length < 3) return error("TypeError", "Failed to execute 'compareComponent' on 'URLPattern': 3 arguments required.");
			var comp = Urls.usv(a[0]);
			var left = pat(a[1]);
			var right = pat(a[2]);
			try {
				return (UrlPattern.compareComponent(comp, left, right) : Float);
			} catch (e:UrlPatternError) {
				return error("TypeError", e.message);
			}
		});

		Builtins.getter(p, "protocol", t -> pat(t).protocol);
		Builtins.getter(p, "username", t -> pat(t).username);
		Builtins.getter(p, "password", t -> pat(t).password);
		Builtins.getter(p, "hostname", t -> pat(t).hostname);
		Builtins.getter(p, "port", t -> pat(t).port);
		Builtins.getter(p, "pathname", t -> pat(t).pathname);
		Builtins.getter(p, "search", t -> pat(t).search);
		Builtins.getter(p, "hash", t -> pat(t).hash);
		Builtins.getter(p, "hasRegExpGroups", t -> pat(t).hasRegExpGroups);

		Builtins.method(p, "test", 0, (t, a, _) -> {
			var up = pat(t);
			return matchInput(up, a, false) != null;
		});

		Builtins.method(p, "exec", 0, (t, a, _) -> {
			var up = pat(t);
			return matchInput(up, a, true);
		});

		Builtins.method(p, "generate", 2, (t, a, _) -> {
			var up = pat(t);
			if (a.length < 2) return error("TypeError", "Failed to execute 'generate' on 'URLPattern': 2 arguments required.");
			var comp = Urls.usv(a[0]);
			var rawGroups = a[1];
			var groups = new Map<String, String>();
			if (isObject(rawGroups)) {
				for (k in keys(rawGroups)) {
					var v = get(rawGroups, k);
					if (!same(v, undef())) groups.set(Urls.usv(k), Urls.usv(v));
				}
			} else if (!same(rawGroups, undef()) && rawGroups != null) {
				return error("TypeError", "Failed to execute 'generate' on 'URLPattern': parameter 2 is not an object.");
			}
			try {
				return up.generate(comp, groups);
			} catch (e:UrlPatternError) {
				return error("TypeError", e.message);
			}
		});
	}

	public static function isUrlPattern(v:Dynamic):Bool
		return Std.isOfType(v, JsUrlPattern);

	static function matchInput(up:UrlPattern, a:Array<Dynamic>, buildResult:Bool):Dynamic {
		var inputArg = arg(a, 0);
		var baseArg = arg(a, 1);
		var hasBase = !same(baseArg, undef());
		var res:Null<UrlPatternResult>;
		var inputs:Array<Dynamic> = [];

		if (same(inputArg, undef()) || inputArg == null || isObject(inputArg)) {
			if (hasBase) return error("TypeError", "Cannot specify baseURL with URLPatternInit dictionary.");
			var init = readInit(inputArg);
			res = up.execInit(init);
			if (buildResult && res != null) inputs.push(initToJs(init));
		} else {
			var str = Urls.usv(inputArg);
			var baseStr:Null<String> = hasBase ? Urls.usv(baseArg) : null;
			res = up.execString(str, baseStr);
			if (buildResult && res != null) {
				inputs.push(str);
				if (baseStr != null) inputs.push(baseStr);
			}
		}

		if (res == null) return null;
		if (!buildResult) return true;

		var out = new JsObject(Builtins.ObjectProto);
		out.setOwn("inputs", array(inputs), 0);
		out.setOwn("protocol", compToJs(res.protocol), 0);
		out.setOwn("username", compToJs(res.username), 0);
		out.setOwn("password", compToJs(res.password), 0);
		out.setOwn("hostname", compToJs(res.hostname), 0);
		out.setOwn("port", compToJs(res.port), 0);
		out.setOwn("pathname", compToJs(res.pathname), 0);
		out.setOwn("search", compToJs(res.search), 0);
		out.setOwn("hash", compToJs(res.hash), 0);
		return out;
	}

	static function compToJs(c:UrlPatternComponentResult):JsObject {
		var groups = new JsObject(Builtins.ObjectProto);
		for (name in c.groupOrder) {
			var val = c.groups.get(name);
			groups.setOwn(name, val == null ? undef() : val, 0);
		}
		var obj = new JsObject(Builtins.ObjectProto);
		obj.setOwn("input", c.input, 0);
		obj.setOwn("groups", groups, 0);
		return obj;
	}

	static function initToJs(init:UrlPatternInit):JsObject {
		var obj = new JsObject(Builtins.ObjectProto);
		if (init.protocol != null) obj.setOwn("protocol", init.protocol, 0);
		if (init.username != null) obj.setOwn("username", init.username, 0);
		if (init.password != null) obj.setOwn("password", init.password, 0);
		if (init.hostname != null) obj.setOwn("hostname", init.hostname, 0);
		if (init.port != null) obj.setOwn("port", init.port, 0);
		if (init.pathname != null) obj.setOwn("pathname", init.pathname, 0);
		if (init.search != null) obj.setOwn("search", init.search, 0);
		if (init.hash != null) obj.setOwn("hash", init.hash, 0);
		if (init.baseURL != null) obj.setOwn("baseURL", init.baseURL, 0);
		return obj;
	}

	static function readOptions(v:Dynamic):UrlPatternOptions {
		if (same(v, undef()) || v == null) return {ignoreCase: false};
		if (!isObject(v)) return error("TypeError", "Failed to construct 'URLPattern': The provided options value is not an object.");
		var ic = get(v, "ignoreCase");
		return {ignoreCase: same(ic, undef()) ? false : Seed.truth(ic)};
	}

	static function readInit(v:Dynamic):UrlPatternInit {
		var init:UrlPatternInit = {};
		if (same(v, undef()) || v == null) return init;
		inline function field(name:String):Null<String> {
			var val = get(v, name);
			return same(val, undef()) ? null : Urls.usv(val);
		}
		var base = field("baseURL");
		if (base != null) init.baseURL = base;
		var hash = field("hash");
		if (hash != null) init.hash = hash;
		var host = field("hostname");
		if (host != null) init.hostname = host;
		var pass = field("password");
		if (pass != null) init.password = pass;
		var path = field("pathname");
		if (path != null) init.pathname = path;
		var port = field("port");
		if (port != null) init.port = port;
		var proto = field("protocol");
		if (proto != null) init.protocol = proto;
		var search = field("search");
		if (search != null) init.search = search;
		var user = field("username");
		if (user != null) init.username = user;
		return init;
	}
}
