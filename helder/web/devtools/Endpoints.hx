package helder.web.devtools;

import haxe.Json;
import helder.web.async.http.Http;

// The HTTP side of a devtools endpoint, as Chrome's --remote-debugging-port
// has it: /json/version (the browser's WebSocket), /json/list (each
// target's), and the WebSockets' paths: /devtools/browser/<id> and
// /devtools/page/<id>. What `helder dev` relays (helder.tools.cli.Devtools)
// and a program serves itself (DevtoolsServer) answer alike.
class Endpoints {
	public static inline var BROWSER = "/devtools/browser/helder";

	// /json/version, /json/list (or /json): null for another path
	public static function answer(req:Request, product:String, targets:Array<Dynamic>):Null<Response> {
		var host = req.header("host") ?? "127.0.0.1";
		var path = req.path.length > 1 && StringTools.endsWith(req.path, "/") ? req.path.substr(0, req.path.length - 1) : req.path;
		return switch path {
			case "/json/version":
				json({
					"Browser": "helder/" + product,
					"Protocol-Version": helder.core.dev.Agent.PROTOCOL,
					"User-Agent": "Mozilla/5.0 (helder) " + product,
					"V8-Version": "",
					"WebKit-Version": "",
					"webSocketDebuggerUrl": 'ws://$host$BROWSER'
				});
			case "/json" | "/json/list":
				json([for (t in targets) {
					description: "",
					devtoolsFrontendUrl: '/devtools/inspector.html?ws=$host/devtools/page/${t.targetId}',
					id: t.targetId,
					title: t.title,
					type: t.type,
					url: t.url,
					webSocketDebuggerUrl: 'ws://$host/devtools/page/${t.targetId}'
				}]);
			case "/json/protocol":
				Response.text("{}", 200, "application/json; charset=UTF-8");
			case _: null;
		}
	}

	// a WebSocket's path: the browser's (target null) or a target's id; null: none of ours
	public static function socket(path:String):Null<{target:Null<String>}> {
		if (StringTools.startsWith(path, "/devtools/browser")) return {target: null};
		if (StringTools.startsWith(path, "/devtools/page/")) return {target: path.substr("/devtools/page/".length)};
		return null;
	}

	static function json(v:Dynamic):Response
		return Response.text(Json.stringify(v, null, "  "), 200, "application/json; charset=UTF-8");
}
