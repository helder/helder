package engine;

#if macro
import haxe.macro.Context;
#end

// Compile-time build metadata (version, git short SHA, target platform) and
// runtime headless detection for the browser shell and update checker.
@:typescript
class BuildInfo {
	static macro function resolveVersion():haxe.macro.Expr.ExprOf<String> {
		var v = Context.definedValue("helder.build.version");
		if (v == null || StringTools.trim(v) == "") v = "0.1.0-alpha";
		return macro $v{StringTools.trim(v)};
	}

	static macro function resolveSha():haxe.macro.Expr.ExprOf<String> {
		var s = Context.definedValue("helder.build.sha");
		if (s == null || StringTools.trim(s) == "") {
			s = try {
				var p = new sys.io.Process("git", ["rev-parse", "--short=7", "HEAD"]);
				var out = StringTools.trim(p.stdout.readAll().toString());
				var code = p.exitCode();
				p.close();
				(code == 0 && out != "") ? out : "dev";
			} catch (_:Dynamic) {
				"dev";
			};
		}
		return macro $v{StringTools.trim(s)};
	}

	#if macro
	// (git's answer at compile time, "" without one)
	static function git(args:Array<String>):String
		return try {
			var p = new sys.io.Process("git", args);
			var text = StringTools.trim(p.stdout.readAll().toString());
			p.exitCode() == 0 ? text : "";
		} catch (_:Dynamic) "";
	#end

	static macro function resolveCommit():haxe.macro.Expr.ExprOf<String>
		return macro $v{git(["rev-parse", "HEAD"])};

	static macro function resolveCommitTime():haxe.macro.Expr.ExprOf<Float>
		return macro $v{Std.parseFloat("0" + git(["show", "-s", "--format=%ct", "HEAD"]))};

	// the full commit built (sha() is its short form), for Change Helder's prompt
	@:typescript public static function commit():String {
		var c = resolveCommit();
		return c != "" ? c : sha();
	}

	// that commit's time (Unix seconds, 0 unknown): whether a local build's base is older
	@:typescript public static function commitTime():Float
		return resolveCommitTime();

	static macro function resolveReleased():haxe.macro.Expr.ExprOf<Bool>
		return macro $v{StringTools.trim(Context.definedValue("helder.build.sha") ?? "") != ""};

	// a release (release-browser.yml names its commit), not a checkout's build
	@:typescript public static function released():Bool
		return resolveReleased();

	static macro function resolvePlatform():haxe.macro.Expr.ExprOf<String> {
		var target = Context.definedValue("hxmc.target");
		var mapped = switch (target) {
			case "macos-arm64": "darwin-arm64";
			case "macos-x86_64": "darwin-x64";
			case "windows-x86_64": "win32-x64";
			case "windows-arm64": "win32-arm64";
			case "linux-x86_64": "linux-x64";
			case "linux-arm64": "linux-arm64";
			case _: null;
		};
		if (mapped != null) return macro $v{mapped};

		var os = switch (Sys.systemName()) {
			case "Mac": "darwin";
			case "Windows": "win32";
			case "Linux": "linux";
			case other: other.toLowerCase();
		};
		var arch = Context.definedValue("hxmc.arch");
		if (arch == null || arch == "") {
			arch = if (os == "win32") {
				var pa = (Sys.getEnv("PROCESSOR_ARCHITECTURE") ?? "").toLowerCase();
				pa.indexOf("arm64") >= 0 ? "arm64" : "x64";
			} else {
				try {
					var p = new sys.io.Process("uname", ["-m"]);
					var out = StringTools.trim(p.stdout.readAll().toString()).toLowerCase();
					p.exitCode();
					p.close();
					(out == "arm64" || out == "aarch64") ? "arm64" : "x64";
				} catch (_:Dynamic) {
					"x64";
				};
			};
		} else {
			var low = arch.toLowerCase();
			arch = (low == "arm64" || low == "aarch64") ? "arm64" : "x64";
		}
		return macro $v{os + "-" + arch};
	}

	@:typescript public static function version():String {
		return resolveVersion();
	}

	// (both processes': the one that fetches, the one pages run in)
	public static function identify():Void {
		helder.web.UserAgent.own = helder.web.UserAgent.compatible("Helder/" + version().split("-")[0]);
	}

	@:typescript public static function sha():String {
		return resolveSha();
	}

	@:typescript public static function platform():String {
		return resolvePlatform();
	}

	@:typescript public static function isHeadless():Bool {
		#if helder.headless
		return true;
		#else
		if (Sys.getEnv("HELDER_HEADLESS") != null) return true;
		for (a in Sys.args()) {
			if (a == "--headless") return true;
		}
		return false;
		#end
	}
}
