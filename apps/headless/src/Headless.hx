// The engine without a window: `--worker` renders what its stdin asks for
// (Worker), `cdp` serves one page to DevTools clients (Cdp).
class Headless {
	static function main() {
		var args = Sys.args();
		#if (helder.os == "linux") font(); #end
		switch args[0] {
			case "--worker":
				new Worker(new Stdio()).run();
			case "cdp":
				var port = Std.parseInt(option(args, "--port") ?? "0");
				if (port == null || port < 0 || port > 65535) fail("--port: a number from 0 to 65535");
				new Cdp(new Stdio()).run(port, option(args, "--url"));
			case _:
				fail("usage: helder-headless --worker | cdp [--port <port>] [--url <url>]");
		}
	}

	#if (helder.os == "linux")
	// (a container's image often has no font at all)
	static function font() {
		var fonts = helder.engine.text.SystemFonts.get();
		if (fonts.match("sans-serif") == null) fonts.add(helder.core.Embed.bytes("helder/engine/text/fonts/Inter.ttf"));
	}
	#end

	static function option(args:Array<String>, name:String):Null<String> {
		for (i => a in args) {
			if (a == name) return args[i + 1];
			if (StringTools.startsWith(a, name + "=")) return a.substr(name.length + 1);
		}
		return null;
	}

	static function fail(message:String) {
		Sys.stderr().writeString(message + "\n");
		Sys.exit(2);
	}
}
