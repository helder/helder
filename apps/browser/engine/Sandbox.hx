package engine;

import haxe.io.Path;

// A content process shuts itself in before it reads its first message: no
// files but the system's and its frame directory, no programs, no sockets.
// What it needs comes over its pipe (README's Sandbox section has each
// system's limits).
class Sandbox {
	// how it is confined ("": not). Throws where the system has the means but refuses them
	public static function enter(frameDir:String):String {
		#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos"))
		return MacSandbox.enter(frameDir);
		#elseif (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64" || (!hxmc.target && helder.os == "linux"))
		return LinuxSandbox.enter(frameDir);
		#elseif (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		return WinSandbox.level();
		#else
		return "";
		#end
	}

	// The browser's side: on Windows a child ends with the browser
	@:hxmc.unsafe(gc) public static function tie(pid:Int):Void {
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		if (job.isNull()) job = WinSandbox.job(0, 0xF8);
		// (PROCESS_SET_QUOTA | PROCESS_TERMINATE)
		var process = WinSandbox.WinSandboxKernel.OpenProcess(0x0101, 0, pid);
		if (process.isNull()) return;
		WinSandbox.WinSandboxKernel.AssignProcessToJobObject(job, process);
		WinSandbox.WinSandboxKernel.CloseHandle(process);
		#end
	}

	#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
	static var job = hxmc.unsafe.Ptr.nil();
	#end

	// What a confined process can still do, tried (tests/browser/sandbox.mjs): true for what got through
	public static function check(frameDir:String, secret:String, port:Int):Dynamic {
		function tried(f:Void->Void):Bool
			return try {
				f();
				true;
			} catch (_:Dynamic) false;
		function connect(host:String, port:Int)
			return tried(() -> {
				var s = new sys.net.Socket();
				s.setTimeout(3);
				s.connect(new sys.net.Host(host), port);
				s.close();
			});
		var beside = Path.join([Path.directory(secret), "written"]);
		return {
			readSecret: tried(() -> sys.io.File.getContent(secret)),
			listHome: tried(() -> sys.FileSystem.readDirectory(Path.directory(secret))),
			writeOutside: tried(() -> sys.io.File.saveContent(beside, "x")),
			deleteOutside: tried(() -> sys.FileSystem.deleteFile(secret)),
			writeFrame: tried(() -> sys.io.File.saveContent(Path.join([frameDir, "check"]), "x")),
			exec: tried(() -> if (Sys.command(Sys.systemName() == "Windows" ? "cmd /c exit 0" : "true") != 0) throw "failed"),
			localhost: connect("127.0.0.1", port),
			outbound: connect("1.1.1.1", 443),
			listen: tried(() -> {
				var s = new sys.net.Socket();
				s.bind(new sys.net.Host("127.0.0.1"), 0);
				s.listen(1);
				s.close();
			})
		};
	}
}
