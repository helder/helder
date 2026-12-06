package engine;

import haxe.Json;
import haxe.io.Path;
import helder.core.async.Async;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.web.async.http.Client;
import helder.web.async.http.WebSocket;

// Launches a standalone Chrome/Chromium DevTools window (--app) pointing at a
// tab's local CDP endpoint, falling back to the system browser if none is found.
class DevtoolsLauncher {
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	var proc:Null<Process> = null;
	var profileDir:String = "";
	var closed:Bool = false;

	public function new() {}

	public function open(port:Int, targetId:String, tabId:Int) {
		if (port <= 0) return;
		var host = '127.0.0.1:$port';
		var devtoolsUrl = targetId != "" ? 'devtools://devtools/bundled/inspector.html?ws=$host/devtools/page/$targetId' : 'devtools://devtools/bundled/inspector.html';
		var fallbackUrl = targetId != "" ? 'http://$host/devtools/inspector.html?ws=$host/devtools/page/$targetId' : 'http://$host/devtools/inspector.html';

		var chrome = findChromiumBinary();
		if (chrome != null) {
			launchChrome(chrome, devtoolsUrl, fallbackUrl, tabId);
			return;
		}
		helder.app.os.Script.openUrl(fallbackUrl);
	}

	public function close() {
		closed = true;
		var p = proc;
		proc = null;
		var dir = profileDir;
		profileDir = "";
		if (p != null) {
			try p.kill() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
		}
		if (dir != "") deleteTree(dir);
	}

	function launchChrome(chromeBin:String, devtoolsUrl:String, fallbackUrl:String, tabId:Int) {
		var prev = proc;
		proc = null;
		var prevDir = profileDir;
		profileDir = "";
		if (prev != null) {
			try prev.kill() catch (_:Dynamic) {}
			try prev.close() catch (_:Dynamic) {}
		}
		if (prevDir != "") deleteTree(prevDir);
		closed = false;

		var tmp = Sys.getEnv("TMPDIR") ?? Sys.getEnv("TEMP") ?? Sys.getEnv("TMP") ?? "/tmp";
		var dir = Path.join([tmp, 'helder-devtools-${Math.round(Date.now().getTime())}-$tabId']);
		try if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir) catch (_:Dynamic) {}
		profileDir = dir;

		var args = [
			'--user-data-dir=' + dir,
			'--no-first-run',
			'--no-default-browser-check',
			'--disable-session-crashed-bubble',
			'--window-size=1080,740',
			'--remote-debugging-port=0',
			'--app=data:text/html,<title>DevTools</title>'
		];
		var p = try new Process(chromeBin, args) catch (_:Dynamic) {
			deleteTree(dir);
			profileDir = "";
			helder.app.os.Script.openUrl(fallbackUrl);
			return;
		};
		proc = p;
		try p.closeStdin() catch (_:Dynamic) {}

		Async.launch(_ -> {
			var r = new Reader(p.stdout);
			while ((try r.readLine() catch (_:Dynamic) null) != null) {}
		});

		Async.launch(_ -> {
			var r = new Reader(p.stderr);
			var re = ~/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//;
			var navigated = false;
			var line:Null<String>;
			while ((line = try r.readLine() catch (_:Dynamic) null) != null) {
				if (!navigated && re.match(line)) {
					navigated = true;
					var cport = Std.parseInt(re.matched(1));
					if (cport != null && cport > 0) {
						Async.launch(_ -> navigateChrome(cport, devtoolsUrl, p));
					}
				}
			}
		});

		Async.launch(_ -> {
			try p.wait() catch (_:Dynamic) {}
			try p.close() catch (_:Dynamic) {}
			if (proc == p) {
				proc = null;
				profileDir = "";
			}
			deleteTree(dir);
		});
	}

	@:coroutine function navigateChrome(cport:Int, devtoolsUrl:String, p:Process) {
		for (_ in 0...25) {
			if (closed || proc != p) return;
			try {
				var reply = Client.request('http://127.0.0.1:$cport/json/list');
				if (reply.status >= 200 && reply.status < 300) {
					var list:Array<Dynamic> = Json.parse(reply.text());
					var wsUrl:Null<String> = null;
					for (item in list) {
						if (item != null && item.type == "page" && item.webSocketDebuggerUrl != null) {
							wsUrl = Std.string(item.webSocketDebuggerUrl);
							break;
						}
					}
					if (wsUrl != null && wsUrl != "") {
						var ws = WebSocket.open(wsUrl);
						ws.send(Json.stringify({id: 1, method: "Page.navigate", params: {url: devtoolsUrl}}));
						try Async.timeout(2.0, _ -> ws.receive()) catch (_:Dynamic) null;
						try ws.close() catch (_:Dynamic) {}
						return;
					}
				}
			} catch (_:Dynamic) {}
			Async.delay(0.1);
		}
	}

	static function findChromiumBinary():Null<String> {
		var candidates:Array<String> = switch hxmc.Platform.os() {
			case 1:
				[
					"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
					"/Applications/Google Chrome Canary.app/Contents/MacOS/Google Chrome Canary",
					"/Applications/Chromium.app/Contents/MacOS/Chromium",
					"/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
					"/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
					"/Applications/Arc.app/Contents/MacOS/Arc"
				];
			case 0:
				[
					"/usr/bin/google-chrome",
					"/usr/bin/google-chrome-stable",
					"/usr/bin/chromium",
					"/usr/bin/chromium-browser",
					"/usr/bin/brave-browser",
					"/usr/bin/microsoft-edge"
				];
			case 2:
				[
					"C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe",
					"C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe",
					"C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe",
					"C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe"
				];
			case _:
				[];
		};
		for (c in candidates) {
			if (try sys.FileSystem.exists(c) catch (_:Dynamic) false) return c;
		}
		return null;
	}

	static function deleteTree(path:String) {
		if (path == "" || !(try sys.FileSystem.exists(path) catch (_:Dynamic) false)) return;
		try {
			if (sys.FileSystem.isDirectory(path)) {
				for (entry in sys.FileSystem.readDirectory(path)) deleteTree(Path.join([path, entry]));
				sys.FileSystem.deleteDirectory(path);
			} else {
				sys.FileSystem.deleteFile(path);
			}
		} catch (_:Dynamic) {}
	}
	#else
	public function new() {}
	public function open(port:Int, targetId:String, tabId:Int) {}
	public function close() {}
	#end
}
