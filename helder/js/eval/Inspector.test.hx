package helder.js.eval;

import haxe.Json;
import helder.core.async.Async;
import helder.js.Seed;
import helder.tools.test.Test;
import helder.web.async.http.Client;
import helder.web.async.http.WebSocket;
import helder.web.devtools.DevtoolsServer;

// (a client on the program's own endpoint: requests by id, the events in between kept)
private class Client2 {
	public final events:Array<Dynamic> = [];
	final ws:WebSocket;
	var nextId = 1;

	public function new(ws)
		this.ws = ws;

	@:coroutine public function call(method:String, ?params:Dynamic):Dynamic {
		var id = nextId++;
		ws.send(Json.stringify({id: id, method: method, params: params ?? {}}));
		while (true) {
			var m:Dynamic = Json.parse(ws.receive());
			if (m.id == id) return m;
			events.push(m);
		}
	}

	public function event(method:String):Null<Dynamic> {
		for (e in events) if (e.method == method) return e.params;
		return null;
	}

	@:coroutine public function close()
		ws.close();
}

function tests() {
	describe("Inspector", () -> {
		// (not on wasm32-wasi: no sockets there)
		#if (hxmc.target != "wasm32-wasi")
		test("the devtools protocol over a WebSocket: logs, throws, evaluates, expands", () -> {
			Seed.libInit();
			Seed.libInstallAll();
			Eval.install();
			Inspector.install();
			var port = DevtoolsServer.listen(0);
			Async.run(_ -> {
				var version:Dynamic = Json.parse(Client.request('http://127.0.0.1:$port/json/version').body.toString());
				equals(version.webSocketDebuggerUrl, 'ws://127.0.0.1:$port/devtools/browser/helder');
				var list:Array<Dynamic> = Json.parse(Client.request('http://127.0.0.1:$port/json/list').body.toString());
				equals(list.length, 1);
				var c = new Client2(WebSocket.open(list[0].webSocketDebuggerUrl));
				equals(c.call("Runtime.enable").result != null, true);
				var context = c.event("Runtime.executionContextCreated");
				equals(context.context.auxData.isDefault, true);
				// (a script that logs, then throws)
				try Eval.script("console.log('hi', {a: 1});\nfunction f() { throw new TypeError('boom') }\nf()", "https://t.test/a.js") catch (_:Dynamic) {}
				var r = c.call("Runtime.evaluate", {expression: "1 + 1"});
				equals(r.result.result.value, 2);
				var log = c.event("Runtime.consoleAPICalled");
				equals(log.type, "log");
				equals(log.args[0].value, "hi");
				equals(log.args[1].preview.properties[0].name, "a");
				equals(log.stackTrace.callFrames[0].url, "https://t.test/a.js");
				var thrown = c.event("Runtime.exceptionThrown").exceptionDetails;
				equals(thrown.text, "Uncaught");
				equals(thrown.exception.className, "TypeError");
				equals(thrown.url, "https://t.test/a.js");
				equals(thrown.lineNumber, 1);
				equals(thrown.stackTrace.callFrames[0].functionName, "f");
				// (an object by id, its properties expanded)
				var o = c.call("Runtime.evaluate", {expression: "({a: 1, b: [1, 2]})"}).result.result;
				equals(o.type, "object");
				var props:Array<Dynamic> = c.call("Runtime.getProperties", {objectId: o.objectId, ownProperties: true}).result.result;
				equals([for (p in props) p.name].join(","), "a,b");
				equals(props[1].value.subtype, "array");
				equals(props[1].value.description, "Array(2)");
				var called = c.call("Runtime.callFunctionOn", {functionDeclaration: "function(x) { return this.a + x }", objectId: o.objectId, arguments: [{value: 41}], returnByValue: true});
				equals(called.result.result.value, 42);
				var failed = c.call("Runtime.evaluate", {expression: "nope.x"}).result;
				equals(failed.exceptionDetails.exception.className, "ReferenceError");
				var later = c.call("Runtime.evaluate", {expression: "Promise.resolve(7)", awaitPromise: true});
				equals(later.result.result.value, 7);
				// (Debugger: the scripts compiled, their sources)
				c.call("Debugger.enable");
				var parsed = [for (e in c.events) if (e.method == "Debugger.scriptParsed" && e.params.url == "https://t.test/a.js") e.params];
				equals(parsed.length, 1);
				equals(StringTools.startsWith(c.call("Debugger.getScriptSource", {scriptId: parsed[0].scriptId}).result.scriptSource, "console.log"), true);
				// (what helder does not have: an error, not a stall)
				var missing = c.call("Overlay.highlightNode");
				equals(missing.error.code, -32601);
				equals(missing.error.message, "'Overlay.highlightNode' wasn't found");
				// (the browser's endpoint: targets, attached by session)
				var b = new Client2(WebSocket.open(version.webSocketDebuggerUrl));
				equals(b.call("Browser.getVersion").result.protocolVersion, "1.3");
				var targets:Array<Dynamic> = b.call("Target.getTargets").result.targetInfos;
				var session = b.call("Target.attachToTarget", {targetId: targets[0].targetId, flatten: true}).result.sessionId;
				equals(b.event("Target.attachedToTarget").sessionId, session);
				c.close();
				b.close();
			});
			DevtoolsServer.close();
		});
		#end
	});
}
