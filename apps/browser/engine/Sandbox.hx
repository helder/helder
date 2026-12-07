package engine;

using StringTools;

typedef SandboxLaunch = {
	var cmd:String;
	var args:Array<String>;
	var sandboxed:Bool;
}

// OS-level process sandboxing for isolated SiteProcess children.
// Content processes route HTTP/HTTPS through the browser's NetworkService, so
// they do not need outbound network sockets or arbitrary filesystem writes.
class Sandbox {
	static inline var MAC_SANDBOX_EXEC = "/usr/bin/sandbox-exec";

	public static function wrap(program:String, args:Array<String>, frameDir:String, enabled:Bool, ?extraWriteDirs:Array<String>):SandboxLaunch {
		var passArgs = args != null ? args : [];
		if (!enabled) {
			return {cmd: program, args: passArgs, sandboxed: false};
		}

		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (hxmc.Platform.os() == 1 && isAvailable()) {
			var profile = buildMacProfile(frameDir, extraWriteDirs);
			return {
				cmd: MAC_SANDBOX_EXEC,
				args: ["-p", profile, program].concat(passArgs),
				sandboxed: true
			};
		}
		#end

		return {cmd: program, args: passArgs, sandboxed: false};
	}

	public static function isAvailable():Bool {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (hxmc.Platform.os() == 1) {
			return try sys.FileSystem.exists(MAC_SANDBOX_EXEC) catch (_:Dynamic) false;
		}
		#end
		return false;
	}

	// Builds a macOS Seatbelt profile that blocks outbound network sockets (except
	// loopback for local CDP DevTools & Mach/XPC) and blocks filesystem writes
	// outside the temp/frame/Metal shader cache directories.
	public static function buildMacProfile(frameDir:String, ?extraWriteDirs:Array<String>):String {
		var writeRules = new Array<String>();
		var seen = new Map<String, Bool>();
		function addWriteDir(raw:Null<String>) {
			var dir = raw != null ? raw.trim() : "";
			if (dir == "" || dir == "/" || seen.exists(dir)) return;
			seen.set(dir, true);
			writeRules.push('  (subpath "${escapeSeatbeltString(dir)}")');
			#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
			var real = try sys.FileSystem.fullPath(dir) catch (_:Dynamic) null;
			if (real != null && real != "" && real != "/" && !seen.exists(real)) {
				seen.set(real, true);
				writeRules.push('  (subpath "${escapeSeatbeltString(real)}")');
			}
			#end
		}
		addWriteDir(frameDir);
		if (extraWriteDirs != null) {
			for (d in extraWriteDirs) addWriteDir(d);
		}
		writeRules.push('  (subpath "/private/tmp")');
		writeRules.push('  (subpath "/tmp")');
		writeRules.push('  (subpath "/private/var/folders")');
		writeRules.push('  (literal "/dev/null")');
		writeRules.push('  (literal "/dev/dtracehelper")');

		// Note: Seatbelt requires network host filters to be "*" or "localhost"
		// ("localhost" covers both IPv4 127.0.0.1 and IPv6 ::1 loopback).
		return '(version 1)\n'
			+ '(allow default)\n'
			+ '(deny network-outbound (remote ip "*:*"))\n'
			+ '(allow network-outbound (remote ip "localhost:*"))\n'
			+ '(allow network-inbound (local ip "localhost:*"))\n'
			+ '(deny file-write*)\n'
			+ '(allow file-write*\n'
			+ writeRules.join("\n")
			+ ')';
	}

	static function escapeSeatbeltString(s:String):String {
		var out = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			if (c == '\\'.code || c == '"'.code) {
				out.addChar('\\'.code);
				out.addChar(c);
			} else if (c == '\n'.code || c == '\r'.code || c == 0) {
				// Strip control chars that could break Seatbelt string literals
			} else {
				out.addChar(c);
			}
		}
		return out.toString();
	}
}
