import helder.core.async.Loop;
import helder.core.url.Url;
import helder.engine.dom.DOMImplementation;
import helder.js.Builtins;
import helder.js.Groups;
import helder.js.Interop;
import helder.js.Lib;
import helder.js.Objects;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.Values;
import helder.js.dom.Dom;
import helder.js.eval.Eval;
import helder.js.eval.Modules;
import helder.js.eval.Run;
#if helder.worker
import helder.js.dom.Workers;
#end

private typedef ScriptItem = {
	var code:String;
	var ?kind:String; // "classic" | "module" | "importmap"
	var ?url:String;
}

private typedef TestItem = {
	var id:String;
	var page:String;
	var url:String;
	var scripts:Array<ScriptItem>;
	var ?limit:Int;
}

private typedef BatchInput = {
	var wptRoot:String;
	var port:Int;
	var harness:String;
	var limit:Int;
	var verbose:Bool;
	var maxFails:Int;
	var tests:Array<TestItem>;
}

// Single-binary interpreter runner for tests/wpt-web/ (modeled on tests/test262/Interp.hx).
// Pre-compiled once via hxmc, evaluates WPT test files directly through helder.js.eval + Modules,
// drives the async event loop per file, and aggressively resets DOM/modules/timers/globals
// between files so RSS stays flat across 1,000+ files and 1.14M encoding subtests.
@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.dom.Dom)
@:access(helder.engine.dom.Document)
class WptWeb {
	static var wptRoot:String = "";
	static var httpPort:Int = 0;

	static function describe(e:Dynamic):String {
		var text = try {
			if (Lib.isObject(e)) {
				var n = Lib.get(e, "name");
				var name = (n != null && !Lib.same(n, Lib.undef())) ? Seed.text(n) : Seed.text(Lib.get(Lib.get(e, "constructor"), "name"));
				var m = Lib.get(e, "message");
				name + ": " + ((m != null && !Lib.same(m, Lib.undef())) ? Seed.text(m) : "");
			} else {
				Seed.text(e);
			}
		} catch (_:Dynamic) "an error that does not describe itself";
		return StringTools.replace(StringTools.replace(text, "\r", " "), "\n", " ").substr(0, 300);
	}

	static function cancelHostTimers():Void {
		var cancels:Array<Void->Void> = [];
		for (fn in Promises.hostTimers) cancels.push(fn);
		Promises.hostTimers.clear();
		for (fn in cancels) try fn() catch (_:Dynamic) {}
	}

	static function fetchHttpLocal(pathAndQuery:String):Null<String> {
		if (httpPort <= 0) return null;
		var sock:Null<sys.net.Socket> = null;
		try {
			sock = new sys.net.Socket();
			sock.setTimeout(2.0);
			sock.connect(new sys.net.Host("127.0.0.1"), httpPort);
			var req = "GET " + pathAndQuery + " HTTP/1.0\r\nHost: localhost:" + httpPort + "\r\nConnection: close\r\n\r\n";
			sock.output.writeString(req);
			sock.output.flush();
			var data = sock.input.readAll();
			sock.close();
			sock = null;
			var raw = data.toString();
			var sep = raw.indexOf("\r\n\r\n");
			var bodyOff = 4;
			if (sep < 0) {
				sep = raw.indexOf("\n\n");
				bodyOff = 2;
			}
			if (sep < 0) return null;
			var head = raw.substr(0, sep);
			var firstNl = head.indexOf("\n");
			var statusLine = firstNl >= 0 ? head.substr(0, firstNl) : head;
			var parts = statusLine.split(" ");
			if (parts.length < 2) return null;
			var code = Std.parseInt(parts[1]);
			if (code == null || code < 200 || code >= 300) return null;
			return raw.substr(sep + bodyOff);
		} catch (_:Dynamic) {
			if (sock != null) try sock.close() catch (_:Dynamic) {}
			return null;
		}
	}

	static function decodeDataUrl(url:String):Null<String> {
		var comma = url.indexOf(",");
		if (comma < 0) return null;
		var meta = url.substr(5, comma - 5);
		var payload = url.substr(comma + 1);
		if (meta.indexOf(";base64") >= 0) {
			try return haxe.crypto.Base64.decode(StringTools.urlDecode(payload)).toString() catch (_:Dynamic) return null;
		}
		return StringTools.urlDecode(payload);
	}

	static function fetchResource(rawUrl:String):Null<String> {
		if (rawUrl == null || rawUrl == "") return null;
		if (StringTools.startsWith(rawUrl, "data:")) return decodeDataUrl(rawUrl);

		var resolved = rawUrl;
		if (rawUrl.indexOf("://") < 0) {
			var docUrl = Dom.document != null ? Dom.document.url : null;
			if (docUrl != null && docUrl != "" && docUrl != "about:blank") {
				var base = Url.parse(docUrl);
				if (base != null) {
					var u = Url.parse(rawUrl, base);
					if (u != null) resolved = u.href();
				}
			}
		}

		if (StringTools.startsWith(resolved, "data:")) return decodeDataUrl(resolved);

		if (StringTools.startsWith(resolved, "http://") || StringTools.startsWith(resolved, "https://")) {
			var parsed = Url.parse(resolved);
			if (parsed == null) return null;
			var isLocal = (parsed.host == "localhost" || parsed.host == "127.0.0.1") && (parsed.port == httpPort);
			if (!isLocal) return null;
			var pathname = parsed.pathname();
			var decodedPath = try StringTools.urlDecode(pathname) catch (_:Dynamic) pathname;
			var hasQuery = parsed.query != null && parsed.query != "";
			// Fast path: static file directly from wptRoot when no query/substitution/.py
			if (!hasQuery && !StringTools.endsWith(decodedPath, ".py") && decodedPath.indexOf(".sub.") < 0 && wptRoot != "") {
				var rel = StringTools.startsWith(decodedPath, "/") ? decodedPath.substr(1) : decodedPath;
				if (rel.indexOf("..") < 0) {
					var full = haxe.io.Path.join([wptRoot, rel]);
					if (sys.FileSystem.exists(full) && !sys.FileSystem.isDirectory(full)) {
						return sys.io.File.getContent(full);
					}
				}
			}
			var pq = pathname + (hasQuery ? "?" + parsed.query : "");
			return fetchHttpLocal(pq);
		}

		var filePath = StringTools.startsWith(resolved, "file://") ? StringTools.urlDecode(resolved.substr(7)) : resolved;
		if (filePath != "" && sys.FileSystem.exists(filePath) && !sys.FileSystem.isDirectory(filePath)) {
			return sys.io.File.getContent(filePath);
		}
		return null;
	}

	static function main() {
		Seed.libInit();
		Groups.installEvery();
		Eval.install();
		Modules.install();
		Interop.hostLoop();

		// Never Sys.exit the batch on unhandled promise rejections from WPT tests
		Promises.report = _ -> {};

		// HTML 8.1.7.3.5 "in error reporting mode": prevent infinite recursion when an error listener throws
		var prevEventReport = helder.engine.dom.EventTarget.report;
		var reportingError = false;
		helder.engine.dom.EventTarget.report = (e:Dynamic) -> {
			if (reportingError) return;
			reportingError = true;
			try prevEventReport(e) catch (_:Dynamic) {}
			reportingError = false;
		};

		var batchPath = Sys.args()[0];
		var batch:BatchInput = haxe.Json.parse(sys.io.File.getContent(batchPath));
		wptRoot = batch.wptRoot ?? "";
		httpPort = batch.port;

		Modules.fetch = fetchResource;
		#if helder.worker
		Workers.fetch = fetchResource;
		#end

		// Evaluate harness.js once per worker process
		Eval.script(batch.harness, "harness.js");

		var g:JsObject = Builtins.globals.get("globalThis");
		var wptBegin = Lib.get(g, "__wptBegin");
		var wptScriptError = Lib.get(g, "__wptScriptError");
		var wptAfterScripts = Lib.get(g, "__wptAfterScripts");
		var wptIsDone = Lib.get(g, "__wptIsDone");
		var wptFinish = Lib.get(g, "__wptFinish");

		// Snapshot clean globals & prototype descriptors after harness install
		var restore = Eval.run(RESTORE);
		var before = [for (k in Objects.ownPropertyKeys(g)) k => true];
		var beforeObj = [for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) k => true];

		var loop = Loop.current();
		var emptyImpl = new DOMImplementation();

		for (i in 0...batch.tests.length) {
			var t = batch.tests[i];
			Sys.println("# " + i);
			Sys.stdout().flush();

			Run.resetLexicals();
			Modules.reset();
			cancelHostTimers();
			Promises.clearQueues();
			Dom.globalHandlers.clear();

			var doc = try helder.engine.dom.Dom.parse(t.page) catch (_:Dynamic) emptyImpl.createHTMLDocument();
			doc.url = t.url;
			Dom.adopt(doc);

			var limitMs = t.limit != null ? t.limit : batch.limit;
			Lib.call(wptBegin, Lib.undef(), [i, t.url, limitMs, batch.verbose, batch.maxFails]);

			var modIdx = 0;
			for (s in t.scripts) {
				var kind = s.kind ?? "classic";
				if (kind == "importmap") {
					try {
						Modules.importMap(s.code, t.url);
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
				} else if (kind == "module") {
					try {
						var modUrl = s.url != null ? s.url : t.url + "#module" + (modIdx++);
						var m = Modules.compile(modUrl, s.code);
						Modules.link(m);
						var p = Modules.evaluate(m);
						if (p != null) {
							Lib.callNamed(p, "catch", [Builtins.nativeFunction("", 1, (_, a, _) -> {
								Lib.call(wptScriptError, Lib.undef(), [Lib.arg(a, 0)]);
								return Lib.undef();
							})]);
						}
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
				} else {
					try {
						Eval.script(s.code, s.url != null ? s.url : t.url);
					} catch (e:Dynamic) {
						Lib.call(wptScriptError, Lib.undef(), [e]);
					}
				}
			}

			Lib.call(wptAfterScripts, Lib.undef(), []);
			Promises.drain();

			var deadline = haxe.Timer.stamp() + (limitMs / 1000.0);
			while (!Seed.truth(Lib.call(wptIsDone, Lib.undef(), []))) {
				var rem = deadline - haxe.Timer.stamp();
				if (rem <= 0) break;
				var wait = rem < 0.05 ? rem : 0.05;
				var alive = loop.turn(wait);
				Promises.drain();
				if (!alive && !Seed.truth(Lib.call(wptIsDone, Lib.undef(), []))) {
					Promises.drain();
					if (!loop.alive()) break;
				}
			}

			Lib.call(wptFinish, Lib.undef(), [i]);
			Sys.stdout().flush();

			// Aggressive per-file cleanup so RSS stays flat across 1,000+ files
			#if helder.worker
			for (w in Workers.active()) try w.terminate() catch (_:Dynamic) {}
			#end
			cancelHostTimers();
			Promises.clearQueues();
			Modules.reset();
			Run.resetLexicals();
			Dom.globalHandlers.clear();
			Dom.adopt(emptyImpl.createHTMLDocument());

			for (k in Objects.ownPropertyKeys(g)) if (!before.exists(k)) g.removeOwn(k);
			for (k in Objects.ownPropertyKeys(Builtins.ObjectProto)) if (!beforeObj.exists(k)) Builtins.ObjectProto.removeOwn(k);
			g.extensible = true;
			try Lib.call(restore, Lib.undef(), []) catch (_:Dynamic) {}
			#if hxmc
			if (hxmc.GcStats.liveBytes() > 32 * 1024 * 1024) hxmc.NativeGc.collect(true);
			#end
		}
	}

	static final RESTORE = "(function () {
  var ownKeys = Reflect.ownKeys, describe = Object.getOwnPropertyDescriptor, define = Object.defineProperty, is = Object.is, protoOf = Object.getPrototypeOf;
  var iterator = Symbol.iterator, map = Array.prototype.map, indexOf = Array.prototype.indexOf, has = Set.prototype.has, addTo = Set.prototype.add;
  var roots = [], seen = new Set();
  function add(o) {
    if ((typeof o === 'object' || typeof o === 'function') && o !== null && !has.call(seen, o)) {
      addTo.call(seen, o);
      roots[roots.length] = o;
    }
  }
  add(globalThis);
  var keys = ownKeys(globalThis);
  for (var i = 0; i < keys.length; i++) {
    var k = keys[i];
    if (k === 'document' || k === 'location' || k === 'window' || k === 'self' || k === 'event') continue;
    var d = describe(globalThis, k);
    if (d === undefined || !('value' in d)) continue;
    add(d.value);
    if (typeof d.value === 'function') add(d.value.prototype);
  }
  var arrayIterator = protoOf([][iterator]());
  add(arrayIterator);
  add(protoOf(arrayIterator));
  add(protoOf(''[iterator]()));
  add(protoOf(new Map()[iterator]()));
  add(protoOf(new Set()[iterator]()));
  var saved = map.call(roots, function (o) {
    var ks = ownKeys(o);
    return {keys: ks, descs: map.call(ks, function (k) { return describe(o, k); })};
  });
  function same(a, b) {
    return a.configurable === b.configurable && a.enumerable === b.enumerable && a.writable === b.writable
      && is(a.value, b.value) && a.get === b.get && a.set === b.set;
  }
  return function () {
    for (var i = 0; i < roots.length; i++) {
      var o = roots[i], s = saved[i], now = ownKeys(o);
      for (var j = 0; j < now.length; j++) {
        var nk = now[j];
        if (o === globalThis && (nk === 'document' || nk === 'location' || nk === 'window' || nk === 'self' || nk === 'event')) continue;
        if (indexOf.call(s.keys, nk) < 0) try { delete o[nk]; } catch (_) {}
      }
      for (var j = 0; j < s.keys.length; j++) {
        var sk = s.keys[j];
        if (o === globalThis && (sk === 'document' || sk === 'location' || sk === 'window' || sk === 'self' || sk === 'event')) continue;
        var cur = describe(o, sk);
        if (cur === undefined || !same(cur, s.descs[j])) try { define(o, sk, s.descs[j]); } catch (_) {}
      }
    }
  };
})()";
}
