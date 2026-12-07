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
@:hxmc.unsafe(gc)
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
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (hxmc.Platform.os() == 2) return true;
		#end
		#end
		return false;
	}

	// Confines a newly spawned child process PID on Windows inside a shared Job Object:
	// - JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: terminates all site processes if the browser exits/crashes
	// - JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION: prevents WER hang dialogs on renderer crash
	// - Basic UI restrictions: blocks ExitWindows, desktop switching, global atoms, display/system params
	public static function confinePid(pid:Int):Bool {
		#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
		if (hxmc.Platform.os() != 2 || pid <= 0) return false;
		var job = ensureWinJob();
		if (job.isNull()) return false;
		// PROCESS_SET_QUOTA (0x0100) | PROCESS_TERMINATE (0x0001)
		var hProc = WinJobApi.OpenProcess(0x0101, 0, pid);
		if (hProc.isNull()) return false;
		var ok = WinJobApi.AssignProcessToJobObject(job, hProc) != 0;
		WinJobApi.CloseHandle(hProc);
		return ok;
		#else
		return false;
		#end
	}

	#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
	static var winJob:hxmc.unsafe.Ptr = hxmc.unsafe.Ptr.nil();

	static function ensureWinJob():hxmc.unsafe.Ptr {
		if (!winJob.isNull()) return winJob;
		var job = WinJobApi.CreateJobObjectW(hxmc.unsafe.Ptr.nil(), hxmc.unsafe.Ptr.nil());
		if (job.isNull()) return job;
		hxmc.unsafe.Arena.scoped(a -> {
			// JOBOBJECT_EXTENDED_LIMIT_INFORMATION (144 bytes on x64):
			// BasicLimitInformation.LimitFlags is at byte offset 16 (Int32):
			// JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE (0x2000) | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION (0x0400)
			var ext = a.alloc(144, 8);
			hxmc.unsafe.LibC.memset(ext, 0, 144);
			(ext.add(16) : hxmc.unsafe.Ptr<hxmc.unsafe.Int32>).value = 0x2400;
			// JobObjectExtendedLimitInformation = 9
			WinJobApi.SetInformationJobObject(job, 9, ext, 144);

			// JOBOBJECT_BASIC_UI_RESTRICTIONS (4 bytes):
			// EXITWINDOWS (0x80) | DESKTOP (0x40) | GLOBALATOMS (0x20) | DISPLAYSETTINGS (0x10) | SYSTEMPARAMETERS (0x08)
			var ui:hxmc.unsafe.Ptr<hxmc.unsafe.Int32> = a.alloc(4, 4);
			ui.value = 0x80 | 0x40 | 0x20 | 0x10 | 0x08;
			// JobObjectBasicUIRestrictions = 4
			WinJobApi.SetInformationJobObject(job, 4, ui, 4);
		});
		winJob = job;
		return job;
	}
	#end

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

#if (target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") private extern class WinJobApi {
	static function CreateJobObjectW(attrs:hxmc.unsafe.Ptr, name:hxmc.unsafe.Ptr):hxmc.unsafe.Ptr;
	static function SetInformationJobObject(job:hxmc.unsafe.Ptr, infoClass:Int, info:hxmc.unsafe.Ptr, len:Int):Int;
	static function AssignProcessToJobObject(job:hxmc.unsafe.Ptr, proc:hxmc.unsafe.Ptr):Int;
	static function OpenProcess(access:Int, inherit:Int, pid:Int):hxmc.unsafe.Ptr;
	static function CloseHandle(handle:hxmc.unsafe.Ptr):Int;
}
#end
