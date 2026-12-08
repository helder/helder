package engine;

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
import hxmc.I64;
import hxmc.unsafe.Arena;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// A process can't take its own token away: the one the browser starts stays
// outside, starts the content process with less and passes on how it ended.
// Both share the browser's pipes.
@:hxmc.unsafe(gc)
class WinSandbox {
	static inline var LEVEL = "--helder-level=";
	static inline var READY = "--helder-ready=";
	// restricted: the user's own files and registry are shut, reading too.
	// low: they can be read, not written. job: neither, where Windows starts
	// no process with less
	static final LEVELS = ["restricted", "low", "job"];

	// this process's level ("": the one outside)
	public static function level():String
		return argument(LEVEL);

	static function argument(name:String):String {
		for (a in Sys.args())
			if (StringTools.startsWith(a, name)) return a.substr(name.length);
		return "";
	}

	// the content process is up, before it reads a byte: no level below is tried
	public static function ready() {
		var h = Std.parseInt(argument(READY)) ?? 0;
		if (h == 0) return;
		var event = Ptr.ofI64((h : I64));
		WinSandboxKernel.SetEvent(event);
		WinSandboxKernel.CloseHandle(event);
	}

	// its exit code
	public static function run(frameDir:String):Int {
		for (level in LEVELS) {
			var code = Arena.scopedValue(a -> attempt(a, level, frameDir));
			if (code != null) return code;
		}
		return 1;
	}

	static function attempt(a:Arena, level:String, frameDir:String):Null<Int> {
		var token = level == "job" ? own() : lessened(a, level == "restricted");
		if (token.isNull()) return null;
		if (level == "low" && frameDir != "") label(a, frameDir);

		var sa = a.alloc(24);
		Mem.setI64(sa, 0, (24 : I64));
		Mem.setPtr(sa, 8, Ptr.nil());
		Mem.setI64(sa, 16, (1 : I64));
		var event = WinSandboxKernel.CreateEventW(sa, 1, 0, Ptr.nil());
		if (event.isNull()) return null;

		// (the process and its first thread: the user's and the system's, not another content process's)
		var guard = a.alloc(24);
		Mem.setI64(guard, 0, (24 : I64));
		Mem.setPtr(guard, 8, descriptor(a, acl(a, [user(a), known(a, 22)])));
		Mem.setI64(guard, 16, (0 : I64));

		var args = Sys.args().concat([LEVEL + level, READY + haxe.Int64.toStr(cast event.toI64())]);
		var line = [for (s in [Sys.programPath()].concat(args)) quote(s)].join(" ");
		// STARTUPINFOW: dwFlags at 60 (STARTF_USESTDHANDLES), the three handles at 80
		var si = a.alloc(104), pi = a.alloc(24);
		LibC.memset(si, 0, 104);
		Mem.setI32(si, 0, 104);
		Mem.setI32(si, 60, 0x100);
		for (i in 0...3)
			Mem.setPtr(si, 80 + 8 * i, WinSandboxKernel.GetStdHandle(-10 - i));
		// (CREATE_SUSPENDED | DETACHED_PROCESS)
		var made = WinSandboxAdvapi.CreateProcessAsUserW(token, a.wstring(Sys.programPath()), a.wstring(line), guard, guard, 1, 0xC, Ptr.nil(), Ptr.nil(), si, pi);
		WinSandboxKernel.CloseHandle(token);
		if (made == 0) {
			WinSandboxKernel.CloseHandle(event);
			return null;
		}
		var process = Mem.getPtr(pi, 0), thread = Mem.getPtr(pi, 8);
		// (kept open: the job ends with this process, the content process with the job)
		var job = job(1, 0xFE);
		if (job.isNull() || WinSandboxKernel.AssignProcessToJobObject(job, process) == 0) {
			WinSandboxKernel.TerminateProcess(process, 1);
			return null;
		}
		WinSandboxKernel.ResumeThread(thread);
		WinSandboxKernel.CloseHandle(thread);

		var both = a.alloc(16);
		Mem.setPtr(both, 0, event);
		Mem.setPtr(both, 8, process);
		var up = WinSandboxKernel.WaitForMultipleObjects(2, both, 0, 20000) == 0;
		WinSandboxKernel.CloseHandle(event);
		if (!up) {
			WinSandboxKernel.TerminateProcess(process, 1);
			WinSandboxKernel.CloseHandle(job);
			return null;
		}
		WinSandboxKernel.WaitForSingleObject(process, -1);
		var code = a.alloc(8);
		WinSandboxKernel.GetExitCodeProcess(process, code);
		return Mem.getI32(code, 0);
	}

	// A job its processes end with, that shows no crash dialog. ui: what it
	// may not do to the desktop (JOB_OBJECT_UILIMIT_*)
	public static function job(processes:Int, ui:Int):Ptr {
		var job = WinSandboxKernel.CreateJobObjectW(Ptr.nil(), Ptr.nil());
		if (job.isNull()) return job;
		Arena.scoped(a -> {
			// JOBOBJECT_EXTENDED_LIMIT_INFORMATION: LimitFlags at 16 (KILL_ON_JOB_CLOSE |
			// DIE_ON_UNHANDLED_EXCEPTION | ACTIVE_PROCESS), ActiveProcessLimit at 40
			var limits = a.alloc(144);
			LibC.memset(limits, 0, 144);
			Mem.setI32(limits, 16, processes > 0 ? 0x2408 : 0x2400);
			Mem.setI32(limits, 40, processes);
			WinSandboxKernel.SetInformationJobObject(job, 9, limits, 144);
			var rights = a.alloc(4);
			Mem.setI32(rights, 0, ui);
			WinSandboxKernel.SetInformationJobObject(job, 4, rights, 4);
		});
		return job;
	}

	static function own():Ptr {
		return Arena.scopedValue(a -> {
			var out = a.alloc(8);
			return WinSandboxAdvapi.OpenProcessToken(WinSandboxKernel.GetCurrentProcess(), 0xF01FF, out) == 0 ? Ptr.nil() : Mem.getPtr(out, 0);
		});
	}

	// This process's token without its privileges, at low integrity. restricted: without the user
	// and the user's groups too, but for what every user of the machine may have
	static function lessened(a:Arena, restricted:Bool):Ptr {
		var full = own();
		if (full.isNull()) return full;
		var out = a.alloc(8), denied:Array<Ptr> = [], only:Array<Ptr> = [], logon = Ptr.nil();
		if (restricted) {
			denied.push(user(a));
			// (Users, Everyone, Interactive)
			var kept = [known(a, 27), known(a, 1), known(a, 11)];
			var groups = information(a, full, 2);
			if (groups.isNull()) return groups;
			for (i in 0...Mem.getI32(groups, 0)) {
				var sid = Mem.getPtr(groups, 8 + 16 * i), flags = Mem.getI32(groups, 16 + 16 * i);
				// (SE_GROUP_LOGON_ID: the session's desktop; SE_GROUP_INTEGRITY: no group)
				if (flags & 0xC0000000 == 0xC0000000) logon = sid
				else if (flags & 0x20 == 0 && !Lambda.exists(kept, k -> WinSandboxAdvapi.EqualSid(k, sid) != 0)) denied.push(sid);
			}
			if (logon.isNull()) return logon;
			only = [kept[0], kept[1], known(a, 18), logon];
		}
		var made = WinSandboxAdvapi.CreateRestrictedToken(full, 1, denied.length, sids(a, denied), 0, Ptr.nil(), only.length, sids(a, only), out);
		WinSandboxKernel.CloseHandle(full);
		if (made == 0) return Ptr.nil();
		var token = Mem.getPtr(out, 0);
		var low = a.alloc(16);
		Mem.setPtr(low, 0, known(a, 66));
		Mem.setI64(low, 8, (0x20 : I64));
		var set = WinSandboxAdvapi.SetTokenInformation(token, 25, low, 16) != 0;
		if (set && restricted) {
			// (TokenDefaultDacl: what it makes, it may open again)
			var dacl = a.alloc(8);
			Mem.setPtr(dacl, 0, acl(a, [logon, user(a), known(a, 22)]));
			set = WinSandboxAdvapi.SetTokenInformation(token, 6, dacl, 8) != 0;
		}
		if (set) return token;
		WinSandboxKernel.CloseHandle(token);
		return Ptr.nil();
	}

	static function information(a:Arena, token:Ptr, what:Int):Ptr {
		var size = a.alloc(8);
		Mem.setI32(size, 0, 0);
		WinSandboxAdvapi.GetTokenInformation(token, what, Ptr.nil(), 0, size);
		var n = Mem.getI32(size, 0);
		if (n <= 0) return Ptr.nil();
		var out = a.alloc(n);
		return WinSandboxAdvapi.GetTokenInformation(token, what, out, n, size) == 0 ? Ptr.nil() : out;
	}

	static function user(a:Arena):Ptr {
		var token = own(), info = information(a, token, 1);
		WinSandboxKernel.CloseHandle(token);
		return info.isNull() ? known(a, 22) : Mem.getPtr(info, 0);
	}

	// (WELL_KNOWN_SID_TYPE)
	static function known(a:Arena, type:Int):Ptr {
		var sid = a.alloc(68), size = a.alloc(8);
		Mem.setI32(size, 0, 68);
		if (WinSandboxAdvapi.CreateWellKnownSid(type, Ptr.nil(), sid, size) == 0) throw 'no SID $type';
		return sid;
	}

	// SID_AND_ATTRIBUTES
	static function sids(a:Arena, list:Array<Ptr>):Ptr {
		if (list.length == 0) return Ptr.nil();
		var out = a.alloc(16 * list.length);
		for (i => sid in list) {
			Mem.setPtr(out, 16 * i, sid);
			Mem.setI64(out, 16 * i + 8, (0 : I64));
		}
		return out;
	}

	static function acl(a:Arena, all:Array<Ptr>):Ptr {
		var out = a.alloc(512);
		WinSandboxAdvapi.InitializeAcl(out, 512, 2);
		for (sid in all)
			WinSandboxAdvapi.AddAccessAllowedAce(out, 2, 0x10000000, sid);
		return out;
	}

	static function descriptor(a:Arena, dacl:Ptr):Ptr {
		var out = a.alloc(40);
		WinSandboxAdvapi.InitializeSecurityDescriptor(out, 1);
		WinSandboxAdvapi.SetSecurityDescriptorDacl(out, 1, dacl, 0);
		return out;
	}

	// what a low process may write
	static function label(a:Arena, dir:String) {
		var sd = a.alloc(8), sacl = a.alloc(8), flags = a.alloc(8);
		if (WinSandboxAdvapi.ConvertStringSecurityDescriptorToSecurityDescriptorW(a.wstring("S:(ML;OICI;NW;;;LW)"), 1, sd, Ptr.nil()) == 0) return;
		if (WinSandboxAdvapi.GetSecurityDescriptorSacl(Mem.getPtr(sd, 0), flags, sacl, flags.add(4)) != 0)
			WinSandboxAdvapi.SetNamedSecurityInfoW(a.wstring(dir), 1, 0x10, Ptr.nil(), Ptr.nil(), Ptr.nil(), Mem.getPtr(sacl, 0));
		WinSandboxKernel.LocalFree(Mem.getPtr(sd, 0));
	}

	// (as the C runtime reads a command line)
	static function quote(s:String):String
		return s != "" && !~/[\s"]/.match(s) ? s : '"' + ~/(\\*)$/.replace(~/(\\*)"/g.replace(s, '$1$1\\"'), "$1$1") + '"';
}

@:hxmc.c @:hxmc.lib("kernel32") extern class WinSandboxKernel {
	@:hxmc.fast static function GetCurrentProcess():Ptr;
	@:hxmc.fast static function GetStdHandle(which:Int):Ptr;
	@:hxmc.fast static function CreateEventW(attrs:Ptr, manual:Int, set:Int, name:Ptr):Ptr;
	@:hxmc.fast static function SetEvent(event:Ptr):Int;
	static function ResumeThread(thread:Ptr):Int;
	@:hxmc.fast static function TerminateProcess(process:Ptr, code:Int):Int;
	@:hxmc.fast static function GetExitCodeProcess(process:Ptr, code:Ptr):Int;
	@:hxmc.blocking static function WaitForSingleObject(handle:Ptr, ms:Int):Int;
	static function WaitForMultipleObjects(n:Int, handles:Ptr, all:Int, ms:Int):Int;
	static function CreateJobObjectW(attrs:Ptr, name:Ptr):Ptr;
	static function SetInformationJobObject(job:Ptr, what:Int, info:Ptr, len:Int):Int;
	static function AssignProcessToJobObject(job:Ptr, process:Ptr):Int;
	@:hxmc.fast static function OpenProcess(access:Int, inherit:Int, pid:Int):Ptr;
	@:hxmc.fast static function CloseHandle(handle:Ptr):Int;
	@:hxmc.fast static function LocalFree(p:Ptr):Ptr;
}

@:hxmc.c @:hxmc.lib("advapi32") private extern class WinSandboxAdvapi {
	static function OpenProcessToken(process:Ptr, access:Int, out:Ptr):Int;
	static function CreateRestrictedToken(token:Ptr, flags:Int, ndeny:Int, deny:Ptr, ndelete:Int, delete:Ptr, nonly:Int, only:Ptr, out:Ptr):Int;
	static function GetTokenInformation(token:Ptr, what:Int, info:Ptr, len:Int, need:Ptr):Int;
	static function SetTokenInformation(token:Ptr, what:Int, info:Ptr, len:Int):Int;
	static function CreateWellKnownSid(type:Int, domain:Ptr, sid:Ptr, size:Ptr):Int;
	static function EqualSid(a:Ptr, b:Ptr):Int;
	static function InitializeAcl(acl:Ptr, len:Int, revision:Int):Int;
	static function AddAccessAllowedAce(acl:Ptr, revision:Int, mask:Int, sid:Ptr):Int;
	static function InitializeSecurityDescriptor(sd:Ptr, revision:Int):Int;
	static function SetSecurityDescriptorDacl(sd:Ptr, present:Int, dacl:Ptr, defaulted:Int):Int;
	static function GetSecurityDescriptorSacl(sd:Ptr, present:Ptr, sacl:Ptr, defaulted:Ptr):Int;
	static function ConvertStringSecurityDescriptorToSecurityDescriptorW(text:Ptr, revision:Int, sd:Ptr, size:Ptr):Int;
	static function SetNamedSecurityInfoW(name:Ptr, type:Int, what:Int, owner:Ptr, group:Ptr, dacl:Ptr, sacl:Ptr):Int;
	static function CreateProcessAsUserW(token:Ptr, app:Ptr, line:Ptr, process:Ptr, thread:Ptr, inherit:Int, flags:Int, env:Ptr, dir:Ptr, si:Ptr, pi:Ptr):Int;
}
#end
