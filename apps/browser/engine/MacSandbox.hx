package engine;

#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos"))
import helder.engine.text.SystemFonts;
import hxmc.unsafe.Arena;
import hxmc.unsafe.CString;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// Seatbelt, entered by the process itself: what sandbox-exec would have to
// leave open for the program to start (process-exec, its file) is shut too
@:hxmc.unsafe(gc)
class MacSandbox {
	public static function enter(frameDir:String):String {
		// (IOSurface asks for it and trusts it is there: found now, while its directory can be read)
		MacSandboxBundle.CFBundleGetMainBundle();
		Arena.scoped(a -> {
			var err = a.alloc(8);
			Mem.setPtr(err, 0, Ptr.nil());
			if (MacSandboxApi.sandbox_init(a.cstring(profile(frameDir)), 0, err) != 0) throw "Seatbelt refused the profile";
		});
		return "seatbelt";
	}

	static function profile(frameDir:String):String {
		var fonts = [for (d in SystemFonts.directories()) '(subpath ${quote(real(d))})'].join(" ");
		var own = frameDir == "" ? "" : quote(real(frameDir));
		return '(version 1)
(deny default)
(allow process-info* (target self))
(allow signal (target self))
(allow sysctl-read (sysctl-name-prefix "hw.") (sysctl-name-prefix "kern.os") (sysctl-name "kern.version" "kern.bootargs" "kern.ngroups" "kern.willshutdown" "sysctl.name2oid"))
(allow file-read*
	(literal "/") (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom")
	(subpath "/System/Library") (subpath "/System/Cryptexes") (subpath "/System/Volumes/Preboot/Cryptexes")
	(subpath "/usr/lib") (subpath "/usr/share") (subpath "/private/var/db/timezone")
	$fonts)
(allow file-read-metadata
	(literal "/usr") (literal "/System") (literal "/Library") (literal "/var") (literal "/etc") (literal "/tmp") (literal "/private") (literal "/private/etc/localtime"))
(allow file-map-executable (subpath "/System/Library") (subpath "/System/Volumes/Preboot/Cryptexes") (subpath "/usr/lib"))
(allow mach-lookup
	; (Metal asks where its shader cache is, over and over where it is not told)
	(global-name "com.apple.bsd.dirhelper")
	(xpc-service-name "com.apple.MTLCompilerService"))
(allow iokit-open
	(iokit-connection "IOAccelerator")
	(iokit-user-client-class "IOSurfaceRootUserClient" "AGXDeviceUserClient" "IOAccelerationUserClient"))
(allow iokit-get-properties)
' + (own == "" ? "" : '(allow file-read* file-write-data (subpath $own))
(allow file-write-create (require-all (subpath $own) (vnode-type REGULAR-FILE)))
(allow file-write-unlink (require-all (subpath $own) (vnode-type REGULAR-FILE)))
');
	}

	static function real(path:String):String
		return try sys.FileSystem.fullPath(path) ?? path catch (_:Dynamic) path;

	static function quote(s:String):String
		return '"' + ~/[\x00-\x1f]/g.replace(s, "").split("\\").join("\\\\").split('"').join('\\"') + '"';
}

@:hxmc.c @:hxmc.framework("CoreFoundation") private extern class MacSandboxBundle {
	static function CFBundleGetMainBundle():Ptr;
}

@:hxmc.c private extern class MacSandboxApi {
	static function sandbox_init(profile:CString, flags:hxmc.I64, error:Ptr):Int;
}
#end
